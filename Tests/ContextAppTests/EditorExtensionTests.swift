import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

@MainActor
private final class Spy: EditorExtension {
    var installed = 0, keys = 0, edits: [TextEdit] = [], selections: [NSRange] = [], stylings: [NSRange?] = []
    var takesKey = false
    func install(textView: ContextTextView, scroll: NSScrollView) { installed += 1 }
    func keyDown(_ event: NSEvent) -> Bool { keys += 1; return takesKey }
    func textChanged(edit: TextEdit) { edits.append(edit) }
    func selectionChanged(_ range: NSRange) { selections.append(range) }
    func styling(storage: NSTextStorage, lines: NSRange?) { stylings.append(lines) }
}

@MainActor
@Suite(.serialized) struct EditorExtensionTests {
    func key(_ character: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
            isARepeat: false, keyCode: code)!
    }

    @Test func anExtensionSeesEveryEventOnce() throws {
        let desk = try Desk("Title\nbody")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let spy = Spy()
        tv.install([spy], scroll: try #require(tv.enclosingScrollView))
        #expect(spy.installed == 1 && tv.extensions.count == 1)
        desk.type("x", into: tv)
        #expect(spy.keys == 1)
        #expect(spy.edits.count == 1)
        #expect(spy.edits.first?.changes.first?.new == Array("x".utf16))
        #expect(spy.stylings.count >= 1)
        #expect(spy.selections.last == tv.selectedRange())
        // A change from elsewhere is told too.
        let before = spy.edits.count
        tv.show(tv.string + "\nmore", asStep: false)
        #expect(spy.edits.count == before + 1)
        // A key the extension takes never reaches the text.
        spy.takesKey = true
        let text = tv.string
        desk.type("q", into: tv)
        #expect(tv.string == text && spy.keys == 2)
    }

    /// With nothing installed, a random run of edits gives the same text and
    /// the same undo as one watched by an extension that does nothing.
    @Test func withoutAnExtensionNothingDiffers() throws {
        var rng = SystemRandomNumberGenerator()
        func run(_ install: Bool, seed: [Int]) throws -> (String, Int) {
            let desk = try Desk("Title\nsome words here\n- item")
            defer { desk.close() }
            let tv = try desk.overlayView()
            if install { tv.install([Spy()], scroll: try #require(tv.enclosingScrollView)) }
            for n in seed {
                switch n % 5 {
                case 0, 1, 2: desk.type(String(UnicodeScalar(UInt8(97 + n % 26))), into: tv)
                case 3: tv.setSelectedRange(NSRange(location: n % (tv.string as NSString).length, length: 0))
                default: tv.deleteBackward(nil)
                }
            }
            var undos = 0
            while tv.nextStep(undo: true) != nil, undos < 2000 { tv.stepThroughHistory(undo: true); undos += 1 }
            return (tv.string, undos)
        }
        let seed = (0..<300).map { _ in Int.random(in: 0..<1000, using: &rng) }
        let plain = try run(false, seed: seed), watched = try run(true, seed: seed)
        #expect(plain.0 == watched.0 && plain.1 == watched.1)
        #expect(plain.0 == "Title\nsome words here\n- item", "everything undone")
    }

    @Test func tabIndentsAListLineAsOneUndoableStep() throws {
        let desk = try Desk("Title\n- one\nplain")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let window = try #require(tv.window)
        tv.setSelectedRange(NSRange(location: 8, length: 0))
        tv.keyDown(with: key("\t", code: 48, in: window))
        #expect(tv.string == "Title\n  - one\nplain")
        #expect(tv.selectedRange().location == 10, "the caret stays on the same words")
        tv.keyDown(with: key("\u{19}", code: 48, flags: .shift, in: window))
        #expect(tv.string == "Title\n- one\nplain")
        tv.stepThroughHistory(undo: true)
        #expect(tv.string == "Title\n  - one\nplain", "one step each")
        tv.stepThroughHistory(undo: true)
        #expect(tv.string == "Title\n- one\nplain")
        // A line that is not a list takes a tab, as before.
        tv.setSelectedRange(NSRange(location: ("Title\n- one\npl" as NSString).length, length: 0))
        tv.keyDown(with: key("\t", code: 48, in: window))
        #expect(tv.string == "Title\n- one\npl\tain")
    }

    @Test func theColonListGetsTabFirst() throws {
        let desk = try Desk("Title\n- one")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let spy = Spy()
        tv.install([spy], scroll: try #require(tv.enclosingScrollView))
        var asked = 0
        tv.onTab = { asked += 1; return true }
        tv.keyDown(with: key("\t", code: 48, in: try #require(tv.window)))
        #expect(asked == 1 && spy.keys == 0 && tv.string == "Title\n- one")
        tv.onTab = nil
        tv.keyDown(with: key("\t", code: 48, in: try #require(tv.window)))
        #expect(spy.keys == 1, "then the extensions")
    }

    @Test func theLayerOnlyTakesClicksItsChildrenClaimAndSavesNothing() throws {
        let desk = try Desk("Title\nfirst\nsecond")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let layer = PageLayer(over: tv)
        defer { layer.removeFromSuperview() }
        #expect(layer.hitTest(NSPoint(x: 50, y: 50)) == nil)
        let child = NSView(frame: NSRect(x: 10, y: 10, width: 20, height: 20))
        layer.addSubview(child)
        #expect(layer.hitTest(NSPoint(x: 15, y: 15)) === child)
        #expect(layer.hitTest(NSPoint(x: 100, y: 100)) == nil)
        let text = tv.string
        let first = (text as NSString).range(of: "first")
        let box = try #require(layer.rect(forCharacterRange: first))
        let second = try #require(layer.rect(forCharacterRange: (text as NSString).range(of: "second")))
        layer.reserveHeight(30, belowLine: first.location)
        tv.textLayoutManager?.ensureLayout(for: tv.textLayoutManager!.documentRange)
        let moved = try #require(layer.rect(forCharacterRange: (text as NSString).range(of: "second")))
        #expect(moved.minY - second.minY > 29 && box.height > 0)
        #expect(tv.string == text && tv.page == text)
        layer.reserveHeight(0, belowLine: first.location)
        tv.textLayoutManager?.ensureLayout(for: tv.textLayoutManager!.documentRange)
        let back = try #require(layer.rect(forCharacterRange: (text as NSString).range(of: "second")))
        #expect(abs(back.minY - second.minY) < 0.5)
    }

    @Test func spellingFollowsTheSetting() throws {
        let desk = try Desk("Title\nbody")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let was = ContextSettings.shared.general.spelling
        defer { ContextSettings.shared.general.spelling = was; EditorSwitches.didChange() }
        ContextSettings.shared.general.spelling = false
        EditorSwitches.didChange()
        pump(0.05)
        #expect(!tv.isContinuousSpellCheckingEnabled)
        ContextSettings.shared.general.spelling = true
        EditorSwitches.didChange()
        pump(0.05)
        #expect(tv.isContinuousSpellCheckingEnabled)
        #expect(!tv.isGrammarCheckingEnabled && !tv.isAutomaticSpellingCorrectionEnabled)
    }

    @Test func typewriterScrollKeepsTheCaretLineAtOneHeight() throws {
        let body = (1...120).map { "line \($0) of the page" }.joined(separator: "\n")
        let desk = try Desk("Title\n" + body)
        defer { desk.close() }
        let tv = try desk.overlayView()
        let was = ContextSettings.shared.general.typewriterScroll
        defer { ContextSettings.shared.general.typewriterScroll = was; EditorSwitches.didChange() }
        ContextSettings.shared.general.typewriterScroll = true
        EditorSwitches.didChange()
        pump(0.1)
        let clip = try #require(tv.enclosingScrollView?.contentView)
        func offset() throws -> CGFloat {
            tv.textLayoutManager?.ensureLayout(for: tv.textLayoutManager!.documentRange)
            return try #require(tv.top(of: tv.selectedRange().location)) - clip.bounds.minY
        }
        tv.setSelectedRange(NSRange(location: ((tv.string as NSString).range(of: "line 60 of")).location, length: 0))
        desk.type("a", into: tv)
        pump(0.05)
        let height = try offset()
        #expect(abs(height - clip.bounds.height * 0.4) < 1.5, "\(height)")
        var seen: [CGFloat] = []
        for _ in 0..<12 {
            desk.type("\r", into: tv)
            desk.type("word", into: tv)
            seen.append(try offset())
        }
        #expect(seen.allSatisfy { abs($0 - height) < 1.5 }, "\(height) \(seen)")
        // And off: typing at the end no longer moves the page to the caret.
        ContextSettings.shared.general.typewriterScroll = false
        EditorSwitches.didChange()
        pump(0.05)
        #expect(tv.typewriterRoom == 0)
    }

    @Test func keyDefaultsAreTheSettledOnes() {
        let general = GeneralSettings()
        #expect(general.key(for: .circleAndAsk) == "command+shift+a")
        #expect(general.key(for: .whatTheAIReads) == "option+command+i")
        let keys = KeyAction.allCases.map(\.defaultKey)
        #expect(Set(keys).count == keys.count, "no two actions share a key")
        #expect(!general.typewriterScroll && general.spelling)
    }

    @Test func trafficLightsGoWhereTheBoardDrawsThem() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.orderFront(nil)
        TrafficLights.attach(to: window)
        pump(0.1)
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            let button = try #require(window.standardWindowButton(kind))
            let inWindow = button.convert(button.bounds, to: nil)
            let center = NSPoint(x: inWindow.midX, y: window.contentLayoutRect.maxY + (window.frame.height - window.contentLayoutRect.maxY) - inWindow.midY)
            _ = center
            let top = window.frame.height - inWindow.midY
            #expect(abs(inWindow.midX - (23 + CGFloat(index) * 20)) < 1, "\(index) \(inWindow)")
            #expect(abs(top - 22) < 1, "\(index) \(inWindow)")
        }
    }
}

@MainActor private func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
