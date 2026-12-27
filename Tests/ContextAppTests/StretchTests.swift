import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// A paragraph of three lines or so, with a number and a name to keep.
let stretchParagraph = "Priya wants a first look at findings by January 15 and the full report a week later. Testing stays after 8 PM because the call center is live until then, and nobody wants a repeat of March. Payroll is off the table."
let stretchLine = "Priya wants first findings by January 15."
let stretchPoints = "Priya wants a first look at findings by January 15. Testing stays after 8 PM. Payroll is off the table."
let stretchPlain = "Priya would like to see the first results by January 15. We only test after 8 PM. We leave payroll alone."

func stretchAnswer(_ line: String = stretchLine, _ points: String = stretchPoints, _ all: String = "All of it, told so that anybody can follow it.") -> String {
    let json = ["one_line": line, "key_points": points, "everything": all]
    return String(decoding: (try? JSONSerialization.data(withJSONObject: json)) ?? Data(), as: UTF8.self)
}

/// Text of this size for as long as `body` runs. The size is one setting for
/// the whole process, and other suites set it too while this one waits: `until`
/// gives them theirs meanwhile and takes this one back.
@MainActor
func withStretchSize(_ size: CGFloat, _ body: @MainActor () async throws -> Void) async throws {
    (StretchDesk.othersSize, StretchDesk.ownSize) = (ContextSettings.shared.fontSize, size)
    ContextSettings.shared.fontSize = size
    defer {
        ContextSettings.shared.fontSize = StretchDesk.othersSize
        StretchDesk.ownSize = nil
    }
    try await body()
}

/// A real page with the stretch on it, and a fake model.
@MainActor
final class StretchDesk {
    let desk: Desk
    let tv: ContextTextView
    let ext: StretchExtension
    let transport = WriterTransport()
    static var ownSize: CGFloat?
    static var othersSize = ContextSettings.shared.fontSize

    init(_ text: String, hasKey: Bool = true, library: Bool = false, loaded: Bool = true, size: NSSize = boardWindowSize, configure: (WriterTransport) -> Void = { _ in }) throws {
        desk = try Desk(text)
        transport.reply = { _, _ in stretchAnswer() }
        configure(transport)
        let window = desk.controller.window
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true)
        tv = library ? try desk.libraryView() : try desk.overlayView()
        ext = Self.make(transport, hasKey: hasKey)
        if loaded { StretchLedger.shared(for: desk.vault).loadNow() }
        tv.install([ext], scroll: try #require(tv.enclosingScrollView))
        desk.pump(0.1)
    }

    static func make(_ transport: WriterTransport, hasKey: Bool = true, ledger: StretchLedger? = nil) -> StretchExtension {
        StretchExtension(StretchEnvironment(
            hasKey: { hasKey },
            client: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport) },
            maxTokens: { nil }, privacy: { WriterExtension.privacy(for: $0) }, ledger: { ledger ?? .shared(for: $0) }))
    }

    func close() { desk.close() }

    func until(_ what: String = "", _ condition: () -> Bool) async {
        // The others have their text size only while this one sleeps.
        var isLent = false
        let came = await waitInTurns(what, pump: {
            desk.pump(0.005)
            guard Self.ownSize != nil else { return }
            ContextSettings.shared.fontSize = Self.othersSize
            isLent = true
        }) {
            if isLent { takeSizeBack() }
            isLent = false
            return condition()
        }
        #expect(came, "\(what): open \(ext.session != nil), says \(ext.session?.message ?? "nothing"), asked \(transport.bodies.count) times")
    }

    private func takeSizeBack() {
        guard let size = Self.ownSize else { return }
        Self.othersSize = ContextSettings.shared.fontSize
        ContextSettings.shared.fontSize = size
        // The page may have been drawn while the others had theirs.
        let at = range("\n").location + 1
        if at < (tv.string as NSString).length, (tv.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.pointSize != size { tv.restyleInPlace() }
    }

    func range(_ words: String = stretchParagraph) -> NSRange { (tv.string as NSString).range(of: words) }

    /// The middle of a paragraph's bottom edge, as the page has it.
    func edge(of words: String = stretchParagraph) throws -> NSPoint {
        let box = try #require(tv.rect(forCharacterRange: range(words)))
        return NSPoint(x: tv.bounds.midX, y: box.maxY)
    }

    /// Grabs the edge and pulls it to where a length is.
    func pull(to stop: StretchStop) throws {
        let start = ext.grip.frame.midY
        ext.grab(at: start)
        let layout = try #require(ext.layout())
        let place = stop == .everything ? layout.full : layout.place(of: stop)
        ext.pull(to: start + place - layout.box)
        ext.letGo()
    }

    func open(_ words: String = stretchParagraph) async throws {
        #expect(ext.open(range(words)))
        await until("the answer") { ext.stops.count == 3 && ext.session?.message == nil && transport.bodies.count > 0 && !waiting }
    }

    var waiting: Bool { ext.canvas.picture?.isWaiting == true || ext.isAsking }

    func event(_ code: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)
    }

    func key(_ code: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = []) {
        if let event = event(code, characters, flags: flags) { tv.keyDown(with: event) }
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: tv.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func file() throws -> String {
        desk.controller.flushNow()
        desk.time.pass(5)
        return try desk.file()
    }
}

/// 31 words: long enough to be a paragraph on its own.
private let longPoints = "Priya wants a first look at findings by January 15 and the full report later. Testing stays after 8 PM because the call center is live until then. Payroll is off the table."
/// As the app makes them: "# " and a title, then the text.
private let page = "# Call with Priya\n\n\(stretchParagraph)\n\nwho owns the jump box? ask Tom\n"

@MainActor
@Suite(.serialized) struct StretchTests {
    @Test func pullToOneLineAndBackToFullIsByteForByteWhatItWas() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        let before = Data(try d.desk.file().utf8), steps = d.tv.stepCount
        try await d.open()
        #expect(d.ext.stops == [.oneLine, .keyPoints, .everything])
        try d.pull(to: .oneLine)
        #expect(d.ext.shown == stretchLine)
        // Nothing counts yet: the page and the file are as they were.
        #expect(d.tv.string == page && d.tv.stepCount == steps)
        #expect(Data(try d.file().utf8) == before)
        try d.pull(to: .everything)
        #expect(d.ext.shown == stretchParagraph)
        d.ext.finish()
        #expect(d.ext.session == nil && d.tv.string == page && d.tv.stepCount == steps)

        // Now for real, and back again from what is kept.
        try await d.open()
        try d.pull(to: .oneLine)
        d.ext.finish()
        #expect(d.tv.string == page.replacingOccurrences(of: stretchParagraph, with: stretchLine))
        #expect(try d.file() == d.tv.string)
        #expect(d.ext.open(d.range(stretchLine)))
        #expect(d.ext.session?.stop == .oneLine && d.ext.shown == stretchLine)
        try d.pull(to: .everything)
        d.ext.finish()
        #expect(d.tv.string == page)
        #expect(Data(try d.file().utf8) == before)
        // One request for all of it: the lengths were kept.
        #expect(d.transport.bodies.count == 1)
    }

    @Test func itIsOneUndoStepAndRedoBringsItBack() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        d.tv.setSelectedRange(NSRange(location: (d.tv.string as NSString).length, length: 0))
        d.desk.type("x", into: d.tv)
        let typed = d.tv.string, steps = d.tv.stepCount
        try await d.open()
        try d.pull(to: .keyPoints)
        d.key(36, "\r")
        let short = typed.replacingOccurrences(of: stretchParagraph, with: stretchPoints)
        #expect(d.tv.string == short && d.tv.stepCount == steps + 1)
        #expect(d.tv.nextStep(undo: true) == "Stretch")
        // The caret is still behind the letter that was typed.
        #expect(d.tv.selectedRange().location == (short as NSString).length)
        d.tv.undo(nil)
        #expect(d.tv.string == typed)
        d.tv.redo(nil)
        #expect(d.tv.string == short)
        d.tv.undo(nil)
        d.tv.undo(nil)
        #expect(d.tv.string == page)
    }

    @Test func escAndCommandZPutEverythingBackAndTheTextStaysAsItWas() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        let steps = d.tv.stepCount
        for close in [{ d.key(53, "\u{1B}") }, { d.key(6, "z", flags: .command) }] {
            try await d.open()
            try d.pull(to: .oneLine)
            #expect(!d.ext.canvas.isHidden)
            close()
            #expect(d.ext.session == nil && d.ext.canvas.isHidden && d.ext.grip.isHidden)
            #expect(d.tv.string == page && d.tv.stepCount == steps)
            #expect(d.tv.insertionPointColor == ContextTheme.accent && d.tv.heightForChips == 0)
        }
        // The room that was made below is gone with it.
        let line = (d.tv.string as NSString).lineRange(for: d.range())
        let style = d.tv.textStorage?.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.paragraphSpacing == ContextTheme.bodyParagraph(prose: true).paragraphSpacing)
    }

    @Test func thePointerBringsTheGripWhichIsWhatTheMouseHits() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        let edge = try d.edge()
        d.ext.hover(at: NSPoint(x: edge.x, y: edge.y - 60))
        #expect(d.ext.grip.isHidden, "in the middle of the text there is only text")
        d.ext.hover(at: edge)
        #expect(!d.ext.grip.isHidden && d.ext.hovered == d.range())
        #expect(d.transport.bodies.isEmpty, "looking costs nothing")
        let middle = NSPoint(x: d.ext.grip.frame.midX, y: d.ext.grip.frame.midY)
        let content = try #require(d.tv.window?.contentView)
        #expect(content.hitTest(content.superview?.convert(d.tv.convert(middle, to: nil), from: nil) ?? .zero) === d.ext.grip)
        // The real mouse: down, up the page, and up.
        d.ext.grip.mouseDown(with: try d.mouse(.leftMouseDown, at: middle))
        #expect(d.ext.session?.grab != nil)
        await d.until("the answer") { !d.waiting }
        let layout = try #require(d.ext.layout())
        d.ext.grip.mouseDragged(with: try d.mouse(.leftMouseDragged, at: NSPoint(x: middle.x, y: middle.y - layout.full + layout.place(of: .keyPoints))))
        #expect(d.ext.session?.stop == .keyPoints && d.ext.shown == stretchPoints)
        d.ext.grip.mouseUp(with: try d.mouse(.leftMouseUp, at: middle))
        #expect(d.ext.session?.grab == nil && d.ext.session?.stop == .keyPoints)
        #expect(d.tv.string == page)
        // Typing hides the grip of a page that isn't open.
        d.ext.close()
        d.ext.hover(at: try d.edge())
        d.desk.type("y", into: d.tv)
        #expect(d.ext.grip.isHidden)
    }

    @Test func aClickBesideItKeepsWhatShowsAndOneOnItDoesNot() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        try d.pull(to: .keyPoints)
        d.desk.pump(0.1)
        #expect(!d.ext.clicked(at: d.tv.convert(NSPoint(x: d.tv.bounds.midX, y: d.ext.canvas.frame.minY + 30), to: nil)))
        #expect(d.ext.session != nil)
        #expect(d.ext.clicked(at: d.tv.convert(NSPoint(x: d.tv.bounds.midX, y: d.ext.canvas.frame.minY - 20), to: nil)))
        #expect(d.ext.session == nil && d.tv.string == page.replacingOccurrences(of: stretchParagraph, with: stretchPoints))
    }

    @Test func aPrivateNoteRefusesAndSendsNothing() async throws {
        for text in ["# Call #private\n\n\(stretchParagraph)\n", "---\ntype: pack\nclient_data: true\n---\n\(stretchParagraph)\n"] {
            let d = try StretchDesk(text)
            defer { d.close() }
            d.ext.hover(at: try d.edge())
            #expect(d.ext.grip.isHidden)
            #expect(!d.ext.open(d.range()))
            d.tv.setSelectedRange(NSRange(location: d.range().location + 3, length: 0))
            #expect(d.ext.openAtCaret()?.contains("private") == true)
            #expect(d.transport.bodies.isEmpty)
        }
    }

    @Test func aNoteMadePrivateOnTheDiskSinceIsNotSent() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        // The page doesn't know yet; the file does.
        try d.desk.saveOutside("---\ntags: [private]\n---\n" + page)
        #expect(d.ext.open(d.range()))
        await d.until("refused") { d.ext.session?.message != nil || d.ext.session == nil }
        #expect(d.transport.bodies.isEmpty)
        #expect(d.ext.session?.message == AIActionError.privateNote.message)
        #expect(d.ext.stops == [.everything])
    }

    /// The same short line in two notes: the full text may be of a private one.
    @Test func wordsKeptForAnotherNoteComeBackButNoAIGetsThem() async throws {
        let d = try StretchDesk("# Copy\n\n\(stretchLine)\n")
        defer { d.close() }
        #expect(StretchLedger.shared(for: d.desk.vault).keep(StretchRecord(
            at: Date(), path: "Scratch/Somebody.md", text: stretchLine, original: stretchParagraph, stop: .oneLine, level: 5)))
        #expect(d.ext.open(d.range(stretchLine)))
        #expect(d.ext.stops == [.oneLine, .everything] && d.ext.canvas.picture?.layout.hasSlider == false)
        d.ext.step(1)
        #expect(!d.ext.isAsking && d.transport.bodies.isEmpty)
        d.ext.finish()
        #expect(d.tv.string == "# Copy\n\n\(stretchParagraph)\n")
    }

    @Test func withoutAKeyThereIsNoGripButKeptWordsStillComeBack() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        try d.pull(to: .oneLine)
        d.ext.finish()
        let other = StretchDesk.make(d.transport, hasKey: false)
        d.tv.install([other], scroll: try #require(d.tv.enclosingScrollView))
        #expect(other.open(d.range(stretchLine)))
        #expect(other.stops == [.oneLine, .everything])
        #expect(other.canvas.picture?.layout.hasSlider == false && other.canvas.picture?.hint == StretchExtension.hintWithoutAI)
        other.step(1)
        other.finish()
        #expect(d.tv.string == page)
        #expect(!other.open(d.range()))
        d.tv.setSelectedRange(NSRange(location: d.range().location + 3, length: 0))
        #expect(other.openAtCaret() == ModelError.missingKey.message)
        #expect(d.transport.bodies.count == 1)
    }

    @Test func theWordsComeBackAfterARestartAlsoWhenTheShortTextWasEdited() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        try d.pull(to: .keyPoints)
        d.ext.finish()
        // As a new launch reads it: from the file, with a broken line in it.
        let file = StretchLedger(vault: d.desk.vault).file
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"at\": 1, \"te".utf8))
        try handle.close()
        let fresh = StretchLedger(vault: d.desk.vault)
        var loaded = false
        fresh.load { loaded = true }
        await d.until("read") { loaded }
        let path = d.desk.vault.relativePath(of: d.desk.url)
        #expect(fresh.record(of: stretchPoints, in: nil)?.original == stretchParagraph)
        let edited = stretchPoints.replacingOccurrences(of: "Payroll", with: "And payroll")
        #expect(fresh.record(of: edited, in: path) == nil && fresh.edited(edited, in: path)?.original == stretchParagraph)
        #expect(fresh.edited(edited, in: "Scratch/Other.md") == nil)
        #expect(fresh.edited("Something else that was never pulled at all.", in: path) == nil)
        // And a line after the broken one is read too.
        #expect(fresh.keep(StretchRecord(at: Date(), path: path, text: "a", original: "b c", stop: .oneLine, level: 5)))
        #expect(StretchLedger.read(file).map(\.text) == [stretchPoints, "a"])
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o600)
    }

    @Test func theSliderAsksForAnotherReaderAndPullingAllTheWayIsAlwaysTheOwnWords() async throws {
        let d = try StretchDesk(page) { transport in
            transport.reply = { _, _ in stretchAnswer() }
        }
        defer { d.close() }
        try await d.open()
        try d.pull(to: .keyPoints)
        d.transport.reply = { _, _ in stretchAnswer(stretchLine, stretchPlain) }
        d.ext.canvas.slider.choose(1)
        #expect(d.ext.shown == nil && d.ext.canvas.picture?.isWaiting == true, "what was there is dimmed, never blank")
        await d.until("plainer") { d.ext.shown == stretchPlain }
        #expect(d.transport.bodies.count == 2)
        try d.pull(to: .everything)
        #expect(d.ext.shown == stretchParagraph && d.ext.canvas.slider.value == StretchRequest.ownWords)
        d.ext.canvas.slider.choose(1)
        #expect(d.ext.shown?.hasPrefix("All of it") == true)
        d.ext.finish()
        #expect(d.tv.string == page.replacingOccurrences(of: stretchParagraph, with: "All of it, told so that anybody can follow it."))
        #expect(d.transport.bodies.count == 2)
        d.tv.undo(nil)
        #expect(d.tv.string == page)
    }

    @Test func aFailedRequestSaysSoAndTheNextPullAsksAgain() async throws {
        let d = try StretchDesk(page) { $0.reply = { _, _ in "no" } }
        defer { d.close() }
        #expect(d.ext.open(d.range()))
        d.ext.step(-1)
        #expect(d.ext.session?.stop == .keyPoints && d.ext.shown == nil)
        await d.until("said") { d.ext.session?.message != nil }
        #expect(d.ext.session?.stop == .everything && d.ext.shown == stretchParagraph)
        d.transport.reply = { _, _ in stretchAnswer() }
        d.ext.grab(at: 0)
        #expect(d.ext.session?.message == nil)
        await d.until("answered") { d.ext.stops.count == 3 && !d.waiting }
        d.ext.letGo()
        #expect(d.transport.bodies.count == 2)
    }

    @Test func aLengthThatChangedANumberIsLeftOut() async throws {
        let d = try StretchDesk(page) { $0.reply = { _, _ in stretchAnswer("Priya wants findings by January 16.") } }
        defer { d.close() }
        #expect(d.ext.open(d.range()))
        d.ext.step(-1)
        d.ext.step(-1)
        #expect(d.ext.session?.stop == .oneLine)
        await d.until("answered") { !d.waiting }
        #expect(d.ext.stops == [.keyPoints, .everything] && d.ext.session?.stop == .keyPoints)
    }

    @Test func aPasswordIsNeverSentAlsoWhenItsLabelIsInAnotherLine() async throws {
        let secret = "xK9#mQ2$vL7pW4nR"
        let text = "# Access\n\n- Password:\n\(secret)\n\(stretchParagraph)\n"
        let d = try StretchDesk(text)
        defer { d.close() }
        #expect(d.ext.open(d.range("\(secret)\n\(stretchParagraph)")))
        await d.until("sent") { !d.transport.bodies.isEmpty }
        #expect(!d.transport.bodies.contains { $0.contains(secret) || $0.contains("xK9") })
        #expect(d.transport.bodies.first?.contains("Priya wants a first look") == true)
        // Only the paragraph goes, not the page.
        #expect(d.transport.bodies.first?.contains("Access") == false)
    }

    @Test func typingInItEndsItAndTypingBesideItOnlyMovesIt() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        try d.pull(to: .oneLine)
        d.tv.insertText("Two ", replacementRange: NSRange(location: 2, length: 0))
        #expect(d.ext.session?.range == d.range())
        d.ext.finish()
        #expect(d.tv.string == page.replacingOccurrences(of: stretchParagraph, with: stretchLine).replacingOccurrences(of: "# Call", with: "# Two Call"))
        d.tv.undo(nil)
        try await d.open()
        try d.pull(to: .oneLine)
        d.tv.insertText("!", replacementRange: NSRange(location: d.range().location + 5, length: 0))
        #expect(d.ext.session == nil && d.ext.canvas.isHidden)
        #expect(d.tv.string.contains("Priya!"))
    }

    @Test func anotherNoteOnThePageEndsIt() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        try d.pull(to: .oneLine)
        d.desk.controller.newNote()
        d.desk.pump(0.1)
        #expect(d.ext.session == nil && d.ext.canvas.isHidden)
        #expect(try d.desk.file() == page)
    }

    @Test func itWorksInVimAndIsItsOwnStepThere() async throws {
        let d = try StretchDesk(page)
        defer { d.tv.setVim(on: false); d.close() }
        d.tv.setVim(on: true)
        try await d.open()
        try d.pull(to: .keyPoints)
        d.ext.finish()
        #expect(d.tv.string == page.replacingOccurrences(of: stretchParagraph, with: stretchPoints))
        d.tv.undo(nil)
        #expect(d.tv.string == page)
    }

    @Test func itWorksInTheLibraryAtBothTextSizesAndInANarrowWindow() async throws {
        for text in [18.0, 22.0] { try await withStretchSize(text) {
            let d = try StretchDesk(page, library: true)
            defer { d.close() }
            try await d.open()
            try d.pull(to: .keyPoints)
            let picture = try #require(d.ext.canvas.picture)
            #expect(!picture.layout.isWide, "700 points leave no room beside the page")
            #expect(picture.column.maxX <= d.tv.bounds.width && picture.layout.row != nil)
            d.ext.finish()
            #expect(d.tv.string == page.replacingOccurrences(of: stretchParagraph, with: stretchPoints))
        } }
    }

    @Test func whatLiesOverThePageCoversItsWordsAndPushesTheNextLinesDown() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        let next = d.range("who owns")
        try await d.open()
        for stop in [StretchStop.oneLine, .keyPoints, .everything] {
            try d.pull(to: stop)
            d.desk.pump(0.1)
            let box = try #require(d.tv.rect(forCharacterRange: d.range())), below = try #require(d.tv.rect(forCharacterRange: next))
            let canvas = d.ext.canvas.frame
            #expect(canvas.minY < box.minY && canvas.maxY > box.maxY)
            #expect(below.minY >= canvas.maxY - 2, "\(stop): \(below.minY) under \(canvas.maxY)")
        }
    }

    @Test func aParagraphAtTheEndOfALongNoteHasRoomForItsSlider() async throws {
        let filler = (1...80).map { "\($0). A line of the list" }.joined(separator: "\n")
        let d = try StretchDesk("# Long\n\n\(filler)\n\n\(stretchParagraph)")
        defer { d.close() }
        d.tv.scrollRangeToVisible(d.range())
        try await d.open()
        try d.pull(to: .keyPoints)
        d.desk.pump(0.1)
        #expect(d.tv.frame.height >= d.ext.canvas.frame.maxY - 1)
        let visible = try #require(d.tv.enclosingScrollView?.contentView.bounds)
        #expect(visible.contains(NSPoint(x: visible.midX, y: d.ext.canvas.frame.minY + 20)))
        #expect(visible.contains(NSPoint(x: visible.midX, y: d.ext.canvas.frame.maxY - 40)))
    }

    @Test func thePageGoesNoFurtherThanItHasToAndComesBack() async throws {
        let long = Array(repeating: stretchParagraph, count: 9).joined(separator: " ")
        let d = try StretchDesk("Call with Priya\n\(long)\n\nwho owns the jump box? ask Tom\n")
        defer { d.close() }
        let clip = try #require(d.tv.enclosingScrollView?.contentView)
        let start = clip.bounds.minY
        try await d.open(long)
        d.ext.step(-1)
        d.desk.pump(0.05)
        // Shorter, it all fits: the title stays where it was.
        #expect(abs(clip.bounds.minY - start) < 1)
        d.ext.step(1)
        d.desk.pump(0.05)
        d.ext.step(0)
        #expect(clip.bounds.maxY >= d.ext.canvas.frame.minY + (d.ext.canvas.picture?.layout.total ?? .infinity) - 1)
        d.ext.step(-1)
        d.desk.pump(0.05)
        #expect(abs(clip.bounds.minY - start) < 1)
        for _ in 0..<3 {
            d.key(53, "\u{1B}")
            #expect(d.ext.open(d.range(long)))
            d.desk.pump(0.05)
        }
        d.key(53, "\u{1B}")
        d.desk.pump(0.05)
        let style = d.tv.textStorage?.attribute(.paragraphStyle, at: d.range(long).location, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.paragraphSpacing == ContextTheme.bodyParagraph(prose: true).paragraphSpacing)
    }

    /// Key points of a paragraph of this length keep most of its words, so an
    /// edited full text also looks like them.
    @Test func aFullParagraphThatWasEditedIsNeverTakenForItsShortText() async throws {
        let full = "Tom owns the jump box and will rotate its keys on Friday. The client wants a daily call at 9. Nobody touches the billing servers until legal has signed the letter, and that may take until the end of the month because the person who signs it is away this week."
        let points = "Tom owns the jump box and will rotate its keys on Friday. The client wants a daily call at 9. Nobody touches the billing servers until legal has signed the letter this month."
        let d = try StretchDesk("# Plan\n\n\(full)\n\nTom rotates the keys on Monday.\n") { $0.reply = { _, _ in stretchAnswer("Tom rotates the keys on Friday.", points) } }
        defer { d.close() }
        try await d.open(full)
        try d.pull(to: .keyPoints)
        d.ext.finish()
        #expect(d.tv.string.contains(points))
        d.tv.undo(nil)
        d.tv.insertText(" Ada pays.", replacementRange: NSRange(location: NSMaxRange(d.range(full)), length: 0))
        let edited = full + " Ada pays."
        #expect(d.ext.open(d.range(edited)))
        #expect(d.ext.session?.stop == .everything && d.ext.session?.original == edited && d.ext.session?.isEdited == false)
        await d.until("the answer") { !d.waiting }
        // The model shortens what is there now.
        #expect(d.transport.bodies.last?.contains("Ada pays.") == true)
        try d.pull(to: .oneLine)
        try d.pull(to: .everything)
        d.ext.finish()
        #expect(d.tv.string.contains(edited))
        // A line that only sounds like the short one is not that paragraph.
        try await d.open(edited)
        try d.pull(to: .oneLine)
        d.ext.finish()
        #expect(d.tv.string == "# Plan\n\nTom rotates the keys on Friday.\n\nTom rotates the keys on Monday.\n")
        for place in ["Monday", "Friday"] {
            d.tv.setSelectedRange(d.range(place))
            #expect((d.ext.openAtCaret() == nil) == (place == "Friday"))
        }
        d.ext.close()
        d.tv.undo(nil)
        d.tv.setSelectedRange(d.range("Monday"))
        #expect(d.ext.openAtCaret() != nil, "the full text stands there, and was edited")
    }

    @Test func aShortTextThatWasEditedStillHasItsFullOneAndSaysWhatThatLeavesOut() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        try d.pull(to: .oneLine)
        d.ext.finish()
        d.tv.insertText(" Ada pays.", replacementRange: NSRange(location: NSMaxRange(d.range(stretchLine)), length: 0))
        let edited = stretchLine + " Ada pays."
        d.tv.setSelectedRange(d.range("Ada"))
        #expect(d.ext.openAtCaret() == nil)
        #expect(d.ext.session?.range == d.range(edited) && d.ext.session?.stop == .oneLine && d.ext.shown == edited)
        #expect(d.ext.canvas.picture?.hint == StretchExtension.hintEdited && d.ext.canvas.picture?.isMessage == true)
        try d.pull(to: .everything)
        #expect(d.ext.shown == stretchParagraph && d.ext.canvas.picture?.hint == StretchExtension.hintEdited)
        d.ext.finish()
        #expect(d.tv.string == page)
        d.tv.undo(nil)
        #expect(d.tv.string.contains(edited))
    }

    /// A launch: the file of kept words is there and nobody has read it.
    @Test func theFirstThingAfterALaunchKnowsTheFullText() async throws {
        for (short, stop) in [(stretchLine, StretchStop.oneLine), (longPoints, .keyPoints)] {
            let d = try StretchDesk("# Call\n\n\(short)\n", loaded: false)
            defer { d.close() }
            let path = d.desk.vault.relativePath(of: d.desk.url)
            #expect(StretchLedger(vault: d.desk.vault).keep(StretchRecord(at: Date(), path: path, text: short, original: stretchParagraph, stop: stop, level: 5)))
            let ledger = StretchLedger.shared(for: d.desk.vault)
            #expect(!ledger.isLoaded)
            // The pointer waits for them.
            d.ext.hover(at: try d.edge(of: short))
            #expect(d.ext.grip.isHidden && !ledger.isLoaded)
            await d.until("the grip") { !d.ext.grip.isHidden }
            #expect(ledger.isLoaded)

            // The menu doesn't have to.
            let other = StretchLedger(vault: d.desk.vault), ext = StretchDesk.make(d.transport, ledger: other)
            d.tv.install([ext], scroll: try #require(d.tv.enclosingScrollView))
            d.tv.setSelectedRange(NSRange(location: d.range(short).location + 3, length: 0))
            #expect(!other.isLoaded && ext.openAtCaret() == nil)
            #expect(ext.session?.stop == stop && ext.session?.original == stretchParagraph)
            ext.close()
        }
    }

    /// Every record used to be compared with every line after each letter.
    @Test func aLongNoteIsReadOnceAndNoLineIsComparedThatNobodyPointsAt() async throws {
        let filler = (1...3000).map { "Line \($0) of the log says nothing much" }.joined(separator: "\n\n")
        let d = try StretchDesk("# Long\n\n\(stretchParagraph)\n\n\(filler)\n")
        defer { d.close() }
        let ledger = StretchLedger.shared(for: d.desk.vault), path = d.desk.vault.relativePath(of: d.desk.url)
        for i in 0..<45 {
            #expect(ledger.keep(StretchRecord(at: Date(), path: path, text: "Line \(i) of the plan said so", original: "\(stretchParagraph) \(i)", stop: .oneLine, level: 5)))
        }
        d.tv.setSelectedRange(NSRange(location: 6, length: 0))
        d.desk.type("x", into: d.tv)
        d.tv.scrollRangeToVisible(NSRange(location: 0, length: 0))
        d.desk.pump(0.1)
        let before = ledger.compared
        d.ext.hover(at: try d.edge())
        #expect(!d.ext.grip.isHidden)
        #expect(ledger.compared - before <= 1)
        // The same words again cost nothing.
        for _ in 0..<20 { d.ext.hover(at: nil); d.ext.hover(at: try d.edge()) }
        #expect(ledger.compared - before <= 1)
    }

    @Test func anAIsChangeThatComesInMeanwhileEndsItAndTheNoteStaysAsItWas() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        try d.pull(to: .keyPoints)
        _ = try d.desk.suggest(find: "a week later", replace: "two weeks later")
        d.desk.controller.openNotes.held.hear([])
        await d.desk.settleHeld()
        await d.until("ended") { d.ext.session == nil }
        #expect(d.tv.held != nil && d.ext.canvas.isHidden && d.ext.grip.isHidden)
        #expect(d.tv.insertionPointColor == ContextTheme.accent)
        #expect(!d.ext.open(d.range()))
        #expect(!d.tv.string.contains(stretchPoints))
    }

    @Test func otherKeysDoNothingUnseenAndCommandsAreForThePage() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        d.tv.setSelectedRange(NSRange(location: (page as NSString).length, length: 0))
        try await d.open()
        try d.pull(to: .keyPoints)
        d.key(51, "\u{7F}")
        d.key(0, "a")
        d.key(2, "d", flags: .control)
        d.key(36, "\r", flags: .shift)
        #expect(d.tv.string == page && d.ext.shown == stretchPoints && d.ext.session != nil)
        #expect(!d.ext.keyDown(try #require(d.event(8, "c", flags: .command))))
        #expect(d.ext.session == nil && d.tv.string == page && d.tv.insertionPointColor == ContextTheme.accent)
    }

    @Test func vimsNormalModeKeepsItsBlockAlone() async throws {
        let d = try StretchDesk(page)
        defer { d.tv.setVim(on: false); d.close() }
        d.tv.setVim(on: true)
        d.key(53, "\u{1B}")
        #expect(d.tv.insertionPointColor == .clear)
        try await d.open()
        #expect(d.ext.escape())
        #expect(d.tv.insertionPointColor == .clear)
    }

    /// The board's own paragraph at the text size of someone who likes it
    /// large: its bottom edge is reached by scrolling its top away.
    @Test func theSliderIsInSightAfterALongParagraphWasScrolledToItsEdge() async throws {
        let long = Array(repeating: stretchParagraph, count: 9).joined(separator: " ")
        for size in [18.0, 22.0] { try await withStretchSize(size) {
            let d = try StretchDesk("# Call with Priya\n\n\(long)\n\nwho owns the jump box? ask Tom\n")
            defer { d.close() }
            let clip = try #require(d.tv.enclosingScrollView?.contentView)
            @MainActor func isInSight(_ what: String) {
                d.desk.pump(0.05)
                // The view itself also covers the words of the page further down.
                let top = d.ext.canvas.frame.minY, bottom = top + (d.ext.canvas.picture?.layout.total ?? .infinity), seen = clip.bounds
                #expect(top >= seen.minY && bottom <= seen.maxY + 1, "\(size), \(what): \(top) to \(bottom) in \(seen)")
            }
            clip.scroll(to: NSPoint(x: 0, y: try d.edge(of: long).y - clip.bounds.height + 40))
            try await d.open(long)
            d.ext.step(-1)
            isInSight("key points")
            d.ext.step(-1)
            isInSight("one line")
            d.ext.step(1)
            d.ext.step(1)
            d.ext.step(-1)
            isInSight("key points again")
            // With the mouse, from the edge.
            d.ext.close()
            clip.scroll(to: NSPoint(x: 0, y: try d.edge(of: long).y - clip.bounds.height + 40))
            try await d.open(long)
            try d.pull(to: .keyPoints)
            isInSight("pulled")
        } }
    }

    /// Three lines, as most paragraphs have: no empty room in the box.
    @Test func anEverydayParagraphsBoxEndsWithItsWords() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        try await d.open()
        let layout = try #require(d.ext.layout())
        #expect(layout.box == 2 * StretchLayout.pad + layout.everything)
        for stop in [StretchStop.keyPoints, .oneLine, .keyPoints, .everything] {
            try d.pull(to: stop)
            #expect(d.ext.session?.stop == stop)
        }
    }

    @Test func snippetsAndWaitingChangesHaveNoGrip() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        _ = try d.desk.suggest(find: "ask Tom", replace: "ask Ada")
        d.desk.controller.openNotes.held.hear([])
        await d.desk.settleHeld()
        #expect(d.tv.held != nil)
        d.ext.hover(at: try d.edge())
        #expect(d.ext.grip.isHidden)
    }

    @Test func theMenuItemOpensItAndTheKeysDoTheRest() async throws {
        let d = try StretchDesk(page)
        defer { d.close() }
        d.tv.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(d.ext.openAtCaret() != nil, "the title is no paragraph")
        d.tv.setSelectedRange(NSRange(location: d.range().location + 10, length: 0))
        #expect(d.ext.openAtCaret() == nil)
        await d.until("the answer") { !d.waiting }
        d.key(126) // up: shorter
        #expect(d.ext.session?.stop == .keyPoints)
        d.key(126)
        d.key(126)
        #expect(d.ext.session?.stop == .oneLine)
        d.key(125)
        #expect(d.ext.session?.stop == .keyPoints)
        d.key(123) // left: plainer
        #expect(d.ext.session?.level == StretchRequest.ownWords - 1)
        await d.until("plainer") { !d.waiting }
        d.key(36, "\r")
        #expect(d.tv.string == page.replacingOccurrences(of: stretchParagraph, with: stretchPoints))
    }
}

@Suite struct StretchLayoutTests {
    @Test func theNumbersOfTheBoard() {
        // Board 26: lines of 30, two of them, and a fit that ends 186 above the window's edge.
        let l = StretchLayout(oneLine: 30, keyPoints: 60, everything: 690, fit: 422, stop: .keyPoints)
        #expect(l.box == 118 && l.region == 422)
        #expect(l.away?.top == 122 && l.away?.height == 300)
        #expect(l.bars.count == 9 && l.bars.first == 148)
        #expect(l.oneLineLabel == 18 && l.keyPointsLabel == 132 && l.everythingLabel == 388 && l.count == 54)
        #expect(l.ruler?.top == 132 && l.ruler?.height == 270)
        #expect(l.slider == 450 && l.hintTop == 508)
    }

    @Test func theCountNeverLiesOnALabelAndTheEdgeIsAlwaysSomeLength() {
        for lines in 1...30 {
            for points in 1...6 {
                var l = StretchLayout(oneLine: 28, keyPoints: 28 * CGFloat(points), everything: 28 * CGFloat(max(lines, points)), fit: 420, stop: .everything)
                for stop in StretchStop.allCases {
                    l.stop = stop
                    l.pulled = nil
                    #expect(l.stop(at: stop == .everything ? l.full : l.place(of: stop), among: StretchStop.allCases) == stop)
                    #expect(l.box <= l.region)
                    if let ruler = l.ruler { #expect(ruler.top >= l.count + StretchLayout.countHeight || ruler.top + ruler.height <= l.count) }
                    #expect(l.everythingLabel - l.keyPointsLabel >= StretchLayout.labelStep && l.keyPointsLabel - l.oneLineLabel >= StretchLayout.labelStep)
                    for edge in stride(from: l.place(of: .oneLine), through: l.full, by: 7) {
                        l.pulled = edge
                        for label in [l.oneLineLabel, l.keyPointsLabel, l.everythingLabel] {
                            #expect(l.count >= label + 19 || l.count + 44 <= label, "\(lines) lines, \(points), edge \(edge)")
                        }
                    }
                }
            }
        }
    }
}
