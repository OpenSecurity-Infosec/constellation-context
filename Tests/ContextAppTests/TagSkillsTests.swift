import AppKit
@testable import ContextApp
import ContextDocuments
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// The list over a tag that is being typed, on the overlay's real page.
@MainActor
final class TagBench {
    let desk: Desk
    let tv: ContextTextView
    let list = TagSkillsExtension()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-tags-\(UUID().uuidString)", isDirectory: true)
    private let index: AppIndex

    /// `before` and `after` are the other features of the page, in the app's order.
    init(_ text: String, retests: Int = 6, vim: Bool = false, before: [EditorExtension] = [], after: [EditorExtension] = []) async throws {
        desk = try Desk(text)
        let root = desk.vault.root
        try SampleFiles.write(Data(SkillBench.report.replacingOccurrences(of: "Write a client report the way we do it.", with: "how we write these.").utf8), "Skills/client-report/SKILL.md", in: root)
        try SampleFiles.write(Data(SkillBench.words.utf8), "Skills/severity-words/SKILL.md", in: root)
        try SampleFiles.write(Data("---\nname: secret\ndescription: Hidden.\nprivate: true\nmetadata:\n  context-tags: \"retest\"\n---\n".utf8), "Skills/secret/SKILL.md", in: root)
        for n in 0..<retests { try SampleFiles.write(Data("# Retest \(n)\n\n#retest\n".utf8), "Work/Retest \(n).md", in: root) }
        let places = SkillPlaces(index: folder.appendingPathComponent("support/index.sqlite"), claude: folder.appendingPathComponent("claude/skills"), registry: .standard)
        index = AppIndex(databaseURL: places.index, registry: .standard)
        SkillShelves.open(root, places)
        index.start(vaultRoot: root)
        tv = try desk.overlayView()
        tv.install(before + [list] + after, scroll: try #require(tv.enclosingScrollView))
        try await until("the index") { (try? await self.index.find("", inProject: nil).notice) == .some(nil) }
    }

    func end() {
        SkillShelves.close(desk.vault.root)
        index.closeForQuit(waitingAtMost: .seconds(30))
        desk.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func until(_ what: String, _ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(300)
        while ContinuousClock.now < end {
            if await condition() { return }
            desk.pump(0.005)
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Waited too long: \(what)")
        throw CancellationError()
    }

    func type(_ text: String) { desk.type(text, into: tv) }
    func open(_ typed: String) async throws {
        type(typed)
        try await until("the list") { self.list.isOpen }
    }

    func event(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code))
    }

    func key(_ code: UInt16, _ characters: String) throws { tv.keyDown(with: try event(code, characters)) }

    /// A click on a skill under the chosen tag, the first of the list.
    func click(skill: Int) { list.list.press(at: NSPoint(x: 100, y: CGFloat(114 + 52 * skill))) }
    var off: Set<String> { Set(IndexReader.facts(path: "", text: tv.string).skillsOff) }

    func down() throws { try key(125, "\u{F701}") }
    func enter() throws { try key(36, "\r") }
    func escape() throws { try key(53, "\u{1B}") }
}

@MainActor
@Suite(.serialized) struct TagSkillsTests {
    // Proof line of the card.
    @Test func typingATagShowsWhatItBringsBeforeItIsPicked() async throws {
        let bench = try await TagBench("# Birch retest\n")
        defer { bench.end() }
        try await bench.open("#ret")
        #expect(bench.tv.string == "# Birch retest\n#ret", "nothing is written yet")
        #expect(bench.list.list.choices == [.init(tag: "retest", skills: [
            .init(name: "client-report", short: "how we write these"), .init(name: "severity-words", short: "one meaning for each rating")])])
        try await bench.until("the count") { bench.list.list.counts["retest"] == "in 6 notes" }
        #expect(bench.list.footer.words == "Any AI that opens this note gets these too.")
        try bench.enter()
        #expect(bench.tv.string == "# Birch retest\n#retest" && !bench.list.isOpen)
        // One step back.
        bench.tv.stepThroughHistory(undo: true)
        #expect(bench.tv.string == "# Birch retest\n#ret")
    }

    @Test func whatIsUntickedStaysOutOfThisNoteInTheSameStep() async throws {
        let bench = try await TagBench("# Birch retest\n")
        defer { bench.end() }
        try await bench.open("#ret")
        try bench.down()
        try bench.down()
        #expect(bench.list.list.markedSkill?.name == "severity-words")
        try bench.key(49, " ")
        #expect(bench.list.list.off == ["severity-words"] && bench.tv.string == "# Birch retest\n#ret")
        try bench.key(48, "\t") // the tag, also from a skill's row
        let text = bench.tv.string
        #expect(text.hasSuffix("# Birch retest\n#retest"), "\(text)")
        #expect(IndexReader.facts(path: "Scratch/Sample.md", text: text).skillsOff == ["severity-words"])
        #expect(bench.tv.selectedRange().location == (text as NSString).length, "the caret stays behind the tag")
        bench.tv.stepThroughHistory(undo: true)
        #expect(bench.tv.string == "# Birch retest\n#ret")
    }

    @Test func tickingAgainTakesTheLineAway() {
        let off = TagSkills.switched("---\nperson: Ada # who\n---\n# A\n", off: ["b", "a"], on: [])
        #expect(IndexReader.facts(path: "", text: off).skillsOff == ["a", "b"] && off.contains("person: Ada # who\n") && off.hasSuffix("---\n# A\n"))
        #expect(IndexReader.facts(path: "", text: TagSkills.switched(off, off: [], on: ["a"])).skillsOff == ["b"])
        #expect(TagSkills.switched(off, off: [], on: ["a", "b"]) == "---\nperson: Ada # who\n---\n# A\n")
        #expect(TagSkills.switched("x", off: [], on: ["a"]) == "x")
        let bare = TagSkills.switched("# A\n", off: ["a"], on: [])
        #expect(bare.hasPrefix("---\n") && TagSkills.switched(bare, off: [], on: ["a"]) == "# A\n", "front matter made for this goes with it")
    }

    @Test func typingOnBehindAFinishedTagKeepsTheTicks() async throws {
        let bench = try await TagBench("# Birch\n")
        defer { bench.end() }
        try await bench.open("#retest")
        bench.click(skill: 0)
        #expect(bench.list.list.off == ["client-report"])
        #expect(bench.tv.window?.firstResponder === bench.tv)
        // As the keyboard sends it: the space has its own key code.
        try bench.key(49, " ")
        bench.type("and")
        #expect(bench.tv.string.hasSuffix("# Birch\n#retest and"), "\(bench.tv.string)")
        #expect(bench.off == ["client-report"] && !bench.list.isOpen)
    }

    @Test func returnBehindAClickIsANewLine() async throws {
        let bench = try await TagBench("# Birch\n\n")
        defer { bench.end() }
        try await bench.open("#retest")
        bench.click(skill: 0)
        try bench.enter()
        #expect(bench.tv.string.hasSuffix("# Birch\n\n#retest\n") && bench.off == ["client-report"] && !bench.list.isOpen, "\(bench.tv.string)")
    }

    /// The box shows unticked over a tag that stands there whole, so it is so
    /// in the text, whatever ends the list.
    @Test func aTickUnderAWholeTagIsWrittenAtOnce() async throws {
        let bench = try await TagBench("# Birch\n\n")
        defer { bench.end() }
        try await bench.open("#retest")
        let top = bench.tv.enclosingScrollView?.contentView.bounds.minY
        bench.click(skill: 0)
        #expect(bench.off == ["client-report"] && bench.list.isOpen, "\(bench.tv.string)")
        #expect(bench.tv.selectedRange().location == (bench.tv.string as NSString).length)
        #expect(bench.tv.enclosingScrollView?.contentView.bounds.minY == top, "the page doesn't move away from its first line")
        // The line of the tag looks as it did, and not like the title.
        let last = (bench.tv.string as NSString).length - 1
        #expect(bench.tv.textStorage?.attribute(.font, at: last, effectiveRange: nil) as? NSFont == ContextTheme.bodyFont)
        #expect(bench.tv.textStorage?.attribute(.foregroundColor, at: last, effectiveRange: nil) as? NSColor == ContextTheme.ink)
        bench.click(skill: 1)
        #expect(bench.off == ["client-report", "severity-words"] && bench.list.footer.words == "No AI that opens this note gets these.")
        bench.click(skill: 0)
        bench.click(skill: 1)
        #expect(bench.off.isEmpty && bench.tv.string == "# Birch\n\n#retest", "ticked again, the lines are gone: \(bench.tv.string)")
        bench.click(skill: 0)
        // Another line, by the mouse.
        bench.tv.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(!bench.list.isOpen && bench.off == ["client-report"])
        bench.tv.stepThroughHistory(undo: true)
        #expect(bench.off.isEmpty && bench.tv.string.hasSuffix("#retest"), "one step for ⌘Z, and the tag stays")
        bench.tv.stepThroughHistory(undo: false)
        #expect(bench.off == ["client-report"])
    }

    @Test func aTickMadeBeforeTheTagIsWholeIsKeptWhenItIs() async throws {
        let bench = try await TagBench("# Birch\n\n")
        defer { bench.end() }
        try await bench.open("#ret")
        bench.click(skill: 0)
        #expect(bench.off.isEmpty && bench.tv.string == "# Birch\n\n#ret", "nothing is written before there is a tag")
        bench.type("est")
        try await bench.until("the line") { bench.off == ["client-report"] }
        #expect(bench.list.isOpen && bench.list.list.off == ["client-report"])
        try bench.escape()
        #expect(!bench.list.isOpen && bench.off == ["client-report"])
        // Without a pause, as fast keys come.
        bench.type("\n#rep")
        try await bench.until("the list") { bench.list.isOpen }
        #expect(bench.list.list.off == ["client-report"], "the note does without it already")
        bench.click(skill: 0)
        bench.type("ort ")
        #expect(bench.off.isEmpty && bench.tv.string == "# Birch\n\n#retest\n#report ", "\(bench.tv.string)")
    }

    @Test func aTagThatIsLeftUnfinishedChangesNothing() async throws {
        let bench = try await TagBench("# Birch\n\n")
        defer { bench.end() }
        try await bench.open("#ret")
        bench.click(skill: 0)
        bench.tv.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(bench.tv.string == "# Birch\n\n#ret" && !bench.list.isOpen)
    }

    @Test func onlyTheFrontMatterSaysWhatIsOff() {
        func off(_ text: String) -> Set<String> { TagSkills.skillsOff(in: text as NSString) }
        #expect(off("---\nskills-off:\n- a\n- b\n---\n# x\n") == ["a", "b"] && off("---\nskills-off: [a]\n---") == ["a"])
        for none in ["", "---", "---\nskills-off: [a]\n", "# x\n---\nskills-off: [a]\n---\n"] { #expect(off(none).isEmpty, "\(none)") }
    }

    @Test func returnAfterAFinishedTagIsANewLine() async throws {
        let bench = try await TagBench("# Birch\n")
        defer { bench.end() }
        try await bench.open("#retest")
        try bench.enter()
        #expect(bench.tv.string.hasPrefix("# Birch\n#retest\n") && !bench.list.isOpen)
    }

    @Test func escPutsItAwayUntilAnotherTag() async throws {
        let bench = try await TagBench("# Birch\n")
        defer { bench.end() }
        try await bench.open("#re")
        #expect(bench.list.list.choices.map(\.tag) == ["report", "retest"])
        try bench.escape()
        #expect(!bench.list.isOpen)
        bench.type("t")
        bench.desk.pump(0.05)
        #expect(!bench.list.isOpen)
        try await bench.open(" #rep")
        #expect(bench.list.list.choices.map(\.tag) == ["report"])
    }

    @Test func aTagThatBringsNothingShowsNothing() async throws {
        let bench = try await TagBench("# Birch\n")
        defer { bench.end() }
        try await bench.open("#ret")
        bench.type("ail")
        #expect(!bench.list.isOpen)
        for quiet in ["\n#", "\n## re", "\nword#ret", "\n`#ret", "\n```\n#ret"] {
            bench.type(quiet)
            #expect(!bench.list.isOpen, "\(quiet)")
        }
    }

    /// Vim would take Return and the arrows first; the list sees them before.
    @Test func inVimTheListHasItsKeysWhileInserting() async throws {
        let bench = try await TagBench("# Birch\n")
        defer { bench.tv.setVim(on: false); bench.end() }
        bench.tv.setVim(on: true)
        if bench.tv.vim?.engine.mode != .insert { bench.type("A") }
        try #require(bench.tv.vim?.engine.mode == .insert)
        try await bench.open("#ret")
        #expect(try bench.list.beforeVim(bench.event(125, "\u{F701}")) && bench.list.list.markedSkill?.name == "client-report")
        #expect(try bench.list.beforeVim(bench.event(126, "\u{F700}")) && bench.list.beforeVim(bench.event(36, "\r")))
        #expect(bench.tv.string == "# Birch\n#retest" && !bench.list.isOpen)
        // Esc is Vim's own, and closes the list on the way.
        try await bench.open(" #rep")
        try bench.escape()
        #expect(!bench.list.isOpen && bench.tv.vim?.engine.mode == .normal)
        // A tick while inserting, then Esc.
        bench.type("A")
        try await bench.open(" #retest")
        bench.click(skill: 0)
        #expect(bench.off == ["client-report"] && bench.tv.vim?.engine.mode == .insert)
        try bench.escape()
        #expect(bench.off == ["client-report"] && bench.tv.string.hasSuffix("#rep #retest") && bench.tv.vim?.engine.mode == .normal, "\(bench.tv.string)")
    }

    @Test func aNoteKeptFromAIsSaysSo() async throws {
        let bench = try await TagBench("# Birch #private\n")
        defer { bench.end() }
        try await bench.open("#ret")
        #expect(bench.list.footer.isKept && bench.list.footer.words.contains("kept from AIs"))
    }

    @Test func aPageWithoutAShelfHasNoList() async throws {
        let desk = try Desk("# Birch\n")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let list = TagSkillsExtension()
        tv.install([list], scroll: try #require(tv.enclosingScrollView))
        desk.type("#retest", into: tv)
        desk.pump(0.05)
        #expect(!list.isOpen && tv.string == "# Birch\n#retest")
        #expect(SkillPlaces.app == nil, "a test never reaches the person's own places")
    }

    @Test func whereATagIsBeingTyped() {
        func token(_ text: String) -> String? { TagSkills.token(in: text as NSString, caret: (text as NSString).length)?.fragment }
        #expect(token("#a") == "a" && token("x #q3") == "q3" && token("#a/b-c_d") == "a/b-c_d" && token("#über") == "über")
        for none in ["", "#", "# a", "a#b", "##a", "#1", "(#a", "`#a", "~~~\n#a"] { #expect(token(none) == nil, "\(none)") }
        #expect(TagSkills.token(in: "---\na: #b\n---\n", caret: 9) == nil)
        #expect(TagSkills.token(in: "#abc", caret: 2) == nil, "in the middle of a tag")
        #expect(TagSkills.count(1, isMore: false) == "in 1 note" && TagSkills.count(5_000, isMore: true) == "in 5,000+ notes")
    }
}
