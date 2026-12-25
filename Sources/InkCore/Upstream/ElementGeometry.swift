import Foundation
import RoughSwift

/// Shared vector geometry helpers for hit-testing, lasso/box selection,
/// magnetic arrow binding, SVG export and the Metal tessellator.
public enum ElementGeometry {

    // MARK: - Element transforms

    public static func center(of element: CanvasElement) -> Point2D {
        Point2D(x: element.x + element.width * 0.5, y: element.y + element.height * 0.5)
    }

    /// Converts a world point into the element's local coordinate space
    /// (origin at the element's top-left before rotation).
    public static func worldToLocal(_ world: Point2D, element: CanvasElement) -> Point2D {
        let c = center(of: element)
        let unrotated = element.angle == 0
            ? world
            : world.rotated(around: c, radians: -element.angle)
        return Point2D(
            x: unrotated.x - element.x,
            y: unrotated.y - element.y
        )
    }

    /// Converts an element-local point (origin top-left) into world coordinates.
    public static func localToWorld(_ local: Point2D, element: CanvasElement) -> Point2D {
        let world = Point2D(x: element.x + local.x, y: element.y + local.y)
        if element.angle == 0 { return world }
        return world.rotated(around: center(of: element), radians: element.angle)
    }

    /// Axis-aligned world bounding box including rotation.
    public static func worldBounds(of element: CanvasElement, includeStrokeMargin: Bool = false) -> Rect2D {
        let localRect = Rect2D(x: 0, y: 0, width: element.width, height: element.height)
        let corners = [
            Point2D(x: localRect.minX, y: localRect.minY),
            Point2D(x: localRect.maxX, y: localRect.minY),
            Point2D(x: localRect.maxX, y: localRect.maxY),
            Point2D(x: localRect.minX, y: localRect.maxY),
        ].map { localToWorld($0, element: element) }
        var bounds = Rect2D.bounding(corners)
        if case .stroke(let stroke) = element {
            bounds = bounds.union(stroke.worldBounds)
        }
        if includeStrokeMargin {
            bounds = bounds.expanded(by: max(element.strokeWidth, 2) * 0.75)
        }
        return bounds
    }

    // MARK: - Shape polygons / polylines

    /// Closed polygon in local coordinates for area shapes. Returns nil for lines.
    public static func localPolygon(for shape: ShapeElement) -> [Point2D]? {
        let width = max(abs(shape.width), 0)
        let height = max(abs(shape.height), 0)
        guard width > 1e-9, height > 1e-9 else { return nil }
        let roughShape: RoughShape
        switch shape.shapeKind {
        case .rectangle:
            roughShape = .rectangle(
                x: 0, y: 0, width: width, height: height,
                cornerRadius: shape.effectiveCornerRadius
            )
        case .diamond:
            roughShape = .diamond(x: 0, y: 0, width: width, height: height)
        case .ellipse:
            roughShape = .ellipse(x: 0, y: 0, width: width, height: height)
        case .triangle:
            roughShape = .triangle(x: 0, y: 0, width: width, height: height)
        case .line:
            return nil
        }
        let polygons = RoughGenerator.cleanPolygons(for: roughShape)
        guard let polygon = polygons.first else { return nil }
        return polygon.map { Point2D(x: $0.x, y: $0.y) }
    }

    /// Local polyline points for a line shape.
    public static func localLinePoints(for shape: ShapeElement) -> [Point2D] {
        if shape.points.count >= 2 {
            return shape.points
        }
        return [Point2D(x: 0, y: 0), Point2D(x: shape.width, y: shape.height)]
    }

    /// World-space geometry of an element as closed polygons and open polylines.
    public static func outline(of element: CanvasElement) -> (polygons: [[Point2D]], polylines: [[Point2D]]) {
        switch element {
        case .shape(let shape):
            if shape.shapeKind == .line {
                let points = localLinePoints(for: shape).map { localToWorld($0, element: element) }
                return ([], [points])
            }
            if let local = localPolygon(for: shape) {
                return ([local.map { localToWorld($0, element: element) }], [])
            }
            return ([], [])

        case .stroke(let stroke):
            let center = center(of: element)
            let pts = stroke.worldPoints.map { strokePoint -> Point2D in
                let p = strokePoint.point
                return element.angle == 0 ? p : p.rotated(around: center, radians: element.angle)
            }
            return ([], pts.count >= 2 ? [pts] : [])

        case .arrow(let arrow):
            let localPoints = arrow.points.count >= 2
                ? arrow.points
                : [Point2D(x: 0, y: 0), Point2D(x: arrow.width, y: arrow.height)]
            let world = localPoints.map { localToWorld($0, element: element) }
            var polylines: [[Point2D]] = [world]
            if let first = world.first, let second = world.dropFirst().first {
                let startStyle = arrow.arrowheadStartStyle
                if startStyle != .none {
                    let tangent = (first - second).normalized
                    let head = ArrowheadGeometry.build(
                        style: startStyle,
                        tip: first,
                        tangent: tangent,
                        strokeWidth: arrow.strokeWidth
                    )
                    polylines.append(contentsOf: head.strokes)
                }
            }
            if let last = world.last, let previous = world.dropLast().last {
                let endStyle = arrow.arrowheadEndStyle
                if endStyle != .none {
                    let tangent = (last - previous).normalized
                    let head = ArrowheadGeometry.build(
                        style: endStyle,
                        tip: last,
                        tangent: tangent,
                        strokeWidth: arrow.strokeWidth
                    )
                    polylines.append(contentsOf: head.strokes)
                }
            }
            return ([], polylines)

        case .text, .frame, .image, .unknown:
            let corners = [
                Point2D(x: 0, y: 0),
                Point2D(x: element.width, y: 0),
                Point2D(x: element.width, y: element.height),
                Point2D(x: 0, y: element.height),
            ].map { localToWorld($0, element: element) }
            return ([corners], [])
        }
    }

    // MARK: - Distance & containment

    public static func pointInPolygon(_ point: Point2D, polygon: [Point2D]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let a = polygon[i]
            let b = polygon[j]
            if (a.y > point.y) != (b.y > point.y) {
                let x = (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x
                if point.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    public static func distancePointToSegment(_ p: Point2D, _ a: Point2D, _ b: Point2D) -> Double {
        let ab = b - a
        let lengthSq = ab.lengthSquared
        if lengthSq <= 1e-12 {
            return p.distance(to: a)
        }
        var t = ((p - a).dot(ab)) / lengthSq
        t = min(max(t, 0), 1)
        let closest = Point2D(x: a.x + ab.x * t, y: a.y + ab.y * t)
        return p.distance(to: closest)
    }

    public static func closestPointOnSegment(_ p: Point2D, _ a: Point2D, _ b: Point2D) -> Point2D {
        let ab = b - a
        let lengthSq = ab.lengthSquared
        if lengthSq <= 1e-12 { return a }
        var t = ((p - a).dot(ab)) / lengthSq
        t = min(max(t, 0), 1)
        return Point2D(x: a.x + ab.x * t, y: a.y + ab.y * t)
    }

    public static func distancePointToPolyline(_ p: Point2D, _ points: [Point2D]) -> Double {
        guard points.count >= 2 else {
            return points.first.map { p.distance(to: $0) } ?? .greatestFiniteMagnitude
        }
        var best = Double.greatestFiniteMagnitude
        for index in 0..<(points.count - 1) {
            best = min(best, distancePointToSegment(p, points[index], points[index + 1]))
        }
        return best
    }

    public static func distancePointToPolygon(_ p: Point2D, _ polygon: [Point2D]) -> Double {
        guard polygon.count >= 2 else { return .greatestFiniteMagnitude }
        if polygon.count >= 3, pointInPolygon(p, polygon: polygon) {
            return 0
        }
        var best = Double.greatestFiniteMagnitude
        for index in 0..<polygon.count {
            let a = polygon[index]
            let b = polygon[(index + 1) % polygon.count]
            best = min(best, distancePointToSegment(p, a, b))
        }
        return best
    }

    /// Exact world-space distance from a point to an element's drawn geometry.
    /// Returns `0` when the point is inside an area shape or bounding rect.
    public static func distance(from point: Point2D, to element: CanvasElement) -> Double {
        switch element {
        case .shape(let shape):
            let local = worldToLocal(point, element: element)
            if shape.shapeKind == .line {
                return distancePointToPolyline(local, localLinePoints(for: shape))
            }
            if let polygon = localPolygon(for: shape) {
                return distancePointToPolygon(local, polygon)
            }
            return .greatestFiniteMagnitude

        case .stroke(let stroke):
            let center = center(of: element)
            let pts = stroke.worldPoints.map { strokePoint -> Point2D in
                let p = strokePoint.point
                return element.angle == 0 ? p : p.rotated(around: center, radians: element.angle)
            }
            if pts.count == 1, let single = pts.first {
                return point.distance(to: single)
            }
            return distancePointToPolyline(point, pts)

        case .arrow(let arrow):
            let local = worldToLocal(point, element: element)
            let pts = arrow.points.count >= 2
                ? arrow.points
                : [Point2D(x: 0, y: 0), Point2D(x: arrow.width, y: arrow.height)]
            var best = distancePointToPolyline(local, pts)
            if let first = pts.first, let second = pts.dropFirst().first,
               arrow.arrowheadStartStyle != .none
            {
                let head = ArrowheadGeometry.build(
                    style: arrow.arrowheadStartStyle,
                    tip: first,
                    tangent: (first - second).normalized,
                    strokeWidth: arrow.strokeWidth
                )
                for line in head.strokes { best = min(best, distancePointToPolyline(local, line)) }
                for fill in head.fills {
                    best = min(best, distancePointToPolygon(local, fill))
                }
            }
            if let last = pts.last, let previous = pts.dropLast().last,
               arrow.arrowheadEndStyle != .none
            {
                let head = ArrowheadGeometry.build(
                    style: arrow.arrowheadEndStyle,
                    tip: last,
                    tangent: (last - previous).normalized,
                    strokeWidth: arrow.strokeWidth
                )
                for line in head.strokes { best = min(best, distancePointToPolyline(local, line)) }
                for fill in head.fills {
                    best = min(best, distancePointToPolygon(local, fill))
                }
            }
            return best

        case .text:
            let local = worldToLocal(point, element: element)
            if local.x >= 0, local.x <= element.width, local.y >= 0, local.y <= element.height {
                return 0
            }
            return distancePointToPolygon(local, [
                Point2D(x: 0, y: 0), Point2D(x: element.width, y: 0),
                Point2D(x: element.width, y: element.height), Point2D(x: 0, y: element.height),
            ])

        case .frame:
            let local = worldToLocal(point, element: element)
            return distancePointToPolygon(local, [
                Point2D(x: 0, y: 0), Point2D(x: element.width, y: 0),
                Point2D(x: element.width, y: element.height), Point2D(x: 0, y: element.height),
            ])

        case .image, .unknown:
            let local = worldToLocal(point, element: element)
            if local.x >= 0, local.x <= element.width, local.y >= 0, local.y <= element.height {
                return 0
            }
            return distancePointToPolygon(local, [
                Point2D(x: 0, y: 0), Point2D(x: element.width, y: 0),
                Point2D(x: element.width, y: element.height), Point2D(x: 0, y: element.height),
            ])
        }
    }

    // MARK: - Perimeter anchors (magnetic binding)

    /// Whether this element can act as an arrow-binding target.
    public static func canBind(_ element: CanvasElement) -> Bool {
        switch element {
        case .shape, .frame, .image:
            return true
        default:
            return false
        }
    }

    /// Returns the closest point on an element's perimeter to `worldPoint`
    /// together with a normalized local fixed-point (`0...1`) that tracks the
    /// anchor as the element moves or resizes.
    public static func nearestPerimeterAnchor(
        to worldPoint: Point2D,
        on element: CanvasElement
    ) -> (point: Point2D, fixedPoint: Point2D, distance: Double)? {
        guard canBind(element), element.width > 1e-9, element.height > 1e-9 else { return nil }
        let localPoint = worldToLocal(worldPoint, element: element)

        var localOutline: [Point2D]
        var closed = true
        switch element {
        case .shape(let shape):
            if shape.shapeKind == .line {
                localOutline = localLinePoints(for: shape)
                closed = false
            } else if let polygon = localPolygon(for: shape) {
                localOutline = polygon
            } else {
                return nil
            }
        default:
            localOutline = [
                Point2D(x: 0, y: 0), Point2D(x: element.width, y: 0),
                Point2D(x: element.width, y: element.height), Point2D(x: 0, y: element.height),
            ]
        }
        guard localOutline.count >= 2 else { return nil }

        var bestPoint = localOutline[0]
        var bestDistance = Double.greatestFiniteMagnitude
        let edgeCount = closed ? localOutline.count : localOutline.count - 1
        for index in 0..<edgeCount {
            let a = localOutline[index]
            let b = localOutline[(index + 1) % localOutline.count]
            let candidate = closestPointOnSegment(localPoint, a, b)
            let d = localPoint.distance(to: candidate)
            if d < bestDistance {
                bestDistance = d
                bestPoint = candidate
            }
        }

        let worldAnchor = localToWorld(bestPoint, element: element)
        let fixedPoint = Point2D(
            x: min(max(bestPoint.x / max(element.width, 1e-9), 0), 1),
            y: min(max(bestPoint.y / max(element.height, 1e-9), 0), 1)
        )
        return (worldAnchor, fixedPoint, worldPoint.distance(to: worldAnchor))
    }

    /// Maps a normalized local fixed point back to world coordinates.
    public static func worldPoint(forFixedPoint fixedPoint: Point2D, on element: CanvasElement) -> Point2D {
        let local = Point2D(
            x: fixedPoint.x * element.width,
            y: fixedPoint.y * element.height
        )
        return localToWorld(local, element: element)
    }

    /// Discrete perimeter anchor dots shown for magnetic snapping (hover/arrow).
    public static func snapAnchorPoints(for element: CanvasElement) -> [Point2D] {
        guard canBind(element), element.width > 1e-9, element.height > 1e-9 else { return [] }
        let w = element.width
        let h = element.height
        let localPoints: [Point2D]
        switch element {
        case .shape(let shape):
            switch shape.shapeKind {
            case .rectangle, .line:
                localPoints = [
                    Point2D(x: 0, y: h * 0.5), Point2D(x: w, y: h * 0.5),
                    Point2D(x: w * 0.5, y: 0), Point2D(x: w * 0.5, y: h),
                    Point2D(x: 0, y: 0), Point2D(x: w, y: 0),
                    Point2D(x: w, y: h), Point2D(x: 0, y: h),
                ]
            case .diamond:
                localPoints = [
                    Point2D(x: w * 0.5, y: 0), Point2D(x: w, y: h * 0.5),
                    Point2D(x: w * 0.5, y: h), Point2D(x: 0, y: h * 0.5),
                ]
            case .ellipse, .triangle:
                localPoints = (0..<8).map { index in
                    let angle = Double(index) / 8 * .pi * 2
                    return Point2D(
                        x: w * 0.5 + cos(angle) * w * 0.5,
                        y: h * 0.5 + sin(angle) * h * 0.5
                    )
                }
            }
        default:
            localPoints = [
                Point2D(x: 0, y: h * 0.5), Point2D(x: w, y: h * 0.5),
                Point2D(x: w * 0.5, y: 0), Point2D(x: w * 0.5, y: h),
                Point2D(x: 0, y: 0), Point2D(x: w, y: 0),
                Point2D(x: w, y: h), Point2D(x: 0, y: h),
            ]
        }
        return localPoints.map { localToWorld($0, element: element) }
    }

    /// Outward unit normal of a bound shape at a normalized fixed point.
    public static func outwardNormal(forFixedPoint fixedPoint: Point2D, on element: CanvasElement) -> Point2D {
        let nx: Double
        let ny: Double
        let dx = fixedPoint.x - 0.5
        let dy = fixedPoint.y - 0.5
        if abs(dx) / max(element.width, 1e-9) >= abs(dy) / max(element.height, 1e-9) {
            nx = dx >= 0 ? 1 : -1
            ny = 0
        } else {
            nx = 0
            ny = dy >= 0 ? 1 : -1
        }
        let rotated = Point2D(x: nx, y: ny)
            .rotated(around: .zero, radians: element.angle)
        return rotated.normalized
    }
}

/// Shared arrowhead + crowfoot geometry used by SVG/PNG export and the Metal
/// renderer so both pipelines draw identical decorations.
public enum ArrowheadGeometry {
    public struct Geometry: Equatable, Sendable {
        public var strokes: [[Point2D]]
        public var fills: [[Point2D]]
    }

    public static func build(
        style: ArrowheadStyle,
        tip: Point2D,
        tangent: Point2D,
        strokeWidth: Double
    ) -> Geometry {
        guard style != .none else { return Geometry(strokes: [], fills: []) }
        let t = tangent.length > 1e-9 ? tangent.normalized : Point2D(x: 1, y: 0)
        let normal = Point2D(x: -t.y, y: t.x)
        let size = max(10, strokeWidth * 3.4 + 4)
        let half = size * 0.5

        switch style {
        case .none:
            return Geometry(strokes: [], fills: [])

        case .arrow:
            let back = tip - t * size
            let angle = 0.52
            let leftDir = (t * -cos(angle) + normal * sin(angle)).normalized
            let rightDir = (t * -cos(angle) - normal * sin(angle)).normalized
            let leftPoint = tip + leftDir * (size * 0.92)
            let rightPoint = tip + rightDir * (size * 0.92)
            _ = back
            return Geometry(strokes: [[leftPoint, tip], [tip, rightPoint]], fills: [])

        case .bar:
            return Geometry(
                strokes: [[tip + normal * half, tip - normal * half]],
                fills: []
            )

        case .dot:
            let radius = max(strokeWidth * 1.4, 3.5)
            let circle = (0..<20).map { index -> Point2D in
                let angle = Double(index) / 20 * .pi * 2
                return Point2D(
                    x: tip.x + cos(angle) * radius,
                    y: tip.y + sin(angle) * radius
                )
            }
            return Geometry(strokes: [], fills: [circle])

        case .triangle:
            let back = tip - t * size
            let left = back + normal * half
            let right = back - normal * half
            return Geometry(strokes: [], fills: [[tip, left, right]])

        case .crowfootOne:
            let back = tip - t * size
            let foot = tip - t * (size * 0.15)
            return Geometry(
                strokes: [[back, foot]],
                fills: []
            )

        case .crowfootMany:
            let pivot = tip - t * size
            return Geometry(
                strokes: [
                    [pivot, tip + normal * half],
                    [pivot, tip],
                    [pivot, tip - normal * half],
                ],
                fills: []
            )

        case .crowfootOneOrMany:
            let pivot = tip - t * size
            let barCenter = tip - t * (size * 0.75)
            return Geometry(
                strokes: [
                    [pivot, tip + normal * half],
                    [pivot, tip],
                    [pivot, tip - normal * half],
                    [barCenter + normal * half, barCenter - normal * half],
                ],
                fills: []
            )
        }
    }
}
