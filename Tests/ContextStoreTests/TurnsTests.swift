import ContextDomain
import Darwin
@testable import ContextStore
import ContextVault
import Foundation
import Synchronization
import Testing

/// A temp vault with notes written straight to disk, as bytes.
final class TurnBench {
    let vault: BaseVault
    var ws: Workspace

    init() {
        vault = tempVault()
        ws = Workspace(vault: vault)
    }

    deinit { try? FileManager.default.removeItem(at: vault.root) }

    func put(_ text: String, at path: String = "Scratch/Note.md") throws {
        let url = vault.url(forRelativePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func bytes(_ path: String = "Scratch/Note.md") throws -> Data {
        try Data(contentsOf: vault.url(forRelativePath: path))
    }

    /// Bytes as text; compare with `same`, not `==`, for Unicode.
    func text(_ path: String = "Scratch/Note.md") throws -> String {
        String(decoding: try bytes(path), as: UTF8.self)
    }

    func hand(_ old: String, _ new: String, at path: String = "Scratch/Note.md") throws {
        let now = try text(path)
        #expect(now.contains(old))
        try put(now.replacingOccurrences(of: old, with: new), at: path)
    }

    @discardableResult
    func edit(
        _ changes: [(String, String)], at path: String = "Scratch/Note.md", base: String? = nil,
        turn: String = "t-1", agent: String = "sample-ai", saving: AgentEditSaving = .hold
    ) throws -> AgentReply {
        let version = base ?? (try? bytes(path)).map { NoteVersion.of($0) } ?? String(repeating: "0", count: 16)
        return try ask(.edit(AgentEditRequest(
            path: path, base: version, changes: changes.map { AgentReplacement(find: $0.0, replace: $0.1, why: "because") },
            turn: turn, agent: agent
        ), saving: saving))
    }

    @discardableResult
    func ask(_ command: AgentCommand) throws -> AgentReply {
        guard case .agent(let reply) = try ws.apply(.agent(command)) else { throw AgentEditError.noSuchTurn }
        return reply
    }

    @discardableResult
    func run(_ command: TurnCommand, seen: [Int: AgentChange.State]? = nil) throws -> TurnReport {
        guard case .turn(let report) = try ws.apply(.turn(command, seen: seen)) else { throw AgentEditError.noSuchTurn }
        return report
    }

    var record: URL { vault.state.appendingPathComponent("turns/t-1.json") }

    func lock(_ path: String = "Scratch/Note.md", _ locked: Bool = true) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: locked ? 0o444 : 0o644], ofItemAtPath: vault.url(forRelativePath: path).path
        )
    }

    func refusal(_ body: () throws -> some Any) -> AgentEditError? {
        do { _ = try body(); return nil } catch { return error as? AgentEditError }
    }
}

private let page = """
---
owner: sample
unknown: [keep, me]
---
# Findings

The reset link never expires. See [[Other note]] and ![[shot.png]].

The second paragraph is about cookies.

The last paragraph has no newline
"""

@Suite struct TurnsCheckTests {
    @Test func versionIsTheFirstSixteenHexOfSHA256() {
        #expect(NoteVersion.of(Data("abc".utf8)) == "ba7816bf8f01cfea")
    }

    @Test func wordsThatAreNotThereGiveTheNearestText() throws {
        let b = TurnBench()
        try b.put(page)
        guard case .notFound(change: 1, nearest: let nearest?) = b.refusal({
            try b.edit([("cookies", "tokens"), ("The reset lnk never expire.", "x")])
        }) else { Issue.record("Expected notFound"); return }
        #expect(nearest == "The reset link never expires. See [[Other note]] and ![[shot.png]].")
        #expect(b.refusal { try b.edit([("zzzz qqqq", "x")]) } == .notFound(change: 0, nearest: nil))
        #expect(try b.text() == page)
        #expect(try b.ws.agentTurn("t-1") == nil)
    }

    @Test func wordsThatAreThereTwiceAreRefusedWithTheCount() throws {
        let b = TurnBench()
        try b.put("aaa and aaa")
        #expect(b.refusal { try b.edit([("aaa", "x")]) } == .foundSeveral(change: 0, count: 2))
        // Overlapping places count too.
        #expect(b.refusal { try b.edit([("aa", "x")]) } == .foundSeveral(change: 0, count: 4))
    }

    @Test func oldVersionIsFineWhileTheWordsAreUntouched() throws {
        let b = TurnBench()
        try b.put(page)
        let old = NoteVersion.of(try b.bytes())
        try b.hand("cookies", "sessions")
        try b.edit([("never expires", "lasts for days")], base: old)
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == page.replacingOccurrences(of: "cookies", with: "sessions")
            .replacingOccurrences(of: "never expires", with: "lasts for days"))
    }

    @Test func oldVersionWithChangedWordsHandsBackThePassage() throws {
        let b = TurnBench()
        try b.put(page)
        let old = NoteVersion.of(try b.bytes())
        try b.hand("about cookies", "about sessions")
        let now = NoteVersion.of(try b.bytes())
        let refused = b.refusal { try b.edit([("never expires", "x"), ("paragraph is about cookies.", "y")], base: old) }
        #expect(refused == .stale(change: 1, passage: "The second paragraph is about sessions.", version: now))
        #expect(try b.ws.agentTurn("t-1") == nil)
    }

    @Test func badShapesAndLimits() throws {
        let b = TurnBench()
        try b.put(page)
        #expect(b.refusal { try b.edit([]) } == .noChanges)
        #expect(b.refusal { try b.edit([("", "x")]) } == .emptyFind(change: 0))
        #expect(b.refusal { try b.edit([("cookies", "cookies")]) } == .nothingToChange(change: 0))
        #expect(b.refusal { try b.edit([("cookies", "x")], base: "9f2c41") } == .badVersion)
        #expect(b.refusal { try b.edit([("cookies", "x")], agent: "a\nb") } == .badAgentName)
        #expect(b.refusal { try b.edit([("about cookies", "x"), ("cookies.", "y")]) } == .changesOverlap(change: 1, with: 0))
        #expect(b.refusal { try b.edit(Array(repeating: ("a", "b"), count: 101)) } == .tooManyChanges(101))
        // 7 for "cookies" and 7 for "because".
        #expect(b.refusal { try b.edit([("cookies", String(repeating: "x", count: 199_987))]) } == .tooLong(200_001))
        try b.edit([("cookies", String(repeating: "x", count: 199_986))])

        let words = (0..<100).map { "word\($0)." }
        try b.put(words.joined(separator: " "), at: "Scratch/Many.md")
        #expect(try b.edit(words.map { ($0, "new") }, at: "Scratch/Many.md").added.count == 100)
    }

    @Test(arguments: [
        "", "..", "../x", "a/b", "/etc/passwd", "a.json", "a b", "é", "a\0", "a\n", "%2e", String(repeating: "a", count: 65),
    ])
    func hostileTurnIDs(id: String) throws {
        let b = TurnBench()
        try b.put(page)
        #expect(b.refusal { try b.edit([("cookies", "x")], turn: id) } == .badTurnID)
        #expect(b.refusal { try b.run(.keep(turn: id)) } == .badTurnID)
        #expect(b.refusal { try b.run(.undo(turn: id)) } == .badTurnID)
        #expect(b.refusal { try b.ws.agentTurn(id) } == .badTurnID)
        #expect(b.ws.agentTurns() == AgentTurnList())
    }

    @Test func hostilePathsReadAsMissing() throws {
        let b = TurnBench()
        try b.put("secret words", at: "Scratch/Note.md")
        try b.put("secret words", at: "Clipboard/Clip.md")
        try b.put("secret words", at: ".trash/Old.md")
        try b.put("secret words", at: "Scratch/plain.txt")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-out-\(UUID().uuidString).md")
        try Data("secret words".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: b.vault.scratch.appendingPathComponent("Link.md"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(
            at: b.vault.scratch.appendingPathComponent("Clip.md"),
            withDestinationURL: b.vault.clipboard.appendingPathComponent("Clip.md")
        )
        for path in [
            "", "/", outside.path, "../\(outside.lastPathComponent)", "Scratch/../Scratch/Note.md", "./Scratch/Note.md",
            "Scratch//Note.md", "/Scratch/Note.md", "Scratch/Note.md/", "Scratch", ".trash/Old.md", "Scratch/plain.txt",
            "Scratch/Link.md", "Scratch/Clip.md", "Clipboard/Clip.md", "clipboard/clip.md", "Scratch/Note.md\0", "Projects/Nope/context.md",
        ] {
            #expect(b.refusal { try b.edit([("secret", "x")], at: path) } == .noSuchNote, "\(path)")
        }
        #expect(!FileManager.default.fileExists(atPath: b.vault.projects.appendingPathComponent("Nope").path))
        #expect(try String(contentsOf: outside, encoding: .utf8) == "secret words")
        #expect(!AgentEditError.noSuchNote.message.contains("/Users"))
    }

    @Test(arguments: [
        "---\nprivate: true\n---\nhello words", "---\r\nprivate: true # mine\r\n---\r\nhello words",
        "---\ntags: [work, private]\n---\nhello words", "---\ntags:\n  - private\n---\nhello words",
        "---\ntags: Private\n---\nhello words", "---\nprivate: yes please\n---\nhello words",
        "---\ntags: [private/home]\n---\nhello words", "hello words `#private`",
        "hello words #private", "#private\nhello words", "(#Private) hello words",
        "\u{FEFF}---\nprivate: true\n---\nhello words", "---\nprivate: true\nhello words",
    ])
    func privateNoteReadsAsMissing(text: String) throws {
        let b = TurnBench()
        try b.put(text)
        #expect(b.refusal { try b.edit([("hello", "x")]) } == .noSuchNote)
        #expect(b.refusal { try b.edit([("not there", "x")], base: String(repeating: "0", count: 16)) } == .noSuchNote)
        #expect(b.refusal { try b.edit([("hello", "x")], at: "Scratch/Gone.md") } == .noSuchNote)
        #expect(try b.text().utf8.elementsEqual(text.utf8))
    }

    @Test func unsavedTypingCountsAsTheNote() throws {
        let b = TurnBench()
        let store = b.ws.store(for: .scratch)
        let note = store.create(text: "one two")
        let path = try #require(b.ws.turnPath(of: store.fileURL(id: note.id)))
        try b.ws.apply(.stageText(.scratch, id: note.id, text: "one two #private"))
        #expect(b.refusal { try b.edit([("one", "x")], at: path) } == .noSuchNote)
        try b.ws.apply(.stageText(.scratch, id: note.id, text: "one two three"))
        try b.edit([("one", "1")], at: path, saving: .rightAway)
        #expect(store.note(id: note.id)?.text == "1 two three")
        #expect(try b.text(path) == "1 two three")
    }
}

@Suite struct TurnsKeepTests {
    /// Fields came one by one. A record can have all of them or none.
    @Test func everyLaterFieldIsReadAndNoneIsNeeded() throws {
        let b = TurnBench()
        try b.put("first")
        try b.edit([("first", "one")])
        let files = TurnFiles(vault: b.vault)
        var turn = try #require(try files.load("t-1"))
        turn.changes[0].from = [AgentSource(about: "one", title: "Tom", words: "one", note: "Scratch/Call.md")]
        turn.changes[0].lines = [turn.changes[0].spot]
        turn.changes[0].exactBase = String(repeating: "a", count: 64)
        try files.save(turn)
        #expect(try files.load("t-1")?.changes == turn.changes)
        turn.changes[0].from = nil
        turn.changes[0].lines = nil
        turn.changes[0].exactBase = nil
        try files.save(turn)
        let json = String(decoding: try Data(contentsOf: files.folder.appendingPathComponent("t-1.json")), as: UTF8.self)
        #expect(!["\"from\"", "\"lines\"", "\"exactBase\"", "\"written\""].contains { json.contains($0) })
        #expect(try files.load("t-1")?.changes == turn.changes)
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "one")
    }

    @Test func savedAnswerTimesSurviveReopeningAndOlderRecordsStillUndo() throws {
        let b = TurnBench()
        try b.put("first")
        try b.put("second", at: "Scratch/Second.md")
        try b.edit([("first", "one")], saving: .rightAway)
        try b.edit([("second", "two")], at: "Scratch/Second.md", saving: .rightAway)
        let files = TurnFiles(vault: b.vault)
        var turn = try #require(try files.load("t-1"))
        try #require(turn.saves.count == 2 && turn.saves.allSatisfy { $0.written != nil })
        let base = turn.started.timeIntervalSince1970
        turn.saves[0].written = base + 0.125
        turn.saves[1].written = base + 0.25
        try files.save(turn)
        let read = try #require(try files.load("t-1"))
        #expect(read.lastSave(of: [0]) == base + 0.125)
        #expect(read.lastSave(of: [1]) == base + 0.25)
        for i in turn.saves.indices { turn.saves[i].written = nil }
        try files.save(turn)
        let legacy = try #require(try files.load("t-1"))
        #expect(legacy.lastSave(of: [0, 1]) == base)
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "first")
        #expect(try b.text("Scratch/Second.md") == "second")
    }

    @Test func waitingLeavesTheFileAloneAndSurvivesReopening() throws {
        let b = TurnBench()
        try b.put(page)
        let before = try b.bytes()
        let report = try b.edit([("never expires", "lasts for days"), ("cookies", "tokens")])
        #expect(report.added == [0, 1])
        #expect(report.notes == [.init(path: "Scratch/Note.md", outcome: .waiting(version: NoteVersion.of(before)))])
        #expect(try b.bytes() == before)
        #expect(FileManager.default.fileExists(atPath: b.vault.state.appendingPathComponent("turns/t-1.json").path))
        let turn = try #require(try b.ws.agentTurn("t-1"))

        b.ws = Workspace(vault: b.vault)
        #expect(try b.ws.agentTurn("t-1") == turn)
        #expect(b.ws.agentTurns().turns.map(\.id) == ["t-1"])
        #expect(turn.waiting.map(\.why) == ["because", "because"])
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text().contains("lasts for days"))
        #expect(try b.text().contains("about tokens."))
    }

    @Test func dropLeavesTheFileByteIdentical() throws {
        let b = TurnBench()
        try b.put(page)
        let before = try b.bytes()
        try b.edit([("never expires", "x"), ("cookies", "y")])
        try b.run(.drop(turn: "t-1", changes: [0]))
        #expect(try b.ws.agentTurn("t-1")?.waiting.map(\.id) == [1])
        try b.run(.drop(turn: "t-1"))
        #expect(try b.bytes() == before)
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.dropped, .dropped])
        #expect(b.refusal { try b.run(.keep(turn: "t-1", changes: [0])) } == .noSuchChange(0))
        #expect(try b.run(.keep(turn: "t-1")).notes.isEmpty)
        #expect(b.refusal { try b.run(.keep(turn: "t-2")) } == .noSuchTurn)
    }

    @Test func keepOneThenAnotherThenUndoGivesTheExactBytes() throws {
        let b = TurnBench()
        try b.put(page)
        let before = try b.bytes()
        // Same line, and the first puts the second's words in twice.
        try b.edit([("The reset", "Other note, The reset"), ("[[Other note]]", "[[Third note]]"), ("cookies", "")])
        try b.run(.keep(turn: "t-1", changes: [0]))
        #expect(try b.text().contains("Other note, The reset link never expires. See [[Other note]]"))
        try b.run(.keep(turn: "t-1", changes: [1]))
        #expect(try b.text().contains("Other note, The reset link never expires. See [[Third note]]"))
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.kept, .kept, .waiting])
        try b.run(.undo(turn: "t-1"))
        #expect(try b.bytes() == before)
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.undone, .undone, .dropped])
        #expect(try b.ws.agentTurn("t-1")?.canUndo == false)
        #expect(try b.run(.undo(turn: "t-1")).notes.allSatisfy { $0.outcome == .unchanged })
    }

    @Test func undoOneNoteLeavesTheOtherNotesExactlyAsTheyAre() throws {
        let b = TurnBench()
        for (name, word) in [("A", "alpha"), ("B", "bravo"), ("C", "charlie")] {
            try b.put("\(word) body\n", at: "Scratch/\(name).md")
            try b.edit([(word, word.uppercased())], at: "Scratch/\(name).md")
        }
        try b.run(.keep(turn: "t-1"))
        try b.hand("body", "hand body", at: "Scratch/A.md")

        let report = try b.run(.undo(turn: "t-1", paths: ["Scratch/A.md"]))
        #expect(report.notes.map(\.path) == ["Scratch/A.md"])
        #expect(try b.text("Scratch/A.md") == "alpha hand body\n")
        #expect(try b.text("Scratch/B.md") == "BRAVO body\n")
        #expect(try b.text("Scratch/C.md") == "CHARLIE body\n")
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.undone, .kept, .kept])

        // Empty and unknown paths are refused and change nothing.
        #expect(b.refusal { try b.run(.undo(turn: "t-1", paths: [])) } == .nothingChosen)
        #expect(b.refusal { try b.run(.undo(turn: "t-1", paths: ["Scratch/Nope.md"])) } == .noSuchPath)
        #expect(b.refusal { try b.run(.undo(turn: "t-1", paths: ["Scratch/B.md", "Scratch/Nope.md"])) } == .noSuchPath)
        #expect(try b.text("Scratch/B.md") == "BRAVO body\n")

        _ = try b.run(.undo(turn: "t-1", paths: ["Scratch/B.md", "Scratch/C.md"]))
        #expect(try b.text("Scratch/B.md") == "bravo body\n")
        #expect(try b.text("Scratch/C.md") == "charlie body\n")
        #expect(try b.ws.agentTurn("t-1")?.canUndo == false)
    }

    @Test func undoOneNoteDropsOnlyThatNotesWaitingChanges() throws {
        let b = TurnBench()
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.put("bravo\n", at: "Scratch/B.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md", saving: .rightAway)
        try b.edit([("bravo", "BRAVO")], at: "Scratch/B.md")
        _ = try b.run(.undo(turn: "t-1", paths: ["Scratch/B.md"]))
        #expect(try b.text("Scratch/A.md") == "ALPHA\n")
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.kept, .dropped])
    }

    @Test func rightAwaySavesAndUndoes() throws {
        let b = TurnBench()
        try b.put(page)
        let before = try b.bytes()
        let report = try b.edit([("cookies", "tokens")], saving: .rightAway)
        #expect(report.notes.first?.outcome == .saved(version: NoteVersion.of(try b.bytes())))
        try b.edit([("tokens", "sessions")], saving: .rightAway)
        #expect(try b.text().contains("about sessions."))
        try b.run(.undo(turn: "t-1"))
        #expect(try b.bytes() == before)
    }

    @Test func handEditElsewhereSurvivesKeepAndUndo() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("never expires", "lasts for days")])
        try b.hand("cookies", "sessions")
        try b.put("Typed on top.\n\n" + b.text())
        try b.run(.keep(turn: "t-1"))
        try b.hand("# Findings", "# My findings")
        // The same sentence, other words.
        try b.hand("See [[", "Look at [[")
        try b.run(.undo(turn: "t-1"))
        let expected = "Typed on top.\n\n" + page.replacingOccurrences(of: "cookies", with: "sessions")
            .replacingOccurrences(of: "# Findings", with: "# My findings").replacingOccurrences(of: "See [[", with: "Look at [[")
        #expect(try b.text() == expected)
    }

    @Test func overlapOnKeepIsAConflictThePersonSettles() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("never expires", "lasts for days"), ("cookies", "tokens")])
        try b.hand("never expires", "never, ever expires")
        try b.hand("# Findings", "# Mine")
        let before = try b.bytes()
        let conflict = try #require(try b.run(.keep(turn: "t-1")).conflicts.first)
        #expect(try b.bytes() == before)
        #expect(try b.ws.agentTurn("t-1")?.waiting.count == 2)
        #expect(conflict.current == String(decoding: before, as: UTF8.self))
        #expect(conflict.other == page.replacingOccurrences(of: "never expires", with: "lasts for days")
            .replacingOccurrences(of: "cookies", with: "tokens").replacingOccurrences(of: "# Findings", with: "# Mine"))
        for difference in conflict.differences {
            #expect((conflict.current as NSString).substring(with: difference.range) == difference.current)
        }

        // The other change can still be kept by itself.
        try b.run(.keep(turn: "t-1", changes: [1]))
        #expect(try b.text().contains("about tokens."))
        // The old answer no longer fits, so it is asked again.
        #expect(b.refusal { try b.run(.settle(conflict, .other)) } == .noSuchChange(1))
        let fresh = try #require(try b.run(.keep(turn: "t-1")).conflicts.first)
        try b.hand("# Mine", "# Mine again")
        let asked = try #require(try b.run(.settle(fresh, .other)).conflicts.first)
        #expect(try b.text().contains("never, ever expires"))
        try b.run(.settle(asked, .other))
        #expect(try b.text().contains("link lasts for days"))
        #expect(try b.text().contains("# Mine again"))
        // Undo gives back the person's words, not the AI's base.
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == page.replacingOccurrences(of: "never expires", with: "never, ever expires")
            .replacingOccurrences(of: "# Findings", with: "# Mine again"))
    }

    @Test func keepingYourOwnWordsDropsTheChange() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")])
        try b.hand("cookies", "sessions")
        let before = try b.bytes()
        let conflict = try #require(try b.run(.keep(turn: "t-1")).conflicts.first)
        try b.run(.settle(conflict, .current))
        #expect(try b.bytes() == before)
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.dropped])
    }

    @Test func overlapOnUndoChangesNothingUntilSettled() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens"), ("never expires", "lasts for days")], saving: .rightAway)
        try b.hand("tokens", "tokens2")
        let before = try b.bytes()
        let conflict = try #require(try b.run(.undo(turn: "t-1")).conflicts.first)
        #expect(try b.bytes() == before)
        #expect(conflict.other == page)
        #expect(try b.ws.agentTurn("t-1")?.canUndo == true)
        try b.run(.settle(conflict, .current))
        #expect(try b.bytes() == before)
        try b.run(.settle(conflict, .other))
        #expect(try b.text() == page)
        #expect(try b.ws.agentTurn("t-1")?.canUndo == false)
    }

    @Test func puttingBackDeletedWordsAsksOnlyWhenThePlaceIsUnclear() throws {
        let b = TurnBench()
        try b.put("a big cat sat")
        try b.edit([("big ", "")], saving: .rightAway)
        try b.hand("cat", "dog")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "a big dog sat")

        try b.edit([("big ", "")], turn: "t-2", saving: .rightAway)
        try b.put("a red dog sat")
        #expect(try b.run(.undo(turn: "t-2")).conflicts.count == 1)
        #expect(try b.text() == "a red dog sat")
    }

    @Test func undoAcrossSevenNotesKeepsHandEdits() throws {
        let b = TurnBench()
        try b.ws.apply(.createProject(name: "Sample"))
        let paths = (1...5).map { "Scratch/Note \($0).md" } + ["Projects/Sample/context.md", "Projects/Sample/docs/Deep.md"]
        func original(_ path: String) -> String { "---\ntags: [a]\n---\n# \(path)\n\nSome text.\n" }
        for path in paths { try b.put(original(path), at: path) }
        for (i, path) in paths.enumerated() {
            try b.edit([("tags: [a]", "tags: [a, risk]")], at: path, turn: "tagging", saving: i % 2 == 0 ? .hold : .rightAway)
        }
        try b.run(.keep(turn: "tagging"))
        for path in paths { #expect(try b.text(path).contains("[a, risk]")) }
        try b.hand("Some text.", "Some of my text.", at: paths[1])
        try b.hand("Some text.\n", "Some text.\nAnd a line.\n", at: paths[5])

        b.ws = Workspace(vault: b.vault)
        #expect(try b.run(.undo(turn: "tagging")).conflicts.isEmpty)
        for (i, path) in paths.enumerated() {
            var expected = original(path)
            if i == 1 { expected = expected.replacingOccurrences(of: "Some text.", with: "Some of my text.") }
            if i == 5 { expected += "And a line.\n" }
            #expect(try b.text(path) == expected)
        }
    }

    @Test func oneClashingOrMissingNoteDoesNotStopTheOthers() throws {
        let b = TurnBench()
        for name in ["A", "B", "C"] {
            try b.put("one two", at: "Scratch/\(name).md")
            try b.edit([("one", "1")], at: "Scratch/\(name).md", saving: .rightAway)
        }
        try b.put("11 two", at: "Scratch/A.md")
        try FileManager.default.removeItem(at: b.vault.url(forRelativePath: "Scratch/B.md"))
        let report = try b.run(.undo(turn: "t-1"))
        #expect(report.conflicts.map(\.path) == ["Scratch/A.md"])
        #expect(try #require(report.notes.dropFirst().first).outcome == .missing)
        #expect(try b.text("Scratch/A.md") == "11 two")
        #expect(try b.text("Scratch/C.md") == "one two")
    }

    @Test func bytesOutsideTheWordsNeverChange() throws {
        let b = TurnBench()
        // BOM, CRLF and LF mixed, both forms of é, joined emoji, no last newline.
        let text = "\u{FEFF}---\r\nodd :  value \r\n---\r\ncafe\u{301} caf\u{E9} 👩‍👩‍👧 target 👍🏽\nlone\r\n\tlast e\u{301}nd"
        try b.put(text)
        let before = try b.bytes()
        try b.edit([("target", "ta\u{308}rget 🇳🇴"), ("lone", "two\r\nlines")])
        #expect(try b.bytes() == before)
        try b.run(.keep(turn: "t-1"))
        let want = text.replacingOccurrences(of: "target", with: "ta\u{308}rget 🇳🇴").replacingOccurrences(of: "lone", with: "two\r\nlines")
        #expect(try b.bytes() == Data(want.utf8))
        try b.run(.undo(turn: "t-1"))
        #expect(try b.bytes() == before)

        // Never half a character, and never one form of é for the other.
        for part in ["cafe", "👩", "👍", "\r", "last e"] {
            guard case .notFound = b.refusal({ try b.edit([(part, "x")], turn: "t-2") }) else {
                Issue.record("\(part.unicodeScalars.map(\.value)) should not match"); continue
            }
        }
        try b.edit([("caf\u{E9}", "bar")], turn: "t-3", saving: .rightAway)
        #expect(try b.bytes() == Data(text.replacingOccurrences(of: "caf\u{E9}", with: "bar", options: .literal).utf8))
    }

    @Test func aTurnBelongsToOneAIAndOneWaitingChangePerPlace() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")])
        #expect(b.refusal { try b.edit([("never", "x")], agent: "another-ai") } == .turnTaken)
        #expect(b.refusal { try b.edit([("about cookies", "x")]) } == .alreadyWaiting(change: 0, waiting: 0))
        #expect(try b.edit([("never", "x")]).added == [1])
        // Another turn may want the same words; the second keep then asks.
        try b.edit([("cookies", "sessions")], turn: "t-2", agent: "another-ai")
        try b.run(.keep(turn: "t-1"))
        #expect(try b.run(.keep(turn: "t-2")).conflicts.count == 1)
        #expect(try b.text().contains("about tokens."))
    }

    /// A change that is out of date hides none that waits right beside it:
    /// two on the same words would make a record that nobody can read.
    /// Which of the two comes first hangs on their texts, so a few are tried.
    @Test(arguments: ["one", "Larkspur", "Halden", "a", "b", "c", "d", "e"])
    func whatWaitsBesideSomethingOutOfDateCountsToo(first: String) throws {
        let b = TurnBench()
        try b.put("\(first)\ntwo\nthree\nfour\n")
        try b.edit([("two", "2")])
        try b.put("\(first)\nthree\nfour\n")
        try b.edit([("three", "three\nand a half")])
        #expect(b.refusal { try b.edit([("three\n", "")]) } == .alreadyWaiting(change: 0, waiting: 1))
        #expect(try b.ws.agentTurn("t-1")?.waiting.count == 2)
        try b.edit([("four", "4")])
        try b.run(.keep(turn: "t-1", changes: [1, 2]))
        #expect(try b.text() == "\(first)\nthree\nand a half\n4\n")
    }

    /// Gone from its place, but the words stand in another. That is not done,
    /// so the person is asked, and either answer does what it says.
    @Test(arguments: [("one\ntwo\nthree\nfour\n", "one\nthree\ntwo\nfour\n", "one\nthree\nfour\n"), ("one\ntwo\nthree\n", "onetwo\nthree\n", "one\nthree\n")])
    func wordsThatWereOnlyMovedAreNotGone(text: String, moved: String, without: String) throws {
        for takes in [false, true] {
            let b = TurnBench()
            try b.put(text)
            try b.edit([("two\n", "")])
            try b.put(moved)
            let conflict = try #require(try b.run(.keep(turn: "t-1")).conflicts.first)
            #expect(try b.text() == moved && conflict.other == without)
            try b.run(.settle(conflict, takes ? .other : .current))
            #expect(try b.text() == (takes ? without : moved))
        }
        // The AI's own line, moved by the person and then taken back.
        let b = TurnBench(), before = text.replacingOccurrences(of: "two\n", with: "")
        try b.put(before)
        try b.edit([("one\n", "one\ntwo\n")], saving: .rightAway)
        try b.put(moved)
        #expect(b.refusal { try b.run(.unkeep(turn: "t-1", changes: [0])) } == .somethingNew)
        #expect(try b.run(.undo(turn: "t-1")).conflicts.first?.other == without)
        #expect(try b.text() == moved)
    }

    /// Done is done: gone from everywhere, or there as often as the rest of the
    /// note always had it.
    @Test func wordsThatAreGoneAreNotAskedAbout() throws {
        for (text, now) in [("one\ntwo\nthree\n", "one\nthree\n"), ("two\none\ntwo 2\nthree\n", "one\ntwo 2\nthree\n")] {
            let b = TurnBench()
            try b.put(text)
            try b.edit([(text.hasPrefix("two") ? "two\none" : "one\ntwo", "one")])
            try b.put(now)
            #expect(try b.run(.keep(turn: "t-1")).conflicts.isEmpty)
            #expect(try b.text() == now)
        }
    }

    @Test func aDamagedOrHostileRecordIsRefusedAndLeftAlone() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")])
        let file = b.vault.state.appendingPathComponent("turns/t-1.json")
        let good = try String(contentsOf: file, encoding: .utf8)
        for (old, new) in [("\"length\" : 7", "\"length\" : 9223372036854775807"), ("\"length\" : 7", "\"length\" : -1"), ("cookies", "cookie"), ("{", "")] {
            let bad = good.replacingOccurrences(of: old, with: new)
            #expect(bad != good)
            try bad.write(to: file, atomically: true, encoding: .utf8)
            #expect(b.refusal { try b.run(.keep(turn: "t-1")) } == .turnUnreadable)
            #expect(b.refusal { try b.edit([("never", "x")]) } == .turnTaken)
            #expect(try String(contentsOf: file, encoding: .utf8) == bad)
        }
        // A record that points outside the vault finds no note.
        try good.replacingOccurrences(of: "Scratch\\/Note.md", with: "..\\/Note.md").write(to: file, atomically: true, encoding: .utf8)
        #expect(try b.run(.keep(turn: "t-1")).notes == [.init(path: "../Note.md", outcome: .missing, stillWaiting: [0])])
        #expect(try b.text() == page)
    }

    @Test func aFailedWriteLeavesTheTurnWaiting() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")])
        let folder = b.vault.scratch.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        #expect(try b.run(.keep(turn: "t-1")).notes.map(\.outcome) == [.notSaved])
        #expect(try b.ws.agentTurn("t-1")?.waiting.count == 1)
        #expect(b.refusal { try b.edit([("never", "x")], turn: "t-2", saving: .rightAway) } == .couldNotSave)
        #expect(try b.ws.agentTurn("t-2")?.changes.isEmpty == true)
        #expect(try b.text() == page)
    }

    @Test func marksFollowTyping() throws {
        let b = TurnBench()
        try b.put("👍 one two three")
        try b.edit([("one", "1"), ("three", "3")])
        let turns = b.ws.agentTurns().turns
        let typed = "Hi 👍👍 one two threes"
        let marks = Workspace.agentMarks(for: "Scratch/Note.md", in: typed, turns: turns)
        #expect(marks.map(\.isConflicted) == [false, true])
        #expect(marks.map { (typed as NSString).substring(with: $0.range) } == ["one", "threes"])
        #expect(marks.map(\.replacement) == ["1", "3"])
        #expect(marks.map(\.change) == [0, 1])
        #expect(Workspace.agentMarks(for: "Scratch/Other.md", in: typed, turns: turns).isEmpty)
    }

    @Test func twoWorkspacesDoNotLoseEachOthersEdits() async throws {
        let b = TurnBench()
        try b.put((0..<24).map { "word\($0)." }.joined(separator: "\n"))
        let vault = b.vault
        let base = NoteVersion.of(try b.bytes())
        // Real threads, because each blocks while it waits for the others.
        let refused = await withTaskGroup(of: (any Error)?.self) { group in
            for i in 0..<24 {
                group.addTask {
                    let request = AgentEditRequest(
                        path: "Scratch/Note.md", base: base, changes: [.init(find: "word\(i).", replace: "new\(i).")],
                        turn: "t-1", agent: "sample-ai"
                    )
                    return await withCheckedContinuation { done in
                        Thread.detachNewThread {
                            do {
                                _ = try Workspace(vault: vault).apply(.agent(.edit(request, saving: i % 2 == 0 ? .hold : .rightAway)), patience: .seconds(3600))
                                done.resume(returning: nil)
                            } catch { done.resume(returning: error) }
                        }
                    }
                }
            }
            return await group.reduce(into: []) { if let error = $1 { $0.append(error) } }
        }
        #expect(refused.isEmpty, "\(refused)")
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == (0..<24).map { "new\($0)." }.joined(separator: "\n"))
    }
}

@Suite struct TurnsDiffTests {
    @Test func hunksRebuildTheNewTextForAnyPair() {
        var random = SystemRandomNumberGenerator()
        let pieces = ["a", "b", "the", " ", "\n", ".", "é", "\r\n"]
        for _ in 0..<500 {
            let make = { (0..<Int.random(in: 0...30, using: &random)).map { _ in pieces.randomElement() ?? "" }.joined() }
            let old = Array(make().utf8), new = Array(make().utf8)
            var out: [UInt8] = []
            var o = 0, n = 0
            for hunk in ByteDiff.hunks(from: old, to: new) {
                #expect(old[o..<hunk.old.lowerBound] == new[n..<hunk.new.lowerBound] || old[o..<hunk.old.lowerBound].elementsEqual(new[n..<hunk.new.lowerBound]))
                out += old[o..<hunk.old.lowerBound] + new[hunk.new]
                o = hunk.old.upperBound
                n = hunk.new.upperBound
            }
            #expect(out + old[o...] == new)
        }
    }

    /// Whatever the person did, an untouched change moves to the same words,
    /// and the forced version is valid text. The changes keep their order, but
    /// for one whose words were moved: it clashes where they are now.
    @Test func rebasedEditsStillCoverTheirWords() {
        let words = ["one", "two", "red", " ", " ", "\n", "."]
        for seed in UInt64(0)..<4_000 {
            var dice = Dice(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
            var tokens = (0..<30).map { _ in words.randomElement(using: &dice) ?? "" }
            let old = Array(tokens.joined().utf8)
            var offset = 0
            var edits: [ByteEdit] = []
            for (i, token) in tokens.enumerated() {
                if i % 5 == 2 { edits.append(ByteEdit(range: offset..<(offset + token.utf8.count), replacement: [], changes: [i])) }
                offset += token.utf8.count
            }
            for _ in 0..<4 { tokens[Int.random(in: 0..<tokens.count, using: &dice)] = ["", "new", "one two"].randomElement(using: &dice) ?? "" }
            let new = Array(tokens.joined().utf8)
            let moved = TextMerge.rebase(edits, from: old, to: new)
            #expect(moved.flatMap(\.changes).sorted() == edits.flatMap(\.changes), "seed \(seed)")
            let sure = moved.filter { !$0.conflicts }.flatMap(\.changes)
            #expect(sure == sure.sorted(), "seed \(seed)")
            #expect(zip(moved, moved.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound })
            for edit in moved where edit.changes.count == 1 && !edit.conflicts && !edit.range.isEmpty {
                guard let first = edits.first(where: { $0.changes == edit.changes }), edit.replacement.isEmpty else { continue }
                #expect(old[first.range].elementsEqual(new[edit.range]))
            }
            _ = TextMerge.apply(moved, to: new)
        }
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
    }

    /// Processor time of one rewrite of this many lines, the best of three.
    private func cost(lines: Int) -> Double {
        let old = Array((0..<lines).map { "line \($0)\n" }.joined().utf8)
        let new = Array((0..<lines).map { "other \($0 * 7)\n" }.joined().utf8)
        return (0..<3).map { _ in
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = ByteDiff.hunks(from: old, to: new)
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
        }.min() ?? 0
    }

    /// Four times the text may take about four times the work, not sixteen.
    @Test func aBigRewriteStaysQuick() {
        #expect(cost(lines: 20_000) < 10 * cost(lines: 5_000))
    }

    /// Off by default: seconds only mean something on a Mac at rest.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_BENCH"] != nil)) func benchmarkABigRewrite() {
        #expect(cost(lines: 20_000) < 20)
    }
}

@Suite struct TurnsReviewTests {
    @Test(arguments: [Data("PWNED".utf8), Data([0xFF, 0xFE, 0x41]), Data("cookie".utf8), Data("COOKIES".utf8)])
    func anAlteredInverseIsNeverWritten(original: Data) throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")], saving: .rightAway)
        let saved = try b.bytes()
        let good = try String(contentsOf: b.record, encoding: .utf8)
        let bad = good.replacingOccurrences(of: Data("cookies".utf8).base64EncodedString(), with: original.base64EncodedString())
        #expect(bad != good)
        try bad.write(to: b.record, atomically: true, encoding: .utf8)
        #expect(b.refusal { try b.run(.undo(turn: "t-1")) } == .turnUnreadable)
        #expect(try b.bytes() == saved)
    }

    @Test func nothingChosenIsRefusedBeforeAnythingIsWritten() throws {
        let b = TurnBench()
        try b.put(page)
        try b.put("three four", at: "Scratch/B.md")
        try b.edit([("three", "3")], at: "Scratch/B.md", saving: .rightAway)
        try b.edit([("cookies", "tokens")])
        try b.hand("cookies", "sessions")
        var conflict = try #require(try b.run(.keep(turn: "t-1")).conflicts.first)
        let record = try Data(contentsOf: b.record)
        #expect(b.refusal { try b.run(.keep(turn: "t-1", changes: [])) } == .nothingChosen)
        #expect(b.refusal { try b.run(.drop(turn: "t-1", changes: [])) } == .nothingChosen)
        conflict.action = .keep([])
        for choice in [TurnChoice.current, .other] {
            #expect(b.refusal { try b.run(.settle(conflict, choice)) } == .nothingChosen)
        }
        // A real change, but of another note.
        conflict = TurnConflict(
            turn: conflict.turn, path: "Scratch/B.md", action: .keep([1]),
            version: NoteVersion.of(try b.bytes("Scratch/B.md")), current: "3 four", other: "3 four")
        #expect(b.refusal { try b.run(.settle(conflict, .other)) } == .noSuchChange(1))
        #expect(try Data(contentsOf: b.record) == record)
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text("Scratch/B.md") == "three four")
    }

    @Test func undoDropsWaitingChangesOnlyWhereTheNoteIsSettled() throws {
        let b = TurnBench()
        for name in ["A", "B", "C"] {
            try b.put("one two three", at: "Scratch/\(name).md")
            if name != "B" { try b.edit([("one", "1")], at: "Scratch/\(name).md", saving: .rightAway) }
            try b.edit([("three", "3")], at: "Scratch/\(name).md")
        }
        // A: 0 kept, 1 waits. B: 2 waits. C: 3 kept, 4 waits.
        try b.hand("1", "11", at: "Scratch/A.md")
        let report = try b.run(.undo(turn: "t-1"))
        let conflict = try #require(report.conflicts.first)
        #expect(report.notes.map(\.path) == ["Scratch/A.md", "Scratch/B.md", "Scratch/C.md"])
        #expect(report.notes.map(\.dropped) == [[], [2], [4]])
        #expect(report.notes.map(\.stillWaiting) == [[1], [], []])
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.kept, .waiting, .dropped, .undone, .dropped])

        let settled = try b.run(.settle(conflict, .other))
        #expect(settled.notes.map(\.dropped) == [[1]])
        #expect(try b.text("Scratch/A.md") == "one two three")
        #expect(try b.ws.agentTurn("t-1")?.waiting.isEmpty == true)
    }

    @Test func aMissingNoteKeepsItsWaitingChanges() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")])
        let away = b.vault.root.appendingPathComponent("away.md")
        try FileManager.default.moveItem(at: b.vault.url(forRelativePath: "Scratch/Note.md"), to: away)
        #expect(try b.run(.undo(turn: "t-1")).notes == [.init(path: "Scratch/Note.md", outcome: .missing, stillWaiting: [0])])
    }

    @Test func anAICanOnlyUndoItsOwnTurn() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")], saving: .rightAway)
        let saved = try b.bytes()
        for (turn, agent) in [("t-1", "another-ai"), ("t-9", "sample-ai"), ("T-1", "sample-ai")] {
            #expect(b.refusal { try b.ask(.undo(turn: turn, agent: agent)) } == .noSuchTurn)
        }
        #expect(try b.bytes() == saved)
        try b.hand("tokens", "my own words")
        #expect(try b.ask(.undo(turn: "t-1", agent: "sample-ai")).notes == [.init(path: "Scratch/Note.md", outcome: .needsPerson)])
        try b.hand("my own words", "tokens")
        let version = NoteVersion.of(Data(page.utf8))
        #expect(try b.ask(.undo(turn: "t-1", agent: "sample-ai")).notes == [.init(path: "Scratch/Note.md", outcome: .saved(version: version))])
        #expect(try b.text() == page)
        try Data("{".utf8).write(to: b.record)
        #expect(b.refusal { try b.ask(.undo(turn: "t-1", agent: "sample-ai")) } == .noSuchTurn)
    }

    @Test func aNoteMadePrivateLaterIsMissingForTheAIOnly() throws {
        let b = TurnBench()
        try b.put("one two three four", at: "Scratch/Secret.md")
        try b.put("one two three four", at: "Scratch/Gone.md")
        for path in ["Scratch/Secret.md", "Scratch/Gone.md"] {
            try b.edit([("one", "1")], at: path, saving: .rightAway)
            try b.edit([("two", "2"), ("three", "3")], at: path)
        }
        try b.hand("four", "four #private", at: "Scratch/Secret.md")
        try FileManager.default.removeItem(at: b.vault.url(forRelativePath: "Scratch/Gone.md"))

        let undone = try b.ask(.undo(turn: "t-1", agent: "sample-ai"))
        #expect(undone.notes.map(\.outcome) == [.missing, .missing])
        for path in ["Scratch/Secret.md", "Scratch/Gone.md"] {
            #expect(b.refusal { try b.edit([("two", "x")], at: path) } == .noSuchNote)
        }
        #expect(try b.text("Scratch/Secret.md") == "1 two three four #private")

        try b.run(.keep(turn: "t-1", changes: [1]))
        #expect(try b.text("Scratch/Secret.md") == "1 2 three four #private")
        try b.run(.drop(turn: "t-1", changes: [2]))
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text("Scratch/Secret.md") == "one two three four #private")
    }

    @Test func aSaveThatNeverReachedTheNoteWaitsAgain() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("never expires", "lasts for days"), ("cookies", "tokens")])
        try b.run(.keep(turn: "t-1", changes: [0]))
        let first = try b.bytes()
        try b.run(.keep(turn: "t-1", changes: [1]))
        let both = try b.bytes()
        // The record landed and the note didn't.
        try first.write(to: b.vault.url(forRelativePath: "Scratch/Note.md"))
        b.ws = Workspace(vault: b.vault)
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.kept, .waiting])
        #expect(b.ws.agentTurns().turns.first?.changes.map(\.state) == [.kept, .waiting])
        try b.run(.keep(turn: "t-1"))
        #expect(try b.bytes() == both)
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == page)
    }

    /// The same on disk, but another program is saving right now: the record is
    /// there, the note a moment later. The list waits for that.
    @Test func aSaveUnderWayIsNotListedAsWaiting() throws {
        let b = TurnBench()
        try b.put(page)
        let before = try b.bytes()
        try b.edit([("cookies", "tokens")], saving: .rightAway)
        let after = try b.bytes(), ws = b.ws, isRead = DispatchSemaphore(value: 0)
        let states = Mutex<[AgentChange.State]>([])
        try TurnFiles(vault: b.vault).locked {
            try before.write(to: b.vault.url(forRelativePath: "Scratch/Note.md"))
            Thread.detachNewThread {
                let now = ws.agentTurns().turns.first?.changes.map(\.state) ?? []
                states.withLock { $0 = now }
                isRead.signal()
            }
            // Time enough for one that doesn't wait.
            _ = isRead.wait(timeout: .now() + 0.5)
            try after.write(to: b.vault.url(forRelativePath: "Scratch/Note.md"))
        }
        if states.withLock({ $0.isEmpty }) { isRead.wait() }
        #expect(states.withLock { $0 } == [.kept])
    }

    /// Three saves put back by hand look cut short for good. A program that
    /// never lets go of the lock is waited for once, not once for each.
    @Test func theListWaitsOnceForAnotherProgram() throws {
        let b = TurnBench()
        for n in 1...3 {
            let path = "Scratch/Note \(n).md"
            try b.put(page, at: path)
            try b.edit([("cookies", "tokens")], at: path, turn: "t-\(n)", saving: .rightAway)
            try b.put(page, at: path)
        }
        #expect(b.ws.agentTurns().turns.map { $0.changes.map(\.state) } == [[.waiting], [.waiting], [.waiting]])
        try TurnFiles(vault: b.vault).locked {
            let start = ContinuousClock.now
            #expect(b.ws.agentTurns(patience: .seconds(5)).turns.count == 3)
            #expect(ContinuousClock.now - start < .seconds(14))
        }
    }

    @Test func damagedRecordsAreListedByID() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")])
        try b.edit([("never", "x")], turn: "t-2")
        try Data("{\"truncated".utf8).write(to: b.record)
        #expect(b.ws.agentTurns().turns.map(\.id) == ["t-2"])
        #expect(b.ws.agentTurns().damaged == ["t-1"])
    }

    @Test func listingDoesNotProveButActingDoes() throws {
        let b = TurnBench()
        try b.put(page)
        try b.edit([("cookies", "tokens")])
        // A text that no longer matches its hash, with every offset still right.
        let good = try String(contentsOf: b.record, encoding: .utf8)
        let old = Data(page.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "\\/")
        let new = Data(page.replacingOccurrences(of: "sample", with: "simple").utf8).base64EncodedString().replacingOccurrences(of: "/", with: "\\/")
        #expect(good.contains(old))
        try good.replacingOccurrences(of: old, with: new).write(to: b.record, atomically: true, encoding: .utf8)
        #expect(b.ws.agentTurns().turns.count == 1)
        #expect(b.refusal { try b.run(.keep(turn: "t-1")) } == .turnUnreadable)
        #expect(try b.text() == page)
    }

    @Test func aReadOnlyNoteIsLeftAlone() throws {
        let b = TurnBench()
        try b.put(page)
        try b.lock()
        #expect(b.refusal { try b.edit([("cookies", "tokens")], saving: .rightAway) } == .readOnly)
        try b.edit([("cookies", "tokens")])
        #expect(try b.run(.keep(turn: "t-1")).notes == [.init(path: "Scratch/Note.md", outcome: .readOnly, stillWaiting: [0])])
        #expect(try b.text() == page)
        try b.lock("Scratch/Note.md", false)
        try b.run(.keep(turn: "t-1"))
        let saved = try b.bytes()
        try b.lock()
        #expect(try b.run(.undo(turn: "t-1")).notes.map(\.outcome) == [.readOnly])
        #expect(try b.bytes() == saved)
        #expect(try b.ws.agentTurn("t-1")?.canUndo == true)
    }

    @Test func aHeldLockEndsInBusy() throws {
        let b = TurnBench()
        var files = TurnFiles(vault: b.vault)
        #expect(files.patience == .seconds(5))
        files.patience = .milliseconds(30)
        try files.locked {
            #expect(b.refusal { try files.locked {} } == .busy)
        }
        try files.locked {}
    }
}

// MARK: - What was on screen, and what an AI says

@Suite struct TurnsOnScreenTests {
    // A case-only rename: the conflict carries the turn's own path, so it
    // can still be answered.
    @Test func conflictAfterCaseOnlyRenameCarriesTheTurnsPath() throws {
        let b = TurnBench()
        try b.put("The reset link never expires. It also works on phones.\n")
        try b.edit([("never expires", "lasts for days")])
        let folder = b.vault.url(forRelativePath: "Scratch")
        try FileManager.default.moveItem(
            at: folder.appendingPathComponent("Note.md"),
            to: folder.appendingPathComponent("renamed.md")
        )
        try FileManager.default.moveItem(
            at: folder.appendingPathComponent("renamed.md"),
            to: folder.appendingPathComponent("NOTE.md")
        )
        try b.hand("never expires", "works for days", at: "Scratch/NOTE.md")
        let report = try b.run(.keep(turn: "t-1", changes: [0]))
        guard case .conflict(let conflict) = report.notes.first?.outcome else {
            Issue.record("expected a conflict, got \(String(describing: report.notes.first?.outcome))")
            return
        }
        #expect(conflict.path == "Scratch/Note.md")
        let settled = try b.run(.settle(conflict, .current))
        #expect(settled.notes.first?.outcome == .unchanged)
        #expect(try b.text("Scratch/NOTE.md") == "The reset link works for days. It also works on phones.\n")
        #expect(try b.ws.agentTurn("t-1")?.waiting.isEmpty == true)
    }

    // `did`: cleaned, one line, 120 scalars; older records still read.
    @Test func didIsCleanedAndOlderRecordsStillRead() throws {
        let b = TurnBench()
        try b.put("alpha bravo\n")
        let messy = "  Tagged\tthe\nsample\u{202E} notes.  " + String(repeating: "extra ", count: 60)
        _ = try b.ask(.edit(AgentEditRequest(
            path: "Scratch/Note.md", base: NoteVersion.of(try b.bytes()),
            changes: [AgentReplacement(find: "alpha", replace: "ALPHA", why: "x")],
            turn: "t-1", agent: "sample-ai", asked: "tidy it", did: messy
        ), saving: .hold))
        let turn = try #require(try b.ws.agentTurn("t-1"))
        #expect(turn.did != nil)
        #expect(!turn.did!.contains("\n"))
        #expect(!turn.did!.contains("\u{202E}"))
        #expect(turn.did!.unicodeScalars.count <= 120)

        // An older record, with no `did` key at all, still reads.
        let record = b.record
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        object.removeValue(forKey: "did")
        try JSONSerialization.data(withJSONObject: object).write(to: record)
        let older = try #require(try b.ws.agentTurn("t-1"))
        #expect(older.did == nil)
        #expect(older.asked == "tidy it")
    }

    /// Anything the person did not see in a note a command touches stops it,
    /// whatever the command; news in another note of the turn does not.
    @Test func aCommandDoesNothingWhenItsNoteHoldsSomethingUnseen() throws {
        let b = TurnBench()
        try b.put("alpha bravo charlie\n", at: "Scratch/A.md")
        try b.put("alpha bravo charlie\n", at: "Scratch/B.md")
        try b.edit([("alpha", "A1")], at: "Scratch/A.md", saving: .rightAway)
        try b.edit([("bravo", "B1")], at: "Scratch/A.md")
        let seen: [Int: AgentChange.State] = [0: .kept, 1: .waiting]
        try b.edit([("charlie", "C1")], at: "Scratch/A.md")
        let before = try b.bytes("Scratch/A.md"), record = try Data(contentsOf: b.record)
        let commands: [TurnCommand] = [
            .keep(turn: "t-1", changes: [1]), .drop(turn: "t-1", changes: [1]), .undo(turn: "t-1", paths: ["Scratch/A.md"]),
            .keep(turn: "t-1"), .drop(turn: "t-1"), .undo(turn: "t-1"),
        ]
        for command in commands {
            #expect(b.refusal { try b.run(command, seen: seen) } == .somethingNew, "\(command)")
        }
        // The same ids in another state are news too.
        #expect(b.refusal { try b.run(.undo(turn: "t-1"), seen: [0: .kept, 1: .waiting, 2: .kept]) } == .somethingNew)
        #expect(try b.bytes("Scratch/A.md") == before)
        #expect(try Data(contentsOf: b.record) == record)

        try b.edit([("alpha", "A1")], at: "Scratch/B.md", saving: .rightAway)
        let all: [Int: AgentChange.State] = [0: .kept, 1: .waiting, 2: .waiting]
        try b.run(.undo(turn: "t-1", paths: ["Scratch/A.md"]), seen: all)
        #expect(try b.text("Scratch/A.md") == "alpha bravo charlie\n")
        #expect(try b.text("Scratch/B.md") == "A1 bravo charlie\n")
    }

    /// Either answer to a conflict can drop waiting changes, so it is checked too.
    @Test func anAnswerToAConflictIsCheckedAgainstWhatWasSeen() throws {
        let b = TurnBench()
        try b.put("alpha bravo\n")
        try b.edit([("alpha", "ALPHA")], saving: .rightAway)
        try b.hand("ALPHA", "ALPINE")
        let conflict = try #require(try b.run(.undo(turn: "t-1")).conflicts.first)
        try b.edit([("bravo", "BRAVO")])
        for choice in [TurnChoice.current, .other] {
            #expect(b.refusal { try b.run(.settle(conflict, choice), seen: [0: .kept]) } == .somethingNew)
        }
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.kept, .waiting])
        #expect(try b.text() == "ALPINE bravo\n")
    }

    @Test func theFirstThingAnAISaysAboutATurnStays() throws {
        let b = TurnBench()
        try b.put("alpha bravo charlie\n")
        for (find, did) in [("alpha", nil), ("bravo", "Fixed two words"), ("charlie", "Undone by you")] {
            try b.ask(.edit(AgentEditRequest(
                path: "Scratch/Note.md", base: NoteVersion.of(try b.bytes()),
                changes: [AgentReplacement(find: find, replace: find.uppercased())], turn: "t-1", agent: "sample-ai", did: did
            ), saving: .hold))
        }
        #expect(try b.ws.agentTurn("t-1")?.did == "Fixed two words")
    }

    @Test func aTurnThatOnlyAddsTagsIsKnown() throws {
        func onlyTags(_ changes: [(String, String)]) throws -> Bool? {
            let b = TurnBench()
            try b.put("Sample line one\n# Heading #old\n")
            try b.edit(changes)
            return try b.ws.agentTurn("t-1")?.onlyAddsTags
        }
        #expect(try onlyTags([("line one", "line one #vpn"), ("#old", "#old #new/part")]) == true)
        #expect(try onlyTags([("#old", "#new")]) == false)
        #expect(try onlyTags([("#old", "")]) == false)
        #expect(try onlyTags([("line one", "line two #vpn")]) == false)
        #expect(try onlyTags([("Sample", "# Sample")]) == false)
        #expect(try onlyTags([("line one", "line one #12")]) == false)
    }

    @Test func sightOfANote() throws {
        let b = TurnBench()
        try b.put("open\n", at: "Scratch/A.md")
        try b.put("mine #private\n", at: "Scratch/B.md")
        #expect(b.ws.noteSight("Scratch/A.md") == .open)
        #expect(b.ws.noteSight("Scratch/B.md") == .hidden)
        #expect(b.ws.noteSight("Scratch/C.md") == .gone)
        #expect(b.ws.noteSight("../outside.md") == .gone)
    }
}

@Suite struct TurnsCleanTextTests {
    @Test func oneLineFromAnAIHidesNothingAndEndsInTime() {
        #expect(CleanText.line("fine\nKept. 7 notes\u{202E} saved.\u{7}\tx\u{E0041}", limit: 100) == "fine Kept. 7 notes saved. x")
        #expect(CleanText.line(String(repeating: "word ", count: 100), limit: 50).unicodeScalars.count <= 50)
        let tower = "a" + String(repeating: "\u{301}", count: 100_000)
        #expect(CleanText.line(tower, limit: 64).unicodeScalars.count == 9)
        #expect(CleanText.visible(tower).unicodeScalars.count < 40)
        #expect(CleanText.visible(tower).hasSuffix("[99992 × extra accent]"))
    }

    /// Joiners that belong to the writing stay; the same ones elsewhere are named.
    @Test(arguments: ["hi 👨‍👩‍👧 there", "❤️‍🔥", "می\u{200C}خواهم", "क्\u{200D}ष", "ക്\u{200D}ക", "naïve café", "नमस्ते"])
    func writingStaysWhole(text: String) {
        #expect(CleanText.visible(text).unicodeScalars.elementsEqual(text.unicodeScalars))
        #expect(CleanText.line(text, limit: 100).unicodeScalars.elementsEqual(text.unicodeScalars))
    }

    @Test func whatCannotBeSeenIsNamed() {
        #expect(CleanText.visible("one\r\ntwo\tthree") == "one↵two→three")
        #expect(CleanText.visible("pay \u{202E}bob") == "pay [direction mark]bob")
        #expect(CleanText.visible("a\u{200D}b\u{200B}\u{200B}") == "a[zero-width joiner]b[2 × zero-width space]")
    }

    @Test func twoThatLookTheSameShowWhatDiffers() {
        func pair(_ a: String, _ b: String) -> [String] { let p = CleanText.visiblePair(a, b); return [p.a, p.b, "\(p.looksSame)"] }
        #expect(pair("a b", "a  b") == ["a·b", "a··b", "true"])
        #expect(pair("a b", "a\u{A0}b") == ["a·b", "a[non-breaking space]b", "true"])
        #expect(pair("می\u{200C}خ", "میخ") == ["می[zero-width non-joiner]خ", "میخ", "true"])
        #expect(pair("one two", "one\ntwo") == ["one two", "one↵two", "false"])
        #expect(pair("e\u{301}", "\u{E9}")[2] == "true")
        #expect(pair("cat", "dog") == ["cat", "dog", "false"])
    }

    @Test func aCutKeepsWholeCharacters() {
        #expect(CleanText.cut("ab👨‍👩‍👧", limit: 4).text == "ab")
        #expect(CleanText.cut("abcd", limit: 4) == ("abcd", false))
    }
}

/// Words next to a password, and a turn taken back by an AI that may only
/// suggest.
@Suite struct TurnsForAnAITests {
    private let secret = "Zebra-41x-Lamp"

    @Test func aPasswordIsNeverFoundOrUncovered() throws {
        let b = TurnBench(), page = "Shop\nPassword: \(secret)\nZebra\n"
        try b.put(page)
        guard case .notFound(change: 0, nearest: let nearest) = b.refusal({ try b.edit([("Password: Z", "x")]) }) else { Issue.record("Expected notFound"); return }
        #expect(nearest?.contains("41x") != true)
        #expect(b.refusal { try b.edit([("Password", "Animal")]) } == .wouldShowSecret)
        #expect(b.refusal { try b.edit([("Shop", "#"), ("Password: ", "Animals ")], saving: .rightAway) } == .wouldShowSecret)
        #expect(try b.text() == page)
        try b.edit([("Zebra", "Horse"), ("Shop", "A much longer shop")], saving: .rightAway)
        #expect(try b.text() == "A much longer shop\nPassword: \(secret)\nHorse\n")
        try b.ask(.undo(turn: "t-1", agent: "sample-ai"))
        #expect(try b.text() == page)
    }

    /// What an AI wrote itself it can take back, password and all.
    @Test func itsOwnPasswordGoesWithTheTurn() throws {
        let b = TurnBench()
        try b.put("Shop\nLogin\n")
        try b.edit([("Login", "Login\nPassword: \(secret)")], saving: .rightAway)
        #expect(try b.ask(.undo(turn: "t-1", agent: "sample-ai")).notes.map(\.outcome) == [.saved(version: NoteVersion.of(Data("Shop\nLogin\n".utf8)))])
        #expect(try b.text() == "Shop\nLogin\n")
    }

    @Test func withdrawTouchesNoNote() throws {
        let b = TurnBench(), both = "Scratch/Both.md"
        for path in ["Scratch/Note.md", both, "Scratch/Saved.md"] { try b.put("one two", at: path) }
        try b.edit([("one", "1")])
        try b.edit([("one", "1")], at: both, saving: .rightAway)
        try b.edit([("two", "2")], at: both)
        try b.edit([("one", "1")], at: "Scratch/Saved.md", saving: .rightAway)
        #expect(b.refusal { try b.ask(.withdraw(turn: "t-1", agent: "other")) } == .noSuchTurn)
        #expect(b.refusal { try b.ask(.withdraw(turn: "../t", agent: "sample-ai")) } == .badTurnID)
        let reply = try b.ask(.withdraw(turn: "t-1", agent: "sample-ai"))
        #expect(reply.notes == [.init(path: "Scratch/Note.md", outcome: .unchanged), .init(path: both, outcome: .staysSaved), .init(path: "Scratch/Saved.md", outcome: .staysSaved)])
        #expect(try b.text() == "one two" && b.text(both) == "1 two")
        #expect(try b.ws.agentTurn("t-1")?.waiting.isEmpty == true)
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text(both) == "one two")
    }

    @Test func aCompanionIsMissingForAnAI() throws {
        let b = TurnBench(), text = "---\nleave_out: [p1]\n---\none two\n"
        try b.put(text)
        #expect(b.refusal { try b.edit([("one", "1")]) } == .noSuchNote)
        #expect(try b.text() == text)
    }
}
