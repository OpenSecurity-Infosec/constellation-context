@testable import ContextDocuments
import ContextDomain
@testable import ContextSQLite
import Foundation
import Synchronization
import Testing

@Suite struct TableFileTests {
    private static let patient = Duration.seconds(3_600)

    private func make(_ folder: TableFolder, _ statements: [String]) throws -> URL { try make(folder, "t.db", statements) }

    private func make(_ folder: TableFolder, _ name: String, _ statements: [String]) throws -> URL {
        let db = try SQLiteDatabase(path: folder.path(name))
        for statement in statements { try db.execute(statement) }
        db.close()
        return folder.url.appendingPathComponent(name)
    }

    private func open(_ url: URL, limit: Duration = patient) async throws -> SQLiteTableFile {
        try await SQLiteTableFile.open(url, timeLimit: limit)
    }

    private func error(_ body: () async throws -> some Any) async -> TableError? {
        do { _ = try await body(); return nil } catch { return error as? TableError }
    }

    private static let numbers = "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT %)"

    private func numbers(_ count: Int) -> String { Self.numbers.replacingOccurrences(of: "%", with: String(count)) }

    // MARK: - Reading

    @Test func pagesSortsFiltersAndCounts() async throws {
        let folder = try TableFolder()
        let url = try make(folder, [
            "CREATE TABLE hosts(name TEXT, system TEXT, ports INTEGER, note BLOB, memo TEXT)",
            "INSERT INTO hosts VALUES('lk-a', 'Windows Server', 18, X'DEADBEEF', printf('%.*c', 1500, 'x'))",
            "INSERT INTO hosts VALUES('lk-b', 'Ubuntu', 22, NULL, 'short'), ('lk-c', 'Windows 11', 3, X'00', 'mid')"
        ])
        let before = folder.contents()
        let file = try await TableFiles.open(url)
        #expect(try await file.tables() == [TableInfo(name: "hosts")])
        #expect(try await file.shape(of: "hosts").columns.map(\.name) == ["name", "system", "ports", "note", "memo"])
        let page = try await file.page(table: "hosts", offset: 0, sort: TableSort(column: "ports", direction: .descending))
        #expect(page.rows.map { $0[0] } == [.text("lk-b"), .text("lk-a"), .text("lk-c")])
        #expect(page.rows[1][3] == .blob(byteCount: 4))
        #expect(page.rows[1][4].displayText.hasSuffix("… (truncated)"))
        #expect(try await file.count(table: "hosts", filter: TableFilter(column: "system", op: .contains, value: "windows")) == .exact(2))
        #expect(try await file.count(table: "hosts", filter: TableFilter(column: "system", op: .contains, value: "%")) == .exact(0))
        #expect(try await file.count(table: "hosts", filter: TableFilter(column: "ports", op: .greaterThan, value: "10")) == .exact(2))
        #expect(try await file.count(table: "hosts", filter: TableFilter(column: "ports", op: .lessThan, value: "10")) == .exact(1))
        await file.close()
        #expect(folder.contents() == before)
    }

    @Test func isComparesTextUnlessBothArePlainNumbers() async throws {
        let folder = try TableFolder()
        let file = try await open(make(folder, [
            "CREATE TABLE t(zip TEXT, n)", "INSERT INTO t VALUES('02134', 1), ('2134', 2), ('nan', 3), ('9', 4), ('10', 5)",
            "INSERT INTO t VALUES(NULL, 18.0), (NULL, 18), (NULL, '18')"
        ]))
        func found(_ column: String, _ op: TableFilterOperator, _ value: String) async throws -> TableCount {
            try await file.count(table: "t", filter: TableFilter(column: column, op: op, value: value))
        }
        for value in ["02134", "2134", "nan"] { #expect(try await found("zip", .isEqual, value) == .exact(1), "\(value)") }
        #expect(try await found("n", .isEqual, "18") == .exact(3))
        // Numbers kept as text still compare as numbers; codes don't.
        #expect(try await found("zip", .greaterThan, "9") == .exact(2))
    }

    @Test func manyColumnsAndHugeValues() async throws {
        let folder = try TableFolder()
        let columns = (0..<512).map { "\"a rather long column name \($0)\" INTEGER" }.joined(separator: ", ")
        let file = try await open(make(folder, [
            "CREATE TABLE wide(\(columns))", "INSERT INTO wide DEFAULT VALUES",
            "CREATE TABLE wider(\((0..<600).map { "c\($0)" }.joined(separator: ",")))",
            "CREATE TABLE big(a, b)", "INSERT INTO big VALUES(1, zeroblob(15000000)), (2, hex(zeroblob(5500000))), (3, 'ok')"
        ]))
        #expect(try await file.page(table: "wide", offset: 0).rows.first?.count == 512)
        #expect(try await file.shape(of: "wider").columnCount == 600)
        #expect(await error { try await file.page(table: "wider", offset: 0) } == .tooWide)
        let plain = try await file.page(table: "big", offset: 0).rows.map { $0[1] }
        #expect(plain == [.blob(byteCount: 15_000_000), .note("Text, \(11_000_000.formatted()) bytes"), .text("ok")])
        #expect(try await file.page(table: "big", offset: 0, sort: TableSort(column: "b", direction: .ascending)).rows.count == 3)
        #expect(try await file.count(table: "big", filter: TableFilter(column: "b", op: .contains, value: "ok")) == .exact(1))
    }

    // MARK: - Files as other programs leave them

    @Test func aWalDatabaseClosedCleanly() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["PRAGMA user_version = 1", "CREATE TABLE t(a)", "INSERT INTO t VALUES(1)"])
        let db = try SQLiteDatabase(path: url.path)
        _ = try db.pragma("journal_mode", value: "WAL")
        try db.execute("INSERT INTO t VALUES(2)")
        // The system's SQLite leaves an empty -wal behind; other builds remove it.
        _ = try db.query("PRAGMA wal_checkpoint(TRUNCATE)")
        db.close()
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        chmod(url.path, 0o444)
        let before = folder.contents()
        let file = try await open(url)
        #expect(try await file.count(table: "t", filter: nil) == .exact(2))
        #expect(folder.contents() == before)
    }

    @Test func aWalInUseShowsWhatIsCommitted() async throws {
        let folder = try TableFolder()
        let url = folder.url.appendingPathComponent("w.db")
        let db = try SQLiteDatabase(path: url.path)
        _ = try db.pragma("journal_mode", value: "WAL")
        try db.execute("CREATE TABLE t(a)")
        try db.execute("INSERT INTO t VALUES(1)")
        try db.execute("PRAGMA cache_size = 1")
        try db.execute("BEGIN")
        try db.execute("INSERT INTO t \(numbers(50_000)) SELECT x FROM c")
        let before = folder.contents()
        let file = try await open(url)
        #expect(try await file.count(table: "t", filter: nil) == .exact(1))
        #expect(folder.contents() == before)
        try db.execute("ROLLBACK")
    }

    /// A database as a crash leaves it: half a change in the file, and the
    /// journal that undoes it.
    private func crashed(_ folder: TableFolder) throws -> URL {
        let url = try make(folder, "live.db", ["CREATE TABLE t(a, b)", "INSERT INTO t \(numbers(20_000)) SELECT x, 'old' FROM c"])
        let before = try Data(contentsOf: url)
        let db = try SQLiteDatabase(path: url.path)
        for setting in ["cache_size", "cache_spill"] { _ = try db.query("PRAGMA \(setting) = 5") }
        try db.execute("BEGIN")
        try db.execute("UPDATE t SET b = 'new'")
        let copy = folder.url.appendingPathComponent("hot.db")
        for suffix in ["", "-journal"] {
            try FileManager.default.copyItem(atPath: url.path + suffix, toPath: copy.path + suffix)
        }
        try db.execute("ROLLBACK")
        db.close()
        #expect(try Data(contentsOf: copy) != before)
        return copy
    }

    @Test func aJournalLeftByACrashIsRolledBack() async throws {
        let folder = try TableFolder()
        let url = try crashed(folder)
        let before = folder.contents()
        let file = try await open(url)
        #expect(try await file.count(table: "t", filter: TableFilter(column: "b", op: .isEqual, value: "old")) == .exact(20_000))
        #expect(folder.contents() == before)
    }

    @Test func aJournalNamingAnotherFileIsNotRecovered() async throws {
        let folder = try TableFolder()
        let url = try crashed(folder)
        let victim = folder.write("victim.txt", Data("precious".utf8))
        let name = Array(victim.path.utf8)
        func number(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        let journal = try FileHandle(forWritingTo: URL(fileURLWithPath: url.path + "-journal"))
        try journal.seekToEnd()
        try journal.write(contentsOf: Data(number(0x4000_0000 / 4_096 + 1) + name + number(name.count)
            + number(name.reduce(0) { $0 + Int($1) }) + [0xD9, 0xD5, 0x05, 0xF9, 0x20, 0xA1, 0x63, 0xD7]))
        try journal.close()
        #expect(await error { try await open(url) } == .unfinished)
        #expect(FileManager.default.fileExists(atPath: victim.path))
    }

    /// The gap that showed mixed rows: a writer starts, and gets half its
    /// change into the file, after the files were listed. The writer is another
    /// program: in one process, closing any handle of a file lets go of the
    /// locks SQLite holds on it there.
    @Test func aWriterThatStartsAfterTheListing() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["CREATE TABLE t(a, b)", "INSERT INTO t \(numbers(20_000)) SELECT x, 'old' FROM c"])
        let writer = try OtherProgram(database: url)
        defer { writer.stop() }
        var copy = SQLiteCopy()
        copy.tries = 3
        let isFirst = Atomic<Bool>(true)
        copy.beforeCopy = {
            guard isFirst.exchange(false, ordering: .relaxed) else { return }
            writer.run("PRAGMA cache_size = 5; PRAGMA cache_spill = 5; BEGIN; UPDATE t SET b = 'new';")
        }
        #expect(await error { try await SQLiteTableFile.open(url, timeLimit: Self.patient, copy: copy) } == .busy)
        writer.run("ROLLBACK;")
        let file = try await open(url)
        #expect(try await file.count(table: "t", filter: TableFilter(column: "b", op: .isEqual, value: "old")) == .exact(20_000))
    }

    /// Without the lock (a network disk) or a clone, the lists alone decide.
    @Test func aFileThatNeverHoldsStillIsRefused() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["CREATE TABLE t(a)"])
        var copy = SQLiteCopy()
        copy.tries = 3
        copy.canClone = false
        copy.beforeCopy = { utimes(url.path, nil) }
        #expect(await error { try await SQLiteTableFile.open(url, timeLimit: Self.patient, copy: copy) } == .busy)
    }

    @Test func aWriterIsFreeAgainAfterTheCopy() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["CREATE TABLE t(a)"])
        let db = try SQLiteDatabase(path: url.path, busyTimeoutMs: 0)
        let file = try await open(url)
        try db.execute("INSERT INTO t VALUES(1)")
        #expect(try await file.count(table: "t", filter: nil) == .exact(0))
    }

    // MARK: - Copies

    private func copies() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: CopyFolder.base().path)) ?? [])
    }

    @Test func copiesGoAwayOnEveryWayOut() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["CREATE TABLE t(a)"])
        let seen = Mutex<Set<String>>([])
        var copy = SQLiteCopy()
        copy.tries = 4

        // Cancelled during a retry.
        copy.beforeCopy = { [copies] in seen.withLock { $0.formUnion(copies()) }; utimes(url.path, nil); withUnsafeCurrentTask { $0?.cancel() } }
        copy.canClone = false
        let retrying = copy
        let task = Task { try await SQLiteTableFile.open(url, timeLimit: Self.patient, copy: retrying) }
        #expect(await error { try await task.value } == .cancelled)

        // Locked in the Finder.
        chflags(url.path, UInt32(UF_IMMUTABLE))
        let locked = try await open(url)
        let path = locked.folder.url.path
        #expect(try await locked.count(table: "t", filter: nil) == .exact(0))
        await locked.close()
        #expect(!FileManager.default.fileExists(atPath: path))
        chflags(url.path, 0)

        // Let go of without closing.
        var forgotten: SQLiteTableFile? = try await open(url)
        let forgottenPath = forgotten?.folder.url.path ?? ""
        #expect(FileManager.default.fileExists(atPath: forgottenPath))
        forgotten = nil
        #expect(!FileManager.default.fileExists(atPath: forgottenPath))

        // Refused after copying.
        let broken = folder.write("broken.db", Data(SQLiteTableFile.magic) + Data(repeating: 7, count: 8_000))
        var refused = SQLiteCopy()
        refused.beforeCopy = { [copies] in seen.withLock { $0.formUnion(copies()) } }
        #expect(await error { try await SQLiteTableFile.open(broken, timeLimit: Self.patient, copy: refused) } != nil)

        // Other tests have copies too, for a while.
        let ours = seen.withLock { $0 }
        #expect(!ours.isEmpty)
        try await wait { copies().isDisjoint(with: ours) }
    }

    private func wait(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(300))
        var looks = 0
        while !condition(), ContinuousClock.now < end || looks < 1_000 { looks += 1; try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
    }

    @Test func onlyAbandonedCopiesAreCleanedUp() throws {
        let used = try CopyFolder()
        let base = CopyFolder.base()
        let abandoned = base.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: false)
        try Data().write(to: abandoned.appendingPathComponent("lock"))
        let starting = base.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: starting, withIntermediateDirectories: false)
        let foreign = base.appendingPathComponent("not-ours-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false)
        try Data().write(to: foreign.appendingPathComponent("lock"))
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        // Another test or program tidying up right now may hold the leftover, and
        // then this one rightly leaves it to that one, which a busy Mac can delay.
        CopyFolder.cleanUpStale()
        for _ in 0..<3_000 where exists(abandoned) {
            usleep(20_000)
            CopyFolder.cleanUpStale()
        }
        withExtendedLifetime(used) { #expect(exists(used.url)) }
        #expect(!exists(abandoned))
        #expect(exists(starting))
        #expect(exists(foreign))
        try FileManager.default.removeItem(at: starting)
        try FileManager.default.removeItem(at: foreign)
    }

    /// One program opens a database while another tidies up.
    @Test func tidyingUpNeverTakesACopyBeingMade() {
        let bad = Mutex((lost: 0, failed: 0))
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for _ in 0..<400 {
                CopyFolder.cleanUpStale()
                guard let folder = try? CopyFolder() else {
                    bad.withLock { $0.failed += 1 }
                    continue
                }
                let isThere = access(folder.url.appendingPathComponent("lock").path, F_OK) == 0
                withExtendedLifetime(folder) { if !isThere { bad.withLock { $0.lost += 1 } } }
            }
        }
        #expect(bad.withLock { $0 } == (0, 0))
    }

    /// 2 GB is 2 GB: a file of exactly that size opens. The file is almost all
    /// hole, so it takes no room on the disk.
    @Test func theSizeAndSpaceLimits() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["CREATE TABLE t(a)", "INSERT INTO t VALUES(1)"])
        truncate(url.path, off_t(SQLiteTableFile.largestCopy))
        let file = try await open(url)
        #expect(try await file.count(table: "t", filter: nil) == .exact(1))
        await file.close()
        truncate(url.path, off_t(SQLiteTableFile.largestCopy) + 1)
        #expect(await error { try await open(url) } == .tooLarge)

        truncate(url.path, 8_192)
        var copy = SQLiteCopy()
        copy.canClone = false
        copy.freeSpace = { _ in SQLiteCopy.spare + 8_191 }
        #expect(await error { try await SQLiteTableFile.open(url, timeLimit: Self.patient, copy: copy) } == .noSpace)
        copy.freeSpace = { _ in SQLiteCopy.spare + 8_192 }
        #expect(await error { try await SQLiteTableFile.open(url, timeLimit: Self.patient, copy: copy) } == nil)
    }

    // MARK: - Damage and things that can't be shown

    @Test func rowsBeforeADamagedPageStayReadable() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["CREATE TABLE t(a, b)", "INSERT INTO t \(numbers(3_000)) SELECT x, printf('%.*c', 100, 'x') FROM c",
                                    "CREATE TABLE fine(a)", "INSERT INTO fine VALUES(1)"])
        var bytes = try Data(contentsOf: url)
        for offset in (20 * 4_096)..<(21 * 4_096) { bytes[offset] = 0xEE }
        try bytes.write(to: url)
        let file = try await open(url)
        #expect(try await file.page(table: "fine", offset: 0).rows.count == 1)
        var rows = 0
        var problem: TableError?
        while problem == nil, rows < 3_000 {
            let page = try await file.page(table: "t", offset: rows)
            for (index, row) in page.rows.enumerated() { #expect(row[0] == .int(Int64(rows + index + 1))) }
            rows += page.rows.count
            problem = page.problem
        }
        #expect(problem == .damaged)
        #expect((100..<1_000).contains(rows))
        #expect(await error { try await file.page(table: "t", offset: rows) } == .damaged)
    }

    @Test func badFilesGetTheirOwnSentences() async throws {
        let folder = try TableFolder()
        #expect(await error { try await open(folder.write("empty.db", Data())) } == .empty)
        #expect(await error { try await open(folder.write("noise.db", Data(repeating: 0x5A, count: 9_000))) } == .notADatabase)
        let noise = Data(SQLiteTableFile.magic) + Data((0..<9_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        #expect([.damaged, .notADatabase].contains(await error { try await open(folder.write("half.db", noise)) }))
        let link = folder.url.appendingPathComponent("link.db")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: make(folder, ["CREATE TABLE t(a)"]))
        #expect(await error { try await open(link) } == .link)
    }

    /// `CONTEXT_TABLE_PROOF=1` tries 3,000.
    @Test func damagedDatabases() async throws {
        let folder = try TableFolder()
        let seed = try Data(contentsOf: make(folder, [
            "CREATE TABLE t(a TEXT, b BLOB, c AS (upper(a)))", "CREATE VIEW v AS SELECT a, count(*) AS n FROM t GROUP BY a",
            "INSERT INTO t \(numbers(200)) SELECT 'v-' || x, zeroblob(60) FROM c"
        ]))
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func next(_ below: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(below))
        }
        var opened = 0
        let rounds = ProcessInfo.processInfo.environment["CONTEXT_TABLE_PROOF"] == nil ? 300 : 3_000
        for round in 0..<rounds {
            var bytes = seed
            // Every third one is hit mostly in the first page, where the schema is.
            for _ in 0..<(1 + next(24)) { bytes[round % 3 == 0 ? 16 + next(4_000) : 16 + next(bytes.count - 16)] ^= UInt8(1 + next(255)) }
            if round % 7 == 0 { bytes = Data(bytes.prefix(100 + next(bytes.count - 100))) }
            let url = folder.write("scratch.db", bytes)
            do {
                let file = try await open(url, limit: .seconds(5))
                opened += 1
                for table in try await file.tables() where table.problem == nil {
                    do { _ = try await file.page(table: table.name, offset: 0) } catch is TableError {}
                    do { _ = try await file.count(table: table.name, filter: nil) } catch is TableError {}
                }
                await file.close()
            } catch is TableError {}
        }
        #expect((rounds / 6..<rounds).contains(opened))
    }

    @Test func virtualTablesAreNamedAndTheRestIsShown() async throws {
        let folder = try TableFolder()
        let file = try await open(make(folder, [
            "CREATE TABLE t(a)", "INSERT INTO t VALUES(1)", "CREATE VIRTUAL TABLE r USING rtree(id, a, b)", "INSERT INTO r VALUES(1, 2, 3)",
            "CREATE VIRTUAL TABLE f USING fts5(body)", "CREATE VIEW vf AS SELECT * FROM f", "CREATE VIEW vp AS SELECT * FROM pragma_database_list",
            "CREATE VIEW vj AS SELECT value FROM json_each('[1]')"
        ]))
        let tables = try await file.tables()
        #expect(tables.filter { $0.problem == .specialTable }.map(\.name) == ["f", "r"])
        #expect(try await file.page(table: "t", offset: 0).rows == [[.int(1)]])
        for name in ["f", "r", "vf", "vj", "vp"] {
            #expect(await error { try await file.page(table: name, offset: 0) } == .specialTable, "\(name)")
        }
    }

    @Test func aHugeNameSparesTheOtherTables() async throws {
        let folder = try TableFolder()
        let huge = String(repeating: "n", count: 1_100_000)
        let url = try make(folder, ["CREATE TABLE t(a)", "INSERT INTO t VALUES(1)"])
        let writer = try OtherProgram(database: url)
        writer.run("CREATE TABLE \"\(huge)\"(a); CREATE TABLE \"\(huge)2\"(a);")
        writer.stop()
        let file = try await open(url)
        let tables = try await file.tables()
        let cut = String(repeating: "n", count: 60) + "…"
        #expect(tables == [TableInfo(name: cut, problem: .nameTooLong), TableInfo(name: cut + " (2)", problem: .nameTooLong), TableInfo(name: "t")])
        #expect(try await file.page(table: "t", offset: 0).rows == [[.int(1)]])
        #expect(await error { try await file.page(table: cut, offset: 0) } == .nameTooLong)
        #expect(try await TablePassages.passages(of: file, timeLimit: Self.patient).contains { $0.text == "Table t: 1 row, 1 columns." })
    }

    /// Hostile views are there because SQLite compiles views to list tables.
    @Test func sideTablesAreNamedOnly() async throws {
        let folder = try TableFolder()
        var statements = ["CREATE VIRTUAL TABLE ft USING fts5(body)", "CREATE VIRTUAL TABLE old USING fts4(body)", "CREATE VIRTUAL TABLE r USING rtree(id, a, b)",
                          "CREATE TABLE ft_mine(a)", "CREATE TABLE t_content(a)", "INSERT INTO t_content VALUES(1)", "CREATE VIEW n0 AS SELECT a FROM t_content"]
        for level in 1...9 { statements.append("CREATE VIEW n\(level) AS SELECT \(Array(repeating: "a", count: 10).joined(separator: "||")) AS a FROM n\(level - 1)") }
        let file = try await open(make(folder, statements))
        let tables = try await file.tables()
        let side = tables.filter { $0.problem == .sideTable }.map(\.name)
        #expect(Set(side).isSuperset(of: ["ft_config", "ft_content", "ft_data", "ft_docsize", "ft_idx", "old_content", "old_segdir", "old_segments",
                                          "r_node", "r_parent", "r_rowid"]))
        #expect(tables.filter { $0.problem == .specialTable }.map(\.name) == ["ft", "old", "r"])
        #expect(!side.contains("ft_mine") && !side.contains("t_content"))
        #expect(await error { try await file.page(table: "ft_config", offset: 0) } == .sideTable)
        #expect(try await file.page(table: "t_content", offset: 0).rows == [[.int(1)]])
        #expect(try await file.page(table: "n1", offset: 0).rows.count == 1)

        let passages = try await TablePassages.passages(of: file, timeLimit: Self.patient)
        #expect(passages.filter { $0.text.contains("\(side.count) tables hold the inner workings") }.count == 1)
        #expect(!passages.contains { $0.text.contains("ft_config") })
        #expect(Set(passages.map(\.id)).count == passages.count)
    }

    @Test func namesShowWhatCannotBeSeen() async throws {
        for value: UInt32 in [0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x200B, 0x200C, 0x200D, 0xFEFF, 0x2060, 0x061C, 0x01, 0x1B, 0x7F, 0x85, 0x2028, 0xE0041, 0x3164] {
            let hidden = String(try #require(Unicode.Scalar(value)))
            #expect(TableNames.shown("a\(hidden)b") == "a\u{FFFD}b", "\(String(value, radix: 16))")
        }
        #expect(TableNames.shown("open\nports ❤️ ñ שם") == "open ports ❤️ ñ שם")
        #expect(TableNames.shown(String(repeating: "x", count: 1_000)) == String(repeating: "x", count: 200) + "…")

        let folder = try TableFolder()
        let file = try await open(make(folder, ["CREATE TABLE \"us\u{202E}ers\"(\"na\u{200B}me\" \"TE\u{2066}XT\")", "INSERT INTO \"us\u{202E}ers\" VALUES('a\u{202E}b')"]))
        let text = try await TablePassages.passages(of: file, timeLimit: Self.patient).map { $0.text + $0.place }.joined(separator: "\n")
        #expect(text.contains("Column na\u{FFFD}me (TE\u{FFFD}XT) in us\u{FFFD}ers."))
        #expect(!text.unicodeScalars.contains { [0x200B, 0x2066].contains($0.value) })
        // The cell keeps its text.
        #expect(text.contains("na\u{FFFD}me: a\u{202E}b"))
        #expect(TableCell.text("a\u{202E}b").copyText == "a\u{202E}b")
    }

    /// Swift's shared threads are as many as the cores. With more readers busy
    /// than that, everything else in the app must still run.
    @Test func busyReadersLeaveSwiftsThreadsAlone() async throws {
        let folder = try TableFolder()
        let url = try make(folder, ["CREATE VIEW silent AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT x FROM c WHERE x < 0"])
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let busy = Mutex<Set<Int>>([]), ended = Atomic<Int>(0)
        var readers: [Task<Void, Never>] = []
        for index in 0..<(cores + 4) {
            let file = try await open(url)
            let old = file.database.stopRequested
            file.database.stopRequested = {
                _ = busy.withLock { $0.insert(index) }
                return old?() ?? false
            }
            readers.append(Task { @Sendable in
                _ = try? await file.page(table: "silent", offset: 0)
                ended.add(1, ordering: .relaxed)
            })
        }
        try await wait { busy.withLock { $0.count } == cores + 4 }
        // As many small tasks at once as there are shared threads.
        await withTaskGroup(of: Void.self) { group in for _ in 0..<cores { group.addTask { await Task.yield() } } }
        #expect(ended.load(ordering: .relaxed) == 0)
        readers.forEach { $0.cancel() }
        for reader in readers { await reader.value }
    }

    @Test func bothKindsReadOnTheirOwnQueue() async throws {
        let folder = try TableFolder()
        let seen = Mutex<[String]>([])
        var copy = SQLiteCopy()
        copy.beforeCopy = { seen.withLock { $0.append(queueName()) } }
        let database = try await SQLiteTableFile.open(make(folder, ["CREATE TABLE t(a)"]), timeLimit: Self.patient, copy: copy)
        let list = try await CSVTableFile.open(folder.write("a.csv", Data("a,b\n1,2\n".utf8)))
        #expect(seen.withLock { $0 } == ["context.table-file"])
        #expect(await database.currentQueue() == "context.table-file")
        #expect(await list.currentQueue() == "context.table-file")
        #expect(try await TableQueue.run(on: TableQueue.make()) {
            try await Task.sleep(for: .milliseconds(1))
            return queueName()
        } == "context.table-file")
    }

    // MARK: - Formulas from the file

    @Test func ordinaryViewsWork() async throws {
        let folder = try TableFolder()
        let file = try await open(make(folder, [
            "CREATE TABLE t(a INTEGER, b TEXT, up AS (upper(b)))", "INSERT INTO t VALUES(1, 'x '), (2, 'y'), (NULL, NULL)",
            "CREATE VIEW v AS SELECT sum(a) s, avg(a) m, total(a) t, min(a) lo, max(a) hi, count(*) n, group_concat(trim(b), '+') g FROM t",
            "CREATE VIEW d AS SELECT date('2026-12-24', '+1 day') AS d, strftime('%Y', '2026-12-24') AS y, substr(b, 1, 1) || lower('Q') AS s,"
                + " CASE WHEN b LIKE 'x%' THEN 'yes' END AS l, row_number() OVER (ORDER BY a DESC) AS r FROM t WHERE a > 0",
            "CREATE VIEW vv AS WITH w AS (SELECT * FROM d) SELECT count(*) AS n FROM w JOIN v"
        ]))
        let sums: [TableCell] = [.int(3), .double(1.5), .double(3), .int(1), .int(2), .int(3), .text("x+y")]
        #expect(try await file.page(table: "v", offset: 0).rows == [sums])
        let dates = try await file.page(table: "d", offset: 0, sort: TableSort(column: "r", direction: .descending)).rows
        let first: [TableCell] = [.text("2026-12-25"), .text("2026"), .text("xq"), .text("yes"), .int(2)]
        let second: [TableCell] = [.text("2026-12-25"), .text("2026"), .text("yq"), .null, .int(1)]
        #expect(dates == [first, second])
        #expect(try await file.page(table: "vv", offset: 0).rows == [[.int(2)]])
        #expect(try await file.page(table: "t", offset: 0).rows.map { $0[2] } == [.text("X "), .text("Y"), .null])
    }

    @Test func refusedFunctionsSaySoAndSpareTheRest() async throws {
        let folder = try TableFolder()
        let target = folder.path("written.txt")
        var statements = ["CREATE TABLE t(a TEXT, g AS (instr(a, 'x')))", "INSERT INTO t VALUES('x')"]
        let refused = ["instr('a', 'b')", "replace('a', 'b', 'c')", "trim('a', 'b')", "load_extension('x')", "writefile('\(target)', 'x')",
                       "fts3_tokenizer('x')", "zeroblob(10)", "randomblob(10)", "json_extract('{}', '$')", "nothing_like_it()"]
        for (index, formula) in refused.enumerated() { statements.append("CREATE VIEW v\(index) AS SELECT \(formula) AS x") }
        statements.append("CREATE VIEW reads AS SELECT g FROM t")
        let file = try await open(make(folder, statements))
        for (index, formula) in refused.enumerated() {
            let found = await error { try await file.page(table: "v\(index)", offset: 0) }
            #expect(found == .refusedFunction, "\(formula): \(found?.message ?? "ran")")
        }
        #expect(await error { try await file.page(table: "reads", offset: 0) } == .refusedFunction)
        // The stored column still shows.
        #expect(try await file.page(table: "t", offset: 0).rows == [[.text("x"), .note("Formula, not run")]])
        #expect(!FileManager.default.fileExists(atPath: target))
    }

    @Test func aViewCannotPileUpWork() async throws {
        let folder = try TableFolder()
        var statements = ["CREATE TABLE t(a)", "INSERT INTO t VALUES('a')",
                          "CREATE VIEW likes AS SELECT \((0..<60).map { "a LIKE '%\($0)%'" }.joined(separator: " + ")) AS x FROM t",
                          "CREATE VIEW n0 AS SELECT a FROM t"]
        // Each one refers to the last ten times: ten to the eighth in all.
        for level in 1...8 { statements.append("CREATE VIEW n\(level) AS SELECT \(Array(repeating: "upper(a)", count: 10).joined(separator: "||")) AS a FROM n\(level - 1)") }
        let file = try await open(make(folder, statements))
        #expect(await error { try await file.page(table: "likes", offset: 0) } == .tooComplicated)
        #expect(await error { try await file.page(table: "n8", offset: 0) } == .tooComplicated)
        #expect(try await file.page(table: "n1", offset: 0).rows == [[.text(String(repeating: "A", count: 10))]])
    }

    /// Every way found to make a small file grow large while SQLite compiles it,
    /// which nothing can interrupt. Each must be refused before that.
    @Test func viewsThatGrowWhileCompilingAreRefused() async throws {
        let folder = try TableFolder()
        func ten(_ text: String, _ separator: String = "||") -> String { Array(repeating: text, count: 10).joined(separator: separator) }
        let wide = ["a", "\"a\"", "[a]", "`A`", "x.a"].map { ten($0) }.joined(separator: "||")
        let joined = (0..<10).map { "% AS x\($0)" }.joined(separator: ", ")
        // % is the view one level down.
        let ways: [(name: String, first: String, next: String)] = [
            ("quoted", "SELECT a FROM t", "SELECT \(wide) AS a FROM \"%\" AS x"),
            ("subquery", "SELECT a FROM t", "SELECT \(ten("a")) AS a FROM (SELECT \(ten("a")) AS a FROM %)"),
            ("with", "SELECT a FROM t", "WITH w AS (SELECT \(ten("a")) AS a FROM %) SELECT \(ten("a")) AS a FROM w"),
            ("union", "SELECT a FROM t", ten("SELECT a FROM %", " UNION ALL ")),
            ("join", "SELECT a FROM t", "SELECT x0.a FROM \(joined)"),
            ("where", "SELECT a FROM t", "SELECT a||a||a AS a FROM % WHERE \(ten("a > 'b'", " OR "))"),
            ("order", "SELECT a FROM t", "SELECT \(ten("a")) AS a FROM % ORDER BY 1, 1, 1, a, a"),
            ("inner", "SELECT a FROM t", "SELECT (SELECT \(ten("x.a"))) AS a FROM % AS x"),
            ("renamed", "SELECT a AS a0, a AS a1 FROM t", "SELECT \(ten("a0")) AS a0, \(ten("a1")) AS a1 FROM %")
        ]
        for (name, first, next) in ways {
            var statements = ["CREATE TABLE t(a)", "INSERT INTO t VALUES('a')", "CREATE VIEW n0 AS \(first)"]
            for level in 1...9 { statements.append("CREATE VIEW n\(level) AS \(next.replacingOccurrences(of: "%", with: "n\(level - 1)"))") }
            let file = try await open(make(folder, "\(name).db", statements))
            #expect(await error { try await file.page(table: "n9", offset: 0) } == .tooComplicated, "\(name)")
            #expect(await error { try await file.shape(of: "n9") } == .tooComplicated, "\(name)")
            #expect(try await file.page(table: "n0", offset: 0).rows.count == 1, "\(name)")
        }
    }

    /// The kind of views real files have, on top of each other.
    @Test func reportsOnReportsAreNotRefused() async throws {
        let folder = try TableFolder()
        let file = try await open(make(folder, [
            "CREATE TABLE orders(id INTEGER PRIMARY KEY, customer INT, day TEXT, state TEXT)", "CREATE TABLE lines(order_id INT, item TEXT, price REAL, amount INT)",
            "CREATE TABLE customers(id INTEGER PRIMARY KEY, name TEXT, country TEXT)",
            "INSERT INTO customers VALUES(1, 'A', 'NL'), (2, 'B', 'DE')", "INSERT INTO orders VALUES(1, 1, '2026-01-02', 'paid'), (2, 2, '2026-02-03', 'open')",
            "INSERT INTO lines VALUES(1, 'x', 2.5, 4), (1, 'y', 1, 1), (2, 'x', 3, 2)",
            "CREATE VIEW totals AS SELECT o.id, o.customer, o.day, o.state, sum(l.price * l.amount) AS total, count(l.item) AS items FROM orders o LEFT JOIN lines l ON l.order_id = o.id GROUP BY o.id",
            "CREATE VIEW detailed AS SELECT t.*, c.name, c.country, strftime('%Y-%m', t.day) AS month, CASE WHEN t.total > 100 THEN 'large' WHEN t.total > 10 THEN 'middle' ELSE 'small' END AS size FROM totals t JOIN customers c ON c.id = t.customer",
            "CREATE VIEW months AS WITH paid AS (SELECT * FROM detailed WHERE state = 'paid'), unpaid AS (SELECT * FROM detailed WHERE state <> 'paid') SELECT month, sum(total) AS total, 'paid' AS kind FROM paid GROUP BY month UNION ALL SELECT month, sum(total), 'unpaid' FROM unpaid GROUP BY month",
            "CREATE VIEW best AS SELECT month, kind, total, rank() OVER (PARTITION BY kind ORDER BY total DESC) AS place FROM months WHERE total > (SELECT avg(total) / 100 FROM months)"
        ]))
        #expect(try await file.page(table: "detailed", offset: 0).rows.count == 2)
        #expect(try await file.page(table: "months", offset: 0).rows.count == 2)
        #expect(try await file.page(table: "best", offset: 0, sort: TableSort(column: "total", direction: .descending)).rows.count == 2)
    }

    @Test func viewsWithoutEndStopAndTheConnectionLives() async throws {
        let folder = try TableFolder()
        let file = try await open(make(folder, [
            "CREATE TABLE t(a)", "INSERT INTO t VALUES(1)",
            "CREATE VIEW silent AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT x FROM c WHERE x < 0",
            "CREATE VIEW endless AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT x FROM c"
        ]), limit: .milliseconds(300))
        func patiently<T>(_ body: () async throws -> T) async throws -> T {
            // On a busy Mac even a small read can miss a short limit.
            for _ in 0..<200 { do { return try await body() } catch let error as TableError where error == .timedOut { continue } }
            return try await body()
        }
        #expect(await error { try await file.page(table: "silent", offset: 0) } == .timedOut)
        #expect(await error { try await file.page(table: "endless", offset: 0, sort: TableSort(column: "x", direction: .descending)) } == .timedOut)
        #expect(try await patiently { try await file.page(table: "endless", offset: 0) }.rows.count == 200)
        guard case .moreThan = try await file.count(table: "endless", filter: nil) else { Issue.record("endless has no exact count"); return }
        #expect(try await patiently { try await file.page(table: "t", offset: 0) }.rows == [[.int(1)]])
    }

    @Test func cancelStopsAQuery() async throws {
        let folder = try TableFolder()
        let file = try await open(make(folder, [
            "CREATE TABLE t(a)",
            "CREATE VIEW silent AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT x FROM c WHERE x < 0"
        ]), limit: .seconds(3_600))
        for delay in [0, 1, 50] {
            let task = Task { try await file.page(table: "silent", offset: 0) }
            try await Task.sleep(for: .milliseconds(delay))
            task.cancel()
            #expect(await error { try await task.value } == .cancelled)
        }
        #expect(try await file.page(table: "t", offset: 0).rows.isEmpty)
    }

    @Test func hostileNames() async throws {
        let folder = try TableFolder()
        let odd = "w\"; DROP TABLE t; --"
        let file = try await open(make(folder, [
            "CREATE TABLE \(odd.sqlQuotedIdentifier)(\("a\"b'c".sqlQuotedIdentifier), \"select\")", "INSERT INTO \(odd.sqlQuotedIdentifier) VALUES(7, 8)"
        ]))
        #expect(try await file.tables().map(\.name) == [odd])
        #expect(try await file.page(table: odd, offset: 0, sort: TableSort(column: "a\"b'c", direction: .ascending),
                                    filter: TableFilter(column: "select", op: .isEqual, value: "8")).rows == [[.int(7), .int(8)]])
        #expect(await error { try await file.page(table: "sqlite_schema", offset: 0) } == .noSuchTable)
    }

    // MARK: - What an AI gets

    @Test func passagesCapEverything() async throws {
        let folder = try TableFolder()
        let long = String(repeating: "n", count: 3_000)
        var statements = (0..<25).map { "CREATE TABLE t\(String(format: "%02d", $0))(id, v)" }
        statements += (0..<25).map { "INSERT INTO t\(String(format: "%02d", $0)) \(numbers(7)) SELECT x, 'line' || char(10) || printf('%.*c', 900, 'y') FROM c" }
        statements.append("CREATE TABLE a_wide(\((0..<100).map { "\"\($0)\(long)\" \(long)" }.joined(separator: ",")))")
        statements.append("CREATE VIEW a_bad AS SELECT instr('a', 'b')")
        let url = try make(folder, statements)
        let passages = try await DocumentRegistry.patient.open(url).passagesForPerson
        #expect(passages.reduce(0) { $0 + $1.text.utf8.count } < TablePassages.bytes + 1_000)
        #expect(passages.allSatisfy { !$0.text.contains(String(long.prefix(101))) && !$0.text.contains(folder.url.path) })
        #expect(passages.filter { $0.place.hasPrefix("a_wide, column") || $0.place.contains("…, column") || $0.text.hasPrefix("Column 0") }.count <= 60)
        #expect(passages.last?.text.contains("6 more tables") == false)
        #expect(passages.last?.text.contains("7 more tables") == true)
        #expect(passages.last?.text.contains("40 more columns in a_wide") == true)
        let sample = passages.first { $0.place == "t00, sample rows" }
        #expect(sample?.text.components(separatedBy: "\n").count == 6)
        #expect(try await DocumentRegistry.patient.open(url).passagesForPerson.map(\.id) == passages.map(\.id))
    }
}

private func queueName() -> String { String(cString: __dispatch_queue_get_label(nil)) }
private extension SQLiteTableFile { func currentQueue() -> String { queueName() } }
private extension CSVTableFile { func currentQueue() -> String { queueName() } }
