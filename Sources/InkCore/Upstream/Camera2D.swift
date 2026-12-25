import Foundation

/// Infinite 2D pan/zoom camera.
///
/// Screen coordinates are UIKit points (origin top-left, y down). World coordinates
/// are the infinite canvas space. The transform is:
///
///     screen = world * zoom + offset
///     world  = (screen - offset) / zoom
///
/// Zoom is always clamped to `minZoom...maxZoom`.
public struct Camera2D: Codable, Hashable, Sendable {
    public static let minZoom: Double = 0.05
    public static let maxZoom: Double = 20.0

    /// Screen-space translation in points.
    public var offset: Point2D

    private var zoomValue: Double

    /// Current magnification, always clamped to `0.05...20.0`.
    public var zoom: Double {
        get { zoomValue }
        set { zoomValue = Self.clampZoom(newValue) }
    }

    public init(offset: Point2D = .zero, zoom: Double = 1.0) {
        self.offset = offset
        self.zoomValue = Self.clampZoom(zoom)
    }

    private enum CodingKeys: String, CodingKey {
        case offset
        case zoom
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let offset = try container.decode(Point2D.self, forKey: .offset)
        let zoom = try container.decode(Double.self, forKey: .zoom)
        self.init(offset: offset, zoom: zoom)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(offset, forKey: .offset)
        try container.encode(zoomValue, forKey: .zoom)
    }

    public static func clampZoom(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(maxZoom, max(minZoom, value))
    }

    // MARK: - Transform

    public func worldToScreen(_ world: Point2D) -> Point2D {
        Point2D(
            x: world.x * zoom + offset.x,
            y: world.y * zoom + offset.y
        )
    }

    public func worldToScreen(x: Double, y: Double) -> Point2D {
        worldToScreen(Point2D(x: x, y: y))
    }

    public func screenToWorld(_ screen: Point2D) -> Point2D {
        Point2D(
            x: (screen.x - offset.x) / zoom,
            y: (screen.y - offset.y) / zoom
        )
    }

    public func screenToWorld(x: Double, y: Double) -> Point2D {
        screenToWorld(Point2D(x: x, y: y))
    }

    /// World-space rectangle currently visible in a viewport of `screenSize` points.
    public func visibleWorldRect(screenSize: Point2D) -> Rect2D {
        let topLeft = screenToWorld(.zero)
        let bottomRight = screenToWorld(screenSize)
        return Rect2D(
            x: topLeft.x,
            y: topLeft.y,
            width: bottomRight.x - topLeft.x,
            height: bottomRight.y - topLeft.y
        )
    }

    public func visibleWorldRect(width: Double, height: Double) -> Rect2D {
        visibleWorldRect(screenSize: Point2D(x: width, y: height))
    }

    // MARK: - Mutation

    public mutating func pan(by screenDelta: Point2D) {
        offset = Point2D(x: offset.x + screenDelta.x, y: offset.y + screenDelta.y)
    }

    /// Sets an absolute zoom while keeping the world point under `screenPoint`
    /// fixed on screen (pinch focal point).
    public mutating func setZoom(_ newZoom: Double, about screenPoint: Point2D) {
        let focalWorld = screenToWorld(screenPoint)
        let clamped = Self.clampZoom(newZoom)
        zoomValue = clamped
        offset = Point2D(
            x: screenPoint.x - focalWorld.x * clamped,
            y: screenPoint.y - focalWorld.y * clamped
        )
    }

    /// Multiplies zoom by `scaleFactor` about a screen-space focal point.
    public mutating func zoom(by scaleFactor: Double, about screenPoint: Point2D) {
        guard scaleFactor.isFinite, scaleFactor > 0 else { return }
        setZoom(zoomValue * scaleFactor, about: screenPoint)
    }

    /// Fits `worldRect` inside a viewport of `screenSize` with padding and centers it.
    public mutating func fit(_ worldRect: Rect2D, in screenSize: Point2D, padding: Double = 24) {
        let availableWidth = max(screenSize.x - padding * 2, 1)
        let availableHeight = max(screenSize.y - padding * 2, 1)
        let rectWidth = max(worldRect.width, 1e-6)
        let rectHeight = max(worldRect.height, 1e-6)
        let fitZoom = Self.clampZoom(min(availableWidth / rectWidth, availableHeight / rectHeight))
        let center = worldRect.center
        zoomValue = fitZoom
        offset = Point2D(
            x: screenSize.x * 0.5 - center.x * fitZoom,
            y: screenSize.y * 0.5 - center.y * fitZoom
        )
    }
}
