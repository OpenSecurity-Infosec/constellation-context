import AppKit
import InkCore

/// The Mac whiteboard surface: a flipped, layer-backed `NSView` that draws
/// the editor's shapes with Core Graphics and turns real events into the
/// editor's plain pointer and key input.
///
/// Drawing is culled to the visible rect and the hand-drawn paths of each
/// shape are cached as `CGPath`s, keyed by the shape's version and nonce,
/// so panning a large board only replays paths. Colours come from the file;
/// in a dark appearance they pass through Excalidraw's dark-mode filter.
/// The hand font Excalidraw uses is not on the Mac and no font file is
/// added in this card: text is drawn in a named fallback face and the
/// file's family number is left untouched.
@MainActor
public final class WhiteboardView: NSView {
    public let editor: BoardEditor
    /// The pasteboard copies go to and pastes come from. The app injects
    /// the general one; tests inject a named private one.
    public var pasteboard: NSPasteboard
    /// Called after every input the editor answers, camera moves included.
    public var onOutcome: ((EditOutcome) -> Void)?
    /// Called with one plain sentence when something was refused.
    public var onRefusal: ((String) -> Void)?
    /// Called with the board point where a picture was asked for. The
    /// default opens the picture panel; tests replace it.
    public var imagePanelPresenter: ((Point2D) -> Void)?

    public private(set) var textEditorView: WhiteboardTextView?
    public var isEditingText: Bool { textEditorView != nil }
    /// Test hook: when a text field is up, keys go to it, never to tools.
    public var spaceIsDown = false

    private struct CachedPaths {
        var version: Int
        var nonce: Int
        var width: Double
        var height: Double
        var strokes: [CGPath] = []
        var fills: [CGPath] = []
        var fillPaths: [CGPath] = []
        var fillWeight: Double = 1
    }

    private var pathCache: [String: CachedPaths] = [:]
    private var imageCache: [String: NSImage] = [:]
    private var axElements: [WhiteboardAXElement] = []

    public init(editor: BoardEditor, pasteboard: NSPasteboard = .general) {
        self.editor = editor
        self.pasteboard = pasteboard
        super.init(frame: .zero)
        wantsLayer = true
        editor.viewportSize = Point2D(x: max(bounds.width, 1), y: max(bounds.height, 1))
        imagePanelPresenter = { [weak self] point in
            self?.presentImagePanel(at: point)
        }
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    var isDark: Bool {
        (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// True when the user asked for less motion. This view never animates,
    /// so it only changes how the bar steps aside (handled there).
    var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    public override func layout() {
        super.layout()
        syncViewport()
        layoutTextEditor()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncViewport()
    }

    private func syncViewport() {
        editor.viewportSize = Point2D(x: max(bounds.width, 1), y: max(bounds.height, 1))
    }

    // MARK: - Coordinates

    func boardPoint(from viewPoint: NSPoint) -> Point2D {
        editor.camera.screenToWorld(Point2D(x: Double(viewPoint.x), y: Double(viewPoint.y)))
    }

    func viewPoint(from board: Point2D) -> NSPoint {
        let screen = editor.camera.worldToScreen(board)
        return NSPoint(x: screen.x, y: screen.y)
    }

    func screenRect(for element: CanvasElement) -> NSRect {
        let bounds = ElementGeometry.worldBounds(of: element)
        let topLeft = viewPoint(from: Point2D(x: bounds.minX, y: bounds.minY))
        let bottomRight = viewPoint(from: Point2D(x: bounds.maxX, y: bounds.maxY))
        return NSRect(x: topLeft.x, y: topLeft.y,
                      width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    private func editorModifiers(from event: NSEvent) -> EditorModifiers {
        var modifiers: EditorModifiers = []
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if spaceIsDown { modifiers.insert(.space) }
        return modifiers
    }

    // MARK: - Colours and fonts

    func displayColor(_ hex: String, alpha: Double = 1) -> NSColor? {
        guard !hex.isEmpty, hex != "transparent" else { return nil }
        let rgba = ColorMath.displayedColor(
            forStoredHex: hex, context: isDark ? .boardDark : .boardLight)
        if rgba.a <= 0 { return nil }
        return NSColor(srgbRed: CGFloat(rgba.r), green: CGFloat(rgba.g),
                       blue: CGFloat(rgba.b), alpha: CGFloat(rgba.a * alpha))
    }

    private var backgroundHex: String? {
        if case .string(let value)? = editor.file.board.appState["viewBackgroundColor"] {
            return value
        }
        return nil
    }

    private func fillBackground(_ ctx: CGContext) {
        let color: NSColor
        if let hex = backgroundHex, let parsed = displayColor(hex) {
            color = parsed
        } else {
            color = isDark ? NSColor(srgbRed: 0.09, green: 0.095, blue: 0.14, alpha: 1)
                           : NSColor.white
        }
        ctx.setFillColor(color.cgColor)
        ctx.fill(bounds)
    }

    /// The named handwriting fallback. The file keeps its family number.
    func font(for text: TextElement, scale: Double) -> NSFont {
        let size = max(CGFloat(text.fontSize * scale), 1)
        if text.fontFamily == .code || text.excalidrawFontFamily == 3 {
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        if text.fontFamily == .normal || text.excalidrawFontFamily == 2 {
            return NSFont.systemFont(ofSize: size)
        }
        if let hand = NSFont(name: "Bradley Hand", size: size) { return hand }
        return NSFont.systemFont(ofSize: size)
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        fillBackground(ctx)
        let zoom = editor.camera.zoom
        let visible = editor.camera
            .visibleWorldRect(width: Double(bounds.width), height: Double(bounds.height))
            .expanded(by: 40 / max(zoom, 0.01))
        let elements = editor.visibleElements

        for element in elements {
            if element.id == editor.editingTextID { continue }
            guard ElementGeometry.worldBounds(of: element).intersects(visible) else { continue }
            draw(element, in: ctx)
        }
        drawSelection(in: ctx)
        if let marquee = editor.marqueeRect {
            let rect = screenRect(forMarquee: marquee)
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            rect.fill()
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(rect: rect).stroke()
        }
    }

    private func screenRect(forMarquee rect: Rect2D) -> NSRect {
        let origin = viewPoint(from: Point2D(x: rect.minX, y: rect.minY))
        let size = editor.camera.zoom
        return NSRect(x: origin.x, y: origin.y, width: rect.width * size, height: rect.height * size)
    }

    private func cachedPaths(for element: CanvasElement) -> CachedPaths {
        if let cached = pathCache[element.id], cached.version == element.version,
           cached.nonce == element.versionNonce,
           cached.width == element.width, cached.height == element.height
        {
            return cached
        }
        let drawn = BoardDrawing.drawnShape(for: element)
        func path(_ points: [Point2D], closed: Bool) -> CGPath {
            let path = CGMutablePath()
            guard let first = points.first else { return path }
            path.move(to: CGPoint(x: first.x, y: first.y))
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: point.x, y: point.y))
            }
            if closed || points.count > 2 { path.closeSubpath() }
            return path
        }
        let cached = CachedPaths(
            version: element.version, nonce: element.versionNonce,
            width: element.width, height: element.height,
            strokes: drawn.strokePaths.map { path($0.points, closed: $0.closed) },
            fills: drawn.fillPolygons.map { path($0, closed: true) },
            fillPaths: drawn.fillPaths.map { path($0.points, closed: $0.closed) },
            fillWeight: drawn.fillWeight
        )
        pathCache[element.id] = cached
        return cached
    }

    private func draw(_ element: CanvasElement, in ctx: CGContext) {
        switch element {
        case .shape, .arrow, .stroke:
            drawHandDrawn(element, in: ctx)
        case .text(let text):
            draw(text: text, in: ctx)
        case .image(let image):
            draw(image: image, in: ctx)
        case .frame(let frame):
            draw(frame: frame, in: ctx)
        case .unknown:
            break
        }
    }

    private func drawHandDrawn(_ element: CanvasElement, in ctx: CGContext) {
        let cached = cachedPaths(for: element)
        let zoom = editor.camera.zoom
        let alpha = CGFloat(min(max(element.opacity, 0), 1))
        let centre = ElementGeometry.center(of: element)
        let screenCentre = editor.camera.worldToScreen(centre)

        ctx.saveGState()
        ctx.translateBy(x: CGFloat(screenCentre.x), y: CGFloat(screenCentre.y))
        ctx.rotate(by: CGFloat(element.angle))
        ctx.scaleBy(x: CGFloat(zoom), y: CGFloat(zoom))
        ctx.translateBy(x: CGFloat(-element.width / 2), y: CGFloat(-element.height / 2))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Shapes fill with their background colour. A freehand stroke's
        // outline and an arrowhead's fill are ink, so they use the stroke.
        let fillHex = element.kind == .shape ? element.backgroundColor : element.strokeColor
        let fill = displayColor(fillHex, alpha: alpha)
        if let fill {
            ctx.setFillColor(fill.cgColor)
            for polygon in cached.fills { ctx.addPath(polygon); ctx.fillPath() }
            ctx.setStrokeColor(fill.cgColor)
            ctx.setLineWidth(CGFloat(max(cached.fillWeight, 0.1)))
            for line in cached.fillPaths { ctx.addPath(line); ctx.strokePath() }
        }
        let stroke = displayColor(element.strokeColor, alpha: alpha) ?? .black
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setFillColor(stroke.cgColor)
        ctx.setLineWidth(CGFloat(max(element.strokeWidth, 0.1)))
        for line in cached.strokes { ctx.addPath(line); ctx.strokePath() }
        ctx.restoreGState()
    }

    private func draw(text: TextElement, in ctx: CGContext) {
        let zoom = editor.camera.zoom
        let element = CanvasElement.text(text)
        let centreScreen = editor.camera.worldToScreen(ElementGeometry.center(of: element))
        let rect = NSRect(x: CGFloat(-text.width * zoom / 2), y: CGFloat(-text.height * zoom / 2),
                          width: CGFloat(max(text.width * zoom, 1)), height: CGFloat(max(text.height * zoom, 1)))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = text.textAlign == .center ? .center : text.textAlign == .right ? .right : .left
        paragraph.lineBreakMode = .byWordWrapping
        let color = displayColor(text.strokeColor, alpha: CGFloat(min(max(text.opacity, 0), 1))) ?? .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: text, scale: zoom),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(centreScreen.x), y: CGFloat(centreScreen.y))
        ctx.rotate(by: CGFloat(text.angle))
        (text.text as NSString).draw(in: rect, withAttributes: attributes)
        ctx.restoreGState()
    }

    private func draw(image: ImageElement, in ctx: CGContext) {
        guard let nsImage = loadedImage(fileID: image.fileId) else { return }
        let zoom = editor.camera.zoom
        let element = CanvasElement.image(image)
        let centreScreen = editor.camera.worldToScreen(ElementGeometry.center(of: element))
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(centreScreen.x), y: CGFloat(centreScreen.y))
        ctx.rotate(by: CGFloat(image.angle))
        let rect = NSRect(x: CGFloat(-image.width * zoom / 2), y: CGFloat(-image.height * zoom / 2),
                          width: CGFloat(max(image.width * zoom, 1)), height: CGFloat(max(image.height * zoom, 1)))
        nsImage.draw(in: rect)
        ctx.restoreGState()
        _ = element
    }

    func loadedImage(fileID: String) -> NSImage? {
        if let cached = imageCache[fileID] { return cached }
        guard let embedded = editor.file.board.files[fileID] else { return nil }
        let dataURL = embedded.dataURL
        guard let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
        else { return nil }
        let image = NSImage(data: data)
        if let image { imageCache[fileID] = image }
        return image
    }

    private func draw(frame: FrameElement, in ctx: CGContext) {
        let rect = screenRect(for: .frame(frame))
        let color = displayColor(frame.strokeColor) ?? .secondaryLabelColor
        color.setStroke()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 1
        path.stroke()
        if let name = frame.name, !name.isEmpty {
            let label = NSAttributedString(string: name, attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: color,
            ])
            label.draw(at: NSPoint(x: rect.minX, y: rect.minY - 14))
        }
    }

    private func drawSelection(in ctx: CGContext) {
        guard let bounds = editor.selectionBounds, !editor.selection.isEmpty else { return }
        let zoom = editor.camera.zoom
        let origin = viewPoint(from: Point2D(x: bounds.minX, y: bounds.minY))
        let rect = NSRect(x: origin.x, y: origin.y,
                          width: bounds.width * zoom, height: bounds.height * zoom)
        let accent = increaseContrast ? NSColor.black : NSColor.controlAccentColor
        ctx.saveGState()
        if increaseContrast {
            NSColor.white.setStroke()
            let rim = NSBezierPath(rect: rect.insetBy(dx: -2, dy: -2))
            rim.lineWidth = 4
            rim.stroke()
        }
        accent.setStroke()
        let dashed = NSBezierPath(rect: rect)
        dashed.lineWidth = increaseContrast ? 2.5 : 1.5
        dashed.setLineDash([6, 4], count: 2, phase: 0)
        dashed.stroke()
        dashed.setLineDash(nil, count: 0, phase: 0)
        let handleSize: CGFloat = 9
        let corners = [
            NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.midX, y: rect.minY),
            NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.midY),
            NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.midX, y: rect.maxY),
            NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.midY),
        ]
        NSColor.white.setFill()
        accent.setStroke()
        for corner in corners {
            let handleRect = NSRect(x: corner.x - handleSize / 2, y: corner.y - handleSize / 2,
                                    width: handleSize, height: handleSize)
            NSBezierPath(rect: handleRect).fill()
            NSBezierPath(rect: handleRect).stroke()
        }
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.midX - 6, y: rect.minY - 36, width: 12, height: 12)).fill()
        accent.setStroke()
        NSBezierPath(ovalIn: NSRect(x: rect.midX - 6, y: rect.minY - 36, width: 12, height: 12)).stroke()
        ctx.restoreGState()
    }

    // MARK: - Outcomes

    /// Applies what the editor answered: refresh, clipboard, refused
    /// sentences, the text field, AX elements and the bar's owner.
    public func applyOutcome(_ outcome: EditOutcome) {
        for id in outcome.changedIDs {
            pathCache.removeValue(forKey: id)
        }
        if !outcome.changedIDs.isEmpty {
            imageCache.removeAll()
        }
        if let data = outcome.copiedData {
            writeCopy(data)
        }
        if let refusal = outcome.refusal {
            onRefusal?(refusal)
        }
        syncViewport()
        needsDisplay = true
        rebuildAccessibilityChildren()
        if let editingID = outcome.editingTextID {
            showTextEditor(for: editingID)
        }
        onOutcome?(outcome)
    }

    @discardableResult
    public func send(_ input: EditorInput) -> EditOutcome {
        let outcome = editor.handle(input)
        applyOutcome(outcome)
        return outcome
    }

    func writeCopy(_ data: Data) {
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType("com.excalidraw.json"))
        if let text = String(data: data, encoding: .utf8) {
            pasteboard.setString(text, forType: .string)
        }
    }

    public func copySelection() {
        let outcome = editor.handle(.key(.copySelection))
        applyOutcome(outcome)
    }

    public func pasteSelection() {
        let custom = NSPasteboard.PasteboardType("com.excalidraw.json")
        if let data = pasteboard.data(forType: custom) {
            applyOutcome(editor.handle(.key(.paste(data))))
            return
        }
        if let text = pasteboard.string(forType: .string),
           let data = text.data(using: .utf8), text.contains("\"excalidraw\"") {
            applyOutcome(editor.handle(.key(.paste(data))))
            return
        }
        if let imageData = pasteboardImageData() {
            presentImageData(imageData, at: viewportCentreBoardPoint())
        }
    }

    func pasteboardImageData() -> Data? {
        if let data = pasteboard.data(forType: .tiff) { return data }
        if let data = pasteboard.data(forType: .png) { return data }
        return nil
    }

    func viewportCentreBoardPoint() -> Point2D {
        boardPoint(from: NSPoint(x: bounds.midX, y: bounds.midY))
    }

    // MARK: - Pointer

    private func pointerEvent(_ event: NSEvent, phase: EditorPointer.Phase) -> EditorPointer {
        EditorPointer(
            phase: phase,
            point: boardPoint(from: convert(event.locationInWindow, from: nil)),
            modifiers: editorModifiers(from: event),
            clickCount: event.clickCount
        )
    }

    public override func mouseDown(with event: NSEvent) {
        if isEditingText { commitTextField() }
        window?.makeFirstResponder(self)
        let outcome = editor.handle(.pointer(pointerEvent(event, phase: .down)))
        applyOutcome(outcome)
    }

    public override func mouseDragged(with event: NSEvent) {
        let outcome = editor.handle(.pointer(pointerEvent(event, phase: .moved)))
        applyOutcome(outcome)
    }

    public override func mouseUp(with event: NSEvent) {
        let outcome = editor.handle(.pointer(pointerEvent(event, phase: .up)))
        applyOutcome(outcome)
    }

    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        editor.selectHit(at: boardPoint(from: convert(event.locationInWindow, from: nil)))
        needsDisplay = true
        rebuildAccessibilityChildren()
        showContextMenu(with: event)
    }

    // MARK: - Scroll, pinch

    public override func scrollWheel(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) {
            let pinch = event.hasPreciseScrollingDeltas
                ? Double(event.scrollingDeltaY) * 0.008
                : Double(event.scrollingDeltaY) * 0.05
            editor.camera.zoom(
                by: exp(pinch),
                about: Point2D(x: Double(location.x), y: Double(location.y)))
        } else {
            editor.camera.pan(by: Point2D(
                x: Double(event.scrollingDeltaX), y: Double(event.scrollingDeltaY)))
        }
        var outcome = EditOutcome()
        outcome.cameraChanged = true
        applyOutcome(outcome)
    }

    public override func magnify(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        editor.camera.zoom(
            by: 1 + Double(event.magnification),
            about: Point2D(x: Double(location.x), y: Double(location.y)))
        var outcome = EditOutcome()
        outcome.cameraChanged = true
        applyOutcome(outcome)
    }

    // MARK: - Keys

    public override func keyDown(with event: NSEvent) {
        if handleKey(event) { return }
        super.keyDown(with: event)
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceIsDown = false }
        super.keyUp(with: event)
    }

    /// Maps a real key onto editor actions. Returns false when the key was
    /// not ours (including while text is being typed or composed, when a
    /// single key must never change the tool).
    @discardableResult
    public func handleKey(_ event: NSEvent) -> Bool {
        if isEditingText { return false }
        if let field = window?.firstResponder as? NSTextView, field.hasMarkedText() { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let characters = (event.charactersIgnoringModifiers ?? "").lowercased()

        if event.keyCode == 49, !event.isARepeat {
            spaceIsDown = true
            return true
        }
        if flags.contains(.command) {
            applyCommand(characters: characters, shift: flags.contains(.shift))
            return true
        }
        if flags.contains(.control) || flags.contains(.option) { return false }

        switch event.keyCode {
        case 53: // Escape
            applyOutcome(editor.handle(.key(.escape)))
            return true
        case 51, 117: // Delete and forward delete
            applyOutcome(editor.handle(.key(.deleteSelection)))
            return true
        case 48: // Tab cycles shapes in order
            cycleSelection(forward: !flags.contains(.shift))
            return true
        case 123, 124, 125, 126: // Arrows nudge; Shift by 10
            let step = flags.contains(.shift) ? 10.0 : 1.0
            let delta: Point2D
            switch event.keyCode {
            case 123: delta = Point2D(x: -step, y: 0)
            case 124: delta = Point2D(x: step, y: 0)
            case 125: delta = Point2D(x: 0, y: step)
            default: delta = Point2D(x: 0, y: -step)
            }
            applyOutcome(editor.handle(.key(.nudge(x: delta.x, y: delta.y))))
            return true
        default:
            break
        }

        let tool: BoardTool?
        switch characters {
        case "v": tool = .select
        case "r": tool = .rectangle
        case "o": tool = .ellipse
        case "d": tool = .diamond
        case "a": tool = .arrow
        case "l": tool = .line
        case "p": tool = .draw
        case "t": tool = .text
        default: tool = nil
        }
        guard let tool else { return false }
        applyOutcome(editor.handle(.key(.tool(tool))))
        return true
    }

    private func applyCommand(characters: String, shift: Bool) {
        switch characters {
        case "z":
            applyOutcome(editor.handle(.key(shift ? .redo : .undo)))
        case "c":
            if shift { break }
            copySelection()
        case "x":
            if shift { break }
            let outcome = editor.handle(.key(.cutSelection))
            applyOutcome(outcome)
        case "v":
            if shift { break }
            pasteSelection()
        case "a":
            applyOutcome(editor.handle(.key(.selectAll)))
        case "d":
            applyOutcome(editor.handle(.key(.duplicateSelection)))
        case "g":
            applyOutcome(editor.handle(.key(shift ? .ungroupSelection : .groupSelection)))
        case "0" where !shift:
            applyOutcome(editor.handle(.key(.zoomActual)))
        case "!" where shift, "1" where shift:
            applyOutcome(editor.handle(.key(.zoomFit)))
        default:
            break
        }
    }

    /// Tab moves through the shapes in board order and focuses the matching
    /// accessibility element.
    public func cycleSelection(forward: Bool) {
        let ids = editor.visibleElements.map(\.id)
        guard !ids.isEmpty else { return }
        let current = editor.selection.first.flatMap { ids.firstIndex(of: $0) }
        let nextIndex: Int
        switch (current, forward) {
        case (nil, true): nextIndex = 0
        case (nil, false): nextIndex = ids.count - 1
        case (let index?, true): nextIndex = (index + 1) % ids.count
        case (let index?, false): nextIndex = (index - 1 + ids.count) % ids.count
        }
        editor.setSelection([ids[nextIndex]])
        needsDisplay = true
        rebuildAccessibilityChildren()
        _ = axElements.first(where: { $0.shapeID == ids[nextIndex] })
        var outcome = EditOutcome()
        outcome.selectionChanged = true
        onOutcome?(outcome)
    }

    // MARK: - Text editing in place

    func showTextEditor(for id: String) {
        guard let element = editor.element(id: id), case .text(let text) = element else { return }
        if textEditorView?.editingID == id {
            layoutTextEditor()
            return
        }
        removeTextEditor(commit: false)
        let field = WhiteboardTextView()
        field.editingID = id
        field.delegate = self
        field.isRichText = false
        field.drawsBackground = false
        field.font = font(for: text, scale: editor.camera.zoom)
        field.textColor = displayColor(text.strokeColor) ?? .labelColor
        field.string = text.text
        field.onEscape = { [weak self] in self?.cancelTextField() }
        addSubview(field)
        textEditorView = field
        layoutTextEditor()
        window?.makeFirstResponder(field)
        if !text.text.isEmpty {
            field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        }
    }

    func layoutTextEditor() {
        guard let field = textEditorView, let id = field.editingID,
              let element = editor.element(id: id) else { return }
        let rect = screenRect(for: element)
        let width = max(rect.width, 160)
        let height = max(rect.height, 30)
        field.frame = NSRect(x: rect.minX - 2, y: rect.minY - 2, width: width + 4, height: height + 4)
    }

    public func commitTextField() {
        guard let field = textEditorView, let id = field.editingID else { return }
        let value = field.string
        textEditorView = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        let outcome = editor.commitText(id: id, text: value)
        applyOutcome(outcome)
    }

    public func cancelTextField() {
        guard let field = textEditorView else { return }
        textEditorView = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        editor.cancelText()
        needsDisplay = true
        rebuildAccessibilityChildren()
    }

    private func removeTextEditor(commit: Bool) {
        guard let field = textEditorView else { return }
        textEditorView = nil
        field.removeFromSuperview()
        if commit {
            if let id = field.editingID {
                applyOutcome(editor.commitText(id: id, text: field.string))
            }
        }
    }

    // MARK: - Images

    func presentImagePanel(at boardPoint: Point2D) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
             let data = try? Data(contentsOf: url) else { return }
        presentImageData(data, at: boardPoint)
    }

    /// Inserts picture data at a board point. Oversized pictures are
    /// refused in one sentence and nothing is added.
    @discardableResult
    public func presentImageData(_ data: Data, at boardPoint: Point2D) -> EditOutcome {
        if data.count > BoardEditor.maximumImageBytes {
            let outcome = editor.insertImage(data: data, mimeType: "image/png",
                                             naturalWidth: 0, naturalHeight: 0, at: boardPoint)
            applyOutcome(outcome)
            return outcome
        }
        let image = NSImage(data: data)
        let size = image.flatMap { imagePixelSize($0) } ?? NSSize(width: 0, height: 0)
        let mime = imageMIMEType(data: data, image: image)
        let outcome = editor.insertImage(
            data: data, mimeType: mime,
            naturalWidth: Double(size.width), naturalHeight: Double(size.height),
            at: boardPoint)
        applyOutcome(outcome)
        return outcome
    }

    private func imagePixelSize(_ image: NSImage) -> NSSize? {
        for rep in image.representations {
            if rep is NSBitmapImageRep {
                return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
        }
        return image.size
    }

    private func imageMIMEType(data: Data, image: NSImage?) -> String {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if head.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if let type = image?.representations.first?.value(forKey: "TIFFCompressionType") {
            _ = type
        }
        return "image/png"
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let point = boardPoint(from: convert(sender.draggingLocation, from: nil))
        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            var inserted = false
            for url in urls {
                if let data = try? Data(contentsOf: url) {
                    presentImageData(data, at: point)
                    inserted = true
                }
            }
            return inserted
        }
        if let data = pasteboard.data(forType: .tiff) ?? pasteboard.data(forType: .png) {
            presentImageData(data, at: point)
            return true
        }
        return false
    }

    // MARK: - Accessibility

    public override func accessibilityChildren() -> [Any]? {
        rebuildAccessibilityChildrenIfNeeded()
        return axElements.isEmpty ? nil : axElements
    }

    /// The live AX elements, in board order, so tests and VoiceOver agree.
    public var accessibilityShapeElements: [WhiteboardAXElement] {
        rebuildAccessibilityChildrenIfNeeded()
        return axElements
    }

    private var axBuiltForCount = -1

    private func rebuildAccessibilityChildrenIfNeeded() {
        let elements = editor.visibleElements
        let fingerprint = elements.map { "\($0.id)|\($0.version)" }.joined(separator: ";")
        if fingerprint != axFingerprint {
            rebuildAccessibilityChildren()
        }
    }

    private var axFingerprint = ""

    func rebuildAccessibilityChildren() {
        let elements = editor.visibleElements
        axFingerprint = elements.map { "\($0.id)|\($0.version)" }.joined(separator: ";")
        axBuiltForCount = elements.count
        _ = axBuiltForCount
        axElements = elements.map { element in
            let ax = WhiteboardAXElement()
            ax.setAccessibilityParent(self)
            ax.shapeID = element.id
            ax.setAccessibilityLabel(BoardAccessibility.name(for: element, in: editor.file.board.elements))
            ax.setAccessibilityValue(editor.selection.contains(element.id) ? "selected" : nil)
            let rect = screenRect(for: element)
            if let window {
                let windowPoint = convert(rect.origin, to: nil)
                ax.setAccessibilityFrame(NSRect(
                    x: windowPoint.x + window.frame.minX,
                    y: windowPoint.y + window.frame.minY,
                    width: rect.width, height: rect.height))
            } else {
                ax.setAccessibilityFrame(rect)
            }
            return ax
        }
        setAccessibilityChildren(axElements.isEmpty ? nil : axElements)
    }

    // MARK: - Right-click menu

    func showContextMenu(with event: NSEvent) {
        let menu = NSMenu()
        let hasSelection = !editor.selection.isEmpty
        let strokeMenu = NSMenu(title: "Stroke Colour")
        for (title, hex) in Self.strokeColours {
            let item = NSMenuItem(title: title, action: #selector(applyStrokeColour(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = hex
            strokeMenu.addItem(item)
        }
        let strokeItem = NSMenuItem(title: "Stroke Colour", action: nil, keyEquivalent: "")
        strokeItem.submenu = strokeMenu
        strokeItem.isEnabled = hasSelection
        menu.addItem(strokeItem)

        let fillMenu = NSMenu(title: "Fill")
        for (title, hex) in Self.fillColours {
            let item = NSMenuItem(title: title, action: #selector(applyFillColour(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = hex
            fillMenu.addItem(item)
        }
        let fillItem = NSMenuItem(title: "Fill", action: nil, keyEquivalent: "")
        fillItem.submenu = fillMenu
        fillItem.isEnabled = hasSelection
        menu.addItem(fillItem)

        let widthMenu = NSMenu(title: "Line Width")
        for width in [1.0, 2.0, 4.0] {
            let item = NSMenuItem(title: width == 1 ? "Thin" : width == 2 ? "Medium" : "Thick",
                                  action: #selector(applyLineWidth(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = width
            widthMenu.addItem(item)
        }
        let widthItem = NSMenuItem(title: "Line Width", action: nil, keyEquivalent: "")
        widthItem.submenu = widthMenu
        widthItem.isEnabled = hasSelection
        menu.addItem(widthItem)
        menu.addItem(.separator())
        menu.addItem(menuItem("Bring to Front", #selector(applyBringToFront), enabled: hasSelection))
        menu.addItem(menuItem("Send to Back", #selector(applySendToBack), enabled: hasSelection))
        menu.addItem(menuItem("Group", #selector(applyGroup), enabled: editor.selection.count >= 2))
        menu.addItem(menuItem("Delete", #selector(applyDelete), enabled: hasSelection))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func menuItem(_ title: String, _ action: Selector, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        return item
    }

    static let strokeColours: [(String, String)] = [
        ("Black", "#1e1e1e"), ("Red", "#e03131"), ("Green", "#2f9e44"),
        ("Blue", "#1971c2"), ("Orange", "#f08c00"), ("White", "#ffffff"),
    ]
    static let fillColours: [(String, String)] = [
        ("None", "transparent"), ("Pale yellow", "#fff3bf"), ("Pale green", "#d3f9d8"),
        ("Pale blue", "#d0ebff"), ("Pale pink", "#ffdeeb"), ("Pale grey", "#e9ecef"),
    ]

    @objc func applyStrokeColour(_ item: NSMenuItem) {
        guard let hex = item.representedObject as? String else { return }
        applyOutcome(editor.setSelectionStrokeColor(hex))
    }

    @objc func applyFillColour(_ item: NSMenuItem) {
        guard let hex = item.representedObject as? String else { return }
        applyOutcome(editor.setSelectionBackgroundColor(hex))
    }

    @objc func applyLineWidth(_ item: NSMenuItem) {
        guard let width = item.representedObject as? Double else { return }
        applyOutcome(editor.setSelectionStrokeWidth(width))
    }

    @objc func applyBringToFront() { applyOutcome(editor.bringToFront()) }
    @objc func applySendToBack() { applyOutcome(editor.sendToBack()) }
    @objc func applyGroup() { applyOutcome(editor.handle(.key(.groupSelection))) }
    @objc func applyDelete() { applyOutcome(editor.handle(.key(.deleteSelection))) }
}

extension WhiteboardView: NSTextViewDelegate {
    public func textDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? WhiteboardTextView,
              field.editingID == textEditorView?.editingID else { return }
        commitTextField()
    }
}

/// One shape as a VoiceOver element.
@MainActor
public final class WhiteboardAXElement: NSAccessibilityElement {
    public var shapeID: String = ""
    public override func accessibilityRole() -> NSAccessibility.Role? { .button }
    public override func accessibilityRoleDescription() -> String? { "shape" }
}

/// The in-place text editor. Escape cancels; losing focus commits.
/// While this is up the board view sends no key to the tool shortcuts.
@MainActor
public final class WhiteboardTextView: NSTextView {
    public var editingID: String?
    public var onEscape: (() -> Void)?

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, !hasMarkedText() {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}
