import Foundation

/// The classification result for a draw-and-hold freehand gesture.
public enum ShapeSnapKind: String, Codable, CaseIterable, Equatable, Sendable {
    case rectangle
    case ellipse
    case diamond
    case triangle
    case line
    case arrow
}

public struct ShapeSnapConfiguration: Equatable, Sendable {
    public var documentKind: DocumentKind
    public var strokeColor: String
    public var backgroundColor: String
    public var strokeWidth: Double
    public var fillStyle: ShapeFillStyle
    public var strokeStyle: StrokeStyle
    public var seed: UInt32
    public var arrowheadEndStyle: ArrowheadStyle
    public var arrowRoutingStyle: ArrowRoutingStyle
    public var preferArrow: Bool
    /// Optional explicit roughness override; when nil the document default is used.
    public var roughnessOverride: Int?

    public init(
        documentKind: DocumentKind = .board,
        strokeColor: String = "#1e1e1e",
        backgroundColor: String = "transparent",
        strokeWidth: Double = 2,
        fillStyle: ShapeFillStyle = .hachure,
        strokeStyle: StrokeStyle = .solid,
        seed: UInt32 = 1,
        arrowheadEndStyle: ArrowheadStyle = .arrow,
        arrowRoutingStyle: ArrowRoutingStyle = .sharp,
        preferArrow: Bool = false,
        roughnessOverride: Int? = nil
    ) {
        self.documentKind = documentKind
        self.strokeColor = strokeColor
        self.backgroundColor = backgroundColor
        self.strokeWidth = strokeWidth
        self.fillStyle = fillStyle
        self.strokeStyle = strokeStyle
        self.seed = seed
        self.arrowheadEndStyle = arrowheadEndStyle
        self.arrowRoutingStyle = arrowRoutingStyle
        self.preferArrow = preferArrow
        self.roughnessOverride = roughnessOverride
    }

    /// Boards default to artist roughness (`1`), Notebooks to crisp clean shapes (`0`).
    public var defaultRoughness: Int {
        ShapeSnapper.defaultRoughness(for: documentKind)
    }
}

public struct MagneticAnchor: Equatable, Sendable {
    public var elementId: String
    /// World-space point on the target element's perimeter.
    public var point: Point2D
    /// Normalized (`0...1`) local attachment point used to re-route when the
    /// bound Element moves or resizes.
    public var fixedPoint: Point2D
    public var focus: Double
    public var gap: Double
    public var distance: Double

    public init(
        elementId: String,
        point: Point2D,
        fixedPoint: Point2D,
        focus: Double,
        gap: Double,
        distance: Double
    ) {
        self.elementId = elementId
        self.point = point
        self.fixedPoint = fixedPoint
        self.focus = focus
        self.gap = gap
        self.distance = distance
    }
}

public struct ArrowBindingResult: Equatable, Sendable {
    public var arrow: ArrowElement
    public var elements: [CanvasElement]

    public init(arrow: ArrowElement, elements: [CanvasElement]) {
        self.arrow = arrow
        self.elements = elements
    }
}

/// Draw-and-hold shape recognizer plus magnetic arrow binding/routing.
public enum ShapeSnapper {

    public static let holdDuration: TimeInterval = 0.35

    public static func defaultRoughness(for documentKind: DocumentKind) -> Int {
        documentKind == .board ? 1 : 0
    }

    // MARK: - Shape recognition

    /// Recognizes a raw freehand path (world coordinates).
    public static func recognize(points rawPoints: [Point2D]) -> ShapeSnapKind? {
        let points = cleaned(rawPoints)
        guard points.count >= 2, let first = points.first, let last = points.last else {
            return nil
        }

        var pathLength = 0.0
        var maxSegment = 0.0
        for index in 0..<(points.count - 1) {
            let segment = points[index].distance(to: points[index + 1])
            pathLength += segment
            maxSegment = max(maxSegment, segment)
        }
        guard pathLength >= 6 else { return nil }

        let bounds = Rect2D.bounding(points)
        let diag = hypot(bounds.width, bounds.height)
        guard diag >= 4 else { return nil }

        // Arrow hook detection on open strokes: the path reaches a tip and then
        // doubles back to draw one barb of the arrowhead.
        if let arrowTip = detectArrowTip(points: points) {
            _ = arrowTip
            return .arrow
        }

        let startEndDistance = first.distance(to: last)
        let closed = startEndDistance <= max(diag * 0.34, 14) && pathLength > diag * 1.2

        if closed {
            if let best = bestClosedShape(points: points, bounds: bounds, diag: diag) {
                return best
            }
        }

        // Open path: check straightness against the overall chord.
        if let tip = detectArrowTip(points: points) {
            _ = tip
            return .arrow
        }
        let chord = last - first
        let chordLength = chord.length
        if chordLength > 1e-6 {
            let direction = chord / chordLength
            var maxDeviation = 0.0
            for point in points {
                let offset = point - first
                let perpendicular = abs(offset.cross(direction))
                maxDeviation = max(maxDeviation, perpendicular)
            }
            let straightness = maxDeviation / chordLength
            if straightness <= 0.17 {
                return .line
            }
        }
        _ = maxSegment
        return nil
    }

    /// Snap a freehand gesture into a crisp shape or arrow Element. Returns nil
    /// when the gesture is not recognizable (caller keeps the freehand Stroke).
    public static func snap(
        points worldPoints: [StrokePoint],
        configuration: ShapeSnapConfiguration = ShapeSnapConfiguration()
    ) -> CanvasElement? {
        let rawPoints = worldPoints.map(\.point)
        guard let kind = recognize(points: rawPoints) ?? (configuration.preferArrow ? .arrow : nil) else {
            return nil
        }
        let points = cleaned(rawPoints)
        guard points.count >= 2, let first = points.first, let last = points.last else {
            return nil
        }
        let roughness = configuration.roughnessOverride ?? configuration.defaultRoughness

        var arrowStart = first
        var arrowEnd = last
        if let tip = detectArrowTip(points: points) {
            arrowStart = first
            arrowEnd = tip
        }

        if kind == .arrow || configuration.preferArrow {
            let bounds = Rect2D.bounding([arrowStart, arrowEnd])
            let localPoints = [
                Point2D(x: arrowStart.x - bounds.minX, y: arrowStart.y - bounds.minY),
                Point2D(x: arrowEnd.x - bounds.minX, y: arrowEnd.y - bounds.minY),
            ]
            var arrow = ArrowElement(
                x: bounds.minX,
                y: bounds.minY,
                width: max(bounds.width, 0),
                height: max(bounds.height, 0),
                strokeColor: configuration.strokeColor,
                backgroundColor: "transparent",
                strokeWidth: configuration.strokeWidth,
                roughness: roughness,
                seed: configuration.seed,
                points: localPoints,
                strokeStyle: configuration.strokeStyle,
                arrowheadStart: false,
                arrowheadEnd: false,
                elbowed: configuration.arrowRoutingStyle == .elbowed,
                arrowheadEndStyle: configuration.arrowheadEndStyle,
                roundness: configuration.arrowRoutingStyle == .curved ? Roundness(type: 2, value: nil) : nil
            )
            arrow.routingStyle = configuration.arrowRoutingStyle
            return .arrow(routeUnboundArrow(arrow))
        }

        let bounds = Rect2D.bounding(points)
        guard bounds.width >= 2 || bounds.height >= 2 else { return nil }

        if kind == .line {
            let localPoints = [
                Point2D(x: first.x - bounds.minX, y: first.y - bounds.minY),
                Point2D(x: last.x - bounds.minX, y: last.y - bounds.minY),
            ]
            let shape = ShapeElement(
                x: bounds.minX,
                y: bounds.minY,
                width: bounds.width,
                height: bounds.height,
                strokeColor: configuration.strokeColor,
                backgroundColor: "transparent",
                strokeWidth: configuration.strokeWidth,
                roughness: roughness,
                seed: configuration.seed,
                shapeKind: .line,
                fillStyle: configuration.fillStyle,
                strokeStyle: configuration.strokeStyle,
                cornerRadius: 0,
                points: localPoints
            )
            return .shape(shape)
        }

        let shapeKind: ShapeKind
        switch kind {
        case .rectangle: shapeKind = .rectangle
        case .ellipse: shapeKind = .ellipse
        case .diamond: shapeKind = .diamond
        case .triangle: shapeKind = .triangle
        case .line, .arrow: shapeKind = .line
        }
        let shape = ShapeElement(
            x: bounds.minX,
            y: bounds.minY,
            width: bounds.width,
            height: bounds.height,
            strokeColor: configuration.strokeColor,
            backgroundColor: configuration.backgroundColor,
            strokeWidth: configuration.strokeWidth,
            roughness: roughness,
            seed: configuration.seed,
            shapeKind: shapeKind,
            fillStyle: configuration.fillStyle,
            strokeStyle: configuration.strokeStyle,
            cornerRadius: 0,
            points: []
        )
        return .shape(shape)
    }

    private static func cleaned(_ points: [Point2D]) -> [Point2D] {
        var result: [Point2D] = []
        result.reserveCapacity(points.count)
        for point in points {
            if let last = result.last, last.distance(to: point) < 1e-6 { continue }
            result.append(point)
        }
        return result
    }

    /// Detects an arrowhead hook near the end of an open stroke and returns the
    /// tip point (the point farthest along the shaft from the start).
    private static func detectArrowTip(points: [Point2D]) -> Point2D? {
        guard points.count >= 6, let start = points.first, let end = points.last else {
            return nil
        }
        // Locate the point with maximum distance from the start (the shaft tip).
        var tipIndex = 0
        var tipDistance = 0.0
        for (index, point) in points.enumerated() {
            let distance = start.distance(to: point)
            if distance > tipDistance {
                tipDistance = distance
                tipIndex = index
            }
        }
        guard tipIndex > 1, tipIndex < points.count - 2 else { return nil }
        let tip = points[tipIndex]
        let shaft = tip - start
        let shaftLength = shaft.length
        guard shaftLength > 12 else { return nil }
        let shaftDirection = shaft / shaftLength

        // Shaft must be fairly straight before the tip.
        for index in 0...tipIndex {
            let offset = points[index] - start
            let deviation = abs(offset.cross(shaftDirection))
            if deviation > max(shaftLength * 0.18, 8) {
                return nil
            }
        }

        // Tail after the tip must travel back/wobble to form an arrowhead barb.
        var tailLength = 0.0
        for index in tipIndex..<(points.count - 1) {
            tailLength += points[index].distance(to: points[index + 1])
        }
        guard tailLength > max(shaftLength * 0.12, 6) else { return nil }
        let endOffset = end - tip
        let backwards = endOffset.dot(shaftDirection)
        let lateral = abs(endOffset.cross(shaftDirection))
        // A hook returns backwards along the shaft and/or deviates sideways.
        let returnsBackward = backwards < -shaftLength * 0.05
        let sidewaysHook = lateral > shaftLength * 0.08 && backwards < shaftLength * 0.25
        let closedLoop = start.distance(to: end) < max(shaftLength * 0.18, 8)
        guard (returnsBackward || sidewaysHook) && !closedLoop else { return nil }
        return tip
    }

    private static func bestClosedShape(
        points: [Point2D],
        bounds: Rect2D,
        diag: Double
    ) -> ShapeSnapKind? {
        let width = bounds.width
        let height = bounds.height
        guard width > 2, height > 2 else { return nil }

        var candidates: [(ShapeSnapKind, [Point2D])] = []
        let rectangle = RoughGeneratorContract.cleanPolygon(rect: bounds, kind: .rectangle)
        let ellipse = RoughGeneratorContract.cleanPolygon(rect: bounds, kind: .ellipse)
        let diamond = RoughGeneratorContract.cleanPolygon(rect: bounds, kind: .diamond)
        let triangle = RoughGeneratorContract.cleanPolygon(rect: bounds, kind: .triangle)
        candidates = [
            (.rectangle, rectangle),
            (.ellipse, ellipse),
            (.diamond, diamond),
            (.triangle, triangle),
        ]

        var bestKind: ShapeSnapKind?
        var bestScore = Double.greatestFiniteMagnitude
        for (kind, polygon) in candidates {
            guard polygon.count >= 3 else { continue }
            var total = 0.0
            for point in points {
                total += boundaryDistance(point, polygon)
            }
            let average = total / Double(points.count) / diag
            if average < bestScore {
                bestScore = average
                bestKind = kind
            }
        }
        guard let bestKind, bestScore <= 0.2 else { return nil }
        return bestKind
    }

    private static func boundaryDistance(_ point: Point2D, _ polygon: [Point2D]) -> Double {
        var best = Double.greatestFiniteMagnitude
        let count = polygon.count
        for index in 0..<count {
            let a = polygon[index]
            let b = polygon[(index + 1) % count]
            best = min(best, ElementGeometry.distancePointToSegment(point, a, b))
        }
        return best
    }

    // MARK: - Magnetic binding

    public static func nearestAnchor(
        to point: Point2D,
        among elements: [CanvasElement],
        snapRadius: Double = 24,
        excluding excludedID: String? = nil
    ) -> MagneticAnchor? {
        guard snapRadius > 0 else { return nil }
        var best: MagneticAnchor?
        for element in elements where !element.isDeleted && element.id != excludedID {
            guard ElementGeometry.canBind(element) else { continue }
            let bounds = ElementGeometry.worldBounds(of: element)
            if !bounds.expanded(by: snapRadius).contains(point) { continue }
            guard let anchor = ElementGeometry.nearestPerimeterAnchor(to: point, on: element) else {
                continue
            }
            guard anchor.distance <= snapRadius else { continue }
            let fixed = anchor.fixedPoint
            let focus: Double
            if abs(fixed.x - 0.5) > abs(fixed.y - 0.5) {
                focus = min(max(fixed.y * 2 - 1, -1), 1)
            } else {
                focus = min(max(fixed.x * 2 - 1, -1), 1)
            }
            let candidate = MagneticAnchor(
                elementId: element.id,
                point: anchor.point,
                fixedPoint: anchor.fixedPoint,
                focus: focus,
                gap: 0,
                distance: anchor.distance
            )
            if candidate.distance < (best?.distance ?? .infinity) {
                best = candidate
            }
        }
        return best
    }

    /// Candidate magnetic anchor dots to display near a hover/touch point.
    public static func snapTargets(
        near point: Point2D,
        among elements: [CanvasElement],
        snapRadius: Double = 24,
        excluding excludedID: String? = nil
    ) -> [Point2D] {
        var targets: [Point2D] = []
        for element in elements where !element.isDeleted && element.id != excludedID {
            guard ElementGeometry.canBind(element) else { continue }
            let bounds = ElementGeometry.worldBounds(of: element)
            guard bounds.expanded(by: snapRadius).contains(point) else { continue }
            guard let anchor = ElementGeometry.nearestPerimeterAnchor(to: point, on: element),
                  anchor.distance <= snapRadius
            else { continue }
            targets.append(contentsOf: ElementGeometry.snapAnchorPoints(for: element))
        }
        // Deduplicate nearby targets.
        var unique: [Point2D] = []
        for target in targets {
            if unique.contains(where: { $0.distance(to: target) < 1.5 }) { continue }
            unique.append(target)
        }
        return unique
    }

    // MARK: - Arrow routing

    /// Binds both arrow endpoints to the nearest shape perimeters within
    /// `snapRadius`, updates the target shapes' `boundElements` and routes the
    /// arrow. Returns the updated arrow and element list.
    public static func bindArrow(
        _ arrow: ArrowElement,
        among elements: [CanvasElement],
        snapRadius: Double = 24
    ) -> ArrowBindingResult {
        let endpoints = worldEndpoints(of: arrow)
        let startAnchor = nearestAnchor(
            to: endpoints.start,
            among: elements,
            snapRadius: snapRadius,
            excluding: arrow.id
        )
        let endAnchor = nearestAnchor(
            to: endpoints.end,
            among: elements,
            snapRadius: snapRadius,
            excluding: arrow.id
        )

        var updatedArrow = arrow
        updatedArrow.startBinding = startAnchor.map {
            ArrowBinding(
                elementId: $0.elementId,
                focus: $0.focus,
                gap: $0.gap,
                fixedPoint: $0.fixedPoint
            )
        }
        updatedArrow.endBinding = endAnchor.map {
            ArrowBinding(
                elementId: $0.elementId,
                focus: $0.focus,
                gap: $0.gap,
                fixedPoint: $0.fixedPoint
            )
        }
        let boundIDs = Set([startAnchor?.elementId, endAnchor?.elementId].compactMap { $0 })

        var updatedElements: [CanvasElement] = elements.map { element in
            guard ElementGeometry.canBind(element) else { return element }
            var refs = element.boundElements ?? []
            refs.removeAll { $0.id == arrow.id && $0.type == .arrow }
            if boundIDs.contains(element.id) {
                refs.append(BoundElementRef(id: arrow.id, type: .arrow))
            }
            var copy = element
            copy.boundElements = refs.isEmpty ? nil : refs
            return copy
        }

        updatedArrow = routeArrow(updatedArrow, among: updatedElements)
        if let index = updatedElements.firstIndex(where: { $0.id == updatedArrow.id }) {
            updatedElements[index] = .arrow(updatedArrow)
        }
        return ArrowBindingResult(arrow: updatedArrow, elements: updatedElements)
    }

    /// Re-routes an arrow from its bindings (or plain start/end points) using
    /// sharp, curved, or elbowed orthogonal routing.
    public static func routeArrow(
        _ input: ArrowElement,
        among elements: [CanvasElement]
    ) -> ArrowElement {
        var arrow = input
        let map = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let current = worldEndpoints(of: arrow)

        var startPoint = current.start
        var endPoint = current.end
        var startNormal: Point2D?
        var endNormal: Point2D?

        if let binding = arrow.startBinding {
            if let target = map[binding.elementId] {
                let anchorPoint: Point2D
                if let fixed = binding.fixedPoint {
                    anchorPoint = ElementGeometry.worldPoint(forFixedPoint: fixed, on: target)
                } else if let nearest = ElementGeometry.nearestPerimeterAnchor(to: current.end, on: target) {
                    anchorPoint = nearest.point
                } else {
                    anchorPoint = current.start
                }
                startPoint = anchorPoint
                if let fixed = binding.fixedPoint {
                    let normal = ElementGeometry.outwardNormal(forFixedPoint: fixed, on: target)
                    startNormal = normal
                    startPoint = startPoint + normal * binding.gap
                } else if let nearest = ElementGeometry.nearestPerimeterAnchor(to: current.end, on: target) {
                    let normal = ElementGeometry.outwardNormal(forFixedPoint: nearest.fixedPoint, on: target)
                    startNormal = normal
                    startPoint = nearest.point + normal * binding.gap
                }
            } else {
                arrow.startBinding = nil
            }
        }
        if let binding = arrow.endBinding {
            if let target = map[binding.elementId] {
                let anchorPoint: Point2D
                if let fixed = binding.fixedPoint {
                    anchorPoint = ElementGeometry.worldPoint(forFixedPoint: fixed, on: target)
                } else if let nearest = ElementGeometry.nearestPerimeterAnchor(to: startPoint, on: target) {
                    anchorPoint = nearest.point
                } else {
                    anchorPoint = current.end
                }
                endPoint = anchorPoint
                if let fixed = binding.fixedPoint {
                    let normal = ElementGeometry.outwardNormal(forFixedPoint: fixed, on: target)
                    endNormal = normal
                    endPoint = endPoint + normal * binding.gap
                } else if let nearest = ElementGeometry.nearestPerimeterAnchor(to: startPoint, on: target) {
                    let normal = ElementGeometry.outwardNormal(forFixedPoint: nearest.fixedPoint, on: target)
                    endNormal = normal
                    endPoint = nearest.point + normal * binding.gap
                }
            } else {
                arrow.endBinding = nil
            }
        }

        let routedWorld: [Point2D]
        switch arrow.routingStyle {
        case .sharp:
            routedWorld = [startPoint, endPoint]
        case .curved:
            routedWorld = curvedRoute(
                start: startPoint,
                end: endPoint,
                startNormal: startNormal,
                endNormal: endNormal
            )
        case .elbowed:
            routedWorld = elbowedRoute(
                start: startPoint,
                end: endPoint,
                startNormal: startNormal,
                endNormal: endNormal
            )
        }

        let cleanedWorld = deduplicated(routedWorld)
        guard let first = cleanedWorld.first else { return arrow }
        let bounds = Rect2D.bounding(cleanedWorld)
        arrow.x = bounds.minX
        arrow.y = bounds.minY
        arrow.width = bounds.width
        arrow.height = bounds.height
        arrow.angle = 0
        arrow.points = cleanedWorld.map {
            Point2D(x: $0.x - bounds.minX, y: $0.y - bounds.minY)
        }
        _ = first
        return arrow
    }

    private static func routeUnboundArrow(_ arrow: ArrowElement) -> ArrowElement {
        let endpoints = worldEndpoints(of: arrow)
        let routedWorld: [Point2D]
        switch arrow.routingStyle {
        case .sharp:
            routedWorld = [endpoints.start, endpoints.end]
        case .curved:
            routedWorld = curvedRoute(
                start: endpoints.start,
                end: endpoints.end,
                startNormal: nil,
                endNormal: nil
            )
        case .elbowed:
            routedWorld = elbowedRoute(
                start: endpoints.start,
                end: endpoints.end,
                startNormal: nil,
                endNormal: nil
            )
        }
        let world = deduplicated(routedWorld)
        guard !world.isEmpty else { return arrow }
        var result = arrow
        let bounds = Rect2D.bounding(world)
        result.x = bounds.minX
        result.y = bounds.minY
        result.width = bounds.width
        result.height = bounds.height
        result.angle = 0
        result.points = world.map {
            Point2D(x: $0.x - bounds.minX, y: $0.y - bounds.minY)
        }
        return result
    }

    private static func curvedRoute(
        start: Point2D,
        end: Point2D,
        startNormal: Point2D?,
        endNormal: Point2D?
    ) -> [Point2D] {
        let chord = end - start
        let distance = chord.length
        guard distance > 1e-6 else { return [start, end] }
        let direction = chord / distance
        var normal = Point2D(x: -direction.y, y: direction.x)
        if let startNormal, let endNormal {
            let combined = (startNormal + endNormal) * 0.5
            if combined.length > 0.2 { normal = combined.normalized }
        }
        let bow = min(max(distance * 0.16, 8), 90)
        // Use deterministic bend direction relative to the chord so the curve
        // always arcs the same way for the same endpoints.
        let control = (start + end) * 0.5 + normal * bow
        var points: [Point2D] = []
        let segments = 16
        for index in 0...segments {
            let t = Double(index) / Double(segments)
            let mt = 1 - t
            let point = start * (mt * mt) + control * (2 * mt * t) + end * (t * t)
            points.append(point)
        }
        return points
    }

    private static func elbowedRoute(
        start: Point2D,
        end: Point2D,
        startNormal: Point2D?,
        endNormal: Point2D?
    ) -> [Point2D] {
        let delta = end - start
        let distance = delta.length
        guard distance > 1e-6 else { return [start, end] }
        let stub = min(max(14, 12), max(distance * 0.3, 10))

        let startDirection: Point2D
        if let startNormal, startNormal.length > 0.2 {
            startDirection = axisAligned(startNormal)
        } else if abs(delta.x) >= abs(delta.y) {
            startDirection = Point2D(x: delta.x >= 0 ? 1 : -1, y: 0)
        } else {
            startDirection = Point2D(x: 0, y: delta.y >= 0 ? 1 : -1)
        }

        let endDirection: Point2D
        if let endNormal, endNormal.length > 0.2 {
            endDirection = axisAligned(endNormal)
        } else if abs(delta.x) >= abs(delta.y) {
            endDirection = Point2D(x: delta.x >= 0 ? -1 : 1, y: 0)
        } else {
            endDirection = Point2D(x: 0, y: delta.y >= 0 ? -1 : 1)
        }

        let stubStart = start + startDirection * stub
        let stubEnd = end + endDirection * stub
        var points: [Point2D] = [start, stubStart]

        let horizontalStart = abs(startDirection.x) >= abs(startDirection.y)
        let horizontalEnd = abs(endDirection.x) >= abs(endDirection.y)

        if horizontalStart && horizontalEnd {
            if abs(stubStart.x - stubEnd.x) < 1e-6 {
                points.append(stubEnd)
            } else if stubStart.y == stubEnd.y {
                points.append(stubEnd)
            } else {
                let midX = (stubStart.x + stubEnd.x) * 0.5
                points.append(Point2D(x: midX, y: stubStart.y))
                points.append(Point2D(x: midX, y: stubEnd.y))
                points.append(stubEnd)
            }
        } else if !horizontalStart && !horizontalEnd {
            if abs(stubStart.y - stubEnd.y) < 1e-6 {
                points.append(stubEnd)
            } else if stubStart.x == stubEnd.x {
                points.append(stubEnd)
            } else {
                let midY = (stubStart.y + stubEnd.y) * 0.5
                points.append(Point2D(x: stubStart.x, y: midY))
                points.append(Point2D(x: stubEnd.x, y: midY))
                points.append(stubEnd)
            }
        } else {
            // Mixed orientations: meet at the corner formed by both stubs.
            let corner = horizontalStart
                ? Point2D(x: stubStart.x, y: stubEnd.y)
                : Point2D(x: stubStart.x, y: stubEnd.y)
            // For horizontal start, travel horizontally to stubEnd.x then
            // vertically: corner = (stubEnd.x, stubStart.y).
            let turn = horizontalStart
                ? Point2D(x: stubEnd.x, y: stubStart.y)
                : Point2D(x: stubStart.x, y: stubEnd.y)
            _ = corner
            if turn.distance(to: stubStart) > 1e-6 { points.append(turn) }
            if turn.distance(to: stubEnd) > 1e-6 { points.append(stubEnd) }
        }
        points.append(end)
        return points
    }

    private static func axisAligned(_ vector: Point2D) -> Point2D {
        if abs(vector.x) >= abs(vector.y) {
            return Point2D(x: vector.x >= 0 ? 1 : -1, y: 0)
        }
        return Point2D(x: 0, y: vector.y >= 0 ? 1 : -1)
    }

    private static func deduplicated(_ points: [Point2D]) -> [Point2D] {
        var result: [Point2D] = []
        for point in points {
            if let last = result.last, last.distance(to: point) < 1e-6 { continue }
            result.append(point)
        }
        return result
    }

    /// Converts arrow local points into world start/end points.
    public static func worldEndpoints(of arrow: ArrowElement) -> (start: Point2D, end: Point2D) {
        let localPoints = arrow.points.count >= 2
            ? arrow.points
            : [Point2D(x: 0, y: 0), Point2D(x: arrow.width, y: arrow.height)]
        let element = CanvasElement.arrow(arrow)
        let start = ElementGeometry.localToWorld(localPoints[0], element: element)
        let end = ElementGeometry.localToWorld(localPoints[localPoints.count - 1], element: element)
        return (start, end)
    }

    // MARK: - Re-routing connected arrows

    /// Re-routes every bound arrow in the Element list against the current
    /// geometry of its bound containers.
    public static func rerouteConnectedArrows(in elements: [CanvasElement]) -> [CanvasElement] {
        var result = elements
        for index in result.indices {
            guard case .arrow(let arrow) = result[index] else { continue }
            guard arrow.startBinding != nil || arrow.endBinding != nil else { continue }
            let routed = routeArrow(arrow, among: result)
            result[index] = .arrow(routed)
        }
        return result
    }

    /// Re-routes only arrows bound to the shapes whose geometry changed.
    public static func rerouteArrows(
        boundTo movedIDs: Set<String>,
        in elements: [CanvasElement]
    ) -> [CanvasElement] {
        guard !movedIDs.isEmpty else { return elements }
        var result = elements
        for index in result.indices {
            guard case .arrow(let arrow) = result[index] else { continue }
            let touchesMoved = movedIDs.contains(arrow.startBinding?.elementId ?? "")
                || movedIDs.contains(arrow.endBinding?.elementId ?? "")
            guard touchesMoved else { continue }
            result[index] = .arrow(routeArrow(arrow, among: result))
        }
        return result
    }
}

/// Small bridge to RoughSwift clean polygons without importing the target in
/// every call site (keeps ShapeSnapper's public surface self-contained).
private enum RoughGeneratorContract {
    static func cleanPolygon(rect: Rect2D, kind: ShapeKind) -> [Point2D] {
        let shape: ShapeElement
        switch kind {
        case .rectangle:
            shape = ShapeElement(x: rect.x, y: rect.y, width: rect.width, height: rect.height, shapeKind: .rectangle)
        case .diamond:
            shape = ShapeElement(x: rect.x, y: rect.y, width: rect.width, height: rect.height, shapeKind: .diamond)
        case .ellipse:
            shape = ShapeElement(x: rect.x, y: rect.y, width: rect.width, height: rect.height, shapeKind: .ellipse)
        case .triangle:
            shape = ShapeElement(x: rect.x, y: rect.y, width: rect.width, height: rect.height, shapeKind: .triangle)
        case .line:
            shape = ShapeElement(x: rect.x, y: rect.y, width: rect.width, height: rect.height, shapeKind: .line)
        }
        return (ElementGeometry.localPolygon(for: shape) ?? []).map {
            Point2D(x: $0.x + rect.x, y: $0.y + rect.y)
        }
    }
}
