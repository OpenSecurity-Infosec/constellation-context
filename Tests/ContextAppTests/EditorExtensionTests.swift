import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

@MainActor
private final class Spy: EditorExtension {
    var installed = 0, keys = 0, edits: [TextEdit] = [], selections: [NSRange] = [], stylings: [NSRange?] = []
    var takesKey = false, takesEscape = false, escapes = 0, layouts = 0
    func install(textView: ContextTextView, scroll: NSScrollView) { installed += 1 }
    func keyDown(_ event: NSEvent) -> Bool { keys += 1; return takesKey }
    func escape() -> Bool { escapes += 1; return takesEscape }
    func laidOut() { layouts += 1 }
    var sources: [HandHistory.Source] = [], replaced = 0
    func textChanged(edit: TextEdit, by source: HandHistory.Source) { edits.append(edit); sources.append(source) }
    func textReplaced() { replaced += 1 }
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

    /// Who it was: the person by hand, a step through the undo list, or
    /// anybody else, words that a feature writes for the person included.
    @Test func anExtensionIsToldWhoItWas() throws {
        let desk = try Desk("Title\nbody")
        defer { desk.close() }
        let tv = try desk.overlayView(), spy = Spy()
        tv.install([spy], scroll: try #require(tv.enclosingScrollView))
        func who(_ what: () -> Void) -> [HandHistory.Source] { spy.sources = []; what(); return spy.sources }
        #expect(who { desk.type("x", into: tv) } == [.hand])
        #expect(who { tv.insertText("yy", replacementRange: NSRange(location: 0, length: 1)) } == [.hand])
        #expect(who { tv.doCommand(by: #selector(NSResponder.deleteBackward(_:))) } == [.hand], "as the key does it")
        #expect(who { tv.undo(nil) } == [.step])
        #expect(who { tv.redo(nil) } == [.step])
        #expect(who { tv.show(tv.string + "\nmore", asStep: false) } == [.other])
        #expect(who { tv.show(tv.string + "\nand more", asStep: true) } == [.other])
        #expect(who { tv.writeForThem { tv.insertText("z", replacementRange: NSRange(location: 0, length: 0)) } } == [.other])
        #expect(who { desk.type("x", into: tv) } == [.hand], "and only those")
        let whole = tv.string, at = NSRange(location: 0, length: 1)
        #expect(who { if tv.shouldChangeText(in: at, replacementString: "Q") { tv.replaceCharacters(in: at, with: "Q"); tv.didChangeText() } } == [.other], "a command")
        #expect(tv.string != whole)
        spy.replaced = 0
        tv.load("Another note")
        #expect(spy.replaced == 1)
    }

    /// Several places at once: one step, saved, the caret on its words, and
    /// nothing at all on a page that can't take it.
    @Test func severalPlacesAreOneStep() throws {
        let desk = try Desk("Title\none two one\nthree one")
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("!", into: tv)
        let before = tv.string, steps = tv.stepCount
        tv.setSelectedRange((before as NSString).range(of: "three"))
        let after = before.replacingOccurrences(of: "one", with: "eleven")
        let edit = TextEdit.between(before, after, wholeWords: true)
        tv.isEditable = false
        #expect(!tv.change(edit, named: "Test") && tv.string == before)
        tv.isEditable = true
        #expect(tv.change(edit, named: "Test") && tv.string == after && tv.stepCount == steps + 1 && tv.nextStep(undo: true) == "Test")
        #expect((tv.string as NSString).substring(with: tv.selectedRange()) == "three")
        desk.time.pass(5)
        #expect(try desk.file().contains("three eleven"))
        // What is typed next is a step of its own.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        desk.type("a", into: tv)
        #expect(tv.stepCount == steps + 2)
        tv.undo(nil)
        tv.undo(nil)
        #expect(tv.string == before)
        #expect(!tv.change(TextEdit(), named: "Nothing") && tv.stepCount == steps)
    }

    @Test func escAsksTheExtensionsThenThePageAndNeverWhileComposing() throws {
        let desk = try Desk("Title\nbody")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let spy = Spy()
        tv.install([spy], scroll: try #require(tv.enclosingScrollView))
        var asked = 0
        tv.onEscape = { asked += 1; return true }
        let escape = key("\u{1B}", code: 53, in: try #require(tv.window))
        spy.takesEscape = true
        tv.keyDown(with: escape)
        #expect(spy.escapes == 1 && asked == 0 && spy.keys == 0)
        spy.takesEscape = false
        tv.keyDown(with: escape)
        #expect(spy.escapes == 2 && asked == 1)
        tv.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
        try #require(tv.hasMarkedText())
        tv.keyDown(with: escape)
        #expect(spy.escapes == 2, "the press belongs to the input method")
        tv.unmarkText()
    }

    /// The page keeps this many steps and lets the oldest go.
    private static let keptSteps = 500

    /// Random edits end in the text a plain string model ends in, with and
    /// without an extension and with typewriter scroll on. Undo then goes back
    /// only through texts the page really had, in both the same number of
    /// steps: to the start, or as far as the page keeps steps.
    @Test(arguments: [480, 1_500]) func withoutAnExtensionNothingDiffers(edits: Int) throws {
        let start = "Title\nsome words here\n- item"
        let keys = (0..<edits).map { _ in Int.random(in: 0..<1000) }
        // The model: what the same keys do to a string, and every text on the way.
        var model = start as NSString, caret = model.length, texts = [start]
        for n in keys {
            switch n % 5 {
            case 0, 1, 2:
                model = model.replacingCharacters(in: NSRange(location: caret, length: 0), with: String(UnicodeScalar(UInt8(97 + n % 26)))) as NSString
                caret += 1
            case 3: caret = n % model.length
            default:
                if caret > 0 { model = model.replacingCharacters(in: NSRange(location: caret - 1, length: 1), with: "") as NSString; caret -= 1 }
            }
            if texts.last != model as String { texts.append(model as String) }
        }
        func run(install: Bool, typewriter: Bool) throws -> (String, Int) {
            let was = ContextSettings.shared.general.typewriterScroll
            defer { ContextSettings.shared.general.typewriterScroll = was; EditorSwitches.didChange() }
            ContextSettings.shared.general.typewriterScroll = typewriter
            let desk = try Desk(start)
            defer { desk.close() }
            let tv = try desk.overlayView()
            EditorSwitches.didChange()
            if install { tv.install([Spy()], scroll: try #require(tv.enclosingScrollView)) }
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            for n in keys {
                switch n % 5 {
                case 0, 1, 2: desk.type(String(UnicodeScalar(UInt8(97 + n % 26))), into: tv)
                case 3: tv.setSelectedRange(NSRange(location: n % (tv.string as NSString).length, length: 0))
                default: tv.deleteBackward(nil)
                }
            }
            let text = tv.string
            var undos = 0, at = texts.count - 1
            while tv.nextStep(undo: true) != nil, undos < 5000 {
                tv.stepThroughHistory(undo: true)
                undos += 1
                let now = tv.string
                at = try #require(texts[..<at].lastIndex(of: now), "undo \(undos) gave a text the page never had; keys \(keys)")
            }
            #expect(undos <= Self.keptSteps)
            // Only when there were more steps than are kept does it stop short.
            if undos < Self.keptSteps { #expect(tv.string == start, "everything undone; keys \(keys)") }
            return (text, undos)
        }
        let plain = try run(install: false, typewriter: false)
        let watched = try run(install: true, typewriter: true)
        #expect(plain.0 == model as String, "the plain page is what the model says; keys \(keys)")
        #expect(watched.0 == plain.0 && watched.1 == plain.1, "keys \(keys)")
    }

    /// A key at 100 KB with typewriter scroll on. The limit is far above what
    /// is wanted (about 9 ms a key); it only catches a cost that grows with the
    /// page. The time is printed for the report.
    @Test func aKeyInALongNoteStaysCheap() throws {
        let line = "a line of words that makes the page long enough to matter\n"
        let desk = try Desk("Title\n" + String(repeating: line, count: 1_800))
        defer { desk.close() }
        let tv = try desk.overlayView()
        let was = ContextSettings.shared.general.typewriterScroll
        defer { ContextSettings.shared.general.typewriterScroll = was; EditorSwitches.didChange() }
        ContextSettings.shared.general.typewriterScroll = true
        EditorSwitches.didChange()
        #expect((tv.string as NSString).length > 100_000)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length / 2, length: 0))
        desk.type("a", into: tv)
        let started = Date()
        for _ in 0..<40 { desk.type("x", into: tv) }
        let each = Date().timeIntervalSince(started) / 40
        print("typewriter key at 100 KB: \(Int(each * 1000)) ms")
        #expect(each < 0.75, "\(each)")
    }

    @Test func theInputMethodKeepsItsKeys() throws {
        let desk = try Desk("Title\n- one")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let spy = Spy()
        tv.install([spy], scroll: try #require(tv.enclosingScrollView))
        var asked = 0
        tv.onTab = { asked += 1; return true }
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        // Each key meets an open composition: the first one may end it, and
        // the next would then rightly be the page's.
        for (character, code) in [("\t", UInt16(48)), ("\r", 36)] {
            tv.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
            try #require(tv.hasMarkedText())
            tv.keyDown(with: key(character, code: code, in: try #require(tv.window)))
            #expect(asked == 0 && spy.keys == 0, "neither the :: list nor an extension sees key \(code)")
        }
        tv.unmarkText()
        tv.keyDown(with: key("\t", code: 48, in: try #require(tv.window)))
        #expect(asked == 1)
    }

    /// The panel's switches change what the editor does, through the same
    /// setting the Settings window writes.
    @Test func theMoreSwitchesReachTheEditor() throws {
        let desk = try Desk("Title\nbody")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let was = (ContextSettings.shared.general.typewriterScroll, ContextSettings.shared.general.spelling)
        defer {
            ContextSettings.shared.general.typewriterScroll = was.0
            ContextSettings.shared.general.spelling = was.1
            EditorSwitches.didChange()
        }
        MoreSwitch.typewriter.store(true)
        MoreSwitch.spelling.store(false)
        pump(0.1)
        #expect(MoreSwitch.typewriter.liveValue && !MoreSwitch.spelling.liveValue)
        #expect(tv.typewriterRoom > 0 && !tv.isContinuousSpellCheckingEnabled)
        MoreSwitch.typewriter.store(false)
        MoreSwitch.spelling.store(true)
        pump(0.1)
        #expect(tv.typewriterRoom == 0 && tv.isContinuousSpellCheckingEnabled)
    }

    @Test func aWindowWithAPlainTitleBarKeepsItsButtons() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.orderFront(nil)
        let before = try #require(window.standardWindowButton(.closeButton)).frame
        TrafficLights.attach(to: window)
        pump(0.1)
        #expect(try #require(window.standardWindowButton(.closeButton)).frame == before)
        #expect(!TrafficLights.isDrawnLikeTheBoards(window))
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

    /// A page first laid out for another width finds its place in the layout
    /// pass itself, and its text is drawn all the same.
    @Test func thePageIsDrawnWhenItsInsetChangesInsideTheLayoutPass() throws {
        let desk = try Desk("Title\nfirst words of the page\nsecond")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let window = try #require(tv.window)
        window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 760), display: true)
        pump(0.2)
        let inset = tv.textContainerInset
        /// Dark or light, words make more than one color.
        func isDrawn() throws -> Bool {
            let title = try #require(tv.rect(forCharacterRange: NSRange(location: 0, length: 5)))
            let box = tv.convert(title, to: tv.enclosingScrollView)
            let view = try #require(tv.enclosingScrollView)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: box))
            view.cacheDisplay(in: box, to: rep)
            var colors = Set<[Int]>()
            for x in 0..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh {
                    guard let c = rep.colorAt(x: x, y: y) else { continue }
                    colors.insert([c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { Int($0 * 20) })
                }
            }
            return colors.count > 3
        }
        #expect(try isDrawn())
        // Laid out as the page is made, before it knows its window.
        tv.pagePlacement = false
        tv.textContainerInset = NSSize(width: 32, height: inset.height)
        tv.needsLayout = true
        window.layoutIfNeeded()
        tv.pagePlacement = true
        tv.needsLayout = true
        window.layoutIfNeeded()
        #expect(tv.textContainerInset == inset)
        pump(0.2)
        #expect(tv.textLayoutManager?.textViewportLayoutController.viewportBounds.minX == -inset.width)
        #expect(try isDrawn())
    }

    /// Far down in a long note the same words stay on screen, and a page at
    /// its top stays there. No `await`: the look is shared with other tests.
    @Test func aNewThemeOrTextSizeLeavesTheSameWordsOnScreen() throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        func look(_ size: Double, _ theme: ColorTheme) {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (size, theme)
            ContextTheme.themeChanged()
        }
        look(18, .navy)
        let lines = (0..<120).map { "line \($0) of the sample" }.joined(separator: "\n")
        let desk = try Desk(lines)
        defer { desk.close() }
        let tv = try desk.overlayView(), clip = try #require(tv.enclosingScrollView?.contentView)
        func hold(_ what: String, _ condition: () -> Bool) {
            let end = ContinuousClock.now + .seconds(60)
            while !condition(), ContinuousClock.now < end { pump(0.01) }
            #expect(condition(), "\(what)")
        }
        func size() -> CGFloat? { (tv.textStorage?.attribute(.font, at: (lines as NSString).length - 1, effectiveRange: nil) as? NSFont)?.pointSize }
        func theme(_ theme: ColorTheme) -> Bool { tv.insertionPointColor == ContextTheme.color(.accent, in: theme) }
        hold("navy") { theme(.navy) && size() == 18 }

        for (index, line) in [80, 3].enumerated() {
            tv.setSelectedRange(NSRange(location: (lines as NSString).range(of: "line \(line) ").location + 4, length: 0))
            if index == 0 { tv.scrollRangeToVisible(tv.selectedRange()) } else { clip.scroll(to: .zero) }
            pump(0.2)
            func caret() -> CGFloat { tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil).maxY }
            let before = caret()
            #expect((clip.bounds.minY > 0) == (index == 0))
            look(18, .paper)
            hold("paper") { theme(.paper) }
            pump(0.2)
            #expect(abs(caret() - before) < 1, "line \(line), theme")
            // A new size alone waits for the page's next update; the theme brings one.
            look(22, .forest)
            hold("22") { theme(.forest) && size() == 22 }
            pump(0.2)
            if index == 0 { #expect(abs(caret() - before) < 1, "line \(line), size") } else { #expect(clip.bounds.minY == 0) }
            look(18, .navy)
            hold("back") { theme(.navy) && size() == 18 }
            pump(0.2)
            #expect(abs(caret() - before) < 1, "line \(line), back")
        }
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

    /// macOS makes "---" one long dash and quotes curly, by itself and a moment
    /// after the edit. In a note's front matter that would undo `private: true`.
    @Test func theSystemNeverRewritesDashesOrQuotes() async throws {
        let text = "---\nprivate: true\nnote: \"a -- b\"\n---\n# Title\n\n---\n\n```sh\nrun --all \"x\" 'y'\n```\n"
        let desk = try Desk(text)
        defer { desk.close() }
        let was = ContextSettings.shared.general.spelling
        defer { ContextSettings.shared.general.spelling = was; EditorSwitches.didChange() }
        ContextSettings.shared.general.spelling = true
        EditorSwitches.didChange()
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            for letter in ["a", " ", "\"", "b", "\"", " ", "-", "-", " ", "c", "\n", "-", "-", "-", "\n"] { desk.type(letter, into: tv) }
            let typed = tv.string
            #expect(typed.hasPrefix(text) && typed.hasSuffix("a \"b\" -- c\n---\n"))
            // The person's own switch in the menu, and all of the text checked.
            tv.isAutomaticDashSubstitutionEnabled = true
            tv.isAutomaticQuoteSubstitutionEnabled = true
            tv.applyEditorSwitches()
            tv.checkTextInDocument(nil)
            for _ in 0..<40 { desk.pump(0.02); try await Task.sleep(for: .milliseconds(25)) }
            #expect(tv.string == typed, "\(tv.string)")
        }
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
            let top = window.frame.height - inWindow.midY
            #expect(abs(inWindow.midX - (23 + CGFloat(index) * 20)) < 1, "\(index) \(inWindow)")
            #expect(abs(top - 22) < 1, "\(index) \(inWindow)")
        }
    }
}

@MainActor private func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
