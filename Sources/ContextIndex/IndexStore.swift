import ContextSQLite
import ContextVault
import CryptoKit
import Foundation

/// The top-level SQLite index: a derived, rebuildable cache over a
/// vault's files. The database file lives outside every synced
/// folder (the caller passes its URL; production uses
/// `~/Library/Application Support/ConstellationContext/index.sqlite`).
///
/// A missing, damaged, or older-version file is rebuilt quietly —
/// never fatal. `opened` times are preserved across a rebuild when
/// the old file is still readable.
public actor ContextIndexStore {
    public static let schemaVersion: Int32 = 1

    private let databaseURL: URL
    private let extractor: any TextExtractor
    private var db: SQLiteDatabase?
    /// True once this connection has passed the version + quick_check
    /// validation. Checking on every call would run `PRAGMA quick_check`
    /// (a full scan) before every search.
    private var validated = false
    /// `opened` times rescued from a replaced database file, applied
    /// by path on the next rebuild (then cleared).
    private var preservedOpened: [String: Double] = [:]

    public init(databaseURL: URL, extractor: (any TextExtractor)? = nil) {
        self.databaseURL = databaseURL
        self.extractor = extractor ?? NameOnlyTextExtractor()
    }

    /// The production location in the app's existing folder.
    public static func defaultDatabaseURL(
        fileManager: FileManager = .default
    ) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("ConstellationContext/index.sqlite")
    }

    // MARK: - Schema (verified against SQLite 3.51 on this Mac)

    // The plan's schema, plus: `private` (tool answers leave private
    // notes out; the owner's own search still finds them) and `size`
    // (skip unchanged files by size/mtime before hashing). Tags are
    // stored as props with key `tag`.
    static let schemaSQL = """
    CREATE TABLE item(
      id INTEGER PRIMARY KEY,
      path TEXT NOT NULL UNIQUE,
      kind TEXT NOT NULL,
      title TEXT NOT NULL,
      body TEXT NOT NULL DEFAULT '',
      modified REAL NOT NULL,
      opened REAL,
      hash TEXT NOT NULL,
      private INTEGER NOT NULL DEFAULT 0,
      size INTEGER NOT NULL DEFAULT -1
    );
    CREATE INDEX item_recent ON item(coalesce(opened, modified) DESC);
    CREATE TABLE prop(
      item INTEGER NOT NULL REFERENCES item(id) ON DELETE CASCADE,
      key TEXT NOT NULL, text TEXT, number REAL
    );
    CREATE INDEX prop_item ON prop(item, key);
    CREATE INDEX prop_text ON prop(key, text);
    CREATE TABLE link(
      source INTEGER NOT NULL REFERENCES item(id) ON DELETE CASCADE,
      target TEXT NOT NULL
    );
    CREATE INDEX link_target ON link(target);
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

    // MARK: - Opening (quiet rebuild)

    /// Opens the database, rebuilding quietly when the file is
    /// missing, damaged, or at an older/newer schema version.
    /// Throws only when not even a fresh database can be created
    /// (for example a read-only parent folder).
    func ensureOpen() throws -> SQLiteDatabase {
        if let db {
            if validated { return db }
            if (try? db.userVersion()) == Self.schemaVersion, db.quickCheckOK() {
                validated = true
                return db
            }
            db.close()
            self.db = nil
        }
        let preservedOpened = captureOpenedTimes()
        let fresh = try openFreshDatabase(preservingOpened: preservedOpened)
        db = fresh
        validated = true
        return fresh
    }

    private func captureOpenedTimes() -> [String: Double] {
        let path = databaseURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path),
              let old = try? SQLiteDatabase(path: path, readOnly: true),
              (try? old.userVersion()) != nil else { return [:] }
        defer { old.close() }
        guard let rows = try? old.query(
            "SELECT path, opened FROM item WHERE opened IS NOT NULL"
        ) else { return [:] }
        var out: [String: Double] = [:]
        for row in rows {
            if let p = row.text(at: 0), let o = row.double(at: 1) { out[p] = o }
        }
        return out
    }

    private func openFreshDatabase(preservingOpened: [String: Double]) throws -> SQLiteDatabase {
        let fm = FileManager.default
        let path = databaseURL.path(percentEncoded: false)
        try fm.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Remove any existing (missing tables / damaged / older
        // version) file and its sidecars, then create from scratch.
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? fm.removeItem(atPath: path + suffix)
        }
        let fresh = try SQLiteDatabase(path: path)
        _ = try fresh.pragma("journal_mode", value: "WAL")
        _ = try fresh.pragma("foreign_keys", value: "ON")
        _ = try fresh.pragma("synchronous", value: "NORMAL")
        _ = try fresh.pragma("cache_size", value: "-65536")
        _ = try fresh.pragma("temp_store", value: "MEMORY")
        try fresh.executeScript(Self.schemaSQL)
        try fresh.setUserVersion(Self.schemaVersion)
        self.preservedOpened = preservingOpened
        return fresh
    }

    // MARK: - Scanning and extraction

    struct PendingRecord {
        var path: String
        var kind: String
        var title: String
        var body: String
        var modified: Double
        var hash: String
        var isPrivate: Bool
        var size: Int64
        var props: [(key: String, text: String?, number: Double?)] = []
        var links: [String] = []
    }

    struct FileFacts {
        var url: URL
        var path: String
        var size: Int64
        var modified: Date
    }

    /// Lists regular files under `root`, recursively. Skips dot
    /// folders/files, `Clipboard`, the managed index files, and all
    /// symlinks (a symlink is never followed, whether it points
    /// inside or outside the vault — following one could index
    /// files outside the vault or loop).
    func enumerateFiles(root: URL) -> [FileFacts] {
        let fm = FileManager.default
        var out: [FileFacts] = []
        func visit(_ dir: URL, prefix: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else { return }
            for name in names.sorted() {
                let rel = prefix.isEmpty ? name : prefix + "/" + name
                if IndexPathRules.isExcluded(relativePath: rel, databaseURL: databaseURL) { continue }
                let url = dir.appendingPathComponent(name)
                guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]) else { continue }
                if values.isSymbolicLink == true { continue }
                if values.isDirectory == true { visit(url, prefix: rel); continue }
                guard values.isRegularFile == true else { continue }
                out.append(FileFacts(
                    url: url, path: rel,
                    size: Int64(values.fileSize ?? 0),
                    modified: values.contentModificationDate ?? Date(timeIntervalSince1970: 0)
                ))
            }
        }
        visit(root.standardizedFileURL, prefix: "")
        return out
    }

    func resolvedPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    func fileFacts(url: URL, root: URL) -> FileFacts? {
        // Resolve symlinks on both sides: FSEvents reports the
        // resolved path (/private/var/…) while callers often pass
        // the unresolved one (/var/…).
        let rootPath = resolvedPath(root)
        let filePath = resolvedPath(url)
        guard filePath.hasPrefix(rootPath + "/") else { return nil }
        let rel = String(filePath.dropFirst(rootPath.count + 1))
        if IndexPathRules.isExcluded(relativePath: rel, databaseURL: databaseURL) { return nil }
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isSymbolicLink != true, values.isRegularFile == true else { return nil }
        return FileFacts(url: url, path: rel, size: Int64(values.fileSize ?? 0),
                         modified: values.contentModificationDate ?? Date(timeIntervalSince1970: 0))
    }

    func hash(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        // Table-driven hex: String(format:) per byte dominated the
        // 10,000-note build in a debug build.
        let digits: [UInt8] = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in hasher.finalize() {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0xF)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    func extract(_ facts: FileFacts, precomputedHash: String? = nil) async -> PendingRecord {
        let kind = IndexFileKind.kindString(forPath: facts.path)
        let baseName = (facts.path as NSString).lastPathComponent
        let nameWithoutExtension = (baseName as NSString).deletingPathExtension
        var record = PendingRecord(
            path: facts.path, kind: kind, title: nameWithoutExtension, body: "",
            modified: facts.modified.timeIntervalSince1970, hash: precomputedHash ?? hash(of: facts.url),
            isPrivate: false, size: facts.size
        )
        switch kind {
        case "note":
            let text = (try? String(contentsOf: facts.url, encoding: .utf8)) ?? ""
            let doc = MarkdownDocument(parsing: text)
            record.body = text
            if !doc.title.isEmpty { record.title = doc.title }
            record.isPrivate = NotePrivacy.isPrivate(doc)
            for key in doc.keys where key.lowercased() != "tags" && key.lowercased() != "tag" {
                for value in doc.list(for: key) {
                    record.props.append((key, value, Double(value)))
                }
            }
            // Same value as MarkdownDocument.tags, but computed with a
            // cached regex: doc.tags recompiles its pattern per note.
            let allTags = Self.allTags(of: doc)
            for tag in allTags {
                record.props.append(("tag", tag, nil))
            }
            for tag in doc.list(for: "tag") where !allTags.contains(tag) {
                record.props.append(("tag", tag, nil))
            }
            record.links = Self.wikiLinkTargets(in: doc.body)
        case "text", "code":
            record.body = (try? String(contentsOf: facts.url, encoding: .utf8)) ?? ""
        default:
            // Injected extractor (C16 readers plug in here later);
            // until then: name, size, kind only.
            record.body = (try? await extractor.text(for: facts.url, kind: kind)) ?? ""
        }
        return record
    }

    private static let wikiLinkRegex = try? NSRegularExpression(pattern: #"!?\[\[([^\]]+)\]\]"#)
    private static let inlineTagRegex = try? NSRegularExpression(pattern: #"(?:^|\s)#([A-Za-z][\w/-]*)"#)

    static func allTags(of doc: MarkdownDocument) -> [String] {
        var out = doc.list(for: "tags").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
        if let regex = inlineTagRegex {
            let ns = doc.body as NSString
            for match in regex.matches(in: doc.body, range: NSRange(location: 0, length: ns.length)) {
                out.append(ns.substring(with: match.range(at: 1)))
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    static func wikiLinkTargets(in body: String) -> [String] {
        guard let regex = wikiLinkRegex else { return [] }
        let ns = body as NSString
        var out: [String] = []
        var seen = Set<String>()
        for match in regex.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            var target = ns.substring(with: match.range(at: 1))
            if let pipe = target.firstIndex(of: "|") { target = String(target[..<pipe]) }
            if let hash = target.firstIndex(of: "#") { target = String(target[..<hash]) }
            target = target.trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty, seen.insert(target).inserted else { continue }
            out.append(target)
        }
        return out
    }

    // MARK: - Applying changes

    struct StoredRow { var size: Int64; var modified: Double; var hash: String }

    func storedRows(_ db: SQLiteDatabase) throws -> [String: StoredRow] {
        var out: [String: StoredRow] = [:]
        for row in try db.query("SELECT path, size, modified, hash FROM item") {
            guard let p = row.text(at: 0) else { continue }
            out[p] = StoredRow(size: row.int(at: 1) ?? -1, modified: row.double(at: 2) ?? 0, hash: row.text(at: 3) ?? "")
        }
        return out
    }

    /// Applies upserts, stat-only touches, and deletions in one
    /// transaction. `opened` is preserved on rename-free updates and
    /// restored from a replaced file by path.
    func applyChanges(_ db: SQLiteDatabase, upserts: [PendingRecord],
                      touches: [(path: String, size: Int64, modified: Double)],
                      deletions: [String]) throws {
        if upserts.isEmpty, touches.isEmpty, deletions.isEmpty { return }
        try db.transaction { db in
            for path in deletions {
                _ = try db.execute("DELETE FROM item WHERE path = ?", bindings: [.text(path)])
            }
            for touch in touches {
                _ = try db.execute("UPDATE item SET size = ?, modified = ? WHERE path = ?",
                                   bindings: [.int(touch.size), .double(touch.modified), .text(touch.path)])
            }
            for record in upserts {
                let preserved = preservedOpened[record.path]
                guard let id = try db.query(
                    """
                    INSERT INTO item(path, kind, title, body, modified, opened, hash, private, size)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET
                      kind = excluded.kind, title = excluded.title, body = excluded.body,
                      modified = excluded.modified, hash = excluded.hash,
                      private = excluded.private, size = excluded.size,
                      opened = coalesce(item.opened, excluded.opened)
                    RETURNING id
                    """,
                    bindings: [
                        .text(record.path), .text(record.kind), .text(record.title),
                        .text(record.body), .double(record.modified),
                        preserved.map(SQLiteValue.double) ?? .null,
                        .text(record.hash), .int(record.isPrivate ? 1 : 0), .int(record.size),
                    ]
                ).first?.int(at: 0) else { continue }
                _ = try db.execute("DELETE FROM prop WHERE item = ?", bindings: [.int(id)])
                _ = try db.execute("DELETE FROM link WHERE source = ?", bindings: [.int(id)])
                for prop in record.props {
                    _ = try db.execute(
                        "INSERT INTO prop(item, key, text, number) VALUES(?, ?, ?, ?)",
                        bindings: [.int(id), .text(prop.key),
                                   prop.text.map(SQLiteValue.text) ?? .null,
                                   prop.number.map(SQLiteValue.double) ?? .null]
                    )
                }
                for target in record.links {
                    _ = try db.execute("INSERT INTO link(source, target) VALUES(?, ?)",
                                       bindings: [.int(id), .text(target)])
                }
            }
        }
        for record in upserts { preservedOpened[record.path] = nil }
    }

    // MARK: - Public indexing API

    /// Full scan. Unchanged files are skipped by size, then
    /// modification time, then hash; vanished files are removed.
    @discardableResult
    public func rebuild(vaultRoot: URL) async throws -> IndexStats {
        let db = try ensureOpen()
        var stats = IndexStats()
        let files = enumerateFiles(root: vaultRoot)
        stats.scanned = files.count
        let stored = try storedRows(db)
        let seenPaths = Set(files.map(\.path))
        var upserts: [PendingRecord] = []
        var touches: [(path: String, size: Int64, modified: Double)] = []
        for facts in files {
            if let row = stored[facts.path], row.size == facts.size, row.modified == facts.modified.timeIntervalSince1970 {
                stats.skippedUnchanged += 1
                continue
            }
            let h = hash(of: facts.url)
            if let row = stored[facts.path], !row.hash.isEmpty, row.hash == h {
                touches.append((facts.path, facts.size, facts.modified.timeIntervalSince1970))
                stats.skippedUnchanged += 1
                continue
            }
            upserts.append(await extract(facts, precomputedHash: h))
        }
        let deletions = stored.keys.filter { !seenPaths.contains($0) }
        stats.removed = deletions.count
        stats.indexed = upserts.count
        try applyChanges(db, upserts: upserts, touches: touches, deletions: deletions)
        return stats
    }

    /// Indexes one file (or removes it when it no longer exists or
    /// is excluded). Returns true when the index changed.
    @discardableResult
    public func indexFile(url: URL, vaultRoot: URL) async throws -> Bool {
        let db = try ensureOpen()
        guard let facts = fileFacts(url: url, root: vaultRoot) else {
            // Gone, a symlink, outside the vault, or excluded:
            // make sure no stale row survives for its relative path.
            let rootPath = resolvedPath(vaultRoot)
            let filePath = resolvedPath(url)
            if filePath.hasPrefix(rootPath + "/") {
                let rel = String(filePath.dropFirst(rootPath.count + 1))
                let n = try db.execute("DELETE FROM item WHERE path = ?", bindings: [.text(rel)])
                return n > 0
            }
            return false
        }
        let stored = try storedRows(db)[facts.path]
        // No size+mtime early-out here: FSEvents calls this precisely
        // because the file changed, and a same-size rewrite within one
        // timestamp tick must still be picked up. The hash decides.
        let record = await extract(facts)
        if let stored, stored.hash == record.hash, !record.hash.isEmpty {
            try applyChanges(db, upserts: [], touches: [(facts.path, facts.size, facts.modified.timeIntervalSince1970)], deletions: [])
            return false
        }
        try applyChanges(db, upserts: [record], touches: [], deletions: [])
        return true
    }

    /// Removes one vault-relative path from the index.
    @discardableResult
    public func removeFile(path: String) async throws -> Bool {
        let db = try ensureOpen()
        return try db.execute("DELETE FROM item WHERE path = ?", bindings: [.text(path)]) > 0
    }

    /// Records that the owner opened `path` (vault-relative).
    public func markOpened(path: String, at date: Date = Date()) async throws {
        let db = try ensureOpen()
        _ = try db.execute("UPDATE item SET opened = ? WHERE path = ?",
                           bindings: [.double(date.timeIntervalSince1970), .text(path)])
    }

    /// Closes the underlying connection.
    public func close() { db?.close(); db = nil; validated = false }

    // MARK: - Queries (every one takes includePrivate, no default)

    private let itemColumns = "i.path, i.kind, i.title, i.modified, i.opened, i.private, i.size"

    func item(from row: SQLiteRow, offset: Int = 0) -> IndexedItem {
        IndexedItem(
            path: row.text(at: offset) ?? "",
            kind: row.text(at: offset + 1) ?? "",
            title: row.text(at: offset + 2) ?? "",
            modified: Date(timeIntervalSince1970: row.double(at: offset + 3) ?? 0),
            opened: row.double(at: offset + 4).map { Date(timeIntervalSince1970: $0) },
            isPrivate: row.int(at: offset + 5) != 0,
            size: row.int(at: offset + 6) ?? 0
        )
    }

    /// Filter fragments (`type:`/`project:`/…) plus their bindings,
    /// in SQL appearance order.
    func filterSQL(_ filters: [IndexQuery.Filter]) -> (String, [SQLiteValue]) {
        var sql = ""
        var bindings: [SQLiteValue] = []
        for filter in filters {
            switch filter.key {
            case "type":
                sql += " AND lower(i.kind) = lower(?)"
                bindings.append(.text(filter.value))
            case "tag":
                let tag = filter.value.hasPrefix("#") ? String(filter.value.dropFirst()) : filter.value
                sql += " AND EXISTS (SELECT 1 FROM prop p WHERE p.item = i.id AND lower(p.key) = 'tag' AND lower(coalesce(p.text, '')) = lower(?))"
                bindings.append(.text(tag))
            default:
                sql += " AND EXISTS (SELECT 1 FROM prop p WHERE p.item = i.id AND lower(p.key) = lower(?) AND lower(coalesce(p.text, '')) = lower(?))"
                bindings.append(.text(filter.key))
                bindings.append(.text(filter.value))
            }
        }
        return (sql, bindings)
    }

    static func likePrefixPattern(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
    }

    /// Search as you type. Every typed word is quoted for FTS5, so
    /// hostile text (`*`, `NEAR`, `-`, unbalanced parens, emoji)
    /// reads as literal words and never throws. Terms with no
    /// letter or digit (pure punctuation/emoji) match nothing and
    /// are dropped rather than handed to FTS5. Order: exact title,
    /// then title-starts-with, then text match (bm25); most recent
    /// wins ties.
    public func search(query text: String, includePrivate: Bool, limit: Int = 20) throws -> [SearchHit] {
        let db = try ensureOpen()
        let parsed = IndexQuery.parse(text)
        let usableTerms = parsed.terms.filter { $0.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }
        guard !usableTerms.isEmpty || !parsed.filters.isEmpty else { return [] }
        let (filterFrag, filterBindings) = filterSQL(parsed.filters)
        let privateBinding = SQLiteValue.int(includePrivate ? 1 : 0)
        if usableTerms.isEmpty {
            let sql = """
            SELECT \(itemColumns) FROM item i
             WHERE (? <> 0 OR i.private = 0)\(filterFrag)
             ORDER BY coalesce(i.opened, i.modified) DESC, i.id
             LIMIT ?
            """
            let rows = try db.query(sql, bindings: [privateBinding] + filterBindings + [.int(Int64(limit))])
            return rows.map { SearchHit(item: item(from: $0)) }
        }
        let match = usableTerms.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
            .joined(separator: " ")
        let freeText = usableTerms.joined(separator: " ")
        let sql = """
        SELECT \(itemColumns), snippet(item_fts, 1, '\u{1}', '\u{2}', '…', 12)
          FROM item_fts f JOIN item i ON i.id = f.rowid
         WHERE item_fts MATCH ? AND (? <> 0 OR i.private = 0)\(filterFrag)
         ORDER BY
           CASE WHEN lower(i.title) = lower(?) THEN 0
                WHEN lower(i.title) LIKE lower(?) ESCAPE '\\' THEN 1
                ELSE 2 END,
           bm25(item_fts, 8.0, 1.0),
           coalesce(i.opened, i.modified) DESC, i.id
         LIMIT ?
        """
        let bindings: [SQLiteValue] = [.text(match), privateBinding] + filterBindings +
            [.text(freeText), .text(Self.likePrefixPattern(freeText)), .int(Int64(limit))]
        let rows = try db.query(sql, bindings: bindings)
        return rows.map { row in
            let rawSnippet = row.text(at: 7) ?? ""
            let (clean, ranges) = Self.stripSnippetMarkers(rawSnippet)
            return SearchHit(item: item(from: row), snippet: clean, matches: ranges)
        }
    }

    /// Strips the snippet markers, reporting match ranges as
    /// character offsets into the cleaned snippet.
    static func stripSnippetMarkers(_ raw: String) -> (String, [SnippetMatch]) {
        var clean = ""
        var ranges: [SnippetMatch] = []
        var matchStart: Int?
        var charCount = 0
        for ch in raw {
            if ch == "\u{1}" {
                matchStart = charCount
            } else if ch == "\u{2}" {
                if let s = matchStart { ranges.append(SnippetMatch(location: s, length: charCount - s)) }
                matchStart = nil
            } else {
                clean.append(ch)
                charCount += 1
            }
        }
        return (clean, ranges)
    }

    /// Recent items grouped Today / Yesterday / This week / month.
    /// Calendar (with its time zone, or the passed `timeZone`) and
    /// `now` are caller-supplied so grouping is testable.
    public func recentItems(includePrivate: Bool, limit: Int = 200,
                            calendar: Calendar, timeZone: TimeZone, now: Date = Date()) throws -> [RecentSection] {
        let db = try ensureOpen()
        let rows = try db.query(
            "SELECT \(itemColumns) FROM item i WHERE (? <> 0 OR i.private = 0) ORDER BY coalesce(i.opened, i.modified) DESC, i.id LIMIT ?",
            bindings: [.int(includePrivate ? 1 : 0), .int(Int64(limit))]
        )
        var cal = calendar
        cal.timeZone = timeZone
        let todayStart = cal.startOfDay(for: now)
        let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
        var weekStart = todayStart
        if let interval = cal.dateInterval(of: .weekOfYear, for: now) { weekStart = interval.start }
        let monthFormatter = DateFormatter()
        monthFormatter.calendar = cal
        monthFormatter.timeZone = timeZone
        monthFormatter.locale = Locale(identifier: "en_US_POSIX")
        monthFormatter.dateFormat = "LLLL yyyy"
        var sections: [RecentSection] = []
        func append(_ name: String, _ item: IndexedItem) {
            if let last = sections.indices.last, sections[last].name == name {
                sections[last].items.append(item)
            } else {
                sections.append(RecentSection(name: name, items: [item]))
            }
        }
        for row in rows {
            let item = self.item(from: row)
            let date = cal.startOfDay(for: item.recency)
            switch date {
            case todayStart: append("Today", item)
            case yesterdayStart: append("Yesterday", item)
            default:
                if date >= weekStart && date < todayStart { append("This week", item) }
                else { append(monthFormatter.string(from: item.recency), item) }
            }
        }
        return sections
    }

    /// Raw wikilink targets written in the note at `path`
    /// (alias/anchor stripped, as stored). Empty when the note is
    /// private and `includePrivate` is false.
    public func linksOut(of path: String, includePrivate: Bool) throws -> [String] {
        let db = try ensureOpen()
        let rows = try db.query(
            """
            SELECT l.target FROM link l JOIN item i ON i.id = l.source
             WHERE i.path = ? AND (? <> 0 OR i.private = 0) ORDER BY l.target
            """,
            bindings: [.text(path), .int(includePrivate ? 1 : 0)]
        )
        return rows.compactMap { $0.text(at: 0) }
    }

    /// Vault-relative paths of notes linking to `path`. A link
    /// matches the full path, the path without extension, or the
    /// file name without extension.
    public func linksIn(to path: String, includePrivate: Bool) throws -> [String] {
        let db = try ensureOpen()
        let noExt = (path as NSString).deletingPathExtension
        let baseNoExt = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let rows = try db.query(
            """
            SELECT DISTINCT i.path FROM link l JOIN item i ON i.id = l.source
             WHERE l.target IN (?, ?, ?) AND (? <> 0 OR i.private = 0) ORDER BY i.path
            """,
            bindings: [.text(path), .text(noExt), .text(baseNoExt), .int(includePrivate ? 1 : 0)]
        )
        return rows.compactMap { $0.text(at: 0) }
    }

    /// Items whose property `key` has text value `value`
    /// (case-insensitive), most recent first.
    public func items(property key: String, equals value: String,
                      includePrivate: Bool, limit: Int = 200) throws -> [IndexedItem] {
        let db = try ensureOpen()
        let rows = try db.query(
            """
            SELECT \(itemColumns) FROM item i
              JOIN prop p ON p.item = i.id
             WHERE lower(p.key) = lower(?) AND lower(coalesce(p.text, '')) = lower(?)
               AND (? <> 0 OR i.private = 0)
             ORDER BY coalesce(i.opened, i.modified) DESC, i.id LIMIT ?
            """,
            bindings: [.text(key), .text(value), .int(includePrivate ? 1 : 0), .int(Int64(limit))]
        )
        return rows.map { item(from: $0) }
    }
}
