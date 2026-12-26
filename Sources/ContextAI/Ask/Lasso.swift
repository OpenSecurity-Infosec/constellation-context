import Foundation

/// A point of a drawn loop, in whatever units the drawer uses (a board's own).
public struct LassoPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// An upright box.
public struct LassoBox: Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var midX: Double { (minX + maxX) / 2 }
    public var midY: Double { (minY + maxY) / 2 }

    public func intersects(_ other: LassoBox) -> Bool {
        minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY
    }
}

/// What a person drew round something: a closed loop. It says which boxes are
/// in it, and it is pure: no view, no board.
public struct Lasso: Equatable, Sendable {
    /// A loop longer than this is thinned, so a very long drag costs nothing.
    public static let maximumPoints = 600
    /// A loop whose box is smaller than this on a side is a click, not a loop.
    public static let minimumSide = 12.0

    public let points: [LassoPoint]
    public let box: LassoBox

    /// Nil for a loop that is a click, a line, or holds a number that is not.
    public init?(points drawn: [LassoPoint]) {
        guard drawn.count >= 3, drawn.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var points = drawn
        if points.count > Self.maximumPoints {
            let step = Double(points.count - 1) / Double(Self.maximumPoints - 1)
            points = (0..<Self.maximumPoints).map { drawn[min(Int((Double($0) * step).rounded()), drawn.count - 1)] }
        }
        let xs = points.map(\.x), ys = points.map(\.y)
        let box = LassoBox(minX: xs.min() ?? 0, minY: ys.min() ?? 0, maxX: xs.max() ?? 0, maxY: ys.max() ?? 0)
        guard box.width >= Self.minimumSide, box.height >= Self.minimumSide else { return nil }
        self.points = points
        self.box = box
    }

    /// Whether a point is inside the loop. The loop closes itself.
    public func contains(x: Double, y: Double) -> Bool {
        guard x >= box.minX, x <= box.maxX, y >= box.minY, y <= box.maxY else { return false }
        var inside = false
        var previous = points[points.count - 1]
        for point in points {
            if (point.y > y) != (previous.y > y), x < (previous.x - point.x) * (y - point.y) / (previous.y - point.y) + point.x {
                inside.toggle()
            }
            previous = point
        }
        return inside
    }

    /// Whether a box has any part inside the loop: a corner of it, its middle
    /// or a point of the loop lies in the other. A shape that the loop crosses
    /// without any of these (a long thin line through a small loop) is missed;
    /// the picture still shows it.
    public func touches(_ other: LassoBox) -> Bool {
        guard other.intersects(box) else { return false }
        if contains(x: other.midX, y: other.midY) { return true }
        for (x, y) in [(other.minX, other.minY), (other.maxX, other.minY), (other.maxX, other.maxY), (other.minX, other.maxY)]
        where contains(x: x, y: y) {
            return true
        }
        return points.contains { $0.x >= other.minX && $0.x <= other.maxX && $0.y >= other.minY && $0.y <= other.maxY }
    }
}
