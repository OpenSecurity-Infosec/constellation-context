import Foundation
import SQLite3

/// A C macro the Swift importer drops: SQLite copies the bytes before returning.
private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One SQLite connection.
///
/// Threading rule: use it from any thread; calls take turns. `transaction`,
/// `withTimeLimit` and `migrate` keep the turn until their body returns, so no
/// other thread's statement can slip in, and the wait for a turn does not count
/// against a time limit. Inside a body, use the connection on the same thread
/// only: waiting there for another thread that uses it is a deadlock. `cancel`
/// is the one call that does not wait.
///
/// `@unchecked Sendable`: `turn` guards every stored property. `handleGuard` also
/// covers changes to `db`, so `cancel` can read it without waiting for a turn.
public final class SQLiteDatabase: @unchecked Sendable {
    private let turn = NSRecursiveLock()
    private let handleGuard = NSLock()
    private var db: OpaquePointer?
    private let readOnly: Bool
    private let busyTimeoutMs: Int32
    private var inTransaction = false
    private var deadline: ContinuousClock.Instant?
    private var timedOut = false
    /// Set only for a stranger's file (`SQLiteHardening`). The authorizer reads it.
    var untrusted: UntrustedState?
    /// Asked during a statement; true stops it with `.interrupted`. Nil for our own files.
    var stopRequested: (() -> Bool)?

    /// Opens a database, or a private in-memory one when `path` is nil.
    /// `readOnly` never creates or changes the file.
    public init(path: String?, readOnly: Bool = false, busyTimeoutMs: Int32 = 5_000) throws {
        self.readOnly = readOnly
        self.busyTimeoutMs = busyTimeoutMs
        var handle: OpaquePointer?
        let access = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let code = sqlite3_open_v2(path ?? ":memory:", &handle, access | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            sqlite3_close_v2(handle)
            throw SQLiteError.from(code: code, phase: .open)
        }
        db = handle
        sqlite3_busy_timeout(handle, busyTimeoutMs)
        checkProgress(every: 1_000, on: handle)
    }

    /// Looks at the deadline, and at `stopRequested` when it is set, after
    /// about this many of SQLite's own steps.
    func checkProgress(every steps: Int32, on handle: OpaquePointer) {
        sqlite3_progress_handler(handle, steps, { context in
            guard let context else { return 0 }
            // Runs inside a statement, on the thread that has the turn.
            let database = Unmanaged<SQLiteDatabase>.fromOpaque(context).takeUnretainedValue()
            guard database.isPastDeadline else { return database.stopRequested?() == true ? 1 : 0 }
            database.timedOut = true
            return 1
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit { sqlite3_close_v2(db) }

    /// Waits for its turn, then closes. Later calls throw `.closed`.
    public func close() {
        turn.withLock {
            handleGuard.withLock {
                sqlite3_close_v2(db)
                db = nil
                untrusted = nil
            }
        }
    }

    /// Stops the statement running now, whichever thread started it; that call
    /// throws `.interrupted`. Does nothing when no statement is running.
    public func cancel() {
        handleGuard.withLock {
            if let db { sqlite3_interrupt(db) }
        }
    }

    // MARK: - Statements

    /// Runs one statement and returns every row.
    public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        try run(sql, bindings: bindings).rows
    }

    /// Runs one statement and returns the number of rows it changed.
    @discardableResult
    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws -> Int64 {
        try run(sql, bindings: bindings).changes
    }

    /// Runs several statements split by semicolons. For our own schema only.
    public func executeScript(_ script: String) throws {
        try withHandle { db in
            try check(sqlite3_exec(db, script, nil, nil, nil), .step)
        }
    }

    private func run(_ sql: String, bindings: [SQLiteValue]) throws -> (rows: [SQLiteRow], changes: Int64) {
        try withHandle { db in
            var prepared: OpaquePointer?
            try check(sqlite3_prepare_v2(db, sql, -1, &prepared, nil), .prepare)
            guard let statement = prepared else { throw SQLiteError.prepareFailed(code: SQLITE_MISUSE) }
            defer { sqlite3_finalize(statement) }
            for (index, value) in bindings.enumerated() {
                try check(Self.bind(value, to: statement, at: Int32(index + 1)), .bind)
            }
            var rows: [SQLiteRow] = []
            var code = sqlite3_step(statement)
            while code == SQLITE_ROW {
                rows.append(SQLiteRow(values: (0..<sqlite3_column_count(statement)).map { Self.column(statement, $0) }))
                code = sqlite3_step(statement)
            }
            if code != SQLITE_DONE { try check(code, .step) }
            return (rows, sqlite3_changes64(db))
        }
    }

    /// Takes a turn and hands over the open connection.
    func withHandle<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try turn.withLock {
            guard let db else { throw SQLiteError.closed }
            timedOut = false
            if let deadline {
                // Waiting for another connection's lock must not outlast the limit.
                let left = ContinuousClock.now.duration(to: deadline) / Duration.milliseconds(1)
                guard left > 0 else { throw SQLiteError.timedOut }
                sqlite3_busy_timeout(db, Int32(min(left.rounded(.up), Double(busyTimeoutMs))))
            }
            return try body(db)
        }
    }

    private func check(_ code: Int32, _ phase: SQLiteError.Phase) throws {
        guard code != SQLITE_OK else { return }
        let error = SQLiteError.from(code: code, phase: phase)
        if case .busy = error, isPastDeadline { throw SQLiteError.timedOut }
        throw timedOut ? .timedOut : error
    }

    /// Text goes in with its byte count, so a NUL inside it survives.
    private static func bind(_ value: SQLiteValue, to statement: OpaquePointer, at index: Int32) -> Int32 {
        switch value {
        case .null: sqlite3_bind_null(statement, index)
        case .int(let number): sqlite3_bind_int64(statement, index, number)
        case .double(let number): sqlite3_bind_double(statement, index, number)
        case .text(let text):
            text.withCString {
                sqlite3_bind_text64(statement, index, $0, UInt64(text.utf8.count), sqliteTransient, UInt8(SQLITE_UTF8))
            }
        case .blob(let data) where data.isEmpty: sqlite3_bind_zeroblob(statement, index, 0)
        case .blob(let data):
            data.withUnsafeBytes { sqlite3_bind_blob64(statement, index, $0.baseAddress, UInt64($0.count), sqliteTransient) }
        }
    }

    private static func column(_ statement: OpaquePointer, _ index: Int32) -> SQLiteValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: return .int(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: return .double(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            guard let bytes = sqlite3_column_text(statement, index) else { return .text("") }
            let count = Int(sqlite3_column_bytes(statement, index))
            return .text(String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self))
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(statement, index) else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index))))
        default: return .null
        }
    }

    // MARK: - Transactions and time limits

    /// Runs `body` in a transaction and rolls back if it, or the commit, throws.
    /// A writer takes the write lock at once. A read-only connection gets one
    /// steady view of the data. A transaction inside a transaction throws.
    @discardableResult
    public func transaction<T>(_ body: (SQLiteDatabase) throws -> T) throws -> T {
        try turn.withLock {
            guard !inTransaction else { throw SQLiteError.nestedTransaction }
            try execute(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
            inTransaction = true
            defer { inTransaction = false }
            do {
                let result = try body(self)
                try execute("COMMIT")
                return result
            } catch {
                // Straight to SQLite: a spent time limit must not stop this.
                let limit = deadline
                deadline = nil
                if let db { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
                deadline = limit
                throw error
            }
        }
    }

    /// Statements in `body` throw `.timedOut` once `limit` has passed. The clock
    /// starts when the turn does. An inner limit cannot extend an outer one.
    public func withTimeLimit<T>(_ limit: Duration, _ body: (SQLiteDatabase) throws -> T) throws -> T {
        try turn.withLock {
            let outer = deadline
            let end = ContinuousClock.now.advanced(by: limit)
            deadline = outer.map { min($0, end) } ?? end
            defer {
                deadline = outer
                if outer == nil, let db { sqlite3_busy_timeout(db, busyTimeoutMs) }
            }
            return try body(self)
        }
    }

    private var isPastDeadline: Bool { deadline.map { ContinuousClock.now >= $0 } ?? false }

    // MARK: - Pragmas and schema versions

    /// Reads or sets a pragma and returns its first value. `value` is a literal
    /// from our own code, never user text.
    @discardableResult
    public func pragma(_ name: String, value: String? = nil) throws -> SQLiteValue {
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0 == "_" }) else {
            throw SQLiteError.prepareFailed(code: SQLITE_ERROR)
        }
        return try query("PRAGMA \(name)" + (value.map { " = \($0)" } ?? "")).first?[0] ?? .null
    }

    public func userVersion() throws -> Int32 {
        Int32(try query("PRAGMA user_version").first?.int(at: 0) ?? 0)
    }

    public func setUserVersion(_ version: Int32) throws {
        try execute("PRAGMA user_version = \(version)")
    }

    /// Brings the schema up to `target` in one transaction: `apply(n, db)` turns
    /// version n into n + 1. Throws `.newerVersion`, and changes nothing, when a
    /// newer build of the app wrote the file.
    public func migrate(to target: Int32, apply: (Int32, SQLiteDatabase) throws -> Void) throws {
        func needsWork() throws -> Bool {
            let found = try userVersion()
            guard found <= target else { throw SQLiteError.newerVersion(found: found, supported: target) }
            return found < target
        }
        guard try needsWork() else { return }
        try transaction { db in
            // Look again: another process may have migrated while we waited.
            guard try needsWork() else { return }
            for version in try db.userVersion()..<target {
                try apply(version, db)
                try db.setUserVersion(version + 1)
            }
        }
    }

    /// True when the file is sound, false when it is damaged or not a database.
    /// Throws for anything else, such as busy or timed out: that is not damage.
    public func quickCheckOK() throws -> Bool {
        do {
            return try query("PRAGMA quick_check(1)").first?.text(at: 0) == "ok"
        } catch let error as SQLiteError where [SQLITE_CORRUPT, SQLITE_NOTADB].contains(error.code) {
            return false
        }
    }
}
