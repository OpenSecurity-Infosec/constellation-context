import Foundation

/// How an arrow holds on to a shape. The numbers are Excalidraw 0.18's
/// (`packages/excalidraw/element/binding.ts`): `focus` says which way the arrow
/// aims past the middle of the shape and `gap` how far off the outline it
/// stops. With a gap of 0 Excalidraw lets the end jump to the middle.
enum BoardBinding {
    /// How far from the outline a new arrow end stops when it was drawn inside.
    static let restingGap = 4.0

    /// Not lines, freehand or labels: Excalidraw does not bind to those.
    static func canHold(_ element: CanvasElement) -> Bool {
        switch element {
        case .shape(let shape): return shape.shapeKind != .line && shape.shapeKind != .triangle
        case .image, .frame: return true
        case .text(let text): return text.containerId == nil
        default: return false
        }
    }

    /// How near an arrow has to end to be held.
    static func reach(of element: CanvasElement) -> Double {
        max(16, min(0.25 * min(element.width, element.height), 32))
    }

    static func outline(of element: CanvasElement) -> [Point2D] {
        if case .shape(let shape) = element, let polygon = ElementGeometry.localPolygon(for: shape) {
            return polygon.map { ElementGeometry.localToWorld($0, element: element) }
        }
        return BoardGeometry.corners(of: BoardGeometry.box(of: element), angle: element.angle)
    }

    static func nearest(_ point: Point2D, on outline: [Point2D]) -> (point: Point2D, distance: Double) {
        var best = (point: outline.first ?? point, distance: Double.infinity)
        for index in outline.indices {
            let candidate = ElementGeometry.closestPointOnSegment(point, outline[index], outline[(index + 1) % outline.count])
            let distance = candidate.distance(to: point)
            if distance < best.distance { best = (candidate, distance) }
        }
        return best
    }

    static func isInside(_ point: Point2D, _ element: CanvasElement) -> Bool {
        ElementGeometry.pointInPolygon(point, polygon: outline(of: element))
    }

    /// The shape an arrow end at `point` belongs to: the smallest one it is in
    /// or beside. Frames only count at their edge.
    static func target(at point: Point2D, in scene: BoardScene) -> CanvasElement? {
        var best: CanvasElement?
        for (position, bounds) in zip(scene.shown, scene.bounds) {
            guard bounds.expanded(by: 32).contains(point) else { continue }
            let element = scene.elements[position]
            guard canHold(element), !element.locked, element.width > 0, element.height > 0 else { continue }
            let outline = outline(of: element)
            let isIn = element.kind != .frame && ElementGeometry.pointInPolygon(point, polygon: outline)
            guard isIn || nearest(point, on: outline).distance <= reach(of: element) else { continue }
            if let current = best, hypot(current.width, current.height) < hypot(element.width, element.height) { continue }
            best = element
        }
        return best
    }

    /// Where a line from `from` to `to` first meets the outline, coming in.
    static func entry(from: Point2D, to: Point2D, outline: [Point2D]) -> Point2D? {
        var best: Double?
        let direction = to - from
        for index in outline.indices {
            let start = outline[index]
            let edge = outline[(index + 1) % outline.count] - start
            let cross = direction.cross(edge)
            guard abs(cross) > 1e-12 else { continue }
            let along = (start - from).cross(edge) / cross
            let across = (start - from).cross(direction) / cross
            guard along >= 0, along <= 1, across >= 0, across <= 1 else { continue }
            best = min(best ?? along, along)
        }
        return best.map { from + direction * $0 }
    }

    static func binding(to element: CanvasElement, end: Point2D, adjacent: Point2D, elbowed: Bool) -> ArrowBinding {
        let box = BoardGeometry.box(of: element)
        var fixed: Point2D?
        if elbowed {
            let local = BoardGeometry.turn(end, box.center, -element.angle)
            fixed = Point2D(x: (local.x - box.minX) / max(box.width, 1), y: (local.y - box.minY) / max(box.height, 1))
        }
        return ArrowBinding(
            elementId: element.id, focus: focus(on: element, from: adjacent, to: end),
            gap: max(1, nearest(end, on: outline(of: element)).distance), fixedPoint: fixed)
    }

    /// Excalidraw's `determineFocusDistance`.
    static func focus(on element: CanvasElement, from: Point2D, to: Point2D) -> Double {
        let box = BoardGeometry.box(of: element)
        let center = box.center
        let (width, height) = (box.width, box.height)
        guard from != to, width > 0, height > 0 else { return 0 }
        let start = BoardGeometry.turn(from, center, -element.angle)
        let end = BoardGeometry.turn(to, center, -element.angle)
        let turn = (end - from).cross(end - center)
        let sign: Double = turn > 0 ? -1 : turn < 0 ? 1 : 0
        let far = end + (end - start).normalized * (max(width, height) * 2)

        var isDiamond = false
        if case .shape(let shape) = element { isDiamond = shape.shapeKind == .diamond }
        let axes: [(Point2D, Point2D)] = isDiamond
            ? [(Point2D(x: center.x, y: box.minY - height), Point2D(x: center.x, y: box.maxY + height)),
               (Point2D(x: box.minX - width, y: center.y), Point2D(x: box.maxX + width, y: center.y))]
            : [(Point2D(x: box.minX - width, y: box.minY - height), Point2D(x: box.maxX + width, y: box.maxY + height)),
               (Point2D(x: box.maxX + width, y: box.minY - height), Point2D(x: box.minX - width, y: box.maxY + height))]
        let hits = axes.compactMap { crossing(end, far, $0.0, $0.1) }.sorted { $0.distance(to: end) < $1.distance(to: end) }
        let ratios = hits.enumerated().map { index, hit in
            sign * center.distance(to: hit) / (isDiamond ? (index == 0 ? width : height) / 2 : hypot(width, height) / 2)
        }
        let focus = ratios.min { abs($0) < abs($1) } ?? 0
        return focus.isFinite ? focus : 0
    }

    private static func crossing(_ a: Point2D, _ b: Point2D, _ c: Point2D, _ d: Point2D) -> Point2D? {
        let (first, second) = (b - a, d - c)
        let cross = first.cross(second)
        guard abs(cross) > 1e-12 else { return nil }
        let along = (c - a).cross(second) / cross
        let across = (c - a).cross(first) / cross
        guard along >= 0, along <= 1, across >= 0, across <= 1 else { return nil }
        return a + first * along
    }

    /// Binds a newly drawn arrow at both ends. An end drawn inside a shape is
    /// brought back to just outside its outline.
    static func bound(_ arrow: ArrowElement, in scene: BoardScene) -> ArrowElement {
        guard let path = BoardGeometry.path(of: .arrow(arrow)), let start = path.first, let end = path.last else { return arrow }
        let first = target(at: start, in: scene)
        let second = target(at: end, in: scene)
        if first == nil && second == nil || first?.id == second?.id { return arrow }

        func resting(_ point: Point2D, from other: Point2D, on element: CanvasElement?) -> Point2D? {
            guard let element, element.kind != .frame, isInside(point, element) else { return point }
            guard let entry = entry(from: other, to: point, outline: outline(of: element)) else { return nil }
            return entry - (point - other).normalized * restingGap
        }
        guard let newStart = resting(start, from: end, on: first), let newEnd = resting(end, from: start, on: second),
              (newEnd - newStart).dot(end - start) > 1 else { return arrow }
        var result = CanvasElement.arrow(arrow)
        BoardGeometry.setPath([newStart, newEnd], on: &result)
        guard case .arrow(var bound) = result else { return arrow }
        bound.startBinding = first.map { binding(to: $0, end: newStart, adjacent: newEnd, elbowed: false) }
        bound.endBinding = second.map { binding(to: $0, end: newEnd, adjacent: newStart, elbowed: false) }
        return bound
    }
}
