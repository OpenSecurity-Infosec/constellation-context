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

    func makeController() -> ContextWindowController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-canvas-\(UUID().uuidString)", isDirectory: true)
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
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
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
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

    /// Centre of the control `steps` places left of More (22pt wide,
    /// 14pt spacing), in window coordinates.
    func pointLeftOfMore(in window: NSWindow, steps: Int) throws -> NSPoint {
        let proxies = controlProxies(in: window)
        let more = try #require(proxies.last)
        let x = more.frame.minX - CGFloat(steps) * (22 + 14) + 11
        let y = more.frame.midY
        let hosting = try #require(window.contentView?.subviews.first)
        return hosting.convert(NSPoint(x: x, y: y), to: nil)
    }

    func mouse(_ window: NSWindow, _ type: NSEvent.EventType, at point: NSPoint) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: type == .leftMouseDown ? 1 : 1, pressure: 1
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

        // Plus is two places left of More (search is one left).
        let point = try pointLeftOfMore(in: window, steps: 2)
        click(window, at: point)

        #expect(controller.noteID != oldID, "a new note became current")
        #expect(controller.note.text == "", "the new note is empty")
        #expect(controller.store.note(id: oldID)?.text == "before the click", "typed text was saved")
        #expect(controller.store.liveNotes.contains { $0.id == controller.noteID })
        let newTV = try #require(window.contentView.flatMap(findTextView))
        #expect(newTV.string == "")
        #expect(window.firstResponder === newTV, "the cursor is in the new note")
    }

    /// The search button opens the search window and leaves the note alone.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func searchClickOpensSearchWindow() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        let tv = try #require(window.contentView.flatMap(findTextView))
        window.makeFirstResponder(tv)
        tv.insertText("keep this note", replacementRange: tv.selectedRange())
        pump(0.1)
        let oldID = controller.noteID

        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        pump(0.35)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let point = try pointLeftOfMore(in: window, steps: 1)
        click(window, at: point)

        #expect(controller.noteID == oldID)
        #expect(controller.note.text == "keep this note")
        let opened = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
        #expect(!opened.isEmpty, "clicking search opened a window")
        opened.forEach { $0.orderOut(nil) }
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
        controller.chrome.pointer(CGPoint(x: 630, y: 10), height: 460, width: 640)
        #expect(controller.chrome.corner)
        #expect(lightsVisible(), "top right corner")
        controller.chrome.typing()
        #expect(lightsVisible(), "typing")
    }

    /// The header controls stay reachable while they are not drawn, so
    /// VoiceOver and Full Keyboard Access can reach them. The AX tree
    /// itself cannot be read back from the test host (the accessibility
    /// API answers kAXErrorAPIDisabled there), so this checks the
    /// in-process evidence: at rest every header button still has its
    /// Full Keyboard Access proxy and the pad menu its popup button,
    /// none of it hidden. Focus pinning is covered in ZenChromeTests
    /// (`keyboardPinKeepsHeaderForFocusAndTyping`); labels, tooltips with
    /// keys and menu items are checked there and in
    /// `everyNoteActionIsInTheSharedMenu`.
    @Test func controlsStayReachableAtRest() {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        #expect(!controller.chrome.header && !controller.chrome.footer)
        pump(0.3)
        #expect(controlProxies(in: window).count == 3, "new, search and more keep keyboard proxies at rest")
        var popups = 0
        func walk(_ v: NSView) {
            if v is NSPopUpButton { popups += 1 }
            v.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        #expect(popups == 1, "the pad menu popup is present at rest")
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
            controller.chrome.pointer(CGPoint(x: 630, y: 10), height: 460, width: 640)
            try snap(controller.window, "12-c13-corner-\(mode)")
            controller.chrome.pointer(CGPoint(x: 300, y: 450), height: 460)
            try snap(controller.window, "13-c13-bottom-\(mode)")
        }
        controller.window.appearance = nil
    }
}
