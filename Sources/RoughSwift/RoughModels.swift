import Foundation

public struct RoughPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = RoughPoint(x: 0, y: 0)

    public func distance(to other: RoughPoint) -> Double {
        hypot(x - other.x, y - other.y)
    }
}

public enum RoughFillStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case hachure
    case crossHatch = "cross-hatch"
    case solid
    case zigzag
}

public enum RoughStrokeStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case solid
    case dashed
    case dotted
}

public struct RoughOptions: Codable, Equatable, Sendable {
    public var seed: UInt32
    public var roughness: Double
    public var bowing: Double
    public var strokeWidth: Double
    public var strokeStyle: RoughStrokeStyle
    public var fillStyle: RoughFillStyle
    public var fillWeight: Double?
    public var hachureAngle: Double
    public var hachureGap: Double?
    public var maxRandomnessOffset: Double
    public var curveStepCount: Double
    public var curveFitting: Double
    public var disableMultiStroke: Bool
    /// About how many fill lines, and how many dashes, one shape may get. Past
    /// it they are spaced wider, so a huge shape cannot take for ever or fill
    /// memory. When fewer than `RoughGenerator.fewestSegments` are allowed, a
    /// shape that needs more gets a plain fill and a plain line.
    public var maximumSegments: Int

    public init(
        seed: UInt32 = 1,
        roughness: Double = 1,
        bowing: Double = 1,
        strokeWidth: Double = 1,
        strokeStyle: RoughStrokeStyle = .solid,
        fillStyle: RoughFillStyle = .hachure,
        fillWeight: Double? = nil,
        hachureAngle: Double = -41,
        hachureGap: Double? = nil,
        maxRandomnessOffset: Double = 2,
        curveStepCount: Double = 9,
        curveFitting: Double = 0.95,
        disableMultiStroke: Bool = false,
        maximumSegments: Int = 20_000
    ) {
        self.seed = seed
        self.roughness = max(0, roughness)
        self.bowing = bowing
        self.strokeWidth = max(0.01, strokeWidth)
        self.strokeStyle = strokeStyle
        self.fillStyle = fillStyle
        self.fillWeight = fillWeight
        self.hachureAngle = hachureAngle
        self.hachureGap = hachureGap
        self.maxRandomnessOffset = max(0, maxRandomnessOffset)
        self.curveStepCount = max(2, curveStepCount)
        self.curveFitting = curveFitting
        self.disableMultiStroke = disableMultiStroke
        self.maximumSegments = maximumSegments
    }

    public var resolvedFillWeight: Double {
        if let fillWeight, fillWeight > 0 { return fillWeight }
        return max(0.5, strokeWidth * 0.5)
    }

    public var resolvedHachureGap: Double {
        if let hachureGap, hachureGap > 0 { return hachureGap }
        return max(2, resolvedFillWeight * 4)
    }
}

/// A generated vector polyline. Dashed/dotted styles are split into separate
/// open paths during generation so every consumer (Metal, CoreGraphics, SVG)
/// gets identical, resolution-independent dash geometry.
public struct RoughPath: Codable, Hashable, Sendable {
    public var points: [RoughPoint]
    public var closed: Bool

    public init(points: [RoughPoint], closed: Bool = false) {
        self.points = points
        self.closed = closed
    }
}

/// Complete deterministic output of one rough geometry generation pass.
public struct RoughOpSet: Codable, Hashable, Sendable {
    /// Outline strokes in the element's stroke color.
    public var strokePaths: [RoughPath]
    /// Solid fill polygons (only populated for `.solid` fill style).
    public var fillPolygons: [[RoughPoint]]
    /// Hachure / cross-hatch / zigzag fill strokes in the element's fill color.
    public var fillStrokes: [RoughPath]
    /// Resolved stroke width used for fill strokes (hachure lines etc.).
    public var fillWeight: Double

    public init(
        strokePaths: [RoughPath] = [],
        fillPolygons: [[RoughPoint]] = [],
        fillStrokes: [RoughPath] = [],
        fillWeight: Double = 1
    ) {
        self.strokePaths = strokePaths
        self.fillPolygons = fillPolygons
        self.fillStrokes = fillStrokes
        self.fillWeight = fillWeight
    }

    public var isEmpty: Bool {
        strokePaths.isEmpty && fillPolygons.isEmpty && fillStrokes.isEmpty
    }
}

/// A shape description consumed by `RoughGenerator`.
public enum RoughShape: Equatable, Sendable {
    case rectangle(x: Double, y: Double, width: Double, height: Double, cornerRadius: Double = 0)
    case diamond(x: Double, y: Double, width: Double, height: Double)
    case ellipse(x: Double, y: Double, width: Double, height: Double)
    case triangle(x: Double, y: Double, width: Double, height: Double)
    case line(x1: Double, y1: Double, x2: Double, y2: Double)
    case linearPath([RoughPoint], closed: Bool = false)
    case curve([RoughPoint])
}

/// A rough drawable bundles a shape with its options and generates a `RoughOpSet`.
public struct RoughDrawable: Equatable, Sendable {
    public var shape: RoughShape
    public var options: RoughOptions

    public init(shape: RoughShape, options: RoughOptions = RoughOptions()) {
        self.shape = shape
        self.options = options
    }

    public func generate() -> RoughOpSet {
        RoughGenerator.generate(shape, options: options)
    }
}
