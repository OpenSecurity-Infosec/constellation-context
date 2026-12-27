import Foundation

/// Where shapes are. Excalidraw stores a line's, an arrow's and a freehand
/// line's points from its first point, so a point can be left of or above the
/// shape's `x` and `y`. The upstream geometry counts from the corner instead,
/// so it is only asked about shapes that went through `cornered`.
enum BoardGeometry {
    /// The shape's points from `x`, `y`, for the three kinds that have them.
    static func points(of element: CanvasElement) -> [Point2D]? {
        switch element {
        case .stroke(let stroke): return stroke.points.map(\.point)
        case .arrow(let arrow): return arrow.points.count >= 2 ? arrow.points : [.zero, Point2D(x: arrow.width, y: arrow.height)]
        case .shape(let shape) where shape.shapeKind == .line: return ElementGeometry.localLinePoints(for: shape)
        default: return nil
        }
    }

    private static func setPoints(_ points: [Point2D], origin: Point2D, size: Rect2D, on element: inout CanvasElement) {
        element.x = origin.x
        element.y = origin.y
        element.width = size.width
        element.height = size.height
        switch element {
        case .stroke(var stroke):
            for index in stroke.points.indices where index < points.count { stroke.points[index].point = points[index] }
            element = .stroke(stroke)
        case .arrow(var arrow):
            arrow.points = points
            element = .arrow(arrow)
        case .shape(var shape):
            shape.points = points
            element = .shape(shape)
        default: break
        }
    }

    /// The same shape with `x`, `y` at the corner of its points.
    static func cornered(_ element: CanvasElement) -> CanvasElement {
        guard let points = points(of: element) else { return element }
        let box = Rect2D.bounding(points)
        if box.minX == 0, box.minY == 0, box.width == element.width, box.height == element.height { return element }
        var result = element
        setPoints(points.map { $0 - Point2D(x: box.minX, y: box.minY) },
                  origin: Point2D(x: element.x + box.minX, y: element.y + box.minY), size: box, on: &result)
        return result
    }

    /// The box round the shape before it is turned.
    static func box(of element: CanvasElement) -> Rect2D {
        guard let points = points(of: element) else {
            return Rect2D(x: element.x, y: element.y, width: element.width, height: element.height)
        }
        return Rect2D.bounding(points).translated(by: Point2D(x: element.x, y: element.y))
    }

    static func center(of element: CanvasElement) -> Point2D { box(of: element).center }

    static func corners(of box: Rect2D, angle: Double) -> [Point2D] {
        [Point2D(x: box.minX, y: box.minY), Point2D(x: box.maxX, y: box.minY),
         Point2D(x: box.maxX, y: box.maxY), Point2D(x: box.minX, y: box.maxY)].map { turn($0, box.center, angle) }
    }

    static func turn(_ point: Point2D, _ center: Point2D, _ angle: Double) -> Point2D {
        angle == 0 ? point : point.rotated(around: center, radians: angle)
    }

    /// The upright box round the shape as it is seen.
    static func bounds(of element: CanvasElement) -> Rect2D {
        let box = box(of: element)
        if element.angle == 0 { return box }
        return .bounding(path(of: element) ?? corners(of: box, angle: element.angle))
    }

    /// Where the points of a line, an arrow or a freehand line are on the board.
    static func path(of element: CanvasElement) -> [Point2D]? {
        guard let points = points(of: element) else { return nil }
        let origin = Point2D(x: element.x, y: element.y)
        let center = center(of: element)
        return points.map { turn($0 + origin, center, element.angle) }
    }

    /// Puts the points of a line at these places on the board, keeping its
    /// angle, and stores them as Excalidraw does: counted from the first.
    static func setPath(_ path: [Point2D], on element: inout CanvasElement) {
        guard let first = path.first else { return }
        let turned = path.map { turn($0, first, -element.angle) }
        let box = Rect2D.bounding(turned)
        // The middle of the box has to stay in place when it is turned back.
        let shift = turn(box.center, first, element.angle) - box.center
        let start = (turned.first ?? first) + shift
        setPoints(turned.map { $0 + shift - start }, origin: start, size: box, on: &element)
    }

    static func distance(from point: Point2D, to element: CanvasElement) -> Double {
        ElementGeometry.distance(from: point, to: cornered(element))
    }

    /// Intersect the segment's parameter range with both axes of the viewport.
    static func nearVisibleSegment(_ point: Point2D, _ a: Point2D, _ b: Point2D, in viewport: Rect2D, reach: Double) -> Bool {
        var start = 0.0, end = 1.0
        let delta = b - a
        func clip(_ origin: Double, _ span: Double, _ low: Double, _ high: Double) -> Bool {
            if span == 0 { return low <= origin && origin <= high }
            let u = (low - origin) / span, v = (high - origin) / span
            start = max(start, min(u, v))
            end = min(end, max(u, v))
            return start <= end
        }
        guard clip(a.x, delta.x, viewport.minX, viewport.maxX), clip(a.y, delta.y, viewport.minY, viewport.maxY) else { return false }
        return ElementGeometry.distancePointToSegment(point, a + delta * start, a + delta * end) <= reach
    }

    static func isSamePlace(_ first: CanvasElement, _ second: CanvasElement) -> Bool {
        first.x == second.x && first.y == second.y && first.width == second.width && first.height == second.height
            && first.angle == second.angle && points(of: first) == points(of: second)
    }

    /// `element` with the place and size `other` has.
    static func placed(_ element: CanvasElement, like other: CanvasElement) -> CanvasElement {
        var result = element
        if let points = points(of: other) {
            if case .stroke(var stroke) = result, case .stroke(let source) = other {
                stroke.points = source.points
                result = .stroke(stroke)
            }
            setPoints(points, origin: Point2D(x: other.x, y: other.y),
                      size: Rect2D(x: 0, y: 0, width: other.width, height: other.height), on: &result)
        }
        result.x = other.x
        result.y = other.y
        result.width = other.width
        result.height = other.height
        result.angle = other.angle
        if case .text(var text) = result, case .text(let source) = other {
            text.fontSize = source.fontSize
            result = .text(text)
        }
        return result
    }
}

extension CanvasElement {
    public var asText: TextElement? { if case .text(let text) = self { text } else { nil } }
    var asArrow: ArrowElement? { if case .arrow(let arrow) = self { arrow } else { nil } }

    /// The shapes this one hangs on: a label's shape, and what an arrow's ends
    /// are bound to.
    var anchors: [String] {
        switch self {
        case .text(let text): return [text.containerId].compactMap { $0 }
        case .arrow(let arrow): return [arrow.startBinding?.elementId, arrow.endBinding?.elementId].compactMap { $0 }
        default: return []
        }
    }

    mutating func moveBy(_ delta: Point2D) {
        x += delta.x
        y += delta.y
    }
}
