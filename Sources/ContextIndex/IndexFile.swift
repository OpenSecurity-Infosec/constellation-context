import ContextSQLite
import Darwin
import Foundation

/// The index file: its tables, which version it is, and what an SQLite error
/// says about it.
enum IndexFile {
    static let schemaVersion: Int32 = 7

    /// The database and the files SQLite keeps beside it.
    static let suffixes = ["", "-wal", "-shm", "-journal", ".lock"]

    /// SQLite's list of characters ends with Unicode 6.1. It takes newer signs
    /// for letters, so "🤖robot" and "₽500" would be one word each. They are
    /// named here, to be a space between words as in `TextMatcher`.
    static let tokenizer: String = {
        var signs = ""
        for scalar in (UInt32(0x80)...0x3_FFFF).lazy.compactMap(Unicode.Scalar.init) {
            guard let age = scalar.properties.age, (age.major, age.minor) > (6, 1), !Folder.isWord(scalar, inside: true) else { continue }
            signs.unicodeScalars.append(scalar)
        }
        return "unicode61 remove_diacritics 2 separators '\(signs)'"
    }()

    // The plan's tables, plus `hidden`, `companion`, `stamp` and `size`. The
    // text has a table of its own, so ranking thousands of files doesn't read
    // it. `prop.fold` and `title_fold` are the text as it is compared.
    // `secure-delete` takes words out of the search table at once; without
    // it, they stay in the file until SQLite tidies up.
    private static let tables = """
    CREATE TABLE item(
      id INTEGER PRIMARY KEY,
      path TEXT NOT NULL UNIQUE,
      kind TEXT NOT NULL,
      title TEXT NOT NULL,
      title_fold TEXT NOT NULL,
      modified REAL NOT NULL,
      opened REAL,
      size INTEGER NOT NULL,
      hidden INTEGER NOT NULL,
      companion INTEGER NOT NULL,
      companion_of TEXT NOT NULL,
      ai_kind TEXT,
      stamp TEXT NOT NULL,
      hash TEXT NOT NULL
    );
    CREATE TABLE item_text(
      id INTEGER PRIMARY KEY REFERENCES item(id) ON DELETE CASCADE,
      title TEXT NOT NULL, name TEXT NOT NULL,
      lead TEXT NOT NULL, -- `IndexRecord.lead`, for the finder's order only
      body TEXT NOT NULL
    );
    -- The pages of a PDF and the tables of a database: from which byte of the
    -- text (UTF-8) each one goes on.
    CREATE TABLE place(
      item INTEGER NOT NULL REFERENCES item(id) ON DELETE CASCADE,
      at INTEGER NOT NULL, name TEXT NOT NULL
    );
    CREATE INDEX place_item ON place(item, at);
    CREATE INDEX item_recent ON item(coalesce(opened, modified) DESC);
    CREATE INDEX item_ai_kind ON item(ai_kind, coalesce(opened, modified) DESC) WHERE ai_kind IS NOT NULL;
    CREATE INDEX item_companion ON item(companion_of) WHERE companion = 1;
    CREATE TABLE prop(
      item INTEGER NOT NULL REFERENCES item(id) ON DELETE CASCADE,
      key TEXT NOT NULL, text TEXT NOT NULL, fold TEXT NOT NULL, number REAL
    );
    CREATE INDEX prop_item ON prop(item, key);
    CREATE INDEX prop_fold ON prop(key, fold);
    CREATE TABLE link(
      source INTEGER NOT NULL REFERENCES item(id) ON DELETE CASCADE,
      target TEXT NOT NULL
    );
    CREATE INDEX link_source ON link(source);
    CREATE INDEX link_target ON link(target);
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    -- Last-opened times of files that have no row now, for each vault.
    CREATE TABLE kept_opened(vault TEXT NOT NULL, path TEXT NOT NULL, opened REAL NOT NULL, PRIMARY KEY(vault, path));
    CREATE VIRTUAL TABLE item_fts USING fts5(
      title, name, body, content='item_text', content_rowid='id',
      prefix='2 3', tokenize="\(tokenizer)"
    );
    INSERT INTO item_fts(item_fts, rank) VALUES('secure-delete', 1);
    CREATE TRIGGER text_ai AFTER INSERT ON item_text BEGIN
      INSERT INTO item_fts(rowid, title, name, body) VALUES (new.id, new.title, new.name, new.body);
    END;
    CREATE TRIGGER text_ad AFTER DELETE ON item_text BEGIN
      INSERT INTO item_fts(item_fts, rowid, title, name, body)
      VALUES ('delete', old.id, old.title, old.name, old.body);
    END;
    CREATE TRIGGER text_au AFTER UPDATE ON item_text BEGIN
      INSERT INTO item_fts(item_fts, rowid, title, name, body)
      VALUES ('delete', old.id, old.title, old.name, old.body);
      INSERT INTO item_fts(rowid, title, name, body) VALUES (new.id, new.title, new.name, new.body);
    END;
    """

    /// Empties the file and makes the tables. Call it inside a transaction,
    /// so another process sees the old index or the new one, never neither.
    static func makeTables(_ db: SQLiteDatabase) throws {
        let opened = openedTimes(db)
        // The search table goes first, because it owns some of the others,
        // and `item` last, because the others refer to it.
        let search = try db.query("SELECT name FROM sqlite_master WHERE type = 'table' AND sql LIKE 'CREATE VIRTUAL%'")
        try drop(search, db)
        try drop(try db.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name = 'item'"), db)
        try db.executeScript(tables)
        try keep(opened, db)
    }

    private static func drop(_ rows: [SQLiteRow], _ db: SQLiteDatabase) throws {
        for name in rows.compactMap({ $0.text(at: 0) }) {
            try db.execute("DROP TABLE \"\(name.replacingOccurrences(of: "\"", with: "\"\""))\"")
        }
    }

    // MARK: - Last-opened times

    /// The only thing the notes themselves don't hold. Whatever can be read.
    struct Opened {
        /// `VaultFolder.Root.key`. Empty when it isn't known; the next vault
        /// that is scanned takes those.
        var vault: String
        var path: String
        var time: Double
    }

    static func openedTimes(_ db: SQLiteDatabase) -> [Opened] {
        let vault = (try? meta(.vault, db)) ?? ""
        let waiting = (try? db.query("SELECT path, opened, vault FROM kept_opened")) ?? []
        let rows = (try? db.query("SELECT path, opened FROM item WHERE opened IS NOT NULL")) ?? []
        return (waiting + rows).compactMap { row in
            guard let path = row.text(at: 0), let time = row.double(at: 1) else { return nil }
            return Opened(vault: row.text(at: 2) ?? vault, path: path, time: time)
        }
    }

    static func keep(_ times: [Opened], _ db: SQLiteDatabase) throws {
        for opened in times {
            try db.execute(
                "INSERT INTO kept_opened(vault, path, opened) VALUES(?, ?, ?) ON CONFLICT(vault, path) DO UPDATE SET opened = excluded.opened",
                bindings: [.text(opened.vault), .text(opened.path), .double(opened.time)])
        }
    }

    // MARK: - Facts about the index

    enum Meta: String {
        /// `VaultFolder.Root.key`
        case vault
        /// `VaultFolder.Root.identity`
        case folder
        /// `VaultFolder.configured`
        case configured
        /// What the rows were made with. See `IndexExtractor.version`.
        case contents
        /// Set once a full scan has finished.
        case complete
    }

    static func meta(_ key: Meta, _ db: SQLiteDatabase) throws -> String? {
        try db.query("SELECT value FROM meta WHERE key = ?", bindings: [.text(key.rawValue)]).first?.text(at: 0)
    }

    static func setMeta(_ key: Meta, _ value: String, _ db: SQLiteDatabase) throws {
        try db.execute(
            "INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            bindings: [.text(key.rawValue), .text(value)])
    }

    // MARK: - Errors

    private static let readOnly: Int32 = 8, corrupt: Int32 = 11, full: Int32 = 13, cannotOpen: Int32 = 14, notADatabase: Int32 = 26

    /// Only these two say the file itself is bad. Busy, locked, no space and
    /// failed reads don't, and must never cost anyone their index.
    static func isDamage(_ error: any Error) -> Bool {
        guard let error = error as? SQLiteError else { return false }
        return error.code == corrupt || error.code == notADatabase
    }

    static func translate(_ error: any Error) -> any Error {
        guard let sqlite = error as? SQLiteError else { return error }
        if case .busy = sqlite { return IndexError.busy }
        if case .closed = sqlite { return IndexError.closed }
        if case .newerVersion = sqlite { return IndexError.newerVersion }
        if isDamage(sqlite) { return IndexError.damaged }
        return [readOnly, full, cannotOpen].contains(sqlite.code) ? IndexError.notWritable : sqlite
    }

    // MARK: - Which file

    /// Tells a file from one that later took its name.
    struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }
}
