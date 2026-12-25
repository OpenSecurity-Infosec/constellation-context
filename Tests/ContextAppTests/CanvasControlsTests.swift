import AppKit
@testable import ContextApp
import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// Hosted checks for the near-mouse canvas controls: a real click event
/// through the window (`window.sendEvent`) at a control's place must reach
/// the control — earlier the plus button at the top edge did nothing.
@MainActor
@Suite(.serialized) struct CanvasControlsTests {
    nonisolated static let snapshotDir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    func pump(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    func makeController(index: AppIndex? = nil) -> ContextWindowController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-canvas-\(UUID().uuidString)", isDirectory: true)
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false, index: index)
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 640, height: 460), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        pump(0.3)
        return controller
    }

    func findTextView(in view: NSView) -> ContextTextView? {
        if let tv = view as? ContextTextView { return tv }
        for sub in view.subviews { if let tv = findTextView(in: sub) { return tv } }
        return nil
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    static func windowsCanTakeKeys() -> Bool {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.orderOut(nil) }
        panel.makeKeyAndOrderFront(nil)
        // Returns at once when it gets the keyboard; a busy Mac can take a while.
        let deadline = Date().addingTimeInterval(3)
        while NSApp.keyWindow !== panel, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return NSApp.keyWindow === panel
    }

    /// SwiftUI buttons in the hosting view are layer-backed; each gets a
    /// KeyViewProxy marking its frame (hosting coordinates, bottom-left
    /// origin). The trailing-most proxy is the More control.
    func controlProxies(in window: NSWindow) -> [NSView] {
        var found: [NSView] = []
        func walk(_ v: NSView) {
            if String(describing: type(of: v)) == "KeyViewProxy" { found.append(v) }
            v.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// Centre of the control `steps` places left of More (24pt wide,
    /// 4pt spacing), in window coordinates.
    func pointLeftOfMore(in window: NSWindow, steps: Int) throws -> NSPoint {
        let proxies = controlProxies(in: window)
        let more = try #require(proxies.last)
        let x = more.frame.minX - CGFloat(steps) * (HeaderTileLook.size.width + HeaderTileLook.spacing) + HeaderTileLook.size.width / 2
        let y = more.frame.midY
        let hosting = try #require(window.contentView?.subviews.first)
        return hosting.convert(NSPoint(x: x, y: y), to: nil)
    }

    func mouse(_ window: NSWindow, _ type: NSEvent.EventType, at point: NSPoint) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1
        ) else { return }
        window.sendEvent(event)
    }

    func click(_ window: NSWindow, at point: NSPoint) {
        mouse(window, .mouseMoved, at: point)
        mouse(window, .leftMouseDown, at: point)
        mouse(window, .leftMouseUp, at: point)
        pump(0.35)
    }

    /// Clicking the plus button gives a new empty note with the cursor in
    /// it, and what was typed before stays saved in the old note.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func plusClickCreatesNewEmptyNoteWithCursorInIt() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        let tv = try #require(window.contentView.flatMap(findTextView))
        window.makeFirstResponder(tv)
        tv.insertText("before the click", replacementRange: tv.selectedRange())
        pump(0.1)
        let oldID = controller.noteID
        #expect(controller.note.text == "before the click")

        // Pointer reaches the top edge: the header fades in.
        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        pump(0.35)
        #expect(controller.chrome.header)

        // Plus is four places left of More (search is three left).
        let point = try pointLeftOfMore(in: window, steps: 4)
        click(window, at: point)

        #expect(controller.noteID != oldID, "a new note became current")
        #expect(controller.note.text == "", "the new note is empty")
        #expect(controller.store.note(id: oldID)?.text == "before the click", "typed text was saved")
        #expect(controller.store.liveNotes.contains { $0.id == controller.noteID })
        let newTV = try #require(window.contentView.flatMap(findTextView))
        #expect(newTV.string == "")
        #expect(window.firstResponder === newTV, "the cursor is in the new note")
    }

    /// The search button opens the finder and leaves the note alone.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func searchClickOpensTheFinder() throws {
        let controller = makeController(index: AppIndex(databaseURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-canvas-index-\(UUID().uuidString)/index.sqlite")))
        let window = controller.window
        defer { window.orderOut(nil) }
        let tv = try #require(window.contentView.flatMap(findTextView))
        window.makeFirstResponder(tv)
        tv.insertText("keep this note", replacementRange: tv.selectedRange())
        pump(0.1)
        let oldID = controller.noteID

        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        pump(0.35)
        let point = try pointLeftOfMore(in: window, steps: 3)
        click(window, at: point)

        #expect(controller.noteID == oldID)
        #expect(controller.note.text == "keep this note")
        #expect(controller.finder != nil, "clicking search opened the finder")
        controller.hideFinder()
    }

    /// The traffic lights show in every chrome state.
    @Test func trafficLightsAlwaysVisible() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        func lightsVisible() -> Bool {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].allSatisfy {
                guard let b = window.standardWindowButton($0) else { return false }
                return !b.isHidden && b.alphaValue > 0
            }
        }
        #expect(lightsVisible(), "at rest")
        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        #expect(lightsVisible(), "top edge")
        controller.chrome.pointer(CGPoint(x: 300, y: 450), height: 460)
        #expect(lightsVisible(), "bottom edge")
        controller.chrome.typing()
        #expect(lightsVisible(), "typing")
    }

    /// The header controls stay in the accessibility tree while they are
    /// not drawn, so VoiceOver can reach them, but the mouse cannot click
    /// them in that state. Read through the real AX tree: SwiftUI only
    /// exposes it in-process once the app is enhanced
    /// (`setAccessibilityEnhancedUserInterface:` on NSApp — the AX API
    /// itself answers kAXErrorNotImplemented from the test host).
    /// SwiftUI's elements are private AccessibilityNodes, not
    /// NSAccessibilityElement, so the walk reads the ObjC accessors
    /// dynamically.
    @Test func controlsStayInAccessibilityTreeAtRest() throws {
        _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer { _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false)) }
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        #expect(!controller.chrome.header && !controller.chrome.footer)
        pump(0.5)
        var ids: [String] = []
        var seen = Set<ObjectIdentifier>()
        func axString(_ object: Any, _ selectorName: String) -> String? {
            guard let obj = object as? NSObject else { return nil }
            let sel = NSSelectorFromString(selectorName)
            guard obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() else { return nil }
            return result as? String
        }
        func axChildren(_ object: Any) -> [Any] {
            guard let obj = object as? NSObject else { return [] }
            let sel = NSSelectorFromString("accessibilityChildren")
            guard obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() else { return [] }
            return (result as? [Any]) ?? []
        }
        func collect(_ object: Any, depth: Int) {
            guard depth < 24, seen.insert(ObjectIdentifier(object as AnyObject)).inserted else { return }
            if let id = axString(object, "accessibilityIdentifier"), !id.isEmpty {
                ids.append(id)
            }
            for child in axChildren(object) { collect(child, depth: depth + 1) }
            if let view = object as? NSView {
                for sub in view.subviews { collect(sub, depth: depth + 1) }
            }
        }
        if let hosting = window.contentView?.subviews.first {
            collect(hosting, depth: 0)
        }
        #expect(ids.contains("overlay.padMenu"), "pad menu in AX tree at rest: \(ids)")
        #expect(ids.contains("overlay.more"), "more in AX tree at rest: \(ids)")
        #expect(ids.contains("overlay.newNote"), "new note in AX tree at rest: \(ids)")
        #expect(ids.contains("overlay.search"), "search in AX tree at rest: \(ids)")
        #expect(ids.contains("overlay.aiReads"), "what the AI gets in AX tree at rest: \(ids)")
        #expect(ids.contains("overlay.share"), "share in AX tree at rest: \(ids)")

        // Hidden controls must not take mouse clicks.
        let oldID = controller.noteID
        let point = try pointLeftOfMore(in: window, steps: 4)
        mouse(window, .leftMouseDown, at: point)
        mouse(window, .leftMouseUp, at: point)
        pump(0.35)
        #expect(controller.noteID == oldID, "a hidden plus button must not create a note")
    }

    /// A controller whose current note holds "abc " plus text still being
    /// composed by an input method.
    func makeComposingController() throws -> (ContextWindowController, ContextTextView, UUID) {
        let controller = makeController()
        let window = controller.window
        let tv = try #require(window.contentView.flatMap(findTextView))
        window.makeFirstResponder(tv)
        tv.insertText("abc ", replacementRange: tv.selectedRange())
        pump(0.1)
        tv.setMarkedText(
            NSAttributedString(string: "にほん"),
            selectedRange: NSRange(location: 0, length: 3),
            replacementRange: tv.selectedRange()
        )
        pump(0.1)
        #expect(tv.hasMarkedText(), "the text is still being composed")
        return (controller, tv, controller.noteID)
    }

    /// Clicking plus while text is being composed keeps the composed text
    /// in the old note.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func plusClickKeepsTextStillBeingComposed() throws {
        let (controller, _, oldID) = try makeComposingController()
        let window = controller.window
        defer { window.orderOut(nil) }

        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        pump(0.35)
        let point = try pointLeftOfMore(in: window, steps: 4)
        click(window, at: point)

        #expect(controller.noteID != oldID, "a new note became current")
        #expect(controller.note.text == "", "the new note is empty")
        #expect(controller.store.note(id: oldID)?.text == "abc にほん", "composed text was committed to the old note")
    }

    /// Switching pads (the pad menu, ⌘1–⌘9) also commits composing text.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func switchPadKeepsTextStillBeingComposed() throws {
        let (controller, _, oldID) = try makeComposingController()
        defer { controller.window.orderOut(nil) }
        controller.switchPad(.clipboard)
        #expect(controller.workspace.store(for: .scratch).note(id: oldID)?.text == "abc にほん")
    }

    /// Moving the note to trash (the More menu) also commits composing text.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func trashKeepsTextStillBeingComposed() throws {
        let (controller, _, oldID) = try makeComposingController()
        defer { controller.window.orderOut(nil) }
        controller.trashCurrent()
        #expect(controller.store.note(id: oldID)?.text == "abc にほん")
    }

    /// The header hides while an input method is composing, not only when
    /// the text commits.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func composingHidesHeader() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        let tv = try #require(window.contentView.flatMap(findTextView))
        window.makeFirstResponder(tv)
        tv.insertText("abc ", replacementRange: tv.selectedRange())
        pump(0.1)
        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        pump(0.2)
        #expect(controller.chrome.header, "the header is up before composing")

        tv.setMarkedText(
            NSAttributedString(string: "にほん"),
            selectedRange: NSRange(location: 0, length: 3),
            replacementRange: tv.selectedRange()
        )
        pump(0.2)
        #expect(!controller.chrome.header, "composing hides the header")
    }

    /// Activating plus from the keyboard moves focus into the new note's
    /// text and releases the header pin.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func keyboardFocusOnPlusEndsInTextViewAfterNewNote() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        let tv = try #require(window.contentView.flatMap(findTextView))
        window.makeFirstResponder(tv)
        tv.insertText("before", replacementRange: tv.selectedRange())
        pump(0.1)

        // Focus on the plus control (its proxy is the first of the three
        // header buttons); the pin is what SwiftUI focus reports.
        let plusProxy = try #require(controlProxies(in: window).first)
        window.makeFirstResponder(plusProxy)
        pump(0.2)
        controller.chrome.setKeyboardPinned(true)
        #expect(controller.chrome.header, "keyboard focus pins the header")

        controller.newNote()
        pump(0.35)
        let newTV = try #require(window.contentView.flatMap(findTextView))
        #expect(window.firstResponder === newTV, "the text view is first responder")
        #expect(!controller.chrome.header, "the header is not pinned any more")
    }

    /// ⌘N on an already empty note reuses it instead of stacking empties
    /// (double-clicking plus must make at most one new note).
    @Test func newNoteReusesCurrentEmptyNote() throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        let firstID = controller.noteID
        let firstCount = controller.store.liveNotes.count
        #expect(controller.note.text == "")

        controller.newNote()
        #expect(controller.noteID == firstID, "an empty current note is reused")
        #expect(controller.store.liveNotes.count == firstCount)

        let tv = try #require(controller.window.contentView.flatMap(findTextView))
        controller.window.makeFirstResponder(tv)
        tv.insertText("x", replacementRange: tv.selectedRange())
        pump(0.1)
        controller.newNote()
        let secondID = controller.noteID
        #expect(secondID != firstID, "a non-empty note gets a new neighbour")
        #expect(controller.note.text == "")
        controller.newNote()
        #expect(controller.noteID == secondID, "the second ⌘N reuses the empty note")
    }

    /// A long pad name truncates in the middle; at the minimum window
    /// width it must not push the text off the page, header hidden or not.
    @Test func longPadNameDoesNotPushTextSideways() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        let name = String(repeating: "A", count: 25)
        _ = try controller.workspace.apply(.createProject(name: name))
        controller.switchPad(.project(name))
        window.setFrame(NSRect(x: 80, y: 80, width: 360, height: 460), display: true)
        controller.render()
        pump(0.5)

        #expect(window.contentView?.bounds.width == 360)
        let tv = try #require(window.contentView.flatMap(findTextView))
        let inWindow = tv.convert(tv.bounds, to: nil)
        #expect(inWindow.minX >= 0, "the text starts on the page, got \(inWindow)")
        #expect(inWindow.maxX <= 360, "the text ends on the page, got \(inWindow)")
        var popupMaxX: CGFloat = 0
        func findPopup(_ v: NSView) {
            if v is NSPopUpButton { popupMaxX = max(popupMaxX, v.convert(v.bounds, to: nil).maxX) }
            v.subviews.forEach(findPopup)
        }
        if let content = window.contentView { findPopup(content) }
        #expect(popupMaxX <= 360, "the pad menu stays in the window, got \(popupMaxX)")
    }

    /// Hiding and reopening the overlay recomputes the header from where
    /// the pointer really is, instead of leaving it up from before.
    @Test func toggleResetsHeaderFromRealPointerPosition() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        #expect(controller.chrome.header)

        controller.toggle()
        #expect(!window.isVisible)
        controller.toggle()
        pump(0.35)
        #expect(window.isVisible)

        let content = try #require(window.contentView)
        let origin = content.convert(content.bounds.origin, to: nil)
        let screenPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let x = screenPoint.x - origin.x
        let fromTop = origin.y + content.bounds.height - screenPoint.y
        let inside = x >= 0 && x <= content.bounds.width && fromTop >= 0 && fromTop <= content.bounds.height
        let expected = inside && fromTop <= ZenMetrics.headerBand
        #expect(controller.chrome.header == expected,
                "header=\(controller.chrome.header) expected=\(expected) fromTop=\(fromTop) inside=\(inside)")
    }

    // MARK: - Snapshots

    func snap(_ window: NSWindow, _ name: String) throws {
        guard let dir = Self.snapshotDir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pump(0.4)
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test(.enabled(if: snapshotDir != nil)) func controlStates() throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        let tv = try #require(controller.window.contentView.flatMap(findTextView))
        controller.window.makeFirstResponder(tv)
        tv.insertText("Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks", replacementRange: tv.selectedRange())
        pump(0.2)
        _ = try controller.workspace.apply(.createNote(.scratch, text: "Second note\nanother line"))
        controller.render(preservingFocus: true)
        pump(0.3)

        for dark in [false, true] {
            controller.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let mode = dark ? "dark" : "light"
            controller.chrome.pointer(nil, height: 460)
            try snap(controller.window, "10-c13-rest-\(mode)")
            controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
            try snap(controller.window, "11-c13-top-\(mode)")
            controller.chrome.pointer(CGPoint(x: 300, y: 450), height: 460)
            try snap(controller.window, "12-c13-bottom-\(mode)")
        }
        controller.window.appearance = nil
    }
}
