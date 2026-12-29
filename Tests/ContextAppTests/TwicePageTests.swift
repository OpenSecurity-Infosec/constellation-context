import AppKit
@testable import ContextAI
@testable import ContextApp
@testable import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// The real page with the offer on it, in a temp vault. The clock of the
/// offer is short, and a key counts at once.
@MainActor
final class TwiceDesk {
    static let calls = """
    # Call notes
    call priya dec 3 kickoff
    call tom dec 9 access
    call ada dec 10 retest
    call sam dec 11 script
    call jo or jun dec 14
    call dana dec 17 budget
    """
    static let done = """
    # Call notes
    Dec 3, Priya, kickoff
    Dec 9, Tom, access
    Dec 10, Ada, retest
    Dec 11, Sam, script
    call jo or jun dec 14
    Dec 17, Dana, budget
    """

    let desk: Desk
    let tv: ContextTextView
    let ext: TwiceExtension
    let refusals: TwiceRefusals
    let day = Day()
    final class Day { var date = Date(timeIntervalSince1970: 1_800_000_000) }

    init(_ text: String = TwiceDesk.calls, with others: [EditorExtension] = [], library: Bool = false, size: NSSize = boardWindowSize, on desk: Desk? = nil, refusals: TwiceRefusals = TwiceRefusals()) throws {
        self.refusals = refusals
        let own = try desk ?? Desk(text)
        self.desk = own
        if !library { own.controller.window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true) }
        tv = library ? try own.libraryView() : try own.overlayView()
        let day = day
        ext = TwiceExtension(TwiceEnvironment(refusals: refusals, takeKey: { KeyChord(key: "tab") }, rest: .milliseconds(5), grace: -.infinity, now: { day.date }))
        tv.install([ext] + others, scroll: try #require(tv.enclosingScrollView))
        own.pump(0.05)
    }

    func close() { desk.close() }

    /// Selects the first of these words and types others over them.
    func change(_ old: String, _ new: String, in view: ContextTextView? = nil) {
        let view = view ?? tv, range = (view.string as NSString).range(of: old)
        #expect(range.location != NSNotFound, "\(old)")
        guard range.location != NSNotFound else { return }
        view.setSelectedRange(range)
        view.insertText(new, replacementRange: range)
    }

    /// The first two of the calls, the way the person wants them.
    func changeTwo() {
        change("call priya dec 3 kickoff", "Dec 3, Priya, kickoff")
        change("call tom dec 9 access", "Dec 9, Tom, access")
    }

    func until(_ what: String, _ condition: () -> Bool) async {
        #expect(await waitInTurns(what, pump: { desk.pump(0.002) }) { condition() }, "\(what): offer \(ext.offer != nil), known \(ext.history.count), busy \(ext.isBusy)")
    }

    func offered(_ what: String = "the offer") async { await until(what) { ext.offer != nil } }

    /// The page was looked at, and there was nothing to say.
    func isQuiet(_ what: String) async {
        await until(what) { !ext.isBusy }
        #expect(ext.offer == nil, "\(what)")
    }

    func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tv.window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        tv.keyDown(with: event)
    }

    func tab() { key(48, "\t") }
    func esc() { key(53, "\u{1B}") }
}

@MainActor
@Suite(.serialized) struct TwicePageTests {
    // MARK: - The offer

    @Test func theRestIsDrawnFirstAndTakenInOneStep() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.change("call priya dec 3 kickoff", "Dec 3, Priya, kickoff")
        await d.isQuiet("one change says nothing")
        d.change("call tom dec 9 access", "Dec 9, Tom, access")
        let before = d.tv.string, steps = d.tv.stepCount, caret = d.tv.selectedRange()
        let look = NSAttributedString(attributedString: try #require(d.tv.textStorage))
        await d.offered()
        let offer = try #require(d.ext.offer)
        #expect(offer.places.map(\.new) == ["Dec 10, Ada, retest", "Dec 11, Sam, script", "Dec 17, Dana, budget"])
        #expect(offer.unsure.count == 1 && d.ext.model.rest == "one left for you")
        #expect(d.ext.model.question == "You changed two. Do these three the same way?" && d.ext.model.button == "Do all three" && d.ext.model.key == "⇥")
        // All of it can be seen, and nothing has changed.
        #expect(Set(offer.places.map(\.new)).isSubset(of: d.ext.drawn) && d.ext.drawn.count { $0 == "suggested" } == 3 && d.ext.drawn.count { $0 == "you did this" } == 2 && d.ext.drawn.contains("you choose"), "\(d.ext.drawn)")
        #expect(d.tv.string == before && d.tv.stepCount == steps && d.tv.textStorage?.isEqual(to: look) == true)
        d.tab()
        #expect(d.tv.string == TwiceDesk.done && d.tv.stepCount == steps + 1 && d.ext.offer == nil && d.ext.overlay == nil)
        #expect(d.tv.selectedRange() == caret, "the caret stays on its words")
        #expect(d.tv.nextStep(undo: true) == "Do the Rest")
        d.desk.time.pass(5)
        #expect(try d.desk.file().contains("Dec 17, Dana, budget"))
        d.tv.undo(nil)
        #expect(d.tv.string == before && d.tv.stepCount == steps)
        await d.isQuiet("not again after an undo")
        d.tv.redo(nil)
        #expect(d.tv.string == TwiceDesk.done)
        d.desk.time.pass(5)
        #expect(try d.desk.file().contains("Dec 17, Dana, budget"))
        await d.isQuiet("nor after a redo")
    }

    @Test func theButtonsDoWhatTheKeysDo() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        await d.offered()
        let overlay = try #require(d.ext.overlay), scroll = try #require(d.tv.enclosingScrollView)
        d.desk.pump(0.05)
        overlay.layoutSubtreeIfNeeded()
        // 36 points above the edge, in the middle, and clicks beside it go to the page.
        #expect(abs(overlay.pill.midX - scroll.bounds.midX) <= 1 && abs(overlay.bounds.maxY - overlay.pill.maxY - 36) <= 1 && abs(overlay.pill.height - 52) <= 1, "\(overlay.pill)")
        #expect(overlay.hitTest(NSPoint(x: 5, y: 5)) == nil)
        d.ext.model.refuse()
        #expect(d.ext.offer == nil && d.tv.window?.firstResponder === d.tv)
        d.change("call ada dec 10 retest", "Dec 10, Ada, retest")
        await d.isQuiet("no is no")
    }

    @Test func escPutsItAwayForTheDayInEveryWindow() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        await d.offered()
        let before = d.tv.string
        d.esc()
        #expect(d.ext.offer == nil && d.tv.string == before)
        d.change("call ada dec 10 retest", "Dec 10, Ada, retest")
        await d.isQuiet("the same day")
        // The Library's page, which is another one.
        guard case .note(let id) = try d.desk.workspace.apply(.createNote(.scratch, text: TwiceDesk.calls)) else { return }
        let other = try d.desk.libraryView(.note(.scratch, id)), second = TwiceExtension(TwiceEnvironment(refusals: d.refusals, takeKey: { KeyChord(key: "tab") }, rest: .milliseconds(5), grace: -.infinity, now: { [day = d.day] in day.date }))
        other.install([second], scroll: try #require(other.enclosingScrollView))
        func twoThere() {
            d.change("call priya dec 3 kickoff", "Dec 3, Priya, kickoff", in: other)
            d.change("call tom dec 9 access", "Dec 9, Tom, access", in: other)
        }
        twoThere()
        await d.until("the other window looked") { !second.isBusy }
        #expect(second.offer == nil)
        // Another day, another answer.
        d.day.date += 86_400
        other.load(TwiceDesk.calls)
        twoThere()
        await d.until("the next day") { second.offer != nil }
    }

    /// The third change makes a wider rule of the two that were declined.
    @Test func noIsNoForAWiderRuleToo() async throws {
        let d = try TwiceDesk("Calls\ncall tom dec 3 kickoff\ncall tom dec 9 access\ncall priya dec 10 retest\ncall ada dec 11 script\ncall tom dec 13 b\ncall tom dec 14 c\n\nAsk the client\nTell the client\nThe client pays\nA client")
        defer { d.close() }
        d.change("call tom dec 3 kickoff", "Dec 3, Tom, kickoff")
        d.change("call tom dec 9 access", "Dec 9, Tom, access")
        await d.offered()
        d.esc()
        d.change("call priya dec 10 retest", "Dec 10, Priya, retest")
        await d.isQuiet("the same wish")
        // Another change is another question.
        d.change("Ask the client", "Ask the customer")
        d.change("Tell the client", "Tell the customer")
        await d.offered("the other one")
        #expect(d.ext.offer?.rule.isAboutLines == false)
        // Written past, it is the same: not again on this page.
        d.change("Calls", "Calls now")
        d.change("The client pays", "The customer pays")
        await d.isQuiet("passed")
    }

    /// A task stays a task, and a link a link, on the real page.
    @Test func tasksAndLinksStayWhole() async throws {
        let d = try TwiceDesk("# Setup\n- owner: Priya\n- due: Friday\n- [ ] call: Tom\n- [x] ask: Ada\n- [[Plan: Q3]] next\n- where: Oslo\n- who: Sam")
        defer { d.close() }
        d.change("owner: Priya", "**owner** Priya")
        d.change("due: Friday", "**due** Friday")
        await d.offered()
        #expect(d.ext.model.rest == "three left for you" && d.ext.drawn.count { $0 == "another kind of line" } == 2 && d.ext.drawn.contains("in a link"), "\(d.ext.drawn)")
        d.tab()
        #expect(d.tv.string == "# Setup\n- **owner** Priya\n- **due** Friday\n- [ ] call: Tom\n- [x] ask: Ada\n- [[Plan: Q3]] next\n- **where** Oslo\n- **who** Sam")
    }

    /// An answer nobody waits for is not worked out to its end.
    @Test func workEndsWhenNobodyWaits() async {
        let waiting = Task { await TwiceExtension.aside { () -> Bool in
            for _ in 0..<20_000 where !Task.isCancelled { usleep(500) }
            return Task.isCancelled
        } }
        waiting.cancel()
        #expect(await waiting.value)
    }

    @Test func whoWritesOnHasPassedIt() async throws {
        let d = try TwiceDesk(TwiceDesk.calls + "\n\nAnd then")
        defer { d.close() }
        d.changeTwo()
        await d.offered()
        // One more by hand, in one of the places: it may say so again.
        d.change("call ada dec 10 retest", "Dec 10, Ada, retest")
        #expect(d.ext.offer == nil)
        await d.offered("with one less")
        #expect(d.ext.offer?.places.count == 2 && d.ext.offer?.done.count == 3)
        d.change("And then", "And then we")
        #expect(d.ext.offer == nil)
        await d.isQuiet("written past")
        d.change("call sam dec 11 script", "Dec 11, Sam, script")
        await d.isQuiet("for this page")
        #expect(d.refusals.today(d.day.date).isEmpty)
    }

    // MARK: - Others on the page

    @Test func anOutsideSaveMovesEverythingAlong() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.change("call priya dec 3 kickoff", "Dec 3, Priya, kickoff")
        d.tv.show(d.tv.string.replacingOccurrences(of: "# Call notes\n", with: "# Call notes\nA line from elsewhere 👍🏽\n\n"), asStep: false)
        d.change("call tom dec 9 access", "Dec 9, Tom, access")
        await d.offered()
        // And once more while it is shown: it is worked out again.
        d.tv.show(d.tv.string.replacingOccurrences(of: "call sam dec 11 script\n", with: "").replacingOccurrences(of: "elsewhere", with: "somewhere else"), asStep: false)
        await d.until("the new places") { d.ext.offer?.places.count == 2 }
        d.tab()
        #expect(d.tv.string == TwiceDesk.done.replacingOccurrences(of: "Dec 11, Sam, script\n", with: "").replacingOccurrences(of: "# Call notes\n", with: "# Call notes\nA line from somewhere else 👍🏽\n\n"))
        // What an AI or another program does teaches it nothing.
        d.tv.load(TwiceDesk.calls)
        d.tv.show(d.tv.string.replacingOccurrences(of: "call priya dec 3 kickoff", with: "Dec 3, Priya, kickoff"), asStep: true)
        d.tv.writeForThem { d.change("call tom dec 9 access", "Dec 9, Tom, access") }
        #expect(d.ext.history.isEmpty)
        d.change("call ada dec 10 retest", "Dec 10, Ada, retest")
        await d.isQuiet("one by hand")
    }

    /// The note is saved by another program right before the key is pressed:
    /// nothing is written over it.
    @Test func aChangeThatArrivesWithTheKeyWins() async throws {
        let d = try TwiceDesk(TwiceDesk.calls + "\n\nand then\n\nbring the badge")
        defer { d.close() }
        d.changeTwo()
        d.desk.time.pass(5)
        await d.offered()
        let outside = try d.desk.file().replacingOccurrences(of: "call ada dec 10 retest", with: "call ada dec 10 retest of both").replacingOccurrences(of: "the badge", with: "the blue badge")
        try d.desk.saveOutside(outside)
        d.ext.take()
        await d.until("the page and the file agree") {
            d.desk.time.pass(1)
            return (try? d.desk.file()) == d.tv.string
        }
        #expect(try d.desk.file().contains("the blue badge"))
        // On the same words the page wins, and the other version stays beside
        // the note, as after any save.
        let folder = d.desk.vault.scratch
        let all = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
        #expect(all.contains { $0.contains("retest of both") }, "the other program's words are still there")
    }

    @Test func anUndoInBetweenTakesTheChangeBack() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        d.tv.undo(nil)
        await d.isQuiet("one is left")
        #expect(d.ext.history.changes(in: d.tv.string as NSString).count == 1)
        d.tv.redo(nil)
        await d.isQuiet("a redo is no wish")
        d.change("call ada dec 10 retest", "Dec 10, Ada, retest")
        await d.offered()
        d.tv.undo(nil)
        #expect(d.ext.offer == nil)
        await d.isQuiet("an undo ends it")
    }

    @Test func anotherNoteKnowsNothingOfThisOne() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        await d.offered()
        d.tv.load(TwiceDesk.calls)
        #expect(d.ext.offer == nil && d.ext.history.isEmpty && d.ext.overlay == nil)
        await d.isQuiet("nothing was changed here")
        d.change("call ada dec 10 retest", "Dec 10, Ada, retest")
        await d.isQuiet("one here and two there")
    }

    @Test func aRenameInBetweenChangesNothing() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        d.desk.time.pass(5)
        await d.offered()
        try d.desk.workspace.apply(.renameNote(.scratch, id: d.desk.note, name: "Calls"))
        d.desk.url = d.desk.vault.scratch.appendingPathComponent("Calls.md")
        if d.ext.offer == nil { await d.offered("after the rename") }
        d.tab()
        d.desk.time.pass(5)
        let file = try d.desk.file()
        #expect(file == d.tv.string && file.contains("Dec 17, Dana, budget"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.desk.vault.scratch.path).filter { $0.hasSuffix(".md") } == ["Calls.md"])
    }

    // MARK: - One thing at a time

    @Test func whileAnAIsChangeWaitsItSaysNothing() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        d.desk.time.pass(5)
        await d.offered()
        try d.desk.ask("t-1", [("budget", "budget and hours")])
        await d.desk.settleHeld()
        #expect(d.tv.held != nil)
        await d.until("it makes room") { d.ext.offer == nil }
        d.change("call ada dec 10 retest", "Dec 10, Ada, retest")
        await d.until("looked") { !d.ext.isBusy }
        #expect(d.ext.offer == nil)
    }

    @Test func theWritersWordsAndTheOfferNeverShowTogether() async throws {
        let w = try WriterDesk(TwiceDesk.calls + "\n\nWe start with ") { transport, _ in transport.reply = { _, _ in "the portal on Monday." } }
        defer { w.close() }
        let ext = TwiceExtension(TwiceEnvironment(refusals: TwiceRefusals(), takeKey: { KeyChord(key: "tab") }, rest: .milliseconds(5), grace: -.infinity))
        w.tv.install([w.ext, ext], scroll: try #require(w.tv.enclosingScrollView))
        func change(_ old: String, _ new: String) {
            let range = (w.tv.string as NSString).range(of: old)
            w.tv.setSelectedRange(range)
            w.tv.insertText(new, replacementRange: range)
        }
        change("call priya dec 3 kickoff", "Dec 3, Priya, kickoff")
        // Faded words are there first: the page waits.
        w.tv.setSelectedRange(NSRange(location: (w.tv.string as NSString).length, length: 0))
        w.desk.type("us", into: w.tv)
        w.tv.keyDown(with: w.key(42, "\\", flags: .option))
        await w.until("the writer") { w.shown != nil }
        #expect(ext.offer == nil && w.tv.hasOffer(besides: ext))
        change("call tom dec 9 access", "Dec 9, Tom, access")
        await w.until("the offer") { ext.offer != nil }
        #expect(w.shown == nil && w.ext.ghost.isHidden)
        // Asked for by hand, or after a step of the caret, it stays away.
        w.tv.keyDown(with: w.key(42, "\\", flags: .option))
        w.tv.setSelectedRange(NSRange(location: 3, length: 0))
        w.desk.pump(0.05)
        #expect(w.shown == nil && ext.offer != nil)
        w.tv.keyDown(with: w.key(48, "\t"))
        #expect(w.tv.string.hasPrefix(TwiceDesk.done) && !w.tv.string.contains("portal"))
    }

    /// Words the person took from the writer are no change by hand.
    @Test func takenWordsTeachNothing() async throws {
        let w = try WriterDesk("Notes\nWe start with ") { transport, _ in transport.reply = { _, _ in "the portal on Monday." } }
        defer { w.close() }
        let ext = TwiceExtension(TwiceEnvironment(refusals: TwiceRefusals(), rest: .milliseconds(5), grace: -.infinity))
        w.tv.install([w.ext, ext], scroll: try #require(w.tv.enclosingScrollView))
        w.tv.keyDown(with: w.key(42, "\\", flags: .option))
        await w.until("the writer") { w.shown != nil }
        w.tv.keyDown(with: w.key(48, "\t"))
        #expect(w.tv.string.contains("portal") && ext.history.isEmpty)
    }

    @Test func aLensAndThePromptBoxHaveTheFootOfThePage() async throws {
        let lens = LensExtension(LensEnvironment(
            hasKey: { false }, client: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: WriterTransport()) },
            model: { "m" }, maxTokens: { nil }, privacy: { WriterExtension.privacy(for: $0) }, cache: LensCache(), rest: 0.05))
        let d = try TwiceDesk(with: [lens]), box = d.desk.controller.prompt
        defer { lens.close(); d.close() }
        d.changeTwo()
        await d.offered()
        // The pointer at the foot of the page doesn't wake the box over it.
        box.pointer(inBand: true)
        #expect(box.phase == .hidden)
        #expect(box.open() && box.phase == .solid && d.ext.offer == nil)
        box.words = "what is "
        box.close()
        #expect(d.tv.window?.firstResponder === d.tv)
        d.tv.setSelectedRange(NSRange(location: 1, length: 0))
        await d.offered("it was no answer")
        // A lens is taken up over it, and it comes back.
        #expect(lens.open() == nil && d.ext.offer == nil && d.ext.overlay == nil)
        await d.until("quiet under the lens") { !d.ext.isBusy }
        #expect(d.ext.offer == nil)
        lens.close()
        d.tv.setSelectedRange(NSRange(location: 2, length: 0))
        await d.offered("after the lens")
        #expect(d.refusals.today(d.day.date).isEmpty)
    }

    // MARK: - The key and the page

    private static let table = "Plan\n\n| Who | What |\n| --- | --- |\n| client one | asks |\n| client two | waits |\n| client three | pays |\n| client four | calls |\n\nEnd"

    /// Tab goes from cell to cell. Whoever changed two of them and goes on
    /// with Tab wants the next cell.
    @Test func tabInATableGoesToTheNextCell() async throws {
        let d = try TwiceDesk(Self.table)
        defer { d.close() }
        d.change("client one", "customer one")
        d.change("client two", "customer two")
        let before = d.tv.string, caret = d.tv.selectedRange().location
        #expect(d.tv.quiet.tables.cell(from: caret, forward: true) != nil, "the caret is in a cell")
        await d.offered()
        // The button doesn't name a key that does something else.
        #expect(d.ext.model.key.isEmpty && d.ext.model.spokenKey.isEmpty)
        d.tab()
        #expect(d.tv.string == before, "the rest of the page was changed: \(d.tv.string.debugDescription)")
        #expect(d.tv.selectedRange().location > caret)
        // It waits, and out of the table the key takes it.
        #expect(d.ext.offer != nil)
        d.tv.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(d.ext.model.key == "⇥")
        d.tab()
        #expect(d.ext.offer == nil && !d.tv.string.contains("client"))
    }

    /// The same, and only the last of a few Tabs comes after the offer.
    @Test func tabbingThroughCellsIsNoYes() async throws {
        let d = try TwiceDesk(Self.table)
        defer { d.close() }
        d.change("client one", "customer one")
        d.tab()
        d.tab()
        d.change("client two", "customer two")
        d.tab()
        let before = d.tv.string
        #expect(before.contains("client three"))
        await d.offered()
        d.tab()
        #expect(d.tv.string == before, "\(d.tv.string.debugDescription)")
    }

    /// A list line that has nothing to do with the offer is indented.
    @Test func tabOnAnotherListLineIndentsIt() async throws {
        let d = try TwiceDesk("ask the client\ntell the client\nthe client pays\na client\n\n- one\n- two")
        defer { d.close() }
        d.change("ask the client", "ask the customer")
        d.change("tell the client", "tell the customer")
        d.tv.setSelectedRange(NSRange(location: (d.tv.string as NSString).length, length: 0))
        await d.offered()
        #expect(d.ext.model.key.isEmpty)
        d.tab()
        #expect(d.tv.string.hasSuffix("- one\n  - two") && d.tv.string.contains("the client pays"), "\(d.tv.string.debugDescription)")
    }

    @Test func codeInAListItemStaysCode() async throws {
        let d = try TwiceDesk("ask the client\ntell the client\nthe client pays\na client\n- install\n    ```sh\n    npm run client\n    ```\nsee [our page][client] and more[^client]\n\n[client]: https://a.example\n[^client]: x")
        defer { d.close() }
        d.change("ask the client", "ask the customer")
        d.change("tell the client", "tell the customer")
        await d.offered()
        d.tab()
        #expect(d.tv.string.contains("the customer pays\na customer") && d.tv.string.contains("npm run client"))
        #expect(d.tv.string.contains("[our page][client]"))
        #expect(d.tv.string.contains("more[^client]"))
    }

    /// Another key than ⇥ is nobody else's, and Vim has no cells to go to.
    @Test func anotherKeyTakesItAnywhere() async throws {
        let d = try TwiceDesk(Self.table)
        defer { d.close() }
        d.tv.setVim(on: true)
        d.key(53, "\u{1B}")
        d.change("client one", "customer one")
        d.change("client two", "customer two")
        await d.offered()
        #expect(d.tv.vim?.engine.mode == .normal && d.ext.model.key == "⇥")
        d.tab()
        #expect(d.ext.offer == nil && !d.tv.string.contains("client"))
        let e = try Desk(Self.table), view = try e.overlayView(), ext = TwiceExtension(TwiceEnvironment(refusals: TwiceRefusals(), takeKey: { KeyChord(option: true, key: "tab") }, rest: .milliseconds(5), grace: -.infinity))
        defer { e.close() }
        view.install([ext], scroll: try #require(view.enclosingScrollView))
        d.change("client one", "customer one", in: view)
        d.change("client two", "customer two", in: view)
        await d.until("the other key") { ext.offer != nil }
        #expect(ext.model.key == KeyChord(option: true, key: "tab").display)
    }

    // MARK: - Vim and input methods

    @Test func vimsChangesCountAndItsKeysStayItsOwn() async throws {
        let d = try TwiceDesk("Ask the client today\nThe client pays\nWhat the client wants\nTell the client\nEnd")
        defer { d.close() }
        let board = NSPasteboard(name: NSPasteboard.Name("context-vim-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        d.tv.setVim(on: true)
        d.tv.vim?.pasteboard = board
        func send(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: d.tv.window).map(d.tv.keyDown) } }
        send("<Esc>gg/client<CR>cwcustomer<Esc>n.")
        #expect(d.tv.string.hasPrefix("Ask the customer today\nThe customer pays\n"))
        await d.offered()
        #expect(d.ext.offer?.places.count == 2)
        // In Insert mode Esc leaves that mode. In Normal mode it puts the offer away.
        send("i")
        #expect(d.ext.offer != nil)
        send("<Esc>")
        #expect(d.tv.vim?.engine.mode == .normal && d.ext.offer != nil)
        // In the middle of a command the key belongs to the command.
        send("d")
        #expect(d.tv.vim?.isMidCommand == true)
        send("<Esc>")
        #expect(d.ext.offer != nil)
        let before = d.tv.string
        send("<Tab>")
        #expect(!d.tv.string.contains("client") && d.ext.offer == nil)
        send("u")
        #expect(d.tv.string == before)
        d.tv.load(before.replacingOccurrences(of: "customer", with: "client"))
        send("<Esc>gg/client<CR>cwcustomer<Esc>n.")
        await d.offered("again")
        send("<Esc>")
        #expect(d.ext.offer == nil && d.tv.string == before)
    }

    @Test func aHalfWrittenWordHasTheKeys() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        await d.offered()
        d.tv.setSelectedRange(NSRange(location: 6, length: 0))
        d.tv.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await d.until("it goes") { d.ext.offer == nil }
        await d.until("and stays away") { !d.ext.isBusy }
        #expect(d.ext.offer == nil && d.tv.hasMarkedText())
        d.tv.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!d.tv.hasMarkedText())
        // Words put in by an input method are the person's as any other.
        let e = try TwiceDesk("a 見る\nb 見る\nc 見る\nd 見る")
        defer { e.close() }
        for line in 0..<2 {
            let range = (e.tv.string as NSString).range(of: "見る")
            e.tv.setSelectedRange(range)
            e.tv.setMarkedText("みす", selectedRange: NSRange(location: 2, length: 0), replacementRange: range)
            e.tv.insertText("見せる", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.tv.string.components(separatedBy: "\n")[line].hasSuffix("見せる"))
        }
        #expect(e.ext.history.count == 2)
    }

    // MARK: - What is drawn

    @Test func wordsInALineAndInADrawnTable() async throws {
        let long = "a very long cell that has to go on in a second row and maybe in a third one because nobody made it any shorter for the client who asked"
        let d = try TwiceDesk("Words\nAsk the client today\nThe client pays\nWhat the client wants, says the client\nSee `client` and Client\n\n| Who | What |\n| --- | --- |\n| the client | \(long) |\n| Tom | the client |\n\nEnd", size: NSSize(width: 760, height: 700))
        defer { d.close() }
        d.change("Ask the client", "Ask the customer")
        d.change("The client", "The customer")
        d.tv.setSelectedRange(NSRange(location: 0, length: 0))
        await d.offered()
        d.desk.pump(0.1)
        let offer = try #require(d.ext.offer)
        #expect(offer.places.count == 5 && offer.unsure.map(\.why) == [.inCode, .otherCase])
        #expect(d.ext.drawn.count { $0 == "customer" } == 5 && d.ext.drawn.contains("in code") && d.ext.drawn.contains("other capitals"), "\(d.ext.drawn)")
        // Every box is where a click on it finds the word.
        for place in offer.places {
            let boxes = TwiceCanvas.boxes(of: place.range, d.tv), box = try #require(boxes.first)
            #expect(boxes.count == 1 && box.width > 20 && box.height > 5, "\(place.range) \(boxes)")
            let near = d.tv.characterIndexForInsertion(at: NSPoint(x: box.minX + 2, y: box.midY))
            let hit = d.tv.quiet.tables.hit(at: NSPoint(x: box.minX + 2, y: box.midY), near: near)
            #expect((hit?.isDrawn == true ? hit?.letter : near) == place.range.location, "\(place.range) at \(box)")
        }
        d.tab()
        #expect(d.tv.string.contains("| the customer | \(long.replacingOccurrences(of: "client", with: "customer")) |\n| Tom | the customer |") && d.tv.string.contains("`client` and Client"))
    }

    /// As on the board: old words left, new ones in the second column, also
    /// on the lines that say the new ones already.
    @Test func bothColumnsAreTheSameOnEveryRow() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        d.changeTwo()
        await d.offered()
        d.desk.pump(0.1)
        #expect(Array(d.ext.drawn.prefix(6)) == ["call priya dec 3 kickoff", "you did this", "Dec 3, Priya, kickoff", "call tom dec 9 access", "you did this", "Dec 9, Tom, access"], "\(d.ext.drawn)")
        // Selected words are seen as the page has them.
        d.tv.setSelectedRange((d.tv.string as NSString).range(of: "Dec 3, Priya"))
        #expect(d.ext.offer != nil && !d.ext.drawn.contains("Dec 3, Priya, kickoff") && d.ext.drawn.contains("Dec 9, Tom, access"))
    }

    /// In any window it is said that some are left, or out of sight.
    @Test func theNarrowBarStillSaysWhatIsLeft() throws {
        _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer { _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false)) }
        let model = TwiceBarModel()
        (model.question, model.rest, model.button, model.key) = ("You changed two. Do these ten the same way?", "three left for you \u{B7} four out of sight", "Do all ten", "⇥")
        for width in [900.0, 640, 560, 420, 360] {
            let host = NSHostingView(rootView: TwiceBar(model: model))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 120)
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let found = Self.identifiers(host)
            #expect(found.isSuperset(of: ["twice.rest", "twice.refuse", "twice.take"]), "\(width): \(found)")
            #expect(found.contains("twice.question") == (width >= 640), "\(width): \(found)")
        }
    }

    private static func identifiers(_ root: NSView) -> Set<String> {
        var out = Set<String>(), seen = Set<ObjectIdentifier>()
        func ask(_ object: NSObject, _ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        func walk(_ object: Any) {
            guard let object = object as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            if let name = ask(object, "accessibilityIdentifier") as? String { out.insert(name) }
            (ask(object, "accessibilityChildren") as? [Any])?.forEach(walk)
            (object as? NSView)?.subviews.forEach(walk)
        }
        walk(root)
        return out
    }

    /// Scrolled away it is still said how many there are, and nothing is
    /// drawn for what can't be seen.
    @Test func whatIsOutOfSightIsCounted() async throws {
        let far = String(repeating: "Nothing to see here.\n", count: 200)
        let d = try TwiceDesk("the client a\nthe client b\nthe client c\n\(far)the client d\nthe client e", size: NSSize(width: 900, height: 600))
        defer { d.close() }
        d.change("the client a", "the customer a")
        d.change("the client b", "the customer b")
        await d.offered()
        d.desk.pump(0.1)
        #expect(d.ext.model.rest == "two out of sight" && d.ext.drawn.count { $0 == "customer" } == 1)
        d.tv.scrollRangeToVisible(NSRange(location: (d.tv.string as NSString).length, length: 0))
        await d.until("the end of the page") { d.ext.model.rest == "one out of sight" }
        #expect(d.ext.offer != nil && d.ext.drawn.count { $0 == "customer" } == 2)
        // How far down the window a line is that doesn't change. Its place on
        // the page is a guess that gets better.
        func height() throws -> CGFloat { try #require(d.tv.top(of: (d.tv.string as NSString).range(of: "here.\nthe c").location)) - #require(d.tv.enclosingScrollView).contentView.bounds.minY }
        let place = try height()
        d.tab()
        d.desk.pump(0.1)
        #expect(!d.tv.string.contains("client"))
        #expect(try abs(height() - place) < 2, "the page stands still")
    }

    @Test func theNewWordsCanBeReadInEveryTheme() {
        func light(_ color: NSColor) -> CGFloat {
            guard let c = color.usingColorSpace(.sRGB) else { return 0 }
            func part(_ x: CGFloat) -> CGFloat { x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * part(c.redComponent) + 0.7152 * part(c.greenComponent) + 0.0722 * part(c.blueComponent)
        }
        for theme in ColorTheme.allCases {
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                let dark = !theme.followsSystem || name == .darkAqua
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    let words = light(TwiceCanvas.newWords(in: theme)), ground = light(ContextTheme.resolved(.window, in: theme, dark: dark))
                    #expect((max(words, ground) + 0.05) / (min(words, ground) + 0.05) >= 4.5, "\(theme) \(name)")
                }
            }
        }
    }

    // MARK: - Left alone

    @Test func codeFilesAndPlainTypingAskNothing() async throws {
        let d = try TwiceDesk(String(repeating: "A line of a long note about the client.\n", count: 3_000))
        defer { d.close() }
        d.desk.type("one two three client client ", into: d.tv)
        await d.isQuiet("only new words")
        #expect(d.ext.reads == 0, "the page was never read")
        #expect(d.ext.history.count <= 1)
    }

    /// What a key costs here in a note of 12,000 lines, in processor time and
    /// with as many lines known as it ever keeps: far too little to feel.
    @Test func aKeyCostsNextToNothingInALongNote() throws {
        let d = try TwiceDesk((0..<12_000).map { "\($0) a line with the client in it" }.joined(separator: "\n"))
        defer { d.close() }
        let text = try #require(d.tv.textStorage).mutableString
        var starts: [Int] = [], at = 0
        for _ in 0..<40 { starts.append(at); at = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0))) }
        func hand(_ start: Int) { d.ext.textChanged(edit: TextEdit(changes: [.init(at: start, old: Array("x".utf16), new: [text.character(at: start)])]), by: .hand) }
        starts.forEach(hand)
        #expect(d.ext.history.count == HandHistory.most)
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for turn in 0..<1_000 {
            hand(starts[turn % 40])
            d.ext.selectionChanged(NSRange(location: starts[turn % 40], length: 0))
        }
        let each = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
        print("TWICE \(String(format: "%.3f", each)) ms of processor time for a key")
        #expect(each < 1)
    }

    /// Random pages, edits by hand and from elsewhere, undo. What the page
    /// must say after a yes is worked out here with plain string calls, line
    /// by line; and ⌘Z must give back every letter.
    @Test(arguments: 0..<24) func aYesDoesExactlyTheRest(seed: Int) async throws {
        var dice = PageDice(seed)
        let names = ["priya", "tom", "ada", "sam", "dana", "zoë"], things = ["kickoff", "access", "jump box", "retest 👍🏽"]
        let isDates = seed % 2 == 0
        func line() -> String {
            let name = names.randomElement(using: &dice)!, thing = things.randomElement(using: &dice)!
            return switch Int.random(in: 0..<5, using: &dice) {
            case 0: "\(name) knows about the \(thing)"
            case 1: isDates ? "ratio 13/40 for \(name)" : "`vpn` for \(name)"
            default: isDates ? "\(Int.random(in: 1...12, using: &dice))/\(Int.random(in: 13...28, using: &dice)) \(thing)" : "\(name) wants vpn for \(thing)"
            }
        }
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        func wanted(_ line: String) -> String {
            guard isDates else { return line.contains("wants vpn") ? line.replacingOccurrences(of: "vpn", with: "the portal") : line }
            let head = line.prefix { $0 != " " }.split(separator: "/").compactMap { Int($0) }
            guard head.count == 2, (1...12).contains(head[0]) else { return line }
            return "\(months[head[0] - 1]) \(head[1])" + line.drop { $0 != " " }
        }
        var lines = (0..<14).map { _ in line() }
        let d = try TwiceDesk("Title\n" + lines.joined(separator: "\n"))
        defer { d.close() }
        func offset(_ index: Int) -> Int { ("Title\n" + lines[..<index].map { $0 + "\n" }.joined()).utf16.count }
        var byHand = 0
        for _ in 0..<Int.random(in: 4...8, using: &dice) {
            let open = lines.indices.filter { wanted(lines[$0]) != lines[$0] }
            switch Int.random(in: 0..<6, using: &dice) {
            case 0:
                // Another program puts a line in, or takes one away.
                if Bool.random(using: &dice) || lines.count < 6 { lines.insert(line(), at: Int.random(in: 0...lines.count, using: &dice)) } else { lines.remove(at: Int.random(in: 0..<lines.count, using: &dice)) }
                d.tv.show("Title\n" + lines.joined(separator: "\n"), asStep: false)
            default:
                guard let index = open.randomElement(using: &dice) else { continue }
                let new = wanted(lines[index])
                let (from, to) = isDates ? (String(lines[index].prefix { $0 != " " }), new.components(separatedBy: " ").prefix(2).joined(separator: " ")) : ("vpn", "the portal")
                let within = (lines[index] as NSString).range(of: from)
                d.tv.setSelectedRange(NSRange(location: offset(index) + within.location, length: within.length))
                d.tv.insertText(to, replacementRange: d.tv.selectedRange())
                lines[index] = new
                byHand += 1
            }
            #expect(d.tv.string == "Title\n" + lines.joined(separator: "\n"), "seed \(seed)")
        }
        await d.until("looked") { !d.ext.isBusy }
        let before = d.tv.string
        guard let offer = d.ext.offer else {
            let left = lines.count { wanted($0) != $0 }
            #expect(byHand < 2 || left < 2 || d.ext.history.changes(in: before as NSString).count < 2, "seed \(seed), \(left) left:\n\(before)")
            return
        }
        d.tab()
        #expect(d.tv.string == "Title\n" + lines.map(wanted).joined(separator: "\n"), "seed \(seed): \(offer.rule.key)")
        d.tv.undo(nil)
        #expect(Array(d.tv.string.utf16) == Array(before.utf16))
    }
}

private struct PageDice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed + 7) &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}
