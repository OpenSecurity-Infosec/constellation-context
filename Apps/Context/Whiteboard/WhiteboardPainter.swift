import AppKit
import ContextDomain
import InkCore

/// Draws a board with Core Graphics. The hand-drawn paths of each shape are
/// kept and made again only when its outline changes, so panning and dragging
/// replay them. The file keeps Excalidraw's own colours and is never changed
/// by drawing. On screen the ink, blue, purple, pink, green, orange and yellow
/// lines take the colours of the theme in use; every other colour comes from the
/// file, through Excalidraw's dark-mode filter in a dark window.
@MainActor
final class WhiteboardPainter {
    /// The theme the board is drawn in, and whether it is its dark form.
    var theme = ColorTheme.navy { didSet { if theme != oldValue { colors = [:]; inks = [:] } } }

    /// Takes the theme in use and the window's appearance.
    func follow(_ appearance: NSAppearance) {
        theme = ContextTheme.current
        isDark = theme == .navy || appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func token(_ token: ThemeToken) -> NSColor { ContextTheme.resolved(token, in: theme, dark: isDark) }
    var accent: NSColor { token(.accent) }

    let pictures = WhiteboardPictureCache()
    private let panning = WhiteboardPanning()
    var isDark = false { didSet { if isDark != oldValue { colors = [:]; inks = [:] } } }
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
    private var inks: [String: CGColor?] = [:]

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

    /// The colour of a line or of words: one of the theme's own when the file's
    /// colour is Excalidraw's ink or one of its bright colours, else as `color`.
    /// Words use the text colour where lines use the softer one, and a grey is
    /// the quiet text colour.
    func ink(_ hex: String, words: Bool = false) -> CGColor? {
        let key = (words ? "w" : "l") + hex
        if let known = inks[key] { return known }
        let made = themed(hex, words: words).map(\.cgColor) ?? color(hex)
        inks[key] = made
        return made
    }

    private func themed(_ hex: String, words: Bool) -> NSColor? {
        guard let rgba = ColorMath.parseHex(hex), rgba.a > 0 else { return nil }
        let high = max(rgba.r, rgba.g, rgba.b), low = min(rgba.r, rgba.g, rgba.b), spread = high - low
        if spread < 0.12 {
            if high < 0.35 { return token(words ? .text : .textSoft) }
            return words && high < 0.8 ? token(.secondary) : nil
        }
        guard spread / high > 0.4, high > 0.3 else { return nil }
        var hue: Double
        switch high {
        case rgba.r: hue = (rgba.g - rgba.b) / spread
        case rgba.g: hue = 2 + (rgba.b - rgba.r) / spread
        default: hue = 4 + (rgba.r - rgba.g) / spread
        }
        hue = (hue * 60).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        switch hue {
        case ..<15, 330...: return token(.bad)
        case ..<30: return token(.live)
        case ..<70: return token(.warn)
        case ..<170: return token(.good)
        case ..<250: return token(.accent)
        default: return token(.strategy)
        }
    }

    /// The board's own paper. A file left on white takes the theme's page.
    func paper(for board: BoardDocument) -> CGColor {
        let hex = board.appState["viewBackgroundColor"]?.stringValue ?? "#ffffff"
        if hex.lowercased() == "#ffffff" { return token(.window).cgColor }
        return color(hex) ?? token(.window).cgColor
    }

    /// Excalidraw's fonts are not on the Mac and no font file is added, so this
    /// is the nearest one there is: Noteworthy is the hand-written face on every
    /// Mac whose letters are as wide as the board's. The file keeps its own font
    /// number.
    func font(for text: TextElement, scale: Double) -> NSFont {
        let size = max(text.fontSize * scale, 1)
        switch (text.excalidrawFontFamily, text.fontFamily) {
        case (3, _), (8, _), (nil, .code): return .monospacedSystemFont(ofSize: size, weight: .regular)
        case (2, _), (6, _), (7, _), (nil, .normal): return .systemFont(ofSize: size)
        default: return NSFont(name: "Noteworthy-Light", size: size) ?? NSFont(name: "Bradley Hand", size: size) ?? .systemFont(ofSize: size)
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
            size: size, scale: scale, isDark: isDark, theme: theme)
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
        if let color = ink(element.strokeColor) {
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
            .foregroundColor: ink(text.strokeColor, words: true).flatMap(NSColor.init(cgColor:)) ?? token(.text),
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
            ctx.setFillColor(token(.faint).withAlphaComponent(0.4).cgColor)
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
        let color = ink(frame.strokeColor) ?? token(.secondary).cgColor
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1 / zoom)
        ctx.stroke(rect)
        guard let name = frame.name, !name.isEmpty else { return }
        NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 11 / zoom),
            .foregroundColor: NSColor(cgColor: color) ?? token(.secondary),
        ]).draw(at: CGPoint(x: rect.minX, y: rect.minY - 16 / zoom))
    }

    // MARK: - A picture of a part

    /// A PNG of `rect` of the board without the selection, at the zoom that
    /// fits `longestSide` pixels, and not above 2.
    func picture(of editor: BoardEditor, in rect: Rect2D, longestSide: Int) -> Data? {
        guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite, longestSide > 0 else { return nil }
        let zoom = min(Double(longestSide) / max(rect.width, rect.height), 2)
        let (width, height) = (max(Int((rect.width * zoom).rounded(.up)), 1), max(Int((rect.height * zoom).rounded(.up)), 1))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: Double(height))
        ctx.scaleBy(x: 1, y: -1)
        let camera = Camera2D(offset: Point2D(x: -rect.minX * zoom, y: -rect.minY * zoom), zoom: zoom)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        drawShapes(editor, camera, in: ctx, CGRect(x: 0, y: 0, width: Double(width), height: Double(height)))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    // MARK: - Selection

    private func drawSelection(_ editor: BoardEditor, _ camera: Camera2D, in ctx: CGContext) {
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.miter)
        if let marquee = editor.marqueeRect {
            let corner = camera.worldToScreen(x: marquee.minX, y: marquee.minY)
            let rect = CGRect(x: corner.x, y: corner.y, width: marquee.width * camera.zoom, height: marquee.height * camera.zoom)
            ctx.setFillColor(accent.withAlphaComponent(0.14).cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(accent.cgColor)
            ctx.stroke(rect, width: 1)
        }
        guard let frame = editor.selectionFrame else { return }
        let line = increasesContrast ? token(.text) : accent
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
            ctx.setStrokeColor(token(.window).cgColor)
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
        ctx.setFillColor(token(.window).cgColor)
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
