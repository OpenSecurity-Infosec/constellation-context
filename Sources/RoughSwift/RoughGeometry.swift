import Foundation

/// Deterministic rough geometry generator producing clean vector polylines,
/// polygons and clipped fill strokes.
public enum RoughGenerator {

    // MARK: - Public generators

    public static func generate(_ shape: RoughShape, options: RoughOptions = RoughOptions()) -> RoughOpSet {
        var state = RoughState(options: options, random: RoughRandom(seed: options.seed))
        let strokePaths = outlinePaths(for: shape, state: &state)

        let fillPolygons = cleanPolygons(for: shape)
        let fill = generateFill(polygons: fillPolygons, options: options)

        let styledStrokes = StrokeStyler.apply(
            strokePaths,
            style: options.strokeStyle,
            strokeWidth: options.strokeWidth,
            maximumSegments: options.maximumSegments
        )

        return RoughOpSet(
            strokePaths: styledStrokes,
            fillPolygons: fill.polygons,
            fillStrokes: fill.strokes,
            fillWeight: fill.weight
        )
    }

    public static func rectangle(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        cornerRadius: Double = 0,
        options: RoughOptions = RoughOptions()
    ) -> RoughOpSet {
        generate(
            .rectangle(x: x, y: y, width: width, height: height, cornerRadius: cornerRadius),
            options: options
        )
    }

    public static func diamond(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        options: RoughOptions = RoughOptions()
    ) -> RoughOpSet {
        generate(.diamond(x: x, y: y, width: width, height: height), options: options)
    }

    public static func ellipse(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        options: RoughOptions = RoughOptions()
    ) -> RoughOpSet {
        generate(.ellipse(x: x, y: y, width: width, height: height), options: options)
    }

    public static func triangle(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        options: RoughOptions = RoughOptions()
    ) -> RoughOpSet {
        generate(.triangle(x: x, y: y, width: width, height: height), options: options)
    }

    public static func line(
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        options: RoughOptions = RoughOptions()
    ) -> RoughOpSet {
        generate(.line(x1: x1, y1: y1, x2: x2, y2: y2), options: options)
    }

    public static func linearPath(
        _ points: [RoughPoint],
        closed: Bool = false,
        options: RoughOptions = RoughOptions()
    ) -> RoughOpSet {
        generate(.linearPath(points, closed: closed), options: options)
    }

    public static func curve(
        _ points: [RoughPoint],
        options: RoughOptions = RoughOptions()
    ) -> RoughOpSet {
        generate(.curve(points), options: options)
    }

    // MARK: - Clean shape geometry

    /// Exact geometric polygon for a shape (used for fills, hit-testing and clean
    /// roughness-0 outlines).
    public static func cleanPolygons(for shape: RoughShape) -> [[RoughPoint]] {
        switch shape {
        case .rectangle(let x, let y, let width, let height, let cornerRadius):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            return [rectanglePolygon(rect: rect, cornerRadius: cornerRadius)]
        case .diamond(let x, let y, let width, let height):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            return [[
                RoughPoint(x: rect.midX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.midY),
                RoughPoint(x: rect.midX, y: rect.maxY),
                RoughPoint(x: rect.minX, y: rect.midY),
            ]]
        case .ellipse(let x, let y, let width, let height):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            return [ellipsePolygon(rect: rect, samples: 64)]
        case .triangle(let x, let y, let width, let height):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            return [[
                RoughPoint(x: rect.midX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.maxY),
                RoughPoint(x: rect.minX, y: rect.maxY),
            ]]
        case .line:
            return []
        case .linearPath(let points, let closed):
            return closed && points.count >= 3 ? [points] : []
        case .curve(let points):
            _ = points
            return []
        }
    }

    struct NormalizedRect {
        var minX: Double
        var minY: Double
        var maxX: Double
        var maxY: Double
        var width: Double { maxX - minX }
        var height: Double { maxY - minY }
        var midX: Double { (minX + maxX) * 0.5 }
        var midY: Double { (minY + maxY) * 0.5 }
    }

    private static func normalizedRect(x: Double, y: Double, width: Double, height: Double) -> NormalizedRect {
        let x0 = min(x, x + width)
        let x1 = max(x, x + width)
        let y0 = min(y, y + height)
        let y1 = max(y, y + height)
        return NormalizedRect(minX: x0, minY: y0, maxX: x1, maxY: y1)
    }

    static func rectanglePolygon(rect: NormalizedRect, cornerRadius: Double) -> [RoughPoint] {
        let maxRadius = min(rect.width, rect.height) * 0.5
        let radius = min(max(cornerRadius, 0), maxRadius)
        guard radius > 1e-6 else {
            return [
                RoughPoint(x: rect.minX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.maxY),
                RoughPoint(x: rect.minX, y: rect.maxY),
            ]
        }
        let steps = 6
        var points: [RoughPoint] = []
        points.reserveCapacity(steps * 4 + 4)

        // Top edge start -> top-right arc
        points.append(RoughPoint(x: rect.minX + radius, y: rect.minY))
        points.append(RoughPoint(x: rect.maxX - radius, y: rect.minY))
        appendArc(
            into: &points,
            centerX: rect.maxX - radius,
            centerY: rect.minY + radius,
            radius: radius,
            startAngle: -.pi / 2,
            endAngle: 0,
            steps: steps,
            includeStart: false
        )
        points.append(RoughPoint(x: rect.maxX, y: rect.maxY - radius))
        appendArc(
            into: &points,
            centerX: rect.maxX - radius,
            centerY: rect.maxY - radius,
            radius: radius,
            startAngle: 0,
            endAngle: .pi / 2,
            steps: steps,
            includeStart: false
        )
        points.append(RoughPoint(x: rect.minX + radius, y: rect.maxY))
        appendArc(
            into: &points,
            centerX: rect.minX + radius,
            centerY: rect.maxY - radius,
            radius: radius,
            startAngle: .pi / 2,
            endAngle: .pi,
            steps: steps,
            includeStart: false
        )
        points.append(RoughPoint(x: rect.minX, y: rect.minY + radius))
        appendArc(
            into: &points,
            centerX: rect.minX + radius,
            centerY: rect.minY + radius,
            radius: radius,
            startAngle: .pi,
            endAngle: .pi * 1.5,
            steps: steps,
            includeStart: false
        )
        // Remove duplicate closing point if present.
        if let first = points.first, let last = points.last, first.distance(to: last) < 1e-9 {
            points.removeLast()
        }
        return points
    }

    private static func appendArc(
        into points: inout [RoughPoint],
        centerX: Double,
        centerY: Double,
        radius: Double,
        startAngle: Double,
        endAngle: Double,
        steps: Int,
        includeStart: Bool
    ) {
        let start = includeStart ? 0 : 1
        guard steps >= start else { return }
        for step in start...steps {
            let t = Double(step) / Double(steps)
            let angle = startAngle + (endAngle - startAngle) * t
            points.append(
                RoughPoint(
                    x: centerX + cos(angle) * radius,
                    y: centerY + sin(angle) * radius
                )
            )
        }
    }

    static func ellipsePolygon(rect: NormalizedRect, samples: Int) -> [RoughPoint] {
        let count = max(samples, 8)
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        let cx = rect.midX
        let cy = rect.midY
        var points: [RoughPoint] = []
        points.reserveCapacity(count)
        for index in 0..<count {
            let angle = (Double(index) / Double(count)) * .pi * 2
            points.append(
                RoughPoint(
                    x: cx + cos(angle) * rx,
                    y: cy + sin(angle) * ry
                )
            )
        }
        return points
    }

    // MARK: - Outline generation

    private struct RoughState {
        let options: RoughOptions
        var random: RoughRandom

        mutating func offsetOpt(_ magnitude: Double, gain: Double = 1) -> Double {
            guard options.roughness > 0, magnitude > 0 else { return 0 }
            return options.roughness * gain * magnitude * (random.next() * 2 - 1)
        }
    }

    private static func outlinePaths(for shape: RoughShape, state: inout RoughState) -> [RoughPath] {
        let options = state.options
        let cleanRoughness = options.roughness <= 0 || options.maxRandomnessOffset <= 0

        switch shape {
        case .rectangle(let x, let y, let width, let height, let cornerRadius):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            let radius = min(max(cornerRadius, 0), min(rect.width, rect.height) * 0.5)
            if radius > 1e-6 {
                let polygon = rectanglePolygon(rect: rect, cornerRadius: radius)
                if cleanRoughness {
                    return [RoughPath(points: polygon, closed: true)]
                }
                return roughPolylinePaths(points: polygon, closed: true, state: &state)
            }
            let corners = [
                RoughPoint(x: rect.minX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.maxY),
                RoughPoint(x: rect.minX, y: rect.maxY),
            ]
            if cleanRoughness {
                return [RoughPath(points: corners, closed: true)]
            }
            return roughPolygonEdgePaths(corners, state: &state)

        case .diamond(let x, let y, let width, let height):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            let corners = [
                RoughPoint(x: rect.midX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.midY),
                RoughPoint(x: rect.midX, y: rect.maxY),
                RoughPoint(x: rect.minX, y: rect.midY),
            ]
            if cleanRoughness {
                return [RoughPath(points: corners, closed: true)]
            }
            return roughPolygonEdgePaths(corners, state: &state)

        case .triangle(let x, let y, let width, let height):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            let corners = [
                RoughPoint(x: rect.midX, y: rect.minY),
                RoughPoint(x: rect.maxX, y: rect.maxY),
                RoughPoint(x: rect.minX, y: rect.maxY),
            ]
            if cleanRoughness {
                return [RoughPath(points: corners, closed: true)]
            }
            return roughPolygonEdgePaths(corners, state: &state)

        case .ellipse(let x, let y, let width, let height):
            let rect = normalizedRect(x: x, y: y, width: width, height: height)
            if cleanRoughness {
                return [RoughPath(points: ellipsePolygon(rect: rect, samples: 64), closed: true)]
            }
            return roughEllipsePaths(rect: rect, state: &state)

        case .line(let x1, let y1, let x2, let y2):
            if cleanRoughness {
                return [RoughPath(points: [RoughPoint(x: x1, y: y1), RoughPoint(x: x2, y: y2)])]
            }
            return roughLinePair(
                RoughPoint(x: x1, y: y1),
                RoughPoint(x: x2, y: y2),
                state: &state
            )

        case .linearPath(let points, let closed):
            guard points.count >= 2 else {
                return points.isEmpty ? [] : [RoughPath(points: points, closed: false)]
            }
            if cleanRoughness {
                return [RoughPath(points: points, closed: closed)]
            }
            return roughPolylinePaths(points: points, closed: closed, state: &state)

        case .curve(let points):
            guard points.count >= 2 else {
                return points.isEmpty ? [] : [RoughPath(points: points, closed: false)]
            }
            if cleanRoughness {
                return [RoughPath(points: smoothCatmullRom(points: points, closed: false, samplesPerSegment: 8), closed: false)]
            }
            var passes: [RoughPath] = []
            let passCount = options.disableMultiStroke ? 1 : 2
            for _ in 0..<passCount {
                let jittered = points.map { point in
                    RoughPoint(
                        x: point.x + state.offsetOpt(min(options.maxRandomnessOffset, 1.5)),
                        y: point.y + state.offsetOpt(min(options.maxRandomnessOffset, 1.5))
                    )
                }
                let smooth = smoothCatmullRom(points: jittered, closed: false, samplesPerSegment: 8)
                passes.append(RoughPath(points: smooth, closed: false))
            }
            return passes
        }
    }

    private static func roughPolygonEdgePaths(
        _ corners: [RoughPoint],
        state: inout RoughState
    ) -> [RoughPath] {
        var paths: [RoughPath] = []
        let count = corners.count
        for index in 0..<count {
            let start = corners[index]
            let end = corners[(index + 1) % count]
            paths.append(contentsOf: roughLinePair(start, end, state: &state))
        }
        return paths
    }

    private static func roughPolylinePaths(
        points: [RoughPoint],
        closed: Bool,
        state: inout RoughState
    ) -> [RoughPath] {
        guard points.count >= 2 else { return [] }
        var input = points
        if closed, let first = points.first {
            input.append(first)
        }
        let passCount = state.options.disableMultiStroke ? 1 : 2
        var result: [RoughPath] = []
        result.reserveCapacity(passCount)
        for pass in 0..<passCount {
            let overlay = pass > 0
            var combined: [RoughPoint] = []
            for index in 0..<(input.count - 1) {
                let segment = roughLineCore(
                    input[index],
                    input[index + 1],
                    overlay: overlay,
                    state: &state
                )
                if combined.isEmpty {
                    combined.append(contentsOf: segment)
                } else {
                    combined.append(contentsOf: segment.dropFirst())
                }
            }
            if combined.count >= 2 {
                result.append(RoughPath(points: combined, closed: false))
            }
        }
        return result
    }

    private static func roughLinePair(
        _ start: RoughPoint,
        _ end: RoughPoint,
        state: inout RoughState
    ) -> [RoughPath] {
        var paths: [RoughPath] = [
            RoughPath(
                points: roughLineCore(start, end, overlay: false, state: &state),
                closed: false
            ),
        ]
        if !state.options.disableMultiStroke {
            paths.append(
                RoughPath(
                    points: roughLineCore(start, end, overlay: true, state: &state),
                    closed: false
                )
            )
        }
        return paths
    }

    /// Core rough.js line jitter with length-dependent roughness gain, bowing,
    /// divergence point, and anisotropic-halved offsets.
    private static func roughLineCore(
        _ start: RoughPoint,
        _ end: RoughPoint,
        overlay: Bool,
        state: inout RoughState
    ) -> [RoughPoint] {
        let options = state.options
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSq = dx * dx + dy * dy
        let length = sqrt(lengthSq)

        var roughnessGain = 1.0
        if length > 500 {
            roughnessGain = 0.4
        } else if length >= 200 {
            roughnessGain = -0.0016668 * length + 1.233334
        }

        var offset = options.maxRandomnessOffset
        if offset * offset * 100 > lengthSq {
            offset = length / 10
        }
        let halfOffset = offset * 0.5
        let divergePoint = 0.2 + state.random.next() * 0.2

        let bowScale = options.bowing * options.maxRandomnessOffset
        let midDispX = state.offsetOpt(bowScale * dy / 200, gain: roughnessGain)
        let midDispY = state.offsetOpt(bowScale * -dx / 200, gain: roughnessGain)

        func randomOffset(_ magnitude: Double) -> Double {
            state.offsetOpt(magnitude, gain: roughnessGain)
        }

        if overlay {
            return [
                RoughPoint(
                    x: start.x + randomOffset(offset),
                    y: start.y + randomOffset(offset)
                ),
                RoughPoint(
                    x: start.x + randomOffset(halfOffset),
                    y: start.y + randomOffset(halfOffset)
                ),
                RoughPoint(
                    x: end.x + randomOffset(halfOffset),
                    y: end.y + randomOffset(halfOffset)
                ),
                RoughPoint(
                    x: end.x + randomOffset(offset),
                    y: end.y + randomOffset(offset)
                ),
            ]
        }

        return [
            RoughPoint(
                x: start.x + randomOffset(offset),
                y: start.y + randomOffset(offset)
            ),
            RoughPoint(
                x: midDispX + start.x + dx * divergePoint + randomOffset(halfOffset),
                y: midDispY + start.y + dy * divergePoint + randomOffset(halfOffset)
            ),
            RoughPoint(
                x: midDispX + start.x + 2 * dx * divergePoint + randomOffset(halfOffset),
                y: midDispY + start.y + 2 * dy * divergePoint + randomOffset(halfOffset)
            ),
            RoughPoint(
                x: end.x + randomOffset(offset),
                y: end.y + randomOffset(offset)
            ),
        ]
    }

    private static func roughEllipsePaths(
        rect: NormalizedRect,
        state: inout RoughState
    ) -> [RoughPath] {
        let options = state.options
        let rxBase = rect.width * 0.5
        let ryBase = rect.height * 0.5
        let cx = rect.midX
        let cy = rect.midY

        let perimeter = sqrt(.pi * 2 * sqrt((rxBase * rxBase + ryBase * ryBase) * 0.5))
        let steps = min(64, max(options.curveStepCount, options.curveStepCount / sqrt(200) * perimeter))
        let stepCount = steps.isFinite ? Int(steps) : 64
        let samples = max(stepCount, 12)

        let passCount = options.disableMultiStroke ? 1 : 2
        var paths: [RoughPath] = []
        paths.reserveCapacity(passCount)

        for pass in 0..<passCount {
            let radiusJitter = min(max(rxBase, ryBase) * 0.045, options.maxRandomnessOffset)
            let rx = max(1e-6, rxBase + state.offsetOpt(radiusJitter))
            let ry = max(1e-6, ryBase + state.offsetOpt(radiusJitter))
            let angleJitter = state.offsetOpt(0.8)
            let startAngle = pass == 0 ? angleJitter : angleJitter + state.random.next() * 0.15
            var controlPoints: [RoughPoint] = []
            controlPoints.reserveCapacity(samples)
            let pointJitter = min(options.maxRandomnessOffset * 0.45, 0.9)
            for index in 0..<samples {
                let angle = startAngle + (Double(index) / Double(samples)) * .pi * 2
                controlPoints.append(
                    RoughPoint(
                        x: cx + cos(angle) * rx + state.offsetOpt(pointJitter),
                        y: cy + sin(angle) * ry + state.offsetOpt(pointJitter)
                    )
                )
            }
            let smooth = smoothCatmullRom(points: controlPoints, closed: true, samplesPerSegment: 2)
            paths.append(RoughPath(points: smooth, closed: true))
        }
        return paths
    }

    static func smoothCatmullRom(
        points: [RoughPoint],
        closed: Bool,
        samplesPerSegment: Int
    ) -> [RoughPoint] {
        guard points.count >= 2 else { return points }
        let samples = max(1, samplesPerSegment)
        let count = points.count
        var result: [RoughPoint] = []
        result.reserveCapacity(count * samples)

        func point(at index: Int) -> RoughPoint {
            if closed {
                let wrapped = ((index % count) + count) % count
                return points[wrapped]
            }
            let clamped = min(max(index, 0), count - 1)
            return points[clamped]
        }

        let segmentCount = closed ? count : count - 1
        for segment in 0..<segmentCount {
            let p0 = point(at: segment - 1)
            let p1 = point(at: segment)
            let p2 = point(at: segment + 1)
            let p3 = point(at: segment + 2)
            for step in 0..<samples {
                let t = Double(step) / Double(samples)
                let t2 = t * t
                let t3 = t2 * t
                let x = 0.5 * (
                    (2 * p1.x) +
                    (-p0.x + p2.x) * t +
                    (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 +
                    (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3
                )
                let y = 0.5 * (
                    (2 * p1.y) +
                    (-p0.y + p2.y) * t +
                    (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 +
                    (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3
                )
                result.append(RoughPoint(x: x, y: y))
            }
        }
        if !closed, let last = points.last {
            result.append(last)
        }
        return result
    }

    // MARK: - Fills

    private static func generateFill(
        polygons: [[RoughPoint]],
        options: RoughOptions
    ) -> (polygons: [[RoughPoint]], strokes: [RoughPath], weight: Double) {
        guard !polygons.isEmpty else { return ([], [], options.resolvedFillWeight) }
        guard let gap = affordableGap(polygons: polygons, options: options) else {
            return (polygons, [], options.resolvedFillWeight)
        }
        // Wider gaps get thicker lines, so the fill does not turn pale.
        let weight = options.resolvedFillWeight * max(1, gap / options.resolvedHachureGap)

        switch options.fillStyle {
        case .solid:
            return (polygons, [], weight)

        case .hachure:
            let lines = hachureLines(
                polygons: polygons,
                gap: gap,
                angleDegrees: options.hachureAngle,
                phaseRandom: RoughRandom(seed: options.seed &+ 17)
            )
            let strokes = lines.map { RoughPath(points: $0, closed: false) }
            return ([], strokes, weight)

        case .crossHatch:
            let first = hachureLines(
                polygons: polygons,
                gap: gap,
                angleDegrees: options.hachureAngle,
                phaseRandom: RoughRandom(seed: options.seed &+ 17)
            )
            let second = hachureLines(
                polygons: polygons,
                gap: gap,
                angleDegrees: options.hachureAngle + 90,
                phaseRandom: RoughRandom(seed: options.seed &+ 53)
            )
            let strokes = (first + second).map { RoughPath(points: $0, closed: false) }
            return ([], strokes, weight)

        case .zigzag:
            let lines = zigzagLines(
                polygons: polygons,
                gap: gap,
                angleDegrees: options.hachureAngle,
                phaseRandom: RoughRandom(seed: options.seed &+ 31)
            )
            return ([], lines.map { RoughPath(points: $0, closed: false) }, weight)
        }
    }

    /// Below this many lines a widened pattern no longer looks like one.
    public static let fewestSegments = 100

    /// The gap between fill lines, widened until the shape needs no more than
    /// `maximumSegments`. Nil when a plain fill has to do.
    private static func affordableGap(polygons: [[RoughPoint]], options: RoughOptions) -> Double? {
        let points = polygons.flatMap { $0 }
        guard options.fillStyle != .solid,
              let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max()
        else { return options.resolvedHachureGap }
        // No line, at any angle, is longer than this, and no more than this over
        // the gap fit next to each other.
        let diagonal = hypot(maxX - minX, maxY - minY)
        let area = (maxX - minX) * (maxY - minY)
        guard diagonal.isFinite, area.isFinite else { return nil }

        func segments(_ gap: Double) -> Double {
            let lines = diagonal / gap + 1
            switch options.fillStyle {
            case .solid, .hachure: return lines
            case .crossHatch: return lines * 2
            // One wave every 0.72 of a gap, and up to three cut ends for each line.
            case .zigzag: return lines * 3 + area / (gap * gap * 0.72)
            }
        }
        var gap = max(options.resolvedHachureGap, 1)
        guard segments(gap) > Double(options.maximumSegments) else { return gap }
        guard options.maximumSegments >= fewestSegments else { return nil }
        while segments(gap) > Double(options.maximumSegments) { gap *= 1.1 }
        return gap
    }

    private static func rotate(_ point: RoughPoint, radians: Double) -> RoughPoint {
        let c = cos(radians)
        let s = sin(radians)
        return RoughPoint(
            x: point.x * c - point.y * s,
            y: point.x * s + point.y * c
        )
    }

    private static func hachureLines(
        polygons: [[RoughPoint]],
        gap: Double,
        angleDegrees: Double,
        phaseRandom: RoughRandom
    ) -> [[RoughPoint]] {
        let spacing = max(gap, 0.5)
        let radians = angleDegrees * .pi / 180
        let inverse = -radians
        let rotated = polygons.map { polygon in
            polygon.map { rotate($0, radians: inverse) }
        }
        var random = phaseRandom
        let phase = 0.25 + random.next() * 0.5
        var result: [[RoughPoint]] = []

        for chord in scanlineChords(polygons: rotated, gap: spacing, phase: phase) {
            let a = rotate(chord.0, radians: radians)
            let b = rotate(chord.1, radians: radians)
            if a.distance(to: b) >= max(spacing * 0.08, 0.25) {
                result.append([a, b])
            }
        }
        return result
    }

    private static func zigzagLines(
        polygons: [[RoughPoint]],
        gap: Double,
        angleDegrees: Double,
        phaseRandom: RoughRandom
    ) -> [[RoughPoint]] {
        let spacing = max(gap, 1.0)
        let radians = angleDegrees * .pi / 180
        let inverse = -radians
        let rotated = polygons.map { polygon in
            polygon.map { rotate($0, radians: inverse) }
        }
        var random = phaseRandom
        let phase = 0.25 + random.next() * 0.5
        let amplitude = spacing * 0.32
        let step = max(spacing * 0.72, 1.0)
        var result: [[RoughPoint]] = []

        for chord in scanlineChords(polygons: rotated, gap: spacing, phase: phase) {
            let (start, end) = chord
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 1e-6 else { continue }
            let ux = dx / length
            let uy = dy / length
            let nx = -uy
            let ny = ux

            var wave: [RoughPoint] = []
            var distance = 0.0
            var swith = false
            // Ensure zigzag starts near the chord boundary.
            while distance <= length + 1e-9 {
                let offset = swith ? amplitude : -amplitude
                let clamped = min(distance, length)
                wave.append(
                    RoughPoint(
                        x: start.x + ux * clamped + nx * offset,
                        y: start.y + uy * clamped + ny * offset
                    )
                )
                distance += step
                swith.toggle()
            }

            // Clip every zigzag segment to the shape polygon(s) so the zigzag
            // never leaks outside the shape boundary.
            for index in 0..<(wave.count - 1) {
                let clipped = clipSegmentToPolygons(wave[index], wave[index + 1], polygons: rotated)
                for segment in clipped {
                    let a = rotate(segment.0, radians: radians)
                    let b = rotate(segment.1, radians: radians)
                    if a.distance(to: b) > 0.05 {
                        result.append([a, b])
                    }
                }
            }
        }
        return result
    }

    private static func scanlineChords(
        polygons: [[RoughPoint]],
        gap: Double,
        phase: Double
    ) -> [(RoughPoint, RoughPoint)] {
        guard let first = polygons.first?.first else { return [] }
        var minY = first.y
        var maxY = first.y
        for polygon in polygons {
            for point in polygon {
                if point.y < minY { minY = point.y }
                if point.y > maxY { maxY = point.y }
            }
        }
        guard maxY - minY > 1e-9 else { return [] }

        var chords: [(RoughPoint, RoughPoint)] = []
        let spacing = max(gap, 0.5)
        var y = minY + spacing * phase

        while y < maxY {
            var intersections: [Double] = []
            for polygon in polygons where polygon.count >= 3 {
                let count = polygon.count
                for index in 0..<count {
                    let a = polygon[index]
                    let b = polygon[(index + 1) % count]
                    let crosses = (a.y <= y && b.y > y) || (b.y <= y && a.y > y)
                    if crosses {
                        let t = (y - a.y) / (b.y - a.y)
                        intersections.append(a.x + t * (b.x - a.x))
                    }
                }
            }
            intersections.sort()
            if intersections.count >= 2 {
                var index = 0
                while index + 1 < intersections.count {
                    let x0 = intersections[index]
                    let x1 = intersections[index + 1]
                    if x1 - x0 > 0.15 {
                        chords.append(
                            (RoughPoint(x: x0, y: y), RoughPoint(x: x1, y: y))
                        )
                    }
                    index += 2
                }
            }
            y += spacing
        }
        return chords
    }

    static func pointInPolygons(_ point: RoughPoint, polygons: [[RoughPoint]]) -> Bool {
        var inside = false
        for polygon in polygons where polygon.count >= 3 {
            let count = polygon.count
            var j = count - 1
            for i in 0..<count {
                let a = polygon[i]
                let b = polygon[j]
                if (a.y > point.y) != (b.y > point.y) {
                    let x = (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x
                    if point.x < x {
                        inside.toggle()
                    }
                }
                j = i
            }
        }
        return inside
    }

    private static func clipSegmentToPolygons(
        _ start: RoughPoint,
        _ end: RoughPoint,
        polygons: [[RoughPoint]]
    ) -> [(RoughPoint, RoughPoint)] {
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard abs(dx) > 1e-12 || abs(dy) > 1e-12 else { return [] }

        var parameters: [Double] = [0, 1]
        for polygon in polygons where polygon.count >= 3 {
            let count = polygon.count
            for index in 0..<count {
                let a = polygon[index]
                let b = polygon[(index + 1) % count]
                let ex = b.x - a.x
                let ey = b.y - a.y
                let denominator = dx * ey - dy * ex
                if abs(denominator) < 1e-12 { continue }
                let t = ((a.x - start.x) * ey - (a.y - start.y) * ex) / denominator
                let u = ((a.x - start.x) * dy - (a.y - start.y) * dx) / denominator
                if t >= 0, t <= 1, u >= -1e-9, u <= 1 + 1e-9 {
                    parameters.append(t)
                }
            }
        }
        parameters.sort()
        var unique: [Double] = []
        for value in parameters {
            if let last = unique.last, abs(last - value) < 1e-9 { continue }
            unique.append(value)
        }

        var result: [(RoughPoint, RoughPoint)] = []
        for index in 0..<(unique.count - 1) {
            let t0 = unique[index]
            let t1 = unique[index + 1]
            guard t1 - t0 > 1e-9 else { continue }
            let midT = (t0 + t1) * 0.5
            let mid = RoughPoint(x: start.x + dx * midT, y: start.y + dy * midT)
            if pointInPolygons(mid, polygons: polygons) {
                let p0 = RoughPoint(x: start.x + dx * t0, y: start.y + dy * t0)
                let p1 = RoughPoint(x: start.x + dx * t1, y: start.y + dy * t1)
                result.append((p0, p1))
            }
        }
        return result
    }
}

// MARK: - Stroke styles

private enum StrokeStyler {
    static func apply(
        _ paths: [RoughPath], style: RoughStrokeStyle, strokeWidth: Double, maximumSegments: Int
    ) -> [RoughPath] {
        guard style != .solid else { return paths }
        let width = max(strokeWidth, 0.25)
        var dash: Double
        var gap: Double
        switch style {
        case .solid:
            return paths
        case .dashed:
            dash = max(width * 3.0, 2.0)
            gap = max(width * 2.5, 1.5)
        case .dotted:
            dash = max(width * 0.08, 0.01)
            gap = max(width * 2.4, 1.5)
        }

        let length = paths.reduce(0) { total, path in
            let ends = path.closed ? path.points.prefix(1) : []
            return total + zip(path.points, path.points.dropFirst() + ends).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        }
        let tooMany = length / (dash + gap) / Double(max(maximumSegments, 1))
        if !(tooMany <= 1) {
            guard maximumSegments >= RoughGenerator.fewestSegments, tooMany.isFinite else { return paths }
            // Dots stay dots. Only the space between them grows.
            if style == .dashed { dash *= tooMany }
            gap = gap * tooMany + (style == .dotted ? dash * tooMany : 0)
        }

        var result: [RoughPath] = []
        for path in paths {
            result.append(contentsOf: dashPath(path, dash: dash, gap: gap))
        }
        return result
    }

    private static func dashPath(_ path: RoughPath, dash: Double, gap: Double) -> [RoughPath] {
        guard path.points.count >= 2 else { return [path] }
        var segments: [(RoughPoint, RoughPoint)] = []
        for index in 0..<(path.points.count - 1) {
            segments.append((path.points[index], path.points[index + 1]))
        }
        if path.closed, let first = path.points.first, let last = path.points.last {
            segments.append((last, first))
        }

        var result: [RoughPath] = []
        var current: [RoughPoint] = []
        var drawing = true
        var remaining = dash
        var cursor = segments[0].0

        func flush() {
            if current.count >= 2 {
                result.append(RoughPath(points: current, closed: false))
            }
            current.removeAll(keepingCapacity: true)
        }

        for segment in segments {
            let start = segment.0
            let end = segment.1
            let length = start.distance(to: end)
            if length <= 1e-12 { continue }
            let direction = RoughPoint(
                x: (end.x - start.x) / length,
                y: (end.y - start.y) / length
            )
            var travelled = 0.0
            cursor = start
            while travelled < length - 1e-9 {
                let step = min(remaining, length - travelled)
                let next = RoughPoint(
                    x: cursor.x + direction.x * step,
                    y: cursor.y + direction.y * step
                )
                if drawing {
                    if current.isEmpty {
                        current.append(cursor)
                    }
                    current.append(next)
                }
                cursor = next
                travelled += step
                remaining -= step
                if remaining <= 1e-9 {
                    if drawing {
                        flush()
                    }
                    drawing.toggle()
                    remaining = drawing ? dash : gap
                    if drawing {
                        current.append(cursor)
                    }
                }
            }
        }
        flush()
        return result
    }
}
