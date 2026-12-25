import ContextDomain
import ContextSQLite
import Darwin
import Foundation
import Synchronization

/// Reads a SQLite database through a private copy, hardened for a file that
/// came from someone else (see `SQLiteHardening`).
///
/// The original is never opened by SQLite. `SQLiteCopy` takes a copy that is
/// one moment of the database; SQLite then recovers the copy as it would the
/// original after a crash. The file is not checked as a whole: damage shows
/// when the damaged page is reached, and the rows before it stay readable.
public actor SQLiteTableFile: TableFile {
    public static let largestCopy = 2 * 1_073_741_824
    static let magic = Array("SQLite format 3\u{0}".utf8)
    /// Tables and views listed. More than this is not a file for people.
    static let mostTables = 2_000
    /// A stored text longer than this shows its size instead.
    static let largestShownText = 1_000_000
    /// A table with a longer name than this, in bytes, is only listed.
    static let longestName = 10_000

    nonisolated let folder: CopyFolder
    nonisolated let database: SQLiteDatabase
    private nonisolated let stop: StopFlag
    private let timeLimit: Duration
    private let items: [String: SQLiteDatabase.UntrustedItem]
    private let list: [TableInfo]
    private let problems: [String: TableError]
    private let queue: DispatchSerialQueue
    private var shapes: [String: Shape] = [:]
    private var closed = false

    /// Set by the task that is being served when it is cancelled.
    private final class StopFlag: Sendable {
        let isSet = Atomic<Bool>(false)
    }

    private struct Shape {
        var columns: [TableColumn]
        var generated: Set<Int>
        var count: Int
        /// False once a generated column turned out to need a refused function.
        var showsGenerated = true
    }

    /// Its own thread: a query can take seconds, and Swift has only a few
    /// shared ones.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private init(queue: DispatchSerialQueue, folder: CopyFolder, database: SQLiteDatabase, stop: StopFlag, timeLimit: Duration,
                 items: [SQLiteDatabase.UntrustedItem], unlisted: Int) {
        self.queue = queue
        self.folder = folder
        self.database = database
        self.stop = stop
        self.timeLimit = timeLimit
        self.items = Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var names = Set(items.map(\.name))
        let known = items.map { item -> TableInfo in
            var name = item.name
            var problem: TableError? = switch item.kind {
            case .virtualTable: .specialTable
            case .sideTable: .sideTable
            case .table, .view: nil
            }
            if name.utf8.count > Self.longestName {
                problem = .nameTooLong
                let start = String(name.prefix(60)) + "…"
                name = start
                var number = 1
                while !names.insert(name).inserted {
                    number += 1
                    name = "\(start) (\(number))"
                }
            }
            return TableInfo(name: name, isView: item.kind == .view, problem: problem)
        }
        problems = Dictionary(known.compactMap { info in info.problem.map { (info.name, $0) } }, uniquingKeysWith: { first, _ in first })
        list = known + (unlisted > 0 ? [TableInfo(name: "\(unlisted.formatted()) more", problem: .tooManyTables)] : [])
    }

    // Folder first: SQLite doesn't bother to tidy up a database whose file is
    // gone, so closing never copies a large -wal back into a copy we delete.
    deinit {
        folder.remove()
        database.close()
    }

    // MARK: - Opening

    /// Opens a private copy of the database at `url`. Throws `TableError`.
    public static func open(_ url: URL, timeLimit: Duration = .seconds(2)) async throws -> SQLiteTableFile {
        try await open(url, timeLimit: timeLimit, copy: SQLiteCopy())
    }

    static func open(_ url: URL, timeLimit: Duration, copy: SQLiteCopy) async throws -> SQLiteTableFile {
        let queue = TableQueue.make()
        return try await TableQueue.run(on: queue) { try await open(url, timeLimit: timeLimit, copy: copy, queue: queue) }
    }

    private static func open(_ url: URL, timeLimit: Duration, copy: SQLiteCopy, queue: DispatchSerialQueue) async throws -> SQLiteTableFile {
        CopyFolder.cleanUpStale()
        // Whatever goes wrong below, letting go of `folder` removes the copy.
        let folder = try await copy.make(of: url)
        let stop = StopFlag()
        do {
            let database = try SQLiteDatabase(path: folder.database.path, busyTimeoutMs: 2_000)
            do {
                try database.hardenForUntrustedFile { stop.isSet.load(ordering: .relaxed) }
                // The first read recovers a journal or a -wal.
                let schema = try await withTaskCancellationHandler {
                    try database.withTimeLimit(timeLimit) { try $0.readUntrustedSchema(limit: mostTables) }
                } onCancel: { stop.isSet.store(true, ordering: .relaxed); database.cancel() }
                try TableError.checkCancelled()
                return SQLiteTableFile(queue: queue, folder: folder, database: database, stop: stop, timeLimit: timeLimit,
                                       items: schema.items, unlisted: schema.total - schema.items.count)
            } catch {
                folder.remove()
                database.close()
                throw error
            }
        } catch { throw plain(error) }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        folder.remove()
        database.close()
    }

    // MARK: - TableFile

    public func tables() async throws -> [TableInfo] {
        guard !closed else { throw TableError.closed }
        return list
    }

    public func shape(of table: String) async throws -> TableShape {
        try await serve { _ in
            let shape = try self.shapeNow(table)
            return TableShape(columns: shape.columns, columnCount: shape.count)
        }
    }

    public func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage {
        try await serve { try self.pageNow($0, table: table, offset: max(0, offset), limit: max(0, min(limit, 1_000)), sort: sort, filter: filter) }
    }

    public func count(table: String, filter: TableFilter?) async throws -> TableCount {
        do {
            return try await serve { .exact(try self.countNow($0, table: table, filter: filter, atMost: nil)) }
        } catch let error as TableError where error == .timedOut {
            // Too many to count in time. Find out whether there are at least this many.
            for floor in [100_000, 1_000] as [Int64] {
                do {
                    let found = try await serve { try self.countNow($0, table: table, filter: filter, atMost: floor + 1) }
                    return found > floor ? .moreThan(floor) : .exact(found)
                } catch let error as TableError where error == .timedOut { continue }
            }
            return .moreThan(0)
        }
    }

    // MARK: - Queries, on this actor

    private func serve<T: Sendable>(_ body: (SQLiteDatabase) throws -> T) async throws -> T {
        guard !closed else { throw TableError.closed }
        stop.isSet.store(false, ordering: .relaxed)
        return try await withTaskCancellationHandler {
            // The handler may already have run, before the flag was cleared.
            try TableError.checkCancelled()
            do {
                return try database.withTimeLimit(timeLimit) { try body($0) }
            } catch {
                if Task.isCancelled { throw TableError.cancelled }
                throw Self.plain(error)
            }
        } onCancel: { [stop, database] in
            stop.isSet.store(true, ordering: .relaxed)
            database.cancel()
        }
    }

    /// "Damaged" only when SQLite says so.
    static func plain(_ error: any Error) -> TableError {
        switch error {
        case let error as TableError: return error
        case UntrustedRefusal.function: return .refusedFunction
        case UntrustedRefusal.virtualTable: return .specialTable
        case UntrustedRefusal.tooComplicated: return .tooComplicated
        case is UntrustedRefusal: return .unsupported
        case SQLiteError.timedOut: return .timedOut
        case SQLiteError.interrupted: return .cancelled
        case SQLiteError.closed: return .closed
        case let error as SQLiteError:
            switch error.code {
            case 11: return .damaged // SQLITE_CORRUPT
            case 26: return .notADatabase // SQLITE_NOTADB
            case 18: return .valueTooBig // SQLITE_TOOBIG
            case 10, 13, 14: return .copyFailed // IOERR, FULL, CANTOPEN
            default: return .unsupported
            }
        default: return .copyFailed
        }
    }

    private func shapeNow(_ table: String) throws -> Shape {
        if let problem = problems[table] { throw problem }
        guard items[table] != nil else { throw TableError.noSuchTable }
        if let known = shapes[table] { return known }
        let rows = try database.untrustedQuery("PRAGMA table_xinfo(\(table.sqlQuotedLiteral))", reading: table, work: .formulas)
        let shown = rows.prefix(TableShape.mostColumns)
        let shape = Shape(
            columns: shown.map { TableColumn(name: $0.text(at: 1) ?? "", declaredType: String(($0.text(at: 2) ?? "").prefix(100))) },
            generated: Set(shown.indices.filter { shown[$0].int(at: 6) == 2 }), count: rows.count)
        shapes[table] = shape
        return shape
    }

    /// What a query needs to know about a table.
    private struct Target {
        let name: String
        let from: String
        let shape: Shape
        let work: SQLiteDatabase.UntrustedWork
        /// Texts longer than this are not loaded.
        let largestText: Int

        /// The column, quoted, or nil when its formula isn't run.
        func quoted(_ index: Int) -> String? {
            shape.generated.contains(index) && !shape.showsGenerated ? nil : shape.columns[index].name.sqlQuotedIdentifier
        }

        func quoted(named name: String) throws -> String {
            guard let index = shape.columns.firstIndex(where: { $0.name == name }) else { throw TableError.noSuchColumn }
            guard let quoted = quoted(index) else { throw TableError.refusedFunction }
            return quoted
        }
    }

    private func target(_ table: String) throws -> Target {
        let shape = try shapeNow(table)
        guard shape.count <= TableShape.mostColumns else { throw TableError.tooWide }
        guard let item = items[table] else { throw TableError.noSuchTable }
        let runsFormulas = item.kind == .view || (!shape.generated.isEmpty && shape.showsGenerated)
        return Target(
            name: table, from: " FROM \(table.sqlQuotedIdentifier)", shape: shape, work: runsFormulas ? .formulas : .stored,
            largestText: runsFormulas ? SQLiteDatabase.largestFormulaValue : Self.largestShownText)
    }

    private func whereClause(_ filter: TableFilter, _ target: Target) throws -> (sql: String, bindings: [SQLiteValue]) {
        let column = try target.quoted(named: filter.column)
        guard filter.value.count <= TableFilter.longestValue else { throw TableError.filterTooLong }
        // Our own size check keeps one huge value from stopping the search.
        let largest = target.work == .formulas ? SQLiteDatabase.largestFormulaValue : SQLiteDatabase.largestStoredValue
        let small = "typeof(\(column)) <> 'blob' AND octet_length(\(column)) <= \(largest)"
        let number = PlainNumber(filter.value).flatMap { $0.isExact ? $0 : nil }.map { number -> SQLiteValue in
            Int64(exactly: number.value).map(SQLiteValue.int) ?? .double(number.value)
        }
        switch filter.op {
        case .contains:
            var pattern = "%"
            for character in filter.value.unicodeScalars {
                if "\\%_".unicodeScalars.contains(character) { pattern += "\\" }
                pattern.unicodeScalars.append(character)
            }
            pattern += "%"
            let longest = target.work == .formulas ? 100 : SQLiteDatabase.longestPattern
            guard pattern.utf8.count <= longest else { throw TableError.filterTooLong }
            return (" WHERE \(small) AND CAST(\(column) AS TEXT) LIKE ?1 ESCAPE '\\'", [.text(pattern)])
        case .isEqual:
            let text = "(\(small) AND CAST(\(column) AS TEXT) = ?1)"
            guard let number else { return (" WHERE \(text)", [.text(filter.value)]) }
            return (" WHERE \(text) OR (typeof(\(column)) IN ('integer', 'real') AND \(column) = ?2)", [.text(filter.value), number])
        case .greaterThan, .lessThan:
            let sign = filter.op == .greaterThan ? ">" : "<"
            guard let number else {
                return (" WHERE typeof(\(column)) = 'text' AND octet_length(\(column)) <= \(largest) AND \(column) \(sign) ?1", [.text(filter.value)])
            }
            // A number kept as text counts as a number when it reads back the same.
            return (" WHERE (typeof(\(column)) IN ('integer', 'real') AND \(column) \(sign) ?1)"
                + " OR (typeof(\(column)) = 'text' AND octet_length(\(column)) <= 40"
                + " AND CAST(CAST(\(column) AS NUMERIC) AS TEXT) = \(column) AND CAST(\(column) AS NUMERIC) \(sign) ?1)", [number])
        }
    }

    private func countNow(_ database: SQLiteDatabase, table: String, filter: TableFilter?, atMost: Int64?) throws -> Int64 {
        let target = try target(table)
        // `WHERE ?1` keeps SQLite from its one-step count, which can't be
        // stopped by the time limit.
        let (condition, bindings) = try filter.map { try whereClause($0, target) } ?? (" WHERE ?1", [.int(1)])
        let sql = atMost.map { "SELECT count(*) FROM (SELECT 1\(target.from)\(condition) LIMIT \($0))" }
            ?? "SELECT count(*)\(target.from)\(condition)"
        return try database.untrustedQuery(sql, bindings: bindings, reading: target.name, work: target.work).first?.int(at: 0) ?? 0
    }

    private func pageNow(
        _ database: SQLiteDatabase, table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?
    ) throws -> TablePage {
        let target = try target(table)
        do {
            return try pageNow(database, target, offset: offset, limit: limit, sort: sort, filter: filter)
        } catch UntrustedRefusal.function where !target.shape.generated.isEmpty && target.shape.showsGenerated {
            // Show the stored columns and say the generated ones aren't run.
            shapes[table]?.showsGenerated = false
            return try pageNow(database, try self.target(table), offset: offset, limit: limit, sort: sort, filter: filter)
        }
    }

    private func pageNow(
        _ database: SQLiteDatabase, _ target: Target, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?
    ) throws -> TablePage {
        // Three per column: its type, its size, and its value if that is small.
        let values = target.shape.columns.indices.map { index -> String in
            guard let column = target.quoted(index) else { return "'note', 0, NULL" }
            return "typeof(\(column)), octet_length(\(column)), CASE typeof(\(column)) WHEN 'blob' THEN NULL"
                + " WHEN 'text' THEN CASE WHEN octet_length(\(column)) <= \(target.largestText)"
                + " THEN substr(\(column), 1, \(TableCell.displayLimit + 1)) END ELSE \(column) END"
        }.joined(separator: ", ")
        let (condition, bindings) = try filter.map { try whereClause($0, target) } ?? ("", [])
        let sortColumn = try sort.map { try target.quoted(named: $0.column) }

        func rows(_ limit: Int, sortingHugeLast: Bool = false) throws -> [SQLiteRow] {
            var sql = "SELECT \(values)\(target.from)\(condition)"
            if let sortColumn, let sort {
                let key = sortingHugeLast
                    ? "CASE WHEN octet_length(\(sortColumn)) <= \(target.largestText) THEN \(sortColumn) END" : sortColumn
                sql += " ORDER BY \(key) \(sort.direction == .ascending ? "ASC" : "DESC")"
            }
            return try database.untrustedQuery(sql + " LIMIT \(limit) OFFSET \(offset)", bindings: bindings, reading: target.name, work: target.work)
        }

        var found: [SQLiteRow]
        var problem: TableError?
        do {
            do { found = try rows(limit) } catch let error as SQLiteError where error.code == 18 && sort != nil {
                found = try rows(limit, sortingHugeLast: true)
            }
        } catch let error as SQLiteError where error.code == 11 {
            // A damaged page stops the whole query. Find the last row before it.
            found = []
            problem = .damaged
            var good = 0, bad = limit
            while bad - good > 1 {
                let middle = (good + bad) / 2
                do { found = try rows(middle); good = middle } catch let error as SQLiteError where error.code == 11 { bad = middle }
            }
            if found.isEmpty { throw error }
        }
        return TablePage(rows: found.map { row in target.shape.columns.indices.map { Self.cell(row, at: $0 * 3) } },
                         offset: offset, problem: problem)
    }

    private static func cell(_ row: SQLiteRow, at index: Int) -> TableCell {
        let size = row.int(at: index + 1) ?? 0
        switch row.text(at: index) {
        case "note": return .note("Formula, not run")
        case "blob": return .blob(byteCount: Int(size))
        case "integer": return row.int(at: index + 2).map(TableCell.int) ?? .null
        case "real": return row.double(at: index + 2).map(TableCell.double) ?? .null
        case "text":
            guard let text = row.text(at: index + 2) else { return .note("Text, \(size.formatted()) bytes") }
            return .shortened(text)
        default: return .null
        }
    }
}

extension String {
    /// A SQL identifier, quoted by doubling any quote inside it.
    var sqlQuotedIdentifier: String { "\"" + replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// A SQL string literal, quoted by doubling any quote inside it.
    var sqlQuotedLiteral: String { "'" + replacingOccurrences(of: "'", with: "''") + "'" }
}

// MARK: - The private copy

/// The folder one private copy lives in. It is removed by `remove()`, by
/// letting go of the last reference, and, after a crash, by `cleanUpStale()`
/// the next time a database is opened.
final class CopyFolder: Sendable {
    let url: URL
    /// Held locked for as long as the copy is in use. The system lets go of it
    /// when this process ends, however it ends.
    private let lock: Mutex<Int32?>

    var database: URL { url.appendingPathComponent("db") }

    static func base() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ContextTableCopies", isDirectory: true)
    }

    init() throws {
        let base = Self.base()
        mkdir(base.path, 0o700)
        var info = stat()
        // Only a real folder of our own, never a link someone put there.
        guard lstat(base.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              chmod(base.path, 0o700) == 0 else { throw TableError.copyFailed }
        // Making a file and locking it are two steps for the system. Between
        // them another program tidying up can take the folder for a leftover,
        // so the lock counts only if its file is still there afterwards.
        for _ in 0..<20 {
            let folder = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            guard mkdir(folder.path, 0o700) == 0 else { throw TableError.copyFailed }
            let descriptor = open(folder.appendingPathComponent("lock").path,
                                  O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
            if descriptor >= 0, fstat(descriptor, &info) == 0, info.st_nlink > 0 {
                url = folder
                lock = Mutex(descriptor)
                return
            }
            if descriptor >= 0 { Darwin.close(descriptor) }
            try? FileManager.default.removeItem(at: folder)
        }
        throw TableError.copyFailed
    }

    deinit { remove() }

    func remove() {
        lock.withLock { descriptor in
            guard let open = descriptor else { return }
            try? FileManager.default.removeItem(at: url)
            Darwin.close(open)
            descriptor = nil
        }
    }

    /// Removes copies whose process is gone. A copy in use, by this process or
    /// another, holds its lock and is left alone. So is anything in the folder
    /// that isn't named like a copy.
    static func cleanUpStale() {
        let base = base()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [] where UUID(uuidString: name) != nil {
            let folder = base.appendingPathComponent(name, isDirectory: true)
            let descriptor = open(folder.appendingPathComponent("lock").path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            if descriptor >= 0 {
                if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { try? FileManager.default.removeItem(at: folder) }
                Darwin.close(descriptor)
            } else {
                // No lock file: it was being made a moment ago, or never finished.
                var info = stat()
                if errno == ENOENT, lstat(folder.path, &info) == 0,
                   Date.now.timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) > 24 * 3_600 {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
        }
    }
}

/// Copies a database so that the copy is one moment of it.
///
/// A database with a rollback journal is copied the way SQLite itself reads
/// one: under a shared lock, which keeps every writer out of the file while it
/// lasts. A journal is copied only when nobody holds the writer's lock; then it
/// is left from a crash and the copy must be rolled back with it. The lock is
/// taken only if it is free, held for one copy, and changes nothing in the
/// file. It belongs to the open file, not to the process, so two copies at
/// once don't undo each other's.
///
/// With a `-wal` there is no such lock. The file, its `-wal` and its journal
/// are listed before and after the copy; the copy counts only if both lists
/// are the same. SQLite ignores the unfinished end of a `-wal`.
struct SQLiteCopy: Sendable {
    var largest = SQLiteTableFile.largestCopy
    var tries = 20
    var canClone = true
    var freeSpace: @Sendable (URL) -> Int64 = { folder in
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { return 0 }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }
    /// For tests: runs after the first list, before the copy.
    var beforeCopy: @Sendable () -> Void = {}
    /// For tests: where the copy will be.
    var madeFolder: @Sendable (URL) -> Void = { _ in }

    /// Free space to leave for SQLite's own small files.
    static let spare: Int64 = 16 * 1_048_576

    private enum Lock { case taken(writerWaiting: Bool), busy, unavailable }

    func make(of url: URL) async throws -> CopyFolder {
        let folder = try CopyFolder()
        madeFolder(folder.url)
        for _ in 0..<tries {
            try TableError.checkCancelled()
            if try attempt(url, into: folder) { return folder }
            try? await Task.sleep(for: .milliseconds(25))
        }
        try TableError.checkCancelled()
        throw TableError.busy
    }

    /// False when something moved. Then the copies made so far are useless.
    private func attempt(_ url: URL, into folder: CopyFolder) throws -> Bool {
        let main = try TableSource(url)
        guard main.version.size > 0 else { throw TableError.empty }
        let head = try main.bytes(at: 0, count: 100)
        guard head.starts(with: SQLiteTableFile.magic) else { throw TableError.notADatabase }
        let paths = [url.path, url.path + "-wal", url.path + "-journal"]
        let before = paths.map { TableSource.Version(at: $0) }
        guard before[0] == main.version else { return false }
        guard before.reduce(0, { $0 + ($1?.size ?? 0) }) <= largest else { throw TableError.tooLarge }
        beforeCopy()

        var copiesJournal = before[2] != nil
        var isLocked = false
        let usesWAL = (head.count > 19 && head[19] == 2) || before[1] != nil
        if !usesWAL {
            switch lock(main.descriptor) {
            case .taken(let writerWaiting):
                isLocked = true
                // That writer has saved its journal but not touched the file.
                if writerWaiting { copiesJournal = false }
            case .busy: return false
            case .unavailable: break // Such as a network disk: the lists decide.
            }
        }
        defer { if isLocked { set(F_UNLCK, main.descriptor, start: Self.sharedStart, length: Self.sharedLength) } }

        try copy(main, to: folder.database.path, in: folder.url)
        for (index, suffix) in [(1, "-wal"), (2, "-journal")] {
            let destination = folder.database.path + suffix
            unlink(destination)
            guard before[index] != nil, index == 1 || copiesJournal else { continue }
            guard let sidecar = try? TableSource(URL(fileURLWithPath: paths[index])) else {
                if TableSource.Version(at: paths[index]) == nil { return false }
                throw TableError.copyFailed
            }
            guard sidecar.version == before[index] else { return false }
            try copy(sidecar, to: destination, in: folder.url)
        }
        let after = paths.map { TableSource.Version(at: $0) }
        guard after[0] == before[0], after[1] == before[1] else { return false }
        // Under the lock, a writer may start a new journal without touching
        // the file. Without the lock, a journal that appears means trouble.
        if copiesJournal || !isLocked { guard after[2] == before[2] else { return false } }
        if copiesJournal, try namesAnotherJournal(folder.database.path + "-journal") { throw TableError.unfinished }
        return true
    }

    // MARK: Copying one file

    /// A clone shares the original's blocks, so it takes no time and no space.
    /// Neither way brings along a Finder lock or permissions.
    private func copy(_ source: TableSource, to destination: String, in folder: URL) throws {
        unlink(destination)
        let free = freeSpace(folder)
        guard free >= Self.spare else { throw TableError.noSpace }
        if canClone, fclonefileat(source.descriptor, AT_FDCWD, destination, 0) == 0 {
            guard chflags(destination, 0) == 0, chmod(destination, 0o600) == 0 else { throw TableError.copyFailed }
            return
        }
        guard free >= Int64(source.version.size) + Self.spare else { throw TableError.noSpace }
        let output = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw TableError.copyFailed }
        defer { Darwin.close(output) }
        var offset = 0
        while offset < source.version.size {
            try TableError.checkCancelled()
            let bytes = try source.bytes(at: offset, count: min(1_048_576, source.version.size - offset))
            // Shorter than it was: the lists will differ.
            guard !bytes.isEmpty else { return }
            var written = 0
            while written < bytes.count {
                let count = bytes.withUnsafeBytes { write(output, $0.baseAddress.map { $0 + written }, bytes.count - written) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw errno == ENOSPC ? TableError.noSpace : TableError.copyFailed }
                written += count
            }
            offset += bytes.count
        }
    }

    /// A journal can end with the name of another file that belongs to a
    /// change over several databases. Recovering such a copy would make SQLite
    /// look for, and perhaps delete, that file at its real place.
    private func namesAnotherJournal(_ path: String) throws -> Bool {
        let journal = try TableSource(URL(fileURLWithPath: path))
        guard journal.version.size >= 16 else { return false }
        let end = try journal.bytes(at: journal.version.size - 8, count: 8)
        return end == [0xD9, 0xD5, 0x05, 0xF9, 0x20, 0xA1, 0x63, 0xD7]
    }

    // MARK: SQLite's locks (sqlite.org/lockingv3.html)

    private static let pendingByte: off_t = 0x4000_0000
    private static let reservedByte = pendingByte + 1
    private static let sharedStart = pendingByte + 2
    private static let sharedLength: off_t = 510

    @discardableResult
    private func set(_ type: Int32, _ descriptor: Int32, start: off_t, length: off_t) -> Int32 {
        var lock = flock(l_start: start, l_len: length, l_pid: 0, l_type: Int16(type), l_whence: Int16(SEEK_SET))
        return fcntl(descriptor, F_OFD_SETLK, &lock) == 0 ? 0 : errno
    }

    private func lock(_ descriptor: Int32) -> Lock {
        // Through the pending byte first, so a waiting writer isn't starved.
        for (start, length) in [(Self.pendingByte, off_t(1)), (Self.sharedStart, Self.sharedLength)] {
            let failure = set(F_RDLCK, descriptor, start: start, length: length)
            guard failure != 0 else { continue }
            if start == Self.sharedStart { set(F_UNLCK, descriptor, start: Self.pendingByte, length: 1) }
            return failure == EAGAIN || failure == EACCES ? .busy : .unavailable
        }
        set(F_UNLCK, descriptor, start: Self.pendingByte, length: 1)
        var writer = flock(l_start: Self.reservedByte, l_len: 1, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(descriptor, F_OFD_GETLK, &writer) == 0 else { return .taken(writerWaiting: false) }
        return .taken(writerWaiting: writer.l_type != Int16(F_UNLCK))
    }
}

// MARK: - What an AI gets

/// Table names, columns with types, row counts and a few sample rows, within
/// `TablePassages`' limits.
public struct SQLiteReader: DocumentReader {
    private let limits: TablePassages.Limits
    public init() { self.init(limits: .init()) }
    /// For tests, where a busy Mac must not trip a time limit.
    init(limits: TablePassages.Limits) { self.limits = limits }

    public var formats: Set<DocumentFormat> { [.sqlite] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        try await TablePassages.read(largest: SQLiteTableFile.largestCopy, limits: limits) { try await SQLiteTableFile.open(file.url, timeLimit: limits.query) }
    }
}
