import Foundation

public enum ResizeHandle: String, CaseIterable, Hashable, Sendable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
}

public enum SelectionMode: String, CaseIterable, Hashable, Sendable {
    case intersect
    case contain
}

public enum AlignMode: String, CaseIterable, Hashable, Sendable {
    case left
    case centerHorizontal
    case right
    case top
    case middleVertical
    case bottom
}

/// Hit-testing, marquee/lasso selection, group awareness and Element
/// transform helpers shared by the workspace UI and Metal overlay renderer.
public enum SelectionEngine {

    // MARK: - Hit testing

    public static func hitTest(
        point: Point2D,
        elements: [CanvasElement],
        tolerance: Double = 8,
        spatialIndex: RTree<String>? = nil,
        includeLocked: Bool = false
    ) -> String? {
        guard !elements.isEmpty else { return nil }
        var candidateIDs: Set<String>?
        if let spatialIndex {
            candidateIDs = Set(spatialIndex.query(point: point, tolerance: tolerance))
        }
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(elements.count)
        for (index, element) in elements.enumerated() {
            indexByID[element.id] = index
        }

        // Topmost elements first (end of the array renders above earlier ones).
        for element in elements.reversed() {
            if element.isDeleted { continue }
            if element.locked && !includeLocked { continue }
            if let candidateIDs, !candidateIDs.contains(element.id) { continue }
            let distance = ElementGeometry.distance(from: point, to: element)
            let margin: Double
            switch element {
            case .stroke(let stroke):
                margin = tolerance + max(stroke.strokeWidth * 0.55, 4)
            case .shape, .arrow:
                margin = tolerance + max(element.strokeWidth * 0.5, 2)
            case .text:
                margin = tolerance * 0.5
            case .frame:
                margin = tolerance + 2
            case .image, .unknown:
                margin = tolerance * 0.5
            }
            if distance <= margin {
                return element.id
            }
        }
        return nil
    }

    public static func hitTest(
        point: Point2D,
        elements: [CanvasElement],
        tolerance: Double = 8,
        includeLocked: Bool = false
    ) -> String? {
        hitTest(
            point: point,
            elements: elements,
            tolerance: tolerance,
            spatialIndex: nil,
            includeLocked: includeLocked
        )
    }

    // MARK: - Marquee & lasso selection

    public static func boxSelect(
        rect: Rect2D,
        elements: [CanvasElement],
        mode: SelectionMode = .intersect,
        includeLocked: Bool = false
    ) -> [String] {
        let selection = normalized(rect)
        guard selection.width > 0 || selection.height > 0 else { return [] }
        var ids: [String] = []
        for element in elements where !element.isDeleted {
            if element.locked && !includeLocked { continue }
            let bounds = ElementGeometry.worldBounds(of: element)
            let matches: Bool
            switch mode {
            case .intersect:
                matches = bounds.intersects(selection)
            case .contain:
                matches = selection.contains(bounds)
            }
            if matches { ids.append(element.id) }
        }
        return expandToGroups(ids: ids, elements: elements)
    }

    public static func lassoSelect(
        polygon rawPolygon: [Point2D],
        elements: [CanvasElement],
        includeLocked: Bool = false
    ) -> [String] {
        var polygon: [Point2D] = []
        for point in rawPolygon {
            if let last = polygon.last, last.distance(to: point) < 1e-6 { continue }
            polygon.append(point)
        }
        guard polygon.count >= 3 else { return [] }
        // Drop closing duplicate vertex if present.
        if let first = polygon.first, let last = polygon.last, first.distance(to: last) < 1e-6 {
            polygon.removeLast()
        }
        guard polygon.count >= 3 else { return [] }

        var lassoBounds = Rect2D.bounding(polygon)
        lassoBounds = lassoBounds.expanded(by: 0.5)
        var selected: [String] = []

        for element in elements where !element.isDeleted {
            if element.locked && !includeLocked { continue }
            let bounds = ElementGeometry.worldBounds(of: element)
            guard bounds.intersects(lassoBounds) else { continue }
            if elementIntersectsLasso(element, polygon: polygon) {
                selected.append(element.id)
            }
        }
        return expandToGroups(ids: selected, elements: elements)
    }

    private static func elementIntersectsLasso(_ element: CanvasElement, polygon: [Point2D]) -> Bool {
        let outline = ElementGeometry.outline(of: element)
        var polylines: [[Point2D]] = outline.polylines
        for polygonOutline in outline.polygons where polygonOutline.count >= 3 {
            polylines.append(polygonOutline + [polygonOutline[0]])
        }

        let lassoCenter = centroid(polygon)
        for polygonOutline in outline.polygons where polygonOutline.count >= 3 {
            if polygonOutline.contains(where: { pointInPolygon($0, polygon: polygon) }) {
                return true
            }
            if pointInPolygon(lassoCenter, polygon: polygonOutline) {
                return true
            }
        }

        for polyline in polylines {
            guard !polyline.isEmpty else { continue }
            if polyline.contains(where: { pointInPolygon($0, polygon: polygon) }) {
                return true
            }
            guard polyline.count >= 2 else { continue }
            for index in 0..<(polyline.count - 1) {
                let a = polyline[index]
                let b = polyline[index + 1]
                if segmentsIntersect(a, b, polygon: polygon) {
                    return true
                }
            }
        }

        // A stroke or arrow centerline with no crossing could still lie wholly
        // inside the lasso; polyline vertices already cover that case above.
        return false
    }

    private static func segmentsIntersect(_ a: Point2D, _ b: Point2D, polygon: [Point2D]) -> Bool {
        let count = polygon.count
        for index in 0..<count {
            let c = polygon[index]
            let d = polygon[(index + 1) % count]
            if segmentsIntersect(a, b, c, d) { return true }
        }
        return false
    }

    private static func segmentsIntersect(_ a: Point2D, _ b: Point2D, _ c: Point2D, _ d: Point2D) -> Bool {
        func orientation(_ p: Point2D, _ q: Point2D, _ r: Point2D) -> Double {
            (q - p).cross(r - p)
        }
        let o1 = orientation(a, b, c)
        let o2 = orientation(a, b, d)
        let o3 = orientation(c, d, a)
        let o4 = orientation(c, d, b)
        let epsilon = 1e-9
        if (o1 > epsilon && o2 < -epsilon || o1 < -epsilon && o2 > epsilon)
            && (o3 > epsilon && o4 < -epsilon || o3 < -epsilon && o4 > epsilon)
        {
            return true
        }
        func onSegment(_ p: Point2D, _ q: Point2D, _ r: Point2D) -> Bool {
            abs((q - p).cross(r - p)) <= epsilon
                && r.x >= min(p.x, q.x) - epsilon && r.x <= max(p.x, q.x) + epsilon
                && r.y >= min(p.y, q.y) - epsilon && r.y <= max(p.y, q.y) + epsilon
        }
        if abs(o1) <= epsilon && onSegment(a, b, c) { return true }
        if abs(o2) <= epsilon && onSegment(a, b, d) { return true }
        if abs(o3) <= epsilon && onSegment(c, d, a) { return true }
        if abs(o4) <= epsilon && onSegment(c, d, b) { return true }
        return false
    }

    public static func pointInPolygon(_ point: Point2D, polygon: [Point2D]) -> Bool {
        ElementGeometry.pointInPolygon(point, polygon: polygon)
    }

    private static func centroid(_ points: [Point2D]) -> Point2D {
        guard !points.isEmpty else { return .zero }
        var sum = Point2D.zero
        for point in points { sum = sum + point }
        return sum / Double(points.count)
    }

    // MARK: - Group-aware selection

    public static func expandToGroups(ids: [String], elements: [CanvasElement]) -> [String] {
        guard !ids.isEmpty else { return [] }
        let idSet = Set(ids)
        var selected = Set<String>()
        var groupIDs = Set<String>()
        for element in elements where idSet.contains(element.id) {
            selected.insert(element.id)
            groupIDs.formUnion(element.groupIds)
        }
        guard !groupIDs.isEmpty else {
            return elements.filter { idSet.contains($0.id) }.map(\.id)
        }
        var changed = true
        while changed {
            changed = false
            for element in elements where !selected.contains(element.id) {
                if !groupIDs.isDisjoint(with: element.groupIds) {
                    selected.insert(element.id)
                    groupIDs.formUnion(element.groupIds)
                    changed = true
                }
            }
        }
        return elements.filter { selected.contains($0.id) }.map(\.id)
    }

    // MARK: - Selection bounds & handles

    public static func selectionBounds(elements: [CanvasElement], ids: Set<String>) -> Rect2D? {
        var union: Rect2D?
        for element in elements where ids.contains(element.id) && !element.isDeleted {
            let bounds = ElementGeometry.worldBounds(of: element)
            if bounds.width <= 0 && bounds.height <= 0 { continue }
            union = union.map { $0.union(bounds) } ?? bounds
            _ = element
        }
        return union
    }

    public static func handlePositions(for bounds: Rect2D) -> [ResizeHandle: Point2D] {
        let minX = bounds.minX
        let maxX = bounds.maxX
        let minY = bounds.minY
        let maxY = bounds.maxY
        let midX = bounds.midX
        let midY = bounds.midY
        return [
            .topLeft: Point2D(x: minX, y: minY),
            .top: Point2D(x: midX, y: minY),
            .topRight: Point2D(x: maxX, y: minY),
            .right: Point2D(x: maxX, y: midY),
            .bottomRight: Point2D(x: maxX, y: maxY),
            .bottom: Point2D(x: midX, y: maxY),
            .bottomLeft: Point2D(x: minX, y: maxY),
            .left: Point2D(x: minX, y: midY),
        ]
    }

    public static func rotationHandlePosition(for bounds: Rect2D, offset: Double = 30) -> Point2D {
        Point2D(x: bounds.midX, y: bounds.minY - offset)
    }

    public static func handle(
        at point: Point2D,
        bounds: Rect2D,
        tolerance: Double
    ) -> ResizeHandle? {
        var best: ResizeHandle?
        var bestDistance = tolerance
        for (handle, center) in handlePositions(for: bounds) {
            let distance = point.distance(to: center)
            if distance <= bestDistance {
                bestDistance = distance
                best = handle
            }
        }
        return best
    }

    // MARK: - Transforms

    /// Translates selected Elements. Bound text follows its container and
    /// attached arrows are re-routed to their moved shapes.
    @discardableResult
    public static func translate(
        elements: [CanvasElement],
        ids: Set<String>,
        by delta: Point2D
    ) -> [CanvasElement] {
        guard !ids.isEmpty, delta.lengthSquared > 0 else { return elements }
        let effective = effectiveSelection(ids: ids, elements: elements)
        let movedShapeIDs = Set(
            elements.filter {
                effective.contains($0.id) && ElementGeometry.canBind($0) && !$0.isDeleted
            }.map(\.id)
        )

        var result = elements.map { element -> CanvasElement in
            guard effective.contains(element.id) else { return element }
            var copy = element
            copy.x += delta.x
            copy.y += delta.y
            if case .arrow(var arrow) = copy {
                let startBoundSelected = arrow.startBinding.map { movedShapeIDs.contains($0.elementId) } ?? false
                let endBoundSelected = arrow.endBinding.map { movedShapeIDs.contains($0.elementId) } ?? false
                if !startBoundSelected { arrow.startBinding = nil }
                if !endBoundSelected { arrow.endBinding = nil }
                copy = .arrow(arrow)
            }
            return copy
        }
        if !movedShapeIDs.isEmpty {
            result = ShapeSnapper.rerouteArrows(boundTo: movedShapeIDs, in: result)
        }
        result = recenterBoundText(elements: result)
        return result
    }

    /// Resizes the selection by dragging a handle from `initialBounds` to `to`.
    @discardableResult
    public static func resize(
        elements: [CanvasElement],
        ids: Set<String>,
        initialBounds: Rect2D,
        handle: ResizeHandle,
        to point: Point2D,
        keepAspect: Bool = false
    ) -> [CanvasElement] {
        guard !ids.isEmpty, initialBounds.width > 1e-6 || initialBounds.height > 1e-6 else {
            return elements
        }
        let effective = effectiveSelection(ids: ids, elements: elements)
        let newBounds = resizedBounds(
            initial: initialBounds,
            handle: handle,
            to: point,
            keepAspect: keepAspect
        )
        let sx = newBounds.width / max(initialBounds.width, 1e-6)
        let sy = newBounds.height / max(initialBounds.height, 1e-6)

        var result = elements.map { element -> CanvasElement in
            guard effective.contains(element.id) else { return element }
            var copy = element
            let relativeX = (element.x - initialBounds.minX) * sx
            let relativeY = (element.y - initialBounds.minY) * sy
            copy.x = newBounds.minX + relativeX
            copy.y = newBounds.minY + relativeY
            copy.width = element.width * sx
            copy.height = element.height * sy

            switch copy {
            case .stroke(var stroke):
                stroke.points = stroke.points.map { point in
                    StrokePoint(
                        x: point.x * sx,
                        y: point.y * sy,
                        pressure: point.pressure,
                        tiltX: point.tiltX,
                        tiltY: point.tiltY,
                        timestamp: point.timestamp
                    )
                }
                copy = .stroke(stroke)
            case .shape(var shape):
                if shape.points.count >= 2 {
                    shape.points = shape.points.map { Point2D(x: $0.x * sx, y: $0.y * sy) }
                }
                shape.cornerRadius *= max(min(abs(sx), abs(sy)), 0.01)
                copy = .shape(shape)
            case .arrow(var arrow):
                arrow.points = arrow.points.map { Point2D(x: $0.x * sx, y: $0.y * sy) }
                copy = .arrow(arrow)
            case .text(var text):
                if text.containerId == nil {
                    let scale = max(abs(sy), 0.01)
                    text.fontSize *= scale
                }
                copy = .text(text)
            default:
                break
            }
            return copy
        }

        let resizedShapeIDs = Set(
            result.filter {
                effective.contains($0.id) && ElementGeometry.canBind($0) && !$0.isDeleted
            }.map(\.id)
        )
        if !resizedShapeIDs.isEmpty {
            result = ShapeSnapper.rerouteArrows(boundTo: resizedShapeIDs, in: result)
        }
        result = recenterBoundText(elements: result)
        return result
    }

    private static func resizedBounds(
        initial: Rect2D,
        handle: ResizeHandle,
        to point: Point2D,
        keepAspect: Bool
    ) -> Rect2D {
        let minSize = 1.0
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY

        switch handle {
        case .topLeft:
            minX = min(point.x, maxX - minSize)
            minY = min(point.y, maxY - minSize)
        case .top:
            minY = min(point.y, maxY - minSize)
        case .topRight:
            maxX = max(point.x, minX + minSize)
            minY = min(point.y, maxY - minSize)
        case .right:
            maxX = max(point.x, minX + minSize)
        case .bottomRight:
            maxX = max(point.x, minX + minSize)
            maxY = max(point.y, minY + minSize)
        case .bottom:
            maxY = max(point.y, minY + minSize)
        case .bottomLeft:
            minX = min(point.x, maxX - minSize)
            maxY = max(point.y, minY + minSize)
        case .left:
            minX = min(point.x, maxX - minSize)
        }

        if keepAspect, initial.width > 1e-6, initial.height > 1e-6 {
            let aspect = initial.width / initial.height
            let isCorner = handle == .topLeft || handle == .topRight
                || handle == .bottomLeft || handle == .bottomRight
            if isCorner {
                var width = maxX - minX
                var height = maxY - minY
                if width / max(height, 1e-6) > aspect {
                    height = width / aspect
                } else {
                    width = height * aspect
                }
                switch handle {
                case .topLeft:
                    minX = maxX - width
                    minY = maxY - height
                case .topRight:
                    maxX = minX + width
                    minY = maxY - height
                case .bottomLeft:
                    minX = maxX - width
                    maxY = minY + height
                case .bottomRight:
                    maxX = minX + width
                    maxY = minY + height
                default:
                    break
                }
            }
        }
        return Rect2D(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Rotates selected Elements around `pivot` (defaults to selection bounds center).
    @discardableResult
    public static func rotate(
        elements: [CanvasElement],
        ids: Set<String>,
        by angleDelta: Double,
        around pivot: Point2D? = nil
    ) -> [CanvasElement] {
        guard !ids.isEmpty, abs(angleDelta) > 1e-9 else { return elements }
        let effective = effectiveSelection(ids: ids, elements: elements)
        let center: Point2D
        if let pivot {
            center = pivot
        } else if let bounds = selectionBounds(elements: elements, ids: effective) {
            center = bounds.center
        } else {
            return elements
        }

        var result = elements.map { element -> CanvasElement in
            guard effective.contains(element.id) else { return element }
            var copy = element
            let oldCenter = ElementGeometry.center(of: element)
            let newCenter = oldCenter.rotated(around: center, radians: angleDelta)
            copy.x = newCenter.x - element.width * 0.5
            copy.y = newCenter.y - element.height * 0.5
            copy.angle += angleDelta
            return copy
        }
        let rotatedShapeIDs = Set(
            result.filter {
                effective.contains($0.id) && ElementGeometry.canBind($0) && !$0.isDeleted
            }.map(\.id)
        )
        if !rotatedShapeIDs.isEmpty {
            result = ShapeSnapper.rerouteArrows(boundTo: rotatedShapeIDs, in: result)
        }
        result = recenterBoundText(elements: result)
        return result
    }

    // MARK: - Duplicate, group, z-order, align

    /// Returns duplicated copies of the selected Elements (new IDs, offset, and
    /// remapped bound text / arrow bindings). Copies are not inserted into the
    /// input array.
    public static func duplicateElements(
        in elements: [CanvasElement],
        ids: Set<String>,
        offset: Point2D = Point2D(x: 16, y: 16)
    ) -> [CanvasElement] {
        guard !ids.isEmpty else { return [] }
        let effective = effectiveSelection(ids: ids, elements: elements)
        let selectedElements = elements.filter { effective.contains($0.id) && !$0.isDeleted }
        guard !selectedElements.isEmpty else { return [] }

        var idMap: [String: String] = [:]
        for element in selectedElements {
            idMap[element.id] = UUID().uuidString
        }
        var groupMap: [String: String] = [:]
        var copies: [CanvasElement] = []
        copies.reserveCapacity(selectedElements.count)

        for element in selectedElements {
            var copy = element
            copy.id = idMap[element.id] ?? UUID().uuidString
            copy.x += offset.x
            copy.y += offset.y
            copy.groupIds = element.groupIds.map { oldGroup in
                if let existing = groupMap[oldGroup] { return existing }
                let newGroup = UUID().uuidString
                groupMap[oldGroup] = newGroup
                return newGroup
            }
            copy.frameId = element.frameId.flatMap { idMap[$0] }
            if let refs = element.boundElements {
                copy.boundElements = refs.map { ref in
                    BoundElementRef(id: idMap[ref.id] ?? ref.id, type: ref.type)
                }
            }
            switch copy {
            case .arrow(var arrow):
                if let binding = arrow.startBinding {
                    if let mapped = idMap[binding.elementId] {
                        var updated = binding
                        updated.elementId = mapped
                        arrow.startBinding = updated
                    } else {
                        arrow.startBinding = nil
                    }
                }
                if let binding = arrow.endBinding {
                    if let mapped = idMap[binding.elementId] {
                        var updated = binding
                        updated.elementId = mapped
                        arrow.endBinding = updated
                    } else {
                        arrow.endBinding = nil
                    }
                }
                copy = .arrow(arrow)
            case .text(var text):
                text.containerId = text.containerId.flatMap { idMap[$0] }
                copy = .text(text)
            default:
                break
            }
            copies.append(copy)
        }
        return copies
    }

    @discardableResult
    public static func group(
        elements: [CanvasElement],
        ids: Set<String>,
        groupId: String = UUID().uuidString
    ) -> [CanvasElement] {
        guard !ids.isEmpty else { return elements }
        return elements.map { element in
            guard ids.contains(element.id) else { return element }
            var copy = element
            if !copy.groupIds.contains(groupId) {
                copy.groupIds.append(groupId)
            }
            return copy
        }
    }

    @discardableResult
    public static func ungroup(elements: [CanvasElement], ids: Set<String>) -> [CanvasElement] {
        guard !ids.isEmpty else { return elements }
        return elements.map { element in
            guard ids.contains(element.id) else { return element }
            var copy = element
            copy.groupIds.removeAll()
            return copy
        }
    }

    public static func bringToFront(elements: [CanvasElement], ids: Set<String>) -> [CanvasElement] {
        guard !ids.isEmpty else { return elements }
        let selected = elements.filter { ids.contains($0.id) }
        let rest = elements.filter { !ids.contains($0.id) }
        return rest + selected
    }

    public static func sendToBack(elements: [CanvasElement], ids: Set<String>) -> [CanvasElement] {
        guard !ids.isEmpty else { return elements }
        let selected = elements.filter { ids.contains($0.id) }
        let rest = elements.filter { !ids.contains($0.id) }
        return selected + rest
    }

    public static func bringForward(elements: [CanvasElement], ids: Set<String>) -> [CanvasElement] {
        guard !ids.isEmpty, elements.count >= 2 else { return elements }
        var result = elements
        for index in stride(from: result.count - 2, through: 0, by: -1) {
            if ids.contains(result[index].id), !ids.contains(result[index + 1].id) {
                result.swapAt(index, index + 1)
            }
        }
        return result
    }

    public static func sendBackward(elements: [CanvasElement], ids: Set<String>) -> [CanvasElement] {
        guard !ids.isEmpty, elements.count >= 2 else { return elements }
        var result = elements
        for index in 1..<result.count {
            if ids.contains(result[index].id), !ids.contains(result[index - 1].id) {
                result.swapAt(index, index - 1)
            }
        }
        return result
    }

    @discardableResult
    public static func align(
        elements: [CanvasElement],
        ids: Set<String>,
        mode: AlignMode
    ) -> [CanvasElement] {
        guard ids.count > 1, let bounds = selectionBounds(elements: elements, ids: ids) else {
            return elements
        }
        let effective = effectiveSelection(ids: ids, elements: elements)
        var movedShapeIDs = Set<String>()
        var result = elements.map { element -> CanvasElement in
            guard effective.contains(element.id) else { return element }
            var copy = element
            let elementBounds = ElementGeometry.worldBounds(of: element)
            var dx = 0.0
            var dy = 0.0
            switch mode {
            case .left: dx = bounds.minX - elementBounds.minX
            case .centerHorizontal: dx = bounds.midX - elementBounds.midX
            case .right: dx = bounds.maxX - elementBounds.maxX
            case .top: dy = bounds.minY - elementBounds.minY
            case .middleVertical: dy = bounds.midY - elementBounds.midY
            case .bottom: dy = bounds.maxY - elementBounds.maxY
            }
            copy.x += dx
            copy.y += dy
            if ElementGeometry.canBind(element) {
                movedShapeIDs.insert(element.id)
            }
            return copy
        }
        if !movedShapeIDs.isEmpty {
            result = ShapeSnapper.rerouteArrows(boundTo: movedShapeIDs, in: result)
        }
        result = recenterBoundText(elements: result)
        return result
    }

    // MARK: - Bound text geometry

    public static func centeredTextOrigin(container: CanvasElement, text: TextElement) -> Point2D {
        let pad = 6.0
        let x: Double
        switch text.textAlign {
        case .left:
            x = container.x + pad
        case .center:
            x = container.x + (container.width - text.width) * 0.5
        case .right:
            x = container.x + container.width - text.width - pad
        }
        let y: Double
        switch text.verticalAlign {
        case .top:
            y = container.y + pad
        case .middle:
            y = container.y + (container.height - text.height) * 0.5
        case .bottom:
            y = container.y + container.height - text.height - pad
        }
        // Account for container rotation around its center.
        if container.angle != 0 {
            let containerCenter = Point2D(
                x: container.x + container.width * 0.5,
                y: container.y + container.height * 0.5
            )
            let textCenter = Point2D(x: x + text.width * 0.5, y: y + text.height * 0.5)
            let rotated = textCenter.rotated(around: containerCenter, radians: container.angle)
            return Point2D(x: rotated.x - text.width * 0.5, y: rotated.y - text.height * 0.5)
        }
        return Point2D(x: x, y: y)
    }

    /// Repositions every bound text Element (one with `containerId`) inside its
    /// container shape.
    @discardableResult
    public static func recenterBoundText(elements: [CanvasElement]) -> [CanvasElement] {
        var containers: [String: CanvasElement] = [:]
        for element in elements {
            if case .text = element { continue }
            containers[element.id] = element
        }
        return elements.map { element in
            guard case .text(var text) = element, let containerID = text.containerId,
                  let container = containers[containerID]
            else {
                return element
            }
            let origin = centeredTextOrigin(container: container, text: text)
            text.x = origin.x
            text.y = origin.y
            text.angle = container.angle
            return .text(text)
        }
    }

    // MARK: - Helpers

    /// Selection plus bound text attached to any selected container.
    private static func effectiveSelection(ids: Set<String>, elements: [CanvasElement]) -> Set<String> {
        var result = ids
        let containers = Set(
            elements.filter { ids.contains($0.id) }.map(\.id)
        )
        guard !containers.isEmpty else { return result }
        for element in elements {
            if case .text(let text) = element, let containerID = text.containerId,
               containers.contains(containerID)
            {
                result.insert(element.id)
            }
        }
        return result
    }

    private static func normalized(_ rect: Rect2D) -> Rect2D {
        let minX = min(rect.minX, rect.maxX)
        let maxX = max(rect.minX, rect.maxX)
        let minY = min(rect.minY, rect.maxY)
        let maxY = max(rect.minY, rect.maxY)
        return Rect2D(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
