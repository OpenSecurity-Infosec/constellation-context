import AppKit
import ContextAI
import ContextDomain
import Foundation
import InkCore

/// A circled part of a board, made ready for a model: what it shows as a
/// picture with the secrets painted over, and its shapes as data with the
/// same secrets blacked out. Made on the main thread, once, when the circle is
/// closed; the question comes later.
struct AskRegion {
    /// The part of the board the picture shows, the circle's box.
    var rect: Rect2D
    var picture: RegionPicture?
    var shapes: [AskShape]
    /// What the model is told: each text and each arrow is one.
    var inCircle: Int
    /// What the person is told, counted as they would (`BoardThings`).
    var things: Int
    /// Notes to the model about what it did not get.
    var notes: [String]
    /// What the person is told: pictures left out, passwords covered. Nil for none.
    var told: String?
    /// How many shapes' words were blacked out.
    var covered: Int
    /// Pictures on the board inside the part that were painted over.
    var leftOut: Int
    /// All words of the part, nothing blacked out, as `secretShapes` reads them.
    /// Nil when no word is a secret.
    var unsent: String?

    static let longestSide = 1_568
    static let leftOutNote = "Pictures on the board were painted over, because Context can't check them for passwords yet."

    /// Which shapes' words hold a password or key. The words of all the shapes
    /// are looked at as one text, in the order the board keeps them, because a
    /// label and its password can be two shapes. A shape that a secret touches
    /// is named whole.
    static func secretShapes(_ shapes: [(id: String, text: String)]) -> Set<String> {
        var joined = ""
        var spans: [(id: String, range: Range<Int>)] = []
        var at = 0
        for shape in shapes {
            let size = shape.text.utf8.count
            spans.append((shape.id, at..<(at + size)))
            joined += shape.text + "\n"
            at += size + 1
        }
        let found = BlackOut.cover(joined)
        var ids: Set<String> = []
        for spot in found.spots {
            for span in spans where span.range.lowerBound < spot.source.upperBound && spot.source.lowerBound < span.range.upperBound {
                ids.insert(span.id)
            }
        }
        // A single shape may hold a label that names its own value.
        for shape in shapes where BlackOut.cover(shape.text).count > 0 { ids.insert(shape.id) }
        return ids
    }

    /// The words of a shape, if it has any: its own, or its label's.
    private static func words(of element: CanvasElement) -> String? {
        switch element {
        case .text(let text): return text.text
        case .frame(let frame): return frame.name
        default: return nil
        }
    }

    private static func kind(of element: CanvasElement) -> String {
        if case .shape(let shape) = element { return shape.shapeKind.rawValue }
        return element.kind.rawValue
    }

    /// The box to paint over for words that are secret. The box a file gives a
    /// text can be narrower than the words as they are drawn (another program
    /// wrote it, or a font changed), so it is made as wide as the longest line
    /// could be, on the side the words grow to.
    static func coverBox(_ element: CanvasElement, frame: LassoBox) -> LassoBox {
        guard case .text(let text) = element else { return frame }
        let lines = text.text.components(separatedBy: "\n")
        let longest = Double(lines.map(\.count).max() ?? 0)
        let width = max(frame.width, longest * text.fontSize * 0.65)
        let height = max(frame.height, Double(lines.count) * text.fontSize * 1.4)
        switch text.textAlign {
        case .center: return LassoBox(minX: frame.midX - width / 2, minY: frame.minY, maxX: frame.midX + width / 2, maxY: frame.minY + height)
        case .right: return LassoBox(minX: frame.maxX - width, minY: frame.minY, maxX: frame.maxX, maxY: frame.minY + height)
        default: return LassoBox(minX: frame.minX, minY: frame.minY, maxX: frame.minX + width, maxY: frame.minY + height)
        }
    }

    @MainActor
    static func box(of element: CanvasElement, in editor: BoardEditor) -> LassoBox {
        let bounds = editor.bounds(of: element.id) ?? Rect2D(x: element.x, y: element.y, width: element.width, height: element.height)
        return LassoBox(minX: bounds.minX, minY: bounds.minY, maxX: bounds.maxX, maxY: bounds.maxY)
    }

    /// Reads the part of the board. Everything that can hold words goes
    /// through the one black-out; a picture on the board is painted over; if
    /// the picture can't be painted, none goes.
    @MainActor
    static func make(lasso: Lasso, in view: WhiteboardView) -> AskRegion {
        let rect = Rect2D(x: lasso.box.minX, y: lasso.box.minY, width: lasso.box.width, height: lasso.box.height)
        let part = view.region(rect, longestSide: longestSide)
        let editor = view.editor
        func box(_ element: CanvasElement) -> LassoBox { Self.box(of: element, in: editor) }
        let elements = part.shapes.filter { !$0.isDeleted }
        let all = elements.compactMap { element in words(of: element).map { (id: element.id, text: $0) } }, secret = secretShapes(all)
        let inside = elements.filter { lasso.touches(box($0)) }
        // Only what the loop holds goes as data. The rest of the board is
        // neither in the picture (it is blanked) nor in the words.
        var shapes: [AskShape] = []
        for element in inside {
            let frame = box(element)
            let text = words(of: element).map { secret.contains(element.id) ? BlackOut.mark : $0 }
            shapes.append(AskShape(
                id: element.id, kind: kind(of: element), text: text, x: Int(frame.minX.rounded()), y: Int(frame.minY.rounded()),
                width: Int(frame.width.rounded()), height: Int(frame.height.rounded())))
        }
        // What is painted over on the picture.
        var black: [LassoBox] = []
        var leftOut = 0
        for element in elements {
            if secret.contains(element.id) { black.append(coverBox(element, frame: box(element))) }
            if case .image = element {
                black.append(box(element))
                leftOut += 1
            }
        }
        var notes: [String] = []
        var told: [String] = []
        if let line = BlackOut.line(secret.count) { told.append(line) }
        if leftOut > 0 {
            notes.append(leftOutNote)
            told.append(leftOut == 1 ? "1 picture on the board was left out: Context can't check it for passwords yet." : "\(leftOut) pictures on the board were left out: Context can't check them for passwords yet.")
        }
        var picture: RegionPicture?
        if let data = part.picture, let painted = paint(data, part: LassoBox(minX: rect.minX, minY: rect.minY, maxX: rect.maxX, maxY: rect.maxY), lasso: lasso, black: black, outside: view.painter.token(.deep)) {
            picture = painted
        } else if part.picture != nil {
            // It could not be made safe, so none goes.
            notes.append("There is no picture, only the shapes.")
            told.append("The picture could not be made, so only the shapes go along.")
        }
        return AskRegion(
            rect: rect, picture: picture, shapes: shapes, inCircle: inside.count,
            things: BoardThings.count(inside, in: lasso, box: box, path: { editor.path(of: $0.id) }), notes: notes,
            told: told.isEmpty ? nil : told.joined(separator: " "), covered: secret.count, leftOut: leftOut,
            unsent: secret.isEmpty ? nil : all.map(\.text).joined(separator: "\n"))
    }

    /// Paints over the boxes and, outside the circle, the page's own color as
    /// it is in the appearance the page is seen in: a token alone would take
    /// that of whatever is being drawn.
    /// Nil when the picture can't be read or drawn: never the picture as it was.
    static func paint(_ png: Data, part: LassoBox, lasso: Lasso, black: [LassoBox], outside page: NSColor) -> RegionPicture? {
        guard let source = NSBitmapImageRep(data: png)?.cgImage, source.width > 0, source.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let (width, height) = (source.width, source.height)
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        // From here the origin is the top left, as on the board.
        ctx.translateBy(x: 0, y: Double(height))
        ctx.scaleBy(x: 1, y: -1)
        let sx = Double(width) / part.width, sy = Double(height) / part.height
        guard sx.isFinite, sy.isFinite, sx > 0, sy > 0 else { return nil }
        // Outside the circle: the page's color.
        let outside = CGMutablePath()
        outside.addRect(CGRect(x: 0, y: 0, width: width, height: height))
        outside.addLines(between: lasso.points.map { CGPoint(x: ($0.x - part.minX) * sx, y: ($0.y - part.minY) * sy) })
        outside.closeSubpath()
        ctx.setFillColor(page.usingColorSpace(.sRGB)?.cgColor ?? CGColor(gray: 0.1, alpha: 1))
        ctx.addPath(outside)
        ctx.fillPath(using: .evenOdd)
        // Secrets and pictures: solid black.
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for item in black {
            guard let pixels = PictureCover.pixels(of: item, in: part, pixelWidth: width, pixelHeight: height) else { continue }
            ctx.fill(CGRect(x: pixels.x, y: pixels.y, width: pixels.width, height: pixels.height))
        }
        guard let image = ctx.makeImage(), let out = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        return RegionPicture(data: out, mime: "image/png", width: width, height: height)
    }
}
