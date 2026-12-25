import ContextDomain
import ContextSQLite
import ContextVault
import Darwin
import Foundation
import Synchronization

/// Searches the index. Never creates, updates, repairs or deletes it, so any
/// number of processes can read while the app writes.
///
/// Every call can throw `IndexError`. The caller then searches the files
/// themselves, for example with `NoteSearch`.
///
/// `includePrivate: false` means the answer is for an AI. Then each file is
/// looked at again just before it is returned, and read again if anything
/// about it changed. It is left out if it is private now, can't be read, or
/// matches only in words the person marked "leave out". What the person keeps
/// from AIs by a tag or a folder is asked anew for each call, so a changed list
/// counts at once and no index has to follow it. `true` is for the person's own
/// screen only.
///
/// To stop a search that is no longer wanted, cancel the task that waits for
/// it. That stops the query itself.
///
/// Known limits:
/// - Words inside a run of Chinese or Japanese text are found only from the
///   start of the run.
/// - `ø` and `ß` are letters of their own: "o" doesn't find "ø".
/// - Hebrew and Arabic are kept, and shown, without their vowel marks.
/// - A folder named `index.sqlite.lock` beside the index keeps it from being
///   written.
public actor IndexReader {
    private let databaseURL: URL
    private let folder: VaultFolder
    private let registry: DocumentRegistry
    private let extractor: IndexExtractor
    private let companions: CompanionStore
    let vault: BaseVault
    private var open: (db: SQLiteDatabase, file: IndexFile.Identity)?
    /// Files read again for an AI, so a marked one is not read for every
    /// search. Good for as long as neither it nor its companion changes.
    private var known: [String: (file: String, companion: String, shown: Shown)] = [:]
    /// The list that `known` was made with.
    private var knownFor = HiddenFromAIs.onlyPrivate
    private var knownBytes = 0
    /// An AI gets what was found by then.
    private let timeLimit: Duration
    /// How long to wait for a lock.
    private let busyTimeoutMs: Int32

    /// Its own thread, because every call waits for the disk.
    private let queue = DispatchSerialQueue(label: "context.index.reader", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// - Parameters:
    ///   - registry: the same one the index was built with.
    ///   - linkedFolders: linked vaults inside this one, so their companions
    ///     are looked for in the right place.
    ///   - hiddenList: what the person keeps from AIs.
    public init(databaseURL: URL, vaultRoot: URL, registry: DocumentRegistry, linkedFolders: [URL] = [], hiddenList: HiddenList = .standard) {
        self.init(databaseURL: databaseURL, vaultRoot: vaultRoot, registry: registry, linkedFolders: linkedFolders, hiddenList: hiddenList, timeLimit: .seconds(2))
    }

    init(databaseURL: URL, vaultRoot: URL, registry: DocumentRegistry, linkedFolders: [URL] = [], hiddenList: HiddenList = .standard, timeLimit: Duration, busyTimeoutMs: Int32 = 2_000) {
        self.databaseURL = databaseURL
        self.registry = registry
        self.timeLimit = timeLimit
        self.busyTimeoutMs = busyTimeoutMs
        folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        extractor = IndexExtractor(registry: registry)
        vault = BaseVault(root: vaultRoot, hiddenList: hiddenList)
        companions = CompanionStore(base: vault, linkedFolders: linkedFolders)
    }

    /// Lets go of the file. The next call opens it again.
    public func close() {
        open?.db.close()
        open = nil
    }

    // MARK: - One call

    /// What one call needs all along, and the way to stop it.
    final class Call: Sendable {
        let root: VaultFolder.Root
        private let state = Mutex<(isCancelled: Bool, db: SQLiteDatabase?)>((false, nil))

        init(root: VaultFolder.Root) { self.root = root }

        /// Only the query of this call: another may have the next turn.
        func cancel() {
            state.withLock {
                $0.isCancelled = true
                $0.db?.cancel()
            }
        }

        fileprivate func run<T>(on db: SQLiteDatabase, _ body: () throws -> T) throws -> T {
            try state.withLock {
                if $0.isCancelled { throw CancellationError() }
                $0.db = db
            }
            defer { state.withLock { $0.db = nil } }
            do { return try body() } catch SQLiteError.interrupted { throw CancellationError() }
        }
    }

    func call<T: Sendable>(_ body: (Call) async throws -> T) async throws -> T {
        let call = Call(root: try folder.root())
        return try await withTaskCancellationHandler { try await body(call) } onCancel: { call.cancel() }
    }

    // MARK: - Opening

    /// Runs `body` on the index if it is there, whole, finished and ours.
    func read<T: Sendable>(_ call: Call, _ body: (SQLiteDatabase) throws -> T) throws -> T {
        let path = databaseURL.path
        guard let file = IndexFile.Identity(path) else {
            close()
            throw IndexError.noIndex
        }
        // The app may have replaced a damaged index since the last call.
        if let open, open.file != file { close() }
        do {
            if let open { return try checked(open.db, call, body) }
            let db = try SQLiteDatabase(path: path, readOnly: true, busyTimeoutMs: busyTimeoutMs)
            do {
                let result = try checked(db, call, body)
                open = (db, file)
                return result
            } catch let error as SQLiteError where error.code == 14 {
                db.close()
                return try readUnattended(path, call, body)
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
        _ path: String, _ call: Call, _ body: (SQLiteDatabase) throws -> T
    ) throws -> T {
        func isUnattended() -> Bool { !FileManager.default.fileExists(atPath: path + "-wal") }
        guard isUnattended(), let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw IndexError.busy
        }
        let db = try SQLiteDatabase(path: "file:\(encoded)?immutable=1", readOnly: true)
        defer { db.close() }
        let result = Result { try checked(db, call, body) }
        guard isUnattended() else { throw IndexError.busy }
        return try result.get()
    }

    /// In one transaction, so the checks and the answer are about one moment.
    private func checked<T>(
        _ db: SQLiteDatabase, _ call: Call, _ body: (SQLiteDatabase) throws -> T
    ) throws -> T {
        try call.run(on: db) { try db.transaction { db in
            let version = try db.userVersion()
            guard version <= IndexFile.schemaVersion else { throw IndexError.newerVersion }
            guard version == IndexFile.schemaVersion else { throw IndexError.notBuilt }
            guard let vault = try IndexFile.meta(.vault, db) else { throw IndexError.notBuilt }
            guard vault == call.root.key else { throw IndexError.otherVault }
            guard try IndexFile.meta(.complete, db) != nil else { throw IndexError.notBuilt }
            // Made by other rules about what is private. The app reads
            // everything again when it starts.
            guard try IndexFile.meta(.contents, db)?.hasPrefix("\(IndexExtractor.version).") == true else { throw IndexError.notBuilt }
            return try body(db)
        } }
    }

    // MARK: - Search

    /// Search as you type. An exact title comes first, then titles that start
    /// with the words, then the best match in the text; the most recent wins
    /// a tie. With filters only, the most recent first.
    /// - Parameter aiKinds: only files that are for the person's AIs in one
    ///   of these kinds. Nil is no limit; an empty set matches nothing. With
    ///   it, an empty query lists everything of those kinds, newest first.
    public func search(query text: String, includePrivate: Bool, limit: Int = 20, aiKinds: Set<AIFileKind>? = nil) async throws -> [SearchHit] {
        if let aiKinds, aiKinds.isEmpty { return [] }
        let query = IndexQuery.parse(text)
        let matcher = TextMatcher(terms: query.terms)
        // Words were typed, but none has a letter or digit to look for.
        let hasKindFilter = !(aiKinds?.isEmpty ?? true)
        guard query.terms.isEmpty || !matcher.isEmpty, !(matcher.isEmpty && query.filters.isEmpty && !hasKindFilter) else { return [] }
        let (filters, values) = Self.sql(for: query.filters)
        let (aiSQL, aiValues) = Self.aiKindSQL(aiKinds)
        return try await call { call in
            let found = try await find(call, includePrivate: includePrivate, limit: min(limit, 200)) { db, most in
                if matcher.isEmpty { return try Self.recent(db, filters + aiSQL, values + aiValues, includePrivate, most) }
                let title = matcher.foldedText
                return try db.query(
                    """
                    SELECT \(Self.columns) FROM item_fts f JOIN item i ON i.id = f.rowid
                     WHERE item_fts MATCH ? AND i.companion = 0 AND (? <> 0 OR i.hidden = 0)\(filters)\(aiSQL)
                     ORDER BY CASE WHEN i.title_fold = ? THEN 0 WHEN i.title_fold >= ? AND i.title_fold < ? THEN 1 ELSE 2 END,
                              bm25(item_fts, 8.0, 4.0, 1.0), coalesce(i.opened, i.modified) DESC, i.id
                     LIMIT ?
                    """,
                    bindings: [.text(matcher.ftsExpression), .int(includePrivate ? 1 : 0)] + values + aiValues
                        + [.text(title), .text(title), .text(title + "\u{10FFFF}"), .int(most)])
            } stillFits: { $0.answers(matcher, query.filters, aiKinds: aiKinds) }
            guard !matcher.isEmpty else { return found.map { SearchHit(item: $0.item) } }

            // Only what is returned needs its text.
            let bodies = try read(call) { db in
                try found.map { shown -> String? in
                    if let record = shown.record { return record.body }
                    return try db.query(
                        "SELECT t.body FROM item i JOIN item_text t ON t.id = i.id WHERE i.path = ? AND (? <> 0 OR i.stamp = ?)",
                        bindings: [.text(shown.item.path), .int(includePrivate ? 1 : 0), .text(shown.stamp)]).first?.text(at: 0)
                }
            }
            var hits: [SearchHit] = []
            for (var shown, var body) in zip(found, bodies) {
                if body == nil, !includePrivate {
                    // Stored anew since it was ranked. An AI only gets the
                    // version that was checked, so read that from the file.
                    guard let now = try await reread(shown.item, call), let record = now.record, record.answers(matcher, query.filters, aiKinds: aiKinds)
                    else { continue }
                    (shown, body) = (now, record.body)
                }
                let snippet = matcher.snippet(of: body ?? "")
                hits.append(SearchHit(item: shown.item, snippet: snippet.text, matches: snippet.matches))
            }
            return hits
        }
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

    /// The SQL for "only these AI kinds", in a fixed order. Nil or empty
    /// kinds add nothing; callers treat an empty set as matching nothing.
    static func aiKindSQL(_ kinds: Set<AIFileKind>?) -> (sql: String, values: [SQLiteValue]) {
        guard let kinds, !kinds.isEmpty else { return ("", []) }
        let sorted = kinds.sorted { $0.rawValue < $1.rawValue }
        return (" AND i.ai_kind IN (\(sorted.map { _ in "?" }.joined(separator: ", ")))", sorted.map { SQLiteValue.text($0.rawValue) })
    }

    // MARK: - Rows

    static let columns = "i.path, i.kind, i.title, i.modified, i.opened, i.hidden, i.size, i.hash, i.stamp, i.ai_kind"

    struct Row: Sendable {
        let item: IndexedItem
        let hash: String
        let stamp: String

        /// Of a file that must be read again.
        init(_ item: IndexedItem) { (self.item, hash, stamp) = (item, "", "") }

        init(_ row: SQLiteRow) {
            item = IndexedItem(
                path: row.text(at: 0) ?? "",
                kind: row.text(at: 1) ?? "",
                title: row.text(at: 2) ?? "",
                modified: Date(timeIntervalSince1970: row.double(at: 3) ?? 0),
                opened: row.double(at: 4).map { Date(timeIntervalSince1970: $0) },
                isHiddenFromAI: row.int(at: 5) != 0,
                size: row.int(at: 6) ?? 0,
                aiKind: row.text(at: 9).flatMap { AIFileKind(rawValue: $0) })
            hash = row.text(at: 7) ?? ""
            stamp = row.text(at: 8) ?? ""
        }
    }

    private static func recent(
        _ db: SQLiteDatabase, _ filter: String, _ values: [SQLiteValue], _ includePrivate: Bool, _ most: Int64
    ) throws -> [SQLiteRow] {
        try db.query(
            """
            SELECT \(columns) FROM item i WHERE i.companion = 0 AND (? <> 0 OR i.hidden = 0)\(filter)
             ORDER BY coalesce(i.opened, i.modified) DESC, i.id LIMIT ?
            """, bindings: [.int(includePrivate ? 1 : 0)] + values + [.int(most)])
    }

    /// The first `limit` files that may be shown.
    ///
    /// For an AI some may turn out to be hidden by now. Then it goes on with
    /// all the others, until there are enough or the time is up.
    private func find(
        _ call: Call, includePrivate: Bool, limit: Int,
        rows: (SQLiteDatabase, _ most: Int64) throws -> [SQLiteRow],
        stillFits: (IndexRecord) -> Bool
    ) async throws -> [Shown] {
        let limit = max(limit, 0)
        guard limit > 0 else { return [] }
        if includePrivate {
            return try read(call) { try rows($0, Int64(limit)) }.map(Row.init).map { Shown(item: $0.item, stamp: $0.stamp) }
        }
        let end = ContinuousClock.now.advanced(by: timeLimit)
        var found: [Shown] = []
        var seen = Set<String>()
        guard var checks = newChecks() else { return [] }
        // A little more than needed, then everything. -1 is no limit.
        for most in [Int64(limit) + 20, -1] {
            let page = try read(call) { try rows($0, most) }.map(Row.init)
            for (index, row) in page.enumerated() where seen.insert(row.item.path).inserted {
                try Task.checkCancellation()
                // Fifty at a time: one question to the index, not one a file.
                if checks.companions[row.hash] == nil {
                    try loadCompanions(of: page[index..<min(index + 50, page.count)].map(\.hash), call, &checks)
                }
                guard ContinuousClock.now < end else { return found }
                guard let shown = try await recheck(row, call, &checks) else { continue }
                if let record = shown.record, shown.isDifferent, !stillFits(record) { continue }
                found.append(shown)
                if found.count == limit { return found }
            }
            if page.count < most { break }
        }
        return found
    }

    // MARK: - For an AI

    private struct Shown: Sendable {
        var item: IndexedItem
        /// Of the version that was looked at.
        var stamp: String
        /// What may be seen of the file, if the index can't be used for it.
        var record: IndexRecord?
        /// `record` is not what the index searched, so the query must be
        /// tried again.
        var isDifferent = false
    }

    /// Looks at the file again. Nil when an AI must not see it. Anything
    /// uncertain is a no.
    private func recheck(_ row: Row, _ call: Call, _ checks: inout Checks) async throws -> Shown? {
        let root = call.root
        let path = row.item.path
        let url = root.url(path)
        // A folder on the way may have become a link out of the vault.
        let parent = (path as NSString).deletingLastPathComponent
        let isInside = checks.isInside[parent] ?? VaultFolder.realPath(root.url(parent)).map { ($0 + "/").hasPrefix(root.path + "/") } ?? false
        checks.isInside[parent] = isInside
        guard isInside, !root.isExcluded(path), let stamp = FileStamp.of(url)?.text,
              let place = companionPlace(for: url, in: parent, &checks) else { return nil }
        var info = stat()
        let hasCompanion = lstat(place.path, &info) == 0
        guard hasCompanion || errno == ENOENT || errno == ENOTDIR else { return nil }
        let companion = hasCompanion ? FileStamp(info).text : ""

        guard !checks.hidden.hides(at: url) else { return nil }
        // Not a byte has changed since the index judged it.
        if !hasCompanion, stamp == row.stamp, !row.hash.isEmpty {
            guard try !hasHiddenTag(path, at: url, call, checks.hidden), FileStamp.of(url)?.text == stamp else { return nil }
            return try isMarkedElsewhere(url, row.hash, place, call, &checks) ? nil : Shown(item: row.item, stamp: stamp)
        }
        if let known = known[path], known.file == stamp, known.companion == companion {
            return known.shown
        }
        var extractor = extractor
        extractor.hidden = checks.hidden
        guard case .record(let record) = try await extractor.read(path, at: url),
              !record.isHiddenFromAI, !record.isCompanion, !record.hash.isEmpty,
              let marks = try marks(for: url, record.hash, hasCompanion, place, call, &checks),
              let shown = await show(record, row, marks, at: url)
        else { return nil }
        // The companion was read after its stamp was taken, so it must still
        // be the same one to be remembered.
        if hasCompanion, record.stamp.text == stamp, FileStamp.of(place)?.text == companion {
            let bytes = shown.record?.body.utf8.count ?? 0
            if knownBytes + bytes > 32 * 1_048_576 { (known, knownBytes) = ([:], 0) }
            known[path] = (stamp, companion, shown)
            knownBytes += bytes
        }
        return shown
    }

    /// Nil when nobody knows what the person hid. Then an AI gets nothing.
    private func newChecks() -> Checks? {
        guard let hidden = try? vault.hiddenFromAIs() else { return nil }
        if hidden != knownFor { (known, knownBytes, knownFor) = ([:], 0, hidden) }
        return Checks(hidden: hidden)
    }

    /// The person's tags in a file that has not changed since it was indexed.
    /// A note is read again, because the index doesn't keep every byte of it.
    private func hasHiddenTag(_ path: String, at url: URL, _ call: Call, _ hidden: HiddenFromAIs) throws -> Bool {
        guard hidden.hasTags else { return false }
        guard let format = try? DocumentRecognizer.recognize(url).format else { return true }
        if IndexExtractor.isText(format) { return (try? Data(contentsOf: url)).map(hidden.hides(data:)) ?? true }
        let body = try read(call) { db in
            try db.query("SELECT t.body FROM item i JOIN item_text t ON t.id = i.id WHERE i.path = ?", bindings: [.text(path)]).first?.text(at: 0)
        }
        return body.map(hidden.hides(text:)) ?? true
    }

    /// Always from the file, not from the index.
    private func reread(_ item: IndexedItem, _ call: Call) async throws -> Shown? {
        guard var checks = newChecks() else { return nil }
        return try await recheck(Row(item), call, &checks)
    }

    private func show(_ record: IndexRecord, _ row: Row, _ marks: LeaveOut, at url: URL) async -> Shown? {
        var record = record
        if !marks.ids.isEmpty {
            guard let opened = try? await registry.open(url), opened.file.hash == record.hash,
                  let kept = try? opened.passagesForAI(leaving: marks),
                  let text = try? opened.textForAI(leaving: marks) else { return nil }
            // The title, kind, tags and links may come from a part that is
            // left out. A skill's name is its folder's, so it stays.
            record.aiKind = IndexExtractor.aiKind(path: record.path, of: opened.file.format == .markdown ? opened.passagesForPerson : [], kept: kept)
            record.title = IndexExtractor.skillFolder(record.path) ?? IndexRecord.plainName(record.path)
            record.body = text
            record.props = []
            record.links = IndexExtractor.links(in: text)
        }
        var item = row.item
        item.kind = record.kind
        item.aiKind = record.aiKind
        item.title = record.title
        item.modified = Date(timeIntervalSince1970: record.stamp.modified)
        item.size = record.stamp.size
        return Shown(item: item, stamp: record.stamp.text, record: record, isDifferent: !marks.ids.isEmpty || record.hash != row.hash)
    }

    /// The person's marks for a file. Nil when they can't be relied on, or
    /// when the note that holds them is hidden from AIs.
    ///
    /// `CompanionStore.find` reads every note in the folder when a file has
    /// no companion, which is too slow for each hit. The index knows which
    /// notes are companions, so it is asked instead.
    private func marks(for url: URL, _ hash: String, _ hasCompanion: Bool, _ place: URL, _ call: Call, _ checks: inout Checks) throws -> LeaveOut? {
        guard hasCompanion else { return try isMarkedElsewhere(url, hash, place, call, &checks) ? nil : .nothing }
        do {
            switch try companions.find(for: url, fileHash: hash) {
            case .found(let companion):
                guard !checks.hidden.hides(place, Data(companion.document.text.utf8)) else { return nil }
                return LeaveOut(ids: companion.leaveOut, sourceHash: companion.sourceHash)
            case .none: return .nothing
            case .nameTaken:
                // A note the person wrote by hand under that name. It may say
                // no more than "private". A folder says nothing.
                guard let info = VaultFolder.info(place.path) else { return nil }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: return .nothing
                case S_IFREG: return (try? Data(contentsOf: place)).map { checks.hidden.hides(place, $0) } ?? true ? nil : .nothing
                default: return nil
                }
            case .movedFrom, .notFullyChecked: return nil
            }
        } catch { return nil }
    }

    /// The same bytes were marked under another name, and that file is gone.
    /// A damaged companion can't say which file it is for, so it counts for
    /// its whole folder.
    private func isMarkedElsewhere(_ url: URL, _ hash: String, _ place: URL, _ call: Call, _ checks: inout Checks) throws -> Bool {
        if checks.companions[hash] == nil { try loadCompanions(of: [hash], call, &checks) }
        func isLost(_ path: String) -> Bool {
            let source = call.root.url(path).deletingPathExtension()
            let beside = url.deletingLastPathComponent().appendingPathComponent(source.lastPathComponent)
            return VaultFolder.info(source.path) == nil && VaultFolder.info(beside.path) == nil
        }
        if (checks.companions[hash] ?? []).contains(where: isLost) { return true }
        let folder = place.deletingLastPathComponent().path
        return (checks.companions[""] ?? []).contains { call.root.url($0).deletingLastPathComponent().path == folder && isLost($0) }
    }

    /// What is the same for many files of one answer.
    private struct Checks {
        let hidden: HiddenFromAIs
        /// Folders that are really in the vault.
        var isInside: [String: Bool] = [:]
        /// Where the companions of a folder's files are.
        var places: [String: URL] = [:]
        /// Companions by the hash of their file. Damaged ones are under "".
        var companions: [String: [String]] = [:]
    }

    private func loadCompanions(of hashes: [String], _ call: Call, _ checks: inout Checks) throws {
        let hashes = Array(Set(hashes + [""]))
        let marks = Array(repeating: "?", count: hashes.count).joined(separator: ", ")
        let rows = try read(call) { db in
            try db.query("SELECT companion_of, path FROM item WHERE companion = 1 AND companion_of IN (\(marks))", bindings: hashes.map(SQLiteValue.text))
        }
        for hash in hashes { checks.companions[hash] = [] }
        for row in rows { checks.companions[row.text(at: 0) ?? "", default: []].append(row.text(at: 1) ?? "") }
    }

    private func companionPlace(for url: URL, in folder: String, _ checks: inout Checks) -> URL? {
        // `CompanionStore` refuses some names. Plain ones are all fine.
        let name = url.lastPathComponent
        if let known = checks.places[folder], name.utf8.allSatisfy({ (0x20..<0x7F).contains($0) }) {
            return known.appendingPathComponent(name + ".md")
        }
        let place = try? companions.location(for: url)
        checks.places[folder] = place?.deletingLastPathComponent()
        return place
    }

    // MARK: - Lists

    /// Recent files under "Today", "Yesterday", "This week" and then months.
    public func recentItems(includePrivate: Bool, limit: Int = 200, calendar: Calendar, now: Date = Date()) async throws -> [RecentSection] {
        let items = try await list("", [], includePrivate, limit) { _ in true }
        return RecentSection.byDay(items, date: \.recency, calendar: calendar, now: now)
    }

    /// Files with this property value, most recent first. Case doesn't count.
    public func items(property key: String, equals value: String, includePrivate: Bool, limit: Int = 200) async throws -> [IndexedItem] {
        let filter = IndexQuery.Filter(key: key.lowercased(), value: value)
        let (sql, values) = Self.sql(for: [filter])
        return try await list(sql, values, includePrivate, limit) {
            $0.answers(TextMatcher(terms: []), [filter])
        }
    }

    /// Files that are for the person's AIs in one of these kinds, newest
    /// first. Nil means all five kinds together (the finder's "For my AIs");
    /// an empty set matches nothing. For an AI, private files are left out
    /// and each file is looked at again, exactly as in `search`.
    public func aiItems(includePrivate: Bool, limit: Int = 200, aiKinds: Set<AIFileKind>? = nil) async throws -> [IndexedItem] {
        if let aiKinds, aiKinds.isEmpty { return [] }
        let kinds = aiKinds ?? AIFileKind.all
        let (sql, values) = Self.aiKindSQL(kinds)
        return try await list(sql, values, includePrivate, limit) {
            $0.answers(TextMatcher(terms: []), [], aiKinds: kinds)
        }
    }

    /// Link targets as written in the file, without alias or heading. The
    /// words are the note's own, so nothing says whether a target exists or
    /// is private.
    public func linksOut(of path: String, includePrivate: Bool) async throws -> [String] {
        try await call { call in
            if includePrivate {
                return try read(call) { db in
                    try db.query(
                        "SELECT l.target FROM link l JOIN item i ON i.id = l.source WHERE i.path = ? ORDER BY l.target", bindings: [.text(path)]
                    ).compactMap { $0.text(at: 0) }
                }
            }
            let row = try read(call) { db in
                try db.query("SELECT \(Self.columns) FROM item i WHERE i.path = ? AND i.companion = 0 AND i.hidden = 0", bindings: [.text(path)])
            }.first.map(Row.init)
            guard let row else { return [] }
            return try await reread(row.item, call)?.record?.links.sorted() ?? []
        }
    }

    /// Paths of the notes that link to `path`, by its full path, the same
    /// without the extension, or its name alone. The answer is the same
    /// whether or not there is such a file.
    public func linksIn(to path: String, includePrivate: Bool) async throws -> [String] {
        let targets = [path, (path as NSString).deletingPathExtension, IndexRecord.plainName(path)]
        return try await list(
            " AND i.id IN (SELECT source FROM link WHERE target IN (?, ?, ?))", targets.map(SQLiteValue.text), includePrivate, 1_000
        ) { $0.links.contains { targets.contains($0) } }.map(\.path).sorted()
    }

    private func list(
        _ filter: String, _ values: [SQLiteValue], _ includePrivate: Bool, _ limit: Int, stillFits: (IndexRecord) -> Bool
    ) async throws -> [IndexedItem] {
        try await call { call in
            try await find(
                call, includePrivate: includePrivate, limit: limit,
                rows: { try Self.recent($0, filter, values, includePrivate, $1) }, stillFits: stillFits
            ).map(\.item)
        }
    }
}
