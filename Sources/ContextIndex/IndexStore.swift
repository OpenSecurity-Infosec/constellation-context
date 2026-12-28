import ContextDomain
import ContextSQLite
import ContextVault
import Darwin
import Foundation

/// Writes the index: a copy of what the vault's files say, for fast search.
/// The files are the truth and this can always be made again. Only the app
/// uses it; everything else reads with `IndexReader`.
///
/// Two of these may write at once, in one process or two. Each file is
/// checked again inside the transaction that stores it, so an old copy never
/// replaces a newer one, whoever read it first.
public actor IndexStore {
    private let databaseURL: URL
    private let folder: VaultFolder
    private let extractor: IndexExtractor
    private let readersVersion: Int
    /// How long to wait for another writer before saying `.busy`.
    private let patience: Duration
    private var open: (db: SQLiteDatabase, file: IndexFile.Identity, lock: WriterLock)?
    private var isClosed = false
    /// Files whose last read failed, and when to try again.
    private var failures: [String: (stamp: String, tries: Int, next: ContinuousClock.Instant)] = [:]
    /// Text was replaced or removed and may still be in the `-wal` file. True
    /// at the start, because the last run may have ended before it was gone.
    private var hasLeftovers = true

    private let queue = DispatchSerialQueue(label: "context.index.store", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// - Parameters:
    ///   - registry: the app passes `DocumentRegistry.context`.
    ///   - readersVersion: raise it when a reader is added or improved.
    ///     Every file is then read again at the next `rebuild`.
    public init(databaseURL: URL, vaultRoot: URL, registry: DocumentRegistry, readersVersion: Int = 1) {
        self.init(databaseURL: databaseURL, vaultRoot: vaultRoot, registry: registry, readersVersion: readersVersion, patience: .seconds(10))
    }

    init(databaseURL: URL, vaultRoot: URL, registry: DocumentRegistry, readersVersion: Int = 1, patience: Duration) {
        self.databaseURL = databaseURL
        self.patience = patience
        self.readersVersion = readersVersion
        folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        extractor = IndexExtractor(registry: registry)
    }

    /// In the app's own folder, outside every synced one.
    public static func defaultDatabaseURL() -> URL {
        let files = FileManager.default
        return (files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? files.temporaryDirectory)
            .appendingPathComponent("ConstellationContext/index.sqlite")
    }

    /// For good: anything still running stops instead of opening it again.
    public func close() {
        isClosed = true
        release()
    }

    private func release() {
        open?.db.close()
        open = nil
    }

    // MARK: - Opening

    private func database() throws -> SQLiteDatabase {
        guard !isClosed else { throw IndexError.closed }
        if let open {
            if IndexFile.Identity(databaseURL.path) == open.file { return open.db }
            // Someone deleted the file. Ours is a ghost no one else can see.
            release()
        }
        return try patiently {
            do {
                let lock = try WriterLock(beside: databaseURL, exclusive: false)
                let db = try prepared()
                guard let file = IndexFile.Identity(databaseURL.path) else { throw IndexError.busy }
                open = (db, file, lock)
                return db
            } catch { throw IndexFile.isDamage(error) ? error : IndexFile.translate(error) }
        }
    }

    /// Opened, with the right tables. Never touches a newer version.
    private func prepared() throws -> SQLiteDatabase {
        let db = try SQLiteDatabase(path: databaseURL.path, busyTimeoutMs: 500)
        do {
            guard try db.userVersion() <= IndexFile.schemaVersion else { throw IndexError.newerVersion }
            try db.pragma("journal_mode", value: "WAL")
            try db.pragma("synchronous", value: "NORMAL")
            try db.pragma("foreign_keys", value: "ON")
            // Deleted text is overwritten, not just marked as free space.
            try db.pragma("secure_delete", value: "ON")
            try db.pragma("cache_size", value: "-32768")
            try db.pragma("temp_store", value: "MEMORY")
            // An older index is not worth converting: it can be read again.
            try db.migrate(to: IndexFile.schemaVersion) { version, db in
                if version == IndexFile.schemaVersion - 1 { try IndexFile.makeTables(db) }
            }
            return db
        } catch {
            db.close()
            throw error
        }
    }

    /// Being busy passes. SQLite waits by itself for most locks, not for all.
    private func patiently<T>(_ body: () throws -> T) throws -> T {
        let end = ContinuousClock.now.advanced(by: patience)
        while true {
            do { return try body() } catch IndexError.busy where ContinuousClock.now < end { usleep(20_000) }
        }
    }

    private func write(_ body: (SQLiteDatabase) throws -> Void) throws {
        let db = try database()
        try patiently {
            do {
                try db.transaction { db in
                    // A newer Context may have made its own tables since this
                    // one opened the file. It would trust rows we store.
                    guard try db.userVersion() <= IndexFile.schemaVersion else { throw IndexError.newerVersion }
                    try body(db)
                }
            } catch { throw IndexFile.isDamage(error) ? error : IndexFile.translate(error) }
        }
    }

    // MARK: - Damage

    /// Replaces the file, but only after a check of its own says it is
    /// damaged, and only while no other process is writing to it.
    private func replaceIfDamaged() throws {
        release()
        try patiently {
            let lock = try WriterLock(beside: databaseURL, exclusive: true)
            defer { withExtendedLifetime(lock) {} }
            let path = databaseURL.path
            guard FileManager.default.fileExists(atPath: path) else { return }
            var opened: [IndexFile.Opened] = []
            do {
                let db = try SQLiteDatabase(path: path, busyTimeoutMs: 500)
                defer { db.close() }
                guard try Self.isDamaged(db) else { return }
                opened = IndexFile.openedTimes(db)
            } catch { throw IndexFile.translate(error) }
            for suffix in IndexFile.suffixes where suffix != ".lock" {
                guard unlink(path + suffix) == 0 || errno == ENOENT else { throw IndexError.notWritable }
            }
            do {
                let db = try prepared()
                defer { db.close() }
                try db.transaction { try IndexFile.keep(opened, $0) }
            } catch { throw IndexFile.translate(error) }
        }
    }

    /// Throws when it can't tell, for example because the file is busy.
    private static func isDamaged(_ db: SQLiteDatabase) throws -> Bool {
        do {
            let version = try db.userVersion()
            guard version <= IndexFile.schemaVersion else { throw IndexError.newerVersion }
            guard try db.quickCheckOK() else { return true }
            guard version == IndexFile.schemaVersion else { return false }
            // With a 1, also that the search table says what the texts say.
            try db.execute("INSERT INTO item_fts(item_fts, rank) VALUES('integrity-check', 1)")
            return false
        } catch where IndexFile.isDamage(error) { return true }
    }

    // MARK: - Indexing

    /// Makes the index match the vault. Reads only files that changed, so it
    /// is cheap to run at every launch. An index found to be damaged is replaced.
    ///
    /// Work is stored in small steps: a search can run at any moment, and
    /// after a crash the next scan goes on where this one stopped.
    ///
    /// - Parameter lookingForDamage: checks the whole file first, which takes
    ///   a while. Pass true after an `IndexReader` said `.damaged`.
    @discardableResult
    public func rebuild(lookingForDamage: Bool = false) async throws -> IndexStats {
        do {
            if lookingForDamage, try Self.isDamaged(try database()) { try replaceIfDamaged() }
            return try await scan()
        } catch where IndexFile.isDamage(error) {
            try replaceIfDamaged()
            do { return try await scan() } catch { throw IndexFile.translate(error) }
        } catch { throw IndexFile.translate(error) }
    }

    private func scan() async throws -> IndexStats {
        let root = try folder.root()
        let listing = try VaultFolder.list("", in: root)
        failures = [:]
        try claim(root, isEmpty: listing.files.isEmpty && listing.unlisted.isEmpty)
        let stored = try storedRows(in: "")
        let gone = Self.missing(from: listing, stored)
        var stats = try await apply(listing.files, stored, gone, root)
        stats.unlisted = listing.unlisted.sorted()
        let identity = root.identity
        try write { db in
            // Another store may have claimed it for another vault meanwhile.
            guard try IndexFile.meta(.vault, db) == root.key else { throw IndexError.otherVault }
            try IndexFile.setMeta(.folder, identity, db)
            try IndexFile.setMeta(.complete, "1", db)
        }
        return stats
    }

    /// Brings part of the index up to date. `paths` are vault-relative files
    /// or folders that may have changed, appeared, moved or gone. Throws
    /// `.notBuilt` or `.otherVault` when a `rebuild` is needed first.
    @discardableResult
    public func update(_ paths: some Collection<String> & Sendable) async throws -> IndexStats {
        do {
            let root = try folder.root()
            let db = try database()
            guard try IndexFile.meta(.complete, db) != nil else { throw IndexError.notBuilt }
            guard try IndexFile.meta(.vault, db) == root.key else { throw IndexError.otherVault }
            if paths.contains("") { return try await scan() }
            let changes = try changes(at: paths, in: root)
            var stats = try await apply(changes.files, changes.stored, changes.gone, root)
            stats.unlisted = changes.unlisted
            return stats
        } catch where IndexFile.isDamage(error) {
            try replaceIfDamaged()
            throw IndexError.notBuilt
        } catch { throw IndexFile.translate(error) }
    }

    /// Records that the person opened a file, even one not indexed yet.
    public func markOpened(path: String, at date: Date = Date()) throws {
        do {
            try write { db in
                let time = date.timeIntervalSince1970
                let known = try db.query("UPDATE item SET opened = ? WHERE path = ? RETURNING id", bindings: [.double(time), .text(path)])
                if known.isEmpty {
                    try IndexFile.keep([IndexFile.Opened(vault: try IndexFile.meta(.vault, db) ?? "", path: path, time: time)], db)
                }
            }
        } catch { throw IndexFile.translate(error) }
    }

    /// Makes sure the rows are of this vault and made by these readers.
    private func claim(_ root: VaultFolder.Root, isEmpty: Bool) throws {
        let contents = "\(IndexExtractor.version).\(readersVersion)"
        let configured = folder.configured
        let identity = root.identity
        try write { db in
            let vault = try IndexFile.meta(.vault, db)
            let isSameFolder = try IndexFile.meta(.folder, db) == identity
            let isSameChoice = try IndexFile.meta(.configured, db) == configured
            if vault == nil || vault == root.key || isSameFolder || isSameChoice {
                // Nothing there, in a folder that isn't the one we know: a
                // drive that is not mounted, or a link that leads elsewhere
                // now. A vault the person really emptied is the same folder.
                if isEmpty, !isSameFolder, try !db.query("SELECT 1 FROM item LIMIT 1").isEmpty { throw IndexError.vaultUnavailable }
                if vault != nil, try IndexFile.meta(.contents, db) != contents { try db.execute("UPDATE item SET stamp = '', hash = ''") }
                // Rows may go, but not when their files were opened.
                if vault != nil, !isSameFolder { try IndexFile.keep(IndexFile.openedTimes(db), db) }
                if vault != root.key {
                    try db.execute("UPDATE OR REPLACE kept_opened SET vault = ? WHERE vault = ?", bindings: [.text(root.key), .text(vault ?? "")])
                }
            } else {
                // Another vault. The times are kept for when this one is back.
                try IndexFile.makeTables(db)
            }
            try IndexFile.setMeta(.vault, root.key, db)
            try IndexFile.setMeta(.configured, configured, db)
            try IndexFile.setMeta(.contents, contents, db)
        }
    }

    // MARK: - What changed

    private struct StoredRow {
        let path: String
        let stamp: String
        let hash: String
        let kind: String
        let aiKind: String?
    }

    /// A path's exact bytes. Swift calls two spellings of "é" equal; the
    /// index and the disk's own listing don't.
    private static func isSame(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    /// Rows for files below `folder`. The whole index for "".
    private func storedRows(in folder: String) throws -> [String: StoredRow] {
        let sql = "SELECT path, stamp, hash, kind, ai_kind FROM item"
        let rows = folder.isEmpty
            ? try database().query(sql)
            : try database().query(sql + " WHERE path > ? AND path < ?", bindings: Self.below(folder))
        return Dictionary(rows.compactMap(Self.stored).map { ($0.path, $0) }) { $1 }
    }

    private func storedRow(_ path: String) throws -> StoredRow? {
        try database().query("SELECT path, stamp, hash, kind, ai_kind FROM item WHERE path = ?", bindings: [.text(path)]).first.flatMap(Self.stored)
    }

    private static func stored(_ row: SQLiteRow) -> StoredRow? {
        row.text(at: 0).map {
            StoredRow(path: $0, stamp: row.text(at: 1) ?? "", hash: row.text(at: 2) ?? "", kind: row.text(at: 3) ?? "", aiKind: row.text(at: 4))
        }
    }

    /// "0" comes right after "/", so this is everything inside the folder.
    private static func below(_ folder: String) -> [SQLiteValue] { [.text(folder + "/"), .text(folder + "0")] }

    /// Rows a listing no longer has, except in folders it could not read.
    private static func missing(from listing: VaultFolder.Listing, _ stored: [String: StoredRow]) -> [String] {
        let there = Dictionary(listing.files.map { ($0.path, $0.path) }) { $1 }
        return stored.values.map(\.path).filter { path in
            if let same = there[path], isSame(same, path) { return false }
            return !listing.unlisted.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }

    private struct Changes {
        var files: [VaultFolder.File] = []
        var stored: [String: StoredRow] = [:]
        var gone: [String] = []
        var unlisted: [String] = []
    }

    private func changes(at paths: some Collection<String>, in root: VaultFolder.Root) throws -> Changes {
        var out = Changes()
        var names = NameCache(root: root)
        var seen = Set<String>()
        /// Folders where a name appeared or went away. A rename can change
        /// only letter case, and may be reported under either name.
        var renamedIn = Set<String>()
        for path in paths where !root.isExcluded(path) {
            guard case .there(let actual) = names.find(path) else {
                if case .gone(let folder) = names.find(path) { renamedIn.insert(folder) }
                continue
            }
            let parent = (actual as NSString).deletingLastPathComponent
            if !Self.isSame(path, actual) { renamedIn.insert(parent) }
            guard seen.insert(actual).inserted, let info = VaultFolder.info(root.url(actual).path) else { continue }
            let row = try storedRow(actual)
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                if row == nil { renamedIn.insert(parent) }
                out.files.append(VaultFolder.File(path: actual, stamp: FileStamp(info)))
                out.stored[actual] = row
                // It may have been a folder before.
                out.gone += try storedRows(in: actual).values.map(\.path)
            case S_IFDIR:
                renamedIn.insert(parent)
                let listing = try VaultFolder.list(actual, in: root)
                let stored = try storedRows(in: actual)
                out.files += listing.files
                out.stored.merge(stored) { $1 }
                out.gone += Self.missing(from: listing, stored)
                out.unlisted += listing.unlisted
                if let row { out.gone.append(row.path) }
            default:
                // A link now, or a device.
                if let row { out.gone.append(row.path) }
                out.gone += try storedRows(in: actual).values.map(\.path)
            }
        }
        for folder in renamedIn {
            for row in try storedRows(in: folder).values {
                let start = folder.isEmpty ? row.path[...] : row.path.dropFirst(folder.count + 1)
                let name = String(start.prefix { $0 != "/" })
                if names.has(name, in: folder) == false { out.gone.append(row.path) }
            }
        }
        // A file can be named by itself and by its folder.
        var once = Set<String>()
        out.files = out.files.filter { once.insert($0.path).inserted }
        return out
    }

    // MARK: - Storing

    private enum Change {
        case store(IndexRecord)
        /// Same bytes. Only the stamp moved on.
        case touch(VaultFolder.File)
        var path: String {
            switch self { case .store(let record): record.path; case .touch(let file): file.path }
        }
        var stamp: FileStamp {
            switch self { case .store(let record): record.stamp; case .touch(let file): file.stamp }
        }
    }

    /// How much is read before it is stored, which bounds memory and how
    /// long another writer waits.
    private static let filesPerStep = 200
    private static let bytesPerStep = 8 * 1_048_576
    private static let readsAtOnce = 4

    private func apply(
        _ files: [VaultFolder.File], _ stored: [String: StoredRow], _ gone: [String], _ root: VaultFolder.Root
    ) async throws -> IndexStats {
        var stats = IndexStats()
        stats.scanned = files.count
        stats.removed = try remove(gone, root)
        if stats.removed > 0 { hasLeftovers = true }

        let now = ContinuousClock.now
        var todo: [VaultFolder.File] = files.filter { file in
            if let failure = failures[file.path], failure.stamp == file.stamp.text, now < failure.next { return false }
            return stored[file.path]?.stamp != file.stamp.text
        }
        stats.skippedUnchanged = files.count - todo.count
        // A file that changes while it is read gets two more tries.
        for _ in 0..<3 where !todo.isEmpty {
            var again: [String] = []
            var step: [Change] = []
            var bytes = 0
            var next = 0
            while next < todo.count {
                try Task.checkCancellation()
                let batch = todo[next..<min(next + Self.readsAtOnce, todo.count)]
                next += batch.count
                for (file, result) in try await read(batch, root) {
                    switch result {
                    case .gone: break
                    case .changed: again.append(file.path)
                    case .record(let record):
                        let row = stored[file.path]
                        note(record)
                        if row != nil { hasLeftovers = true }
                        let isSame = row.map { !$0.hash.isEmpty && $0.hash == record.hash && $0.kind == record.kind && $0.aiKind == record.aiKind?.rawValue } ?? false
                        step.append(isSame ? .touch(VaultFolder.File(path: file.path, stamp: record.stamp)) : .store(record))
                        bytes += record.body.utf8.count
                    }
                }
                if step.count >= Self.filesPerStep || bytes >= Self.bytesPerStep || next == todo.count {
                    let late = try store(step, root)
                    again += late
                    let done = step.filter { !late.contains($0.path) }
                    for change in done {
                        if case .store = change { stats.indexed += 1 } else { stats.skippedUnchanged += 1 }
                    }
                    step = []
                    bytes = 0
                }
            }
            stats.unsettled = again
            todo = again.compactMap { path in FileStamp.of(root.url(path)).map { VaultFolder.File(path: path, stamp: $0) } }
        }
        stats.unsettled = todo.isEmpty ? [] : stats.unsettled
        for path in gone { failures[path] = nil }
        stats.unread = failures.keys.sorted()
        stats.retryIn = failures.values.map(\.next).min().map { max(.zero, $0 - .now) }
        try clearLeftovers()
        return stats
    }

    /// Two seconds after the first failure, then twice as long each time, up
    /// to ten minutes. A file that changed starts afresh.
    private func note(_ record: IndexRecord) {
        guard !record.wasRead else {
            failures[record.path] = nil
            return
        }
        let before = failures[record.path]
        let tries = before?.stamp == record.stamp.text ? (before?.tries ?? 0) + 1 : 1
        failures[record.path] = (record.stamp.text, tries, .now + .seconds(min(600, 1 << min(tries, 10))))
    }

    /// For tests: as after many failures.
    func postponeRetries() {
        for path in failures.keys { failures[path]?.next = .now + .seconds(600) }
    }

    /// Empties the `-wal` file, where old text stays until SQLite writes over
    /// it. A search that is running holds it back; then the next change, or
    /// the next launch, does it.
    private func clearLeftovers() throws {
        guard hasLeftovers else { return }
        do {
            hasLeftovers = try database().query("PRAGMA wal_checkpoint(TRUNCATE)").first?.int(at: 0) != 0
        } catch SQLiteError.busy {}
    }

    private func read(
        _ files: ArraySlice<VaultFolder.File>, _ root: VaultFolder.Root
    ) async throws -> [(VaultFolder.File, IndexExtractor.Result)] {
        let extractor = extractor
        return try await withThrowingTaskGroup(of: (VaultFolder.File, IndexExtractor.Result).self) { group in
            for file in files {
                group.addTask { (file, try await extractor.read(file.path, at: root.url(file.path))) }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
    }

    /// Stores what is still true and returns the paths that no longer are.
    ///
    /// The check is inside the transaction: whoever stores a newer version
    /// has to wait for this one to end, or has already ended, and then the
    /// stamp shows it.
    private func store(_ changes: [Change], _ root: VaultFolder.Root) throws -> [String] {
        guard !changes.isEmpty else { return [] }
        var late: [String] = []
        try write { db in
            late = []
            guard try IndexFile.meta(.vault, db) == root.key else { throw IndexError.otherVault }
            for change in changes {
                guard FileStamp.of(root.url(change.path)) == change.stamp else {
                    late.append(change.path)
                    continue
                }
                switch change {
                case .touch(let file):
                    try db.execute(
                        "UPDATE item SET stamp = ?, size = ?, modified = ? WHERE path = ?",
                        bindings: [.text(file.stamp.text), .int(file.stamp.size), .double(file.stamp.modified), .text(file.path)])
                case .store(let record): try Self.insert(record, db)
                }
            }
        }
        return late
    }

    private static func insert(_ record: IndexRecord, _ db: SQLiteDatabase) throws {
        let row = try db.query(
            """
            INSERT INTO item(path, kind, title, modified, size, hidden, companion, companion_of, ai_kind, stamp, hash, title_fold, opened)
            VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12,
              (SELECT opened FROM kept_opened WHERE path = ?1 AND vault = (SELECT value FROM meta WHERE key = 'vault')))
            ON CONFLICT(path) DO UPDATE SET
              kind = excluded.kind, title = excluded.title, modified = excluded.modified, size = excluded.size,
              hidden = excluded.hidden, companion = excluded.companion, companion_of = excluded.companion_of,
              ai_kind = excluded.ai_kind,
              stamp = excluded.stamp, hash = excluded.hash, title_fold = excluded.title_fold,
              opened = coalesce(item.opened, excluded.opened)
            RETURNING id
            """,
            bindings: [
                .text(record.path), .text(record.kind), .text(record.title), .double(record.stamp.modified),
                .int(record.stamp.size), .int(record.isHiddenFromAI ? 1 : 0), .int(record.isCompanion ? 1 : 0),
                .text(record.companionOf), record.aiKind.map { SQLiteValue.text($0.rawValue) } ?? .null, .text(record.wasRead ? record.stamp.text : ""), .text(record.hash),
                .text(TextMatcher.folded(record.title)),
            ])
        guard let id = row.first?[0] else { return }
        try db.execute(
            """
            INSERT INTO item_text(id, title, name, body, lead) VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, name = excluded.name, body = excluded.body, lead = excluded.lead
            """,
            bindings: [id] + [record.title, IndexRecord.plainName(record.path), record.body].map { .text(TextMatcher.composed($0)) } + [.text(record.lead)])
        try db.execute(
            "DELETE FROM kept_opened WHERE path = ? AND vault = (SELECT value FROM meta WHERE key = 'vault')", bindings: [.text(record.path)])
        try db.execute("DELETE FROM prop WHERE item = ?", bindings: [id])
        try db.execute("DELETE FROM link WHERE source = ?", bindings: [id])
        try db.execute("DELETE FROM place WHERE item = ?", bindings: [id])
        for place in record.places {
            try db.execute("INSERT INTO place(item, at, name) VALUES(?, ?, ?)", bindings: [id, .int(Int64(place.at)), .text(place.name)])
        }
        for prop in record.props {
            try db.execute(
                "INSERT INTO prop(item, key, text, fold, number) VALUES(?, ?, ?, ?, ?)",
                bindings: [id, .text(prop.key), .text(prop.text), .text(IndexQuery.fold(prop.text)),
                           Double(prop.text).map(SQLiteValue.double) ?? .null])
        }
        for target in record.links {
            try db.execute("INSERT INTO link(source, target) VALUES(?, ?)", bindings: [id, .text(target)])
        }
    }

    /// Removes rows whose file is really gone. The vault and each name are
    /// looked at again, because a file may have come back since.
    private func remove(_ paths: [String], _ root: VaultFolder.Root) throws -> Int {
        var removed = 0
        let paths = Array(Set(paths.map { Data($0.utf8) })).map { String(decoding: $0, as: UTF8.self) }
        for start in stride(from: 0, to: paths.count, by: Self.filesPerStep) {
            try Task.checkCancellation()
            var count: Int64 = 0
            try write { db in
                count = 0
                var names = NameCache(root: root)
                guard try IndexFile.meta(.vault, db) == root.key else { throw IndexError.otherVault }
                for path in paths[start..<min(start + Self.filesPerStep, paths.count)] {
                    switch names.find(path) {
                    case .unknown: continue
                    case .there(let actual):
                        if Self.isSame(actual, path), FileStamp.of(root.url(path)) != nil { continue }
                    case .gone: break
                    }
                    count += try db.query("DELETE FROM item WHERE path = ? RETURNING id", bindings: [.text(path)]).isEmpty ? 0 : 1
                }
                // An unmounted drive looks like a vault full of missing files.
                guard try folder.root().identity == root.identity else { throw IndexError.vaultUnavailable }
            }
            removed += Int(count)
        }
        return removed
    }
}

/// Tells writers about each other, in this process or another. Everyone who
/// writes holds it shared; replacing a damaged file needs it alone, because
/// taking a database away from a process that writes to it damages the new
/// one. The system lets go of it when a process dies.
private final class WriterLock: Sendable {
    private let descriptor: Int32

    init(beside database: URL, exclusive: Bool) throws {
        try? FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        descriptor = Darwin.open(database.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw IndexError.notWritable }
        // `deinit` runs for a failed `init` too and closes the file. Closing it
        // here as well could close a file another thread has just opened.
        guard flock(descriptor, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else { throw IndexError.busy }
    }

    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }
}
