import ContextSQLite
import Darwin
import Foundation

/// The index file: its tables, which version it is, and what an SQLite error
/// says about it.
enum IndexFile {
    static let schemaVersion: Int32 = 2

    /// The database and the files SQLite keeps beside it.
    static let suffixes = ["", "-wal", "-shm", "-journal", ".lock"]

    // The plan's tables, plus `hidden`, `companion`, `stamp` and `size`.
    // `body` comes last, so ranking never reads past it. `prop.fold` is the
    // text as it is compared, so a filter is one index lookup.
    private static let tables = """
    CREATE TABLE item(
      id INTEGER PRIMARY KEY,
      path TEXT NOT NULL UNIQUE,
      kind TEXT NOT NULL,
      title TEXT NOT NULL,
      modified REAL NOT NULL,
      opened REAL,
      size INTEGER NOT NULL,
      hidden INTEGER NOT NULL,
      companion INTEGER NOT NULL,
      companion_of TEXT NOT NULL,
      stamp TEXT NOT NULL,
      hash TEXT NOT NULL,
      body TEXT NOT NULL
    );
    CREATE INDEX item_recent ON item(coalesce(opened, modified) DESC);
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
    -- Last-opened times of files that have no row yet.
    CREATE TABLE kept_opened(path TEXT PRIMARY KEY, opened REAL NOT NULL);
    CREATE VIRTUAL TABLE item_fts USING fts5(
      title, body, content='item', content_rowid='id',
      prefix='2 3', tokenize="unicode61 remove_diacritics 2"
    );
    CREATE TRIGGER item_ai AFTER INSERT ON item BEGIN
      INSERT INTO item_fts(rowid, title, body) VALUES (new.id, new.title, new.body);
    END;
    CREATE TRIGGER item_ad AFTER DELETE ON item BEGIN
      INSERT INTO item_fts(item_fts, rowid, title, body)
      VALUES ('delete', old.id, old.title, old.body);
    END;
    CREATE TRIGGER item_au AFTER UPDATE OF title, body ON item BEGIN
      INSERT INTO item_fts(item_fts, rowid, title, body)
      VALUES ('delete', old.id, old.title, old.body);
      INSERT INTO item_fts(rowid, title, body) VALUES (new.id, new.title, new.body);
    END;
    """

    /// Empties the file and makes the tables. Call it inside a transaction,
    /// so another process sees the old index or the new one, never neither.
    static func makeTables(_ db: SQLiteDatabase, keepingOpened: Bool = true) throws {
        let opened = keepingOpened ? openedTimes(db) : []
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
    static func openedTimes(_ db: SQLiteDatabase) -> [(path: String, opened: Double)] {
        let rows = (try? db.query("SELECT path, opened FROM item WHERE opened IS NOT NULL")) ?? []
        let waiting = (try? db.query("SELECT path, opened FROM kept_opened")) ?? []
        return (rows + waiting).compactMap { row in
            guard let path = row.text(at: 0), let opened = row.double(at: 1) else { return nil }
            return (path, opened)
        }
    }

    static func keep(_ times: [(path: String, opened: Double)], _ db: SQLiteDatabase) throws {
        for time in times {
            try db.execute(
                "INSERT INTO kept_opened(path, opened) VALUES(?, ?) ON CONFLICT(path) DO UPDATE SET opened = excluded.opened",
                bindings: [.text(time.path), .double(time.opened)])
        }
    }

    // MARK: - Facts about the index

    enum Meta: String {
        /// `VaultFolder.Root.key`
        case vault
        /// `VaultFolder.Root.identity`
        case folder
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
