import ContextDomain
import ContextSQLite
import ContextVault
import Darwin
import Foundation

/// Searches the index. Never creates, updates, repairs or deletes it, so any
/// number of processes can read while the app writes.
///
/// Every call can throw `IndexError`. The caller then searches the files
/// themselves, for example with `NoteSearch`.
///
/// `includePrivate: false` means the answer is for an AI. Then each file is
/// read again just before it is returned, and it is left out if it is private
/// now, can't be read, or matches only in words the person marked "leave out".
/// `true` is for the person's own screen only.
public actor IndexReader {
    private let databaseURL: URL
    private let folder: VaultFolder
    private let registry: DocumentRegistry
    private let extractor: IndexExtractor
    private let companions: CompanionStore
    private var open: (db: SQLiteDatabase, file: IndexFile.Identity)?

    /// Its own thread, because every call waits for the disk.
    private let queue = DispatchSerialQueue(label: "context.index.reader", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// - Parameters:
    ///   - registry: the same one the index was built with.
    ///   - linkedFolders: linked vaults inside this one, so their companions
    ///     are looked for in the right place.
    public init(databaseURL: URL, vaultRoot: URL, registry: DocumentRegistry, linkedFolders: [URL] = []) {
        self.databaseURL = databaseURL
        self.registry = registry
        folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        extractor = IndexExtractor(registry: registry)
        companions = CompanionStore(base: BaseVault(root: vaultRoot), linkedFolders: linkedFolders)
    }

    /// Lets go of the file. The next call opens it again.
    public func close() {
        open?.db.close()
        open = nil
    }

    // MARK: - Opening

    /// Runs `body` on the index if it is there, whole, finished and ours.
    private func read<T: Sendable>(_ body: (SQLiteDatabase, VaultFolder.Root) throws -> T) throws -> T {
        let root = try folder.root()
        let path = databaseURL.path
        guard let file = IndexFile.Identity(path) else {
            close()
            throw IndexError.noIndex
        }
        // The app may have replaced a damaged index since the last call.
        if let open, open.file != file { close() }
        do {
            if let open { return try checked(open.db, root, body) }
            let db = try SQLiteDatabase(path: path, readOnly: true, busyTimeoutMs: 2_000)
            do {
                let result = try checked(db, root, body)
                open = (db, file)
                return result
            } catch let error as SQLiteError where error.code == 14 {
                db.close()
                return try readUnattended(path, root, body)
            } catch {
                db.close()
                throw error
            }
        } catch {
            if IndexFile.isDamage(error) { close() }
            throw IndexFile.translate(error)
        }
    }

    /// For an index nobody has open, in a folder we can't write to: SQLite
    /// wants its side files, and can't make them. It can read without them
    /// only if nobody writes, so check for that before and after.
    private func readUnattended<T>(
        _ path: String, _ root: VaultFolder.Root, _ body: (SQLiteDatabase, VaultFolder.Root) throws -> T
    ) throws -> T {
        func isUnattended() -> Bool { !FileManager.default.fileExists(atPath: path + "-wal") }
        guard isUnattended(), let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw IndexError.busy
        }
        let db = try SQLiteDatabase(path: "file:\(encoded)?immutable=1", readOnly: true)
        defer { db.close() }
        let result = Result { try checked(db, root, body) }
        guard isUnattended() else { throw IndexError.busy }
        return try result.get()
    }

    /// In one transaction, so the checks and the answer are about one moment.
    private func checked<T>(
        _ db: SQLiteDatabase, _ root: VaultFolder.Root, _ body: (SQLiteDatabase, VaultFolder.Root) throws -> T
    ) throws -> T {
        try db.transaction { db in
            let version = try db.userVersion()
            guard version <= IndexFile.schemaVersion else { throw IndexError.newerVersion }
            guard version == IndexFile.schemaVersion else { throw IndexError.notBuilt }
            guard let vault = try IndexFile.meta(.vault, db) else { throw IndexError.notBuilt }
            guard vault == root.key else { throw IndexError.otherVault }
            guard try IndexFile.meta(.complete, db) != nil else { throw IndexError.notBuilt }
            return try body(db, root)
        }
    }

    // MARK: - Search

    /// Files that may have to be read to fill one answer for an AI.
    private static let mostCandidates = 200

    /// Search as you type. An exact title comes first, then titles that start
    /// with the words, then the best match in the text; the most recent wins
    /// a tie. With filters only, the most recent first.
    public func search(query text: String, includePrivate: Bool, limit: Int = 20) async throws -> [SearchHit] {
        let query = IndexQuery.parse(text)
        let matcher = TextMatcher(terms: query.terms)
        // Words were typed, but none has a letter or digit to look for.
        guard query.terms.isEmpty || !matcher.isEmpty, !(matcher.isEmpty && query.filters.isEmpty) else { return [] }
        let limit = min(max(limit, 0), Self.mostCandidates)
        let (filters, values) = Self.sql(for: query.filters)
        let visible = "i.companion = 0 AND (? <> 0 OR i.hidden = 0)" + filters
        let shared: [SQLiteValue] = [.int(includePrivate ? 1 : 0)] + values
        let most = SQLiteValue.int(Int64(includePrivate ? limit : Self.mostCandidates))

        // Rank first, without the text. Only what is returned needs it.
        let (rows, bodies) = try read { db, _ -> ([Row], [String]) in
            if matcher.isEmpty {
                return (try db.query(
                    "SELECT \(Self.columns) FROM item i WHERE \(visible) ORDER BY coalesce(i.opened, i.modified) DESC, i.id LIMIT ?",
                    bindings: shared + [most]).map(Row.init), [])
            }
            let title = matcher.plainText
            let titleStart = title.replacing("\\", with: "\\\\").replacing("%", with: "\\%").replacing("_", with: "\\_") + "%"
            let rows = try db.query(
                """
                SELECT \(Self.columns) FROM item_fts f JOIN item i ON i.id = f.rowid
                 WHERE item_fts MATCH ? AND \(visible)
                 ORDER BY CASE WHEN lower(i.title) = lower(?) THEN 0
                               WHEN lower(i.title) LIKE lower(?) ESCAPE '\\' THEN 1 ELSE 2 END,
                          bm25(item_fts, 8.0, 1.0), coalesce(i.opened, i.modified) DESC, i.id
                 LIMIT ?
                """,
                bindings: [.text(matcher.ftsExpression)] + shared + [.text(title), .text(titleStart), most]).map(Row.init)
            guard includePrivate else { return (rows, []) }
            return (rows, try rows.map {
                try db.query("SELECT body FROM item WHERE path = ?", bindings: [.text($0.item.path)]).first?.text(at: 0) ?? ""
            })
        }

        if includePrivate {
            guard !matcher.isEmpty else { return rows.map { SearchHit(item: $0.item) } }
            return zip(rows, bodies).map { Self.hit($0.item, $1, matcher) }
        }
        var hits: [SearchHit] = []
        for row in rows {
            guard hits.count < limit else { break }
            try Task.checkCancellation()
            if let now = try await recheck(row), !now.isDifferent || now.record.answers(matcher, query.filters) {
                hits.append(Self.hit(now.item, now.record.body, matcher))
            }
        }
        return hits
    }

    private static func hit(_ item: IndexedItem, _ body: String, _ matcher: TextMatcher) -> SearchHit {
        guard !matcher.isEmpty else { return SearchHit(item: item) }
        let snippet = matcher.snippet(of: body)
        return SearchHit(item: item, snippet: snippet.text, matches: snippet.matches)
    }

    private static func sql(for filters: [IndexQuery.Filter]) -> (sql: String, values: [SQLiteValue]) {
        var sql = ""
        var values: [SQLiteValue] = []
        for filter in filters {
            if filter.key == "type" {
                sql += " AND i.kind = ?"
            } else {
                sql += " AND i.id IN (SELECT item FROM prop WHERE key = ? AND fold = ?)"
                values.append(.text(filter.key))
            }
            values.append(.text(IndexExtractor.filterValue(filter)))
        }
        return (sql, values)
    }

    // MARK: - Rows

    private static let columns = "i.path, i.kind, i.title, i.modified, i.opened, i.hidden, i.size, i.hash"

    private struct Row: Sendable {
        let item: IndexedItem
        let hash: String

        init(_ row: SQLiteRow) {
            item = IndexedItem(
                path: row.text(at: 0) ?? "",
                kind: row.text(at: 1) ?? "",
                title: row.text(at: 2) ?? "",
                modified: Date(timeIntervalSince1970: row.double(at: 3) ?? 0),
                opened: row.double(at: 4).map { Date(timeIntervalSince1970: $0) },
                isHiddenFromAI: row.int(at: 5) != 0,
                size: row.int(at: 6) ?? 0)
            hash = row.text(at: 7) ?? ""
        }
    }

    // MARK: - For an AI

    private struct Rechecked {
        var item: IndexedItem
        /// What the AI may see of the file as it is now.
        var record: IndexRecord
        /// Not what the index searched, so the query must be tried again.
        var isDifferent: Bool
    }

    /// Reads the file again. Nil when an AI must not see it. Anything
    /// uncertain is a no.
    private func recheck(_ row: Row) async throws -> Rechecked? {
        let root = try folder.root()
        let path = row.item.path
        let url = root.url(path)
        // A folder on the way may have become a link out of the vault.
        guard !root.isExcluded(path), let real = VaultFolder.realPath(url.deletingLastPathComponent()),
              (real + "/").hasPrefix(root.path + "/"),
              case .record(var record) = try await extractor.read(path, at: url),
              !record.isHiddenFromAI, !record.isCompanion, !record.hash.isEmpty,
              let marks = marks(for: url, record)
        else { return nil }

        var isDifferent = record.hash != row.hash
        if !marks.ids.isEmpty {
            guard let opened = try? await registry.open(url), opened.file.hash == record.hash,
                  let text = try? opened.textForAI(leaving: marks) else { return nil }
            // The title, tags and links may come from a part that is left out.
            record.title = IndexRecord.plainName(path)
            record.body = text
            record.props = []
            record.links = IndexExtractor.links(in: text)
            isDifferent = true
        }
        var item = row.item
        item.kind = record.kind
        item.title = record.title
        item.modified = Date(timeIntervalSince1970: record.stamp.modified)
        item.size = record.stamp.size
        return Rechecked(item: item, record: record, isDifferent: isDifferent)
    }

    /// The person's marks for a file. Nil when they can't be relied on, or
    /// when the note that holds them is private.
    ///
    /// `CompanionStore.find` reads every note in the folder when a file has
    /// no companion, which is too slow for each hit. The index knows which
    /// notes are companions, so it is asked instead.
    private func marks(for url: URL, _ record: IndexRecord) -> LeaveOut? {
        guard let place = try? companions.location(for: url) else { return nil }
        var info = stat()
        if lstat(place.path, &info) == 0 {
            do {
                switch try companions.find(for: url, fileHash: record.hash) {
                case .found(let companion):
                    guard !NotePrivacy.isPrivate(companion.document) else { return nil }
                    return LeaveOut(ids: companion.leaveOut, sourceHash: companion.sourceHash)
                case .none, .nameTaken: return .nothing
                case .movedFrom, .notFullyChecked: return nil
                }
            } catch { return nil }
        }
        guard errno == ENOENT || errno == ENOTDIR else { return nil }
        // Marked under another name, and that file is gone. A damaged
        // companion can't say which file it is for, so it counts for its folder.
        let candidates = try? read { db, root in
            let folder = place.deletingLastPathComponent().path
            return try db.query(
                "SELECT path, companion_of FROM item WHERE companion = 1 AND companion_of IN (?, '')", bindings: [.text(record.hash)]
            ).compactMap { row -> String? in
                guard let path = row.text(at: 0) else { return nil }
                let isHere = root.url(path).deletingLastPathComponent().path == folder
                return isHere || row.text(at: 1) != "" ? path : nil
            }
        }
        guard let candidates, let root = try? folder.root() else { return nil }
        let isMoved = candidates.contains { path in
            let source = root.url(String(path.dropLast(3)))
            let beside = url.deletingLastPathComponent().appendingPathComponent(source.lastPathComponent)
            return VaultFolder.info(source.path) == nil && VaultFolder.info(beside.path) == nil
        }
        return isMoved ? nil : .nothing
    }

    // MARK: - Lists

    /// Recent files under "Today", "Yesterday", "This week" and then months.
    public func recentItems(includePrivate: Bool, limit: Int = 200, calendar: Calendar, now: Date = Date()) async throws -> [RecentSection] {
        let items = try await list("", [], order: "coalesce(i.opened, i.modified) DESC, i.id", includePrivate, limit)
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let month = DateFormatter()
        month.calendar = calendar
        month.timeZone = calendar.timeZone
        month.locale = Locale(identifier: "en_US_POSIX")
        month.dateFormat = "LLLL yyyy"
        var sections: [RecentSection] = []
        for item in items {
            let day = calendar.startOfDay(for: item.recency)
            // A date in the future belongs with today.
            let name = day >= today ? "Today" : day == yesterday ? "Yesterday" : day >= week ? "This week" : month.string(from: item.recency)
            if sections.last?.name == name {
                sections[sections.count - 1].items.append(item)
            } else {
                sections.append(RecentSection(name: name, items: [item]))
            }
        }
        return sections
    }

    /// Files with this property value, most recent first. Case doesn't count.
    public func items(property key: String, equals value: String, includePrivate: Bool, limit: Int = 200) async throws -> [IndexedItem] {
        let filter = IndexQuery.Filter(key: key.lowercased(), value: value)
        let (sql, values) = Self.sql(for: [filter])
        return try await list(sql, values, order: "coalesce(i.opened, i.modified) DESC, i.id", includePrivate, limit) {
            $0.answers(TextMatcher(terms: []), [filter])
        }
    }

    /// Link targets as written in the file, without alias or heading.
    public func linksOut(of path: String, includePrivate: Bool) async throws -> [String] {
        if !includePrivate {
            let row = try read { db, _ in
                try db.query("SELECT \(Self.columns) FROM item i WHERE i.path = ? AND i.hidden = 0 AND i.companion = 0", bindings: [.text(path)])
            }.first.map(Row.init)
            guard let row, let now = try await recheck(row) else { return [] }
            return now.record.links.sorted()
        }
        return try read { db, _ in
            try db.query(
                "SELECT l.target FROM link l JOIN item i ON i.id = l.source WHERE i.path = ? ORDER BY l.target", bindings: [.text(path)]
            ).compactMap { $0.text(at: 0) }
        }
    }

    /// Paths of the notes that link to `path`, by its full path, the same
    /// without the extension, or its name alone.
    public func linksIn(to path: String, includePrivate: Bool) async throws -> [String] {
        let targets = [path, (path as NSString).deletingPathExtension, IndexRecord.plainName(path)]
        return try await list(
            " AND i.id IN (SELECT source FROM link WHERE target IN (?, ?, ?))", targets.map(SQLiteValue.text),
            order: "i.path", includePrivate, 1_000
        ) { !$0.links.allSatisfy { !targets.contains($0) } }.map(\.path)
    }

    private func list(
        _ filter: String, _ values: [SQLiteValue], order: String, _ includePrivate: Bool, _ limit: Int,
        stillFits: (IndexRecord) -> Bool = { _ in true }
    ) async throws -> [IndexedItem] {
        let rows = try read { db, _ in
            try db.query(
                "SELECT \(Self.columns) FROM item i WHERE i.companion = 0 AND (? <> 0 OR i.hidden = 0)\(filter) ORDER BY \(order) LIMIT ?",
                bindings: [.int(includePrivate ? 1 : 0)] + values + [.int(Int64(max(limit, 0)))])
        }.map(Row.init)
        if includePrivate { return rows.map(\.item) }
        var items: [IndexedItem] = []
        for row in rows {
            if let now = try await recheck(row), !now.isDifferent || stillFits(now.record) { items.append(now.item) }
        }
        return items
    }
}
