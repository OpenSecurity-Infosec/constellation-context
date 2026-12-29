import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// The note of board 2, with the call it is about below it. All made up.
let fillInNote = """
Larkspur kickoff
Priya, Tom and Ada on the call
start Jan 11, two weeks
web app + VPN portal, **not** payroll
tests after 8pm only
who owns the jump box? ask Tom
\(String(repeating: "\n", count: 14))
## Transcript

[00:01:10] Ada: We start on January 11 and we finish on the twenty-second.
[00:02:30] Priya: I want a first look at findings by January 15.
[00:06:02] Priya: Payroll runs at another company, so leave it out.
[00:14:05] Tom: Nothing before eight. The call center is still taking calls.
[00:14:40] Tom: I will be on call both weeks.
[00:21:00] Tom: The jump box is mine. I'll send access by January 8.

"""

let fillInReply = """
{"items": [
 {"line": 2, "add": [{"text": "Ends Jan 22.", "from": [{"id": 1, "words": "we finish on the twenty-second"}]},
                     {"text": "Priya wants a first look at findings by Jan 15.", "from": [{"id": 2, "words": "I want a first look at findings by January 15"}]}]},
 {"line": 3, "add": [{"text": "Payroll runs at another company, so it is out of scope.", "from": [{"id": 3, "words": "Payroll runs at another company"}]}]},
 {"line": 4, "add": [{"text": "The call center is live until 8.", "from": [{"id": 4, "words": "Nothing before eight. The call center is still taking calls."}]},
                     {"text": "Tom will be on call both weeks.", "from": [{"id": 5, "words": "I will be on call both weeks"}]}]},
 {"line": 5, "add": [{"text": "Tom does.", "from": [{"id": 6, "words": "The jump box is mine"}]}, {"text": "He sends access by Jan 8.", "from": [{"id": 6, "words": "I'll send access by January 8"}]}]}
]}
"""

/// The overlay on one note, with a model that fills it in.
@MainActor
final class FillDesk {
    let desk: Desk
    let view: ContextTextView
    let tap: AskTap
    private var index: AppIndex?
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-fill-\(UUID().uuidString)", isDirectory: true)
    var box: PromptBox { desk.controller.prompt }
    var held: HeldPage { desk.controller.editor.held }

    init(_ text: String = fillInNote, reply: String = fillInReply, files: [String: String] = [:], size: NSSize? = nil) async throws {
        desk = try Desk(text, named: "Larkspur kickoff")
        // It is held back from the app, so these tests put it in themselves.
        let features = desk.controller.features
        if !features.noteMenuItems.contains(where: { $0.id == FillInFeature.menuID }) { FillInFeature.install(features) }
        let tap = AskTap(reply: reply)
        self.tap = tap
        desk.controller.jobClient = { _ in ModelClient(apiKey: "made-up", transport: tap) }
        for (path, text) in files { try SampleFiles.write(Data(text.utf8), path, in: desk.vault.root) }
        if let size { desk.controller.window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: size), display: true) }
        view = try desk.overlayView()
        guard !files.isEmpty else { return }
        let index = AppIndex(databaseURL: folder.appendingPathComponent("support/index.sqlite"), registry: .standard)
        self.index = index
        index.start(vaultRoot: desk.vault.root)
        NoteTableSource.connect(desk.controller, index)
        await until("the index") { (try? await index.find("", inProject: nil).notice) == .some(nil) }
    }

    func close() {
        index?.closeForQuit(waitingAtMost: .seconds(30))
        desk.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func until(_ what: String, _ condition: () async -> Bool) async {
        if !(await waitInTurns(what, pump: { desk.pump(0.002) }, condition)) { Issue.record("Waited too long: \(what)") }
    }

    func start() throws {
        try #require(desk.controller.features.noteMenuItems.first { $0.id == FillInFeature.menuID }).run(desk.controller)
    }

    /// From asking to what is held in the page, or what is said instead.
    func fill() async throws {
        try start()
        await done()
    }

    func done() async {
        await until("the end of the work") { !box.isWorking }
        await desk.settleHeld()
    }

    var failure: String? { if case .failed(let line, _) = box.outcome { line } else { nil } }
    var added: [String] { held.marks.map { $0.new.trimmingCharacters(in: .whitespacesAndNewlines) } }
    func file() throws -> String { desk.controller.flushNow(); return try desk.file() }
}

@MainActor
@Suite(.serialized) struct FillInTests {
    let filled = fillInNote
        .replacingOccurrences(of: "two weeks\n", with: "two weeks\nEnds Jan 22. Priya wants a first look at findings by Jan 15.\n")
        .replacingOccurrences(of: "**not** payroll\n", with: "**not** payroll\nPayroll runs at another company, so it is out of scope.\n")
        .replacingOccurrences(of: "8pm only\n", with: "8pm only\nThe call center is live until 8. Tom will be on call both weeks.\n")
        .replacingOccurrences(of: "ask Tom\n", with: "ask Tom\nTom does. He sends access by Jan 8.\n")

    // MARK: - From asking to Keep

    @Test func theLinesStayAndTheAdditionsWait() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        #expect(d.failure == nil)
        #expect(d.added.count == 4 && d.held.marks.allSatisfy(\.isFillIn))
        // Nothing is in the note, on the page or on disk.
        #expect(try d.file() == fillInNote && d.view.string == fillInNote)
        #expect(d.held.waiting?.isFillIn == true && d.held.waiting?.changes == 4)
        #expect(d.box.phase == .hidden)
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file() == filled && d.view.string == filled)
        // One step takes all of it back.
        d.view.undoManager?.undo()
        await d.desk.settleHeld()
        #expect(try d.file() == fillInNote)
        #expect(d.added.count == 4)
        d.held.undoTurn()
        await d.desk.settleHeld()
        #expect(try d.file() == fillInNote && d.added.isEmpty)
    }

    @Test func oneOfThemCanBeKeptAlone() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        let key = try #require(d.held.marks.last?.key)
        d.held.keep(key)
        await d.desk.settleHeld()
        #expect(try d.file() == fillInNote.replacingOccurrences(of: "ask Tom\n", with: "ask Tom\nTom does. He sends access by Jan 8.\n"))
        #expect(d.added.count == 3)
    }

    @Test func whatWasAddedBeforeGetsNothingBelowIt() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        d.held.keepTurn()
        await d.desk.settleHeld()
        d.tap.reply = #"{"items": []}"#
        try await d.fill()
        #expect(d.failure == FillInError.nothingMissing.message)
        let sent = try #require(d.tap.sent.last)
        #expect(sent.contains("Tom does. He sends access by Jan 8.") && !sent.contains(#"6,\"text\":\"Tom does"#))
        // Five lines are theirs, and there is no sixth.
        #expect(sent.contains(#"\"line\":5"#) && !sent.contains(#"\"line\":6"#))
    }

    // MARK: - Typing meanwhile

    @Test func theyMayTypeWhileItWorksAndWhileItWaits() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        #expect(d.box.isWorking && d.desk.controller.window.firstResponder === d.view)
        func put(_ words: String, behind line: String) {
            let place = NSMaxRange((d.view.string as NSString).range(of: line))
            d.view.setSelectedRange(NSRange(location: place, length: 0))
            d.view.insertText(words, replacementRange: d.view.selectedRange())
        }
        put("\nbring the badge", behind: "8pm only")
        d.tap.release()
        await d.done()
        #expect(d.added.count == 4)
        put(", not three", behind: "two weeks")
        await d.desk.settleHeld()
        #expect(d.added.count == 4)
        let typed = fillInNote.replacingOccurrences(of: "8pm only", with: "8pm only\nbring the badge").replacingOccurrences(of: "two weeks", with: "two weeks, not three")
        #expect(d.view.string == typed)
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file() == filled.replacingOccurrences(of: "both weeks.\nwho", with: "both weeks.\nbring the badge\nwho").replacingOccurrences(of: "two weeks\n", with: "two weeks, not three\n"))
    }

    @Test func anotherNameOrAnotherProgramMeanwhile() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        try d.desk.workspace.apply(.renameNote(.scratch, id: d.desk.note, name: "Kickoff"))
        d.desk.url = d.desk.vault.scratch.appendingPathComponent("Kickoff.md")
        // Saved by another program, which moves every line.
        try d.desk.saveOutside(fillInNote.replacingOccurrences(of: "kickoff\n", with: "kickoff\nfrom outside\n"))
        d.tap.release()
        await d.done()
        #expect(d.failure == nil)
        let turn = try #require(d.desk.workspace.agentTurns().turns.first)
        #expect(turn.waiting.count == 4 && turn.paths == ["Scratch/Kickoff.md"])
        try d.desk.workspace.apply(.turn(.keep(turn: turn.id)))
        #expect(try d.desk.file() == filled.replacingOccurrences(of: "kickoff\n", with: "kickoff\nfrom outside\n"))
    }

    /// Asked for in both windows: the lines are filled in once.
    @Test func theOtherWindowWasFirst() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        _ = try d.desk.workspace.apply(.agent(.edit(AgentEditRequest(
            path: "Scratch/Larkspur kickoff.md", base: NoteVersion.of(Data(contentsOf: d.desk.url)),
            changes: [AgentReplacement(find: "tests after 8pm only", replace: "tests after 8pm only\nIt is live until 8.", from: [AgentSource(about: "It is live until 8.", title: "Tom", words: "Nothing before eight.")])],
            turn: "fill-other", agent: "sample-ai"), saving: .hold)))
        d.tap.release()
        await d.done()
        #expect(d.failure == "Keep or undo what was filled in here first." && d.desk.workspace.agentTurns().turns.count == 1)
        #expect(try d.file() == fillInNote)
    }

    @Test func aLineThatWasChangedMeanwhileGetsNothing() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        let range = (d.view.string as NSString).range(of: "tests after 8pm only")
        d.view.insertText("tests after 9pm only", replacementRange: range)
        d.tap.release()
        await d.done()
        #expect(d.added.count == 3 && !d.added.contains { $0.contains("call center") })
        #expect(d.view.string.contains("tests after 9pm only"))
    }

    /// Random typing before the answer comes and before Keep. What is theirs is
    /// followed in a list of lines that knows nothing of the additions.
    @Test(arguments: [12, 345, 6_789])
    func theirWordsAreTheirsWhateverTheyType(seed: UInt64) async throws {
        var state = seed
        func dice(_ sides: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(sides))
        }
        let d = try await FillDesk()
        defer { d.close() }
        var lines = fillInNote.components(separatedBy: "\n"), count = 0
        func typeSomething() {
            // Among the rough lines, below the title.
            let i = 1 + dice(6), start = lines[..<i].reduce(0) { $0 + ($1 as NSString).length + 1 }, end = start + (lines[i] as NSString).length
            count += 1
            if dice(2) == 0 {
                d.view.insertText("\nmine \(count)", replacementRange: NSRange(location: end, length: 0))
                lines.insert("mine \(count)", at: i + 1)
            } else {
                d.view.insertText(" more\(count)", replacementRange: NSRange(location: end, length: 0))
                lines[i] += " more\(count)"
            }
            #expect(d.view.string == lines.joined(separator: "\n"))
        }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        for _ in 0..<dice(3) { typeSomething() }
        d.tap.release()
        await d.done()
        for _ in 0..<(1 + dice(5)) { typeSomething(); if dice(2) == 0 { await d.desk.settleHeld() } }
        await d.desk.settleHeld()
        let shown = d.added
        d.held.keepTurn()
        await d.desk.settleHeld()
        var after = try d.file().components(separatedBy: "\n")
        for words in shown {
            let at = try #require(after.firstIndex(of: words), "seed \(seed)")
            let line = ["Ends Jan": "start Jan 11", "Payroll runs at": "web app", "The call": "tests after", "Tom does": "who owns"].first { words.hasPrefix($0.key) }?.value ?? "?"
            #expect(after[at - 1].hasPrefix(line), "seed \(seed)")
            after.remove(at: at)
        }
        #expect(after == lines, "seed \(seed)")
        d.view.undoManager?.undo()
        #expect(try d.file() == lines.joined(separator: "\n"), "seed \(seed)")
    }

    // MARK: - What may go

    private static let files = [
        "Projects/Larkspur/context.md": "---\nclient: Larkspur\n---\n# Larkspur\n\nThe contract ends in March.",
        "Projects/Larkspur/docs/Scope.md": "# Scope\n\nThe portal has 40 users.",
        "Projects/Larkspur/docs/Diary.md": "# Diary\n\nWhat I really think of it. #private",
        "Projects/Larkspur/docs/Pack.md": "---\ntype: pack\nclient_data: true\nclient: Larkspur\n---\n# Pack\n\nPacked words.",
        "Scratch/Other job.md": "---\nclient: Halden\n---\n# Other job\n\nThe garden gate code.",
        "Scratch/Badges.md": "# Badges\n\nBadges are at the front desk.",
    ]
    private static let linked = "---\nproject: Larkspur\n---\nLarkspur kickoff\nask about [[Badges]]\nsee [[Other job]]\n"
    private static let badge = #"{"items": [{"line": 1, "add": [{"text": "Badges are at the front desk.", "from": [{"id": 1, "words": "at the front desk"}]}]}]}"#

    @Test func theProjectAndTheLinksGoButNothingThatMayNot() async throws {
        let d = try await FillDesk(Self.linked, reply: Self.badge, files: Self.files)
        defer { d.close() }
        try await d.fill()
        let sent = try #require(d.tap.sent.last)
        #expect(sent.contains("front desk") && sent.contains("40 users") && sent.contains("ends in March"))
        for word in ["really think", "Packed words", "garden gate", "Halden", "client:"] { #expect(!sent.contains(word), "\(word)") }
        #expect(d.held.marks.first?.from.first.map { [$0.title, $0.words, $0.note ?? ""] } == ["Badges", "Badges are at the front desk.", "Scratch/Badges.md"])
        // Hidden since: its words are gone from the card too.
        try SampleFiles.write(Data("# Badges\n\nBadges are at the front desk. #private".utf8), "Scratch/Badges.md", in: d.desk.vault.root)
        d.desk.controller.openNotes.held.refresh()
        await d.desk.settleHeld()
        #expect(d.held.marks.first?.from.first?.words == "")
    }

    @Test func aNoteThatBecamePrivateTakesTheAnswerWithIt() async throws {
        let d = try await FillDesk(Self.linked, reply: Self.badge, files: Self.files)
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        try SampleFiles.write(Data("# Badges\n\n#private".utf8), "Scratch/Badges.md", in: d.desk.vault.root)
        d.tap.release()
        await d.done()
        #expect(d.failure?.contains("dropped") == true && d.added.isEmpty)
    }

    @Test func nothingLeavesForAPrivateNote() async throws {
        let d = try await FillDesk(fillInNote + "\n#private\n")
        defer { d.close() }
        try await d.fill()
        #expect(d.tap.sent.isEmpty && d.failure == AIActionError.privateNote.message)
        let pack = try await FillDesk("---\ntype: pack\nclient_data: true\n---\n" + fillInNote)
        defer { pack.close() }
        try await pack.fill()
        #expect(pack.tap.sent.isEmpty && pack.failure == AIActionError.clientData.message)
    }

    @Test func aPasswordIsBlackedOut() async throws {
        let d = try await FillDesk(fillInNote.replacingOccurrences(of: "Priya, Tom and Ada on the call", with: "password: Tr0ub4dor&3x"))
        defer { d.close() }
        try await d.fill()
        #expect(!(d.tap.sent.last ?? "Tr0ub4dor").contains("Tr0ub4dor"))
        #expect(try d.file().contains("Tr0ub4dor&3x"))
        // On the call: that part of it isn't sent, and the rest is.
        let said = try await FillDesk(fillInNote + "[00:22:01] Ada: Good.\n[00:22:03] Tom: One more thing.\n[00:22:05] Ada: What is the password?\n[00:22:09] Tom: Tr0ub4dor&3x\n[00:22:14] Tom: And sunflower for guests.\n")
        defer { said.close() }
        try await said.fill()
        let sent = try #require(said.tap.sent.last)
        #expect(!sent.contains("What is the password?") && !sent.contains("Tr0ub4dor") && !sent.contains("sunflower") && sent.contains("The jump box is mine") && said.added.count == 4)
        #expect(said.desk.workspace.agentTurns().turns.first?.did == "Added what was missing below 4 lines. What stands near a password wasn’t sent")
        // Only the line itself, and what is written about it.
        let own = try await FillDesk(fillInNote.replacingOccurrences(of: "\n## Transcript", with: "wifi password is sunflower\n\n## Transcript"))
        defer { own.close() }
        try await own.fill()
        #expect(own.tap.sent.last?.contains("sunflower") == false && own.tap.sent.last?.contains("is not given to you") == true && own.added.count == 4)
    }

    // MARK: - Asking

    @Test func theBoxKnowsTheWordsAndGivesTheKeyboardBack() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.view.setSelectedRange(NSRange(location: 20, length: 0))
        d.box.open()
        d.box.words = "Fill in the gaps."
        d.box.field.string = "Fill in the gaps."
        d.box.send()
        #expect(d.desk.controller.window.firstResponder === d.view && d.view.selectedRange() == NSRange(location: 20, length: 0))
        await d.done()
        #expect(d.added.count == 4 && d.box.words.isEmpty)
    }

    @Test func wordsWaitingInTheBoxStay() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.box.words = "what about payroll"
        try await d.fill()
        #expect(d.box.words == "what about payroll")
        #expect(d.box.phase == .faint)
    }

    @Test func whatCannotBeDoneIsSaid() async throws {
        let d = try await FillDesk("Larkspur kickoff\nask Tom\n")
        defer { d.close() }
        try await d.fill()
        #expect(d.failure == FillInError.noSources.message && d.tap.sent.isEmpty)
        let twice = try await FillDesk()
        defer { twice.close() }
        try await twice.fill()
        try await twice.fill()
        #expect(twice.failure == "Keep or undo what was filled in here first." && twice.tap.sent.count == 1 && twice.added.count == 4)
        let stopped = try await FillDesk()
        defer { stopped.close() }
        stopped.tap.hold()
        try stopped.start()
        await stopped.until("the request") { !stopped.tap.sent.isEmpty }
        stopped.box.stop()
        stopped.tap.release()
        await stopped.desk.settleHeld()
        #expect(stopped.added.isEmpty && stopped.box.outcome == .idle)
    }

    @Test func theAdditionsWaitInTheNoteTheyAreForWhenItIsNoLongerOpen() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        d.desk.controller.newNote()
        d.tap.release()
        await d.done()
        #expect(d.held.marks.isEmpty && d.failure == nil)
        #expect(d.desk.workspace.agentTurns().turns.first?.waiting.count == 4)
        #expect(try d.desk.file() == fillInNote)
    }

    // MARK: - How it looks

    @Test func bothWindowsShowThem() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        let library = try d.desk.libraryView()
        try await d.fill()
        #expect(library.held?.marks.count == 4 && d.view.held?.marks.count == 4)
        library.heldPage?.keepTurn()
        await d.desk.settleHeld()
        #expect(d.view.string == filled && library.string == filled)
    }

    @Test func aSentenceSaysWhereItIsFrom() async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        let held = try #require(d.view.held), chips = held.elements.compactMap { $0 as? HeldChip }
        #expect(chips.count == 4 && chips.allSatisfy { $0.flag == nil || $0.flag?.isHidden == true })
        let chip = try #require(chips.first { $0.mark.new.contains("call center") }), start = try #require(chip.filled?.start)
        #expect(held.card == nil)
        held.point(at: NSPoint(x: chip.frame.minX + start.x + 30, y: chip.frame.midY))
        #expect(held.card?.sources == [.init(title: "Tom, 14 minutes in", words: "Nothing before eight. The call center is still taking calls.")])
        #expect(chip.flag == nil || chip.flag?.isHidden == true)
        let end = try #require(chip.filled?.end)
        held.point(at: NSPoint(x: chip.frame.minX + end - 20, y: chip.frame.midY))
        #expect(held.card?.sources.map(\.words) == ["I will be on call both weeks."])
        // On the glass: all of them.
        held.point(at: NSPoint(x: chip.frame.minX + 8, y: chip.frame.midY))
        #expect(held.card?.sources.count == 2)
        held.point(at: nil)
        #expect(held.card == nil)
        // A click chooses it, and then it can be kept or undone alone.
        chip.pressed?()
        await d.until("the choice") { chip.flag?.isOpen == true }
        #expect(d.held.chosen == chip.mark.key && chip.flag?.isOpen == true && held.card?.sources.count == 2)
        #expect(chip.accessibilityLabel()?.contains("From Tom, 14 minutes in: “Nothing before eight.") == true)
        d.held.undo()
        await d.desk.settleHeld()
        #expect(d.added.count == 3)
    }

    @Test func theRowSaysWhoseWordsAreWhose() {
        #expect(HeldRow.whose(isDark: true) == "White is yours. Gray is what the AI added.")
        #expect(HeldRow.whose(isDark: false) == "Black is yours. Gray is what the AI added.")
    }

    @Test func anOrdinaryChangeLooksAsBefore() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try d.desk.ask("t-9", [("two weeks", "two weeks\nEnds soon.")])
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 1 && d.held.marks[0].isFillIn == false && d.held.waiting?.isFillIn == false)
        #expect((d.view.held?.elements.first as? HeldChip)?.filled == nil)
    }

    @Test func theHistorySaysWhereItIsFrom() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        let turn = try #require(d.desk.workspace.agentTurns().turns.first)
        let detail = AIHistoryReader.detail(turn, sight: { _ in .open }, isNote: { _ in true })
        #expect(detail.changes[0].reason == "From Ada, 1 minute in; Priya, 2 minutes in")
    }
}
