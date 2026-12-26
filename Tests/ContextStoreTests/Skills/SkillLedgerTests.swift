import ContextSQLite
import Foundation
import Testing
@testable import ContextStore

@Suite struct SkillLedgerTests {
    private func temp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("skill-ledger-\(UUID().uuidString)")
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    @Test func recordsAndListsNewestFirst() throws {
        let ledger = try SkillLedger(path: nil)
        try ledger.record(SkillUse(skill: "client-report", note: "Clients/Halden/report.md", reader: "claude-code", at: at(0), tokens: 310))
        try ledger.record(SkillUse(skill: "client-report", note: "Scratch/summary.md", reader: "writer", at: at(60), tokens: 290))
        try ledger.record(SkillUse(skill: "client-report", note: nil, reader: "servitor", at: at(120), tokens: 0))
        try ledger.record(SkillUse(skill: "severity-words", reader: "writer", at: at(30), tokens: 50))

        let lately = try ledger.lately(skill: "client-report")
        #expect(lately.map(\.reader) == ["servitor", "writer", "claude-code"])
        #expect(lately.map(\.note) == [nil, "Scratch/summary.md", "Clients/Halden/report.md"])
        #expect(lately.map(\.tokens) == [0, 290, 310])
        // Times come back to the millisecond.
        #expect(abs(lately[2].at.timeIntervalSince(at(0))) < 0.001)
        #expect(try ledger.lately(skill: "client-report", limit: 2).count == 2)
        #expect(try ledger.lately(skill: "client-report", limit: 0).isEmpty)
        #expect(try ledger.lately(skill: "never-used").isEmpty)
        #expect(try ledger.lastUse(of: "client-report")?.reader == "servitor")
        #expect(try ledger.lastUse(of: "never-used") == nil)
    }

    @Test func sameInstantKeepsTheOrderOfWriting() throws {
        let ledger = try SkillLedger(path: nil)
        for reader in ["a", "b", "c"] { try ledger.record(SkillUse(skill: "x", reader: reader, at: at(5))) }
        #expect(try ledger.lately(skill: "x").map(\.reader) == ["c", "b", "a"])
    }

    @Test func countsFromADayOn() throws {
        let ledger = try SkillLedger(path: nil)
        for day in 0..<5 { try ledger.record(SkillUse(skill: "x", reader: "writer", at: at(Double(day) * 86_400))) }
        #expect(try ledger.count(skill: "x") == 5)
        #expect(try ledger.count(skill: "x", since: at(2 * 86_400)) == 3)
        #expect(try ledger.count(skill: "x", since: at(2 * 86_400 + 1)) == 2)
        #expect(try ledger.count(skill: "x", since: at(10 * 86_400)) == 0)
        #expect(try ledger.count(skill: "y") == 0)
    }

    @Test func theLastUseOfEverySkill() throws {
        let ledger = try SkillLedger(path: nil)
        try ledger.record(SkillUse(skill: "a", reader: "old", at: at(0)))
        try ledger.record(SkillUse(skill: "b", reader: "only", at: at(1)))
        try ledger.record(SkillUse(skill: "a", reader: "new", at: at(2)))
        let last = try ledger.lastUses()
        #expect(last.keys.sorted() == ["a", "b"])
        #expect(last["a"]?.reader == "new" && last["b"]?.reader == "only")
    }

    @Test func aNegativeTokenCountIsStoredAsNone() throws {
        let ledger = try SkillLedger(path: nil)
        try ledger.record(SkillUse(skill: "x", reader: "r", at: at(0), tokens: -5))
        #expect(try ledger.lately(skill: "x").first?.tokens == 0)
    }

    @Test func oddTimesDoNotBreakIt() throws {
        let ledger = try SkillLedger(path: nil)
        try ledger.record(SkillUse(skill: "x", reader: "r", at: .distantPast))
        try ledger.record(SkillUse(skill: "x", reader: "r", at: Date(timeIntervalSince1970: 0)))
        try ledger.record(SkillUse(skill: "x", reader: "r", at: Date(timeIntervalSince1970: .nan)))
        // A time that cannot be read back is counted but not listed.
        #expect(try ledger.count(skill: "x") == 3)
        #expect(try ledger.lately(skill: "x").contains { $0.at == Date(timeIntervalSince1970: 0) })
    }

    @Test func useSurvivesClosingAndOpeningAgain() throws {
        let folder = temp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let index = folder.appendingPathComponent("index.sqlite")
        let url = SkillLedger.url(besideIndex: index)
        #expect(url.lastPathComponent == "skilluse.sqlite" && url.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent)
        let first = try SkillLedger(path: url.path)
        try first.record(SkillUse(skill: "x", note: "Scratch/a.md", reader: "writer", at: at(0), tokens: 7))
        first.close()
        let second = try SkillLedger(path: url.path)
        #expect(try second.lately(skill: "x") == [SkillUse(skill: "x", note: "Scratch/a.md", reader: "writer", at: at(0), tokens: 7)])
        // Opened twice at once, as the app and contextctl do.
        let third = try SkillLedger(path: url.path)
        try third.record(SkillUse(skill: "x", reader: "servitor", at: at(1)))
        #expect(try second.count(skill: "x") == 2)
        second.close()
        third.close()
    }

    @Test func aFileMadeByANewerBuildIsLeftAsItIs() throws {
        let folder = temp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("skilluse.sqlite")
        let made = try SkillLedger(path: url.path)
        try made.record(SkillUse(skill: "x", reader: "r", at: at(0)))
        made.close()
        let db = try SQLiteDatabase(path: url.path)
        try db.setUserVersion(SkillLedger.schemaVersion + 5)
        db.close()
        let before = try Data(contentsOf: url)
        #expect(throws: SQLiteError.newerVersion(found: SkillLedger.schemaVersion + 5, supported: SkillLedger.schemaVersion)) {
            _ = try SkillLedger(path: url.path)
        }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func aDamagedFileIsNotReplaced() throws {
        let folder = temp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("skilluse.sqlite")
        let junk = Data(String(repeating: "not a database ", count: 400).utf8)
        try junk.write(to: url)
        #expect(throws: (any Error).self) { _ = try SkillLedger(path: url.path) }
        #expect(try Data(contentsOf: url) == junk)
    }

    @Test func manyWritersAtOnceLoseNothing() async throws {
        let folder = temp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("skilluse.sqlite")
        let shared = try SkillLedger(path: url.path)
        let base = start
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for n in 0..<25 { try? shared.record(SkillUse(skill: "x", reader: "w\(worker)", at: base.addingTimeInterval(Double(n)))) }
                }
            }
        }
        #expect(try shared.count(skill: "x") == 200)
        shared.close()
    }

    @Test func readerAndNoteAreCleanedBeforeTheyAreKept() throws {
        let ledger = try SkillLedger(path: nil)
        try ledger.record(SkillUse(skill: "x", note: "./Clients//Halden/report.md", reader: "evil\nname\u{7}" + String(repeating: "z", count: 500), at: at(1)))
        try ledger.record(SkillUse(skill: "x", note: "a\nb.md", reader: "\n\t", at: at(2)))
        try ledger.record(SkillUse(skill: "x", note: "../../etc/passwd", reader: "r", at: at(3)))
        try ledger.record(SkillUse(skill: "x", note: "/abs/path.md", reader: "r", at: at(4)))
        try ledger.record(SkillUse(skill: "x", note: "Notes/.hidden/a.md", reader: "r", at: at(5)))
        try ledger.record(SkillUse(skill: "x", note: String(repeating: "a/", count: 400) + "b.md", reader: "r", at: at(6)))
        let uses = try ledger.lately(skill: "x", limit: 10)
        #expect(uses.count == 6)
        #expect(uses.map(\.note) == [nil, nil, nil, nil, nil, "Clients/Halden/report.md"])
        let long = try #require(uses.last)
        #expect(long.reader.count == 64 && long.reader.hasPrefix("evilname") && !long.reader.contains("\n"))
        #expect(uses[4].reader == "unknown")
    }

    @Test func theOldestRowsGoWhenThereAreTooMany() throws {
        let ledger = try SkillLedger(path: nil, mostRows: 5)
        for n in 0..<12 { try ledger.record(SkillUse(skill: "x", reader: "r\(n)", at: at(Double(n)))) }
        #expect(try ledger.count(skill: "x") == 5)
        #expect(try ledger.lately(skill: "x", limit: 10).map(\.reader) == ["r11", "r10", "r9", "r8", "r7"])
        #expect(SkillLedger.mostRows >= 1_000)
    }
}
