import Foundation

// MARK: - Options

public enum FreehandEasing: String, Codable, CaseIterable, Hashable, Sendable {
    case linear
    case easeOutQuad
    case easeOutCubic
    case easeOutSine

    public func apply(_ t: Double) -> Double {
        switch self {
        case .linear:
            return t
        case .easeOutQuad:
            return t * (2 - t)
        case .easeOutCubic:
            let u = t - 1
            return u * u * u + 1
        case .easeOutSine:
            return sin(t * .pi / 2)
        }
    }
}

public enum FreehandTaper: Equatable, Sendable {
    case none
    case full
    case length(Double)
}

public struct FreehandCapOptions: Equatable, Sendable {
    public var cap: Bool
    public var taper: FreehandTaper
    public var easing: FreehandEasing

    public init(
        cap: Bool = true,
        taper: FreehandTaper = .none,
        easing: FreehandEasing = .easeOutQuad
    ) {
        self.cap = cap
        self.taper = taper
        self.easing = easing
    }

    public static let startDefault = FreehandCapOptions(
        cap: true,
        taper: .none,
        easing: .easeOutQuad
    )

    public static let endDefault = FreehandCapOptions(
        cap: true,
        taper: .none,
        easing: .easeOutCubic
    )
}

public struct FreehandOptions: Equatable, Sendable {
    public var size: Double
    public var thinning: Double
    public var smoothing: Double
    public var streamline: Double
    public var easing: FreehandEasing
    public var simulatePressure: Bool
    /// Optional additional velocity-based thinning applied to real pressure.
    /// `0` reproduces stock `perfect-freehand` behavior.
    public var velocityInfluence: Double
    public var last: Bool
    public var start: FreehandCapOptions
    public var end: FreehandCapOptions

    public init(
        size: Double = 16,
        thinning: Double = 0.5,
        smoothing: Double = 0.5,
        streamline: Double = 0.5,
        easing: FreehandEasing = .linear,
        simulatePressure: Bool = true,
        velocityInfluence: Double = 0,
        last: Bool = false,
        start: FreehandCapOptions = .startDefault,
        end: FreehandCapOptions = .endDefault
    ) {
        self.size = size
        self.thinning = thinning
        self.smoothing = smoothing
        self.streamline = streamline
        self.easing = easing
        self.simulatePressure = simulatePressure
        self.velocityInfluence = velocityInfluence
        self.last = last
        self.start = start
        self.end = end
    }
}

public struct FreehandPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var pressure: Double?

    public init(x: Double, y: Double, pressure: Double? = nil) {
        self.x = x
        self.y = y
        self.pressure = pressure
    }

    public init(_ strokePoint: StrokePoint) {
        self.x = strokePoint.x
        self.y = strokePoint.y
        self.pressure = strokePoint.pressure
    }
}

public struct FreehandStrokePoint: Equatable, Sendable {
    public var point: Point2D
    public var pressure: Double
    public var vector: Point2D
    public var distance: Double
    public var runningLength: Double
}

// MARK: - PerfectFreehand

/// A Swift port of Steve Ruiz's `perfect-freehand` algorithm
/// (`getStrokePoints` + `getStrokeOutlinePoints`), plus tuned profiles for
/// InkDraw's four pen styles.
public enum PerfectFreehand {
    private static let fixedPI = Double.pi + 0.0001
    private static let rateOfPressureChange = 0.275
    private static let startCapSegments = 13
    private static let endCapSegments = 29
    private static let cornerCapSegments = 13
    private static let endNoiseThreshold = 3.0
    private static let minStreamlineT = 0.15
    private static let streamlineTRange = 0.85
    private static let minRadius = 0.01
    private static let defaultFirstPressure = 0.25
    private static let defaultPressure = 0.5

    private struct RawPoint {
        var x: Double
        var y: Double
        var pressure: Double?
    }

    // MARK: Public API

    /// Returns the polygon outline (world-space points) for a stroke.
    public static func getStroke(
        _ points: [FreehandPoint],
        options: FreehandOptions = FreehandOptions()
    ) -> [Point2D] {
        guard points.count != 1 else {
            // A single-point tap is a dot: taper would collapse it to zero area.
            var dotOptions = options
            dotOptions.start.taper = .none
            dotOptions.end.taper = .none
            dotOptions.last = true
            let dotPoints = getStrokePoints(points, options: dotOptions)
            return getStrokeOutlinePoints(dotPoints, options: dotOptions)
        }
        return getStrokeOutlinePoints(getStrokePoints(points, options: options), options: options)
    }

    /// Convenience overload accepting sampled `StrokePoint`s.
    public static func getStroke(
        _ points: [StrokePoint],
        options: FreehandOptions = FreehandOptions()
    ) -> [Point2D] {
        getStroke(
            points.map { FreehandPoint(x: $0.x, y: $0.y, pressure: $0.pressure) },
            options: options
        )
    }

    /// Converts raw input samples into streamlined stroke points with pressure,
    /// direction vectors, step distances, and cumulative running length.
    public static func getStrokePoints(
        _ points: [FreehandPoint],
        options: FreehandOptions = FreehandOptions()
    ) -> [FreehandStrokePoint] {
        let streamline = options.streamline
        let size = options.size
        let isComplete = options.last

        guard !points.isEmpty else { return [] }

        let interpolation = minStreamlineT + (1 - streamline) * streamlineTRange

        var raw: [RawPoint] = points.map {
            RawPoint(x: $0.x, y: $0.y, pressure: $0.pressure ?? defaultPressure)
        }

        // Add interpolated points between two input points so tapered strokes
        // don't look dashed. Do not mutate the input.
        if raw.count == 2 {
            let last = raw[1]
            let first = raw[0]
            raw = [first]
            for index in 1..<5 {
                let t = Double(index) / 4.0
                raw.append(
                    RawPoint(
                        x: first.x + (last.x - first.x) * t,
                        y: first.y + (last.y - first.y) * t,
                        pressure: nil
                    )
                )
            }
        }

        // Add a second point at a 1pt offset for single-point taps.
        if raw.count == 1 {
            let first = raw[0]
            raw.append(RawPoint(x: first.x + 1, y: first.y + 1, pressure: first.pressure))
        }

        let firstPressure = validPressure(raw[0].pressure) ?? defaultFirstPressure

        var strokePoints: [FreehandStrokePoint] = [
            FreehandStrokePoint(
                point: Point2D(x: raw[0].x, y: raw[0].y),
                pressure: firstPressure,
                vector: Point2D(x: 1, y: 1),
                distance: 0,
                runningLength: 0
            ),
        ]

        var hasReachedMinimumLength = false
        var runningLength = 0.0
        var previous = strokePoints[0]
        let maxIndex = raw.count - 1

        for index in 1..<raw.count {
            let current = raw[index]
            let point: Point2D
            if isComplete && index == maxIndex {
                point = Point2D(x: current.x, y: current.y)
            } else {
                point = Point2D(
                    x: previous.point.x + (current.x - previous.point.x) * interpolation,
                    y: previous.point.y + (current.y - previous.point.y) * interpolation
                )
            }

            if previous.point.x == point.x && previous.point.y == point.y {
                continue
            }

            let distance = point.distance(to: previous.point)
            runningLength += distance

            if index < maxIndex && !hasReachedMinimumLength {
                if runningLength < size { continue }
                hasReachedMinimumLength = true
            }

            let vector = (previous.point - point).normalized
            let pressure = validPressure(current.pressure) ?? defaultPressure
            previous = FreehandStrokePoint(
                point: point,
                pressure: pressure,
                vector: vector,
                distance: distance,
                runningLength: runningLength
            )
            strokePoints.append(previous)
        }

        strokePoints[0].vector = strokePoints.count > 1 ? strokePoints[1].vector : .zero
        return strokePoints
    }

    /// Convenience overload accepting sampled `StrokePoint`s.
    public static func getStrokePoints(
        _ points: [StrokePoint],
        options: FreehandOptions = FreehandOptions()
    ) -> [FreehandStrokePoint] {
        getStrokePoints(
            points.map { FreehandPoint(x: $0.x, y: $0.y, pressure: $0.pressure) },
            options: options
        )
    }

    /// Builds the closed flow outline polygon around streamlined stroke points.
    public static func getStrokeOutlinePoints(
        _ points: [FreehandStrokePoint],
        options: FreehandOptions = FreehandOptions()
    ) -> [Point2D] {
        let size = options.size
        guard !points.isEmpty, size > 0 else { return [] }

        let totalLength = points[points.count - 1].runningLength
        let taperStart = computeTaperDistance(options.start.taper, size: size, totalLength: totalLength)
        let taperEnd = computeTaperDistance(options.end.taper, size: size, totalLength: totalLength)
        let minDistance = pow(size * options.smoothing, 2)

        var leftPts: [Point2D] = []
        var rightPts: [Point2D] = []

        var previousPressure = computeInitialPressure(
            points: points,
            shouldSimulatePressure: options.simulatePressure,
            size: size
        )

        var radius = getStrokeRadius(
            size: size,
            thinning: options.thinning,
            pressure: points[points.count - 1].pressure,
            easing: options.easing
        )
        var firstRadius: Double?

        var previousVector = points[0].vector
        var previousLeftPoint = points[0].point
        var previousRightPoint = previousLeftPoint
        var tempLeftPoint = previousLeftPoint
        var tempRightPoint = previousRightPoint
        var isPreviousPointSharpCorner = false

        for index in 0..<points.count {
            var pressure = points[index].pressure
            let point = points[index].point
            let vector = points[index].vector
            let distance = points[index].distance
            let runningLength = points[index].runningLength
            let isLastPoint = index == points.count - 1

            // Removes noise from the end of the line.
            if !isLastPoint && totalLength - runningLength < endNoiseThreshold {
                continue
            }

            if options.thinning != 0 {
                if options.simulatePressure {
                    pressure = simulatePressure(
                        previousPressure: previousPressure,
                        distance: distance,
                        size: size
                    )
                } else if options.velocityInfluence > 0 {
                    let speed = min(1, distance / max(size, 1e-6))
                    let influence = min(1, max(0, options.velocityInfluence))
                    pressure = max(0, pressure * (1 - influence * speed))
                }
                radius = getStrokeRadius(
                    size: size,
                    thinning: options.thinning,
                    pressure: pressure,
                    easing: options.easing
                )
            } else {
                radius = size / 2
            }

            if firstRadius == nil {
                firstRadius = radius
            }

            let taperStartStrength = runningLength < taperStart
                ? options.start.easing.apply(runningLength / taperStart)
                : 1
            let taperEndStrength = totalLength - runningLength < taperEnd
                ? options.end.easing.apply((totalLength - runningLength) / taperEnd)
                : 1
            radius = max(
                minRadius,
                radius * min(taperStartStrength, taperEndStrength)
            )

            let nextVector = (!isLastPoint ? points[index + 1] : points[index]).vector
            let nextDot = !isLastPoint ? vector.dot(nextVector) : 1.0
            let previousDot = vector.dot(previousVector)

            let isPointSharpCorner = previousDot < 0 && !isPreviousPointSharpCorner
            let isNextPointSharpCorner = nextDot < 0

            if isPointSharpCorner || isNextPointSharpCorner {
                let offset = previousVector.perpendicular * radius
                for stepIndex in 0...cornerCapSegments {
                    let t = Double(stepIndex) / Double(cornerCapSegments)
                    let left = (point - offset).rotated(around: point, radians: fixedPI * t)
                    tempLeftPoint = left
                    leftPts.append(left)

                    let right = (point + offset).rotated(around: point, radians: fixedPI * -t)
                    tempRightPoint = right
                    rightPts.append(right)
                }
                previousLeftPoint = tempLeftPoint
                previousRightPoint = tempRightPoint
                if isNextPointSharpCorner {
                    isPreviousPointSharpCorner = true
                }
                continue
            }

            isPreviousPointSharpCorner = false

            if isLastPoint {
                let offset = vector.perpendicular * radius
                leftPts.append(point - offset)
                rightPts.append(point + offset)
                continue
            }

            let interpolated = lerp(nextVector, vector, nextDot)
            let offset = interpolated.perpendicular * radius

            tempLeftPoint = point - offset
            if index <= 1 || previousLeftPoint.distanceSquared(to: tempLeftPoint) > minDistance {
                leftPts.append(tempLeftPoint)
                previousLeftPoint = tempLeftPoint
            }

            tempRightPoint = point + offset
            if index <= 1 || previousRightPoint.distanceSquared(to: tempRightPoint) > minDistance {
                rightPts.append(tempRightPoint)
                previousRightPoint = tempRightPoint
            }

            previousPressure = pressure
            previousVector = vector
        }

        let firstPoint = points[0].point
        let lastPoint: Point2D = points.count > 1
            ? points[points.count - 1].point
            : points[0].point + Point2D(x: 1, y: 1)

        var startCap: [Point2D] = []
        var endCap: [Point2D] = []

        if points.count == 1 {
            if (taperStart == 0 && taperEnd == 0) || options.last {
                return drawDot(center: firstPoint, radius: firstRadius ?? radius)
            }
        } else {
            if taperStart != 0 || (taperEnd != 0 && points.count == 1) {
                // Tapered start: no cap.
            } else if options.start.cap {
                startCap.append(
                    contentsOf: drawRoundStartCap(
                        center: firstPoint,
                        rightPoint: rightPts[0],
                        segments: startCapSegments
                    )
                )
            } else {
                startCap.append(
                    contentsOf: drawFlatStartCap(
                        center: firstPoint,
                        leftPoint: leftPts[0],
                        rightPoint: rightPts[0]
                    )
                )
            }

            let direction = (-points[points.count - 1].vector).perpendicular
            if taperEnd != 0 || (taperStart != 0 && points.count == 1) {
                endCap.append(lastPoint)
            } else if options.end.cap {
                endCap.append(
                    contentsOf: drawRoundEndCap(
                        center: lastPoint,
                        direction: direction,
                        radius: radius,
                        segments: endCapSegments
                    )
                )
            } else {
                endCap.append(
                    contentsOf: drawFlatEndCap(
                        center: lastPoint,
                        direction: direction,
                        radius: radius
                    )
                )
            }
        }

        var outline: [Point2D] = []
        outline.reserveCapacity(leftPts.count + endCap.count + rightPts.count + startCap.count)
        outline.append(contentsOf: leftPts)
        outline.append(contentsOf: endCap)
        outline.append(contentsOf: rightPts.reversed())
        outline.append(contentsOf: startCap)
        return outline
    }

    // MARK: - Pen style profiles

    /// Tuned freehand parameters for each pen style.
    public static func profile(for style: PenStyle, width: Double) -> FreehandOptions {
        let size = max(width, 0.5)
        switch style {
        case .ballpoint:
            // Crisp, subtle pressure modulation with clean round caps.
            return FreehandOptions(
                size: size,
                thinning: 0.22,
                smoothing: 0.35,
                streamline: 0.5,
                easing: .linear,
                simulatePressure: false,
                velocityInfluence: 0,
                last: true,
                start: FreehandCapOptions(cap: true, taper: .none, easing: .easeOutQuad),
                end: FreehandCapOptions(cap: true, taper: .none, easing: .easeOutCubic)
            )
        case .fountain:
            // Noticeable pressure + velocity-based nib thinning, tapered ends.
            let taper = min(max(size * 6.0, 14.0), 36.0)
            return FreehandOptions(
                size: size * 1.15,
                thinning: 0.72,
                smoothing: 0.5,
                streamline: 0.6,
                easing: .linear,
                simulatePressure: false,
                velocityInfluence: 0.28,
                last: true,
                start: FreehandCapOptions(cap: true, taper: .length(taper), easing: .easeOutQuad),
                end: FreehandCapOptions(cap: true, taper: .length(taper), easing: .easeOutCubic)
            )
        case .brush:
            // Wide dynamic pressure range with smooth thinning.
            return FreehandOptions(
                size: size * 1.1,
                thinning: 0.88,
                smoothing: 0.55,
                streamline: 0.55,
                easing: .linear,
                simulatePressure: false,
                velocityInfluence: 0.18,
                last: true,
                start: FreehandCapOptions(cap: true, taper: .length(size * 1.5), easing: .easeOutQuad),
                end: FreehandCapOptions(cap: true, taper: .length(size * 1.5), easing: .easeOutCubic)
            )
        case .highlighter:
            // Flat, constant-width ribbon with squared ends, rendered under ink.
            return FreehandOptions(
                size: size,
                thinning: 0,
                smoothing: 0.25,
                streamline: 0.45,
                easing: .linear,
                simulatePressure: false,
                velocityInfluence: 0,
                last: true,
                start: FreehandCapOptions(cap: false, taper: .none, easing: .easeOutQuad),
                end: FreehandCapOptions(cap: false, taper: .none, easing: .easeOutCubic)
            )
        }
    }

    /// Convenience: outline polygon for a stroke's sampled points using the
    /// tuned profile for its pen style.
    public static func outline(
        for style: PenStyle,
        points: [StrokePoint],
        width: Double,
        isComplete: Bool = true
    ) -> [Point2D] {
        var options = profile(for: style, width: width)
        options.last = isComplete
        return getStroke(points, options: options)
    }

    // MARK: - Core math

    public static func getStrokeRadius(
        size: Double,
        thinning: Double,
        pressure: Double,
        easing: FreehandEasing = .linear
    ) -> Double {
        size * easing.apply(0.5 - thinning * (0.5 - pressure))
    }

    public static func simulatePressure(
        previousPressure: Double,
        distance: Double,
        size: Double
    ) -> Double {
        let speed = min(1, distance / size)
        let rate = min(1, 1 - speed)
        return min(
            1,
            previousPressure + (rate - previousPressure) * (speed * rateOfPressureChange)
        )
    }

    private static func validPressure(_ pressure: Double?) -> Double? {
        guard let pressure, pressure >= 0 else { return nil }
        return pressure
    }

    private static func computeTaperDistance(
        _ taper: FreehandTaper,
        size: Double,
        totalLength: Double
    ) -> Double {
        switch taper {
        case .none:
            return 0
        case .full:
            return max(size, totalLength)
        case .length(let value):
            return max(0, value)
        }
    }

    private static func computeInitialPressure(
        points: [FreehandStrokePoint],
        shouldSimulatePressure: Bool,
        size: Double
    ) -> Double {
        var accumulator = points[0].pressure
        for point in points.prefix(10) {
            var pressure = point.pressure
            if shouldSimulatePressure {
                pressure = simulatePressure(
                    previousPressure: accumulator,
                    distance: point.distance,
                    size: size
                )
            }
            accumulator = (accumulator + pressure) / 2
        }
        return accumulator
    }

    private static func lerp(_ a: Point2D, _ b: Point2D, _ t: Double) -> Point2D {
        Point2D(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    // MARK: - Cap generators

    private static func drawDot(center: Point2D, radius: Double) -> [Point2D] {
        let offsetPoint = center + Point2D(x: 1, y: 1)
        let direction = (center - offsetPoint).perpendicular.normalized
        let start = center + direction * (-radius)
        var points: [Point2D] = []
        points.reserveCapacity(startCapSegments)
        for index in 1...startCapSegments {
            let t = Double(index) / Double(startCapSegments)
            points.append(start.rotated(around: center, radians: fixedPI * 2 * t))
        }
        return points
    }

    private static func drawRoundStartCap(
        center: Point2D,
        rightPoint: Point2D,
        segments: Int
    ) -> [Point2D] {
        var cap: [Point2D] = []
        cap.reserveCapacity(segments)
        for index in 1...segments {
            let t = Double(index) / Double(segments)
            cap.append(rightPoint.rotated(around: center, radians: fixedPI * t))
        }
        return cap
    }

    private static func drawFlatStartCap(
        center: Point2D,
        leftPoint: Point2D,
        rightPoint: Point2D
    ) -> [Point2D] {
        let cornersVector = leftPoint - rightPoint
        let offsetA = cornersVector * 0.5
        let offsetB = cornersVector * 0.51
        return [
            center - offsetA,
            center - offsetB,
            center + offsetB,
            center + offsetA,
        ]
    }

    private static func drawRoundEndCap(
        center: Point2D,
        direction: Point2D,
        radius: Double,
        segments: Int
    ) -> [Point2D] {
        let start = center + direction * radius
        var cap: [Point2D] = []
        cap.reserveCapacity(segments - 1)
        for index in 1..<segments {
            let t = Double(index) / Double(segments)
            cap.append(start.rotated(around: center, radians: fixedPI * 3 * t))
        }
        return cap
    }

    private static func drawFlatEndCap(
        center: Point2D,
        direction: Point2D,
        radius: Double
    ) -> [Point2D] {
        [
            center + direction * radius,
            center + direction * (radius * 0.99),
            center - direction * (radius * 0.99),
            center - direction * radius,
        ]
    }
}
