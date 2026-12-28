import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

private func words(_ count: Int) -> String {
    let line = "Every network was looked at from inside and from outside, by hand and with a scanner. ".split(separator: " ")
    return (0..<count).map { String(line[$0 % line.count]) }.joined(separator: " ")
}

private let report = """
# Larkspur report

## Summary
What we tested and when

Eleven days in January, from the office and from the car park.

## Findings, worst first
Four findings, one after another

The guest Wi-Fi reaches the admin page. The admin page has its first password. The switch answers to everybody. The logs are kept for a day.

## What to fix
A list of eight actions

- [ ] split the guest network
- [ ] a new password for the switch

## How we tested
Two pages

\(words(820))

"""

private let attack = """
# Larkspur report

## One evening on the guest Wi-Fi
A visitor gets to the admin page in four steps

It begins in the car park, on a phone.

## Where it could have been stopped
Each finding, at the step it matters

At the second step a new password would have been enough.

## What to fix
A list of eight actions

- [ ] split the guest network
- [ ] a new password for the switch

## How we tested
Moved to the back, half a page

\(words(200))
"""

/// The real window on a real note in a temp vault, and a fake model.
@MainActor
final class CopyDesk {
    let desk: Desk
    let transport = WriterTransport()
    let path = "Scratch/Sample.md"
    var now = Date(timeIntervalSince1970: 1_798_000_000)
    private(set) var model: CopyModel!
    private(set) var controller: CopyWindowController!
    var changed: [String] = []

    init(_ text: String = report, hasKey: Bool = true, maxTokens: Int? = nil, open: Bool = true) throws {
        desk = try Desk(text)
        transport.reply = { _, _ in attack }
        model = CopyModel(note: .note(.scratch, desk.note), notes: desk.controller.openNotes, environment: CopyEnvironment(
            hasKey: { hasKey },
            client: { [transport] in ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "claude-opus-5-6"), apiKey: "k", transport: transport) },
            maxTokens: { maxTokens }, now: { [weak self] in self?.now ?? Date() }, writer: WriterLedger(file: nil)))
        model.onChanged = { [weak self] in self?.changed.append($0) }
        if open { show() }
    }

    func show() {
        controller = CopyWindowController(model: model)
        controller.window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        controller.window.appearance = NSAppearance(named: .darkAqua)
        controller.window.orderFront(nil)
        controller.window.makeFirstResponder(controller.root)
        desk.pump(0.2)
    }

    func close() {
        controller?.window.close()
        desk.close()
    }

    /// A copy that is there already.
    @discardableResult
    func add(_ idea: CopyIdea = .asAttack, _ reply: String = attack, agent: String = "Claude Code", made: Date? = nil) throws -> NoteCopy {
        let original = try desk.file(), changed = try #require(NotePieces(original).rewritten(reply))
        let copy = NoteCopy(name: idea.name, ask: idea.ask, agent: agent, made: made ?? now, files: [CopiedFile(path: path, original: original, changed: changed)])
        try desk.workspace.apply(.copy(.keep(copy)))
        model.refresh()
        desk.pump(0.2)
        return copy
    }

    func until(_ what: String, _ condition: () -> Bool) async {
        #expect(await waitInTurns(what, pump: { desk.pump(0.005) }, condition), "\(what): \(model.notice ?? "")")
    }

    func key(_ code: UInt16) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.window.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        controller.root.keyDown(with: event)
        desk.pump(0.02)
    }

    /// Where a card of the note is, as the window has it.
    func place(_ card: Int) async throws -> CGRect {
        await until("it is laid out") { self.model.places.count == self.model.mine.count && self.model.corners.count >= self.model.theirs.count && self.model.divider > 0 }
        return try #require(model.places[card])
    }

    func pull(_ piece: Int, to point: CGPoint) {
        let corner = model.corners[piece] ?? .zero, start = CGPoint(x: corner.x + 200, y: corner.y + 30)
        model.pull(piece, start: start, to: CGPoint(x: start.x - 5, y: start.y))
        model.pull(piece, start: start, to: point)
    }

    /// Real presses of the mouse, through the window.
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
        let window = controller.window, height = controller.root.bounds.height
        guard let event = NSEvent.mouseEvent(
            with: type, location: NSPoint(x: point.x, y: height - point.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        window.sendEvent(event)
        desk.pump(0.03)
    }
}

@MainActor
@Suite(.serialized) struct CopyWindowTests {
    @Test func theCopyIsAskedForAndTheNoteIsNot() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        let before = try Data(contentsOf: d.desk.url)
        #expect(d.model.chosen == nil && d.model.theirs.isEmpty && d.model.mine.map(\.detail) == [
            "What we tested and when", "Four findings, one after another", "A list of eight actions", "Two pages",
        ])
        d.model.pick(.asAttack)
        #expect(d.model.asking == .asAttack && d.model.isShown(.asAttack))
        await d.until("the copy") { d.model.chosen != nil }
        #expect(d.model.chosen?.agent == "Opus 5.6" && d.model.title == "Larkspur report")
        #expect(d.model.theirs.map(\.kind) == [.fresh, .fresh, .same, .changed])
        #expect(d.model.theirs[3].detail == "Half a page instead of 2 pages")
        #expect(d.model.theirs.map(\.saysMore) == [false, false, false, false])
        #expect(try Data(contentsOf: d.desk.url) == before && d.model.status == "Nothing taken yet")
        // Asked for once: the next press shows it.
        d.model.pick(.asAttack)
        #expect(d.transport.bodies.count == 1 && d.model.asking == nil)
        #expect(d.transport.bodies[0].contains("What we tested and when"))
    }

    @Test func aPieceIsDraggedOverAsOneStep() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        let tv = try d.desk.overlayView(), before = tv.string, steps = tv.stepCount
        try d.add()
        let fix = try await d.place(2)
        d.pull(1, to: CGPoint(x: 560, y: fix.maxY + 3))
        #expect(d.model.status == "1 piece on its way over")
        #expect(d.model.landing?.gap == 3 && d.model.landing?.replaces == nil)
        #expect(try tv.string == before && d.desk.file() == before, "nothing counts before it is let go")
        d.model.letGo()
        #expect(d.model.mine.map(\.title) == ["Summary", "Findings, worst first", "What to fix", "Where it could have been stopped", "How we tested"])
        #expect(d.model.theirs[1].kind == .taken && d.model.status == "1 piece taken" && d.changed == [d.path])
        #expect(try tv.string == d.desk.file() && tv.string != before && tv.stepCount == steps + 1)
        // One ⌘Z, here or on the page itself.
        d.controller.root.undo(nil)
        #expect(try d.desk.file() == before && tv.string == before && d.model.status == "Nothing taken yet")
        d.controller.root.redo(nil)
        #expect(try d.desk.file().contains("Where it could have been stopped"))
        d.controller.root.undo(nil)
        #expect(try d.desk.file() == before)
    }

    @Test func escOrLettingGoElsewherePutsItBack() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        let first = try await d.place(0), before = try d.desk.file()
        d.pull(0, to: CGPoint(x: 300, y: first.minY))
        #expect(d.model.landing?.gap == 0)
        d.key(53)
        #expect(d.model.drag == nil)
        // The mouse is still down and still moves.
        d.pull(0, to: CGPoint(x: 310, y: first.minY))
        #expect(d.model.drag == nil)
        d.model.letGo()
        d.pull(0, to: CGPoint(x: 900, y: first.minY))
        #expect(d.model.drag != nil && d.model.landing == nil)
        d.model.letGo()
        // One the note has already can't be pulled at all.
        d.pull(2, to: CGPoint(x: 300, y: first.minY))
        #expect(d.model.drag == nil)
        #expect(try d.desk.file() == before)
    }

    @Test func aRealMouseDragsAPiece() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        let first = try await d.place(0), corner = try #require(d.model.corners[0])
        // As in use: the first click on a window behind another only brings it to the front.
        d.controller.window.makeKey()
        d.mouse(.mouseMoved, CGPoint(x: corner.x + 150, y: corner.y + 30))
        d.mouse(.leftMouseDown, CGPoint(x: corner.x + 150, y: corner.y + 30))
        for x in stride(from: corner.x + 140, through: 300, by: -60) { d.mouse(.leftMouseDragged, CGPoint(x: x, y: first.minY + 2)) }
        #expect(d.model.drag?.piece == 0 && d.model.landing?.gap == 0)
        d.mouse(.leftMouseUp, CGPoint(x: 300, y: first.minY + 2))
        #expect(d.model.mine.first?.title == "One evening on the guest Wi-Fi")
    }

    @Test func aPieceTheNoteHasGoesInItsPlaceOrMoves() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        let own = try await d.place(3), top = try await d.place(0)
        d.pull(3, to: CGPoint(x: 300, y: own.midY))
        #expect(d.model.landing == CopyModel.Landing(place: .own, replaces: 3))
        d.model.pull(3, start: .zero, to: CGPoint(x: 300, y: top.minY))
        #expect(d.model.landing?.gap == 0 && d.model.landing?.leaves == 3)
        d.model.letGo()
        #expect(d.model.mine.map(\.title) == ["How we tested", "Summary", "Findings, worst first", "What to fix"])
    }

    @Test func theKeysDoItToo() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add(.half, attack.replacingOccurrences(of: "One evening", with: "An evening"), made: d.now - 60)
        try d.add()
        d.key(125)
        d.key(125)
        #expect(d.model.focus == 1)
        d.key(49)
        #expect(d.model.open == [1])
        d.key(53)
        #expect(d.model.open.isEmpty)
        d.key(36)
        #expect(d.model.theirs[1].kind == .taken)
        d.key(125)
        d.key(36)
        #expect(d.model.notice == "Your note says this already.")
        d.key(124)
        #expect(d.model.chosen?.name == "Half the length")
        d.key(123)
        #expect(d.model.chosen?.name == "Told as an attack" && d.model.status == "1 piece taken")
    }

    @Test func allOfItAndTheWordsWrittenMeanwhile() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        let tv = try d.desk.overlayView()
        tv.setSelectedRange(NSRange(location: NSMaxRange((tv.string as NSString).range(of: "tested and when")), length: 0))
        d.desk.type(" and with Tom", into: tv)
        let typed = tv.string
        #expect(d.model.takeAll())
        #expect(d.model.mine.map(\.title) == ["Summary", "One evening on the guest Wi-Fi", "Where it could have been stopped", "What to fix", "How we tested"])
        #expect(tv.string.contains("What we tested and when and with Tom") && d.model.notice?.contains("Your words are all still in it") == true)
        d.model.undoLast()
        #expect(try tv.string == typed && d.desk.file() == typed)
    }

    /// The person asks for another one after writing, and goes back.
    @Test func whatWasTypedBetweenTwoCopiesStays() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        let tv = try d.desk.overlayView()
        tv.setSelectedRange(NSRange(location: NSMaxRange((tv.string as NSString).range(of: "tested and when")), length: 0))
        d.desk.type(" and my own words", into: tv)
        d.now += 60
        d.transport.reply = { _, _ in "## Summary\nWhat we tested\n\n## What to fix\nEight actions" }
        d.model.pick(.half)
        await d.until("the second copy") { d.model.chosen?.name == "Half the length" }
        d.model.pick(.asAttack)
        #expect(d.model.chosen?.name == "Told as an attack" && d.model.takeAll())
        #expect(try d.desk.file().contains("tested and when and my own words") && d.model.notice?.contains("Your words are all still in it") == true)
    }

    /// The next question goes out with the whole table's names of columns, and
    /// so with the password blacked out.
    @Test func aPasswordInATableIsNotSentAfterAPieceWasTaken() async throws {
        let d = try CopyDesk(report.replacingOccurrences(of: "Two pages\n", with: "Two pages\n\n| Name | Password |\n| --- | --- |\n| admin | Tr0ub4dor&3xyz |\n"))
        defer { d.close() }
        try d.add()
        #expect(try d.model.take(3) && d.desk.file().contains("| admin | Tr0ub4dor&3xyz |"))
        d.model.pick(.half)
        await d.until("the copy") { d.model.asking == nil }
        #expect(d.transport.bodies.count == 1 && !d.transport.bodies.joined().contains("Tr0ub4dor"))
    }

    /// The same words were changed since: the step waits for another try.
    @Test func anUndoThatCannotBeIsThereForLater() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        let before = try d.desk.file(), tv = try d.desk.overlayView()
        #expect(d.model.take(0) && d.model.take(1))
        d.model.undoLast()
        let end = NSMaxRange((tv.string as NSString).range(of: "One evening on the guest Wi-Fi"))
        tv.setSelectedRange(NSRange(location: end, length: 0))
        d.desk.type("x", into: tv)
        let typed = tv.string
        d.model.undoLast()
        #expect(try d.desk.file() == typed && d.model.notice?.contains("You changed the same words since") == true)
        #expect(d.model.undo.canUndo && d.model.undo.canRedo && d.model.undo.undoActionName == "Take “One evening on the guest Wi-Fi”")
        tv.insertText("", replacementRange: NSRange(location: end, length: 1))
        d.model.undoLast()
        #expect(try d.desk.file() == before && !d.model.undo.canUndo)
        d.model.redoLast()
        d.model.redoLast()
        #expect(d.model.taken == 2 && !d.model.undo.canRedo)
    }

    @Test func thrownAwayAndBackAgain() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        let copy = try d.add(), before = try d.desk.file()
        d.model.throwAway()
        #expect(try d.model.chosen == nil && d.desk.workspace.copies().isEmpty && d.desk.file() == before)
        d.controller.root.undo(nil)
        #expect(d.model.chosen == copy && d.desk.workspace.copies() == [copy])
        d.controller.root.redo(nil)
        #expect(d.desk.workspace.copies().isEmpty)
    }

    /// News of the index comes at every pause in typing, about any note.
    @Test func theCardsAreMadeAgainOnlyWhenSomethingChanged() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        let copy = try d.add(), times = d.model.timesMade
        for _ in 0..<5 { d.model.refreshSoon() }
        #expect(d.model.timesMade == times)
        try d.desk.saveOutside(report.replacingOccurrences(of: "What we tested and when", with: "What we tested, and with whom"))
        d.model.refreshSoon()
        // Not on the main thread, so not there yet. Asked again, it goes on.
        d.model.refreshSoon()
        #expect(d.model.timesMade == times + 1 && d.model.mine[0].detail == "What we tested and when")
        await d.until("the new words") { d.model.mine[0].detail == "What we tested, and with whom" }
        // One that comes too late counts no more.
        try d.desk.saveOutside(report)
        d.model.refreshSoon()
        #expect(d.model.take(0))
        d.desk.pump(0.3)
        for _ in 0..<20 { await Task.yield() }
        #expect(d.model.mine.count == 5 && d.model.theirs[0].kind == .taken)
        // Another window threw the copy away.
        try d.desk.workspace.apply(.copy(.throwAway(ids: [copy.id])))
        d.model.refreshSoon()
        #expect(d.model.chosen == nil && d.model.theirs.isEmpty)
    }

    @Test func aTakenPieceStaysTakenWhenItIsWrittenOn() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        #expect(d.model.take(0) && d.model.theirs[0].detail == "In your note now")
        let tv = try d.desk.overlayView()
        tv.setSelectedRange(NSRange(location: NSMaxRange((tv.string as NSString).range(of: "One evening on the guest Wi-Fi")), length: 0))
        d.desk.type(" or so", into: tv)
        d.model.refresh()
        #expect(d.model.theirs[0].kind == .taken && d.model.theirs[0].detail == "In your note, changed since" && d.model.status == "1 piece taken")
        // And one that was the same on both sides is the person's own now.
        tv.setSelectedRange(NSRange(location: NSMaxRange((tv.string as NSString).range(of: "A list of eight actions")), length: 0))
        d.desk.type(" for Tom", into: tv)
        d.model.refresh()
        #expect(d.model.theirs[2].kind == .same && d.model.theirs[2].detail == "You changed it since" && !d.model.theirs[2].canBeTaken)
    }

    @Test func aPasswordStaysAndThatIsSaid() async throws {
        let d = try CopyDesk(report.replacingOccurrences(of: "Two pages\n", with: "Two pages\npassword: Tr0ub4dor&3xyz\n"))
        defer { d.close() }
        try d.add()
        #expect(d.model.take(3))
        #expect(try d.desk.file().contains("password: Tr0ub4dor&3xyz") && d.model.notice?.contains("couldn’t see your passwords") == true)
        #expect(d.model.theirs[3].kind == .taken)
    }

    @Test func aNoteInTheTrashIsSaidToBeThere() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add()
        try d.desk.workspace.apply(.trash(.scratch, id: d.desk.note))
        d.model.refreshSoon()
        #expect(d.model.missing == "This note is in the trash." && d.model.mine.isEmpty && d.model.chosen == nil && d.model.title == "Larkspur report")
        d.model.pick(.half)
        #expect(d.model.asking == nil && d.transport.bodies.isEmpty)
        try d.desk.workspace.apply(.restore(.scratch, id: d.desk.note))
        d.model.refreshSoon()
        #expect(d.model.missing == nil && d.model.mine.count == 4 && d.model.chosen != nil)
    }

    /// What doesn't fit goes on a line below, and the cards make room for it.
    @Test func everyIdeaIsInSightInASmallWindow() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        try d.add(CopyIdea(words: "as a letter to the board of Halden"))
        let wide = try await d.place(0).minY
        d.controller.window.setContentSize(NSSize(width: 900, height: 600))
        await d.until("the cards move down") { (d.model.places[0]?.minY ?? 0) >= wide + 38 }
    }

    /// Offered, for any note; and nothing goes by itself.
    @Test func copiesOlderThanFourteenDaysAreOffered() async throws {
        let d = try CopyDesk()
        defer { d.close() }
        let old = try d.add(.half, made: d.now - 15 * 86_400), new = try d.add()
        #expect(d.model.old == [old] && d.model.oldNames == "Half the length (Larkspur report)")
        #expect(d.desk.workspace.copies().count == 2)
        d.model.keepOld()
        #expect(d.model.old.isEmpty && d.desk.workspace.copies().count == 2)
        d.now += 15 * 86_400
        d.model.refresh()
        #expect(d.model.old.count == 2)
        d.model.throwOldAway()
        #expect(d.desk.workspace.copies().isEmpty)
        d.model.undoLast()
        #expect(Set(d.desk.workspace.copies().map(\.id)) == [old.id, new.id])
    }

    @Test func aPrivateNoteNeverGoes() async throws {
        for text in [report + "\n#private\n", "---\nprivate: true\n---\n" + report, "---\ntype: pack\nclient_data: true\n---\n" + report] {
            let d = try CopyDesk(text, open: false)
            defer { d.close() }
            d.model.pick(.asAttack)
            #expect(d.model.asking == nil && d.model.notice != nil)
            #expect(d.transport.bodies.isEmpty)
        }
        // Made private by another program while the model works.
        let d = try CopyDesk(open: false)
        defer { d.close() }
        d.transport.delay = { _ in 300 }
        d.model.pick(.asAttack)
        await d.until("it was sent") { !d.transport.bodies.isEmpty }
        try d.desk.saveOutside("---\nprivate: true\n---\n" + report)
        await d.until("the refusal") { d.model.asking == nil }
        #expect(d.desk.workspace.copies().isEmpty && d.model.notice == AIActionError.privateNote.message)
    }

    @Test func aPasswordIsBlackedOutAndTheFrontMatterStaysHere() async throws {
        let d = try CopyDesk("---\nclient: Halden\n---\n" + report + "\npassword: Tr0ub4dor&3xyz\n", open: false)
        defer { d.close() }
        d.model.pick(.half)
        await d.until("the copy") { d.model.chosen != nil }
        let sent = d.transport.bodies.joined()
        #expect(!sent.contains("Tr0ub4dor") && sent.contains("[blacked out]") && !sent.contains("Halden"))
        #expect(d.model.chosen?.files.first?.changed.hasPrefix("---\nclient: Halden\n---\n# Larkspur report\n") == true)
    }

    @Test func whatGoesWrongIsSaidAndCanBeStopped() async throws {
        let without = try CopyDesk(hasKey: false, open: false)
        defer { without.close() }
        without.model.pick(.half)
        #expect(without.model.notice == ModelError.missingKey.message && without.transport.bodies.isEmpty)
        let d = try CopyDesk(open: false)
        defer { d.close() }
        d.transport.reply = { _, page in String(page.components(separatedBy: "<<<NOTE\n")[1].components(separatedBy: "\nNOTE>>>")[0]) }
        d.model.pick(.half)
        await d.until("the answer") { d.model.asking == nil }
        #expect(d.model.notice == "The AI changed nothing, so there is no copy." && d.desk.workspace.copies().isEmpty)
        d.transport.delay = { _ in 60_000 }
        (d.model.isSaying, d.model.words) = (true, " as a letter ")
        d.model.say()
        #expect(d.model.asking == CopyIdea(words: "as a letter") && !d.model.isSaying && d.model.ideas.count == 4)
        d.model.stopAsking()
        #expect(d.model.asking == nil && d.model.ideas.count == 3)
    }

    @Test func theMenuOpensOneWindowForANoteAndNoneForAClipping() throws {
        let d = try CopyDesk(open: false)
        defer { d.close() }
        let controller = d.desk.controller
        #expect(controller.openNote(path: d.path))
        let environment = CopyEnvironment(hasKey: { false }, client: { ModelClient(apiKey: nil) }, writer: WriterLedger(file: nil))
        _ = try d.desk.overlayView()
        let window = try #require(controller.tryOnACopy(environment))
        defer { window.close() }
        #expect(controller.tryOnACopy(environment) === window && window.title == "Larkspur report on a Copy")
        #expect(controller.noteMenuItems(for: .menuBar).contains { $0.title == "Try on a Copy…" })
    }

    // MARK: Board 31

    private func onTheBoard(_ theme: ColorTheme = .navy, _ body: @MainActor (CopyDesk) async throws -> Void) async throws {
        let saved = ContextSettings.shared.colorTheme
        defer {
            ContextSettings.shared.colorTheme = saved
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.colorTheme = theme
        ContextTheme.themeChanged()
        let d = try CopyDesk()
        defer { d.close() }
        try await body(d)
    }

    private func picture(_ d: CopyDesk, _ name: String) throws {
        d.desk.pump(0.4)
        let folder = try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"])
        let png = try #require(try windowPicture(d.controller.window).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("copy-\(name).png"))
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board31() async throws {
        try await onTheBoard { d in
            try d.add()
            _ = try await d.place(0)
            let corner = try #require(d.model.corners[1])
            // Held where the board has it.
            d.model.pull(1, start: CGPoint(x: corner.x + 260, y: corner.y + 42), to: CGPoint(x: 560, y: 372))
            d.desk.pump(0.4)
            #expect(try FileManager.default.fileExists(atPath: boardPicture(d.controller.window, 31).path))
        }
    }

    /// Not a board: the same at other times, to look at.
    @Test(.enabled(if: boardPicturesEnabled)) func otherSights() async throws {
        try await onTheBoard { d in
            try picture(d, "empty")
            d.transport.delay = { _ in 60_000 }
            d.model.pick(.half)
            try picture(d, "asking")
            d.model.stopAsking()
            try d.add(.byFixer, made: d.now - 15 * 86_400)
            try d.add(.asAttack, attack.replacingOccurrences(of: "four steps", with: "4 steps and 17 minutes"))
            d.model.toggle(3)
            d.model.moveFocus(1)
            d.model.take(1)
            try picture(d, "open")
        }
        try await onTheBoard { d in
            try d.add(CopyIdea(words: "as a letter to the board of Halden"))
            d.controller.window.setContentSize(NSSize(width: 900, height: 600))
            try picture(d, "small")
            try d.desk.workspace.apply(.trash(.scratch, id: d.desk.note))
            d.model.refreshSoon()
            try picture(d, "trash")
        }
        for (theme, dark) in [(ColorTheme.paper, false), (.mocha, true), (.forest, false)] {
            try await onTheBoard(theme) { d in
                d.controller.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try d.add()
                let own = try await d.place(3)
                d.pull(3, to: CGPoint(x: 300, y: own.midY))
                try picture(d, theme.rawValue)
            }
        }
    }
}
