import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextMeter
import ContextVault
import Foundation
import Testing

// MARK: - Fakes

/// Waits 700 ms and the like at once; the 2 s answer limit never ends by itself.
struct QuickClock: SuggestClock {
    func sleep(milliseconds: Int) async throws {
        if milliseconds >= 1000 { try await Task.sleep(for: .seconds(3600)) }
    }
}

/// A model that answers from the page, and keeps every request it got.
final class WriterTransport: ModelTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [String] = []
    /// What a model says, by the model's name and the page.
    var reply: @Sendable (_ model: String, _ page: String) -> String = { _, _ in " and that matters." }
    /// How long it thinks, in milliseconds, by call number.
    var delay: @Sendable (Int) -> Int = { _ in 0 }

    var bodies: [String] { lock.withLock { _bodies } }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        let messages = json["messages"] as? [[String: Any]] ?? []
        let page = messages.last?["content"] as? String ?? ""
        let number = lock.withLock { () -> Int in _bodies.append(String(decoding: body, as: UTF8.self)); return _bodies.count - 1 }
        let wait = delay(number)
        if wait > 0 { try await Task.sleep(for: .milliseconds(wait)) }
        let text = reply(json["model"] as? String ?? "", page)
        return (200, try JSONSerialization.data(withJSONObject: ["model": json["model"] ?? "m", "choices": [["message": ["content": text]]]]))
    }
}

@MainActor final class SettingsBox {
    var value = ContextSettings()
    init() { value.writing.quietAfterPasses = 0 }
}

/// A real overlay page with the writer on it, a fake model, and settings in memory.
@MainActor
final class WriterDesk {
    let desk: Desk
    let tv: ContextTextView
    let ext: WriterExtension
    let transport = WriterTransport()
    let settings = SettingsBox()
    var outcomes: [(UUID, SuggestionOutcome)] = []

    init(_ text: String, hasKey: Bool = true, models: [String]? = nil, below: [EditorExtension] = [], configure: (WriterTransport, SettingsBox) -> Void = { _, _ in }) throws {
        desk = try Desk(text)
        tv = try desk.overlayView()
        let transport = transport, settings = settings
        if let models { settings.value.writing.models = models }
        configure(transport, settings)
        let box = OutcomeBox()
        let environment = WriterEnvironment(
            settings: { settings.value }, hasKey: { hasKey },
            baseClient: {
                ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "base"), apiKey: "k", transport: transport)
            },
            markOutcome: { box.items.append(($0, $1)) },
            clock: QuickClock(), privacy: { WriterExtension.privacy(for: $0) })
        outcomeBox = box
        ext = WriterExtension(environment)
        tv.install(below + [ext], scroll: try #require(tv.enclosingScrollView))
    }

    @MainActor final class OutcomeBox { var items: [(UUID, SuggestionOutcome)] = [] }
    let outcomeBox: OutcomeBox
    var taken: [UUID] { outcomeBox.items.filter { $0.1 == .taken }.map(\.0) }
    var passed: [UUID] { outcomeBox.items.filter { $0.1 == .passed }.map(\.0) }

    var shown: String? { ext.suggester?.shown?.text }
    func close() { desk.close() }

    /// Until the test's condition holds. The limit only ends a hang.
    func until(_ what: String = "", _ condition: () -> Bool) async {
        let came = await waitInTurns(what, pump: { desk.pump(0.002) }) { condition() }
        #expect(came, "\(what): asked \(transport.bodies.count) times, a suggester \(ext.suggester != nil)")
    }

    /// The same without letting another test in between, for one that has
    /// changed the settings they all share. Not for what a model says.
    func hold(_ what: String, _ condition: () -> Bool) {
        let end = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < end { desk.pump(0.01) }
        #expect(condition(), "\(what)")
    }

    /// Until the suggester has nothing left to wait for.
    func quiet() async {
        // Each model that is asked keeps one task for its answer limit.
        let held = WriterSettingsMap.models(settings.value.writing, pinned: nil).count
        await until("quiet") { (ext.suggester?.unfinishedTasks ?? 0) <= held }
        desk.pump(0.05)
    }

    func key(_ code: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!
    }

    func tab() { tv.keyDown(with: key(48, "\t")) }
    func escape() { tv.keyDown(with: key(53, "\u{1B}")) }
}

private let page = "What we found at Larkspur\nMost of it held up. The team patches fast."

// MARK: - The proof lines

@MainActor
@Suite(.serialized) struct WriterTests {
    @Test func theFileIsTheSameBeforeAndWhileASuggestionShowsAndAfterItIsCleared() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let before = try w.desk.file()
        await w.until("shown") { w.shown != nil }
        #expect(!(w.ext.ghost.isHidden) && w.ext.ghost.text == w.shown)
        // The words are on the layer, never in the text.
        #expect(w.tv.string == page)
        #expect(try w.desk.file() == before)
        w.desk.pump(0.3)
        #expect(try w.desk.file() == before)
        w.escape()
        #expect(w.shown == nil && w.ext.ghost.isHidden)
        #expect(w.tv.string == page)
        #expect(try w.desk.file() == before)
        #expect(Data(try w.desk.file().utf8) == Data(before.utf8))
    }

    @Test func tabTakesItAsOneStepAndCommandZGivesBackTheEarlierText() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        await w.until("shown") { w.shown != nil }
        let offer = try #require(w.shown)
        let steps = w.tv.stepCount
        w.tab()
        #expect(w.tv.string == page + offer)
        #expect(w.tv.stepCount == steps + 1)
        w.tv.undo(nil)
        #expect(w.tv.string == page)
        #expect(w.tv.stepCount == steps)
        #expect(w.taken.count == 1)
    }

    @Test func optionRightTakesOneWordAndTheRestStaysToTake() async throws {
        let w = try WriterDesk(page) { transport, _ in transport.reply = { _, _ in " and that matters a great deal." } }
        defer { w.close() }
        await w.until("shown") { w.shown == " and that matters a great deal." }
        w.tv.keyDown(with: w.key(124, "\u{F703}", flags: [.option, .numericPad, .function]))
        #expect(w.tv.string == page + " and")
        await w.until("rest") { w.shown == " that matters a great deal." }
        w.tv.undo(nil)
        #expect(w.tv.string == page)
    }

    @Test func escapeClearsAndInVimTheSamePressGoesToNormal() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        w.tv.setVim(on: true)
        w.tv.setSelectedRange(NSRange(location: (w.tv.string as NSString).length, length: 0))
        await w.until("shown") { w.shown != nil }
        w.escape()
        #expect(w.shown == nil && w.ext.ghost.isHidden)
        #expect(w.tv.vim?.engine.mode == .normal)
        w.tv.setVim(on: false)
    }

    @Test func inVimTabReachesTheSuggestionBeforeVimTypesATab() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        w.tv.setVim(on: true)
        w.tv.setSelectedRange(NSRange(location: (w.tv.string as NSString).length, length: 0))
        await w.until("shown") { w.shown != nil }
        let offer = try #require(w.shown)
        let window = try #require(w.tv.window)
        window.makeFirstResponder(w.tv)
        #expect(w.ext.preempt(w.key(48, "\t")))
        #expect(w.tv.string == page + offer)
        w.tv.setVim(on: false)
    }

    @Test func inVimOneUndoTakesBackOnlyTheSuggestionNotWhatWasTypedSinceInsert() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        w.tv.setVim(on: true)
        let end = (w.tv.string as NSString).length
        w.tv.setSelectedRange(NSRange(location: end, length: 0))
        let window = try #require(w.tv.window)
        window.makeFirstResponder(w.tv)
        // Up to a sentence's end, where the writer speaks up by itself; it
        // keeps quiet in the middle of a word.
        for (code, character) in [(49, " "), (6, "z"), (7, "x"), (47, ".")] { w.tv.keyDown(with: w.key(UInt16(code), character)) }
        #expect(w.tv.string == page + " zx.")
        await w.until("shown") { w.shown != nil }
        let offer = try #require(w.shown)
        #expect(w.ext.preempt(w.key(48, "\t")))
        #expect(w.tv.string == page + " zx." + offer)
        w.tv.undo(nil)
        #expect(w.tv.string == page + " zx.")
        w.tv.setVim(on: false)
    }

    @Test func aWriterThatIsOffLeavesTheWindowAndThePredictionAlone() async throws {
        let w = try WriterDesk(page, hasKey: false)
        defer { w.close() }
        w.desk.type(" and", into: w.tv)
        w.desk.pump(0.1)
        #expect(w.tv.window?.tabbingMode != .disallowed)
        #expect(w.tv.inlinePredictionType != .no)
    }

    @Test func theSuggestionIsNotSentWhenTheNoteTurnsPrivateJustBeforeSending() async throws {
        let text = "Hello there. " as NSString
        let transport = WriterTransport()
        for allowed in [false, true] {
            let before = transport.bodies.count
            let client = ModelClient(
                config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport)
            var settings = WriterSettingsMap.suggest(from: ContextSettings().writing)
            settings.waitMilliseconds = 0
            let suggester = Suggester(
                clients: [client], settings: settings, clock: QuickClock(), mayRead: { true }, mayReadAtSend: { _ in allowed },
                isBlackedOut: { _ in false })
            suggester.update(text: text, selection: NSRange(location: text.length, length: 0), isComposing: false)
            suggester.askByHand()
            for _ in 0..<200 where suggester.unfinishedTasks > 1 { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(100))
            #expect((transport.bodies.count > before) == allowed)
            suggester.close()
        }
    }

    @Test func aNoteWithTheTagSendsNothingAndShowsNothing() async throws {
        let w = try WriterDesk("Notes #private\nThe client's VPN portal held up. The team patches fast.")
        defer { w.close() }
        await w.quiet()
        #expect(w.transport.bodies.isEmpty)
        #expect(w.shown == nil)
        w.desk.type(" Then", into: w.tv)
        await w.quiet()
        #expect(w.transport.bodies.isEmpty)
    }

    @Test func aNoteMadePrivateWhileASuggestionShowsLosesItAndSendsNoMore() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        await w.until("shown") { w.shown != nil }
        w.tv.setSelectedRange(NSRange(location: 0, length: 0))
        w.tv.insertText("#private ", replacementRange: NSRange(location: 0, length: 0))
        w.tv.setSelectedRange(NSRange(location: (w.tv.string as NSString).length, length: 0))
        let sent = w.transport.bodies.count
        await w.quiet()
        #expect(w.shown == nil && w.ext.ghost.isHidden)
        #expect(w.transport.bodies.count == sent)
    }

    @Test func noKeyMeansNothingShowsAndNothingIsSent() async throws {
        let w = try WriterDesk(page, hasKey: false)
        defer { w.close() }
        w.desk.pump(0.2)
        #expect(w.ext.suggester == nil && w.transport.bodies.isEmpty && w.ext.ghost.isHidden)
    }

    @Test func theSwitchOffMeansNothingShows() async throws {
        let w = try WriterDesk(page) { _, settings in settings.value.writing.on = false }
        defer { w.close() }
        w.desk.pump(0.2)
        #expect(w.ext.suggester == nil && w.transport.bodies.isEmpty)
        w.settings.value.writing.on = true
        w.desk.type(" ", into: w.tv)
        await w.until("on again") { w.ext.suggester != nil }
    }

    @Test func twoClientsNeverLeakTheirNames() async throws {
        let w = try WriterDesk("Findings for Ashgrove\nThe portal held up. The team patches fast.")
        defer { w.close() }
        // Another note in the vault is about the other client.
        try w.desk.saveOutside("Larkspur\nTheir VPN portal tells anyone the build.", to: w.desk.vault.scratch.appendingPathComponent("Other.md"))
        await w.until("shown") { w.shown != nil }
        w.desk.type(" And", into: w.tv)
        await w.quiet()
        #expect(!w.transport.bodies.isEmpty)
        #expect(w.transport.bodies.allSatisfy { !$0.contains("Larkspur") })
    }

    @Test func theWindowDoesNotMakeTabs() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        #expect(w.tv.window?.tabbingMode == .disallowed)
        #expect(w.tv.inlinePredictionType == .no)
    }

    /// 40 words a minute through 20 suggestions, the model answering at once,
    /// after 3 tenths and after 15 tenths of the plan's times (scaled down):
    /// what shows always sits at the caret.
    @Test func typingThroughTwentySuggestionsNeverShowsOneInTheWrongPlace() async throws {
        let w = try WriterDesk(page) { transport, _ in transport.delay = { [0, 30, 150][$0 % 3] } }
        defer { w.close() }
        func check(_ note: String) {
            guard let shown = w.shown else { return }
            let before = (w.tv.string as NSString).substring(to: w.tv.selectedRange().location)
            #expect((before + shown).hasSuffix(" and that matters."), "\(note): \(before.suffix(30)) | \(shown)")
            #expect(w.ext.ghost.text == shown)
        }
        for round in 0..<20 {
            for character in " Then it fails.".map(String.init) {
                w.desk.type(character, into: w.tv)
                w.desk.pump(0.015)
                check("round \(round)")
            }
            w.desk.pump(0.03 * Double(round % 4))
            check("round \(round) end")
        }
        await w.quiet()
        check("last")
        #expect(w.tv.string.hasPrefix(page))
        // Nothing was ever put in the text that was not typed.
        #expect(w.tv.string == page + String(repeating: " Then it fails.", count: 20))
    }

    @Test func modelsShowInAStripAndAClickChoosesOne() async throws {
        let w = try WriterDesk(page, models: ["muse-ember-1.1", "claude-opus-5-6"]) { transport, _ in
            transport.reply = { model, _ in model == "claude-opus-5-6" ? " they chain." : " they stack up." }
        }
        defer { w.close() }
        await w.until("first") { w.shown == " they stack up." }
        #expect(w.ext.strip.isHidden)
        w.tv.keyDown(with: w.key(48, "\t", flags: [.control]))
        await w.until("both") { w.ext.suggester?.choices.count == 2 }
        #expect(!w.ext.strip.isHidden)
        #expect(w.ext.strip.chipTitles.count == 2)
        #expect(w.ext.strip.chipTitles.allSatisfy { $0.contains(" s") })
        #expect(w.ext.strip.chipTitles.contains { $0.hasPrefix("Muse Ember 1.1, ") } && w.ext.strip.chipTitles.contains { $0.hasPrefix("Opus 5.6, ") })
        let other = try #require(w.ext.suggester?.choices.first { !$0.isShown })
        w.ext.strip.onChoose?(other.model)
        #expect(w.ext.suggester?.shown?.model == other.model)
        #expect(w.ext.ghost.text == w.shown)
        // Taking it is one step, and what was not taken goes.
        w.tab()
        #expect(w.tv.string == page + (w.ext.ghost.text.isEmpty ? " they chain." : w.ext.ghost.text) || w.tv.string.hasPrefix(page + " they"))
        w.tv.undo(nil)
        #expect(w.tv.string == page)
    }

    /// SwiftUI sets the page's own Esc again on every update.
    @Test func escStillClearsAfterThePageWasUpdatedAndAPanelStaysForTheNextPress() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        await w.until("shown") { w.shown != nil }
        let chrome = w.desk.controller.chrome
        // With the panel open the page's own Esc closes it: then the update
        // has been here, and the one set here is gone.
        w.tv.onEscape = { false }
        chrome.morePanel = true
        await w.until("updated") { !chrome.morePanel || w.tv.onEscape?() == true }
        #expect(!chrome.morePanel && w.shown != nil)
        w.escape()
        #expect(w.shown == nil && w.ext.ghost.isHidden)
        #expect(w.tv.window?.isVisible == true)

        w.tv.keyDown(with: w.key(42, "\\", flags: .option))
        await w.until("shown again") { w.shown != nil }
        chrome.morePanel = true
        w.desk.pump(0.1)
        w.escape()
        #expect(w.shown == nil && chrome.morePanel, "one press, one thing")
        w.escape()
        #expect(!chrome.morePanel && w.tv.window?.isVisible == true)
        #expect(w.tv.string == page)
    }

    /// Another program writes on in the same note. The room below the faded
    /// words is made once, however often the lines around it change, and all of
    /// it goes with them.
    @Test(arguments: [
        [("And go on", "And go on again")], [("And go on", "And go on again"), ("Last line", "Last line of all")], [("Kickoff", "Kickoff\nnew line")],
        [("Kickoff", "Kickoff\nnew line"), ("And go on", "And go on again")], [("We start", "We begin")], [("Then we rest\n", "")],
    ])
    func theRoomBelowIsMadeOnceWhenOtherLinesChange(changes: [(String, String)]) async throws {
        let w = try WriterDesk("Kickoff\nWe start on Monday with \nThen we rest\nAnd go on\nLast line") { transport, _ in
            transport.reply = { _, _ in "a sentence that goes on for as long as it takes to need more than one row of this page, and then once more for good measure, and once again so that nobody can say that it was short" }
        }
        defer { w.close() }
        /// The space below the line the words stand in.
        func room() -> CGFloat? {
            let at = (w.tv.string as NSString).range(of: "on Monday").location
            return (w.tv.textStorage?.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing
        }
        let plain = try #require(room())
        w.tv.setSelectedRange(NSRange(location: NSMaxRange((w.tv.string as NSString).range(of: "Monday with ")), length: 0))
        w.desk.type("u", into: w.tv)
        w.desk.pump(0.05)
        w.tv.keyDown(with: w.key(42, "\\", flags: .option))
        await w.until("the writer") { w.shown != nil }
        w.desk.pump(0.1)
        let made = try #require(room())
        try #require(made > plain + 10)
        for (old, new) in changes {
            w.tv.show(w.tv.string.replacingOccurrences(of: old, with: new), asStep: false)
            w.desk.pump(0.1)
            #expect(room() == (w.shown == nil ? plain : made), "\(new)")
        }
        w.tv.keyDown(with: w.key(53, "\u{1B}"))
        w.tv.setSelectedRange(NSRange(location: 1, length: 0))
        w.desk.pump(0.1)
        #expect(w.shown == nil && room() == plain)
    }

    /// The words and the model row stay at the caret when the page is styled
    /// again or gets another width, with and without text below them.
    @Test(arguments: [true, false]) func theSuggestionStaysAtTheCaretWhenThePageIsRestyled(isLast: Bool) async throws {
        let above = "What we found\nMost of it held up.\n## Two things\n- [x] done task here\n- [ ] open task here\nThe team patches fast."
        let text = isLast ? above : above + "\nWhat comes after."
        let w = try WriterDesk(text, models: ["muse-ember-1.1", "claude-opus-5-6"]) { transport, _ in
            transport.reply = { model, _ in " They also answer every letter they get, and they keep the notes from each one where all can read them (\(model))." }
        }
        defer { w.close() }
        let window = try #require(w.tv.window)
        window.setFrame(NSRect(x: 80, y: 80, width: 1000, height: 760), display: true)
        w.desk.pump(0.2)
        let caret = (above as NSString).length
        w.tv.setSelectedRange(NSRange(location: caret, length: 0))
        await w.until("shown") { w.shown != nil }
        w.tv.keyDown(with: w.key(48, "\t", flags: .control))
        await w.until("both") { w.ext.suggester?.choices.count == 2 }

        // No `await` from here on: the look is shared with the other tests.
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (18, .navy)
        ContextTheme.themeChanged()
        w.hold("navy") { w.tv.insertionPointColor == ContextTheme.color(.accent, in: .navy) }
        w.desk.pump(0.3)

        func place(_ index: Int) -> NSRect {
            let onScreen = w.tv.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
            return w.tv.convert(window.convertFromScreen(onScreen), from: nil)
        }
        func check(_ note: String) {
            w.hold("\(note): at the caret") {
                abs(w.ext.ghost.frame.minY - place(caret).minY) < 0.5
                    && abs(w.ext.ghost.firstIndent + w.ext.ghost.frame.minX - place(caret).minX) < 0.5
            }
            #expect(!w.ext.ghost.isHidden && !w.ext.strip.isHidden, "\(note)")
            #expect(w.ext.strip.frame.minY >= w.ext.ghost.frame.maxY, "\(note)")
            #expect(w.ext.ghost.frame.height >= w.ext.ghost.height(forWidth: w.ext.ghost.frame.width), "\(note)")
            if !isLast {
                w.hold("\(note): room below") { place(caret + 1).minY >= w.ext.strip.frame.maxY }
            }
            #expect(w.tv.string == text, "\(note)")
        }
        check("first")

        ContextSettings.shared.colorTheme = .paper
        ContextTheme.themeChanged()
        w.hold("paper") { w.tv.insertionPointColor == ContextTheme.color(.accent, in: .paper) }
        w.desk.pump(0.3)
        check("theme")

        // What the Settings window does for a new text size.
        ContextSettings.shared.fontSize = 24
        w.tv.placePage()
        w.tv.refreshStyling()
        w.desk.pump(0.3)
        #expect(w.ext.ghost.font.pointSize == 24)
        check("size")

        let wide = w.ext.ghost.frame.width
        window.setFrame(NSRect(x: 80, y: 80, width: 640, height: 760), display: true)
        w.hold("narrow") { (w.tv.textContainer?.size.width ?? wide) < wide }
        w.desk.pump(0.3)
        check("width")
    }

    @Test func sourceLinksFollowTheLastSuggestionAcrossResizes() async throws {
        let text = MadeNoteTests.header + "Title\nSome words at the end of the note."
        let w = try WriterDesk(text, models: ["muse-ember-1.1", "claude-opus-5-6"]) { transport, _ in
            transport.reply = { model, _ in " More words for the last line.\nAnother line from \(model)." }
        }
        defer { w.close() }
        let window = try #require(w.tv.window), row = try #require(w.tv.sourcesRow)
        w.tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        await w.until("shown") { w.shown != nil }
        w.tv.keyDown(with: w.key(48, "\t", flags: .control))
        await w.until("both") { w.ext.suggester?.choices.count == 2 }
        for size in [NSSize(width: 980, height: 800), NSSize(width: 540, height: 800), NSSize(width: 540, height: 500), NSSize(width: 980, height: 800)] {
            window.setContentSize(size)
            w.desk.pump(0.25)
            #expect(!w.ext.ghost.isHidden && !w.ext.strip.isHidden)
            #expect(row.frame.minY >= max(w.ext.strip.frame.maxY, w.ext.ghost.frame.maxY) + MadeFromRow.gap - 1)
            #expect(w.tv.string == text && w.tv.selectedRange().location == (text as NSString).length)
        }
    }

    /// In every theme the faded words can be read, and are not the color of
    /// text that is only quiet.
    @Test func theSuggestionHasAColorOfItsOwnInEveryTheme() throws {
        for theme in ColorTheme.allCases {
            for dark in theme.followsSystem ? [true, false] : [true] {
                let seen = try Lab(WriterExtension.ghostColor(in: theme), dark: dark)
                func token(_ token: ThemeToken) throws -> Lab { try Lab(ContextTheme.resolved(token, in: theme, dark: dark), dark: dark) }
                let note = "\(theme) \(dark ? "dark" : "light")"
                for quiet in [ThemeToken.text, .textSoft, .secondary, .tertiary] {
                    #expect(try seen.distance(to: token(quiet)) > 14, "\(note), \(quiet)")
                }
                #expect(try seen.contrast(with: token(.window)) >= 4.5, "\(note)")
            }
        }
        // The board's.
        #expect(try Lab(WriterExtension.ghostColor(in: .navy), dark: true).distance(to: Lab(ContextTheme.hex("939CD6"), dark: true)) < 6)
    }

    /// The Mac turns light or dark while the models show.
    @Test func theModelRowFollowsTheAppearance() async throws {
        let w = try WriterDesk(page, models: ["muse-ember-1.1", "claude-opus-5-6"])
        defer { w.close() }
        let window = try #require(w.tv.window)
        await w.until("shown") { w.shown != nil }
        w.tv.keyDown(with: w.key(48, "\t", flags: .control))
        await w.until("both") { w.ext.suggester?.choices.count == 2 }
        // No `await` from here on, as above.
        let saved = ContextSettings.shared.colorTheme
        defer {
            ContextSettings.shared.colorTheme = saved
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.colorTheme = .paper
        ContextTheme.themeChanged()
        w.hold("paper") { w.tv.insertionPointColor == ContextTheme.color(.accent, in: .paper) }
        let filled = try #require(w.ext.strip.subviews.compactMap { $0 as? StripButton }.first { $0.title.contains("Take it") })
        for dark in [true, false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.desk.pump(0.05)
            func gap(_ view: NSView, _ token: ThemeToken) throws -> Double {
                let color = try #require(view.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)))
                return try Lab(color, dark: dark).distance(to: Lab(ContextTheme.resolved(token, in: .paper, dark: dark), dark: dark))
            }
            #expect(try gap(w.ext.strip.well, .window) < 5, "\(dark)")
            #expect(try gap(filled, .text) < 1, "\(dark)")
        }
    }

    @Test func aPassedSuggestionIsMarkedPassed() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        await w.until("shown") { w.shown != nil }
        let id = try #require(w.ext.suggester?.shown?.callID)
        w.escape()
        #expect(w.passed == [id] && w.taken.isEmpty)
    }
}

/// A color as the eye has it (CIELAB, D65), for how far apart two are.
private struct Lab {
    var l, a, b, luminance: Double

    init(_ color: NSColor, dark: Bool) throws {
        var fixed: NSColor?
        try #require(NSAppearance(named: dark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance { fixed = color.usingColorSpace(.sRGB) }
        let c = try #require(fixed)
        func linear(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        let r = linear(c.redComponent), g = linear(c.greenComponent), u = linear(c.blueComponent)
        luminance = 0.2126 * r + 0.7152 * g + 0.0722 * u
        let x = f((0.4124 * r + 0.3576 * g + 0.1805 * u) / 0.9505), y = f(luminance), z = f((0.0193 * r + 0.1192 * g + 0.9505 * u) / 1.089)
        (l, a, b) = (116 * y - 16, 500 * (x - y), 200 * (y - z))
    }

    func distance(to o: Lab) -> Double { ((l - o.l) * (l - o.l) + (a - o.a) * (a - o.a) + (b - o.b) * (b - o.b)).squareRoot() }
    func contrast(with o: Lab) -> Double { (max(luminance, o.luminance) + 0.05) / (min(luminance, o.luminance) + 0.05) }
}

// MARK: - Parts

@MainActor
@Suite struct WriterPartsTests {
    @Test func defaultsMapToTheSuggesterAndNotOnlyWhenAsked() {
        var writing = WritingSettings()
        let s = WriterSettingsMap.suggest(from: writing)
        #expect(s.isEnabled && s.atSentenceEnd && s.midSentence && !s.onEmptyLine)
        #expect(s.waitMilliseconds == 700 && s.quietAfter == 4 && s.maxOfferCharacters == 120 && s.pageLimit == 4000 && !s.asksEveryModel)
        writing.onlyWhenAsked = true
        writing.onEmptyLine = true
        writing.length = .paragraph
        writing.askOthers = .everyTime
        let asked = WriterSettingsMap.suggest(from: writing)
        #expect(!asked.atSentenceEnd && !asked.midSentence && !asked.onEmptyLine)
        #expect(asked.maxOfferCharacters == 400 && asked.asksEveryModel)
        writing.length = .words
        #expect(WriterSettingsMap.suggest(from: writing).maxOfferCharacters == 40)
    }

    @Test func offWithoutAKeyOrWithTheSwitchOff() {
        var writing = WritingSettings()
        #expect(WriterSettingsMap.isOn(writing, hasKey: true))
        #expect(!WriterSettingsMap.isOn(writing, hasKey: false))
        writing.on = false
        #expect(!WriterSettingsMap.isOn(writing, hasKey: true))
    }

    @Test func modelsKeepTheirOrderDropRepeatsAndGiveWayToATypedModel() {
        var writing = WritingSettings()
        writing.models = ["a", "b", "a", ""]
        #expect(WriterSettingsMap.models(writing, pinned: nil) == ["a", "b"])
        #expect(WriterSettingsMap.models(writing, pinned: "typed") == ["typed"])
        writing.models = []
        #expect(WriterSettingsMap.models(writing, pinned: nil) == [ModelConfig.defaultModel])
    }

    @Test func theToldTextGoesFirstAndEmptyMeansTheBuiltInOne() {
        var writing = WritingSettings()
        #expect(WriterSettingsMap.parts(from: writing).told.isEmpty)
        (writing.instructions, writing.toldInFull) = ("Plain words.", true)
        #expect(WriterSettingsMap.parts(from: writing).told == "Plain words.")
        #expect(!WriterSettingsMap.parts(from: writing).systemText.contains("Match the samples"))
    }

    /// Saved while it was added to the original: it still is.
    @Test func whatWasSavedAsAnAdditionStaysOne() throws {
        let old = try JSONDecoder().decode(WritingSettings.self, from: Data(#"{"instructions": "Use British spelling."}"#.utf8))
        #expect(!old.toldInFull && WriterSettingsMap.parts(from: old).told == SuggestParts.original + "\n\nUse British spelling.")
        #expect(try JSONDecoder().decode(WritingSettings.self, from: JSONEncoder().encode(old)) == old, "and after it was saved again")
        var settings = ContextSettings()
        settings.writing = old
        let row = try #require(SettingsContributions.binding(for: "writing.instructions"))
        #expect(row.get(settings) == .text(SuggestParts.original + "\n\nUse British spelling."))
        row.set(&settings, .text("Plain."))
        #expect(WriterSettingsMap.told(settings.writing) == "Plain." && settings.writing.toldInFull)
        row.set(&settings, .text(nil))
        #expect(WriterSettingsMap.told(settings.writing) == nil, "the original can be put back")
    }

    @Test func aNoteIsFromTheDayItSays() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        func month(_ front: String) -> Int? {
            WriterSources.day(MarkdownDocument(parsing: "---\n\(front)\n---\nText."), now: now).map { Calendar.current.component(.month, from: $0) }
        }
        #expect(month("date: 2026-10-14") == 10 && month("created: \"2026-03-02T08:00\"") == 3)
        #expect(month("date: 2027-10-14") == nil && month("date: soon") == nil && month("title: x") == nil && month("date: 2026-99-01") == nil)
    }

    @Test func modelNamesAsTheBoardWritesThem() {
        #expect(WriterStrip.title(model: "muse-ember-1.1", seconds: 0.4) == "Muse Ember 1.1, 0.4 s")
        #expect(WriterStrip.title(model: "claude-opus-5-6", seconds: 1.14) == "Opus 5.6, 1.1 s")
        #expect(WriterStrip.title(model: "gpt-6.1-terra", seconds: 0.9) == "GPT 6.1 Terra, 0.9 s")
        #expect(WriterSettingsMap.displayName("something-else") == "something-else")
    }

    @Test func clientsGetTheirModelAndOnlyTheFirstKeepsThinking() {
        var base = ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "base", reasoningEffort: "low"), apiKey: "k")
        base.fallbackModel = "backup"
        let clients = WriterClients.make(models: ["a", "b"], base: base)
        #expect(clients.map(\.config.model) == ["a", "b"])
        #expect(clients[0].config.reasoningEffort == "low" && clients[0].fallbackModel == "backup")
        #expect(clients[1].config.reasoningEffort == nil && clients[1].fallbackModel == nil)
    }
}

@MainActor
@Suite struct WriterKeysTests {
    func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    @Test func theDefaultKeysAndWhatEachDoes() {
        let keys = WriterKeys(GeneralSettings())
        #expect(keys.key(for: event(48), showing: true) == .takeAll)
        #expect(keys.key(for: event(124, [.option, .numericPad, .function]), showing: true) == .takeWord)
        #expect(keys.key(for: event(48, .control), showing: true) == .nextModel)
        #expect(keys.key(for: event(48, [.control, .shift]), showing: true) == .previousModel)
        #expect(keys.key(for: event(53), showing: true) == .clear)
        #expect(keys.key(for: event(42, .option), showing: false) == .suggestNow)
        #expect(keys.key(for: event(42, .option), showing: true) == .suggestNow)
    }

    @Test func withoutASuggestionOnlyTheAskKeyIsTaken() {
        let keys = WriterKeys(GeneralSettings())
        #expect(keys.key(for: event(48), showing: false) == nil)
        #expect(keys.key(for: event(124, .option), showing: false) == nil)
        #expect(keys.key(for: event(48, .control), showing: false) == nil)
        #expect(keys.key(for: event(53), showing: false) == nil)
        // Another chord, or a plain letter, is never taken.
        #expect(keys.key(for: event(0), showing: true) == nil)
        #expect(keys.key(for: event(48, .command), showing: true) == nil)
    }

    @Test func aKeyChangedInSettingsMoves() {
        var general = GeneralSettings()
        general.keys["takeSuggestion"] = "control+space"
        let keys = WriterKeys(general)
        #expect(keys.key(for: event(49, .control), showing: true) == .takeAll)
        #expect(keys.key(for: event(48), showing: true) == nil)
        // A key nobody can read falls back to the default.
        general.keys["takeSuggestion"] = "banana"
        #expect(WriterKeys(general).takeAll == KeyChord(key: "tab"))
    }
}

@MainActor
@Suite struct WriterPrivacyTests {
    final class Fake { var text: String? = "plain"; var file: URL?; var has = true; var date = Date(timeIntervalSince1970: 1000) }

    func privacy(_ fake: Fake, vault: BaseVault) -> WriterPrivacy {
        WriterPrivacy(.init(text: { fake.text }, file: { fake.file }, vault: { vault }, hasNote: { fake.has }), now: { fake.date })
    }

    func tempVault() -> BaseVault {
        BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-writer-\(UUID().uuidString)", isDirectory: true))
    }

    @Test func plainTextMayBeReadAndPrivateTextNever() {
        let fake = Fake(), vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let gate = privacy(fake, vault: vault)
        #expect(gate.mayRead())
        fake.text = "notes #private here"
        gate.textChanged()
        #expect(!gate.mayRead())
    }

    @Test func anythingUnknownSaysNo() {
        let fake = Fake(), vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        fake.has = false
        #expect(!privacy(fake, vault: vault).mayRead())
        fake.has = true
        fake.text = nil
        #expect(!privacy(fake, vault: vault).mayRead())
    }

    @Test func theAnswerIsKeptUntilTheTextChangesOrItGrowsOld() {
        let fake = Fake(), vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let gate = privacy(fake, vault: vault)
        _ = gate.mayRead(); _ = gate.mayRead(); _ = gate.mayRead()
        #expect(gate.checks == 1)
        gate.textChanged()
        _ = gate.mayRead()
        #expect(gate.checks == 2)
        fake.date = fake.date.addingTimeInterval(WriterPrivacy.lifetime + 0.01)
        _ = gate.mayRead()
        #expect(gate.checks == 3)
    }

    @Test func typingReadsTheListOnceAndScansTheTextOnceForEachKey() {
        let fake = Fake(), vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let gate = privacy(fake, vault: vault)
        for n in 0..<50 {
            fake.text = "plain text \(n)"
            gate.textChanged()
            // The suggester and the drawing each ask, several times a key.
            #expect(gate.mayRead()); #expect(gate.mayRead()); #expect(gate.mayRead())
        }
        #expect(gate.listReads == 1)
        #expect(gate.checks == 50)
    }

    @Test func theMomentBeforeSendingNothingKeptIsUsed() {
        let fake = Fake(), vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let gate = privacy(fake, vault: vault)
        #expect(gate.mayRead())
        // Made private by another program: no change seen here, within the lifetime.
        fake.text = "now #private"
        #expect(gate.mayRead())
        #expect(!gate.mayReadNow())
        #expect(!gate.mayRead())
    }

    @Test func anotherFileWithTheSameTextIsAskedAgain() {
        let fake = Fake(), vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let gate = privacy(fake, vault: vault)
        _ = gate.mayRead()
        fake.file = vault.root.appendingPathComponent("Other.md")
        _ = gate.mayRead()
        #expect(gate.checks == 2)
    }

    @Test func aPrivateWordIsNeverKeptFromAnEarlierPlainAnswer() {
        let fake = Fake(), vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let gate = privacy(fake, vault: vault)
        #expect(gate.mayRead())
        // The text changed within the lifetime: the old answer is not used.
        fake.text = "now #private"
        gate.textChanged()
        #expect(!gate.mayRead())
    }
}

@MainActor
@Suite struct WriterCoverTests {
    func body(_ system: String, _ user: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["model": "m", "messages": [["role": "system", "content": system], ["role": "user", "content": user]]])
    }

    final class Seen: ModelTransport, @unchecked Sendable {
        var body = Data()
        func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
            self.body = body
            return (200, Data())
        }
    }

    @Test func aPasswordInThePageIsBlackedOutBeforeItLeaves() async throws {
        let seen = Seen()
        let covering = CoveringTransport(base: seen)
        _ = try await covering.post(URL(string: "https://example.invalid")!, headers: [:], body: body("Continue.", "The admin password: hunter22 was shared."))
        let sent = String(decoding: seen.body, as: UTF8.self)
        #expect(!sent.contains("hunter22"))
        #expect(sent.contains("The admin"))
    }

    @Test func aRequestItCannotReadIsNotSent() async {
        let seen = Seen()
        let covering = CoveringTransport(base: seen)
        await #expect(throws: ModelError.self) {
            _ = try await covering.post(URL(string: "https://example.invalid")!, headers: [:], body: Data("not json".utf8))
        }
        #expect(seen.body.isEmpty)
    }

    @Test func fencesAndTokensKeepItQuiet() {
        let text = "intro\n```swift\nlet x = 1\n" as NSString
        #expect(WriterExtension.isInFence(text, caret: text.length))
        let closed = "intro\n```swift\nlet x = 1\n```\nafter" as NSString
        #expect(!WriterExtension.isInFence(closed, caret: closed.length))
        let token = "Some text ::sum" as NSString
        #expect(WriterExtension.isOnToken(in: token, caret: token.length))
        #expect(!WriterExtension.isOnToken(in: "Some text." as NSString, caret: 10))
    }

    @Test func tildeAndIndentedFencesAndMismatchedMarksAsMarkdownHasThem() {
        func inside(_ t: String) -> Bool { let n = t as NSString; return WriterExtension.isInFence(n, caret: n.length) }
        #expect(inside("a\n~~~\ncode\n"))
        #expect(!inside("a\n~~~\ncode\n~~~\nafter"))
        #expect(inside("a\n   ```\ncode\n"))
        #expect(!inside("a\n    ```\nnot a fence\n"))
        // A stray ``` inside a ~~~ block does not close it or flip it.
        #expect(inside("~~~\n```\ncode\n"))
        #expect(!inside("~~~\n```\ncode\n~~~\nafter"))
        // A closing fence is at least as long, with nothing after it.
        #expect(inside("````\n```\ncode\n"))
        #expect(inside("```\n``` swift\ncode\n"))
        #expect(!inside("```\ncode\n```  \nafter"))
    }
}
