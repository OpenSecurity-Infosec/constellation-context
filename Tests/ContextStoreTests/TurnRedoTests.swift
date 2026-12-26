import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// `redo`: putting back what `undo` took out. Temp vaults, made-up notes.
struct TurnRedoTests {
    private func saved(_ b: TurnBench) throws {
        try b.put("alpha beta gamma\n")
        try b.edit([("alpha", "ALPHA")], saving: .rightAway)
    }

    @Test func redoPutsTheNoteBackAsItWasBeforeTheUndo() throws {
        let b = TurnBench(); try saved(b)
        let before = try b.text()
        _ = try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "alpha beta gamma\n")
        let report = try b.run(.redo(turn: "t-1", paths: ["Scratch/Note.md"]))
        #expect(report.notes.map { if case .saved = $0.outcome { true } else { false } } == [true])
        #expect(try b.text() == before)
        // The turn can be undone again, and the record still proves itself.
        _ = try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == "alpha beta gamma\n")
    }

    @Test func redoLeavesANoteAloneThatChangedSinceTheUndo() throws {
        let b = TurnBench(); try saved(b)
        _ = try b.run(.undo(turn: "t-1"))
        try b.hand("gamma", "gamma and mine")
        let report = try b.run(.redo(turn: "t-1", paths: ["Scratch/Note.md"]))
        #expect(report.notes.map(\.outcome) == [.unchanged])
        #expect(try b.text() == "alpha beta gamma and mine\n")
    }

    @Test func redoWithNothingToPutBackSaysSo() throws {
        let b = TurnBench(); try saved(b)
        let report = try b.run(.redo(turn: "t-1", paths: ["Scratch/Note.md"]))
        #expect(report.notes.map(\.outcome) == [.unchanged])
        #expect(try b.text() == "ALPHA beta gamma\n")
        #expect(b.refusal { try b.run(.redo(turn: "t-1", paths: [])) } == .nothingChosen)
        #expect(b.refusal { try b.run(.redo(turn: "t-1", paths: ["Scratch/Other.md"])) } == .noSuchPath)
    }

    @Test func redoSurvivesALaterRereadOfTheRecord() throws {
        let b = TurnBench(); try saved(b)
        _ = try b.run(.undo(turn: "t-1"))
        // A new Workspace reads the record from disk, as a new launch does.
        b.ws = Workspace(vault: b.vault)
        _ = try b.run(.redo(turn: "t-1"))
        #expect(try b.text() == "ALPHA beta gamma\n")
    }
}
