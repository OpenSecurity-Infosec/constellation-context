import ContextDocuments
import ContextDomain
import ContextSQLite
import Foundation
import Synchronization
import Testing

@Suite struct TableFileTests {
    // MARK: - SQLite basics

    @Test func sqlitePagesSortsAndFilters() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("hosts.sqlite")
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("CREATE TABLE hosts(name TEXT, address TEXT, system TEXT, ports INTEGER, note BLOB, memo TEXT)")
        try db.execute("INSERT INTO hosts VALUES('lk-a', '10.0.0.1', 'Windows Server 2019', 18, X'DEADBEEF', ?)", bindings: [.text(String(repeating: "x", count: 1_500))])
        try db.execute("INSERT INTO hosts VALUES('lk-b', '10.0.0.2', 'Ubuntu', 22, NULL, 'short')")
        try db.execute("INSERT INTO hosts VALUES('lk-c', '10.0.0.3', 'Windows 11', 3, X'00', 'mid')")
        db.close()

        let before = snapshot(dir)
        let file = try await TableFiles.open(url)
        let tables = try await file.tables()
        #expect(tables.map(\.name) == ["hosts"])
        #expect(tables[0].rowCount == 3)
        #expect(tables[0].columns.map(\.name) == ["name", "address", "system", "ports", "note", "memo"])

        let first = try await file.page(table: "hosts", offset: 0, sort: TableSort(column: "ports", direction: .descending), filter: nil)
        #expect(first.rows.first?[0] == .text("lk-b"))
        #expect(first.rows[1][0] == .text("lk-a"))
        #expect(first.rows[1][4] == .blob(byteCount: 4))
        let memo = first.rows[1][5]
        if case .text(let text) = memo {
            #expect(text.hasSuffix("… (truncated)"))
            #expect(text.count == 1_013)
        } else { Issue.record("memo should be truncated text, got \(String(describing: memo))") }

        let windows = try await file.page(table: "hosts", offset: 0,
            sort: nil, filter: TableFilter(column: "system", op: .contains, value: "Windows"))
        #expect(windows.rows.count == 2)
        #expect(try await file.matchingCount(table: "hosts", filter: TableFilter(column: "system", op: .contains, value: "Windows")) == 2)
        let exact = try await file.page(table: "hosts", offset: 0,
            sort: nil, filter: TableFilter(column: "ports", op: .isEqual, value: "18"))
        #expect(exact.rows.map { $0[0] } == [.text("lk-a")])
        let more = try await file.matchingCount(table: "hosts", filter: TableFilter(column: "ports", op: .greaterThan, value: "10"))
        #expect(more == 2)
        let fewer = try await file.matchingCount(table: "hosts", filter: TableFilter(column: "ports", op: .lessThan, value: "10"))
        #expect(fewer == 1)
        await file.close()
        #expect(snapshot(dir) == before, "the original folder must be untouched")
    }

    @Test func sqliteBadFilesGivePlainSentences() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let good = dir.appendingPathComponent("good.sqlite")
        let db = try SQLiteDatabase(path: good.path)
        try db.execute("CREATE TABLE t(a TEXT, b INTEGER)")
        for i in 0..<200 { try db.execute("INSERT INTO t VALUES(?, ?)", bindings: [.text("row-\(i)-\(String(repeating: "y", count: 40))"), .int(Int64(i))]) }
        db.close()
        let goodBytes = try Data(contentsOf: good)

        func variant(_ name: String, _ data: Data) -> URL {
            let url = dir.appendingPathComponent(name)
            try! Data(data).write(to: url)
            return url
        }
        var damaged = goodBytes
        for offset in stride(from: 4_096, to: min(damaged.count, 8_192), by: 37) { damaged[offset] ^= 0xFF }
        var passwordLike = goodBytes
        for offset in 100..<passwordLike.count { passwordLike[offset] ^= 0x5A }
        let cases: [(String, URL)] = [
            ("damaged", variant("damaged.sqlite", damaged)),
            ("truncated", variant("truncated.sqlite", Data(goodBytes.prefix(goodBytes.count / 3)))),
            ("password", variant("password.sqlite", passwordLike)),
            ("random", variant("random.sqlite", Data((0..<4_096).map { UInt8(($0 * 31 + 7) % 251) })))
        ]
        for (name, url) in cases {
            do {
                let file = try await SQLiteTableFile.open(url)
                _ = try await file.tables()
                await file.close()
                Issue.record("\(name) should have been refused")
            } catch let error as TableError {
                #expect(error.message.hasSuffix("."), "\(name): \(error.message)")
                #expect(!error.message.contains("/"), "\(name): \(error.message)")
            }
        }
        let empty = variant("empty.sqlite", Data())
        do {
            let file = try await SQLiteTableFile.open(empty)
            await file.close()
            Issue.record("empty database should be refused")
        } catch let error as TableError {
            #expect(error == .empty)
        }
    }

    @Test func seededDamagedFilesDoNotCrash() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let good = dir.appendingPathComponent("good.sqlite")
        let db = try SQLiteDatabase(path: good.path)
        try db.execute("CREATE TABLE t(a TEXT, b BLOB)")
        for i in 0..<20 { try db.execute("INSERT INTO t VALUES(?, ?)", bindings: [.text("v-\(i)"), .blob(Data(repeating: UInt8(i), count: 60))]) }
        db.close()
        let seed = try Data(contentsOf: good)
        let scratch = dir.appendingPathComponent("scratch.sqlite")
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
        var opened = 0, refused = 0
        for iteration in 0..<3_000 {
            var bytes: Data
            if iteration % 3 == 2 {
                bytes = Data((0..<(Int(next() % 8_192))).map { _ in UInt8(next() % 256) })
            } else {
                bytes = Data(seed)
                let mutations = 1 + Int(next() % 24)
                for _ in 0..<mutations {
                    let at = Int(next() % UInt64(max(1, bytes.count)))
                    bytes[at] ^= UInt8(1 + next() % 255)
                }
                if iteration % 7 == 0, bytes.count > 64 {
                    bytes = Data(bytes.prefix(Int(next() % UInt64(bytes.count))))
                }
            }
            try bytes.write(to: scratch)
            do {
                let file = try await SQLiteTableFile.open(scratch)
                _ = try? await file.tables()
                await file.close()
                opened += 1
            } catch is TableError {
                refused += 1
            }
        }
        #expect(opened + refused == 3_000)
    }

    // MARK: - Hostile schemas

    @Test func hostileSchemasDoNothing() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let marker = dir.appendingPathComponent("pwned.txt")

        let url = dir.appendingPathComponent("hostile.sqlite")
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("CREATE TABLE plain(id INTEGER, v TEXT)")
        try db.execute("INSERT INTO plain VALUES(1, 'ok')")
        try db.execute("CREATE TABLE \"weird\"\"; DROP TABLE plain; --\"(id INTEGER, v TEXT)")
        try db.execute("INSERT INTO \"weird\"\"; DROP TABLE plain; --\" VALUES(7, 'kept')")
        try db.execute("CREATE VIEW endless AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 1000000000) SELECT x FROM c")
        try db.execute("CREATE VIEW badext AS SELECT load_extension('nope') AS x")
        try db.execute("CREATE VIEW badfile AS SELECT writefile(\(marker.path.sqlLit), 'x') AS x")
        try db.execute("CREATE VIEW hugefield AS SELECT zeroblob(1000000000) AS b")
        try db.execute("CREATE TABLE genned(a TEXT, b BLOB GENERATED ALWAYS AS (zeroblob(1000000000)) VIRTUAL)")
        try db.execute("INSERT INTO genned(a) VALUES('one')")
        try db.execute("CREATE VIRTUAL TABLE searchable USING fts5(body)")
        try db.execute("INSERT INTO searchable VALUES('hello')")
        db.close()

        let file = try await SQLiteTableFile.open(url, timeLimit: .milliseconds(400))
        let tables = try await file.tables()
        let names = tables.map(\.name)
        #expect(names.contains("plain"))
        #expect(names.contains("weird\"; DROP TABLE plain; --"))
        #expect(!names.contains("searchable"), "virtual tables are not listed")
        let weirdPage = try await file.page(table: "weird\"; DROP TABLE plain; --", offset: 0, limit: 200, sort: nil, filter: nil)
        #expect(weirdPage.rows.first?[1] == .text("kept"))
        for hostile in ["badext", "badfile"] {
            do {
                _ = try await file.page(table: hostile, offset: 0, limit: 200, sort: nil, filter: nil)
                Issue.record("\(hostile) should have been refused")
            } catch let error as TableError {
                #expect(!error.message.isEmpty)
            }
        }
        // Endless recursion and a huge generated blob are bounded by the
        // page limit and the blob-as-size display: each either ends at
        // once with a capped page of at most 200 rows, or is refused with
        // a plain sentence. Both are safe; neither may hang or run code.
        for bounded in ["endless", "genned"] {
            do {
                let page = try await file.page(table: bounded, offset: 0, limit: 200, sort: nil, filter: nil)
                #expect(page.rows.count <= 200)
                if bounded == "genned", let cell = page.rows.first?[1] {
                    #expect(cell == .blob(byteCount: 1_000_000_000))
                }
            } catch let error as TableError {
                #expect(!error.message.isEmpty)
            }
        }
        // A zeroblob view may refuse, or show only its size; either way it
        // ends at once and nothing is materialised.
        do {
            let huge = try await file.page(table: "hugefield", offset: 0, limit: 200, sort: nil, filter: nil)
            #expect(huge.rows.first?.first == .blob(byteCount: 1_000_000_000))
        } catch let error as TableError {
            #expect(!error.message.isEmpty)
        }
        await file.close()
        #expect(!FileManager.default.fileExists(atPath: marker.path), "writefile must never run")

        // More columns than the reader shows. The system library caps new
        // tables at 2,000 columns and will not raise that cap, so the
        // fixture uses 1,500: still far past the 512 the reader will show.
        let wideURL = dir.appendingPathComponent("wide.sqlite")
        let wide = try SQLiteDatabase(path: wideURL.path)
        let columns = (0..<1_500).map { "c\($0) INTEGER" }.joined(separator: ", ")
        try wide.execute("CREATE TABLE wide(\(columns))")
        wide.close()
        let wideFile = try await SQLiteTableFile.open(wideURL, timeLimit: .milliseconds(400))
        let wideTables = try await wideFile.tables()
        #expect(wideTables.first?.isTooWide == true)
        #expect(wideTables.first?.columns.count == 512)
        do {
            _ = try await wideFile.page(table: "wide", offset: 0, limit: 200, sort: nil, filter: nil)
            Issue.record("a too-wide table should refuse to page")
        } catch let error as TableError {
            #expect(error == .tooWide)
        }
        await wideFile.close()
    }

    // MARK: - The original is never touched

    @Test func walAndHotJournalLeaveOriginalAlone() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        func folderSnapshot() -> [String: Data] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            return Dictionary(uniqueKeysWithValues: names.compactMap { name in
                let url = dir.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url) else { return nil }
                return (name, data)
            })
        }

        // WAL, with a second connection open on the file.
        let walURL = dir.appendingPathComponent("wal.sqlite")
        let walWriter = try SQLiteDatabase(path: walURL.path)
        _ = try walWriter.pragma("journal_mode", value: "WAL")
        try walWriter.execute("CREATE TABLE t(id INTEGER, v TEXT)")
        try walWriter.execute("INSERT INTO t VALUES(1, 'from wal')")
        let walBefore = folderSnapshot()
        let walFile = try await TableFiles.open(walURL)
        let walPage = try await walFile.page(table: "t", offset: 0, sort: nil, filter: nil)
        #expect(walPage.rows.first?[1] == .text("from wal"))
        await walFile.close()
        #expect(folderSnapshot() == walBefore)
        walWriter.close()

        // Hot journal: an uncommitted transaction in a rollback journal.
        let hotURL = dir.appendingPathComponent("hot.sqlite")
        let hotWriter = try SQLiteDatabase(path: hotURL.path)
        try hotWriter.execute("CREATE TABLE t(id INTEGER, v TEXT)")
        try hotWriter.execute("INSERT INTO t VALUES(1, 'committed')")
        try hotWriter.execute("BEGIN IMMEDIATE")
        try hotWriter.execute("INSERT INTO t VALUES(2, 'uncommitted')")
        let hotBefore = folderSnapshot()
        let hotFile = try await TableFiles.open(hotURL)
        let hotTables = try await hotFile.tables()
        #expect(hotTables.first?.name == "t")
        await hotFile.close()
        #expect(folderSnapshot() == hotBefore)
        try hotWriter.execute("ROLLBACK")
        hotWriter.close()
    }

    @Test func writerWritingWhileOpening() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("live.sqlite")
        let writer = try SQLiteDatabase(path: url.path)
        _ = try writer.pragma("journal_mode", value: "WAL")
        try writer.execute("CREATE TABLE t(id INTEGER)")
        let stop = Mutex(false)
        let thread = Thread {
            var n = 0
            while !stop.withLock({ $0 }) {
                _ = try? writer.execute("INSERT INTO t VALUES(?)", bindings: [.int(Int64(n))])
                n += 1
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        thread.start()
        var opened: (any TableFile)?
        for _ in 0..<20 {
            do { opened = try await TableFiles.open(url); break }
            catch { continue }
        }
        stop.withLock { $0 = true }
        while !thread.isFinished { try await Task.sleep(for: .milliseconds(5)) }
        let file = try #require(opened)
        let tables = try await file.tables()
        #expect(tables.first?.name == "t")
        await file.close()
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        #expect(names.isSubset(of: ["live.sqlite", "live.sqlite-wal", "live.sqlite-shm", "live.sqlite-journal"]))
        writer.close()
    }

    // MARK: - One million rows

    @Test func millionRows() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("million.sqlite")
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("CREATE TABLE big(id INTEGER, grp INTEGER, score INTEGER)")
        try db.execute("""
            WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 1000000)
            INSERT INTO big SELECT x, x % 100, (x * 7919) % 1000000 FROM c
            """)
        db.close()

        let file = try await TableFiles.open(url)
        let start1 = ContinuousClock.now
        let firstPage = try await file.page(table: "big", offset: 0, limit: 200, sort: nil, filter: nil)
        let firstDuration = start1.duration(to: ContinuousClock.now)
        #expect(firstPage.rows.count == 200)
        let start2 = ContinuousClock.now
        let sortedPage = try await file.page(table: "big", offset: 0, limit: 200,
                                sort: TableSort(column: "score", direction: .descending), filter: nil)
        let sortedDuration = start2.duration(to: ContinuousClock.now)
        #expect(sortedPage.rows.count == 200)
        var previous = Int64.max
        for row in sortedPage.rows {
            guard case .int(let score) = row[2] else { Issue.record("score should be an integer"); break }
            #expect(score <= previous)
            previous = score
        }
        let line = "firstPage=\(firstDuration) sorted=\(sortedDuration)\n"
        let bench = URL(fileURLWithPath: "/tmp/table-bench.txt")
        if let handle = try? FileHandle(forWritingTo: bench) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else { try? Data(line.utf8).write(to: bench, options: .atomic) }
        await file.close()
    }
}

private extension String {
    var sqlLit: String { "'\(replacingOccurrences(of: "'", with: "''"))'" }
}

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("table-file-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

private func snapshot(_ dir: URL) -> [String: Data] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    return Dictionary(uniqueKeysWithValues: names.compactMap { name in
        (try? Data(contentsOf: dir.appendingPathComponent(name))).map { (name, $0) }
    })
}
