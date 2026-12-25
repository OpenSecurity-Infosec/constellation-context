import Foundation
import SQLite3

/// Reading a database file that came from someone else.
///
/// Nothing here changes a normal connection. Open a private copy, call
/// `hardenForUntrustedFile()`, then `readUntrustedSchema()`, then read only
/// through `untrustedQuery`. Three layers hold a hostile file back:
///
/// 1. An authorizer allows a plain SELECT over the file's own tables and views.
/// 2. Limits keep one value, one pattern and one program small.
/// 3. SQLite can stop a query only between loop rounds, not inside a function
///    or a long straight run of them. So before a query that runs formulas from
///    the file (a view or a generated column), its compiled program is listed
///    with EXPLAIN. Every function in it must be known, and together they
///    must be cheap enough for one round. EXPLAIN also shows functions the
///    authorizer never hears about, such as those in generated columns.
///
/// Compiling can't be stopped either, so `SQLiteViewSizes` looks at a view first.
extension SQLiteDatabase {
    /// What a query may cost.
    public enum UntrustedWork: Sendable {
        /// Our own SELECT over stored values. No formula from the file runs.
        case stored
        /// Formulas from the file run.
        case formulas
    }

    /// The largest value a formula may read or make, in bytes.
    public static let largestFormulaValue = 50_000
    /// The largest stored value our own queries load, in bytes.
    public static let largestStoredValue = 10_000_000
    /// The longest LIKE or GLOB pattern, in bytes.
    public static let longestPattern = 1_000
    static let longestFormulaPattern = 100

    /// Call before anything is read. `isCancelled` is asked while a query runs.
    public func hardenForUntrustedFile(isCancelled: @escaping @Sendable () -> Bool) throws {
        for pragma in ["trusted_schema = OFF", "cell_size_check = ON", "mmap_size = 0", "query_only = ON"] {
            try execute("PRAGMA \(pragma)")
        }
        let state = UntrustedState()
        try withHandle { db in
            // Also holds for each table's own definition, names and all: one
            // that is over the limit keeps the whole file from opening.
            sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, Int32(Self.largestStoredValue))
            sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 500)
            sqlite3_limit(db, SQLITE_LIMIT_COMPOUND_SELECT, 50)
            sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
            sqlite3_limit(db, SQLITE_LIMIT_WORKER_THREADS, 0)
            let code = sqlite3_set_authorizer(db, untrustedAuthorizer, Unmanaged.passUnretained(state).toOpaque())
            guard code == SQLITE_OK else { throw SQLiteError.from(code: code, phase: .open) }
        }
        untrusted = state
        stopRequested = isCancelled
    }

    public struct UntrustedItem: Sendable, Equatable {
        /// A side table holds the insides of a virtual table, such as
        /// `ft_content` of the full-text table `ft`.
        public enum Kind: Sendable, Equatable { case table, view, virtualTable, sideTable }
        public let name: String
        public let kind: Kind
        public let hasGeneratedColumns: Bool
    }

    /// The file's tables and views by name, at most `limit`, and how many there
    /// are. Afterwards only these can be read.
    public func readUntrustedSchema(limit: Int) throws -> (items: [UntrustedItem], total: Int) {
        guard let state = untrusted else { throw SQLiteError.closed }
        state.isReadingSchema = true
        defer { state.isReadingSchema = false }
        try prepareLimits(.stored)
        // A virtual table has no page of its own (rootpage 0).
        let rows = try query("""
            SELECT name, type, ifnull(rootpage, 0), CASE type WHEN 'view' THEN sql END FROM sqlite_schema
             WHERE type IN ('table', 'view') ORDER BY name
            """)
        // Hidden 2 is a generated column worked out on every read.
        let generated = Set(try query("""
            SELECT DISTINCT m.name FROM sqlite_schema AS m, pragma_table_xinfo(m.name) AS x
             WHERE m.type = 'table' AND m.rootpage > 0 AND x.hidden = 2
            """).compactMap { $0.text(at: 0) })
        let side = try sideTables(state)
        var items: [UntrustedItem] = []
        var total = 0
        var views: [String: String] = [:]
        for row in rows {
            guard let name = row.text(at: 0) else { continue }
            let isVirtual = row.text(at: 1) == "table" && (row.int(at: 2) ?? 0) <= 0
            if isVirtual { state.virtualTables.insert(name.lowercased()) } else { state.readable.insert(name.lowercased()) }
            if row.text(at: 1) == "view" { views[name.lowercased()] = row.text(at: 3) ?? "" }
            guard !name.lowercased().hasPrefix("sqlite_") else { continue }
            total += 1
            guard items.count < limit else { continue }
            items.append(UntrustedItem(
                name: name, kind: isVirtual ? .virtualTable : row.text(at: 1) == "view" ? .view : side.contains(name) ? .sideTable : .table,
                hasGeneratedColumns: generated.contains(name)))
        }
        state.viewSizes = SQLiteViewSizes(texts: views)
        return (items, total)
    }

    /// SQLite knows which tables are the insides of a virtual table. To list
    /// them it also starts to compile every view, for its columns, and nothing
    /// could stop a hostile one. So every SELECT is refused meanwhile: the list
    /// needs none, and SQLite goes on without those columns.
    private func sideTables(_ state: UntrustedState) throws -> Set<String> {
        state.isListingTables = true
        defer {
            state.isListingTables = false
            state.refusal = nil
        }
        return Set(try query("PRAGMA main.table_list").filter { $0.text(at: 2) == "shadow" }.compactMap { $0.text(at: 1) })
    }

    /// Runs one SELECT over `table`, or its `PRAGMA table_xinfo`, inside the
    /// caller's time limit.
    public func untrustedQuery(
        _ sql: String, bindings: [SQLiteValue] = [], reading table: String, work: UntrustedWork
    ) throws -> [SQLiteRow] {
        guard let state = untrusted else { throw SQLiteError.closed }
        state.refusal = nil
        if state.viewSizes.isTooLarge(table) { throw UntrustedRefusal.tooComplicated }
        do {
            try prepareLimits(work)
            if work == .formulas, !sql.hasPrefix("PRAGMA") {
                try Self.checkCost(of: try query("EXPLAIN " + sql, bindings: bindings))
            }
            return try query(sql, bindings: bindings)
        } catch let error as SQLiteError {
            guard !error.isStop else { throw error }
            // SQLite refuses some itself, before it asks us. Only its message
            // tells which. The message can quote the file, so it goes no further.
            let message = error.code == SQLITE_ERROR ? try withHandle { String(cString: sqlite3_errmsg($0)) } : ""
            if let refusal = state.refusal { throw refusal }
            if message.hasPrefix("unsafe use of virtual table") { throw UntrustedRefusal.virtualTable }
            if message.hasPrefix("no such function") || message.hasPrefix("unsafe use of") { throw UntrustedRefusal.function }
            // The program was longer than the limit; SQLite reports that as
            // running out of memory.
            if error.code == SQLITE_NOMEM { throw UntrustedRefusal.tooComplicated }
            throw error
        }
    }

    private func prepareLimits(_ work: UntrustedWork) throws {
        let formulas = work == .formulas
        try withHandle { db in
            sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(formulas ? Self.largestFormulaValue : Self.largestStoredValue))
            sqlite3_limit(db, SQLITE_LIMIT_LIKE_PATTERN_LENGTH, Int32(formulas ? Self.longestFormulaPattern : Self.longestPattern))
            sqlite3_limit(db, SQLITE_LIMIT_VDBE_OP, formulas ? 10_000 : 25_000)
            // One round of a loop with a formula in it can be slow, so look
            // at the clock after every round.
            checkProgress(every: formulas ? 1 : 1_000, on: db)
        }
    }

    /// The most one round may cost, in units of about 0.15 ms (one pass over
    /// the largest value): about half a second.
    static let largestCost = 3_500

    private static func checkCost(of program: [SQLiteRow]) throws {
        var cost = 0
        for row in program {
            switch row.text(at: 1) ?? "" {
            case "Function", "PureFunc", "AggStep", "AggStep1", "AggInverse", "AggValue", "AggFinal":
                // "like(2)": the name and the number of arguments.
                let parts = (row.text(at: 5) ?? "").split(separator: "(")
                let name = parts.first.map { $0.lowercased() } ?? ""
                guard let unit = UntrustedState.functions[name] else { throw UntrustedRefusal.function }
                // With a second argument, trimming compares every letter with
                // every letter.
                if name.hasSuffix("trim"), parts.last != "1)" { throw UntrustedRefusal.function }
                cost += unit
            case "Cast": cost += 1
            case "VOpen", "VFilter": throw UntrustedRefusal.virtualTable
            default: break
            }
        }
        guard cost <= largestCost else { throw UntrustedRefusal.tooComplicated }
    }
}

/// Why a stranger's formula was not run.
public enum UntrustedRefusal: Error, Sendable, Equatable {
    case function
    case virtualTable
    case tooComplicated
    case notReading
}

extension SQLiteError {
    var isStop: Bool { self == .timedOut || self == .interrupted || self == .closed }
}

/// What the authorizer knows. Guarded by the connection's turn: SQLite calls
/// the authorizer only while a statement is being prepared or run.
final class UntrustedState {
    /// Allowed functions and what one call can cost, in passes over the
    /// largest value. `instr` and `replace` are missing because one call can
    /// take the square of that.
    static let functions: [String: Int] = [
        "typeof": 0, "octet_length": 0, "coalesce": 0, "ifnull": 0, "nullif": 0, "iif": 0, "if": 0,
        "likely": 0, "unlikely": 0, "likelihood": 0, "char": 0, "unicode": 0, "sign": 1, "count": 0,
        "row_number": 0, "rank": 0, "dense_rank": 0,
        "abs": 1, "avg": 1, "concat": 1, "concat_ws": 1, "date": 1, "datetime": 1, "format": 1,
        "group_concat": 1, "hex": 1, "julianday": 1, "length": 1, "lower": 1, "ltrim": 1, "max": 1,
        "min": 1, "printf": 1, "round": 1, "rtrim": 1, "strftime": 1, "string_agg": 1, "substr": 1,
        "substring": 1, "sum": 1, "time": 1, "timediff": 1, "total": 1, "trim": 1, "unhex": 1,
        "unixepoch": 1, "upper": 1, "current_date": 0, "current_time": 0, "current_timestamp": 0,
        "like": 70, "glob": 70
    ]

    var readable: Set<String> = ["sqlite_master", "sqlite_schema"]
    var virtualTables: Set<String> = []
    var viewSizes = SQLiteViewSizes(texts: [:])
    var isReadingSchema = false
    var isListingTables = false
    var refusal: UntrustedRefusal?

    func refuse(_ reason: UntrustedRefusal) -> Int32 {
        if refusal == nil { refusal = reason }
        return SQLITE_DENY
    }
}

private let untrustedAuthorizer: @convention(c) (
    UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
    UnsafePointer<CChar>?, UnsafePointer<CChar>?
) -> Int32 = { context, action, first, second, _, _ in
    guard let context else { return SQLITE_DENY }
    let state = Unmanaged<UntrustedState>.fromOpaque(context).takeUnretainedValue()
    func name(_ pointer: UnsafePointer<CChar>?) -> String { pointer.map { String(cString: $0).lowercased() } ?? "" }
    if state.isListingTables, action != SQLITE_PRAGMA || name(first) != "table_list" { return SQLITE_DENY }
    switch action {
    case SQLITE_PRAGMA where state.isListingTables:
        return SQLITE_OK
    case SQLITE_SELECT, SQLITE_RECURSIVE:
        return SQLITE_OK
    case SQLITE_READ:
        let table = name(first)
        if state.virtualTables.contains(table) { return state.refuse(.virtualTable) }
        if state.readable.contains(table) { return SQLITE_OK }
        if state.isReadingSchema, table == "pragma_table_xinfo" { return SQLITE_OK }
        // With no column this can be a name made up inside the query, such as
        // a WITH table, so only a real column proves a table we don't know:
        // one of SQLite's built-in virtual tables.
        return name(second).isEmpty ? SQLITE_OK : state.refuse(.virtualTable)
    case SQLITE_FUNCTION:
        return UntrustedState.functions[name(second)] != nil ? SQLITE_OK : state.refuse(.function)
    case SQLITE_PRAGMA:
        return name(first) == "table_xinfo" ? SQLITE_OK : state.refuse(.notReading)
    default:
        return state.refuse(.notReading)
    }
}
