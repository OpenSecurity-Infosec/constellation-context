import AppKit
import Foundation
import InkCore
import Testing
@testable import ContextApp

@MainActor
@Suite(.serialized)
struct WhiteboardTests {
    nonisolated static let snapshotDir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("whiteboard-tests-\(UUID().uuidString)"))
    }

    func pump(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// Waits for a condition with a long limit; never a short fixed delay.
    func waitUntil(_ seconds: TimeInterval = 60, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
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

    func makeEditor(_ data: Data? = nil) throws -> BoardEditor {
        let file = data == nil ? try BoardEditor.makeEmptyFile() : try BoardFile(data!)
        var tick = 1_700_000_000_000
        var ids = 0
        var nonces = 0
        var seeds: UInt32 = 100
        return BoardEditor(
            file: file,
            now: { tick += 1000; return tick },
            makeID: { ids += 1; return "wb-\(ids)" },
            makeNonce: { nonces += 1; return nonces * 7919 + 13 },
            makeSeed: { seeds += 7; return seeds }
        )
    }

    func makeView(editor: BoardEditor, pasteboard: NSPasteboard? = nil) -> WhiteboardView {
        let view = WhiteboardView(
            editor: editor,
            pasteboard: pasteboard ?? privatePasteboard())
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        view.layoutSubtreeIfNeeded()
        return view
    }

    @discardableResult
    func draw(_ editor: BoardEditor, tool: BoardTool, from start: Point2D, to end: Point2D) -> EditOutcome {
        editor.handle(.key(.tool(tool)))
        editor.handle(.pointer(EditorPointer(phase: .down, point: start)))
        editor.handle(.pointer(EditorPointer(phase: .moved, point: end)))
        return editor.handle(.pointer(EditorPointer(phase: .up, point: end)))
    }

    func keyEvent(_ characters: String, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ) ?? NSEvent()
    }

    // MARK: Fixtures draw

    @Test func everyFixtureOpensAndDraws() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "InkCoreTests/Fixtures", directoryHint: .isDirectory)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.contains(".excalidraw") }.sorted()
        #expect(names.count >= 20)
        for name in names {
            let data = try Data(contentsOf: folder.appending(path: name))
            let editor = try makeEditor(data)
            let view = makeView(editor: editor)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "\(name)")
            view.cacheDisplay(in: view.bounds, to: rep)
        }
    }

    @Test func freehandStrokeActuallyDraws() throws {
        let editor = try makeEditor()
        draw(editor, tool: .draw, from: Point2D(x: 100, y: 100), to: Point2D(x: 300, y: 140))
        #expect(editor.file.board.elements.count == 1)
        let view = makeView(editor: editor)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // A freehand outline is filled ink, not background: some dark pixels
        // must land somewhere on the (white) board.
        var dark = 0
        for y in stride(from: 0, to: Int(view.bounds.height), by: 2) {
            for x in stride(from: 0, to: Int(view.bounds.width), by: 2) {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                if color.brightnessComponent < 0.5 { dark += 1 }
            }
        }
        #expect(dark > 20)
    }

    // MARK: Bar

    @Test func barHasTheSevenToolsAndNoOthers() throws {
        let editor = try makeEditor()
        let container = WhiteboardContainerView(editor: editor, pasteboard: privatePasteboard())
        container.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        #expect(container.bar.toolButtons.map(\.title) == ["Select", "Rectangle", "Ellipse", "Arrow", "Draw", "Text", "Image"])
        #expect(container.bar.button(for: .diamond) == nil)
        #expect(container.bar.button(for: .line) == nil)
        for entry in container.bar.toolButtons {
            #expect(entry.button.accessibilityLabel() == entry.title, "\(entry.title)")
        }
        // Pressing Rectangle picks the tool through the editor.
        container.bar.button(for: .rectangle)?.performClick(nil)
        #expect(editor.tool == .rectangle)
        container.bar.button(for: .select)?.performClick(nil)
        #expect(editor.tool == .select)
    }

    // MARK: Keys

    @Test func keyboardToolsNudgeAndUndo() throws {
        let editor = try makeEditor()
        let view = makeView(editor: editor)
        #expect(view.handleKey(keyEvent("r", keyCode: 15)))
        #expect(editor.tool == .rectangle)
        #expect(view.handleKey(keyEvent("v", keyCode: 9)))
        #expect(editor.tool == .select)

        draw(editor, tool: .rectangle, from: Point2D(x: 0, y: 0), to: Point2D(x: 100, y: 60))
        let id = try #require(editor.file.board.elements.first).id

        // Left arrow nudges by 1, Shift+Left by 10.
        #expect(view.handleKey(keyEvent("", keyCode: 123)))
        #expect(editor.element(id: id)?.x == -1)
        #expect(view.handleKey(keyEvent("", keyCode: 123, modifiers: [.shift])))
        #expect(editor.element(id: id)?.x == -11)

        // Keys for diamond and line exist even though the bar omits them.
        #expect(view.handleKey(keyEvent("d", keyCode: 2)))
        #expect(editor.tool == .diamond)
        #expect(view.handleKey(keyEvent("l", keyCode: 37)))
        #expect(editor.tool == .line)
        #expect(view.handleKey(keyEvent("", keyCode: 53))) // Escape
        #expect(editor.tool == .select)

        // Cmd-Z undoes the nudges.
        #expect(view.handleKey(keyEvent("z", keyCode: 6, modifiers: [.command])))
        #expect(editor.element(id: id)?.x == -1)
    }

    @Test func keysDoNotChangeToolsWhileTyping() throws {
        let editor = try makeEditor()
        let view = makeView(editor: editor)
        let began = editor.beginNewText(at: Point2D(x: 20, y: 20), containerID: nil)
        let textID = try #require(began.editingTextID)
        view.applyOutcome(began)
        #expect(view.isEditingText)

        // A single key that would pick Rectangle goes to the text field.
        #expect(!view.handleKey(keyEvent("r", keyCode: 15)))
        #expect(editor.tool == .select)

        let field = try #require(view.textEditorView)
        field.insertText("Ridge", replacementRange: field.selectedRange())
        view.commitTextField()
        guard case .text(let value) = try #require(editor.element(id: textID)) else {
            Issue.record("not a text element"); return
        }
        #expect(value.text == "Ridge")
        #expect(!view.isEditingText)
    }

    // MARK: Clipboard through a private pasteboard

    @Test func copyAndPasteThroughPrivatePasteboard() throws {
        let board = privatePasteboard()
        let editor = try makeEditor()
        draw(editor, tool: .rectangle, from: Point2D(x: 0, y: 0), to: Point2D(x: 100, y: 60))
        draw(editor, tool: .rectangle, from: Point2D(x: 300, y: 0), to: Point2D(x: 400, y: 60))
        draw(editor, tool: .arrow, from: Point2D(x: 100, y: 30), to: Point2D(x: 300, y: 30))
        let source = makeView(editor: editor, pasteboard: board)
        editor.handle(.key(.selectAll))
        source.copy(nil)
        let payload = try #require(board.string(forType: NSPasteboard.PasteboardType.string))
        #expect(payload.contains("\"excalidraw\""))

        let editor2 = try makeEditor()
        let target = makeView(editor: editor2, pasteboard: board)
        target.paste(nil)
        #expect(editor2.file.board.elements.count == 3)
        #expect(editor2.selection.count == 3)
    }

    // MARK: Accessibility

    @Test func accessibilityNamesAndTabOrder() throws {
        let editor = try makeEditor()
        draw(editor, tool: .rectangle, from: Point2D(x: 0, y: 0), to: Point2D(x: 200, y: 100))
        let box = try #require(editor.file.board.elements.first).id
        let began = editor.beginNewText(at: Point2D(x: 100, y: 50), containerID: box)
        let textID = try #require(began.editingTextID)
        editor.commitText(id: textID, text: "Guest Wi-Fi")
        draw(editor, tool: .arrow, from: Point2D(x: 200, y: 50), to: Point2D(x: 400, y: 50))

        let view = makeView(editor: editor)
        let labels = view.accessibilityShapeElements.map { $0.accessibilityLabel() ?? "" }
        #expect(labels.contains("Rectangle, Guest Wi-Fi"))
        #expect(labels.contains { $0.hasPrefix("Arrow") })
        #expect(view.accessibilityShapeElements.count == 2)

        editor.setSelection([])
        view.moveFocus(forward: true)
        #expect(editor.selection == [box])
    }

    // MARK: Images

    @Test func oversizedImageIsRefusedInOneSentence() throws {
        let editor = try makeEditor()
        let container = WhiteboardContainerView(
            editor: editor,
            pasteboard: privatePasteboard())
        container.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        #expect(!container.boardView.insertPicture(Data(count: BoardEditor.maximumImageBytes + 1), at: Point2D(x: 10, y: 10)))
        #expect(editor.file.board.elements.isEmpty)
        #expect(container.statusLabel.stringValue.contains("10 MB"))
        #expect(!container.statusLabel.isHidden)
    }

    // MARK: Real pointer events through a window

    func mouseEvent(_ window: NSWindow, _ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)
    }

    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await Self.windowsCanTakeKeys() })
    func pointerDrawsARectangleThroughTheWindow() throws {
        let editor = try makeEditor()
        let container = WhiteboardContainerView(
            editor: editor,
            pasteboard: privatePasteboard())
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 620),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        // A window that is not the key one keeps the first click for itself.
        // That happens when somebody is using another app meanwhile.
        let isKey = waitUntil(10) { NSApp.keyWindow === window }
        func post(_ event: NSEvent?) {
            guard let event else { return }
            if isKey { return window.sendEvent(event) }
            switch event.type {
            case .leftMouseDown: container.boardView.mouseDown(with: event)
            case .leftMouseDragged: container.boardView.mouseDragged(with: event)
            default: container.boardView.mouseUp(with: event)
            }
        }

        container.bar.button(for: .rectangle)?.performClick(nil)
        pump(0.1)
        post(mouseEvent(window, .leftMouseDown, at: NSPoint(x: 60, y: 60)))
        pump(0.1)
        // The bar steps aside while drawing.
        #expect(waitUntil { container.bar.alphaValue == 0 })
        post(mouseEvent(window, .leftMouseDragged, at: NSPoint(x: 220, y: 160)))
        post(mouseEvent(window, .leftMouseUp, at: NSPoint(x: 220, y: 160)))
        pump(0.2)
        #expect(editor.file.board.elements.count == 1)
        #expect(editor.tool == .select)
        #expect(editor.selection.count == 1)
        #expect(waitUntil { container.bar.alphaValue == 1 })
    }

    // MARK: Snapshots (opt-in)

    func snapshot(_ container: WhiteboardContainerView, name: String) throws {
        guard let dir = Self.snapshotDir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1000, height: 680),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.titleVisibility = .hidden
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        pump(0.4)
        container.layoutSubtreeIfNeeded()
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func screenBoard(_ editor: BoardEditor) {
        // The screen's drawing, with made-up words of our own.
        func labelledRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ label: String, sub: String? = nil) {
            draw(editor, tool: .rectangle, from: Point2D(x: x, y: y), to: Point2D(x: x + w, y: y + h))
            let box = editor.file.board.elements.last?.id ?? ""
            let began = editor.beginNewText(at: Point2D(x: x + w / 2, y: y + h / 2), containerID: box)
            if let id = began.editingTextID { editor.commitText(id: id, text: label) }
            if let sub {
                let note = editor.beginNewText(at: Point2D(x: x + w / 2, y: y + h + 30), containerID: nil)
                if let id = note.editingTextID { editor.commitText(id: id, text: sub) }
            }
        }
        labelledRect(40, 60, 190, 90, "Guest Wi-Fi")
        labelledRect(330, 60, 210, 90, "VPN portal", sub: "9.1.4, old build")
        labelledRect(330, 240, 210, 100, "Admin page")
        draw(editor, tool: .ellipse, from: Point2D(x: 640, y: 70), to: Point2D(x: 720, y: 150))
        labelledRect(630, 240, 170, 90, "Jump box")
        labelledRect(640, 420, 190, 90, "Payroll")
        draw(editor, tool: .arrow, from: Point2D(x: 230, y: 105), to: Point2D(x: 330, y: 105))
        draw(editor, tool: .arrow, from: Point2D(x: 540, y: 105), to: Point2D(x: 640, y: 110))
        draw(editor, tool: .arrow, from: Point2D(x: 435, y: 150), to: Point2D(x: 435, y: 240))
        draw(editor, tool: .draw, from: Point2D(x: 700, y: 560), to: Point2D(x: 900, y: 540))
    }

    @Test(.enabled(if: snapshotDir != nil))
    func snapshots() throws {
        let empty = WhiteboardContainerView(
            editor: try makeEditor(),
            pasteboard: privatePasteboard())
        empty.frame = NSRect(x: 0, y: 0, width: 1000, height: 680)
        empty.appearance = NSAppearance(named: .aqua)
        try snapshot(empty, name: "01-empty-light")
        empty.appearance = NSAppearance(named: .darkAqua)
        try snapshot(empty, name: "05-empty-dark")

        let editor = try makeEditor()
        screenBoard(editor)
        let container = WhiteboardContainerView(
            editor: editor,
            pasteboard: privatePasteboard())
        container.frame = NSRect(x: 0, y: 0, width: 1000, height: 680)
        container.appearance = NSAppearance(named: .aqua)
        editor.setSelection([])
        try snapshot(container, name: "02-screen-light")

        editor.setSelection([editor.visibleElements.first?.id ?? ""])
        container.boardView.needsDisplay = true
        try snapshot(container, name: "03-selection-light")

        editor.setSelection([])
        container.appearance = NSAppearance(named: .darkAqua)
        container.boardView.needsDisplay = true
        try snapshot(container, name: "04-screen-dark")
    }
}
