import ContextSQLite
import Foundation
import Synchronization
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
        #expect(throws: SQLiteError.timedOut) {
            try db.withTimeLimit(.milliseconds(50)) { try $0.query(sql) }
        }
        // Connection is still usable afterwards.
        #expect(try db.execute("CREATE TABLE after_limit(id INTEGER)") == 0)
    }

    @Test func cancelAbortsLongQueryFromAnotherThread() throws {
        let db = try SQLiteDatabase(path: nil)
        let caught = Mutex<SQLiteError?>(nil)
        let done = Atomic(false)
        onThreads(2) { index in
            if index == 0 {
                do { _ = try db.query(Self.endless) } catch { caught.withLock { $0 = error as? SQLiteError } }
                done.store(true, ordering: .releasing)
            } else {
                while !done.load(ordering: .acquiring) { db.cancel(); usleep(1_000) }
            }
        }
        #expect(caught.withLock { $0 } == .interrupted)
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

    // MARK: - Values

    @Test func nulInsideTextSurvives() throws {
        let db = try SQLiteDatabase(path: nil)
        let row = try db.query("SELECT ?1, length(CAST(?1 AS BLOB))", bindings: [.text("abc\0def")])[0]
        #expect(row[0] == .text("abc\0def"))
        #expect(row[1] == .int(7))
    }

    @Test func emptyTextAndBlobAreNotNull() throws {
        let db = try SQLiteDatabase(path: nil)
        let row = try db.query("SELECT ?, ?", bindings: [.text(""), .blob(Data())])[0]
        #expect(row.values == [.text(""), .blob(Data())])
    }

    @Test func numbersTooBigForAnIntegerAreNil() throws {
        let row = try SQLiteDatabase(path: nil).query("SELECT 1e300, -1e300, 9e999, 9223372036854775808.0, -3.7")[0]
        for index in 0..<4 { #expect(row.int(at: index) == nil) }
        #expect(row.int(at: 4) == -3)
        #expect(row.double(at: 0) == 1e300)
    }

    // MARK: - Taking turns

    @Test func eightThreadsShareOneConnection() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.execute("CREATE TABLE t(n INTEGER)")
        try db.execute("INSERT INTO t VALUES(0)")
        let errors = onThreads(8) { _ in
            for _ in 0..<50 {
                try db.transaction { db in
                    let n = try db.query("SELECT n FROM t")[0].int(at: 0) ?? 0
                    try db.execute("UPDATE t SET n = ?", bindings: [.int(n + 1)])
                }
            }
        }
        #expect(errors.isEmpty)
        #expect(try db.query("SELECT n FROM t")[0].int(at: 0) == 400)
    }

    @Test func anotherThreadCannotJoinAnOpenTransaction() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.execute("CREATE TABLE t(who TEXT)")
        struct Undo: Error {}
        let open = DispatchSemaphore(value: 0)
        let errors = onThreads(2) { index in
            if index == 0 {
                try? db.transaction { db in
                    try db.execute("INSERT INTO t VALUES('rolled back')")
                    open.signal()
                    usleep(100_000)
                    throw Undo()
                }
            } else {
                open.wait()
                try db.execute("INSERT INTO t VALUES('kept')")
            }
        }
        #expect(errors.isEmpty)
        #expect(try db.query("SELECT who FROM t").map { $0.text(at: 0) } == ["kept"])
    }

    @Test func timeLimitCoversOnlyItsOwnThread() throws {
        let db = try SQLiteDatabase(path: nil)
        let limited = DispatchSemaphore(value: 0)
        let errors = onThreads(2) { index in
            if index == 0 {
                try db.withTimeLimit(.milliseconds(50)) { _ in
                    limited.signal()
                    usleep(100_000)
                }
            } else {
                limited.wait()
                _ = try db.query(Self.counting(to: 300_000))
            }
        }
        #expect(errors.isEmpty)
    }

    @Test func innerTimeLimitCannotExtendTheOuterOne() throws {
        let db = try SQLiteDatabase(path: nil)
        #expect(throws: SQLiteError.timedOut) {
            try db.withTimeLimit(.milliseconds(50)) { db in
                try db.withTimeLimit(.seconds(60)) { try $0.query(Self.endless) }
            }
        }
    }

    @Test func manyShortStatementsStillTimeOut() throws {
        let db = try SQLiteDatabase(path: nil)
        #expect(throws: SQLiteError.timedOut) {
            try db.withTimeLimit(.milliseconds(50)) { db in
                for _ in 0..<100 { _ = try db.query("SELECT 1"); usleep(1_000) }
            }
        }
    }

    @Test func timedOutTransactionRollsBack() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.execute("CREATE TABLE t(id INTEGER)")
        #expect(throws: SQLiteError.timedOut) {
            try db.withTimeLimit(.milliseconds(50)) { db in
                try db.transaction { db in
                    try db.execute("INSERT INTO t VALUES(1)")
                    _ = try db.query(Self.endless)
                }
            }
        }
        #expect(try db.query("SELECT * FROM t").isEmpty)
        try db.transaction { try $0.execute("INSERT INTO t VALUES(2)") }
    }

    @Test func cancelRacingCloseIsClean() throws {
        for _ in 0..<1_000 {
            let db = try SQLiteDatabase(path: nil)
            let errors = onThreads(3) { index in
                switch index {
                case 0: for _ in 0..<20 { db.cancel() }
                case 1: db.close()
                default:
                    do { _ = try db.query("SELECT 1") } catch SQLiteError.closed {} catch SQLiteError.interrupted {}
                }
            }
            #expect(errors.isEmpty)
        }
    }

    // MARK: - Two connections, as in the usage table

    @Test(arguments: [false, true])
    func oneWritesWhileAnotherReads(readerIsReadOnly: Bool) throws {
        try withDatabaseFile { path in
            let writer = try SQLiteDatabase(path: path)
            #expect(try writer.pragma("journal_mode", value: "WAL") == .text("wal"))
            try writer.execute("CREATE TABLE t(a INTEGER, b INTEGER)")
            let reader = try SQLiteDatabase(path: path, readOnly: readerIsReadOnly)
            let done = Atomic(false)
            let errors = onThreads(2) { index in
                if index == 0 {
                    defer { done.store(true, ordering: .releasing) }
                    for n in Int64(0)..<500 {
                        try writer.transaction { db in
                            try db.execute("INSERT INTO t VALUES(?, 0)", bindings: [.int(n)])
                            try db.execute("UPDATE t SET b = a WHERE a = ?", bindings: [.int(n)])
                        }
                    }
                } else {
                    while !done.load(ordering: .acquiring) {
                        let half = try reader.query("SELECT count(*) FROM t WHERE a <> b")[0].int(at: 0)
                        #expect(half == 0, "saw half a transaction")
                    }
                }
            }
            #expect(errors.isEmpty)
            #expect(try reader.query("SELECT count(*) FROM t")[0].int(at: 0) == 500)
        }
    }

    @Test func readOnlyTransactionKeepsOneView() throws {
        try withDatabaseFile { path in
            let writer = try SQLiteDatabase(path: path)
            try writer.pragma("journal_mode", value: "WAL")
            try writer.execute("CREATE TABLE t(id INTEGER)")
            let reader = try SQLiteDatabase(path: path, readOnly: true)
            try reader.transaction { reader in
                #expect(try reader.query("SELECT * FROM t").isEmpty)
                try writer.execute("INSERT INTO t VALUES(1)")
                #expect(try reader.query("SELECT * FROM t").isEmpty)
            }
            #expect(try reader.query("SELECT * FROM t").count == 1)
        }
    }

    @Test func readerOpensAfterTheWriterHasGone() throws {
        try withDatabaseFile { path in
            let writer = try SQLiteDatabase(path: path)
            try writer.pragma("journal_mode", value: "WAL")
            try writer.execute("CREATE TABLE t(id INTEGER)")
            writer.close()
            let reader = try SQLiteDatabase(path: path, readOnly: true)
            #expect(try reader.query("SELECT * FROM t").isEmpty)
        }
    }

    @Test func waitingForAnotherConnectionRespectsTheTimeLimit() throws {
        try withDatabaseFile { path in
            let holder = try SQLiteDatabase(path: path)
            let other = try SQLiteDatabase(path: path)
            try holder.transaction { _ in
                let took = ContinuousClock().measure {
                    #expect(throws: SQLiteError.timedOut) {
                        try other.withTimeLimit(.milliseconds(50)) { try $0.execute("CREATE TABLE t(id INTEGER)") }
                    }
                }
                #expect(took < .seconds(3))
            }
            #expect(try other.pragma("busy_timeout") == .int(5_000), "the normal wait is back")
        }
    }

    // MARK: - Versions and damage

    @Test func newerFileIsRefusedAndLeftAlone() throws {
        let db = try SQLiteDatabase(path: nil)
        try db.setUserVersion(3)
        #expect(throws: SQLiteError.newerVersion(found: 3, supported: 2)) {
            try db.migrate(to: 2) { _, _ in Issue.record("must not run") }
        }
        #expect(try db.userVersion() == 3)
    }

    @Test func failedMigrationLeavesTheOldVersion() throws {
        struct Boom: Error {}
        let db = try SQLiteDatabase(path: nil)
        #expect(throws: Boom.self) {
            try db.migrate(to: 2) { version, db in
                try db.execute("CREATE TABLE t\(version)(id INTEGER)")
                if version == 1 { throw Boom() }
            }
        }
        #expect(try db.userVersion() == 0)
        #expect(try db.query("SELECT * FROM sqlite_schema").isEmpty)
    }

    @Test func quickCheckTellsDamageFromBusy() throws {
        try withDatabaseFile { path in
            let holder = try SQLiteDatabase(path: path)
            try holder.execute("CREATE TABLE t(id INTEGER)")
            #expect(try holder.quickCheckOK())
            let other = try SQLiteDatabase(path: path, readOnly: true, busyTimeoutMs: 10)
            try holder.execute("BEGIN EXCLUSIVE")
            #expect(throws: SQLiteError.busy(code: 5)) { try other.quickCheckOK() }
            try holder.execute("ROLLBACK")
        }
        try withDatabaseFile { path in
            try Data(repeating: 0x41, count: 4_096).write(to: URL(filePath: path))
            #expect(try !SQLiteDatabase(path: path, readOnly: true).quickCheckOK())
        }
    }

    /// The settings the plan asks for before reading someone else's file.
    @Test func settingsForUntrustedFilesTakeEffect() throws {
        try withDatabaseFile { path in
            try SQLiteDatabase(path: path).execute("CREATE TABLE t(id INTEGER)")
            let db = try SQLiteDatabase(path: path, readOnly: true)
            for (name, value) in [("trusted_schema", 0), ("cell_size_check", 1), ("mmap_size", 0)] as [(String, Int64)] {
                try db.pragma(name, value: "\(value)")
                #expect(try db.pragma(name) == .int(value))
            }
        }
    }

    // MARK: - Helpers

    private static let endless = counting(to: 1_000_000_000)

    private static func counting(to limit: Int) -> String {
        "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT \(limit)) SELECT count(*) FROM c"
    }

    private func withDatabaseFile(_ body: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sqlite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "test.sqlite").path(percentEncoded: false))
    }
}

/// Runs `body` on real threads at the same time and returns what they threw.
@discardableResult
private func onThreads(_ count: Int, _ body: @escaping @Sendable (Int) throws -> Void) -> [any Error] {
    let errors = Mutex<[any Error]>([])
    let group = DispatchGroup()
    for index in 0..<count {
        group.enter()
        Thread.detachNewThread {
            do { try body(index) } catch { errors.withLock { $0.append(error) } }
            group.leave()
        }
    }
    group.wait()
    return errors.withLock { $0 }
}
