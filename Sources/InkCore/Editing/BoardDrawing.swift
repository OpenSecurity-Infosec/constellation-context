import Foundation
import RoughSwift

/// One drawn line or closed outline, in the shape's own coordinates
/// (from the corner of its box, before the shape is turned).
public struct DrawnPath: Equatable, Sendable {
    public var points: [Point2D]
    public var closed: Bool

    public init(points: [Point2D], closed: Bool = false) {
        self.points = points
        self.closed = closed
    }
}

/// Everything needed to draw one shape in the hand-drawn style. The caller
/// colours it and turns it about the middle of `size`.
public struct DrawnShape: Equatable, Sendable {
    /// In the stroke colour, with the shape's line width.
    public var strokePaths: [DrawnPath] = []
    /// Filled with the stroke colour: freehand ink and arrowheads.
    public var inkPolygons: [[Point2D]] = []
    /// In the background colour.
    public var fillPolygons: [[Point2D]] = []
    public var fillPaths: [DrawnPath] = []
    /// Line width for `fillPaths`, in board units.
    public var fillWeight: Double = 1
    public var size = Point2D.zero

    public init() {}
}

/// Turns shapes into hand-drawn paths. Pure logic over `RoughSwift` and
/// `PerfectFreehand`, so any renderer draws the same lines.
public enum BoardDrawing {
    public static func drawnShape(for element: CanvasElement) -> DrawnShape {
        let element = BoardGeometry.cornered(element)
        var drawn = switch element {
        case .shape(let shape) where shape.shapeKind == .line: self.drawn(line: shape)
        case .shape(let shape): self.drawn(shape: shape)
        case .arrow(let arrow): self.drawn(arrow: arrow)
        case .stroke(let stroke): self.drawn(stroke: stroke)
        case .text, .frame, .image, .unknown: DrawnShape()
        }
        drawn.size = Point2D(x: element.width, y: element.height)
        return drawn
    }

    private static func options(for element: CanvasElement, strokeStyle: StrokeStyle, fillStyle: ShapeFillStyle = .solid) -> RoughOptions {
        RoughOptions(
            seed: element.seed, roughness: Double(max(element.roughness, 0)), strokeWidth: max(element.strokeWidth, 0.1),
            strokeStyle: RoughStrokeStyle(rawValue: strokeStyle.rawValue) ?? .solid,
            fillStyle: RoughFillStyle(rawValue: fillStyle.rawValue) ?? .solid)
    }

    private static func points(_ points: [RoughPoint]) -> [Point2D] { points.map { Point2D(x: $0.x, y: $0.y) } }
    private static func rough(_ points: [Point2D]) -> [RoughPoint] { points.map { RoughPoint(x: $0.x, y: $0.y) } }
    private static func paths(_ paths: [RoughPath]) -> [DrawnPath] { paths.map { DrawnPath(points: points($0.points), closed: $0.closed) } }

    private static func fill(from ops: RoughOpSet, into result: inout DrawnShape) {
        result.fillPolygons = ops.fillPolygons.map(points)
        result.fillPaths = paths(ops.fillStrokes)
        result.fillWeight = ops.fillWeight
    }

    private static func drawn(shape: ShapeElement) -> DrawnShape {
        let options = options(for: .shape(shape), strokeStyle: shape.strokeStyle, fillStyle: shape.fillStyle)
        let (width, height) = (shape.width, shape.height)
        let ops = switch shape.shapeKind {
        case .diamond: RoughGenerator.diamond(x: 0, y: 0, width: width, height: height, options: options)
        case .ellipse: RoughGenerator.ellipse(x: 0, y: 0, width: width, height: height, options: options)
        case .triangle: RoughGenerator.triangle(x: 0, y: 0, width: width, height: height, options: options)
        case .rectangle, .line:
            RoughGenerator.rectangle(x: 0, y: 0, width: width, height: height,
                                     cornerRadius: shape.effectiveCornerRadius, options: options)
        }
        var result = DrawnShape()
        result.strokePaths = paths(ops.strokePaths)
        fill(from: ops, into: &result)
        return result
    }

    /// A line through points: straight parts, or a curve when the shape has
    /// roundness. It is never closed by the drawing.
    private static func trace(_ points: [Point2D], isCurved: Bool, _ options: RoughOptions) -> RoughOpSet {
        isCurved && points.count > 2
            ? RoughGenerator.curve(rough(points), options: options)
            : RoughGenerator.linearPath(rough(points), closed: false, options: options)
    }

    private static func isLoop(_ points: [Point2D]) -> Bool {
        guard points.count > 3, let first = points.first, let last = points.last else { return false }
        return first.distance(to: last) <= 8
    }

    private static func isFilled(_ color: String) -> Bool { color != "transparent" && !color.isEmpty }

    /// The background colour is unused on arrows and open paths.
    static func canFill(_ element: CanvasElement) -> Bool {
        switch element {
        case .shape(let shape): return shape.shapeKind != .line || isLoop(ElementGeometry.localLinePoints(for: shape))
        case .stroke(let stroke): return isLoop(stroke.points.map(\.point))
        default: return false
        }
    }

    /// Keep the renderer's curves and arrowheads, ignoring small hand-drawn
    /// variations and the gaps between dashes. All points below are world points.
    struct PresentedPath {
        let paths: [[Point2D]]
        let ink: [[Point2D]]
        let bounds: Rect2D

        init(_ element: CanvasElement) {
            var clean = BoardGeometry.cornered(element)
            clean.roughness = 0
            clean.strokeStyle = .solid
            clean.backgroundColor = "transparent"
            let drawn = BoardDrawing.drawnShape(for: clean)
            func world(_ points: [Point2D]) -> [Point2D] {
                points.map { ElementGeometry.localToWorld($0, element: clean) }
            }
            let lines = drawn.strokePaths.map { world($0.points) }
            let areas = drawn.inkPolygons.map(world)
            paths = lines
            ink = areas
            bounds = (lines + areas).reduce(BoardGeometry.bounds(of: element)) { $0.union(.bounding($1)) }
        }
    }

    private static func drawn(line: ShapeElement) -> DrawnShape {
        var result = DrawnShape()
        let options = options(for: .shape(line), strokeStyle: line.strokeStyle, fillStyle: line.fillStyle)
        let points = ElementGeometry.localLinePoints(for: line)
        if isLoop(points), isFilled(line.backgroundColor) {
            // Excalidraw fills a line that ends where it began.
            var clean = options
            clean.roughness = 0
            let edge = trace(points, isCurved: line.roundness != nil, clean).strokePaths.first?.points ?? rough(points)
            fill(from: RoughGenerator.linearPath(edge, closed: true, options: options), into: &result)
            if result.fillPolygons.isEmpty && result.fillPaths.isEmpty { result.fillPolygons = [self.points(edge)] }
        }
        result.strokePaths = paths(trace(points, isCurved: line.roundness != nil, options).strokePaths)
        return result
    }

    private static func drawn(arrow: ArrowElement) -> DrawnShape {
        var result = DrawnShape()
        let points = BoardGeometry.points(of: .arrow(arrow)) ?? []
        let options = options(for: .arrow(arrow), strokeStyle: arrow.strokeStyle)
        result.strokePaths = paths(trace(points, isCurved: arrow.roundness != nil && !arrow.elbowed, options).strokePaths)
        func head(_ style: ArrowheadStyle, at tip: Point2D?, from other: Point2D?) {
            guard style != .none, let tip, let other else { return }
            let head = ArrowheadGeometry.build(style: style, tip: tip, tangent: (tip - other).normalized, strokeWidth: arrow.strokeWidth)
            result.strokePaths += head.strokes.map { DrawnPath(points: $0) }
            result.inkPolygons += head.fills
        }
        head(arrow.arrowheadStartStyle, at: points.first, from: points.dropFirst().first)
        head(arrow.arrowheadEndStyle, at: points.last, from: points.dropLast().last)
        return result
    }

    private static func drawn(stroke: StrokeElement) -> DrawnShape {
        var result = DrawnShape()
        if isFilled(stroke.backgroundColor), isLoop(stroke.points.map(\.point)) {
            result.fillPolygons = [stroke.points.map(\.point)]
        }
        guard stroke.penStyle == .ballpoint else {
            result.inkPolygons = [PerfectFreehand.outline(for: stroke.penStyle, points: stroke.points, width: stroke.strokeWidth)]
            return result
        }
        // The same numbers as Excalidraw's `getFreeDrawSvgPath`.
        let options = FreehandOptions(
            size: stroke.strokeWidth * 4.25, thinning: 0.6, smoothing: 0.5, streamline: 0.5, easing: .easeOutSine,
            simulatePressure: stroke.extraFields["simulatePressure"]?.boolValue ?? false, last: true)
        result.inkPolygons = [PerfectFreehand.getStroke(stroke.points, options: options)]
        return result
    }
}

extension CanvasElement {
    /// The upright box round the shape, before it is turned about its middle.
    /// Not always at `x`, `y`: a line can go left or up from there.
    public var box: Rect2D { BoardGeometry.box(of: self) }
}
