import ContextDomain
import ContextSQLite
import Darwin
import Foundation
import Synchronization

/// Reads a SQLite database through a private copy, hardened for a file that
/// came from someone else.
///
/// The original is never opened by SQLite at all: the database and any
/// `-wal` or `-journal` beside it are copied together (size and times are
/// checked before and after, and the copy is redone when they moved, up to
/// ten times), into a folder only this user can read, removed on `close()`
/// and by `cleanupStaleCopies()` at the next launch.
///
/// Shown: ordinary tables and views. Not shown: virtual tables, whose code
/// runs length-of-module code on read, and internal `sqlite_%` tables. A
/// view or a generated column is only ever read through the authorizer and
/// limits in `ContextSQLite`, under the two-second limit, so a stored
/// `load_extension`, `writefile` or endless recursion fails as a plain
/// sentence. Triggers never fire on a SELECT. A table with more than 512
/// columns is listed with its first 512 columns and refuses to page.
public actor SQLiteTableFile: TableFile {
    public static let largestCopy = 2 * 1_073_741_824
    public static let largestColumnsShown = 512

    nonisolated let copyFolder: URL
    nonisolated let database: SQLiteDatabase
    let timeLimitValue: Duration

    private var closed = false
    private var cachedTables: [TableInfo]?

    init(copyFolder: URL, database: SQLiteDatabase, timeLimit: Duration = .seconds(2)) {
        self.copyFolder = copyFolder
        self.database = database
        self.timeLimitValue = timeLimit
    }

    deinit {
        database.close()
        Self.unregister(copyFolder)
        try? FileManager.default.removeItem(at: copyFolder)
    }

    // MARK: - Opening: the safe copy

    private static let activeFolders = Mutex<Set<String>>([])

    public static func baseFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ContextTableCopies", isDirectory: true)
    }

    static func register(_ folder: URL) {
        activeFolders.withLock { _ = $0.insert(folder.path) }
    }

    static func unregister(_ folder: URL) {
        activeFolders.withLock { _ = $0.remove(folder.path) }
    }

    /// Removes copies left behind by a launch that died. Folders registered
    /// by this process, and folders whose recorded process is still alive,
    /// are left alone.
    public static func cleanupStaleCopies() {
        let base = baseFolder()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        let active = activeFolders.withLock { $0 }
        for name in names {
            let folder = base.appendingPathComponent(name, isDirectory: true)
            guard !active.contains(folder.path) else { continue }
            let marker = folder.appendingPathComponent("pid")
            var remove = false
            if let text = try? String(contentsOf: marker, encoding: .utf8),
               let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                remove = pid != getpid() && kill(pid, 0) != 0 && errno == ESRCH
            } else if let info = try? FileManager.default.attributesOfItem(atPath: folder.path),
                      let modified = info[.modificationDate] as? Date,
                      Date.now.timeIntervalSince(modified) > 7 * 24 * 3600 {
                remove = true
            }
            if remove { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private struct Snapshot: Equatable {
        let size: Int64
        let modified: [Int]
        let changed: [Int]
    }

    private static func snapshot(_ url: URL) -> Snapshot? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Snapshot(size: Int64(info.st_size),
                        modified: [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec],
                        changed: [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec])
    }

    private static func isRegularNonSymlink(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFREG
    }

    /// Opens a private copy of the database at `url`. Throws `TableError`
    /// with a plain sentence; the original is never touched.
    public static func open(_ url: URL, timeLimit: Duration = .seconds(2)) async throws -> SQLiteTableFile {
        cleanupStaleCopies()
        guard isRegularNonSymlink(url) else { throw TableError.unreadable }
        let mainSize = snapshot(url)?.size ?? -1
        guard mainSize >= 0 else { throw TableError.unreadable }
        guard mainSize > 0 else { throw TableError.empty }
        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            head = try handle.read(upToCount: 16) ?? Data()
        } catch { throw TableError.unreadable }
        guard head.starts(with: Array("SQLite format 3\u{0}".utf8)) else { throw TableError.notADatabase }

        let wal = URL(fileURLWithPath: url.path + "-wal")
        let journal = URL(fileURLWithPath: url.path + "-journal")
        let sidecars = [wal, journal].filter { snapshot($0) != nil }
        let total = mainSize + sidecars.reduce(Int64(0)) { $0 + (snapshot($1)?.size ?? 0) }
        guard total <= Int64(largestCopy) else { throw TableError.tooLarge }
        let base = baseFolder()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
        if let free = (try? FileManager.default.attributesOfFileSystem(forPath: base.path))?[.systemFreeSize] as? NSNumber {
            guard free.int64Value >= total + 16 * 1_048_576 else { throw TableError.noSpace }
        }

        let folder = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try "\(getpid())".write(to: folder.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent("pid").path)
        } catch { throw TableError.unreadable }
        register(folder)

        let sources = [url] + sidecars
        // SQLite only recognises sidecars named after the database file, so
        // the copies are "db", "db-wal" and "db-journal".
        let names = ["db"] + sidecars.map { $0.path.hasSuffix("-wal") ? "db-wal" : "db-journal" }
        let destinations = names.map { folder.appendingPathComponent($0) }
        var copied = false
        for _ in 0..<10 {
            try TableError.checkCancelled()
            let before = sources.map { snapshot($0) }
            guard !before.contains(nil) else { break }
            do {
                for (source, destination) in zip(sources, destinations) {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.copyItem(at: source, to: destination)
                }
            } catch { break }
            let after = sources.map { snapshot($0) }
            let sizesMatch = zip(after, destinations).allSatisfy { pair in
                pair.0.map { FileManager.default.fileSize(atPath: pair.1.path) == $0.size } ?? false
            }
            if before == after, sizesMatch { copied = true; break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard copied else {
            unregister(folder)
            try? FileManager.default.removeItem(at: folder)
            throw TableError.changedWhileCopying
        }

        let copyPath = destinations[0].path
        let database: SQLiteDatabase
        do {
            database = try SQLiteDatabase(path: copyPath, readOnly: true, busyTimeoutMs: 2_000)
        } catch {
            // A hot journal or a WAL that needs recovery cannot be rolled
            // back through a read-only handle. The copy is ours alone, and
            // the authorizer below still refuses every write statement.
            do { database = try SQLiteDatabase(path: copyPath, readOnly: false, busyTimeoutMs: 2_000) }
            catch {
                unregister(folder)
                try? FileManager.default.removeItem(at: folder)
                throw TableError.damaged
            }
        }
        do {
            try database.applyUntrustedReadOnlyHardening()
            let ok = try database.withTimeLimit(timeLimit) { try $0.quickCheckOK() }
            guard ok else { throw TableError.damaged }
        } catch let error as TableError {
            database.close()
            unregister(folder)
            try? FileManager.default.removeItem(at: folder)
            throw error
        } catch let error as SQLiteError where error == .timedOut {
            database.close()
            unregister(folder)
            try? FileManager.default.removeItem(at: folder)
            throw TableError.timedOut
        } catch {
            database.close()
            unregister(folder)
            try? FileManager.default.removeItem(at: folder)
            throw TableError.damaged
        }
        return SQLiteTableFile(copyFolder: folder, database: database, timeLimit: timeLimit)
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        database.close()
        Self.unregister(copyFolder)
        try? FileManager.default.removeItem(at: copyFolder)
    }

    // MARK: - TableFile

    public func tables() async throws -> [TableInfo] {
        try await withTaskCancellationHandler { try self.tablesSync() } onCancel: { self.database.cancel() }
    }

    public func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage {
        try await withTaskCancellationHandler {
            try self.pageSync(table: table, offset: offset, limit: limit, sort: sort, filter: filter)
        } onCancel: { self.database.cancel() }
    }

    public func matchingCount(table: String, filter: TableFilter?) async throws -> Int64 {
        try await withTaskCancellationHandler { try self.matchingCountSync(table: table, filter: filter) } onCancel: { self.database.cancel() }
    }

    // MARK: - Queries (synchronous, on this actor)

    private func run<T>(_ body: (SQLiteDatabase) throws -> T) throws -> T {
        guard !closed else { throw TableError.closed }
        try TableError.checkCancelled()
        do {
            return try database.withTimeLimit(timeLimitValue) { try body($0) }
        } catch let error as SQLiteError {
            switch error {
            case .timedOut: throw TableError.timedOut
            case .interrupted: throw Task.isCancelled ? TableError.cancelled : TableError.timedOut
            case .closed: throw TableError.closed
            default: throw TableError("Context can't read this table. It may be damaged or unsafe.")
            }
        }
    }

    private func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        try run { try $0.query(sql, bindings: bindings) }
    }

    private func tablesSync() throws -> [TableInfo] {
        if let cachedTables { return cachedTables }
        let schema = try query("""
            SELECT name, type, sql FROM sqlite_schema
             WHERE type IN ('table', 'view') AND substr(name, 1, 7) <> 'sqlite_'
             ORDER BY name
            """)
        var result: [TableInfo] = []
        for row in schema.prefix(1_000) {
            let name = row.text(at: 0) ?? ""
            let type = row.text(at: 1) ?? ""
            let sql = row.text(at: 2) ?? ""
            guard !sql.uppercased().hasPrefix("CREATE VIRTUAL TABLE") else { continue }
            // A hostile view can make even asking its columns fail (its
            // stored functions are refused). List it with no columns; paging
            // it will fail the same way, per table, not for the whole file.
            let (columns, tooWide) = (try? columns(table: name)) ?? ([], false)
            let count = try? countSync(table: name, columns: columns, filter: nil)
            result.append(TableInfo(name: name, columns: columns, rowCount: count,
                                    isView: type == "view", isTooWide: tooWide))
        }
        cachedTables = result
        return result
    }

    private func columns(table: String) throws -> (columns: [TableColumn], tooWide: Bool) {
        let rows = try query("PRAGMA table_xinfo(\(table.sqlQuotedLiteral))")
        let all = rows.map { TableColumn(name: $0.text(at: 1) ?? "", declaredType: $0.text(at: 2) ?? "") }
        let tooWide = all.count > Self.largestColumnsShown
        return (Array(all.prefix(Self.largestColumnsShown)), tooWide)
    }

    private func columnsOrThrow(table: String) throws -> [TableColumn] {
        guard try tablesSync().contains(where: { $0.name == table }) else { throw TableError.noSuchTable }
        let (columns, tooWide) = try columns(table: table)
        guard !tooWide else { throw TableError.tooWide }
        return columns
    }

    private func filterClause(_ filter: TableFilter?, columns: [TableColumn]) throws -> (sql: String, bindings: [SQLiteValue]) {
        guard let filter else { return ("", []) }
        guard columns.contains(where: { $0.name == filter.column }) else {
            throw TableError("Context can't find that column.")
        }
        let column = filter.column.sqlQuotedIdentifier
        switch filter.op {
        case .contains:
            let escaped = filter.value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return (" WHERE CAST(\(column) AS TEXT) LIKE ?1 ESCAPE '\\'", [.text("%\(escaped)%")])
        case .isEqual:
            return (" WHERE \(column) = ?1", [Self.binding(filter.value)])
        case .greaterThan:
            return (" WHERE \(column) > ?1", [Self.binding(filter.value)])
        case .lessThan:
            return (" WHERE \(column) < ?1", [Self.binding(filter.value)])
        }
    }

    private static func binding(_ value: String) -> SQLiteValue {
        if let number = Int64(value) { return .int(number) }
        if let number = Double(value) { return .double(number) }
        return .text(value)
    }

    private func matchingCountSync(table: String, filter: TableFilter?) throws -> Int64 {
        try countSync(table: table, columns: try columnsOrThrow(table: table), filter: filter)
    }

    private func countSync(table: String, columns: [TableColumn], filter: TableFilter?) throws -> Int64 {
        let clause = try filterClause(filter, columns: columns)
        let rows = try query("SELECT count(*) FROM \(table.sqlQuotedIdentifier)\(clause.sql)", bindings: clause.bindings)
        return rows.first?.int(at: 0) ?? 0
    }

    private func pageSync(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) throws -> TablePage {
        let columns = try columnsOrThrow(table: table)
        let clause = try filterClause(filter, columns: columns)
        var expressions: [String] = []
        for column in columns {
            let quoted = column.name.sqlQuotedIdentifier
            expressions.append("typeof(\(quoted))")
            expressions.append("CASE WHEN typeof(\(quoted)) = 'blob' THEN NULL ELSE substr(CAST(\(quoted) AS TEXT), 1, \(TableCell.displayLimit + 1)) END")
            expressions.append("length(\(quoted))")
        }
        var sql = "SELECT \(expressions.joined(separator: ", ")) FROM \(table.sqlQuotedIdentifier)\(clause.sql)"
        if let sort {
            guard columns.contains(where: { $0.name == sort.column }) else {
                throw TableError("Context can't find that column.")
            }
            sql += " ORDER BY \(sort.column.sqlQuotedIdentifier) \(sort.direction == .ascending ? "ASC" : "DESC")"
        }
        var bindings = clause.bindings
        sql += " LIMIT ?\(bindings.count + 1) OFFSET ?\(bindings.count + 2)"
        bindings.append(.int(Int64(max(0, min(limit, 10_000)))))
        bindings.append(.int(Int64(max(0, offset))))
        let rows = try query(sql, bindings: bindings)
        let cells = rows.map { row -> [TableCell] in
            columns.indices.map { index in
                let type = row.text(at: index * 3) ?? "null"
                let value = row.text(at: index * 3 + 1) ?? ""
                let length = row.int(at: index * 3 + 2) ?? 0
                switch type {
                case "null": return .null
                case "blob": return .blob(byteCount: Int(length))
                case "integer": return Int64(value).map(TableCell.int) ?? .text(value)
                case "real": return Double(value).map(TableCell.double) ?? .text(value)
                default:
                    if length > TableCell.displayLimit {
                        return .text(String(value.prefix(TableCell.displayLimit)) + "… (truncated)")
                    }
                    return .text(value)
                }
            }
        }
        return TablePage(rows: cells, matchingCount: nil, offset: offset)
    }
}

extension FileManager {
    func fileSize(atPath path: String) -> Int64 {
        guard let attributes = try? attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else { return -1 }
        return size.int64Value
    }
}

/// The AI-facing reader: table names, columns with types, row counts and at
/// most five sample rows per table, for at most twenty tables. Each table,
/// column and sample block is its own passage, so any of them can be left
/// out on its own. Nothing here ever reads the whole file into passages.
public struct SQLiteReader: DocumentReader {
    public init() {}

    public var formats: Set<DocumentFormat> { [.sqlite] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        let tableFile: SQLiteTableFile
        do {
            tableFile = try await SQLiteTableFile.open(file.url)
        } catch let error as TableError where error == .tooLarge {
            throw DocumentError.tooLarge(limit: SQLiteTableFile.largestCopy)
        } catch {
            throw DocumentError.unreadable
        }
        do {
            return try await Self.passages(tableFile: tableFile)
        } catch let error as TableError where error == .tooLarge {
            throw DocumentError.tooLarge(limit: SQLiteTableFile.largestCopy)
        } catch is TableError {
            throw DocumentError.unreadable
        }
    }

    static func passages(tableFile: SQLiteTableFile) async throws -> [Passage] {
        let tables: [TableInfo]
        do { tables = try await tableFile.tables() } catch { await tableFile.close(); throw error }
        guard !tables.isEmpty else {
            await tableFile.close()
            return [Passage(id: Passage.id("t", 1, 1), text: "This database has no tables.", place: "Database")]
        }
        var passages: [Passage] = []
        for (index, table) in tables.prefix(20).enumerated() {
            let tableNumber = index + 1
            let countText = table.rowCount.map { "\($0) rows" } ?? "an unknown number of rows"
            let kind = table.isView ? "View" : "Table"
            passages.append(Passage(
                id: Passage.id("t", tableNumber, 1),
                text: "\(kind) \(table.name): \(countText), \(table.columns.count) columns.",
                place: "\(kind) \(table.name)"))
            for (columnIndex, column) in table.columns.enumerated() {
                let type = column.declaredType.isEmpty ? "" : " (\(column.declaredType))"
                passages.append(Passage(
                    id: Passage.id("t", tableNumber, columnIndex + 2),
                    text: "Column \(column.name)\(type) in \(table.name).",
                    place: "\(table.name), column \(column.name)"))
            }
            let sampleID = Passage.id("t", tableNumber, table.columns.count + 2)
            if table.isTooWide {
                passages.append(Passage(id: sampleID,
                    text: "Sample rows for \(table.name) were not read because the table has too many columns.",
                    place: "\(table.name), sample rows"))
            } else {
                do {
                    let sample = try await tableFile.page(table: table.name, offset: 0, limit: 5, sort: nil, filter: nil)
                    let lines = sample.rows.map { row in
                        zip(table.columns, row).map { "\($0.name): \($1.displayText)" }.joined(separator: "; ")
                    }
                    passages.append(Passage(id: sampleID,
                        text: lines.isEmpty ? "No sample rows in \(table.name)." : "Sample rows from \(table.name):\n" + lines.joined(separator: "\n"),
                        place: "\(table.name), sample rows"))
                } catch {
                    passages.append(Passage(id: sampleID,
                        text: "Sample rows for \(table.name) could not be read safely.",
                        place: "\(table.name), sample rows"))
                }
            }
        }
        await tableFile.close()
        return passages
    }
}
