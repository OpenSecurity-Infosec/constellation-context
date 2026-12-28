@testable import ContextStore
import Foundation
import Testing

/// What a lens says an AI changed, and where a passage is from.
@Suite struct PassageChangesTests {
    let bench = TurnBench()

    private func changes(_ text: String? = nil) throws -> [PassageChange] {
        try Workspace.passageChanges(for: "Scratch/Note.md", in: text ?? bench.text(), turns: bench.ws.agentTurns().turns)
    }

    private func marked(_ change: PassageChange) -> String {
        change.runs.map { run in
            switch run.kind {
            case .same: run.text
            case .added: "+\(run.text)+"
            case .removed: "-\(run.text)-"
            }
        }.joined()
    }

    @Test func oldWordsStandBesideTheNewWhereTheyAre() throws {
        try bench.put("# T\n\nThe token lives for a week. Fix it soon.\n")
        try bench.edit([("lives for a week", "never expires")], saving: .rightAway)
        let text = try bench.text(), found = try changes()
        #expect(found.count == 1 && found[0].agent == "sample-ai")
        #expect(found.map(marked) == ["-lives for a week-+never expires+"])
        #expect((text as NSString).substring(with: found[0].range) == "never expires")
        // Typing above only moves it.
        let typed = "typed 👍\n" + text
        #expect((typed as NSString).substring(with: try changes(typed)[0].range) == "never expires")
        // Every run is where the text has it.
        for run in try changes(typed)[0].runs where run.kind != .removed { #expect((typed as NSString).substring(with: run.range) == run.text) }
    }

    @Test func onlyWholeWordsThatDifferAreMarked() throws {
        try bench.put("Testing stops at 6 PM because the call center closes then.\n")
        try bench.edit([("Testing stops at 6 PM because the call center closes then.", "Testing starts at 8 PM because the call center closes then.")], saving: .rightAway)
        #expect(try changes().map(marked) == ["Testing -stops-+starts+ at -6-+8+ PM because the call center closes then."])
    }

    @Test func whatWaitsWasDroppedOrTakenBackIsNoChange() throws {
        try bench.put("alpha bravo charlie\n")
        try bench.edit([("bravo", "BRAVO")])
        #expect(try changes().isEmpty)
        try bench.run(.keep(turn: "t-1"))
        #expect(try changes().count == 1)
        try bench.run(.undo(turn: "t-1"))
        #expect(try changes().isEmpty)
    }

    @Test func wordsEditedSinceAreLeftOutAndTheNewestChangeCounts() throws {
        try bench.put("alpha bravo charlie\n")
        try bench.edit([("bravo", "bravo two")], turn: "t-1", saving: .rightAway)
        #expect(try changes(bench.text().replacingOccurrences(of: "bravo two", with: "bravo 2x")).isEmpty)
        try bench.edit([("bravo two", "delta")], turn: "t-2", agent: "other-ai", saving: .rightAway)
        #expect(try changes().map(\.agent) == ["other-ai"])
        #expect(try changes().map(marked) == ["-bravo two-+delta+"])
    }

    @Test func wordsThatWereTakenOutKeepTheirPlace() throws {
        try bench.put("one two three\n")
        try bench.edit([(" two", "")], saving: .rightAway)
        let found = try changes()
        #expect(found.map(marked) == ["- two-"])
        #expect(found[0].range == NSRange(location: 3, length: 0))
    }

    @Test func anotherNotesChangesAreNotHere() throws {
        try bench.put("one two\n")
        try bench.put("one two\n", at: "Scratch/Other.md")
        try bench.edit([("two", "2")], at: "Scratch/Other.md", saving: .rightAway)
        #expect(try changes().isEmpty)
    }
}

@Suite struct PageSourcesTests {
    @Test func linksSayWhereAPassageIsFrom() {
        let page = PageSources(page: "")
        #expect(page.sources(of: "Seen in [[Work/Kickoff call.md#Dates|the call]] and [the page](https://www.example.com/a?b=c), ![[scan.pdf#page=3]].")
            == [.note(name: "Kickoff call", part: "Dates"), .web(host: "example.com"), .note(name: "scan.pdf", part: "page 3")])
        #expect(page.sources(of: "| a | [[N\\|x]] | https://example.org/x|") == [.note(name: "N", part: nil), .web(host: "example.org")])
        #expect(page.sources(of: "Nothing says so. [x] [[ ]]").isEmpty)
        #expect(page.sources(of: "[[A]] and [[A]]").count == 1)
    }

    @Test func aFootnoteLeadsOn() {
        let page = PageSources(page: "Out of support.[^1] Really.[^2] Hm.[^3]\n\n[^1]: See [[Scan of May 3]]\n[^2]: Tom on the phone\n")
        #expect(page.sources(of: "Out of support.[^1] Really.[^2] Hm.[^3]") == [.note(name: "Scan of May 3", part: nil), .words("Tom on the phone")])
        // Its own line says it by its link.
        #expect(page.sources(of: "[^1]: See [[Scan of May 3]]") == [.note(name: "Scan of May 3", part: nil)])
    }

    @Test func thePropertiesSayItForTheWholePage() {
        #expect(PageSources(page: "---\nsource: \"[[Kickoff call]]\"\ntags: [a]\n---\nx").ofPage == [.note(name: "Kickoff call", part: nil)])
        #expect(PageSources(page: "---\nsources:\n  - https://example.com/x\n  - scan.txt\nowner: Tom\n---\nx").ofPage == [.web(host: "example.com"), .words("scan.txt")])
        #expect(PageSources(page: "source: x\n").ofPage.isEmpty)
    }
}
