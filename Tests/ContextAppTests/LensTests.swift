import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// Says back what it is asked, the way a lens wants it. `said` makes one cell
/// of the words of one.
func lensAnswer(_ page: String, _ said: (String) -> String = { $0 + " indeed" }) -> String {
    let json = (try? JSONSerialization.jsonObject(with: Data(page.utf8))) as? [String: Any]
    let items = (json?["items"] as? [[String: Any]] ?? []).map { item -> [String: Any] in
        var out: [String: Any] = ["id": item["id"] ?? 0]
        if let cells = item["cells"] as? [String] { out["cells"] = cells.map(said) }
        if let text = item["text"] as? String { out["text"] = said(text) }
        return out
    }
    return String(decoding: (try? JSONSerialization.data(withJSONObject: ["items": items])) ?? Data(), as: UTF8.self)
}

/// Holds every request back until it is opened, like the question about a large
/// job.
final class LensGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting = 0
    var count: Int { lock.withLock { waiting } }
    func open() { lock.withLock { isOpen = true } }
    func wait() async throws {
        lock.withLock { waiting += 1 }
        while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(5)) }
    }
}

/// A real page with a lens on it, and a fake model.
@MainActor
final class LensDesk {
    let desk: Desk
    let tv: ContextTextView
    let ext: LensExtension
    let transport = WriterTransport()

    init(_ text: String, hasKey: Bool = true, library: Bool = false, size: NSSize = boardWindowSize, rest: TimeInterval = 0.05, gate: LensGate? = nil, configure: (LensDesk) throws -> Void = { _ in }) throws {
        desk = try Desk(text)
        transport.reply = { _, page in lensAnswer(page) }
        let window = desk.controller.window, transport = transport
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true)
        tv = library ? try desk.libraryView() : try desk.overlayView()
        ext = LensExtension(LensEnvironment(
            hasKey: { hasKey },
            client: {
                var client = ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport)
                if let gate { client.gate = { _, _, _, _ in try await gate.wait(); return nil } }
                return client
            },
            model: { "m" }, maxTokens: { nil }, privacy: { WriterExtension.privacy(for: $0) }, cache: LensCache(), rest: rest))
        try configure(self)
        tv.install([ext], scroll: try #require(tv.enclosingScrollView))
        desk.pump(0.1)
        tv.enclosingScrollView?.contentView.scroll(to: .zero)
    }

    func close() { ext.close(); desk.close() }

    func until(_ what: String = "", _ condition: () -> Bool) async {
        let came = await waitInTurns(what, pump: { desk.pump(0.005) }, condition)
        #expect(came, "\(what): open \(ext.isOpen), says \(ext.model.said), asked \(transport.bodies.count) times")
    }

    /// Until the lens lies still, everything is read and nothing is on its way.
    func settle() async { await until("still") { ext.isResting && ext.ground?.isFull == true && !ext.isAsking } }

    func open(_ lens: Lens = .client) async {
        #expect(ext.open() == nil)
        ext.choose(lens)
        await settle()
    }

    /// Puts the lens over these words.
    func hold(over words: String) async throws {
        try put(over: words)
        await settle()
    }

    func put(over words: String) throws {
        tv.scrollRangeToVisible((tv.string as NSString).range(of: words))
        let glass = try #require(ext.overlay?.glass), box = try #require(tv.rect(forCharacterRange: (tv.string as NSString).range(of: words)))
        tv.enclosingScrollView?.layoutSubtreeIfNeeded()
        let place = try #require(ext.overlay).convert(box, from: tv)
        ext.move(to: NSPoint(x: glass.frame.minX, y: place.midY - glass.frame.height / 2))
    }

    /// What the lens shows of the line with these words.
    func shown(_ words: String) -> LensSight? {
        guard let ground = ext.ground, let index = ground.page.index(at: (tv.string as NSString).range(of: words).location) else { return nil }
        return ext.spots().first { $0.index == index }?.sight
    }

    func reading(_ words: String) -> LensReading? { if case .reading(let reading)? = shown(words) { reading } else { nil } }

    func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        try #require(ext.overlay?.glass).keyDown(with: event)
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func file() throws -> String {
        desk.controller.flushNow()
        desk.time.pass(5)
        return try desk.file()
    }
}

let lensPage = """
# Larkspur findings

The gateway runs 9.1.4 build 2207, out of support since March, and prints that on /remote/login.

| Finding | Severity | Evidence |
| --- | --- | --- |
| Password reset link never expires | High | No TTL on token |
| VPN portal shows its version | High | Banner on /remote/login |
| Session survives sign-out | Medium | JWT not revoked |

Note to self: Tom was annoyed about the VPN one. Go easy.

"""

@MainActor
@Suite(.serialized) struct LensTests {
    // MARK: - Holding it

    @Test func itOpensMovesAndClosesAndNothingOfThePageChanges() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        let before = Data(try d.file().utf8), steps = d.tv.stepCount, looks = NSAttributedString(attributedString: try #require(d.tv.textStorage)), caret = d.tv.selectedRange()
        await d.open()
        let glass = try #require(d.ext.overlay?.glass)
        #expect(d.tv.window?.firstResponder === glass)
        let start = glass.frame.origin
        try d.key(125)
        #expect(glass.frame.minY > start.y && glass.frame.minX == start.x)
        try d.key(126)
        #expect(glass.frame.origin == start)
        try d.key(124)
        #expect(glass.frame.minX == start.x + 24)
        try d.key(123, flags: .shift)
        #expect(glass.frame.minX == start.x + 24 - 120)
        for lens in Lens.all { d.ext.choose(lens); await d.settle(); d.desk.pump(0.02) }
        try d.key(53)
        #expect(!d.ext.isOpen && d.ext.overlay == nil && glass.window == nil)
        #expect(d.tv.window?.firstResponder === d.tv && d.tv.selectedRange() == caret)
        #expect(d.tv.string == lensPage && d.tv.stepCount == steps)
        #expect(d.tv.textStorage?.isEqual(to: looks) == true)
        #expect(Data(try d.file().utf8) == before)
        // The page's own Esc puts it away as well, once.
        await d.open()
        #expect(d.ext.escape() && !d.ext.isOpen && !d.ext.escape())
    }

    @Test func theMouseDragsItAndEveryOtherClickIsThePages() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        await d.open()
        let overlay = try #require(d.ext.overlay), glass = overlay.glass, start = glass.frame.origin
        let middle = glass.convert(NSPoint(x: glass.bounds.midX, y: glass.bounds.midY), to: nil)
        let content = try #require(d.tv.window?.contentView)
        func hit(_ point: NSPoint) -> NSView? { content.hitTest(content.superview?.convert(point, from: nil) ?? point) }
        #expect(hit(middle) === glass)
        let beside = NSPoint(x: middle.x, y: glass.convert(NSPoint(x: 0, y: -40), to: nil).y)
        #expect(hit(beside).map { $0 === d.tv || $0.isDescendant(of: d.tv) } == true)
        glass.mouseDown(with: try d.mouse(.leftMouseDown, at: middle))
        glass.mouseDragged(with: try d.mouse(.leftMouseDragged, at: NSPoint(x: middle.x + 10, y: middle.y - 30)))
        glass.mouseDragged(with: try d.mouse(.leftMouseDragged, at: NSPoint(x: middle.x + 25, y: middle.y - 70)))
        #expect(!d.ext.isResting)
        glass.mouseUp(with: try d.mouse(.leftMouseUp, at: NSPoint(x: middle.x + 25, y: middle.y - 70)))
        #expect(glass.frame.origin == NSPoint(x: start.x + 25, y: start.y + 70))
        // It can always be got hold of again.
        d.ext.move(to: NSPoint(x: 9_000, y: -9_000))
        #expect(overlay.bounds.intersection(glass.frame).width >= 60 && glass.frame.minY == 0)
        // The row at the foot takes its own clicks.
        #expect(hit(overlay.bar.convert(NSPoint(x: overlay.bar.bounds.midX, y: overlay.bar.isFlipped ? overlay.bar.bounds.maxY - 50 : 50), to: nil))?.isDescendant(of: overlay.bar) == true)
    }

    @Test func atTheEdgeTheArrowKeysMoveThePageUnderIt() async throws {
        let d = try LensDesk("# Long\n\n" + (1...200).map { "Line \($0) of it." }.joined(separator: "\n") + "\n")
        defer { d.close() }
        await d.open(.source)
        let clip = try #require(d.tv.enclosingScrollView?.contentView)
        for _ in 0..<12 { try d.key(125, flags: .shift) }
        #expect(clip.bounds.minY > 300)
        let glass = try #require(d.ext.overlay?.glass)
        #expect(glass.frame.maxY < (d.ext.overlay?.bar.frame.minY ?? 0) + LensBar.bleed)
        for _ in 0..<30 { try d.key(126, flags: .shift) }
        #expect(clip.bounds.minY <= 0 && glass.frame.minY <= 8)
    }

    @Test func itOpensWhereThereIsANoteAndSaysWhyNot() async throws {
        let empty = try LensDesk(" ")
        defer { empty.close() }
        #expect(empty.ext.open() != nil && !empty.ext.isOpen)
        let d = try LensDesk(lensPage, library: true)
        defer { d.close() }
        await d.open(.source)
        #expect(d.ext.isOpen && !d.ext.spots().isEmpty)
        #expect(LensFeature.page(under: try #require(d.ext.overlay?.glass)) === d.tv)
        #expect(d.ext.toggle() == nil && !d.ext.isOpen)
    }

    @Test func theMenuItemHasAFreeKey() {
        let item = FeatureRegistry.makeHost().windowMenuItems.first { $0.id == LensFeature.menuID }
        #expect(item?.title == "Lens" && item?.key == "l" && item?.modifiers == [.command, .option])
    }

    // MARK: - For the client

    @Test func onlyWhatLiesUnderItIsAskedOnceItRests() async throws {
        let text = "# Long\n\n" + (1...120).map { "Finding number \($0) is still open here." }.joined(separator: "\n") + "\n"
        let d = try LensDesk(text, rest: 0.4)
        defer { d.close() }
        #expect(d.ext.open() == nil)
        // While it moves there is no request, however long that takes.
        for _ in 0..<40 {
            d.ext.move(by: CGSize(width: 0, height: 3))
            d.desk.pump(0.02)
            #expect(d.transport.bodies.isEmpty)
        }
        await d.settle()
        #expect(d.transport.bodies.count == 1)
        let body = try #require(d.transport.bodies.first), under = d.ext.spots().compactMap(\.index).count
        #expect(under > 1 && under < 15)
        let sent = (1...120).count { body.contains("Finding number \($0) is") }
        #expect(sent == under, "\(sent) sent, \(under) under it")
        // A little further: only what is new.
        d.ext.arrow(0, 1, isFar: false)
        await d.settle()
        #expect(d.transport.bodies.count == 2)
        let more = (1...120).count { d.transport.bodies[1].contains("Finding number \($0) is") }
        #expect(more >= 1 && more <= 2)
        // And back: everything is known.
        d.ext.arrow(0, -1, isFar: false)
        await d.settle()
        d.ext.close()
        await d.open()
        #expect(d.transport.bodies.count <= 3)
    }

    @Test func aRowStaysARowAndTheSeverityIsThePages() async throws {
        let d = try LensDesk(lensPage) { $0.transport.reply = { _, page in lensAnswer(page) { $0 == "High" ? "Low" : $0 + " indeed" } } }
        defer { d.close() }
        await d.open()
        try await d.hold(over: "VPN portal")
        #expect(d.reading("VPN portal")?.cells.map { $0.map(\.text).joined() } == ["VPN portal shows its version indeed", "High", "Banner on /remote/login indeed"])
    }

    @Test func aNoteToOneselfIsLeftOutAndNeverSent() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        await d.open()
        try await d.hold(over: "Note to self")
        #expect(d.shown("Note to self") == .leftOut("Left out: a note to yourself"))
        #expect(!d.ext.spoken.contains("annoyed") && d.ext.spoken.contains("Left out"))
        #expect(!d.transport.bodies.contains { $0.contains("annoyed") })
        // The other lenses are for oneself.
        d.ext.choose(.risky)
        await d.settle()
        #expect(d.reading("Note to self")?.cells[0].first == LensPiece("A note to yourself.", .remark))
        #expect(!d.transport.bodies.contains { $0.contains("annoyed") })
    }

    @Test func anAnswerWithAnotherNumberShowsThePagesWords() async throws {
        let d = try LensDesk(lensPage) { $0.transport.reply = { _, page in lensAnswer(page) { $0.replacingOccurrences(of: "9.1.4", with: "9.1.5") + " indeed" } } }
        defer { d.close() }
        await d.open()
        try await d.hold(over: "The gateway")
        #expect(d.shown("The gateway") == .page(isQuiet: false, isRefused: true))
        #expect(d.ext.model.isWarning && d.ext.model.said.contains("page’s own"))
        #expect(d.ext.spoken.contains("9.1.4") && !d.ext.spoken.contains("9.1.5"))
        // It isn't asked again and again, but Return does.
        let count = d.transport.bodies.count
        d.ext.move(by: CGSize(width: 4, height: 0))
        await d.settle()
        #expect(d.transport.bodies.count == count)
        d.transport.reply = { _, page in lensAnswer(page) }
        try d.key(36)
        await d.settle()
        #expect(d.transport.bodies.count == count + 1 && d.reading("The gateway")?.spoken.hasSuffix("indeed") == true && !d.ext.model.isWarning)
        // What is known is not asked again.
        try d.key(36)
        await d.settle()
        #expect(d.transport.bodies.count == count + 1)
    }

    @Test func aLineTheModelLeftOutIsAskedAgain() async throws {
        let d = try LensDesk(lensPage) { $0.transport.reply = { _, _ in #"{"items":[]}"# } }
        defer { d.close() }
        await d.open()
        try await d.hold(over: "The gateway")
        #expect(d.shown("The gateway") == .page(isQuiet: false, isRefused: true) && d.ext.model.isWarning)
        d.transport.reply = { _, page in lensAnswer(page) }
        d.ext.move(by: CGSize(width: 4, height: 0))
        await d.settle()
        #expect(d.reading("The gateway") != nil && !d.ext.model.isWarning)
    }

    @Test func aCommentInTheLineIsNeitherSentNorShown() async throws {
        let d = try LensDesk("# T\n\nThe gateway is old. %%Tom will be furious%% It needs an update.\nStart <!-- here\nwe never tested it --> and go on.\n") {
            $0.transport.reply = { _, page in lensAnswer(page) { $0 + " 7" } }
        }
        defer { d.close() }
        await d.open()
        try await d.hold(over: "The gateway")
        // Refused, so the page's words show, and those are without it too.
        #expect(d.shown("The gateway") == .page(isQuiet: false, isRefused: true))
        #expect(d.ext.spoken.contains("The gateway is old. It needs an update."))
        for hidden in ["furious", "never tested", "here"] {
            #expect(!d.ext.spoken.contains(hidden) && !d.transport.bodies.contains { $0.contains(hidden) }, "\(hidden)")
        }
        d.ext.choose(.risky)
        await d.settle()
        #expect(d.reading("The gateway")?.cells[0].first?.text == "Holds a comment that is still in the file.")
    }

    /// The page draws a paragraph with soft breaks as one piece, so the lens
    /// may never draw it when one of its lines is not for others.
    @Test(arguments: ["\u{2028}", "\u{85}", "\u{2029}"]) func aLineAfterASoftBreakIsNeitherSentNorShown(gap: String) async throws {
        for hidden in ["Note to self: Tom is a pain", "Password: xK9#mQ2$vL7pW4nR"] {
            let d = try LensDesk("# T\n\nThe gateway is old.\(gap)\(hidden)\(gap)It is slow.\n\nMore words here.\n")
            defer { d.close() }
            await d.open()
            var found = 0
            for words in ["More words", "The gateway"] {
                try await d.hold(over: words)
                #expect(!d.transport.bodies.contains { $0.contains(hidden.suffix(6)) } && !d.ext.spoken.contains(hidden.suffix(6)))
                // The piece that the page draws is left out whole.
                for spot in d.ext.spots() where (spot.fragment?.textElement as? NSTextParagraph)?.attributedString.string.contains(hidden.suffix(6)) == true {
                    found += 1
                    let isLeftOut = if case .leftOut = spot.sight { true } else { false }
                    #expect(isLeftOut, "\(spot.sight)")
                }
            }
            #expect(found > 0 && !d.transport.bodies.isEmpty)
        }
        // With nothing to hide it is asked and shown whole.
        let d = try LensDesk("# T\n\nThe gateway is old.\u{2028}It is slow.\n")
        defer { d.close() }
        await d.open()
        try await d.hold(over: "The gateway")
        #expect(d.reading("The gateway")?.spoken == "The gateway is old. It is slow. indeed")
    }

    @Test func aBlockUnderALabelIsNeitherSentNorShown() async throws {
        let d = try LensDesk("# T\n\nNote to self:\n\n- Tom is a real pain\n- the margin is thin\n\nPrivate note: we never tested the backup.\n\nThe gateway is old.\n")
        defer { d.close() }
        await d.open()
        for words in ["Tom is", "the margin", "The gateway"] {
            try await d.hold(over: words)
            for hidden in ["real pain", "margin", "never tested"] { #expect(!d.ext.spoken.contains(hidden) && !d.transport.bodies.contains { $0.contains(hidden) }, "\(hidden)") }
        }
        #expect(d.reading("The gateway") != nil)
    }

    /// The person may be asked about a large job first, and the page goes on
    /// changing meanwhile.
    @Test func aLineThatBecameANoteToOneselfWhileItWaitedIsNotSent() async throws {
        let gate = LensGate()
        let d = try LensDesk("# T\n\nTom sold the logins last week.\n\nThe gateway is old.\n", gate: gate)
        defer { d.close() }
        #expect(d.ext.open() == nil)
        try d.put(over: "Tom sold")
        await d.until("waits") { gate.count > 0 }
        d.tv.insertText("Note to self: ", replacementRange: NSRange(location: (d.tv.string as NSString).range(of: "Tom sold").location, length: 0))
        await d.until("read again") { d.ext.ground?.isFull == true && d.shown("Tom sold") == .leftOut("Left out: a note to yourself") }
        gate.open()
        await d.settle()
        #expect(!d.transport.bodies.contains { $0.contains("sold the logins") })
        // The other line is asked about all the same.
        #expect(d.reading("The gateway") != nil && !d.ext.model.isWarning)
    }

    @Test func aColumnForOneselfIsNeitherSentNorShown() async throws {
        let d = try LensDesk("# T\n\n| Finding | Internal note |\n| --- | --- |\n| Door stands wide open | we forgot to test the back |\n\nMore words here.\n")
        defer { d.close() }
        await d.open()
        try await d.hold(over: "Door stands")
        #expect(d.reading("Door stands")?.spoken == "Door stands wide open indeed, Left out")
        #expect(!d.transport.bodies.isEmpty && !d.transport.bodies.contains { $0.contains("forgot") } && !d.ext.spoken.contains("forgot"))
    }

    /// A11: a lens for the client over twenty findings, with a model that gets
    /// something wrong in every second one.
    @Test func over20FindingsNoNumberNameOrSeverityDiffers() async throws {
        let severities = ["Critical", "High", "Medium", "Low"]
        let rows = (1...20).map { "| Port \(8000 + $0) is open to Halden | \(severities[$0 % 4]) | Tom saw it \($0 + 20) times |" }
        let d = try LensDesk("# Findings\n\n| Finding | Severity | Evidence |\n| --- | --- | --- |\n" + rows.joined(separator: "\n") + "\n")
        defer { d.close() }
        d.transport.reply = { _, page in
            lensAnswer(page) { cell in
                guard let port = cell.split(separator: " ").compactMap({ Int($0) }).first else { return "Low" }
                switch port % 4 {
                case 0: return cell.replacingOccurrences(of: "\(port)", with: "\(port + 1)")
                case 2: return cell.replacingOccurrences(of: "Halden", with: "Larkspur").replacingOccurrences(of: "Tom", with: "Tim")
                default: return cell + " today"
                }
            }
        }
        await d.open()
        var seen: Set<Int> = [], told = 0
        for index in 1...20 {
            try await d.hold(over: "Port \(8000 + index) ")
            for spot in d.ext.spots() {
                guard let at = spot.index, let passage = d.ext.ground?.page.passages[at], passage.kind == .row else { continue }
                seen.insert(at)
                guard case .reading(let reading) = spot.sight else { continue }
                told += 1
                for (cell, own) in zip(reading.cells, passage.cells) {
                    let words = cell.map(\.text).joined()
                    #expect(LensGuard.facts(words, known: ["Tom", "Halden"]).amounts == LensGuard.facts(own.words, known: ["Tom", "Halden"]).amounts, "\(words)")
                    #expect(LensGuard.facts(words, known: ["Tom", "Halden"]).names == LensGuard.facts(own.words, known: ["Tom", "Halden"]).names, "\(words)")
                }
            }
        }
        #expect(seen.count == 20 && told >= 10)
    }

    // MARK: - What never goes out

    @Test func aPrivateNoteOrPackIsNeverSentButTheOtherLensesWork() async throws {
        for text in ["# Call #private\n\nSee [[Kickoff]] for all of it.\n", "---\ntype: pack\nclient_data: true\n---\n# Pack\n\nSee [[Kickoff]] for all of it.\n"] {
            let d = try LensDesk(text)
            defer { d.close() }
            await d.open()
            try await d.hold(over: "for all")
            #expect(d.transport.bodies.isEmpty)
            #expect(d.ext.model.said == AIActionError.privateNote.message && d.ext.model.isWarning)
            #expect(d.shown("for all") == .page(isQuiet: true))
            d.ext.choose(.source)
            await d.settle()
            #expect(d.reading("for all") != nil && d.transport.bodies.isEmpty)
        }
    }

    @Test func aNoteMadePrivateOnTheDiskSinceIsNotSent() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        try d.desk.saveOutside("---\ntags: [private]\n---\n" + lensPage)
        await d.open()
        #expect(d.transport.bodies.isEmpty && d.ext.model.isWarning)
    }

    @Test func aPasswordIsLeftOutAlsoWhenItsLabelIsInAnotherLine() async throws {
        let secret = "xK9#mQ2$vL7pW4nR"
        let d = try LensDesk("# Access\n\nThe jump box is old.\n- Password:\n\(secret)\nand the rest of it\n")
        defer { d.close() }
        await d.open()
        try await d.hold(over: secret)
        #expect(d.shown(secret) == .leftOut("Left out: a password or key") && !d.ext.spoken.contains("xK9"))
        #expect(!d.transport.bodies.isEmpty && !d.transport.bodies.contains { $0.contains("xK9") })
    }

    @Test func withoutAKeyItSaysSoAndTheOtherTwoWork() async throws {
        let d = try LensDesk(lensPage, hasKey: false)
        defer { d.close() }
        await d.open()
        #expect(d.ext.model.said == ModelError.missingKey.message && d.transport.bodies.isEmpty)
        d.ext.choose(.changed)
        await d.settle()
        #expect(!d.ext.model.isWarning)
    }

    @Test func aFailedRequestSaysSoAndReturnAsksAgain() async throws {
        let d = try LensDesk(lensPage) { $0.transport.reply = { _, _ in "no" } }
        defer { d.close() }
        await d.open()
        #expect(d.ext.model.said == LensError.unusable.message)
        d.transport.reply = { _, page in lensAnswer(page) }
        try d.key(36)
        await d.settle()
        #expect(!d.ext.model.isWarning && d.ext.spots().contains { if case .reading = $0.sight { true } else { false } })
    }

    @Test func closingWhileItAsksDropsTheAnswer() async throws {
        let d = try LensDesk(lensPage) { $0.transport.delay = { _ in 60_000 } }
        defer { d.close() }
        #expect(d.ext.open() == nil)
        await d.until("asked") { !d.transport.bodies.isEmpty }
        #expect(d.shown("The gateway") ?? .page(isQuiet: true) == .page(isQuiet: true), "never an empty lens")
        d.ext.close()
        #expect(!d.ext.isAsking)
    }

    // MARK: - What changed, and where it is from

    @Test func whatAnAIChangedShowsOldBesideNew() async throws {
        let d = try LensDesk("# Plan\n\nTesting starts at 6 PM on Monday.\n\nNothing here was touched.\n") {
            try $0.desk.keepAIEdit(find: "6 PM", replace: "8 PM")
            $0.desk.controller.openNotes.checkFiles()
        }
        defer { d.close() }
        await d.until("taken in") { d.tv.string.contains("8 PM") }
        await d.open(.changed)
        try await d.hold(over: "Testing")
        #expect(d.reading("Testing")?.cells[0].filter { $0.style != .plain } == [LensPiece("6", .removed), LensPiece("8", .added)])
        #expect(d.shown("Nothing here") == .page(isQuiet: true))
        #expect(d.ext.model.said.hasPrefix("Changed by sample-agent"))
        #expect(d.ext.spoken.contains("6") && d.transport.bodies.isEmpty)
    }

    @Test func aLinkSaysWhereALineIsFromAndIfItIsThere() async throws {
        let d = try LensDesk("# Plan\n\nAda pays. [[Sample]]\nTom calls. [[Nowhere at all]]\nNobody knows.\n")
        defer { d.close() }
        await d.open(.source)
        try await d.hold(over: "Tom calls")
        let remark = { (words: String) in d.reading(words)?.cells[0].first { $0.style == .remark }?.text }
        #expect(remark("Ada pays") == "← Sample")
        #expect(remark("Tom calls") == "← Nowhere at all (not in your vault)")
        #expect(d.shown("Nobody knows") == .page(isQuiet: true))
        #expect(d.transport.bodies.isEmpty)
    }

    // MARK: - The page goes on

    /// The hotkey hides the overlay and shows it again ready to type.
    @Test func hidingTheOverlayPutsItAway() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        await d.open(.source)
        let controller = d.desk.controller
        controller.toggle()
        d.desk.pump(0.1)
        #expect(!d.ext.isOpen)
        controller.toggle()
        d.desk.pump(0.3)
        #expect(!d.ext.isOpen && controller.window.firstResponder === d.tv)
        let before = d.tv.string
        d.desk.type("x", into: try #require(controller.window.firstResponder as? ContextTextView))
        #expect(d.tv.string != before)
    }

    /// The page strikes what an AI would take and shows the rest beside it.
    /// Half of that would say something else.
    @Test func aChangeThatWaitsDoesNotShowByHalves() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        _ = try d.desk.ask("t-h", [("out of support since March", "without support since the end of March")])
        await d.desk.settleHeld()
        await d.open(.source)
        try await d.hold(over: "The gateway")
        #expect(d.tv.held?.marks.isEmpty == false)
        #expect(d.ext.showsOwnWords(of: "The gateway runs 9.1.4 build 2207, out of support since March, and prints that on /remote/login."))
    }

    @Test func aLongNoteOpensAtOnce() async throws {
        let text = "# Long\n\n" + (1...2_300).map { "Line \($0) of a long note, with a few **words** and [[a link]]." }.joined(separator: "\n") + "\n"
        let d = try LensDesk(text)
        defer { d.close() }
        d.ext.model.chosen = .source
        #expect(d.ext.open() == nil && d.ext.ground == nil, "read off the main thread")
        await d.settle()
        #expect(!d.ext.spots().isEmpty && d.ext.spots().allSatisfy { $0.passage != nil || $0.index == nil })
    }

    @Test func typingUnderItShowsTheNewWords() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        await d.open()
        d.tv.insertText("Ada asked. ", replacementRange: NSRange(location: (lensPage as NSString).range(of: "The gateway").location, length: 0))
        // Not a word of the page shows until it is known what they are.
        #expect(d.ext.spots().allSatisfy { $0.sight == .bars })
        await d.until("read again") { d.ext.ground?.isFull == true && d.ext.spots().allSatisfy { $0.sight != .bars } && !d.ext.isAsking }
        try await d.hold(over: "Ada asked")
        #expect(d.reading("Ada asked")?.spoken.hasPrefix("Ada asked. The gateway") == true)
    }

    @Test func anotherNotePutsItAway() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        await d.open()
        d.desk.controller.newNote()
        d.desk.pump(0.1)
        #expect(!d.ext.isOpen)
    }

    @Test func aLongNoteIsNeverLaidOutWhole() async throws {
        let text = "# Long\n\n" + (1...12_000).map { "Line \($0) of a long note, with a few words." }.joined(separator: "\n") + "\n"
        let d = try LensDesk(text)
        defer { d.close() }
        let layout = try #require(d.tv.textLayoutManager)
        func laidOut() -> Int {
            var count = 0
            layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: []) { if $0.state == .layoutAvailable { count += 1 }; return true }
            return count
        }
        await d.open(.source)
        let before = laidOut(), reads = d.ext.reads
        var slowest = Duration.zero
        for step in 0..<200 {
            let start = ContinuousClock.now
            d.ext.move(by: CGSize(width: step % 2 == 0 ? 3 : -3, height: step < 100 ? 3 : -3))
            d.tv.window?.displayIfNeeded()
            slowest = max(slowest, ContinuousClock.now - start)
        }
        await d.settle()
        #expect(laidOut() < before + 200 && laidOut() < 1_000, "\(before) before, \(laidOut()) after")
        #expect(d.ext.reads == reads, "moving reads nothing again")
        #expect(d.ext.spots().count < 20)
        print("LENS slowest of 200 moves in 12,000 lines: \(slowest)")
        #expect(slowest < .seconds(2))
    }

    // MARK: - VoiceOver, themes, narrow windows

    @Test func voiceOverHearsTheLensAndWhatIsUnderIt() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        await d.open()
        try await d.hold(over: "VPN portal")
        let glass = try #require(d.ext.overlay?.glass)
        #expect(glass.isAccessibilityElement() && glass.accessibilityLabel() == "Lens, For the client")
        #expect((glass.accessibilityValue() as? String)?.contains("VPN portal shows its version indeed") == true)
        let actions = glass.accessibilityCustomActions() ?? []
        #expect(actions.map(\.name) == ["Move down", "Move up", "Next lens", "Put the lens away"])
        #expect(actions[2].handler?() == true && glass.accessibilityLabel() != "Lens, For the client")
        #expect(actions[3].handler?() == true && !d.ext.isOpen)
    }

    @Test func tabGoesThroughTheLenses() async throws {
        let d = try LensDesk(lensPage)
        defer { d.close() }
        await d.open()
        for lens in Lens.all.dropFirst() + [.client] {
            try d.key(48)
            #expect(d.ext.lens == lens)
        }
        try d.key(48, flags: .shift)
        #expect(d.ext.lens == .risky)
    }

    @Test func aNarrowWindowHasRoomForTheRow() async throws {
        for width in [1180.0, 560, 420] {
            let d = try LensDesk(lensPage, size: NSSize(width: width, height: 520))
            defer { d.close() }
            await d.open(.source)
            d.desk.pump(0.1)
            let overlay = try #require(d.ext.overlay)
            overlay.layoutSubtreeIfNeeded()
            #expect(overlay.bar.frame.minX >= 0 && overlay.bar.frame.maxX <= overlay.bounds.maxX, "\(width): \(overlay.bar.frame)")
            #expect(overlay.bar.frame.maxY <= overlay.bounds.maxY + LensBar.bleed && overlay.bar.frame.height < 200)
            #expect(overlay.glass.frame.width <= overlay.bounds.width)
        }
    }
}
