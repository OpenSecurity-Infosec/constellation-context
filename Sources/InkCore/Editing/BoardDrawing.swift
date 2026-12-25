import Foundation
import RoughSwift

/// One drawn line or closed outline, in the shape's own coordinates
/// (origin at the shape's top-left corner, before the shape's rotation).
public struct DrawnPath: Equatable, Sendable {
    public var points: [Point2D]
    public var closed: Bool

    public init(points: [Point2D], closed: Bool = false) {
        self.points = points
        self.closed = closed
    }
}

/// Everything needed to draw one shape in the hand-drawn style: outline
/// strokes, solid fill polygons and fill strokes (hatching). The caller
/// colours them from the shape (stroke colour for outlines and freehand,
/// background colour for fills) and applies the shape's rotation.
public struct DrawnShape: Equatable, Sendable {
    public var strokePaths: [DrawnPath] = []
    public var fillPolygons: [[Point2D]] = []
    public var fillPaths: [DrawnPath] = []
    /// Line weight for the fill strokes, in board units.
    public var fillWeight: Double = 1

    public init() {}
}

/// Turns shapes into hand-drawn paths. Pure logic over `RoughSwift` and
/// `PerfectFreehand`, so any renderer (the Mac view now, others later)
/// draws the same lines.
public enum BoardDrawing {

    public static func drawnShape(for element: CanvasElement) -> DrawnShape {
        switch element {
        case .shape(let shape):
            return drawn(shape: shape)
        case .arrow(let arrow):
            return drawn(arrow: arrow)
        case .stroke(let stroke):
            return drawn(stroke: stroke)
        case .text, .frame, .image, .unknown:
            return DrawnShape()
        }
    }

    private static func roughOptions(
        seed: UInt32,
        roughness: Int,
        strokeWidth: Double,
        strokeStyle: StrokeStyle,
        fillStyle: ShapeFillStyle,
        fillColor: String
    ) -> RoughOptions {
        var options = RoughOptions(
            seed: seed,
            roughness: Double(max(roughness, 0)),
            strokeWidth: max(strokeWidth, 0.1),
            strokeStyle: roughStrokeStyle(strokeStyle),
            fillStyle: roughFillStyle(fillStyle),
            disableMultiStroke: false
        )
        _ = fillColor
        return options
    }

    private static func roughStrokeStyle(_ style: StrokeStyle) -> RoughStrokeStyle {
        switch style {
        case .solid: return .solid
        case .dashed: return .dashed
        case .dotted: return .dotted
        }
    }

    private static func roughFillStyle(_ style: ShapeFillStyle) -> RoughFillStyle {
        switch style {
        case .hachure: return .hachure
        case .crossHatch: return .crossHatch
        case .solid: return .solid
        case .zigzag: return .zigzag
        }
    }

    private static func convert(_ ops: RoughOpSet, into result: inout DrawnShape) {
        result.strokePaths = ops.strokePaths.map {
            DrawnPath(points: $0.points.map { Point2D(x: $0.x, y: $0.y) }, closed: $0.closed)
        }
        result.fillPolygons = ops.fillPolygons.map { polygon in
            polygon.map { Point2D(x: $0.x, y: $0.y) }
        }
        result.fillPaths = ops.fillStrokes.map {
            DrawnPath(points: $0.points.map { Point2D(x: $0.x, y: $0.y) }, closed: $0.closed)
        }
        result.fillWeight = ops.fillWeight
    }

    private static func drawn(shape: ShapeElement) -> DrawnShape {
        var result = DrawnShape()
        let options = roughOptions(
            seed: shape.seed, roughness: shape.roughness, strokeWidth: shape.strokeWidth,
            strokeStyle: shape.strokeStyle, fillStyle: shape.fillStyle,
            fillColor: shape.backgroundColor
        )
        let width = abs(shape.width)
        let height = abs(shape.height)
        let ops: RoughOpSet
        switch shape.shapeKind {
        case .rectangle:
            ops = RoughGenerator.rectangle(x: 0, y: 0, width: width, height: height,
                                           cornerRadius: shape.effectiveCornerRadius, options: options)
        case .diamond:
            ops = RoughGenerator.diamond(x: 0, y: 0, width: width, height: height, options: options)
        case .ellipse:
            ops = RoughGenerator.ellipse(x: 0, y: 0, width: width, height: height, options: options)
        case .triangle:
            ops = RoughGenerator.triangle(x: 0, y: 0, width: width, height: height, options: options)
        case .line:
            let points = ElementGeometry.localLinePoints(for: shape).map { RoughPoint(x: $0.x, y: $0.y) }
            ops = RoughGenerator.linearPath(points, closed: false, options: options)
        }
        convert(ops, into: &result)
        return result
    }

    private static func drawn(arrow: ArrowElement) -> DrawnShape {
        var result = DrawnShape()
        let options = roughOptions(
            seed: arrow.seed, roughness: arrow.roughness, strokeWidth: arrow.strokeWidth,
            strokeStyle: arrow.strokeStyle, fillStyle: .solid, fillColor: arrow.strokeColor
        )
        let localPoints = arrow.points.count >= 2
            ? arrow.points
            : [Point2D(x: 0, y: 0), Point2D(x: arrow.width, y: arrow.height)]
        let ops = RoughGenerator.linearPath(
            localPoints.map { RoughPoint(x: $0.x, y: $0.y) }, closed: false, options: options)
        convert(ops, into: &result)
        result.fillPolygons = []
        result.fillPaths = []

        // Arrowheads, in the same local coordinates.
        if arrow.arrowheadStartStyle != .none, let second = localPoints.dropFirst().first {
            let tangent = (localPoints[0] - second).normalized
            let head = ArrowheadGeometry.build(style: arrow.arrowheadStartStyle, tip: localPoints[0],
                                               tangent: tangent, strokeWidth: arrow.strokeWidth)
            result.strokePaths += head.strokes.map { DrawnPath(points: $0, closed: false) }
            result.fillPolygons += head.fills
        }
        if arrow.arrowheadEndStyle != .none, let previous = localPoints.dropLast().last {
            let tangent = (localPoints[localPoints.count - 1] - previous).normalized
            let head = ArrowheadGeometry.build(style: arrow.arrowheadEndStyle, tip: localPoints[localPoints.count - 1],
                                               tangent: tangent, strokeWidth: arrow.strokeWidth)
            result.strokePaths += head.strokes.map { DrawnPath(points: $0, closed: false) }
            result.fillPolygons += head.fills
        }
        return result
    }

    private static func drawn(stroke: StrokeElement) -> DrawnShape {
        var result = DrawnShape()
        let world = stroke.worldPoints
        guard !world.isEmpty else { return result }
        if world.count == 1, let single = world.first {
            let radius = max(stroke.strokeWidth / 2, 0.5)
            let local = Point2D(x: single.x - stroke.x, y: single.y - stroke.y)
            result.fillPolygons = [(0..<16).map { index in
                let angle = Double(index) / 16 * 2 * Double.pi
                return Point2D(x: local.x + cos(angle) * radius, y: local.y + sin(angle) * radius)
            }]
            return result
        }
        let outline = PerfectFreehand.outline(for: stroke.penStyle, points: world, width: stroke.strokeWidth)
        let element = CanvasElement.stroke(stroke)
        let local = outline.map { ElementGeometry.worldToLocal($0, element: element) }
        if local.count >= 3 {
            result.fillPolygons = [local]
        } else if local.count == 2 {
            result.strokePaths = [DrawnPath(points: local, closed: false)]
        }
        return result
    }
}

/// Names for VoiceOver, from the words on the board. Pure, so the view and
/// the tests agree on them.
public enum BoardAccessibility {

    public static func name(for element: CanvasElement, in elements: [CanvasElement]) -> String {
        switch element {
        case .text(let text):
            let words = firstLine(text.text)
            return words.isEmpty ? "Text" : words
        case .shape(let shape):
            let kindName = shapeKindName(shape.shapeKind)
            if let label = boundLabel(of: element.id, in: elements) {
                return "\(kindName), \(label)"
            }
            return kindName
        case .arrow(let arrow):
            let start = arrow.startBinding.flatMap { label(of: $0.elementId, in: elements) }
            let end = arrow.endBinding.flatMap { label(of: $0.elementId, in: elements) }
            switch (start, end) {
            case let (start?, end?): return "Arrow from \(start) to \(end)"
            case let (start?, nil): return "Arrow from \(start)"
            case let (nil, end?): return "Arrow to \(end)"
            case (nil, nil): return "Arrow"
            }
            _ = arrow
        case .stroke:
            return "Drawing"
        case .image:
            return "Image"
        case .frame(let frame):
            let words = firstLine(frame.name ?? "")
            return words.isEmpty ? "Frame" : "Frame, \(words)"
        case .unknown:
            return "Shape"
        }
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.components(separatedBy: "\n").first ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 40 { return trimmed }
        return String(trimmed.prefix(40)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func boundLabel(of id: String, in elements: [CanvasElement]) -> String? {
        for element in elements {
            if case .text(let text) = element, text.containerId == id, !text.isDeleted {
                let words = firstLine(text.text)
                return words.isEmpty ? nil : words
            }
        }
        return nil
    }

    private static func label(of id: String, in elements: [CanvasElement]) -> String? {
        guard let target = elements.first(where: { $0.id == id }), !target.isDeleted else { return nil }
        if case .text(let text) = target {
            let words = firstLine(text.text)
            return words.isEmpty ? nil : words
        }
        if let label = boundLabel(of: id, in: elements) { return label }
        switch target {
        case .shape(let shape): return shapeKindName(shape.shapeKind)
        case .image: return "Image"
        case .frame(let frame):
            let words = firstLine(frame.name ?? "")
            return words.isEmpty ? "Frame" : words
        default: return nil
        }
    }

    private static func shapeKindName(_ kind: ShapeKind) -> String {
        switch kind {
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .diamond: return "Diamond"
        case .triangle: return "Triangle"
        case .line: return "Line"
        }
    }
}
