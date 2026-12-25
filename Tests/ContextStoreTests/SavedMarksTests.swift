@testable import ContextStore
import Foundation
import Testing

/// Where the page finds what an AI has just saved.
@Suite struct SavedMarksTests {
    let bench = TurnBench()

    private func found(_ changes: Set<Int>, in text: String) throws -> [String] {
        let turn = try #require(try bench.ws.agentTurn("t-1"))
        return Workspace.savedMarks(of: changes, for: "Scratch/Note.md", in: text, turn: turn).map { (text as NSString).substring(with: $0) }
    }

    @Test func overSeveralSavesAndTheTypingSince() throws {
        try bench.put("alpha 👍 bravo charlie delta\n")
        try bench.edit([("bravo", "BRAVO"), (" delta", "")], saving: .rightAway)
        try bench.edit([("alpha", "ALPHA and more")], saving: .rightAway)
        let text = try bench.text()
        // What was taken out has no place.
        #expect(try found([0, 1, 2], in: text) == ["ALPHA and more", "BRAVO"])
        #expect(try found([0], in: "typed\n" + text) == ["BRAVO"])
        #expect(try found([0, 2], in: text.replacingOccurrences(of: "BRAVO", with: "BRxxVO")) == ["ALPHA and more"])
        #expect(try found([7], in: text).isEmpty)
        #expect(Workspace.savedMarks(of: [0], for: "Scratch/Other.md", in: text, turn: try #require(try bench.ws.agentTurn("t-1"))).isEmpty)
    }

    @Test func whatWaitsIsNotSaved() throws {
        try bench.put("alpha bravo\n")
        try bench.edit([("bravo", "BRAVO")])
        #expect(try found([0], in: "alpha bravo\n").isEmpty)
    }
}
