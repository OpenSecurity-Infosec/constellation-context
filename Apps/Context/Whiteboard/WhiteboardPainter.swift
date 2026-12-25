import AppKit
import InkCore

/// Draws a board with Core Graphics. The hand-drawn paths of each shape are
/// kept and made again only when its outline changes, so panning and dragging
/// replay them. Colours come from the file; in a dark window they go through
/// Excalidraw's dark-mode filter.
@MainActor
final class WhiteboardPainter {
    /// The colour of what is selected, from the board's screen.
    static let accent = NSColor(srgbRed: 0x8F / 255, green: 0xB8 / 255, blue: 0xFF / 255, alpha: 1)
    static let onAccent = NSColor(srgbRed: 0x12 / 255, green: 0x13 / 255, blue: 0x1E / 255, alpha: 1)
    static let darkPaper = NSColor(srgbRed: 0x17 / 255, green: 0x18 / 255, blue: 0x25 / 255, alpha: 1)

    let pictures = WhiteboardPictureCache()
    private let panning = WhiteboardPanning()
    var isDark = false { didSet { if isDark != oldValue { colors = [:] } } }
    var increasesContrast = false

    /// Nobody changes a path once it is made, so any thread may make them.
    private struct Paths: @unchecked Sendable {
        var version: Int
        var nonce: Int
        /// The shape without what does not change its outline.
        var look: CanvasElement
        let strokes: CGPath
        let ink: CGPath
        let fill: CGPath
        let hatching: CGPath
        let hatchingWidth: Double
        let size: Point2D

        func isOf(_ element: CanvasElement) -> Bool { version == element.version && nonce == element.versionNonce }
    }

    private var paths: [String: Paths] = [:]
    /// Made ahead for shapes that are about to change.
    private var prepared: [String: Paths] = [:]
    private var colors: [String: CGColor?] = [:]

    // MARK: - Colours and fonts

    func color(_ hex: String) -> CGColor? {
        if let known = colors[hex] { return known }
        var color: CGColor?
        if !hex.isEmpty, hex != "transparent" {
            let rgba = ColorMath.displayedColor(forStoredHex: hex, context: isDark ? .boardDark : .boardLight)
            if rgba.a > 0 { color = CGColor(srgbRed: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a) }
        }
        colors[hex] = color
        return color
    }

    func paper(for board: BoardDocument) -> CGColor {
        let hex = board.appState["viewBackgroundColor"]?.stringValue ?? "#ffffff"
        if isDark, hex.lowercased() == "#ffffff" { return Self.darkPaper.cgColor }
        return color(hex) ?? (isDark ? Self.darkPaper.cgColor : .white)
    }

    /// Excalidraw's fonts are not on the Mac and no font file is added, so this
    /// is the nearest one there is. The file keeps its own font number.
    func font(for text: TextElement, scale: Double) -> NSFont {
        let size = max(text.fontSize * scale, 1)
        switch (text.excalidrawFontFamily, text.fontFamily) {
        case (3, _), (8, _), (nil, .code): return .monospacedSystemFont(ofSize: size, weight: .regular)
        case (2, _), (6, _), (7, _), (nil, .normal): return .systemFont(ofSize: size)
        default: return NSFont(name: "Bradley Hand", size: size) ?? .systemFont(ofSize: size)
        }
    }

    // MARK: - The board

    func draw(_ editor: BoardEditor, in ctx: CGContext, size: CGSize) {
        let matrix = ctx.userSpaceToDeviceSpaceTransform
        let scale = max(hypot(matrix.a, matrix.b), 0.01)
        // On whole pixels, so that a pan can move what is drawn already.
        var camera = editor.camera
        camera.offset = Point2D(x: (camera.offset.x * scale).rounded() / scale, y: (camera.offset.y * scale).rounded() / scale)
        let isPlain = !editor.isInteracting && editor.editingTextID == nil
        let look = WhiteboardPanning.Look(
            board: ObjectIdentifier(editor), revision: isPlain ? editor.revision : -1, zoom: camera.zoom,
            size: size, scale: scale, isDark: isDark)
        let isPan = isPlain && panning.draw(look, offset: camera.offset, in: ctx) { drawShapes(editor, camera, in: $0, $1) }
        if !isPan { drawShapes(editor, camera, in: ctx, CGRect(origin: .zero, size: size)) }
        drawSelection(editor, camera, in: ctx)
        if paths.count > 20_000 { paths = [:] }
        if prepared.count > 20_000 { prepared = [:] }
    }

    /// The paper and the shapes in one part of the view.
    private func drawShapes(_ editor: BoardEditor, _ camera: Camera2D, in ctx: CGContext, _ part: CGRect) {
        ctx.setFillColor(paper(for: editor.file.board))
        ctx.fill(part)
        let corner = camera.screenToWorld(Point2D(x: part.minX, y: part.minY))
        let seen = Rect2D(x: corner.x, y: corner.y, width: part.width / camera.zoom, height: part.height / camera.zoom)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for element in editor.shapes(in: seen.expanded(by: 60 / camera.zoom + 20)) where element.id != editor.editingTextID {
            draw(element, editor, camera, in: ctx)
        }
    }

    private func draw(_ element: CanvasElement, _ editor: BoardEditor, _ camera: Camera2D, in ctx: CGContext) {
        let box = element.box
        let middle = camera.worldToScreen(box.center)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if case .arrow = element, let label = editor.label(of: element.id) { cut(label, camera, in: ctx) }
        ctx.translateBy(x: middle.x, y: middle.y)
        ctx.rotate(by: element.angle)
        ctx.scaleBy(x: camera.zoom, y: camera.zoom)
        let isFaint = element.opacity < 1
        if isFaint {
            ctx.setAlpha(min(max(element.opacity, 0), 1))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        switch element {
        case .shape, .arrow, .stroke: drawLines(element, isMoving: editor.isBeingChanged(element.id), in: ctx)
        case .text(let text): draw(text, in: ctx)
        case .image(let image): draw(image, editor, in: ctx)
        case .frame(let frame): draw(frame, zoom: camera.zoom, in: ctx)
        case .unknown: break
        }
        if isFaint { ctx.endTransparencyLayer() }
    }

    /// Leaves room in an arrow for its words.
    private func cut(_ label: TextElement, _ camera: Camera2D, in ctx: CGContext) {
        let corner = camera.worldToScreen(x: label.x, y: label.y)
        let hole = CGRect(x: corner.x, y: corner.y, width: label.width * camera.zoom, height: label.height * camera.zoom)
            .insetBy(dx: -4 * camera.zoom, dy: 0)
        ctx.addRect(ctx.boundingBoxOfClipPath)
        ctx.addRect(hole)
        ctx.clip(using: .evenOdd)
    }

    private func drawLines(_ element: CanvasElement, isMoving: Bool, in ctx: CGContext) {
        let paths = paths(for: element, isMoving: isMoving)
        ctx.translateBy(x: -paths.size.x / 2, y: -paths.size.y / 2)
        if let color = color(element.backgroundColor) {
            fill(paths.fill, color, in: ctx)
            stroke(paths.hatching, color, width: paths.hatchingWidth, in: ctx)
        }
        if let color = color(element.strokeColor) {
            fill(paths.ink, color, in: ctx)
            stroke(paths.strokes, color, width: element.strokeWidth, in: ctx)
        }
    }

    private func fill(_ path: CGPath, _ color: CGColor, in ctx: CGContext) {
        guard !path.isEmpty else { return }
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private func stroke(_ path: CGPath, _ color: CGColor, width: Double, in ctx: CGContext) {
        guard !path.isEmpty else { return }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(max(width, 0.1))
        ctx.addPath(path)
        ctx.strokePath()
    }

    /// Makes the paths of these shapes away from the main thread. They are used
    /// once a shape is as it is here.
    func prepare(_ shapes: [CanvasElement]) async {
        let missing = shapes.filter { shape in
            guard !shape.isDeleted, [.shape, .arrow, .stroke].contains(shape.kind) else { return false }
            return paths[shape.id]?.isOf(shape) != true && prepared[shape.id]?.isOf(shape) != true
        }
        guard !missing.isEmpty else { return }
        let made = await Task.detached(priority: .userInitiated) {
            Dictionary(missing.map { ($0.id, Self.made(for: $0, look: Self.look(of: $0))) }) { first, _ in first }
        }.value
        prepared.merge(made) { _, new in new }
    }

    private func paths(for element: CanvasElement, isMoving: Bool) -> Paths {
        // Left where they are: to move thousands of them takes a while too.
        let ready = prepared[element.id]
        if let ready, !isMoving, ready.isOf(element) {
            // Used now: it is a path like any other, and need not be kept twice.
            prepared[element.id] = nil
            paths[element.id] = ready
            return ready
        }
        let known = paths[element.id]
        if let known, !isMoving, known.isOf(element) { return known }
        let look = Self.look(of: element)
        for case var known? in [known, ready] where known.look == look {
            known.version = element.version
            known.nonce = element.versionNonce
            paths[element.id] = known
            return known
        }
        let made = Self.made(for: element, look: look)
        paths[element.id] = made
        return made
    }

    private nonisolated static func look(of element: CanvasElement) -> CanvasElement {
        var look = element
        look.x = 0
        look.y = 0
        look.angle = 0
        look.version = 0
        look.versionNonce = 0
        look.updated = 0
        look.index = nil
        look.frameId = nil
        look.groupIds = []
        look.boundElements = nil
        return look
    }

    private nonisolated static func made(for element: CanvasElement, look: CanvasElement) -> Paths {
        let drawn = BoardDrawing.drawnShape(for: element)
        func path(_ parts: [DrawnPath]) -> CGPath {
            let path = CGMutablePath()
            for part in parts where part.points.count > 1 {
                path.addLines(between: part.points.map { CGPoint(x: $0.x, y: $0.y) })
                if part.closed { path.closeSubpath() }
            }
            // One that cannot change, with its box known, is quicker to draw
            // the first time.
            let done = path.copy() ?? path
            _ = done.boundingBoxOfPath
            return done
        }
        func area(_ polygons: [[Point2D]]) -> CGPath { path(polygons.map { DrawnPath(points: $0, closed: true) }) }
        return Paths(
            version: element.version, nonce: element.versionNonce, look: look,
            strokes: path(drawn.strokePaths), ink: area(drawn.inkPolygons), fill: area(drawn.fillPolygons),
            hatching: path(drawn.fillPaths), hatchingWidth: drawn.fillWeight, size: drawn.size)
    }

    /// Line by line, as the lines are in the file. A line that is wider in this
    /// font than in Excalidraw's is squeezed; nothing is cut off.
    private func draw(_ text: TextElement, in ctx: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: text, scale: 1),
            .foregroundColor: color(text.strokeColor).flatMap(NSColor.init(cgColor:)) ?? .labelColor,
        ]
        let lineHeight = text.fontSize * (text.lineHeight ?? 1.25)
        for (index, line) in text.text.components(separatedBy: "\n").enumerated() where !line.isEmpty {
            let words = NSAttributedString(string: line, attributes: attributes)
            let size = words.size()
            let width = min(size.width, max(text.width, 1))
            let spare = text.width - width
            let x = text.textAlign == .left ? 0 : text.textAlign == .right ? spare : spare / 2
            ctx.saveGState()
            ctx.translateBy(x: x - text.width / 2, y: (Double(index) + 0.5) * lineHeight - size.height / 2 - text.height / 2)
            ctx.scaleBy(x: size.width > 0 ? width / size.width : 1, y: 1)
            words.draw(at: .zero)
            ctx.restoreGState()
        }
    }

    private func draw(_ image: ImageElement, _ editor: BoardEditor, in ctx: CGContext) {
        let rect = CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height)
        let toPixels = ctx.userSpaceToDeviceSpaceTransform
        guard let file = editor.file.board.files[image.fileId],
              let picture = pictures.image(file, longestSide: max(rect.width, rect.height) * hypot(toPixels.a, toPixels.b)) else {
            ctx.setFillColor(NSColor.systemGray.withAlphaComponent(0.25).cgColor)
            ctx.fill(rect)
            return
        }
        // Core Graphics draws pictures upwards.
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(picture, in: rect)
    }

    private func draw(_ frame: FrameElement, zoom: Double, in ctx: CGContext) {
        let rect = CGRect(x: -frame.width / 2, y: -frame.height / 2, width: frame.width, height: frame.height)
        let color = color(frame.strokeColor) ?? NSColor.secondaryLabelColor.cgColor
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1 / zoom)
        ctx.stroke(rect)
        guard let name = frame.name, !name.isEmpty else { return }
        NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 11 / zoom),
            .foregroundColor: NSColor(cgColor: color) ?? .secondaryLabelColor,
        ]).draw(at: CGPoint(x: rect.minX, y: rect.minY - 16 / zoom))
    }

    // MARK: - Selection

    private func drawSelection(_ editor: BoardEditor, _ camera: Camera2D, in ctx: CGContext) {
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.miter)
        if let marquee = editor.marqueeRect {
            let corner = camera.worldToScreen(x: marquee.minX, y: marquee.minY)
            let rect = CGRect(x: corner.x, y: corner.y, width: marquee.width * camera.zoom, height: marquee.height * camera.zoom)
            ctx.setFillColor(Self.accent.withAlphaComponent(0.14).cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(Self.accent.cgColor)
            ctx.stroke(rect, width: 1)
        }
        guard let frame = editor.selectionFrame else { return }
        // On white the pale blue needs a darker partner to be seen.
        let line = increasesContrast ? NSColor.black : isDark ? Self.accent : NSColor(srgbRed: 0.18, green: 0.40, blue: 0.80, alpha: 1)
        func place(_ point: Point2D) -> CGPoint {
            let place = camera.worldToScreen(point)
            return CGPoint(x: place.x, y: place.y)
        }
        let box = frame.box
        let corners = [Point2D(x: box.minX, y: box.minY), Point2D(x: box.maxX, y: box.minY),
                       Point2D(x: box.maxX, y: box.maxY), Point2D(x: box.minX, y: box.maxY)].map { place(frame.seen($0)) }
        let outline = CGMutablePath()
        outline.addLines(between: corners)
        outline.closeSubpath()
        ctx.saveGState()
        if increasesContrast {
            ctx.setStrokeColor(.white)
            ctx.setLineWidth(5)
            ctx.addPath(outline)
            ctx.strokePath()
        }
        ctx.setStrokeColor(line.cgColor)
        ctx.setLineWidth(increasesContrast ? 2.5 : 1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.addPath(outline)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setFillColor(.white)
        let turning = place(frame.rotationHandle(zoom: camera.zoom))
        for (point, side) in frame.handles(zoom: camera.zoom).values.map({ (place($0), 9.0) }) {
            let handle = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
            ctx.fill(handle)
            ctx.stroke(handle)
        }
        let knob = CGRect(x: turning.x - 6, y: turning.y - 6, width: 12, height: 12)
        ctx.fillEllipse(in: knob)
        ctx.strokeEllipse(in: knob)
        ctx.restoreGState()
    }
}
