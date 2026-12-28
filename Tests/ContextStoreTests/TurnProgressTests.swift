import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Whether an AI is still at a turn, and the person's Stop. Temp vaults,
/// made-up notes.
struct TurnProgressTests {
    private func ask(_ b: TurnBench, _ find: String, more: Bool? = true, saving: AgentEditSaving = .hold) throws {
        try b.ask(.edit(AgentEditRequest(
            path: "Scratch/Note.md", base: NoteVersion.of(try b.bytes()), changes: [.init(find: find, replace: find.uppercased())],
            turn: "t-1", agent: "sample-ai", more: more
        ), saving: saving))
    }

    private func turn(_ b: TurnBench) throws -> AgentTurn { try #require(try b.ws.agentTurn("t-1")) }

    @Test func openOnlyWhileTheAISaysSo() throws {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        try ask(b, "alpha")
        #expect(try turn(b).isWriting(at: Date()))
        try ask(b, "beta", more: nil)
        #expect(try !turn(b).isWriting(at: Date()) && turn(b).progress?.ending == .finished)
        try ask(b, "gamma")
        #expect(try turn(b).isWriting(at: Date()))
    }

    /// An AI that died never says it is done.
    @Test func anOpenTurnGoesQuietByItself() throws {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        try ask(b, "alpha")
        let turn = try turn(b), last = try #require(turn.progress?.lastEdit)
        #expect(turn.quietAt == last.addingTimeInterval(TurnProgress.quiet))
        #expect(turn.isWriting(at: last) && turn.isWriting(at: last.addingTimeInterval(TurnProgress.quiet - 1)))
        #expect(!turn.isWriting(at: last.addingTimeInterval(TurnProgress.quiet)))
        #expect(!turn.isWriting(at: last.addingTimeInterval(86_400)))
        // The clock was put back a day: not for a day either.
        #expect(!turn.isWriting(at: last.addingTimeInterval(-86_400)))
    }

    /// A record as the app wrote it before there was a state.
    @Test func anOldRecordStillOpens() throws {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        try b.edit([("alpha", "ALPHA")], saving: .rightAway)
        try b.edit([("beta", "BETA")])
        var fields = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: b.record)) as? [String: Any])
        #expect(fields.removeValue(forKey: "progress") != nil)
        try JSONSerialization.data(withJSONObject: fields).write(to: b.record)
        b.ws = Workspace(vault: b.vault)
        #expect(b.ws.agentTurns().damaged.isEmpty)
        let old = try turn(b)
        #expect(old.progress == nil && !old.isWriting(at: Date()) && !old.isStopped && old.waiting.count == 1)
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "ALPHA BETA gamma\n")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "alpha beta gamma\n")
        // It can be stopped like any other.
        try b.run(.stop(turn: "t-1"))
        #expect(b.refusal { try b.edit([("gamma", "G")]) } == .stopped)
    }

    @Test func stopRefusesFurtherEditsAndTouchesNothing() throws {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        try ask(b, "alpha", saving: .rightAway)
        try ask(b, "beta")
        // Also when something came in that was not on screen.
        let report = try b.run(.stop(turn: "t-1"), seen: [:])
        #expect(report.notes.isEmpty)
        let stopped = try turn(b)
        #expect(stopped.isStopped && !stopped.isWriting(at: Date()))
        #expect(stopped.changes.map(\.state) == [.kept, .waiting])
        #expect(try b.text() == "ALPHA beta gamma\n")
        for saving in [AgentEditSaving.hold, .rightAway] {
            #expect(b.refusal { try ask(b, "gamma", saving: saving) } == .stopped)
        }
        #expect(try b.text() == "ALPHA beta gamma\n")
        #expect(try turn(b) == stopped)
        // A second press, and what the person still decides.
        try b.run(.stop(turn: "t-1"))
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "ALPHA BETA gamma\n")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "alpha beta gamma\n")
        #expect(try turn(b).isStopped)
        // Other work of the same AI is not this turn.
        #expect(try b.edit([("gamma", "G")], turn: "t-2").added == [0])
        #expect(b.refusal { try b.run(.stop(turn: "t-9")) } == .noSuchTurn)
    }

    /// An edit that could not be saved says nothing about the turn.
    @Test func aRefusedEditLeavesTheStateAlone() throws {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        try ask(b, "alpha")
        let before = try turn(b)
        #expect(b.refusal { try ask(b, "delta", more: nil) } != nil)
        try b.lock()
        #expect(b.refusal { try ask(b, "beta", more: nil, saving: .rightAway) } == .readOnly)
        try b.lock("Scratch/Note.md", false)
        #expect(try turn(b) == before)
    }

    // MARK: - ⌘Z after Keep

    /// Only that keep is taken back, and what it kept waits again.
    @Test func aKeepIsTakenBack() throws {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        for word in ["alpha", "beta", "gamma"] { try ask(b, word) }
        try b.run(.keep(turn: "t-1", changes: [0]))
        try b.run(.keep(turn: "t-1", changes: [1]))
        #expect(try b.text() == "ALPHA BETA gamma\n")
        try b.hand("gamma\n", "gamma, mine\n")
        try b.run(.unkeep(turn: "t-1", changes: [0]))
        #expect(try b.text() == "alpha BETA gamma, mine\n")
        #expect(try turn(b).changes.map(\.state) == [.waiting, .kept, .waiting])
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "ALPHA BETA GAMMA, mine\n")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "alpha beta gamma, mine\n")
    }

    /// The person's words stay, and so does what was kept along with others.
    @Test func aKeepIsNotTakenBackOverNewerWords() throws {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        for word in ["alpha", "beta"] { try ask(b, word) }
        try b.run(.keep(turn: "t-1"))
        #expect(b.refusal { try b.run(.unkeep(turn: "t-1", changes: [0])) } == .somethingNew)
        #expect(b.refusal { try b.run(.unkeep(turn: "t-1", changes: [])) } == .nothingChosen)
        try b.hand("ALPHA", "ALPHABET")
        let before = try b.text()
        #expect(b.refusal { try b.run(.unkeep(turn: "t-1", changes: [0, 1])) } == .somethingNew)
        #expect(try b.text() == before && turn(b).changes.map(\.state) == [.kept, .kept])
    }

    /// Three changes from the same text, the first two kept one by one.
    private func keptTwice() throws -> TurnBench {
        let b = TurnBench()
        try b.put("alpha beta gamma\n")
        for word in ["alpha", "beta", "gamma"] { try ask(b, word) }
        try b.run(.keep(turn: "t-1", changes: [0]))
        try b.run(.keep(turn: "t-1", changes: [1]))
        return b
    }

    @Test func theNewestOfTwoKeepsIsTakenBack() throws {
        let b = try keptTwice()
        try b.run(.unkeep(turn: "t-1", changes: [1]))
        b.ws = Workspace(vault: b.vault)
        #expect(b.ws.agentTurns().damaged.isEmpty)
        #expect(try turn(b).changes.map(\.state) == [.kept, .waiting, .waiting])
        try b.run(.unkeep(turn: "t-1", changes: [0]))
        #expect(try b.text() == "alpha beta gamma\n")
        #expect(try turn(b).changes.map(\.state) == [.waiting, .waiting, .waiting])
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "ALPHA BETA GAMMA\n")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "alpha beta gamma\n")
    }

    /// ⌘Z put the old text back, and then something else changes the record.
    @Test(arguments: ["stop", "drop", "edit", "unkeep"]) func theRecordHoldsWhenTheOldTextIsBack(next: String) throws {
        let b = try keptTwice()
        try b.put("ALPHA beta gamma\n")
        switch next {
        case "stop": try b.run(.stop(turn: "t-1"))
        case "drop": try b.run(.drop(turn: "t-1", changes: [2]))
        case "edit": try b.edit([("\n", "!\n")])
        default:
            // Then it is written down, and holds when more is typed.
            try b.run(.unkeep(turn: "t-1", changes: [1]))
            try b.hand("gamma", "gamma, mine")
        }
        #expect(b.ws.agentTurns().damaged.isEmpty)
        #expect(try turn(b).changes.prefix(2).map(\.state) == [.kept, .waiting])
        // The one before it too.
        try b.hand("ALPHA", "alpha")
        if next != "unkeep" { #expect(try turn(b).changes.prefix(2).map(\.state) == [.waiting, .waiting]) }
        try b.hand("alpha", "ALPHA")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == (next == "unkeep" ? "alpha beta gamma, mine\n" : "alpha beta gamma\n"))
    }

    /// As records were written before: without the text the first change was in.
    @Test func aRecordWithoutAnOldPlaceStillOpens() throws {
        let b = try keptTwice(), first = NoteVersion.fullHash(Data("alpha beta gamma\n".utf8))
        func strip() throws {
            var fields = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: b.record)) as? [String: Any])
            var texts = try #require(fields["texts"] as? [String: Any])
            #expect(texts.removeValue(forKey: first) != nil)
            fields["texts"] = texts
            try JSONSerialization.data(withJSONObject: fields).write(to: b.record)
        }
        try strip()
        try b.run(.unkeep(turn: "t-1", changes: [1]))
        #expect(b.ws.agentTurns().damaged.isEmpty)
        // Its place is not known, so it can't wait there again.
        try b.put("alpha beta gamma\n")
        #expect(try turn(b).changes.map(\.state) == [.undone, .waiting, .waiting])
        try b.run(.stop(turn: "t-1"))
        #expect(try turn(b).changes.map(\.state) == [.undone, .waiting, .waiting])
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "alpha BETA GAMMA\n")
    }

    /// Another change waits on those words by now.
    @Test func aPlaceTakenByAnotherIsNotUsedTwice() throws {
        let b = try keptTwice()
        try b.put("alpha beta gamma\n")
        try b.edit([("alpha beta", "one")])
        try b.put("ALPHA beta gamma\n")
        try b.run(.stop(turn: "t-1"))
        try b.put("alpha beta gamma\n")
        try b.run(.stop(turn: "t-1"))
        #expect(b.ws.agentTurns().damaged.isEmpty)
        #expect(try turn(b).changes.map(\.state) == [.undone, .waiting, .waiting, .waiting])
    }
}
