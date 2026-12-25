@testable import ContextDocuments
import ContextDomain
@testable import ContextSQLite
import Foundation
import Synchronization
import Testing

/// Measurements that take minutes, need disk space or depend on the clock.
/// Run by hand, one at a time, in release:
/// `CONTEXT_TABLE_PROOF=1 swift test -c release -Xswiftc -enable-testing --filter TableProofTests`
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CONTEXT_TABLE_PROOF"] != nil))
struct TableProofTests {
    private static let numbers = "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT %)"
    private func numbers(_ count: Int) -> String { Self.numbers.replacingOccurrences(of: "%", with: String(count)) }

    private func make(_ folder: TableFolder, _ name: String, _ statements: [String]) throws -> URL {
        let db = try SQLiteDatabase(path: folder.path(name))
        for statement in statements { try db.execute(statement) }
        db.close()
        return folder.url.appendingPathComponent(name)
    }

    private func seconds(_ body: () async throws -> Void) async throws -> Double {
        let start = ContinuousClock.now
        try await body()
        let time = ContinuousClock.now - start
        return Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
    }

    /// The most memory this process ever used, in MB.
    private func peak() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss / 1_048_576
    }

    /// Every allowed function, as many times as is let through, on the largest
    /// values, without end: the time limit and a cancel must stop it.
    @Test func limitsHoldForEveryFunction() async throws {
        let folder = try TableFolder()
        let forms: [String: String] = [
            "octet_length": "octet_length(a)", "coalesce": "coalesce(NULL, a)", "ifnull": "ifnull(a, 1)", "nullif": "nullif(a, b)",
            "iif": "iif(a = b, a, b)", "if": "iif(a = b, b, a)", "likely": "likely(a)", "unlikely": "unlikely(a)", "likelihood": "likelihood(a, 0.5)",
            "char": "char(\((0..<100).map { String($0 + 65) }.joined(separator: ",")))", "count": "(SELECT count(a) FROM t)",
            "row_number": "(SELECT row_number() OVER (ORDER BY a) FROM t)", "rank": "(SELECT rank() OVER (ORDER BY a) FROM t)",
            "dense_rank": "(SELECT dense_rank() OVER (ORDER BY a) FROM t)",
            "avg": "(SELECT avg(a) FROM t)", "sum": "(SELECT sum(a) FROM t)", "total": "(SELECT total(a) FROM t)",
            "group_concat": "(SELECT group_concat(substr(a, 1, 20000), b) FROM t)", "string_agg": "(SELECT string_agg(substr(a, 1, 20000), '') FROM t)",
            "min": "min(a, b, a, b)", "max": "max(a, b, a, b)", "concat": "concat(substr(a, 1, 24000), substr(b, 1, 24000))",
            "concat_ws": "concat_ws(',', substr(a, 1, 24000), substr(b, 1, 24000))", "format": "format('%.45000f', 1.0/3)",
            "printf": "printf('%,.*c%s', 20000, 'x', substr(a, 1, 24000))", "hex": "hex(substr(a, 1, 24000))", "unhex": "unhex(a)",
            "substr": "substr(a, -40000, 39000)", "substring": "substring(a, 25000, 20000)", "round": "round(a, 30)",
            "strftime": "strftime(substr(d, 1, 8000), '2026-01-01')", "timediff": "timediff(a, b)", "date": "date('2026-01-01', a)",
            "time": "time(a)", "datetime": "datetime(a, b)", "julianday": "julianday(a)", "unixepoch": "unixepoch(a)",
            "like": "a LIKE '%\(String(repeating: "_a%", count: 30))b'", "glob": "a GLOB '*\(String(repeating: "?a*", count: 30))b'",
            "current_date": "current_date", "current_time": "current_time", "current_timestamp": "current_timestamp"
        ]
        var statements = ["CREATE TABLE t(a TEXT, b TEXT, d TEXT)",
                          "INSERT INTO t VALUES(printf('%.*c', 49000, 'a'), printf('%.*c', 48999, 'a') || 'c', '\(String(repeating: "%Y", count: 4_000))')"]
        let functions = UntrustedState.functions.keys.sorted()
        let counts = [400, 200, 100, 50, 25, 10]
        for function in functions {
            let form = forms[function] ?? "\(function)(a)"
            for count in counts {
                let all = Array(repeating: "ifnull(octet_length(\(form)), 0)", count: count).joined(separator: "+")
                statements.append("CREATE VIEW \"\(function)-\(count)\" AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT sum(\(all)) AS s FROM c, t")
            }
        }
        let file = try await SQLiteTableFile.open(make(folder, "f.db", statements), timeLimit: .seconds(2))
        var worst = (limit: 0.0, cancel: 0.0)
        for function in functions {
            var ran = false
            for count in counts {
                let table = "\(function)-\(count)"
                var found: TableError?
                let time = try await seconds { () async throws -> Void in do { _ = try await file.page(table: table, offset: 0) } catch { found = error as? TableError } }
                if found == .tooComplicated { continue }
                ran = true
                #expect(found == .timedOut, "\(table): \(found?.message ?? "finished")")
                let task = Task { try await file.page(table: table, offset: 0) }
                try await Task.sleep(for: .milliseconds(300))
                let stopping = try await seconds { () async throws -> Void in task.cancel(); _ = try? await task.value }
                worst = (max(worst.limit, time), max(worst.cancel, stopping))
                print("PROOF \(table): stopped after \(time) s, cancelled in \(stopping) s")
                break
            }
            #expect(ran, "\(function) never ran")
        }
        print("PROOF functions: longest \(worst.limit) s with a limit of 2, longest cancel \(worst.cancel) s")
    }

    /// Made-up views on views. Whatever is let through must compile in time.
    @Test func madeUpViewsCompileInTime() async throws {
        let folder = try TableFolder()
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ below: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(below))
        }
        func formula(_ names: [String]) -> String {
            let one = { names[next(names.count)] }
            let shapes: [() -> String] = [
                { one() }, { "upper(\(one()))" }, { "(\(one()) || \(one()) || \(one()))" }, { "CASE WHEN \(one()) > 1 THEN \(one()) ELSE \(one()) END" },
                { "\"\(one())\" + [\(one())]" }, { "(SELECT max(\(one()), \(one())))" }, { "(SELECT max(a0) FROM t WHERE a1 = \(one()))" },
                { Array(repeating: one(), count: 1 + next(12)).joined(separator: "||") }, { "coalesce(\(one()), \(one()), 1)" }
            ]
            return shapes[next(shapes.count)]()
        }
        var statements = ["CREATE TABLE t(a0, a1, a2)", "INSERT INTO t VALUES(1, 'x', 2)"]
        let chains = 150, levels = 7
        for chain in 0..<chains {
            for level in 0..<levels {
                func source() -> String { level == 0 ? "t" : "v\(chain)_\(next(4) == 0 ? next(level) : level - 1)" }
                func select() -> String {
                    let columns = (0..<3).map { "\(formula(["a0", "a1", "a2"])) AS a\($0)" }.joined(separator: ", ")
                    let tails = ["", " WHERE \(formula(["a0", "a1", "a2"])) > 0", " ORDER BY a0, 2", " GROUP BY a1", " LIMIT 5", " WHERE a0 IN (SELECT a1 FROM \(source()))"]
                    let joined = ["\(source())", "\(source())", "(SELECT * FROM \(source()))", "\(source()) JOIN (SELECT 1 AS z FROM \(source())) ON z = a1"]
                    return "SELECT \(columns) FROM \(joined[next(joined.count)])\(tails[next(tails.count)])"
                }
                let body = switch next(6) {
                case 0: "WITH w AS (\(select())) SELECT a0||a0||a0 AS a0, a1, a2 FROM w"
                case 1: "SELECT * FROM (\(select())) UNION ALL SELECT * FROM (\(select()))"
                case 2: "SELECT *, a0 AS b0, a1 AS b1 FROM (\(select()))"
                default: select()
                }
                statements.append("CREATE VIEW v\(chain)_\(level) AS \(body)")
            }
        }
        let file = try await SQLiteTableFile.open(make(folder, "v.db", statements), timeLimit: .seconds(2))
        var longest = 0.0, allowed = 0, refused = 0
        for chain in 0..<chains {
            for level in 0..<levels {
                let table = "v\(chain)_\(level)"
                var found: TableError?
                let time = try await seconds { () async throws -> Void in
                    do { _ = try await file.page(table: table, offset: 0, sort: TableSort(column: "a0", direction: .ascending),
                                                 filter: TableFilter(column: "a1", op: .greaterThan, value: "1")) } catch { found = error as? TableError }
                }
                if found == .tooComplicated { refused += 1 } else { allowed += 1 }
                if let found, ![.tooComplicated, .valueTooBig, .timedOut].contains(found) { print("PROOF \(table): \(found.message)") }
                longest = max(longest, time)
            }
        }
        print("PROOF views: \(allowed) let through, \(refused) refused, longest \(longest) s, peak \(peak()) MB")
        #expect(longest < 4)
    }

    /// Another program changes every row in each transaction. Every copy must
    /// show one of its states, whole.
    @Test(arguments: ["DELETE", "TRUNCATE", "PERSIST", "WAL"]) func neverMixedRows(journal: String) async throws {
        let folder = try TableFolder()
        let url = try make(folder, "busy.db", ["CREATE TABLE t(a, b)", "INSERT INTO t \(numbers(20_000)) SELECT x, 0 FROM c"])
        let writer = try OtherProgram(database: url)
        defer { writer.kill() }
        writer.run("PRAGMA journal_mode = \(journal); PRAGMA synchronous = OFF; PRAGMA cache_size = 5; PRAGMA cache_spill = 5; PRAGMA busy_timeout = 60000;")
        let isDone = Atomic<Bool>(false)
        let feeding = Task.detached {
            var round = 0
            while !isDone.load(ordering: .relaxed) {
                round += 1
                writer.run("BEGIN; UPDATE t SET b = \(round); \(round % 5 == 0 ? "ROLLBACK" : "COMMIT");")
            }
            return round
        }
        let opens = journal == "DELETE" || journal == "WAL" ? 5_000 : 1_000
        var good = 0, busy = 0, mixed = 0, states: Set<String> = []
        for _ in 0..<opens {
            do {
                let file = try await SQLiteTableFile.open(url, timeLimit: .seconds(60))
                let ends = try await [0, 9_999, 19_999].asyncMap { try await file.page(table: "t", offset: $0, limit: 1, sort: nil, filter: nil).rows.first?[1] }
                let value = ends[0]?.displayText ?? "none"
                let same = try await file.count(table: "t", filter: TableFilter(column: "b", op: .isEqual, value: value))
                if same == .exact(20_000), Set(ends.map { $0?.displayText }).count == 1 { good += 1 } else { mixed += 1 }
                states.insert(value)
                await file.close()
            } catch let error as TableError where error == .busy { busy += 1 }
        }
        isDone.store(true, ordering: .relaxed)
        let rounds = await feeding.value
        print("PROOF \(journal): \(opens) opens, \(good) whole, \(mixed) mixed, \(busy) said busy, \(states.count) different states, \(rounds) transactions meanwhile, peak \(peak()) MB")
        #expect(mixed == 0)
        #expect(good > 0)
    }

    @Test func twoHundredThousandRowsOfCSV() async throws {
        let folder = try TableFolder()
        var text = "id,name,system,ports\n"
        for row in 0..<200_000 { text += "\(row),host-\(row &* 7_919 % 200_000),\(row % 3 == 0 ? "Windows 11" : "Ubuntu"),\(row % 977)\n" }
        let file = try await TableFiles.open(folder.write("rows.csv", Data(text.utf8)))
        for column in ["id", "name", "ports"] {
            let sorting = try await seconds { () async throws -> Void in #expect(try await file.page(table: "rows", offset: 0, sort: TableSort(column: column, direction: .descending)).rows.count == 200) }
            print("PROOF csv sorted by \(column): \(sorting) s")
        }
        let filter = TableFilter(column: "system", op: .contains, value: "windows")
        let both = try await seconds { () async throws -> Void in
            #expect(try await file.page(table: "rows", offset: 400, sort: TableSort(column: "name", direction: .ascending), filter: filter).rows.count == 200)
        }
        let counting = try await seconds { () async throws -> Void in #expect(try await file.count(table: "rows", filter: filter) == .exact(66_667)) }
        print("PROOF csv filtered and sorted: \(both) s, counted: \(counting) s")
    }

    /// Run alone: the peak is that of the whole process.
    @Test(arguments: ["\"", ""]) func aHundredMegabytesOnOneLine(start: String) async throws {
        let folder = try TableFolder()
        let url = folder.write("long.csv", Data("a,b\n1,\(start)".utf8))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        let piece = Data(String(repeating: start.isEmpty ? "word " : "word,x\n", count: 100_000).utf8)
        for _ in 0..<(100_000_000 / piece.count) { try handle.write(contentsOf: piece) }
        try handle.close()
        let time = try await seconds { () async throws -> Void in
            let file = try await CSVTableFile.open(url, timeLimit: .seconds(60))
            let table = try #require(try await file.tables().first?.name)
            print("PROOF one line: \(try await file.count(table: table, filter: nil))")
            let page = try await file.page(table: table, offset: 0)
            #expect(!page.rows.isEmpty)
        }
        print("PROOF 100 MB, \(start.isEmpty ? "one line" : "a quote never closed"): \(time) s, peak \(peak()) MB")
        #expect(peak() < 300)
    }

    @Test func aLargeDatabase() async throws {
        let folder = try TableFolder()
        let url = try make(folder, "large.db", [
            "PRAGMA synchronous = OFF", "CREATE TABLE small(a INTEGER)", "INSERT INTO small \(numbers(10_000_000)) SELECT x FROM c",
            "CREATE TABLE wide(a INTEGER, b TEXT)", "INSERT INTO wide \(numbers(180_000)) SELECT x, printf('%.*c', 4000, 'x') FROM c"
        ])
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        let clock = ContinuousClock.now
        let file = try await TableFiles.open(url)
        print("PROOF large: \(size / 1_000_000) MB opened in \(ContinuousClock.now - clock)")
        for table in ["small", "wide"] {
            let first = try await seconds { () async throws -> Void in #expect(try await file.page(table: table, offset: 0).rows.count == 200) }
            let counting = try await seconds { () async throws -> Void in print("PROOF large \(table): \(try await file.count(table: table, filter: nil))") }
            print("PROOF large \(table): first page \(first) s, count \(counting) s")
        }
        var copy = SQLiteCopy()
        copy.canClone = false
        let copying = try await seconds { () async throws -> Void in try await SQLiteTableFile.open(url, timeLimit: .seconds(2), copy: copy).close() }
        print("PROOF large: without a clone \(copying) s, peak \(peak()) MB")
    }
}

private extension Array {
    func asyncMap<T>(_ body: (Element) async throws -> T) async rethrows -> [T] {
        var all: [T] = []
        for element in self { all.append(try await body(element)) }
        return all
    }
}
