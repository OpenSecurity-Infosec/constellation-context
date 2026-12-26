import AppKit
import InkCore
import UniformTypeIdentifiers

/// The Mac whiteboard surface: a flipped, layer-backed view that shows the
/// editor's board and turns real events into the editor's plain input. Drawing
/// is in `WhiteboardPainter`.
@MainActor
public final class WhiteboardView: NSView {
    public let editor: BoardEditor
    /// Looking, moving the view and copying still work.
    public var isReadOnly = false
    /// Where copies go and pastes come from. The app gives it the general one,
    /// tests a private one.
    public let pasteboard: NSPasteboard
    public var pictureSource = WhiteboardPictureSource.system
    /// Called after every input the editor answers, camera moves included.
    public var onOutcome: ((EditOutcome) -> Void)?
    /// Called with one plain sentence when something was refused.
    public var onRefusal: ((String) -> Void)?

    let painter = WhiteboardPainter()
    public internal(set) var textEditorView: WhiteboardTextView?
    public var isEditingText: Bool { textEditorView != nil }
    let typingUndo = UndoManager()
    private(set) var spaceIsDown = false

    var accessibilityShapes: [String: WhiteboardAXElement] = [:]
    var accessibilityList: (revision: Int, elements: [WhiteboardAXElement])?

    public init(editor: BoardEditor, pasteboard: NSPasteboard) {
        self.editor = editor
        self.pasteboard = pasteboard
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL, .png, .tiff])
        themeWatch = WhiteboardThemeWatch { [weak self] in self?.needsDisplay = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override var isOpaque: Bool { true }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        editor.viewportSize = Point2D(x: max(newSize.width, 1), y: max(newSize.height, 1))
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        layoutTextEditor()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var themeWatch: WhiteboardThemeWatch?

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let newWindow {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowLostKeys), name: NSWindow.didResignKeyNotification, object: newWindow)
        }
    }

    /// The space bar may be let go in another window, where we never hear of it.
    @objc private func windowLostKeys() { spaceIsDown = false }

    public override func resignFirstResponder() -> Bool {
        spaceIsDown = false
        return super.resignFirstResponder()
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        painter.follow(effectiveAppearance)
        painter.increasesContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        painter.draw(editor, in: ctx, size: bounds.size)
    }

    // MARK: - A part of the board, for whoever asks

    /// What is in one part of the board, in board coordinates: the shapes that
    /// touch it, and a picture of it as it is drawn here (PNG, longest side at
    /// most `longestSide` pixels, never drawn larger than the board is). Only
    /// reads. A caller that hands either to a model sends it through the
    /// privacy check first.
    public func region(_ rect: Rect2D, longestSide: Int = 1600) -> WhiteboardRegion {
        let shapes = editor.shapes(in: rect)
        painter.follow(effectiveAppearance)
        return WhiteboardRegion(rect: rect, shapes: shapes, picture: painter.picture(of: editor, in: rect, longestSide: longestSide))
    }

    // MARK: - Coordinates

    func boardPoint(from viewPoint: NSPoint) -> Point2D {
        editor.camera.screenToWorld(Point2D(x: viewPoint.x, y: viewPoint.y))
    }

    /// Where a part of the board is in this view, and in `WhiteboardContainerView.overlay`.
    public func viewRect(_ rect: Rect2D) -> NSRect {
        let corner = editor.camera.worldToScreen(x: rect.minX, y: rect.minY)
        return NSRect(x: corner.x, y: corner.y, width: rect.width * editor.camera.zoom, height: rect.height * editor.camera.zoom)
    }

    private var middle: Point2D { boardPoint(from: NSPoint(x: bounds.midX, y: bounds.midY)) }

    // MARK: - What the editor answers

    /// Shows what an input did: the board, the clipboard, a refusal, the text
    /// field, and what VoiceOver should know.
    public func applyOutcome(_ outcome: EditOutcome) {
        if let data = outcome.copiedData { writeCopy(data) }
        if let refusal = outcome.refusal { refuse(refusal) }
        needsDisplay = true
        if outcome.editingTextID != nil { showTextEditor() }
        if outcome.cameraChanged || !outcome.changedIDs.isEmpty { layoutTextEditor() }
        if !outcome.changedIDs.isEmpty { NSAccessibility.post(element: self, notification: .layoutChanged) }
        if let point = outcome.requestImageAt { choosePicture(at: point) }
        onOutcome?(outcome)
    }

    /// Call when the board changed other than through this view.
    public func boardChanged(_ outcome: EditOutcome) { applyOutcome(outcome) }

    @discardableResult
    public func send(_ input: EditorInput) -> EditOutcome {
        guard !isReadOnly || Self.isLooking(input) else { return EditOutcome() }
        let outcome = editor.handle(input)
        applyOutcome(outcome)
        return outcome
    }

    private static func isLooking(_ input: EditorInput) -> Bool {
        switch input {
        case .key(.escape), .key(.selectAll), .key(.copySelection), .key(.zoomActual), .key(.zoomFit): true
        case .key, .pointer: false
        }
    }

    func refuse(_ sentence: String) { onRefusal?(sentence) }

    private func cameraMoved() {
        var outcome = EditOutcome()
        outcome.cameraChanged = true
        applyOutcome(outcome)
    }

    /// Keeps what is being typed and ends a drag where it is. For closing.
    public func finishEditing() {
        commitTextField()
        applyOutcome(editor.finishGesture())
    }

    // MARK: - Pointer

    private func send(_ event: NSEvent, _ phase: EditorPointer.Phase) {
        var modifiers: EditorModifiers = []
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if spaceIsDown { modifiers.insert(.space) }
        send(.pointer(EditorPointer(phase: phase, point: boardPoint(from: convert(event.locationInWindow, from: nil)),
                                    modifiers: modifiers, clickCount: event.clickCount)))
    }

    public override func mouseDown(with event: NSEvent) {
        commitTextField()
        window?.makeFirstResponder(self)
        if isReadOnly {
            editor.selectHit(at: boardPoint(from: convert(event.locationInWindow, from: nil)))
            needsDisplay = true
        }
        send(event, .down)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isReadOnly else { return send(event, .moved) }
        editor.camera.pan(by: Point2D(x: event.deltaX, y: event.deltaY))
        cameraMoved()
    }
    public override func mouseUp(with event: NSEvent) { send(event, .up) }

    public override func rightMouseDown(with event: NSEvent) {
        guard !editor.isInteracting, !isReadOnly else { return }
        commitTextField()
        window?.makeFirstResponder(self)
        editor.selectHit(at: boardPoint(from: convert(event.locationInWindow, from: nil)))
        needsDisplay = true
        NSMenu.popUpContextMenu(makeStyleMenu(), with: event, for: self)
    }

    public override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let step = event.hasPreciseScrollingDeltas ? 0.008 : 0.05
            zoom(by: exp(event.scrollingDeltaY * step), event)
        } else {
            editor.camera.pan(by: Point2D(x: event.scrollingDeltaX, y: event.scrollingDeltaY))
            cameraMoved()
        }
    }

    public override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification, event) }

    private func zoom(by factor: Double, _ event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil)
        editor.camera.zoom(by: factor, about: Point2D(x: place.x, y: place.y))
        cameraMoved()
    }

    // MARK: - Keys

    public override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceIsDown = false } else { super.keyUp(with: event) }
    }

    /// Maps a real key onto the editor. False when the key is not the board's,
    /// as while a text is being typed; it then goes on up the chain.
    @discardableResult
    public func handleKey(_ event: NSEvent) -> Bool {
        if isEditingText { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let characters = (event.charactersIgnoringModifiers ?? "").lowercased()
        if flags.contains(.command) { return handleCommand(characters, flags) }
        if flags == .control, event.keyCode == 36 { // ⌃Return, the menu key of macOS
            showStyleMenu()
            return true
        }
        guard flags.isSubset(of: .shift) else { return false }
        let step = flags == .shift ? 10.0 : 1.0
        switch event.keyCode {
        case 49: spaceIsDown = true
        case 53: send(.key(.escape))
        case 51, 117: send(.key(.deleteSelection))
        case 48: moveFocus(forward: flags != .shift)
        case 123: send(.key(.nudge(x: -step, y: 0)))
        case 124: send(.key(.nudge(x: step, y: 0)))
        case 125: send(.key(.nudge(x: 0, y: step)))
        case 126: send(.key(.nudge(x: 0, y: -step)))
        case 18 where flags == .shift: send(.key(.zoomFit))
        default:
            let tools: [String: BoardTool] = [
                "v": .select, "r": .rectangle, "o": .ellipse, "d": .diamond, "a": .arrow,
                "l": .line, "p": .draw, "t": .text, "9": .image,
            ]
            guard let tool = tools[characters] else { return false }
            send(.key(.tool(tool)))
        }
        return true
    }

    private func handleCommand(_ characters: String, _ flags: NSEvent.ModifierFlags) -> Bool {
        switch (characters, flags) {
        case ("z", .command): undo(nil)
        case ("z", [.command, .shift]): redo(nil)
        case ("c", .command): copy(nil)
        case ("x", .command): cut(nil)
        case ("v", .command): paste(nil)
        case ("a", .command): selectAll(nil)
        case ("d", .command): send(.key(.duplicateSelection))
        case ("g", .command): send(.key(.groupSelection))
        case ("g", [.command, .shift]): send(.key(.ungroupSelection))
        case ("0", .command): send(.key(.zoomActual))
        default: return false
        }
        return true
    }

    /// Tab goes through the shapes in board order, and past the last one on to
    /// the bar, so the board does not keep the keyboard for itself.
    func moveFocus(forward: Bool) {
        let ids = editor.visibleElements.filter { !$0.locked && $0.id != editor.editingTextID }.map(\.id)
        let current = (forward ? editor.selection.last : editor.selection.first).flatMap { ids.firstIndex(of: $0) }
        let next = current.map { $0 + (forward ? 1 : -1) } ?? (forward ? 0 : ids.count - 1)
        guard ids.indices.contains(next) else {
            forward ? window?.selectNextKeyView(self) : window?.selectPreviousKeyView(self)
            return
        }
        selectShape(ids[next])
        NSAccessibility.post(element: accessibilityShape(ids[next]), notification: .focusedUIElementChanged)
    }

    /// Selects one shape and brings it into view.
    func selectShape(_ id: String) {
        guard !editor.isInteracting else { return }
        editor.setSelection([id])
        if let bounds = editor.bounds(of: id) {
            let seen = editor.camera.visibleWorldRect(screenSize: editor.viewportSize)
            if !seen.intersects(bounds.expanded(by: 1)) { editor.camera.pan(by: (seen.center - bounds.center) * editor.camera.zoom) }
        }
        var outcome = EditOutcome()
        outcome.selectionChanged = true
        outcome.cameraChanged = true
        applyOutcome(outcome)
    }

    // MARK: - The Edit menu

    @objc public func undo(_ sender: Any?) { send(.key(.undo)) }
    @objc public func redo(_ sender: Any?) { send(.key(.redo)) }
    @objc public func copy(_ sender: Any?) { send(.key(.copySelection)) }
    @objc public func cut(_ sender: Any?) { send(.key(.cutSelection)) }
    @objc public func delete(_ sender: Any?) { send(.key(.deleteSelection)) }
    public override func selectAll(_ sender: Any?) { send(.key(.selectAll)) }

    // MARK: - Clipboard

    private func writeCopy(_ data: Data) {
        pasteboard.clearContents()
        pasteboard.setData(data, forType: WhiteboardClipboard.shapes)
        pasteboard.setString(String(decoding: data, as: UTF8.self), forType: .string)
    }

    /// Shapes from Excalidraw or Context, or else a picture.
    @objc public func paste(_ sender: Any?) {
        guard !editor.isInteracting, !isReadOnly else { return }
        var refused: EditOutcome?
        for shapes in WhiteboardClipboard.candidates(on: pasteboard) {
            let outcome = editor.pastePayload(shapes)
            if !outcome.changedIDs.isEmpty { return applyOutcome(outcome) }
            if outcome != EditOutcome() { refused = refused ?? outcome }
        }
        if let refused { return applyOutcome(refused) }
        // PNG first: a TIFF is only a larger copy of the same picture.
        if let picture = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) { insertPicture(picture, at: middle) }
    }

    // MARK: - Pictures

    private func choosePicture(at point: Point2D) {
        let source = pictureSource
        Task { [weak self] in
            guard let url = await source.choose(self?.window) else { return }
            self?.insertPicture(at: url, point)
        }
    }

    private func insertPicture(at url: URL, _ point: Point2D) {
        guard let data = pictureSource.read(url) else { return refuse(WhiteboardPicture.notAPicture.sentence) }
        insertPicture(data, at: point)
    }

    /// Puts a picture on the board, or says in one sentence why not.
    @discardableResult
    public func insertPicture(_ data: Data, at point: Point2D) -> Bool {
        guard !isReadOnly else { return false }
        do {
            let picture = try WhiteboardPicture(data)
            commitTextField()
            let outcome = editor.insertImage(data: picture.data, mimeType: picture.mimeType, naturalWidth: picture.width,
                                             naturalHeight: picture.height, at: point)
            applyOutcome(outcome)
            return outcome.refusal == nil
        } catch {
            refuse((error as? WhiteboardPicture.Refusal ?? WhiteboardPicture.notAPicture).sentence)
            return false
        }
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        editor.isInteracting || isReadOnly ? [] : .copy
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        drop(sender.draggingPasteboard, at: boardPoint(from: convert(sender.draggingLocation, from: nil)))
    }

    func drop(_ dropped: NSPasteboard, at point: Point2D) -> Bool {
        let urls = dropped.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            let before = editor.revision
            for (index, url) in urls.enumerated() { insertPicture(at: url, point + Point2D(x: 24, y: 24) * Double(index)) }
            return editor.revision != before
        }
        guard let data = dropped.data(forType: .png) ?? dropped.data(forType: .tiff) else { return false }
        return insertPicture(data, at: point)
    }
}

extension WhiteboardView: NSMenuItemValidation {
    public func validateMenuItem(_ item: NSMenuItem) -> Bool { canPerform(item.action) }

    func canPerform(_ action: Selector?) -> Bool {
        if editor.isInteracting { return false }
        if isReadOnly, action != #selector(copy(_:)), action != #selector(selectAll(_:)) { return false }
        switch action {
        case #selector(undo(_:)): return editor.canUndo
        case #selector(redo(_:)): return editor.canRedo
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)): return !editor.selection.isEmpty
        case #selector(selectAll(_:)): return !editor.visibleElements.isEmpty
        case #selector(paste(_:)): return pasteboard.availableType(from: WhiteboardClipboard.types + [.png, .tiff]) != nil
        default: return true
        }
    }
}

/// One part of a board: where it is, the shapes in it, and a picture of it.
public struct WhiteboardRegion: Sendable {
    public let rect: Rect2D
    public let shapes: [CanvasElement]
    /// PNG. Nil when the part has no size.
    public let picture: Data?
}
