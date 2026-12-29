import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import Foundation
import Testing

/// What the parts of the page do beside each other: the writer's faded words
/// and an AI's words below the same line, the offer of "do it twice" and what
/// else is at the foot of the page.
@MainActor
@Suite(.serialized) struct TogetherTests {
    /// A page with a writer on it whose words need more than one row.
    private func writer(_ desk: Desk, _ view: ContextTextView, models: [String] = ["model-a"]) throws -> WriterExtension {
        let transport = WriterTransport(), settings = SettingsBox()
        transport.reply = { _, _ in " and then everything goes on for as long as it takes to say all of this in more than one line of the page, twice over if need be" }
        settings.value.writing.models = models
        let writer = WriterExtension(WriterEnvironment(
            settings: { settings.value }, hasKey: { true },
            baseClient: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "base"), apiKey: "k", transport: transport) },
            markOutcome: { _, _ in }, clock: QuickClock(), privacy: { WriterExtension.privacy(for: $0) }))
        view.install([writer], scroll: try #require(view.enclosingScrollView))
        return writer
    }

    private func press(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = [], in view: ContextTextView) throws {
        view.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
    }

    /// What is held below a line, from the top.
    private func below(_ view: ContextTextView) -> [HeldChip] {
        (view.held?.elements ?? []).compactMap { $0 as? HeldChip }.filter(\.isBelow).sorted { $0.frame.minY < $1.frame.minY }
    }

    private func save(_ window: NSWindow, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] else { return }
        try windowPicture(window).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("together-\(name).png"))
    }

    // MARK: - The writer and what is held below its line

    /// The person goes on with a line that was just filled in.
    @Test(arguments: [["model-a"], ["model-a", "model-b"]]) func theFadedWordsStandAboveTheGrayOnes(models: [String]) async throws {
        let d = try await FillDesk(size: boardWindowSize)
        defer { d.close() }
        try await d.fill()
        #expect(d.added.count == 4)
        let writer = try writer(d.desk, d.view, models: models)
        d.desk.pump(0.1)
        let before = below(d.view).map(\.frame)
        d.view.setSelectedRange(NSRange(location: NSMaxRange((d.view.string as NSString).range(of: "two weeks")), length: 0))
        d.desk.type(",", into: d.view)
        try press(42, "\\", flags: .option, in: d.view)
        await d.until("faded words") { writer.suggester?.shown != nil }
        if models.count > 1 {
            try press(48, "\t", flags: .control, in: d.view)
            await d.until("both models") { writer.suggester?.choices.count == 2 }
        }
        await d.desk.settleHeld()
        d.desk.pump(0.1)
        let ghost = writer.ghost.frame, chips = below(d.view)
        #expect(!writer.ghost.isHidden && writer.strip.isHidden == (models.count == 1) && chips.count == 4)
        let foot = writer.strip.isHidden ? ghost.maxY : writer.strip.frame.maxY
        // More than one row, and the gray line is right behind them.
        #expect(ghost.height > 40 && chips[0].frame.minY >= foot && chips[0].frame.minY < foot + 30, "\(ghost) \(writer.strip.frame) \(chips.map(\.frame))")
        // The person's next line is below both.
        let next = try #require(d.view.rect(forCharacterRange: (d.view.string as NSString).range(of: "web app")))
        #expect(next.minY >= chips[0].frame.maxY)
        try save(d.desk.controller.window, "writer-and-fill-\(models.count)")
        // Put away, everything stands where it stood.
        let text = d.view.string
        try press(53, "\u{1B}", in: d.view)
        d.desk.pump(0.1)
        #expect(writer.ghost.isHidden && below(d.view).map(\.frame) == before, "\(below(d.view).map(\.frame)) \(before)")
        // Taken, the gray line is below the longer one.
        try press(42, "\\", flags: .option, in: d.view)
        await d.until("faded words again") { writer.suggester?.shown != nil }
        try press(48, "\t", in: d.view)
        await d.desk.settleHeld()
        d.desk.pump(0.1)
        #expect(d.view.string.utf16.count > text.utf16.count && d.added.count == 4)
        d.view.undo(nil)
        await d.desk.settleHeld()
        #expect(d.view.string == text && d.added.count == 4)
    }

    /// The last line of a page has no room below it of its own, and an
    /// ordinary change goes below a line that is being written.
    @Test(arguments: [true, false]) func anOrdinaryChangeMakesWayToo(isLast: Bool) async throws {
        let desk = try Desk("Kickoff\nWe start on Monday" + (isLast ? "" : "\nThen we rest."))
        defer { desk.close() }
        desk.controller.window.setFrame(NSRect(x: 60, y: 60, width: 1180, height: 760), display: true)
        let view = try desk.overlayView(), writer = try writer(desk, view)
        try desk.ask("t-1", [("We start on Monday", "We start on Monday, and because nobody is in the office before ten we call them at eleven, from the small room")])
        await desk.settleHeld()
        view.setSelectedRange(NSRange(location: NSMaxRange((view.string as NSString).range(of: "on Monday")), length: 0))
        desk.type(",", into: view)
        await desk.settleHeld()
        try press(42, "\\", flags: .option, in: view)
        #expect(await waitInTurns("faded words", pump: { desk.pump(0.002) }) { writer.suggester?.shown != nil })
        desk.pump(0.1)
        let chip = try #require(below(view).first), ghost = writer.ghost.frame
        #expect(ghost.height > 40 && chip.frame.minY >= ghost.maxY && chip.frame.minY < ghost.maxY + 40, "\(ghost) \(chip.frame)")
        #expect(view.frame.height >= chip.frame.maxY)
        try save(desk.controller.window, "writer-and-change-\(isLast)")
    }

    /// The storage keeps one of two equal styles, so the room below a line may
    /// not be the object that was put there.
    @Test func theRoomOfTwoLinesIsGivenBackByBoth() throws {
        let desk = try Desk("Kickoff\nWe start on Monday\nThen we rest\nAnd go on")
        defer { desk.close() }
        let view = try desk.overlayView(), layer = PageLayer(over: view), storage = try #require(view.textStorage)
        let lines = ["We start", "Then we"].map { (view.string as NSString).range(of: $0).location }
        func room(_ line: Int) -> CGFloat { (storage.attribute(.paragraphStyle, at: line, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? 0 }
        let before = lines.map(room)
        for height in [28, 170, 28, 0] as [CGFloat] {
            for line in lines { layer.reserveHeight(height, belowLine: line) }
            #expect(lines.map(room) == before.map { $0 + height }, "\(height)")
        }
    }

    // MARK: - The foot of the page

    /// With Vim on, the page ends above Vim's line, and the bar with it: as
    /// high as the prompt box, not that far above it once more.
    @Test func theOfferIsAsHighAsThePromptBoxWithVimOnToo() async throws {
        for vim in [false, true] {
            let d = try TwiceDesk()
            defer { d.close() }
            if vim { d.tv.setVim(on: true) }
            d.desk.pump(0.2)
            d.changeTwo()
            await d.offered()
            d.desk.pump(0.1)
            let overlay = try #require(d.ext.overlay)
            overlay.layoutSubtreeIfNeeded()
            let pill = overlay.convert(overlay.pill, to: nil)
            let height = vim ? VimLine.height + 8 : PromptBox.bottomMargin
            #expect(abs(pill.minY - height) <= 1, "vim \(vim): \(pill)")
            try save(d.desk.controller.window, "offer-vim-\(vim)")
        }
    }

    /// The card of an AI action is in the offer's place.
    @Test func theOfferWaitsForTheCardOfAnAction() async throws {
        let d = try TwiceDesk()
        defer { d.close() }
        func show(_ state: AIState) { d.desk.controller.aiState = state; d.desk.controller.render(preservingFocus: true) }
        show(.failed("The AI request failed."))
        d.changeTwo()
        await d.isQuiet("beside the card")
        // Gone, and nothing more has to be done for it.
        d.desk.controller.cancelAI()
        await d.offered("after the card")
        // One that comes up later takes the place, which is no answer.
        show(.thinking("Tidy…"))
        #expect(d.ext.offer == nil && d.ext.overlay == nil)
        show(.failed("Tidy: nothing to change."))
        await d.isQuiet("from one card to the next")
        d.desk.controller.cancelAI()
        await d.offered("and after that")
        #expect(d.refusals.today(d.day.date).isEmpty)
        d.tab()
        #expect(d.tv.string == TwiceDesk.done)
    }
}
