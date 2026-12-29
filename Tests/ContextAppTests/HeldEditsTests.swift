import AppKit
@testable import ContextApp
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What an AI holds, shown and decided in the page. The one hard rule is in
/// every test: a held word is never in the text or in the file.
@MainActor
@Suite(.serialized) struct HeldEditsTests {
    static let sample = "Sample note\nThe reset link never expires. Say so first.\n- ask about scope\nlast line of the note\n"

    func press(_ action: Selector, _ tv: ContextTextView) -> Bool {
        let item = EditMenu.make().items.first { $0.action == action }
        guard let item, tv.validateMenuItem(item) else { return false }
        return NSApplication.shared.sendAction(action, to: tv, from: item)
    }

    let next = #selector(ContextTextView.nextHeldChange(_:)), previous = #selector(ContextTextView.previousHeldChange(_:))
    let keep = #selector(ContextTextView.keepHeldChange(_:)), undo = #selector(ContextTextView.undoHeldChange(_:))

    func chips(_ tv: ContextTextView) -> [HeldChip] {
        tv.subviews.compactMap { $0 as? HeldChip }.filter { !$0.isHidden }.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }

    /// No chip lies on a line of the text, or on another chip.
    func expectRoom(_ tv: ContextTextView, _ comment: Comment = "") {
        var lines: [NSRect] = []
        // TextKit lays out what it hasn't yet, as scrolling would, and moves
        // paragraphs it had guessed at. No layout is asked of the view: the
        // chips find their own way on the turns of the run loop.
        if let layout = tv.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        for _ in 0..<5 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        tv.textLayoutManager?.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                lines.append(line.typographicBounds.offsetBy(dx: fragment.layoutFragmentFrame.minX + tv.textContainerOrigin.x, dy: fragment.layoutFragmentFrame.minY + tv.textContainerOrigin.y))
            }
            return true
        }
        let chips = chips(tv)
        for (i, chip) in chips.enumerated() {
            #expect(chip.frame.maxY <= tv.frame.maxY + 0.5 && chip.frame.maxX <= tv.frame.maxX - tv.textContainerOrigin.x + 1, "\(chip.frame) \(tv.frame) \(comment)")
            #expect(!chips.dropFirst(i + 1).contains { $0.frame.insetBy(dx: 1, dy: 1).intersects(chip.frame) }, comment)
            // Either in a line's own height, or off every line.
            let onLine = lines.contains { abs($0.midY - chip.frame.midY) < 6 && chip.frame.height < 45 }
            #expect(onLine || !lines.contains { $0.insetBy(dx: 0, dy: 2).intersects(chip.frame) }, comment)
        }
    }

    // MARK: - Shown, and nowhere else

    @Test func aHeldChangeShowsAndIsNotInTheText() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        #expect(tv.held == nil)
        #expect(!(tv.textContentStorage?.delegate is EditorHeld) && !(tv.textLayoutManager?.delegate is EditorHeld))
        try desk.ask("t-a", agent: "Sample Agent", [("link never expires", "link is good for an hour"), ("about scope", "about scope and dates")])
        await desk.settleHeld()

        #expect(tv.held?.marks.map(\.oldText) == ["never expires", ""])
        #expect(tv.held?.marks.map(\.new) == ["is good for an hour", " and dates"])
        #expect(chips(tv).count == 2)
        expectRoom(tv)
        #expect(tv.heldPage?.waiting == .init(agent: "Sample Agent", changes: 2, notes: 1))

        #expect(tv.string == Self.sample)
        #expect(tv.accessibilityValue() as? String == Self.sample)
        let board = NSPasteboard(name: .init("context-held-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
        tv.writeSelection(to: board, types: tv.writablePasteboardTypes)
        #expect(board.string(forType: .string) == Self.sample)
        tv.textStorage?.enumerateAttributes(in: NSRange(location: 0, length: tv.textStorage?.length ?? 0)) { attributes, _, _ in
            #expect(attributes[.attachment] == nil && attributes[.strikethroughStyle] == nil)
        }

        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        desk.type("more", into: tv)
        desk.controller.openNotes.save()
        #expect(try desk.file() == Self.sample + "more")
        #expect(chips(tv).count == 2)
    }

    /// Where the new words are drawn is where the text left room for them.
    @Test func theChipIsInTheGap() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        try desk.ask("t-a", [("never expires", "is good for an hour"), ("ask about scope", "ask about scope or dates"), ("last line of the note", "one\ntwo\nthree")])
        await desk.settleHeld()
        // A gap made for another font is made again before its chip shows.
        let until = Date().addingTimeInterval(60)
        while chips(tv).count < 2, Date() < until { desk.pump(0.02) }
        let text = tv.string as NSString, words = text.range(of: "never expires")
        func x(_ index: Int) -> CGFloat { tv.window?.convertFromScreen(tv.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)).minX ?? 0 }
        let chip = try #require(chips(tv).first), left = tv.convert(chip.frame, to: nil).minX
        #expect(abs(x(NSMaxRange(words)) - left) < 1)
        #expect(x(NSMaxRange(words) + 1) - left > chip.width - 1)
        // The other is below its line, on the page.
        let below = try #require(chips(tv).last)
        #expect(below.frame.height > 40)
        expectRoom(tv)
        // The rest of the text goes on below it, at another width too.
        for width in [380.0, 330, 900, 640] {
            tv.window?.setContentSize(NSSize(width: width, height: 480))
            await desk.settleHeld()
            desk.pump(0.05)
            await desk.settleHeld()
            expectRoom(tv, "\(width)")
        }
        // The caret passes from one side of the gap to the other in one step.
        tv.setSelectedRange(NSRange(location: NSMaxRange(words), length: 0))
        tv.moveRight(nil)
        #expect(tv.selectedRange().location == NSMaxRange(words) + 1)
    }

    /// The room is made when TextKit asks for the paragraph; if the font is
    /// another one when the chip is placed, the room is made again and the
    /// chip never lies on the words behind it.
    @Test func aGapMadeForAnotherFontIsMadeAgain() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        // Room for the chip in its line at any text size: other tests change
        // the shared one while this one waits.
        tv.window?.setContentSize(NSSize(width: 1180, height: 480))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        try desk.ask("t-a", [("never expires", "is good for an hour")])
        await desk.settleHeld()
        let until = Date().addingTimeInterval(60)
        while chips(tv).isEmpty, Date() < until { desk.pump(0.02) }
        let chip = try #require(chips(tv).first)
        // The room was made for another width, as a restyle or a resize between
        // the paragraph and the placing would leave it.
        let held = try #require(tv.held)
        held.roomFor[chip.mark.key] = chip.width - 9
        held.placeChips()
        #expect(chip.isHidden, "not shown on words while the room is too narrow")
        let again = Date().addingTimeInterval(60)
        while chip.isHidden, Date() < again { desk.pump(0.02) }
        let text = tv.string as NSString, end = NSMaxRange(text.range(of: "never expires"))
        func x(_ index: Int) -> CGFloat { tv.window?.convertFromScreen(tv.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)).minX ?? 0 }
        #expect(!chip.isHidden)
        #expect(abs(x(end) - tv.convert(chip.frame, to: nil).minX) < 1)
        #expect(x(end + 1) - x(end) > chip.width - 1)
    }

    /// While an input method has marked text the page must not be touched, and
    /// a gap that is too narrow must not keep the run loop busy: it waits for
    /// the end of the composing and is then made again.
    @Test func aStaleGapWaitsForTheInputMethodWithoutSpinning() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        // Room for the chip in its line at any text size: other tests change
        // the shared one while this one waits.
        tv.window?.setContentSize(NSSize(width: 1180, height: 480))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        try desk.ask("t-a", [("never expires", "is good for an hour")])
        await desk.settleHeld()
        let until = Date().addingTimeInterval(60)
        while chips(tv).isEmpty, Date() < until { desk.pump(0.02) }
        let chip = try #require(chips(tv).first)
        let held = try #require(tv.held)
        // Composing at the end of the page, away from the chip.
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: tv.selectedRange())
        #expect(tv.hasMarkedText())
        held.roomFor[chip.mark.key] = chip.width - 9
        let before = held.roomRedraws
        held.placeChips()
        desk.pump(0.5)
        #expect(held.roomRedraws == before, "nothing is sent again while the input method composes")
        #expect(chip.isHidden)
        tv.unmarkText()
        let again = Date().addingTimeInterval(60)
        while chip.isHidden, Date() < again { desk.pump(0.02) }
        #expect(!chip.isHidden, "made again once the composing is over")
    }

    @Test func aGapForAMarkThatIsGoneIsForgotten() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("never expires", "is good for an hour")])
        await desk.settleHeld()
        let held = try #require(tv.held)
        held.roomFor[HeldKey(turn: "gone", change: 7)] = 40
        held.roomFor[HeldKey(turn: "gone", change: 8)] = 40
        held.placeChips()
        #expect(held.roomFor.keys.allSatisfy { $0.turn != "gone" })
    }

    @Test func whatDiffersIsShownInOnePiece() {
        func mark(_ text: String, _ find: String, _ replace: String) -> HeldMark {
            let text = text as NSString
            return HeldMark(AgentMark(turn: "t", agent: "a", change: 0, why: "", range: text.range(of: find), named: text.range(of: find), replacement: replace, isConflicted: false), agent: "a", in: text)
        }
        let same = mark("one two three four", "one two three four", "one 2 three 4")
        #expect((same.oldText, same.new) == ("two three four", "2 three 4"))
        #expect(same.old == NSRange(location: 4, length: 14) && same.whole == NSRange(location: 0, length: 18))
        // A line that comes in belongs to the line above it.
        let line = mark("one\ntwo\n", "one\ntwo", "one\nnew\ntwo")
        #expect((line.old, line.new) == (NSRange(location: 3, length: 0), "\nnew"))
        // At the top there is none above.
        let top = mark("one\ntwo\n", "one", "new\none")
        #expect((top.oldText, top.new) == ("one", "new\none"))
        let gone = mark("one two three", "one two", "one")
        #expect((gone.oldText, gone.new) == (" two", ""))
        // Never half a character.
        let face = mark("a 👍🏽 b", "a 👍🏽 b", "a 👍 b")
        #expect(face.old == ("a 👍🏽 b" as NSString).range(of: "👍🏽") && face.new == "👍")
    }

    /// An AI can't hide what it would write.
    @Test func hiddenCharactersAreNamed() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", agent: "Sample Agent", [("scope", "sc\u{202E}ope")])
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting?.agent == "Sample Agent")
        #expect(chips(tv).first?.accessibilityLabel()?.contains("\u{202E}") == false)
    }

    // MARK: - Deciding

    @Test func keepOneIsOneStepAndTheEngineFollowsIt() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("x", into: tv)
        try desk.ask("t-a", [("never expires", "expires"), ("scope", "dates")])
        await desk.settleHeld()
        #expect(press(next, tv))
        #expect(tv.heldPage?.chosen == HeldKey(turn: "t-a", change: 0))
        #expect(chips(tv).first?.isChosen == true)
        #expect(press(keep, tv))
        let kept = (Self.sample + "x").replacingOccurrences(of: "never expires", with: "expires")
        #expect(tv.string == kept)
        #expect(try desk.file() == kept)
        #expect(tv.nextStep(undo: true) == "AI Edit")
        // Quickly on to the other, before anything was read again.
        #expect(tv.held?.marks.count == 1)
        tv.heldPage?.undo(HeldKey(turn: "t-a", change: 1))
        #expect(tv.heldPage?.said == nil)
        #expect(tv.held == nil && tv.heldPage?.waiting == nil)
        await desk.settleHeld()
        #expect(tv.held == nil)
        #expect(tv.string == kept)
        #expect(try desk.workspace.agentTurn("t-a")?.changes.map(\.state) == [.kept, .dropped])
        // ⌘Z is one step for the AI's words and one for the person's.
        tv.undo(nil)
        #expect(tv.string == Self.sample + "x")
        tv.undo(nil)
        #expect(tv.string == Self.sample)
    }

    /// Undo and Keep are there under the pointer. The words of a change let
    /// clicks through to the page.
    @Test func keepWithTheMouse() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView(), window = try #require(tv.window)
        try desk.ask("t-a", [("never expires", "expires soon")])
        await desk.settleHeld()
        let chip = try #require(chips(tv).first)
        let held = try #require(tv.held), over = NSPoint(x: chip.frame.minX + 8, y: chip.frame.midY)
        held.point(at: over)
        let flag = try #require(chip.flag), buttons = flag.subviews.compactMap { $0 as? NSButton }
        #expect(flag.isOpen && !flag.isHidden && buttons.count == 2 && buttons.filter(\.isHidden).isEmpty)
        #expect(chip.hitTest(over) == nil)
        // The way from the words to the buttons doesn't close them.
        flag.layoutSubtreeIfNeeded()
        let keep = try #require(buttons.first { $0.title == "Keep" }), press = tv.convert(NSPoint(x: keep.frame.midX, y: keep.frame.midY), from: flag)
        held.point(at: NSPoint(x: flag.frame.minX + 4, y: chip.frame.minY + 1))
        held.point(at: press)
        #expect(flag.isOpen && flag.hitTest(press) === keep)
        #expect(buttons.allSatisfy { flag.bounds.contains($0.frame) })
        #expect(tv.bounds.contains(flag.frame))
        held.point(at: nil)
        #expect(!flag.isOpen && buttons.filter(\.isHidden).count == 2 && flag.hitTest(press) == nil)
        held.point(at: over)
        let caret = tv.selectedRange()
        // `performClick` can end the whole test run; see WhiteboardInputTests.
        keep.sendAction(keep.action, to: keep.target)
        #expect(try desk.file().contains("link expires soon."))
        #expect(window.firstResponder === tv && tv.selectedRange().location == caret.location - 1)
    }

    @Test func aKeptChangeTakenBackWaitsAgain() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("never expires", "expires")])
        await desk.settleHeld()
        tv.heldPage?.keep()
        await desk.settleHeld()
        #expect(tv.held == nil)
        tv.undo(nil)
        desk.controller.openNotes.save()
        desk.controller.openNotes.held.hear([try #require(desk.vault.relativePath(of: desk.url))])
        await desk.settleHeld()
        #expect(chips(tv).count == 1)
        #expect(tv.string == Self.sample)
    }

    @Test(arguments: [true, false]) func aTurnOverTwoNotes(isKept: Bool) async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "Other note\nalpha\n")) else { return }
        desk.workspace.store(for: .scratch).flush()
        let other = try #require(desk.workspace.store(for: .scratch).file(id: id)?.url)
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("scope", "dates")])
        try desk.ask("t-a", in: try #require(desk.vault.relativePath(of: other)), [("alpha", "bravo")])
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting == .init(agent: "sample-agent", changes: 2, notes: 2))
        #expect(HeldRow.count(.init(agent: "", changes: 2, notes: 2)) == "2 changes in 2 notes")
        #expect(press(isKept ? keep : undo, tv))
        #expect(try desk.file().contains("dates") == isKept)
        #expect(try String(contentsOf: other, encoding: .utf8).contains("bravo") == isKept)
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting == nil)
        #expect(!press(keep, tv))
    }

    /// Something that came in since the last look is not decided with it.
    @Test func whatWasNotOnScreenIsNotKept() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("scope", "dates")])
        await desk.settleHeld()
        try desk.ask("t-a", [("never", "always")])
        tv.heldPage?.keepTurn()
        #expect(try desk.file() == Self.sample)
        #expect(tv.heldPage?.said?.contains("Something new") == true)
        await desk.settleHeld()
        #expect(chips(tv).count == 2)
        tv.heldPage?.keepTurn()
        #expect(try desk.file().contains("always") && desk.file().contains("dates"))
        desk.time.pass(6)
        #expect(tv.heldPage?.said == nil)
    }

    @Test func aConflictInAnotherNoteLeadsToTheWindow() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "Other note\nalpha\n")) else { return }
        desk.workspace.store(for: .scratch).flush()
        let other = try #require(desk.workspace.store(for: .scratch).file(id: id)?.url)
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("scope", "dates")])
        try desk.ask("t-a", in: try #require(desk.vault.relativePath(of: other)), [("alpha", "bravo")])
        try desk.saveOutside("Other note\nalphabet\n", to: other)
        await desk.settleHeld()
        var shown: [String] = []
        desk.controller.openNotes.held.showHistory = { shown.append($0) }
        tv.heldPage?.keepTurn()
        #expect(shown == ["t-a"])
        #expect(try desk.file().contains("dates"))
        #expect(try String(contentsOf: other, encoding: .utf8) == "Other note\nalphabet\n")
    }

    @Test func theKeysAreInTheMenuAndClashWithNothing() {
        let menu = ContextAppDelegate().buildMenu()
        var all: [NSMenuItem] = []
        func collect(_ item: NSMenuItem) { all.append(item); item.submenu?.items.forEach(collect) }
        menu.items.forEach(collect)
        for action in EditMenu.heldActions {
            let item = all.first { $0.action == action }
            #expect(item?.keyEquivalentModifierMask == [.command, .option] && item?.keyEquivalent.isEmpty == false)
            #expect(all.count { $0.keyEquivalent == item?.keyEquivalent && $0.keyEquivalentModifierMask == [.command, .option] } == 1)
        }
    }

    // MARK: - Saved right away

    @Test func aSavedChangeIsMarkedForAMomentAndTakenBackAsATurn() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("x", into: tv)
        desk.controller.openNotes.save()
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        try desk.ask("t-a", agent: "Sample Agent", [("never expires", "expires"), ("scope", "dates")], saving: .rightAway)
        desk.controller.openNotes.checkFiles()
        await desk.settleHeld()
        #expect(tv.string.contains("dates") && tv.heldPage?.savedBy == "Sample Agent")
        #expect(tv.held?.saved.map { (tv.string as NSString).substring(with: $0) } == ["expires", "dates"])
        #expect(tv.stepCount == 1)
        // Typing goes on, and the marks stay on their words.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        desk.type("y", into: tv)
        await desk.settleHeld()
        #expect(tv.held?.saved.map { (tv.string as NSString).substring(with: $0) } == ["expires", "dates"])
        tv.heldPage?.undoSaved()
        #expect(tv.string == "y" + Self.sample + "x")
        #expect(try desk.file() == "y" + Self.sample + "x")
        #expect(tv.heldPage?.savedBy == nil)
        // The person's steps are theirs alone.
        #expect(tv.stepCount == 2)
        tv.undo(nil)
        tv.undo(nil)
        #expect(tv.string == Self.sample)
    }

    @Test func aBusyTurnCanBeUndoneOnTheNextPress() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView(), held = try #require(tv.heldPage)
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        try desk.ask("t-a", [("scope", "dates")], saving: .rightAway)
        desk.controller.openNotes.checkFiles()
        await desk.settleHeld()
        try #require(held.savedBy != nil)
        try TurnFiles(vault: desk.vault).locked { held.undoSaved() }
        #expect(held.said != nil && held.savedBy != nil && tv.string.contains("dates"))
        await desk.settleHeld()
        held.undoSaved()
        #expect(tv.string == Self.sample && held.savedBy == nil)
        #expect(try desk.file() == Self.sample)
    }

    @Test func aPrivateSaveLosesItsMarksEvenWhileUndoWasAvailable() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        try desk.ask("t-a", [("scope", "dates")], saving: .rightAway)
        desk.controller.openNotes.checkFiles()
        await desk.settleHeld()
        try #require(tv.heldPage?.savedBy != nil)
        try desk.saveOutside(tv.string + "#private\n")
        // The turn reader can see the restriction before the editor does.
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        #expect(tv.heldPage?.savedBy == nil && tv.held == nil)
        tv.heldPage?.undoSaved()
        #expect(try desk.file() == tv.string + "#private\n")
    }

    @Test(arguments: [false, true]) func anotherNoteNeverExtendsUndo(sameTurn: Bool) async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "Other note\nalpha\n")) else { throw WorkspaceError.noSuchNote }
        desk.workspace.store(for: .scratch).flush()
        let other = try #require(desk.workspace.store(for: .scratch).file(id: id)?.url)
        let tv = try desk.overlayView(), held = try #require(tv.heldPage)
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        try desk.ask("t-a", [("scope", "dates")], saving: .rightAway)
        desk.controller.openNotes.checkFiles()
        await desk.settleHeld()
        try #require(held.savedBy != nil)
        desk.time.pass(9)
        try desk.ask(sameTurn ? "t-a" : "t-b", in: try #require(desk.vault.relativePath(of: other)), [("alpha", "bravo")], saving: .rightAway)
        await desk.settleHeld()
        #expect(held.savedBy != nil)
        desk.time.pass(1)
        #expect(held.savedBy == nil)
        held.undoSaved()
        #expect(try desk.file().contains("dates"))
        #expect(try String(contentsOf: other, encoding: .utf8).contains("bravo"))
    }

    @Test(arguments: [false, true]) func batchedAnswersUndoNewestFirst(anotherSaveElsewhere: Bool) async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView(), held = try #require(tv.heldPage)
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        // Turn IDs in reverse order: both writes often share a start second.
        try desk.ask("t-z", [("scope", "dates")], saving: .rightAway, notify: false)
        try desk.ask("t-a", [("never expires", "expires")], saving: .rightAway, notify: false)
        desk.controller.openNotes.checkFiles()
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        try #require(held.recentTurns == ["t-a", "t-z"])
        if anotherSaveElsewhere {
            guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "Other note\nalpha\n")) else { throw WorkspaceError.noSuchNote }
            desk.workspace.store(for: .scratch).flush()
            let other = try #require(desk.workspace.store(for: .scratch).file(id: id)?.url)
            try desk.ask("t-z", in: try #require(desk.vault.relativePath(of: other)), [("alpha", "bravo")], saving: .rightAway)
            await desk.settleHeld()
            #expect(held.recentTurns == ["t-a", "t-z"])
        }
        held.undoSaved()
        await desk.settleHeld()
        #expect(tv.string == Self.sample.replacingOccurrences(of: "scope", with: "dates"))
        #expect(try desk.file() == tv.string)
        held.undoSaved()
        #expect(try desk.file() == Self.sample)
    }

    @Test(arguments: [false, true]) func undoAfterAnotherWindowUndoesPartOfTheTurn(refreshed: Bool) async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "Other note\nalpha\n")) else { throw WorkspaceError.noSuchNote }
        desk.workspace.store(for: .scratch).flush()
        let other = try #require(desk.workspace.store(for: .scratch).file(id: id)?.url)
        let path = try #require(desk.vault.relativePath(of: other))
        let tv = try desk.overlayView(), held = try #require(tv.heldPage)
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        try desk.ask("t-a", [("scope", "dates")], saving: .rightAway, notify: false)
        try desk.ask("t-a", in: path, [("alpha", "bravo")], saving: .rightAway)
        desk.controller.openNotes.checkFiles()
        await desk.settleHeld()
        try #require(held.savedBy != nil)
        try desk.workspace.apply(.turn(.undo(turn: "t-a", paths: [path])))
        if refreshed { desk.controller.openNotes.held.refresh() } else { held.undoSaved() }
        await desk.settleHeld()
        #expect(tv.string.contains("dates") && held.savedBy != nil)
        held.undoSaved()
        #expect(try desk.file() == Self.sample)
        #expect(try String(contentsOf: other, encoding: .utf8) == "Other note\nalpha\n")
    }

    @Test func theMomentPasses() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        try desk.ask("t-a", [("scope", "dates")], saving: .rightAway)
        desk.controller.openNotes.checkFiles()
        await desk.settleHeld()
        #expect(tv.heldPage?.savedBy != nil)
        desk.time.pass(HeldPage.savedTime - 1)
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        #expect(tv.heldPage?.savedBy != nil)
        desk.time.pass(1)
        #expect(tv.heldPage?.savedBy == nil && tv.held == nil)
        #expect(tv.string.contains("dates"))
    }

    /// What was saved before Context looked, or kept by the person, isn't news.
    @Test func onlyNewsIsMarked() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        try desk.ask("t-a", [("scope", "dates")], saving: .rightAway)
        let tv = try desk.overlayView()
        desk.controller.openNotes.checkFiles()
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        #expect(tv.heldPage?.savedBy == nil)
        try desk.ask("t-b", [("never", "always")])
        await desk.settleHeld()
        tv.heldPage?.keep()
        await desk.settleHeld()
        #expect(tv.heldPage?.savedBy == nil && tv.held == nil)
    }

    // MARK: - The person goes on

    @Test func nothingMovesWhenAChangeComesIn() async throws {
        let lines = (0..<120).map { "line \($0) of the sample" }.joined(separator: "\n")
        let desk = try Desk(lines)
        defer { desk.close() }
        let tv = try desk.overlayView()
        let window = try #require(tv.window)
        tv.setSelectedRange(NSRange(location: (lines as NSString).range(of: "line 80 ").location + 4, length: 0))
        desk.type("5", into: tv)
        tv.deleteBackward(nil)
        tv.scrollRangeToVisible(tv.selectedRange())
        desk.pump(0.1)
        func caret() -> NSRect { tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil) }
        let before = caret(), selection = tv.selectedRange()
        try desk.ask("t-a", [("line 3 of", "line 3\nand more\nof"), ("line 79 of the", "line 79 of\none\ntwo\nthree\nthe"), ("line 80 of", "line eighty of")])
        await desk.settleHeld()
        desk.pump(0.1)
        #expect(tv.held?.marks.count == 3)
        #expect(tv.selectedRange() == selection)
        #expect(abs(caret().minY - before.minY) < 1 && window.isVisible)
        tv.heldPage?.undoTurn()
        desk.pump(0.1)
        #expect(tv.selectedRange() == selection)
        #expect(abs(caret().minY - before.minY) < 1)
    }

    /// A note that was opened a moment ago shows its top, whatever comes in.
    @Test func aNoteJustOpenedStaysAtItsTop() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.libraryView(), clip = try #require(tv.enclosingScrollView?.contentView)
        desk.pump(0.05)
        let top = clip.bounds.minY
        try desk.ask("t-a", [("never expires", (0..<20).map { "line \($0)" }.joined(separator: "\n"))])
        await desk.settleHeld()
        desk.pump(0.05)
        #expect(clip.bounds.minY == top)
        expectRoom(tv)
    }

    /// Taking out whole lines strikes them; the name goes right behind.
    @Test func wholeLinesOnTheirWayOut() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("- ask about scope\n", "")])
        await desk.settleHeld()
        let line = (tv.string as NSString).range(of: "- ask about scope")
        #expect(tv.held?.marks.first?.old == NSRange(location: line.location, length: line.length + 1))
        #expect(chips(tv).first.map { $0.frame.minX > 100 && $0.frame.height < 45 } == true)
        #expect(chips(tv).first?.accessibilityLabel() == "sample-agent would remove “- ask about scope”")
        tv.heldPage?.keepTurn()
        #expect(try desk.file() == Self.sample.replacingOccurrences(of: "- ask about scope\n", with: ""))
    }

    @Test func chipsStayWithTheirWordsWhileScrolling() async throws {
        let lines = (0..<300).map { "line \($0) of the sample, long enough to take up more than one line on a page of this width, end" }.joined(separator: "\n")
        let desk = try Desk(lines)
        defer { desk.close() }
        let tv = try desk.overlayView(), scroll = try #require(tv.enclosingScrollView)
        try desk.ask("t-a", stride(from: 5, to: 300, by: 5).map { ("line \($0) of the", $0 % 10 == 0 ? "line \($0) of my" : "line \($0)\nand\nthe") })
        await desk.settleHeld()
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        var seen = Set<HeldKey>()
        /// What is wrong with the chips of the words on screen now. Empty when each is with its words.
        func faults(_ step: Int) -> [String] {
            let screen = tv.visibleRect.insetBy(dx: 0, dy: 60)
            var faults: [String] = []
            for mark in tv.held?.marks ?? [] {
                let place = tv.firstRect(forCharacterRange: NSRange(location: NSMaxRange(mark.old), length: 0), actualRange: nil)
                let point = tv.convert(tv.window?.convertPoint(fromScreen: NSPoint(x: place.minX, y: place.midY)) ?? .zero, from: nil)
                guard screen.contains(point) else { continue }
                seen.insert(mark.key)
                let chip = chips(tv).first { $0.mark.key == mark.key }
                // New lines go below the paragraph, which wraps to four or five lines here.
                if chip.map({ mark.new.contains("\n") ? $0.frame.minY > point.y && $0.frame.minY - point.y < 5 * 28 : abs($0.frame.minX - point.x) < 2 && abs($0.frame.midY - point.y) < 8 }) != true {
                    faults.append("\(step) \(mark.old) \(point) \(chip?.frame ?? .zero)")
                }
            }
            return faults
        }
        for step in 0..<60 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step * 7919 % 60) * 300))
            scroll.reflectScrolledClipView(scroll.contentView)
            // What came into sight is laid out with the next frames, which come
            // when the page is drawn; the chips are where they belong by then.
            desk.pump(0.01)
            tv.window?.displayIfNeeded()
            var last: [String] = []
            let settled = await waitInTurns("chips after scroll \(step)", pump: {
                desk.pump(0.01)
                tv.window?.displayIfNeeded()
            }) {
                last = faults(step)
                return last.isEmpty
            }
            #expect(settled, "\(last)")
            if !settled { break }
        }
        #expect(seen.count > 20)
    }

    @Test func editingTheWordsLetsTheChangeGo() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("never expires", "expires"), ("scope", "dates")])
        await desk.settleHeld()
        // Right behind the words is not in them.
        let words = (tv.string as NSString).range(of: "never expires")
        tv.setSelectedRange(NSRange(location: NSMaxRange(words), length: 0))
        desk.type("!", into: tv)
        // Nor is right in front of them.
        tv.setSelectedRange(NSRange(location: words.location, length: 0))
        desk.type("(", into: tv)
        #expect(tv.held?.marks.count == 2)
        #expect(tv.held?.marks.first.map { (tv.string as NSString).substring(with: $0.whole) } == "never expires")
        tv.setSelectedRange(NSRange(location: words.location + 3, length: 0))
        desk.type("z", into: tv)
        #expect(tv.held?.marks.map(\.oldText) == ["scope"])
        await desk.settleHeld()
        #expect(tv.held?.marks.map(\.oldText) == ["scope"])
        #expect(tv.heldPage?.waiting?.changes == 1)
        #expect(tv.heldPage?.said == nil)
        tv.undo(nil)
        await desk.settleHeld()
        #expect(tv.held?.marks.count == 2)
        #expect(chips(tv).count == 2)
    }

    @Test func composingBesideAndBeforeAChange() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("never expires", "expires")])
        await desk.settleHeld()
        let none = NSRange(location: NSNotFound, length: 0)
        for (words, text) in [("reset", "日"), ("Say", "本")] {
            let place = (tv.string as NSString).range(of: words).location
            tv.setSelectedRange(NSRange(location: place, length: 0))
            let before = tv.string
            tv.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
            tv.window?.displayIfNeeded()
            desk.pump(0.02)
            #expect(tv.markedRange() == NSRange(location: place, length: 3))
            // An answer of the engine in the middle of it changes nothing here.
            desk.controller.openNotes.held.refresh()
            await desk.settleHeld()
            #expect(tv.markedRange() == NSRange(location: place, length: 3))
            tv.insertText(text, replacementRange: none)
            await desk.settleHeld()
            #expect(tv.string == (before as NSString).replacingCharacters(in: NSRange(location: place, length: 0), with: text))
            #expect(chips(tv).count == 1)
            #expect(tv.held?.marks.first?.oldText == "never ")
        }
    }

    /// A change that is decided, or comes in, while something is composed.
    @Test func decidingWhileComposing() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("never expires", "expires")])
        await desk.settleHeld()
        let none = NSRange(location: NSNotFound, length: 0)
        tv.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        tv.heldPage?.keepTurn()
        #expect(tv.hasMarkedText())
        #expect(try desk.file() == Self.sample.replacingOccurrences(of: "never expires", with: "expires"))
        #expect(chips(tv).isEmpty)
        try desk.ask("t-b", [("scope", "dates")])
        await desk.settleHeld()
        tv.insertText("日本", replacementRange: none)
        await desk.settleHeld()
        #expect(tv.string == Self.sample.replacingOccurrences(of: "never expires", with: "expires") + "日本")
        #expect(chips(tv).count == 1)
    }

    // MARK: - Vim

    @Test func vimSeesOnlyTheText() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setVim(on: true)
        let board = NSPasteboard(name: .init("context-held-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        tv.vim?.pasteboard = board
        func keys(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: tv.window).map(tv.keyDown) } }
        try desk.ask("t-a", [("never expires", "one\ntwo\nthree"), ("scope", "dates")])
        await desk.settleHeld()
        let text = tv.string as NSString
        keys("<Esc>gg0")
        var places: [Int] = []
        for _ in 0..<4 { places.append(tv.selectedRange().location); keys("j") }
        #expect(places == [0, text.range(of: "The").location, text.range(of: "- ask").location, text.range(of: "last").location])
        // Through the gap one letter at a time.
        keys("2G0f.")
        #expect(tv.selectedRange().location == text.range(of: "expires.").location + 7)
        keys("h")
        #expect(tv.selectedRange().location == text.range(of: "expires.").location + 6)
        let block = try #require(tv.block(at: text.range(of: "- ask about scope").location + 16))
        #expect(block.frame.width < 20)
        keys("2Gdd")
        #expect(tv.string == Self.sample.replacingOccurrences(of: "The reset link never expires. Say so first.\n", with: ""))
        #expect(tv.held?.marks.map(\.oldText) == ["scope"])
        keys("u")
        #expect(tv.string == Self.sample)
        await desk.settleHeld()
        #expect(tv.held?.marks.count == 2)
        // Keeping is not one of Vim's commands, but `u` takes it back in its turn.
        tv.heldPage?.keep(HeldKey(turn: "t-a", change: 1))
        #expect(tv.string.contains("dates"))
        keys("u")
        #expect(tv.string == Self.sample)
    }

    // MARK: - More than one

    @Test func twoAIsInOneNote() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        try desk.ask("t-a", agent: "First", [("scope", "dates")])
        try desk.ask("t-b", agent: "Second", [("reset", "sign-in"), ("ask about scope", "ask about everything")])
        await desk.settleHeld()
        #expect(tv.held?.marks.count == 3)
        #expect(tv.heldPage?.waiting?.agent == "Second")
        _ = press(next, tv)
        _ = press(next, tv)
        _ = press(next, tv)
        #expect(tv.heldPage?.waiting?.agent == (tv.heldPage?.chosen?.turn == "t-a" ? "First" : "Second"))
        tv.heldPage?.keep(HeldKey(turn: "t-a", change: 0))
        // The other one was about the same words.
        #expect(tv.held?.marks.map(\.oldText) == ["reset"])
        #expect(try desk.file() == Self.sample.replacingOccurrences(of: "scope", with: "dates"))
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting == .init(agent: "Second", changes: 1, notes: 1))
    }

    @Test func aNoteThatTurnsPrivateShowsNothing() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "Other note\nalpha\n")) else { return }
        desk.workspace.store(for: .scratch).flush()
        let other = try #require(desk.workspace.store(for: .scratch).file(id: id)?.url)
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("scope", "dates")])
        try desk.ask("t-a", in: try #require(desk.vault.relativePath(of: other)), [("alpha", "bravo")])
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting?.notes == 2)
        // The other one first: its change is neither counted nor kept.
        try desk.saveOutside("Other note\nalpha\n#private\n", to: other)
        desk.controller.openNotes.held.hear([try #require(desk.vault.relativePath(of: other))])
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting == .init(agent: "sample-agent", changes: 1, notes: 1))
        desk.type("#private", into: tv)
        await desk.settleHeld()
        #expect(tv.held == nil && tv.heldPage?.waiting == nil)
        #expect(!press(keep, tv))
        for _ in 0..<8 { tv.deleteBackward(nil) }
        desk.controller.openNotes.save()
        desk.controller.openNotes.held.refresh()
        await desk.settleHeld()
        tv.heldPage?.keepTurn()
        #expect(try desk.file() == Self.sample.replacingOccurrences(of: "scope", with: "dates"))
        #expect(try String(contentsOf: other, encoding: .utf8) == "Other note\nalpha\n#private\n")
    }

    @Test func closedAndOpenedAgain() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("scope", "dates")])
        await desk.settleHeld()
        desk.controller.switchPad(.clipboard)
        await desk.settleHeld()
        #expect(tv.held == nil && desk.controller.openNotes.editors.first?.held.waiting == nil)
        desk.controller.switchPad(.scratch)
        await desk.settleHeld()
        let again = try desk.overlayView()
        #expect(chips(again).count == 1 && again.string == Self.sample)
    }

    @Test func theOverlayAndTheLibraryShowTheSame() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        try desk.ask("t-a", [("scope", "dates"), ("never", "always")])
        await desk.settleHeld()
        #expect(chips(overlay).count == 2 && chips(library).count == 2)
        library.heldPage?.keep(HeldKey(turn: "t-a", change: 0))
        #expect(overlay.string == library.string && overlay.string.contains("dates"))
        #expect(overlay.held?.marks.count == 1 && library.held?.marks.count == 1)
        overlay.heldPage?.undo(HeldKey(turn: "t-a", change: 1))
        await desk.settleHeld()
        #expect(overlay.held == nil && library.held == nil)
        // Read, not edited: the row leads to the page.
        try desk.ask("t-b", [("reset", "sign-in")])
        desk.model.editing = false
        await desk.settleHeld()
        #expect(desk.model.editor.held.waiting?.changes == 1)
        desk.model.editing = true
        desk.pump(0.1)
        await desk.settleHeld()
        #expect(desk.model.editor.view.map { chips($0).count } == 1)
    }

    @Test func anotherVaultHasNoneOfIt() async throws {
        let desk = try Desk(Self.sample)
        let there = try Desk("Another note\n")
        defer { desk.close(); there.close() }
        _ = try desk.overlayView()
        try desk.ask("t-a", [("scope", "dates")])
        await desk.settleHeld()
        desk.controller.use(there.workspace)
        await desk.settleHeld()
        #expect(desk.controller.openNotes.held.isEmpty)
        #expect(try desk.overlayView().held == nil)
    }

    // MARK: - All at once

    nonisolated static let seeds = Array(1...(ProcessInfo.processInfo.environment["CONTEXT_SEEDS"].flatMap(UInt64.init) ?? 3))

    /// The person types, deletes, composes, undoes and redoes in two windows;
    /// two AIs hold, save and take back; another program saves. Each letter an
    /// AI would write says whether it was kept.
    @Test(arguments: seeds) func aHeldWordIsNeverInTheFile(seed: UInt64) async throws {
        var dice = TextEditTests.Dice(state: seed)
        func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &dice) == 0 }
        let desk = try Desk("Title\n" + (0..<10).map { "para \($0) alpha bravo charlie.\n" }.joined())
        defer { desk.close() }
        let notes = desk.controller.openNotes
        let views = [try desk.overlayView(), try desk.libraryView()]
        if seed.isMultiple(of: 2) { views[0].setVim(on: true) }
        var count = 0, log: [String] = []
        /// Letters an AI asked for and nobody has let in.
        var held: [String: Set<String>] = [:]
        func allowed(_ turn: String) { held[turn] = nil }
        func letter(_ base: Int) -> String { count += 1; return String(UnicodeScalar(base + count)!) }
        func check(_ step: Int) throws {
            let secret = held.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            for text in [try desk.file()] + views.map(\.string) + views.map(\.page) {
                #expect(!text.contains { secret.contains(String($0)) }, "seed \(seed) step \(step) \(log.suffix(6))")
            }
            for tv in views {
                #expect(tv.textStorage.map { !$0.string.contains("\u{FFFC}") } == true)
                let page = tv.page as NSString
                for mark in tv.held?.marks ?? [] where !tv.hasMarkedText() {
                    #expect(NSMaxRange(mark.whole) <= page.length && page.substring(with: mark.old) == mark.oldText, "seed \(seed) step \(step) \(log.suffix(6))")
                }
            }
        }
        for step in 0..<250 {
            let tv = views.randomElement(using: &dice)!
            switch Int.random(in: 0..<100, using: &dice) {
            case 0..<35:
                log.append("type")
                if !chance(3) { tv.setSelectedRange(NSRange(location: Int.random(in: 6...(tv.string as NSString).length, using: &dice), length: 0)) }
                desk.type(chance(6) ? "\n" : "k", into: tv)
            case 35..<42:
                log.append("delete")
                tv.setSelectedRange(NSRange(location: Int.random(in: 7...(tv.string as NSString).length, using: &dice), length: 0))
                tv.deleteBackward(nil)
            case 42..<47:
                log.append("compose")
                tv.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                try check(step)
                desk.pump(0.005)
                tv.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
            case 47..<62:
                log.append("hold")
                notes.save()
                let number = Int.random(in: 0..<10, using: &dice), turn = "t-\(step)", new = letter(0x4E00), text = try desk.file()
                guard text.components(separatedBy: "para \(number) ").count == 2 else { continue }
                let replace = [new, "para \(new)", "para \(number)\n\(new)\n", "\(new) para \(number) "].randomElement(using: &dice)!
                do { try desk.ask(turn, agent: chance(2) ? "First" : "Second", [("para \(number) ", replace)]) } catch { continue }
                held[turn] = [new]
            case 62..<66:
                log.append("save right away")
                notes.save()
                guard try desk.file().components(separatedBy: "Title").count == 2 else { continue }
                do { try desk.ask("t-\(step)", [("Title", "Title!")], saving: .rightAway) } catch { continue }
                notes.checkFiles()
            case 66..<76:
                log.append("keep or undo")
                guard let mark = tv.held?.marks.randomElement(using: &dice) else { continue }
                // Something may just have come in. Then nothing happens.
                if chance(2) {
                    allowed(mark.key.turn)
                    tv.heldPage?.keep(mark.key)
                } else {
                    tv.heldPage?.undo(mark.key)
                }
            case 76..<80:
                log.append("undo saved")
                tv.heldPage?.undoSaved()
            case 80..<86:
                log.append("outside")
                notes.save()
                let text = try desk.file()
                try desk.saveOutside(chance(2) ? text + "outside\n" : text.replacingOccurrences(of: "bravo", with: "delta"))
                notes.checkFiles()
            case 86..<94:
                log.append("⌘Z")
                chance(3) ? tv.redo(nil) : tv.undo(nil)
            default:
                log.append("look")
                await desk.settleHeld()
                await desk.settleHeld()
                for tv in views { expectRoom(tv, "seed \(seed) step \(step) \(log.suffix(6))") }
            }
            try check(step)
            if chance(4) { desk.pump(0.002) }
        }
        notes.save()
        await desk.settleHeld()
        try check(250)
        #expect(views[0].string == views[1].string)
    }
}
