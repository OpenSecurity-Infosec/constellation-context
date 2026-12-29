@testable import ContextDomain
import Foundation
import Testing

@Suite struct NoteLinesTests {
    /// The line of `now` that is line `index` of `base`, by its text.
    private func found(_ index: Int, _ base: String, _ now: String) -> String? {
        let lines = NoteLines(now)
        return lines.place(of: index, from: NoteLines(base)).map { String(decoding: lines.bytes[lines.lines[$0].range], as: UTF8.self) }
    }

    private func answered(_ note: String, _ index: Int, _ text: String) -> String {
        let lines = NoteLines(note), at = lines.end(ofItem: index)
        return String(decoding: lines.bytes[..<at], as: UTF8.self) + lines.answer(text, by: "Helper", below: index)
            + String(decoding: lines.bytes[at...], as: UTF8.self)
    }

    @Test(arguments: [
        ("- [ ] Buy milk", NoteLine.Box.open, "Buy milk"), ("  * [x] Buy milk  ", .ticked, "Buy milk"), ("[ ] Buy milk", .open, "Buy milk"),
        ("12. [X] Buy milk", .ticked, "Buy milk"), ("\t+ [ ]  Buy milk", .open, "Buy milk"), ("• [ ] Buy milk", .open, "Buy milk"),
        ("- Buy milk", .none, "Buy milk"), ("Buy [ ] milk", .none, "Buy [ ] milk"), ("- [ ]", .open, ""), ("- [ ](link)", .none, "[ ](link)"),
        ("- [/] Buy milk", .none, "[/] Buy milk"), ("", .none, ""), ("-", .none, "-"), ("[", .none, "["),
    ])
    func readsALine(text: String, box: NoteLine.Box, words: String) {
        let line = NoteLines(text).lines[0]
        #expect(line.box == box)
        #expect(line.words == words)
    }

    @Test func lineEndsAreNotPartOfALine() {
        let lines = NoteLines("- [ ] a\r\n- [ ] b\n").lines
        #expect(lines.map(\.words) == ["a", "b", ""])
        #expect(lines.map(\.range) == [0..<7, 9..<16, 17..<17])
    }

    // MARK: Finding it again

    private let list = "# Trip\n- [ ] Find a venue\n- [ ] Call the bank\n- [ ] Book a train\n"

    @Test func followsTickingIndentingMovingAndNewLines() {
        #expect(found(2, list, "New\n\n" + list) == "- [ ] Call the bank")
        #expect(found(2, list, list.replacingOccurrences(of: "[ ] Call", with: "[x] Call")) == "- [x] Call the bank")
        #expect(found(2, list, "# Trip\n- [ ] Book a train\n- [ ] Find a venue\n    - [ ] Call the bank\n") == "    - [ ] Call the bank")
        #expect(found(2, list, list.replacingOccurrences(of: "- [ ] Call", with: "Call")) == "Call the bank")
    }

    @Test func followsAReworded() {
        #expect(found(2, list, list.replacingOccurrences(of: "the bank", with: "the bank before Friday")) == "- [ ] Call the bank before Friday")
        #expect(found(2, list, list.replacingOccurrences(of: "Call the", with: "Call up the")) == "- [ ] Call up the bank")
        // As different as another task would be.
        #expect(found(2, list, list.replacingOccurrences(of: "the bank", with: "the plumber")) == nil)
    }

    @Test func aLineThatIsGoneIsNotFound() {
        #expect(found(2, list, list.replacingOccurrences(of: "- [ ] Call the bank\n", with: "")) == nil)
        #expect(found(2, list, list.replacingOccurrences(of: "Call the bank", with: "Water plants")) == nil)
        // A plain sentence with the same words isn't the task.
        let more = list + "Call the bank\n"
        #expect(found(2, more, more.replacingOccurrences(of: "- [ ] Call the bank\n", with: "")) == nil)
        #expect(found(2, list, "") == nil)
        #expect(found(9, list, list + "x") == nil)
    }

    @Test func aNeighbourThatWasRewordedIsNotTheLine() {
        let base = "- [ ] Call Ann about the garden\n- [ ] Call Bob about the garden\n"
        #expect(found(0, base, "- [ ] Call Bob about the garden today\n") == nil)
        #expect(found(1, base, "- [ ] Call Bob about the garden today\n") == "- [ ] Call Bob about the garden today")
    }

    @Test func twinsAreToldApartByWhatIsAroundThem() {
        let base = "# Home\n- [ ] Clean\n- [ ] Cook\n# Work\n- [ ] Clean\n- [ ] Write\n"
        let swapped = "# Work\n- [ ] Clean\n- [ ] Write\n# Home\n- [ ] Clean\n- [ ] Cook\n"
        #expect(NoteLines(swapped).place(of: 1, from: NoteLines(base)) == 4)
        #expect(NoteLines(swapped).place(of: 4, from: NoteLines(base)) == 1)
        // Its twin is not taken for it when it is gone.
        #expect(NoteLines("# Home\n- [ ] Cook\n# Work\n- [ ] Clean\n- [ ] Write\n").place(of: 1, from: NoteLines(base)) == nil)
        #expect(NoteLines("# Home\n- [ ] Cook\n# Work\n- [ ] Clean\n- [ ] Write\n").place(of: 4, from: NoteLines(base)) == 3)
    }

    @Test func aCopyBesideItIsAmbiguous() {
        let home = "# Home\n- [ ] Call the bank\n# Work\nCall the bank\n"
        let work = "# Home\nCall the bank\n# Work\n- [ ] Call the bank\n"
        #expect(found(1, home, work) == nil)
        let prose = list.replacingOccurrences(of: "- [ ] Call", with: "Call")
        #expect(found(2, list, prose + "\nLater\n- [ ] Call the bank\n") == nil)
        #expect(found(2, list, list.replacingOccurrences(of: "- [ ] Call the bank\n", with: "- [ ] Call the bank\n- [ ] Call the bank\n")) == nil)
        // One pasted elsewhere isn't.
        #expect(NoteLines(list + "\nLater\n- [ ] Call the bank\n").place(of: 2, from: NoteLines(list)) == 2)
    }

    @Test func equalNeighboursKeepTheirOrder() {
        let base = NoteLines("- [ ] a\n- [ ] a\n- [ ] a\n- [ ] a\n")
        let now = NoteLines("Top\n- [ ] a\n- [ ] a\n- [ ] a\n- [ ] a\n")
        #expect(now.place(of: 1, from: base) == 2)
        #expect(now.place(of: 2, from: base) == 3)
    }

    // MARK: Answering

    @Test func answerGoesBelowEverythingThatBelongsToTheLine() {
        #expect(answered(list, 2, "Done.") == list.replacingOccurrences(of: "bank\n", with: "bank\n  - Helper: Done.\n"))
        let nested = "- [ ] a\n  - own note\n\n  more\n- [ ] b\n"
        #expect(answered(nested, 0, "Yes") == "- [ ] a\n  - own note\n\n  more\n  - Helper: Yes\n- [ ] b\n")
        #expect(answered("- [ ] a\n\nText after", 0, "Yes") == "- [ ] a\n  - Helper: Yes\n\nText after")
        #expect(answered("- [ ] a", 0, "Yes") == "- [ ] a\n  - Helper: Yes")
    }

    @Test func answerKeepsTheNotesIndentationAndLineEnds() {
        #expect(answered("- [ ] a\r\n- [ ] b\r\n", 0, "One\nTwo") == "- [ ] a\r\n  - Helper: One\r\n    Two\r\n- [ ] b\r\n")
        #expect(answered("- [ ] a\n\t- x\n- [ ] b", 0, "One\nTwo") == "- [ ] a\n\t- x\n\t- Helper: One\n\t  Two\n- [ ] b")
        #expect(answered("\t- [ ] a", 0, "One") == "\t- [ ] a\n\t\t- Helper: One")
        #expect(answered("1. [ ] a", 0, "One") == "1. [ ] a\n   - Helper: One")
    }

    @Test func blocksStartOnTheirOwnLine() {
        #expect(answered("- [ ] a", 0, "\n- one\n- two\n\n```\ncode\n```\n\n") == "- [ ] a\n  - Helper:\n    - one\n    - two\n\n    ```\n    code\n    ```")
        #expect(answered("- [ ] a", 0, "First\r\n\r\nSecond") == "- [ ] a\n  - Helper: First\n\n    Second")
    }

    /// Two answers in a row stay in order, and the second one goes past blank
    /// lines in the first.
    @Test func laterAnswersGoLast() {
        #expect(answered(answered("- [ ] a\n- [ ] b", 0, "One\n\nTwo"), 0, "Three") == "- [ ] a\n  - Helper: One\n\n    Two\n  - Helper: Three\n- [ ] b")
    }
}
