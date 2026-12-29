import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What happens to additions while they wait: the person goes on writing,
/// changes or deletes the line, and the note a sentence is from changes too.
@MainActor
extension FillInTests {
    private func place(_ d: FillDesk, _ words: String) -> NSRange { (d.view.string as NSString).range(of: words) }
    private func chips(_ d: FillDesk) -> [HeldChip] { (d.view.held?.elements ?? []).compactMap { $0 as? HeldChip } }
    /// Where a letter stands, in the page.
    private func frame(_ index: Int, _ d: FillDesk) -> NSRect {
        d.view.convert(d.view.window?.convertFromScreen(d.view.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)) ?? .zero, from: nil)
    }

    // MARK: - A line that is no longer the same

    @Test(arguments: [true, false], ["tests after 9pm only\n", ""])
    func anAdditionWhoseLineChangedIsInNobodysWay(isKept: Bool, changed: String) async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        d.view.insertText(changed, replacementRange: place(d, "tests after 8pm only\n"))
        await d.desk.settleHeld()
        #expect(d.added.count == 3)
        if isKept { d.held.keepTurn() } else { d.held.undoTurn() }
        await d.desk.settleHeld()
        // Nothing waits where nobody can see it.
        let turn = try #require(d.desk.workspace.agentTurns().turns.first)
        #expect(d.held.rows == 0 && turn.waiting.isEmpty)
        #expect(turn.changes.map(\.state).count { $0 == .kept } == (isKept ? 3 : 0))
        try await d.fill()
        #expect(d.failure == nil && !d.added.isEmpty && d.tap.sent.count == 2)
        // And one step still takes back what was kept.
        d.held.undoTurn()
        await d.desk.settleHeld()
        d.view.undoManager?.undo()
        await d.desk.settleHeld()
        #expect(try d.file() == (isKept ? fillInNote.replacingOccurrences(of: "tests after 8pm only\n", with: changed) : fillInNote))
    }

    /// The others were decided one by one, or another AI's words took the line.
    @Test func theNextFillTakesThePlaceOfWhatNoLongerFits() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        try d.desk.ask("t-9", [("tests after 8pm only", "tests after 9pm only")])
        await d.desk.settleHeld()
        d.held.keep(try #require(d.held.marks.first { $0.key.turn == "t-9" }?.key))
        await d.desk.settleHeld()
        while let next = d.held.marks.first { d.held.undo(next.key); await d.desk.settleHeld() }
        let first = try #require(d.desk.workspace.agentTurns().turns.first { $0.id.hasPrefix("fill-") })
        #expect(first.waiting.count == 1 && d.held.rows == 0)
        try await d.fill()
        #expect(d.failure == nil && d.added.count == 4 && d.tap.sent.count == 2)
        #expect(try d.desk.workspace.agentTurn(first.id)?.waiting.isEmpty == true)
    }

    /// What could still be kept is asked about before anything is sent.
    @Test func whatStillFitsIsNotPaidForTwice() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        _ = try d.desk.workspace.apply(.agent(.edit(AgentEditRequest(
            path: "Scratch/Larkspur kickoff.md", base: NoteVersion.of(Data(contentsOf: d.desk.url)),
            changes: [AgentReplacement(find: "tests after 8pm only", replace: "tests after 8pm only\nIt is live until 8.", from: [AgentSource(about: "It is live until 8.", title: "Tom", words: "Nothing before eight.")])],
            turn: "fill-other", agent: "sample-ai"), saving: .hold)))
        // The page hasn't heard of it yet.
        #expect(d.held.marks.isEmpty)
        try await d.fill()
        #expect(d.failure == "Keep or undo what was filled in here first." && d.tap.sent.isEmpty)
    }

    // MARK: - Writing on

    @Test func aTypoTakenBackMovesNothing() async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        func y() -> CGFloat? { d.desk.pump(0.02); return chips(d).first { $0.mark.new.contains("Tom does") }?.frame.minY }
        d.view.setSelectedRange(NSRange(location: NSMaxRange(place(d, "two weeks")), length: 0))
        for letter in ", not three" { d.view.insertText(String(letter), replacementRange: d.view.selectedRange()) }
        await d.desk.settleHeld()
        let before = try #require(y())
        for _ in 0..<4 {
            d.view.deleteBackward(nil)
            #expect(d.held.marks.count == 4 && y() == before)
        }
        d.view.insertText("ee", replacementRange: d.view.selectedRange())
        #expect(d.held.marks.count == 4 && y() == before)
        // Into the words it was for: then it is out of date.
        d.view.insertText("", replacementRange: place(d, "weeks, not"))
        #expect(d.held.marks.count == 3)
    }

    /// The page and the pause after typing say the same of a letter or a sign
    /// right behind the last word, and nothing below it moves.
    @Test(arguments: ["…", "’s boss", "s", " s", "に", "?", "”", "–"])
    func whatIsTypedRightBehindTheLastWordMovesNothing(tail: String) async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        func y() -> CGFloat? { d.desk.pump(0.02); return chips(d).first { $0.mark.new.contains("Tom does") }?.frame.minY }
        let before = try #require(y())
        d.view.setSelectedRange(NSRange(location: NSMaxRange(place(d, "8pm only")), length: 0))
        d.view.insertText(tail, replacementRange: d.view.selectedRange())
        #expect(d.held.marks.count == 4 && y() == before)
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 4 && y() == before)
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file() == filled.replacingOccurrences(of: "8pm only", with: "8pm only\(tail)"))
    }

    /// "8" that became "80" is another number, at the key and after the pause.
    @Test func anotherNumberIsSeenAtOnce() async throws {
        let d = try await FillDesk(fillInNote.replacingOccurrences(of: "8pm only", with: "8"))
        defer { d.close() }
        try await d.fill()
        try #require(d.held.marks.count == 4)
        let end = NSMaxRange(place(d, "tests after 8"))
        d.view.insertText("0", replacementRange: NSRange(location: end, length: 0))
        #expect(d.held.marks.count == 3)
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 3)
        d.view.insertText("", replacementRange: NSRange(location: end, length: 1))
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 4)
    }

    @Test func aLineThatIsMovedTakesItsAdditionAlong() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        let line = "tests after 8pm only\n"
        d.view.insertText("", replacementRange: place(d, line))
        await d.desk.settleHeld()
        d.view.insertText(line, replacementRange: NSRange(location: place(d, "start Jan 11").location, length: 0))
        await d.desk.settleHeld()
        #expect(d.added.count == 4)
        d.held.keepTurn()
        await d.desk.settleHeld()
        let both = line + "The call center is live until 8. Tom will be on call both weeks.\n"
        #expect(try d.file() == filled.replacingOccurrences(of: both, with: "").replacingOccurrences(of: "start Jan 11,", with: both + "start Jan 11,"))
    }

    /// ⌘Z after Keep, with a line from another program in between.
    @Test func aKeepTakenBackAfterAnOutsideSaveWaitsAgain() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        d.held.keepTurn()
        await d.desk.settleHeld()
        let outside = "Larkspur kickoff\nfrom outside\n"
        try d.desk.saveOutside(try d.file().replacingOccurrences(of: "Larkspur kickoff\n", with: outside))
        d.desk.controller.openNotes.noteFilesChanged(paths: [])
        await d.desk.settleHeld()
        for _ in 0..<3 where d.view.string.contains("Tom does.") { d.view.undoManager?.undo(); await d.desk.settleHeld() }
        #expect(!d.view.string.contains("Tom does.") && d.held.marks.count == 4)
        #expect(d.desk.workspace.agentTurns().turns.first?.waiting.count == 4)
    }

    /// Letters come and go behind the lines at random, and the page is looked
    /// at after each, before the pause. The lines are followed in a list that
    /// knows nothing of the page.
    @Test(arguments: [8, 60, 512, 4_040])
    func theAdditionsStandBelowTheirLineWithEveryKey(seed: UInt64) async throws {
        struct Line { var own: String, tail = "", below: String?; var text: String { own + tail } }
        var state = seed
        func dice(_ sides: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(sides))
        }
        let d = try await FillDesk(size: NSSize(width: 1180, height: 1000))
        defer { d.close() }
        try await d.fill()
        let starts = ["start Jan 11": 0, "web app": 1, "tests after": 2, "who owns": 3], added = d.added
        try #require(added.count == 4)
        var lines = fillInNote.components(separatedBy: "\n").map { line in Line(own: line, below: starts.first { line.hasPrefix($0.key) }.map { added[$0.value] }) }
        func text() -> String { lines.map(\.text).joined(separator: "\n") }
        func start(_ i: Int) -> Int { lines[..<i].reduce(0) { $0 + ($1.text as NSString).length + 1 } }
        var looked = 0
        for step in 0..<40 {
            let i = lines.indices.filter { lines[$0].below != nil }[dice(4)], length = (lines[i].tail as NSString).length, end = start(i) + (lines[i].own as NSString).length
            let letter = String(UnicodeScalar(UInt8(97 + dice(26))))
            switch dice(8) {
            case 0, 1, 2, 3:
                // A word of its own behind the line, or on in it.
                let new = length == 0 ? [" ", ", "][dice(2)] + letter : letter
                d.view.insertText(new, replacementRange: NSRange(location: end + length, length: 0))
                lines[i].tail += new
            case 4, 5:
                guard length > 0 else { continue }
                d.view.setSelectedRange(NSRange(location: end + length, length: 0))
                d.view.deleteBackward(nil)
                lines[i].tail.removeLast()
            case 6:
                guard length > 2 else { continue }
                let at = 1 + dice(length - 1)
                d.view.insertText("é", replacementRange: NSRange(location: end + at, length: 0))
                lines[i].tail.insert("é", at: lines[i].tail.index(lines[i].tail.startIndex, offsetBy: at))
            default:
                let at = dice(length + 1), tail = lines[i].tail, cut = tail.index(tail.startIndex, offsetBy: at)
                d.view.insertText("\n", replacementRange: NSRange(location: end + at, length: 0))
                lines[i].tail = String(tail[..<cut])
                lines.insert(Line(own: "", tail: String(tail[cut...]), below: nil), at: i + 1)
            }
            #expect(d.view.string == text(), "seed \(seed), step \(step)")
            d.desk.pump(0.01)
            #expect(d.held.marks.count == 4, "seed \(seed), step \(step)")
            for i in lines.indices {
                guard let below = lines[i].below else { continue }
                let own = frame(start(i), d), next = frame(start(i + 1), d), seen = d.view.visibleRect
                // One out of sight is not drawn.
                guard own.minY > seen.minY, next.maxY < seen.maxY else { continue }
                looked += 1
                guard let chip = chips(d).first(where: { $0.mark.new.contains(below) }) else { Issue.record("seed \(seed), step \(step): \(below) is gone"); return }
                #expect(chip.frame.minY > own.midY && chip.frame.maxY < next.midY, "seed \(seed), step \(step): \(below) at \(chip.frame), its line at \(own), the next at \(next)")
            }
            if dice(3) == 0 { await d.desk.settleHeld() }
        }
        #expect(looked > 60)
        await d.desk.settleHeld()
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file() == lines.flatMap { [$0.text] + ($0.below.map { [$0] } ?? []) }.joined(separator: "\n"), "seed \(seed)")
        d.view.undoManager?.undo()
        #expect(try d.file() == text(), "seed \(seed)")
    }

    // MARK: - The note a sentence is from

    private static let badgeNote = "Larkspur kickoff\nask about [[Badges]]\n"
    private static let badgeReply = #"{"items": [{"line": 1, "add": [{"text": "Badges are at the front desk.", "from": [{"id": 1, "words": "at the front desk"}]}]}]}"#

    @Test func aNoteMadePrivateIsGoneFromTheCardToo() async throws {
        let d = try await FillDesk(Self.badgeNote, reply: Self.badgeReply, files: ["Scratch/Badges.md": "# Badges\n\nBadges are at the front desk."])
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        let old = try #require(chips(d).first)
        d.view.held?.point(at: NSPoint(x: old.frame.minX + 8, y: old.frame.midY))
        #expect(d.view.held?.card?.sources.first?.words == "Badges are at the front desk.")
        let y = old.frame.minY
        try SampleFiles.write(Data("# Badges\n\nBadges are at the front desk. #private".utf8), "Scratch/Badges.md", in: d.desk.vault.root)
        // As the watcher tells it: only that note was written.
        d.desk.controller.openNotes.held.hear(["Scratch/Badges.md"])
        await d.desk.settleHeld()
        d.desk.pump(0.05)
        let chip = try #require(chips(d).first), hidden = FilledCard.Source(title: "A note that is hidden now", words: "")
        #expect(chip.filled?.sources(of: nil) == [hidden] && chip.frame.minY == y)
        #expect(chip.accessibilityLabel()?.contains("Badges are at the front desk.”") == false)
        // The card that was open, and the next one.
        #expect(d.view.held?.card.map { $0.sources == [hidden] } ?? true)
        d.view.held?.point(at: nil)
        d.view.held?.point(at: NSPoint(x: chip.frame.minX + 8, y: chip.frame.midY))
        #expect(d.view.held?.card?.sources == [hidden])
    }

    @Test func aNoteThatWasRenamedIsNotCalledHidden() async throws {
        let d = try await FillDesk(Self.badgeNote, reply: Self.badgeReply, files: ["Scratch/Badges.md": "# Badges\n\nBadges are at the front desk."])
        defer { d.close() }
        try await d.fill()
        try FileManager.default.moveItem(at: d.desk.vault.scratch.appendingPathComponent("Badges.md"), to: d.desk.vault.scratch.appendingPathComponent("Door badges.md"))
        d.desk.controller.openNotes.held.hear(["Scratch/Badges.md"])
        await d.desk.settleHeld()
        #expect(d.held.marks.first?.from.first.map { [$0.title, $0.words] } == ["A note that was moved, renamed or deleted since", ""])
    }

    // MARK: - Passwords, and a note out of sight

    @Test func aPasswordBelowItsLabelStaysHiddenAndTheRestIsAdded() async throws {
        let d = try await FillDesk(fillInNote.replacingOccurrences(of: "Priya, Tom and Ada on the call", with: "Password:\nTr0ub4dor&3x"), reply: fillInReply
            .replacingOccurrences(of: #""line": 2"#, with: #""line": 1"#).replacingOccurrences(of: #""line": 3"#, with: #""line": 2"#)
            .replacingOccurrences(of: #""line": 4"#, with: #""line": 3"#).replacingOccurrences(of: #""line": 5"#, with: #""line": 4"#))
        defer { d.close() }
        try await d.fill()
        // The label is no line that something may go below.
        #expect(d.failure == nil && d.added.count == 4)
        #expect(d.tap.sent.allSatisfy { !$0.contains("Tr0ub4dor") && !$0.contains(#"\"line\":5"#) })
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file().contains("Password:\nTr0ub4dor&3x\nstart Jan 11, two weeks\nEnds Jan 22."))
    }

    /// The label became one while the AI was at work.
    @Test func oneAdditionThatWouldShowAPasswordIsLeftOutAlone() async throws {
        let d = try await FillDesk(fillInNote.replacingOccurrences(of: "ask Tom\n", with: "password:\n\n"), reply: fillInReply)
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        let line = place(d, "password:\n")
        d.view.insertText("Tr0ub4dor&3x", replacementRange: NSRange(location: NSMaxRange(line), length: 0))
        d.tap.release()
        await d.done()
        #expect(d.failure == nil && d.added.count == 3 && !d.added.contains { $0.contains("Tom does") })
    }

    @Test func aNoteOutOfSightIsShownFirst() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.desk.controller.window.orderOut(nil)
        d.tap.hold()
        try d.start()
        #expect(d.desk.controller.window.isVisible && d.box.isWorking)
        d.tap.release()
        await d.done()
        #expect(d.added.count == 4)
    }

    // MARK: - How it looks

    @Test func undoAndKeepForOneLineAreInThePagesColorsAndClearOfTheWords() async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        #expect(d.held.room == HeldRow.room(1, isPlain: true) && d.held.room > HeldRow.room(1))
        for chip in chips(d) {
            chip.pressed?()
            await d.until("the choice") { chip.flag?.isOpen == true }
            let flag = try #require(chip.flag), end = try #require(chip.filled?.end)
            #expect(flag.frame.width < HeldFlag.size(chip.mark.agent, open: true).width)
            let buttons = flag.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
            #expect(buttons.map(\.title) == ["Undo", "Keep"])
            for button in buttons { #expect(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == ContextTheme.color(.text)) }
            #expect(flag.frame.minX > chip.frame.minX + end && chip.frame.contains(flag.frame), "\(chip.mark.new)")
        }
    }

    /// The caret is a view of the page, and AppKit puts it on top each time one
    /// is added. A card that went above it again laid the page out without end.
    @Test func theCardLeavesTheCaretWhereItIs() async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        let held = try #require(d.view.held), chip = try #require(chips(d).first)
        chip.pressed?()
        await d.until("the card") { held.card != nil }
        let caret = NSView()
        d.view.addSubview(caret)
        // A page with the keyboard has a real one as well.
        let before = d.view.subviews
        for _ in 0..<3 { held.placeChips() }
        #expect(before.last !== held.card && d.view.subviews == before)
        // Above what belongs to a change it goes.
        let bar = HeldBar()
        d.view.addSubview(bar)
        held.placeChips()
        let order = d.view.subviews, at = try #require(held.card.flatMap { order.firstIndex(of: $0) })
        #expect(try at > #require(order.firstIndex(of: bar)) && at < #require(chip.flag.flatMap { order.firstIndex(of: $0) }))
        caret.removeFromSuperview()
        bar.removeFromSuperview()
    }

    /// In a small window the card is not cut off by the row at the bottom.
    @Test func allOfTheCardCanBeRead() async throws {
        let d = try await FillDesk(size: NSSize(width: 420, height: 560))
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        for key in d.held.marks.map(\.key) {
            d.held.choose(by: 1)
            await d.until("the card") { d.view.held?.card != nil }
            d.desk.pump(0.05)
            let card = try #require(d.view.held?.card).frame.insetBy(dx: FilledCard.shade, dy: FilledCard.shade), seen = d.view.visibleRect
            // The row hides 110 points of the page.
            #expect(card.maxY <= seen.maxY - 110 && card.minY >= seen.minY, "\(key)")
        }
    }
}
