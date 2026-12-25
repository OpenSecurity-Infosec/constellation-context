import Foundation
import SQLite3

/// sqliteTransient is a C macro the Swift importer drops; this is
/// the standard bit-cast spelling.
private let sqliteTransient: sqlite3_destructor_type = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A small, safe SQLite wrapper shared by later cards (untrusted-file
/// reading in C20, usage storage in M2, and the top-level index here).
///
/// Concurrency: `@unchecked Sendable` with reason — the raw connection
/// pointer is only touched while holding `lock`, and the progress
/// handler (which reads the deadline) only runs on a thread already
/// holding `lock` inside a stepping statement. `cancel()` uses
/// `sqlite3_interrupt`, which SQLite documents as thread-safe.
public final class SQLiteDatabase: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var inTransaction = false
    /// Absolute deadline (seconds since reference date) or nil.
    private var deadline: Double?
    private var timedOutFlag = false
    private let busyTimeoutMs: Int32

    /// Opens a database. Pass `path: nil` (or ":memory:") for a private
    /// in-memory database. `readOnly` opens with SQLITE_OPEN_READONLY
    /// and never creates the file.
    public init(path: String?, readOnly: Bool = false, busyTimeoutMs: Int32 = 5_000) throws {
        self.busyTimeoutMs = busyTimeoutMs
        var handle: OpaquePointer?
        let flags = Int32((readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)) | SQLITE_OPEN_FULLMUTEX)
        let target = path ?? ":memory:"
        let rc = sqlite3_open_v2(target, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw SQLiteError.from(code: rc, phase: "open")
        }
        db = handle
        sqlite3_busy_timeout(handle, busyTimeoutMs)
        installProgressHandler()
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
    }

    // MARK: - Progress handler (time limit / cancel)

    private func installProgressHandler() {
        guard let db else { return }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        sqlite3_progress_handler(db, 200, { userData in
            guard let userData else { return 0 }
            let database = Unmanaged<SQLiteDatabase>.fromOpaque(userData).takeUnretainedValue()
            guard let deadline = database.deadline else { return 0 }
            if Date().timeIntervalSinceReferenceDate > deadline {
                database.timedOutFlag = true
                return 1 // abort the running statement
            }
            return 0
        }, ctx)
    }

    /// Aborts any statement currently running on this connection.
    /// Safe to call from another thread.
    public func cancel() {
        // Deliberately lock-free: a running statement holds `lock`,
        // and sqlite3_interrupt is documented thread-safe. The
        // handle is set once at init; do not call cancel() racing
        // close().
        if let db { sqlite3_interrupt(db) }
    }

    /// Runs `body` with a wall-clock limit enforced through the
    /// progress handler. Throws `SQLiteError.timedOut` on expiry.
    public func withTimeLimit<T: Sendable>(_ seconds: Double, _ body: (SQLiteDatabase) throws -> T) throws -> T {
        lock.lock()
        let previous = deadline
        deadline = Date().timeIntervalSinceReferenceDate + seconds
        timedOutFlag = false
        lock.unlock()
        defer {
            lock.lock(); deadline = previous; lock.unlock()
        }
        do {
            return try body(self)
        } catch let error as SQLiteError where error == .timedOut || error == .interrupted {
            lock.lock(); let wasTimeout = timedOutFlag; lock.unlock()
            if wasTimeout { throw SQLiteError.timedOut }
            throw error
        }
    }

    // MARK: - Statements

    /// Runs a query and returns every row.
    public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        try perform(sql, bindings: bindings, collectRows: true).rows
    }

    /// Runs a statement that returns no rows; returns rows changed.
    @discardableResult
    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws -> Int64 {
        try perform(sql, bindings: bindings, collectRows: false).changes
    }

    private func perform(_ sql: String, bindings: [SQLiteValue], collectRows: Bool) throws -> (rows: [SQLiteRow], changes: Int64) {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw SQLiteError.closed }
        timedOutFlag = false
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SQLiteError.from(code: rc == SQLITE_OK ? SQLITE_MISUSE : rc, phase: "prepare")
        }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in bindings.enumerated() {
            let idx = Int32(i + 1)
            let brc: Int32
            switch value {
            case .null: brc = sqlite3_bind_null(stmt, idx)
            case .int(let v): brc = sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): brc = sqlite3_bind_double(stmt, idx, v)
            case .text(let s):
                brc = sqlite3_bind_text(stmt, idx, s, -1, sqliteTransient)
            case .blob(let d):
                brc = d.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, idx, raw.baseAddress, Int32(d.count), sqliteTransient)
                }
            }
            guard brc == SQLITE_OK else { throw SQLiteError.from(code: brc, phase: "bind") }
        }
        var rows: [SQLiteRow] = []
        while true {
            let src = sqlite3_step(stmt)
            if src == SQLITE_ROW {
                if collectRows {
                    let count = sqlite3_column_count(stmt)
                    var values: [SQLiteValue] = []
                    values.reserveCapacity(Int(count))
                    for col in 0..<count {
                        let type = sqlite3_column_type(stmt, col)
                        switch type {
                        case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(stmt, col)))
                        case SQLITE_FLOAT: values.append(.double(sqlite3_column_double(stmt, col)))
                        case SQLITE_TEXT:
                            if let c = sqlite3_column_text(stmt, col) {
                                let n = sqlite3_column_bytes(stmt, col)
                                values.append(.text(String(decoding: UnsafeBufferPointer(start: c, count: Int(n)), as: UTF8.self)))
                            } else { values.append(.text("")) }
                        case SQLITE_BLOB:
                            let n = sqlite3_column_bytes(stmt, col)
                            if n > 0, let p = sqlite3_column_blob(stmt, col) {
                                values.append(.blob(Data(bytes: p, count: Int(n))))
                            } else { values.append(.blob(Data())) }
                        default: values.append(.null)
                        }
                    }
                    rows.append(SQLiteRow(values: values))
                }
                continue
            }
            if src == SQLITE_DONE { break }
            if timedOutFlag { throw SQLiteError.timedOut }
            throw SQLiteError.from(code: src, phase: "step")
        }
        return (rows, Int64(sqlite3_changes(db)))
    }

    // MARK: - Transactions

    /// Runs `body` inside a transaction. Any error thrown by `body` (or
    /// a failing COMMIT) rolls back. Transactions do not nest.
    public func transaction<T: Sendable>(_ body: (SQLiteDatabase) throws -> T) throws -> T {
        lock.lock()
        guard !inTransaction else { lock.unlock(); throw SQLiteError.nestedTransaction }
        inTransaction = true
        lock.unlock()
        defer {
            lock.lock(); inTransaction = false; lock.unlock()
        }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body(self)
            try execute("COMMIT")
            return result
        } catch {
            _ = try? execute("ROLLBACK")
            throw error
        }
    }

    // MARK: - Pragmas and migrations

    /// Sets a pragma and returns its (first row, first column) value.
    @discardableResult
    public func pragma(_ name: String, value: String? = nil) throws -> SQLiteValue {
        let clean = name.filter { $0.isLetter || $0 == "_" }
        guard !clean.isEmpty, clean == name else { throw SQLiteError.prepareFailed(code: SQLITE_ERROR) }
        let sql = value.map { "PRAGMA \(clean) = \($0)" } ?? "PRAGMA \(clean)"
        // Pragma assignment values are identifiers/numbers only here;
        // callers pass literals like WAL or 5000, never user text.
        let rows = try query(sql)
        return rows.first?[0] ?? .null
    }

    public func userVersion() throws -> Int32 {
        Int32(try query("PRAGMA user_version").first?.int(at: 0) ?? 0)
    }

    public func setUserVersion(_ version: Int32) throws {
        _ = try execute("PRAGMA user_version = \(max(0, version))")
    }

    /// Runs numbered migration steps (`apply(step)` builds schema for
    /// version `step + 1`) inside one transaction, advancing
    /// `user_version` step by step. Already-applied steps are skipped.
    public func migrate(to target: Int32, apply: (Int32, SQLiteDatabase) throws -> Void) throws {
        let current = try userVersion()
        guard current < target else { return }
        do {
            try transaction { db in
                var v = try db.userVersion()
                while v < target {
                    try apply(v, db)
                    v += 1
                    try db.setUserVersion(v)
                }
            }
        } catch let error as SQLiteError {
            throw error
        } catch {
            throw SQLiteError.migrationFailed(code: SQLITE_ERROR)
        }
    }

    /// Executes one or more semicolon-separated trusted statements
    /// (schema DDL written by us, never user input).
    public func executeScript(_ script: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw SQLiteError.closed }
        timedOutFlag = false
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, script, nil, nil, &errMsg)
        if let errMsg { sqlite3_free(errMsg) }
        guard rc == SQLITE_OK else {
            if timedOutFlag { throw SQLiteError.timedOut }
            throw SQLiteError.from(code: rc, phase: "step")
        }
    }

    /// Quick integrity check. Returns true only for "ok".
    public func quickCheckOK() -> Bool {
        (try? query("PRAGMA quick_check").first?.text(at: 0)) == "ok"
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }
}
