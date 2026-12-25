import ContextSQLite
import Foundation
import Testing

@Suite struct SQLiteDatabaseTests {
    @Test func typedBindingRoundTrip() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.execute("CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT, score REAL, data BLOB, note TEXT)")
        try db.execute("INSERT INTO t VALUES(1, ?, ?, ?, NULL)",
                       bindings: [.text("Ada"), .double(3.5), .blob(Data([1, 2, 3]))])
        let rows = try db.query("SELECT id, name, score, data, note FROM t WHERE name = ?", bindings: [.text("Ada")])
        #expect(rows.count == 1)
        #expect(rows[0].int(at: 0) == 1)
        #expect(rows[0].text(at: 1) == "Ada")
        #expect(rows[0].double(at: 2) == 3.5)
        #expect(rows[0][3] == .blob(Data([1, 2, 3])))
        #expect(rows[0][4] == .null)
        #expect(try db.query("SELECT id FROM t WHERE id = 99").isEmpty)
    }

    @Test func transactionRollsBackOnError() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.execute("CREATE TABLE t(id INTEGER PRIMARY KEY)")
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try db.transaction { db in
                _ = try db.execute("INSERT INTO t VALUES(1)")
                throw Boom()
            }
        }
        #expect(try db.query("SELECT count(*) FROM t").first?.int(at: 0) == 0)
        try db.transaction { db in _ = try db.execute("INSERT INTO t VALUES(2)") }
        #expect(try db.query("SELECT count(*) FROM t").first?.int(at: 0) == 1)
    }

    @Test func nestedTransactionIsRejected() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.execute("CREATE TABLE t(id INTEGER)")
        #expect(throws: SQLiteError.nestedTransaction) {
            try db.transaction { db in
                try db.transaction { _ in }
            }
        }
    }

    @Test func constraintErrorCarriesNoValuesOrPaths() throws {
        let secret = "s3cr3t-value-xyzzy"
        let db = try SQLiteDatabase(path: nil)
        try db.execute("CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT UNIQUE)")
        try db.execute("INSERT INTO t VALUES(1, ?)", bindings: [.text(secret)])
        do {
            _ = try db.execute("INSERT INTO t VALUES(2, ?)", bindings: [.text(secret)])
            Issue.record("expected constraint failure")
        } catch let error as SQLiteError {
            #expect(error == .constraintFailed(code: 19))
            #expect(!error.description.contains(secret))
        }
    }

    @Test func migrationsRunOnceAndAdvanceVersion() throws {
        let db = try SQLiteDatabase(path: nil)
        var applied: [Int32] = []
        try db.migrate(to: 2) { version, db in
            applied.append(version)
            _ = try db.execute("CREATE TABLE t\(version)(id INTEGER)")
        }
        #expect(applied == [0, 1])
        #expect(try db.userVersion() == 2)
        try db.migrate(to: 2) { version, _ in applied.append(version) }
        #expect(applied == [0, 1], "second migrate is a no-op")
    }

    @Test func busyTimeoutIsApplied() throws {
        let db = try SQLiteDatabase(path: nil, busyTimeoutMs: 1234)
        #expect(try db.pragma("busy_timeout") == .int(1234))
    }

    @Test func readOnlyOpenDoesNotCreateOrWrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sqlite-ro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("ro.sqlite").path(percentEncoded: false)
        #expect(throws: SQLiteError.self) { _ = try SQLiteDatabase(path: path, readOnly: true) }
        let db = try SQLiteDatabase(path: path)
        try db.execute("CREATE TABLE t(id INTEGER)")
        db.close()
        let ro = try SQLiteDatabase(path: path, readOnly: true)
        #expect(try ro.query("SELECT count(*) FROM (SELECT name FROM sqlite_schema WHERE name='t')").first?.int(at: 0) == 1)
        #expect(throws: SQLiteError.self) { _ = try ro.execute("INSERT INTO t VALUES(1)") }
    }

    @Test func timeLimitAbortsLongQuery() throws {
        let db = try SQLiteDatabase(path: nil)
        let sql = "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 100000000) SELECT count(*) FROM c"
        #expect(throws: SQLiteError.self) {
            try db.withTimeLimit(0.05) { try $0.query(sql) }
        }
        // Connection is still usable afterwards.
        #expect(try db.execute("CREATE TABLE after_limit(id INTEGER)") == 0)
    }

    @Test func cancelAbortsLongQueryFromAnotherThread() async throws {
        let db = try SQLiteDatabase(path: nil)
        let sql = "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 100000000) SELECT count(*) FROM c"
        let queryError = Mutex<Error?>(nil)
        let done = Mutex(false)
        let thread = Thread {
            _ = try? db.query(sql)
            done.withLock { $0 = true }
        }
        // First run one quick query so any lazy setup is done.
        _ = try db.query("SELECT 1")
        thread.start()
        try await Task.sleep(nanoseconds: 150_000_000)
        db.cancel()
        let deadline = Date().addingTimeInterval(5)
        while !done.withLock({ $0 }), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(done.withLock { $0 })
        _ = queryError.withLock { $0 }
    }

    @Test func scriptExecutesTriggers() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.executeScript("""
        CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT);
        CREATE TABLE log(v TEXT);
        CREATE TRIGGER trg AFTER INSERT ON t BEGIN
          INSERT INTO log VALUES (new.v);
        END;
        """)
        try db.execute("INSERT INTO t(v) VALUES('x')")
        #expect(try db.query("SELECT v FROM log").first?.text(at: 0) == "x")
    }

    @Test func closedDatabaseThrows() throws {
        let db = try SQLiteDatabase(path: nil)
        db.close()
        #expect(throws: SQLiteError.closed) { _ = try db.query("SELECT 1") }
    }
}

/// Minimal lock-based box for the cancel test (Foundation Mutex is
/// in Synchronization on macOS 15; use NSLock to keep it obvious).
final class Mutex<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }
}
