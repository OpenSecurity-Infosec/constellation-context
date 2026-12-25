import Foundation

// MARK: - JSONValue

/// A Codable, Equatable representation of arbitrary JSON used for forward-compatible
/// element metadata (`customData`) and unknown document fields.
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// Text is compared byte for byte. Swift counts `é` in one code point and
    /// in two as equal, and a change from one to the other would not be saved.
    public static func == (first: JSONValue, second: JSONValue) -> Bool {
        switch (first, second) {
        case (.null, .null): return true
        case (.bool(let first), .bool(let second)): return first == second
        case (.number(let first), .number(let second)): return first == second
        case (.string(let first), .string(let second)): return ExactText(first) == ExactText(second)
        case (.array(let first), .array(let second)): return first == second
        case (.object(let first), .object(let second)):
            return first.count == second.count && first.allSatisfy { key, value in
                guard let index = second.index(forKey: key) else { return false }
                return ExactText(second[index].key) == ExactText(key) && second[index].value == value
            }
        default: return false
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .number(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
            return
        }
        if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Unsupported JSON value"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        get {
            guard case .object(let object) = self else { return nil }
            return object[key]
        }
        set {
            guard case .object(var object) = self else {
                if let newValue {
                    self = .object([key: newValue])
                }
                return
            }
            object[key] = newValue
            self = .object(object)
        }
    }
}

extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .number(value) }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        var object: [String: JSONValue] = [:]
        for (key, value) in elements {
            object[key] = value
        }
        self = .object(object)
    }
}

extension Int {
    /// `Int(_: Double)` stops the app for a number outside its range, and a
    /// drawing file can hold any number. This keeps the nearest value instead.
    init(clamped value: Double) {
        self = Int(exactly: value.rounded(.towardZero)) ?? (value > 0 ? .max : value < 0 ? .min : 0)
    }
}

// MARK: - Geometry primitives

public struct Point2D: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Point2D(x: 0, y: 0)

    public var lengthSquared: Double { x * x + y * y }
    public var length: Double { hypot(x, y) }

    public var normalized: Point2D {
        let length = self.length
        guard length > 0, length.isFinite else { return .zero }
        return Point2D(x: x / length, y: y / length)
    }

    /// Perpendicular rotation matching `perfect-freehand`'s `per()`: `(y, -x)`.
    public var perpendicular: Point2D { Point2D(x: y, y: -x) }

    public func distance(to other: Point2D) -> Double {
        hypot(x - other.x, y - other.y)
    }

    public func distanceSquared(to other: Point2D) -> Double {
        let dx = x - other.x
        let dy = y - other.y
        return dx * dx + dy * dy
    }

    public func dot(_ other: Point2D) -> Double {
        x * other.x + y * other.y
    }

    public func cross(_ other: Point2D) -> Double {
        x * other.y - y * other.x
    }

    public func rotated(around center: Point2D, radians: Double) -> Point2D {
        let s = sin(radians)
        let c = cos(radians)
        let px = x - center.x
        let py = y - center.y
        return Point2D(
            x: px * c - py * s + center.x,
            y: px * s + py * c + center.y
        )
    }

    public static func + (lhs: Point2D, rhs: Point2D) -> Point2D {
        Point2D(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: Point2D, rhs: Point2D) -> Point2D {
        Point2D(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func * (lhs: Point2D, rhs: Double) -> Point2D {
        Point2D(x: lhs.x * rhs, y: lhs.y * rhs)
    }

    public static func * (lhs: Double, rhs: Point2D) -> Point2D {
        Point2D(x: lhs * rhs.x, y: lhs * rhs.y)
    }

    public static func / (lhs: Point2D, rhs: Double) -> Point2D {
        Point2D(x: lhs.x / rhs, y: lhs.y / rhs)
    }

    public static prefix func - (value: Point2D) -> Point2D {
        Point2D(x: -value.x, y: -value.y)
    }
}

public struct Rect2D: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let zero = Rect2D(x: 0, y: 0, width: 0, height: 0)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }
    public var center: Point2D { Point2D(x: midX, y: midY) }
    public var area: Double { max(0, width) * max(0, height) }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func contains(_ point: Point2D) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    public func contains(_ rect: Rect2D) -> Bool {
        rect.minX >= minX && rect.maxX <= maxX && rect.minY >= minY && rect.maxY <= maxY
    }

    public func intersects(_ other: Rect2D) -> Bool {
        minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY
    }

    public func union(_ other: Rect2D) -> Rect2D {
        let minX = min(self.minX, other.minX)
        let minY = min(self.minY, other.minY)
        let maxX = max(self.maxX, other.maxX)
        let maxY = max(self.maxY, other.maxY)
        return Rect2D(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public func expanded(by amount: Double) -> Rect2D {
        Rect2D(
            x: x - amount,
            y: y - amount,
            width: width + amount * 2,
            height: height + amount * 2
        )
    }

    public func expanded(left: Double, right: Double, top: Double, bottom: Double) -> Rect2D {
        Rect2D(
            x: x - left,
            y: y - top,
            width: width + left + right,
            height: height + top + bottom
        )
    }

    public func translated(by delta: Point2D) -> Rect2D {
        Rect2D(x: x + delta.x, y: y + delta.y, width: width, height: height)
    }

    /// Bounding rectangle of a non-empty point collection. Returns `.zero` for empty input.
    public static func bounding(_ points: [Point2D]) -> Rect2D {
        guard let first = points.first else { return .zero }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for point in points.dropFirst() {
            if point.x < minX { minX = point.x }
            if point.x > maxX { maxX = point.x }
            if point.y < minY { minY = point.y }
            if point.y > maxY { maxY = point.y }
        }
        return Rect2D(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

// MARK: - Stroke inputs

/// A sampled input point for freehand ink. Coordinates are in the owning Element's
/// parent (world) space unless stored as part of a `StrokeElement`'s local points.
public struct StrokePoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var pressure: Double
    public var tiltX: Double
    public var tiltY: Double
    public var timestamp: Double

    public init(
        x: Double,
        y: Double,
        pressure: Double = 0.5,
        tiltX: Double = 0,
        tiltY: Double = 0,
        timestamp: Double = 0
    ) {
        self.x = x
        self.y = y
        self.pressure = pressure
        self.tiltX = tiltX
        self.tiltY = tiltY
        self.timestamp = timestamp
    }

    public init(
        point: Point2D,
        pressure: Double = 0.5,
        tiltX: Double = 0,
        tiltY: Double = 0,
        timestamp: Double = 0
    ) {
        self.init(
            x: point.x,
            y: point.y,
            pressure: pressure,
            tiltX: tiltX,
            tiltY: tiltY,
            timestamp: timestamp
        )
    }

    public var point: Point2D {
        get { Point2D(x: x, y: y) }
        set {
            x = newValue.x
            y = newValue.y
        }
    }

    public func translated(by delta: Point2D) -> StrokePoint {
        StrokePoint(
            x: x + delta.x,
            y: y + delta.y,
            pressure: pressure,
            tiltX: tiltX,
            tiltY: tiltY,
            timestamp: timestamp
        )
    }
}

// MARK: - Pen and eraser tools

public enum PenStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case ballpoint
    case fountain
    case brush
    case highlighter

    /// Highlighters render in a dedicated under-ink pass (ADR-0004).
    public var isUnderInk: Bool { self == .highlighter }

    public var defaultOpacity: Double { self == .highlighter ? 0.35 : 1.0 }

    public var displayName: String {
        switch self {
        case .ballpoint: return "Ballpoint"
        case .fountain: return "Fountain"
        case .brush: return "Brush"
        case .highlighter: return "Highlighter"
        }
    }
}

public struct PenPreset: Codable, Hashable, Sendable {
    public var style: PenStyle
    public var colorHex: String
    public var width: Double
    public var opacity: Double

    public init(style: PenStyle, colorHex: String, width: Double, opacity: Double? = nil) {
        self.style = style
        self.colorHex = colorHex
        self.width = width
        self.opacity = opacity ?? style.defaultOpacity
    }
}

public struct EraserMode: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case stroke
        case precision

        public var displayName: String {
            switch self {
            case .stroke: return "Stroke"
            case .precision: return "Precision"
            }
        }
    }

    public var kind: Kind
    public var highlighterOnly: Bool

    public init(kind: Kind = .stroke, highlighterOnly: Bool = false) {
        self.kind = kind
        self.highlighterOnly = highlighterOnly
    }

    public static let stroke = EraserMode(kind: .stroke)
    public static let precision = EraserMode(kind: .precision)
}

// MARK: - Shared element metadata

public enum ShapeKind: String, Codable, CaseIterable, Hashable, Sendable {
    case rectangle
    case diamond
    case ellipse
    case triangle
    case line
}

public enum ShapeFillStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case hachure
    case crossHatch = "cross-hatch"
    case solid
    case zigzag
}

public enum StrokeStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case solid
    case dashed
    case dotted
}

public enum TextAlign: String, Codable, CaseIterable, Hashable, Sendable {
    case left
    case center
    case right
}

public enum VerticalAlign: String, Codable, CaseIterable, Hashable, Sendable {
    case top
    case middle
    case bottom
}

public enum FontFamily: String, Codable, CaseIterable, Hashable, Sendable {
    case handDrawn = "hand-drawn"
    case normal
    case code
}

public enum ElementKind: String, Codable, CaseIterable, Hashable, Sendable {
    case stroke
    case shape
    case arrow
    case text
    case frame
    case image
    case unknown
}

// MARK: - Excalidraw v2 compatibility types

/// Excalidraw v2 arrowhead styles (`startArrowhead` / `endArrowhead`).
public enum ArrowheadStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case arrow
    case bar
    case dot
    case triangle
    case crowfootOne = "crowfoot_one"
    case crowfootMany = "crowfoot_many"
    case crowfootOneOrMany = "crowfoot_one_or_many"
}

/// Arrow routing preference derived from `elbowed` and `roundness`.
public enum ArrowRoutingStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case sharp
    case curved
    case elbowed
}

/// Excalidraw `roundness` descriptor. `type == 3` is adaptive proportional
/// rounding; `type == 2` is legacy rounding with an explicit `value`.
public struct Roundness: Codable, Hashable, Sendable {
    public var type: Int
    public var value: Double?

    public init(type: Int = 3, value: Double? = nil) {
        self.type = type
        self.value = value
    }

    public static let adaptive = Roundness(type: 3, value: nil)
}

public enum BoundElementType: Hashable, Sendable, Codable {
    case arrow
    case text
    case other(String)

    public var rawValue: String {
        switch self {
        case .arrow: return "arrow"
        case .text: return "text"
        case .other(let value): return value
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "arrow": self = .arrow
        case "text": self = .text
        default: self = .other(rawValue)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Excalidraw `boundElements` reference entry.
public struct BoundElementRef: Codable, Hashable, Sendable {
    public var id: String
    public var type: BoundElementType

    public init(id: String, type: BoundElementType) {
        self.id = id
        self.type = type
    }
}

/// Excalidraw arrow binding (`startBinding` / `endBinding`).
public struct ArrowBinding: Codable, Hashable, Sendable {
    public var elementId: String
    public var focus: Double
    public var gap: Double
    public var fixedPoint: Point2D?

    public init(
        elementId: String,
        focus: Double = 0,
        gap: Double = 0,
        fixedPoint: Point2D? = nil
    ) {
        self.elementId = elementId
        self.focus = focus
        self.gap = gap
        self.fixedPoint = fixedPoint
    }

    private enum CodingKeys: String, CodingKey {
        case elementId
        case focus
        case gap
        case fixedPoint
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        elementId = try container.decode(String.self, forKey: .elementId)
        focus = try container.decodeIfPresent(Double.self, forKey: .focus) ?? 0
        gap = try container.decodeIfPresent(Double.self, forKey: .gap) ?? 0
        if let pointArray = try? container.decodeIfPresent([Double].self, forKey: .fixedPoint),
           pointArray.count >= 2
        {
            fixedPoint = Point2D(x: pointArray[0], y: pointArray[1])
        } else if let point = try? container.decodeIfPresent(Point2D.self, forKey: .fixedPoint) {
            fixedPoint = point
        } else {
            fixedPoint = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(elementId, forKey: .elementId)
        try container.encode(focus, forKey: .focus)
        try container.encode(gap, forKey: .gap)
        if let fixedPoint {
            try container.encode([fixedPoint.x, fixedPoint.y], forKey: .fixedPoint)
        } else {
            try container.encodeNil(forKey: .fixedPoint)
        }
    }
}

/// Embedded binary asset inside `.excalidraw` `files`.
public struct ExcalidrawEmbeddedFile: Codable, Hashable, Sendable {
    public var id: String
    public var mimeType: String
    public var dataURL: String
    public var created: Int
    public var lastRetrieved: Int
    public var extraFields: [String: JSONValue]

    public init(
        id: String,
        mimeType: String = "image/png",
        dataURL: String,
        created: Int = 0,
        lastRetrieved: Int = 0,
        extraFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.mimeType = mimeType
        self.dataURL = dataURL
        self.created = created
        self.lastRetrieved = lastRetrieved
        self.extraFields = extraFields
    }
}

/// Forward-compatible storage for Excalidraw element types this app does not
/// model natively (e.g. `embeddable`, `iframe`, `magicframe`). The complete raw
/// JSON object is kept verbatim so web round-trips lose zero data.
public struct UnknownElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var raw: [String: JSONValue]

    public init(raw: [String: JSONValue]) {
        self.raw = raw
    }

    public init(
        id: String = UUID().uuidString,
        type: String,
        x: Double = 0,
        y: Double = 0,
        width: Double = 0,
        height: Double = 0,
        angle: Double = 0,
        fields: [String: JSONValue] = [:]
    ) {
        var raw = fields
        raw["id"] = .string(id)
        raw["type"] = .string(type)
        raw["x"] = .number(x)
        raw["y"] = .number(y)
        raw["width"] = .number(width)
        raw["height"] = .number(height)
        raw["angle"] = .number(angle)
        self.raw = raw
    }

    private func number(_ key: String, default defaultValue: Double = 0) -> Double {
        raw[key]?.numberValue ?? defaultValue
    }

    private mutating func setNumber(_ key: String, _ value: Double) {
        raw[key] = .number(value)
    }

    public var id: String {
        get { raw["id"]?.stringValue ?? "" }
        set { raw["id"] = .string(newValue) }
    }

    public var typeName: String {
        get { raw["type"]?.stringValue ?? "unknown" }
        set { raw["type"] = .string(newValue) }
    }

    public var x: Double {
        get { number("x") }
        set { setNumber("x", newValue) }
    }

    public var y: Double {
        get { number("y") }
        set { setNumber("y", newValue) }
    }

    public var width: Double {
        get { number("width") }
        set { setNumber("width", newValue) }
    }

    public var height: Double {
        get { number("height") }
        set { setNumber("height", newValue) }
    }

    public var angle: Double {
        get { number("angle") }
        set { setNumber("angle", newValue) }
    }

    public var strokeColor: String {
        get { raw["strokeColor"]?.stringValue ?? "#1e1e1e" }
        set { raw["strokeColor"] = .string(newValue) }
    }

    public var backgroundColor: String {
        get { raw["backgroundColor"]?.stringValue ?? "transparent" }
        set { raw["backgroundColor"] = .string(newValue) }
    }

    public var opacity: Double {
        get {
            guard let value = raw["opacity"]?.numberValue else { return 1 }
            return value > 1 ? value / 100 : value
        }
        set { raw["opacity"] = .number(newValue * 100) }
    }

    public var strokeWidth: Double {
        get { number("strokeWidth", default: 1) }
        set { setNumber("strokeWidth", newValue) }
    }

    public var roughness: Int {
        get { Int(clamped: number("roughness", default: 1)) }
        set { setNumber("roughness", Double(newValue)) }
    }

    public var seed: UInt32 {
        get { UInt32(clamping: Int(clamped: number("seed", default: 1))) }
        set { setNumber("seed", Double(newValue)) }
    }

    public var groupIds: [String] {
        get { raw["groupIds"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        set { raw["groupIds"] = .array(newValue.map { .string($0) }) }
    }

    public var isDeleted: Bool {
        get { raw["isDeleted"]?.boolValue ?? false }
        set { raw["isDeleted"] = .bool(newValue) }
    }

    public var locked: Bool {
        get { raw["locked"]?.boolValue ?? false }
        set { raw["locked"] = .bool(newValue) }
    }

    public var customData: [String: JSONValue] {
        get { raw["customData"]?.objectValue ?? [:] }
        set { raw["customData"] = .object(newValue) }
    }
}

// MARK: - Concrete Elements

public struct StrokeElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var angle: Double
    public var strokeColor: String
    public var backgroundColor: String
    public var opacity: Double
    public var strokeWidth: Double
    public var roughness: Int
    public var seed: UInt32
    public var groupIds: [String]
    public var isDeleted: Bool
    public var locked: Bool
    public var customData: [String: JSONValue]

    /// Points in the element's local space, relative to `(x, y)`. This mirrors
    /// Excalidraw's `freedraw` representation so the Phase 2 codec drops straight on.
    public var points: [StrokePoint]
    public var penStyle: PenStyle
    public var frameId: String?
    public var boundElements: [BoundElementRef]?
    public var version: Int
    public var versionNonce: Int
    public var updated: Int
    public var index: String?
    public var extraFields: [String: JSONValue]

    /// Memberwise initializer for local-space points (codec / serialization path).
    public init(
        id: String = UUID().uuidString,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        angle: Double = 0,
        strokeColor: String = "#1e1e1e",
        backgroundColor: String = "transparent",
        opacity: Double = 1,
        strokeWidth: Double = 4,
        roughness: Int = 0,
        seed: UInt32 = 1,
        groupIds: [String] = [],
        isDeleted: Bool = false,
        locked: Bool = false,
        customData: [String: JSONValue] = [:],
        points: [StrokePoint],
        penStyle: PenStyle = .ballpoint,
        frameId: String? = nil,
        boundElements: [BoundElementRef]? = nil,
        version: Int = 1,
        versionNonce: Int = 0,
        updated: Int = 0,
        index: String? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.angle = angle
        self.strokeColor = strokeColor
        self.backgroundColor = backgroundColor
        self.opacity = opacity
        self.strokeWidth = strokeWidth
        self.roughness = roughness
        self.seed = seed
        self.groupIds = groupIds
        self.isDeleted = isDeleted
        self.locked = locked
        self.customData = customData
        self.points = points
        self.penStyle = penStyle
        self.frameId = frameId
        self.boundElements = boundElements
        self.version = version
        self.versionNonce = versionNonce
        self.updated = updated
        self.index = index
        self.extraFields = extraFields
    }

    /// Convenience initializer taking world-space points. Computes the bounding
    /// origin and stores local offsets relative to `(x, y)`.
    public init(
        id: String = UUID().uuidString,
        points worldPoints: [StrokePoint],
        penStyle: PenStyle = .ballpoint,
        strokeColor: String = "#1e1e1e",
        strokeWidth: Double = 4,
        opacity: Double = 1,
        backgroundColor: String = "transparent",
        roughness: Int = 0,
        seed: UInt32 = 1,
        groupIds: [String] = [],
        locked: Bool = false,
        customData: [String: JSONValue] = [:],
        frameId: String? = nil,
        boundElements: [BoundElementRef]? = nil,
        version: Int = 1,
        versionNonce: Int = 0,
        updated: Int = 0,
        index: String? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        let bounds = Rect2D.bounding(worldPoints.map(\.point))
        self.init(
            id: id,
            x: bounds.minX,
            y: bounds.minY,
            width: bounds.width,
            height: bounds.height,
            angle: 0,
            strokeColor: strokeColor,
            backgroundColor: backgroundColor,
            opacity: opacity,
            strokeWidth: strokeWidth,
            roughness: roughness,
            seed: seed,
            groupIds: groupIds,
            isDeleted: false,
            locked: locked,
            customData: customData,
            points: worldPoints.map {
                StrokePoint(
                    x: $0.x - bounds.minX,
                    y: $0.y - bounds.minY,
                    pressure: $0.pressure,
                    tiltX: $0.tiltX,
                    tiltY: $0.tiltY,
                    timestamp: $0.timestamp
                )
            },
            penStyle: penStyle,
            frameId: frameId,
            boundElements: boundElements,
            version: version,
            versionNonce: versionNonce,
            updated: updated,
            index: index,
            extraFields: extraFields
        )
    }

    /// Points in world space (element origin + local offsets).
    public var worldPoints: [StrokePoint] {
        points.map {
            StrokePoint(
                x: x + $0.x,
                y: y + $0.y,
                pressure: $0.pressure,
                tiltX: $0.tiltX,
                tiltY: $0.tiltY,
                timestamp: $0.timestamp
            )
        }
    }

    /// Replaces the point list from world-space samples, recomputing bounds.
    public mutating func setWorldPoints(_ worldPoints: [StrokePoint]) {
        let bounds = Rect2D.bounding(worldPoints.map(\.point))
        x = bounds.minX
        y = bounds.minY
        width = bounds.width
        height = bounds.height
        points = worldPoints.map {
            StrokePoint(
                x: $0.x - bounds.minX,
                y: $0.y - bounds.minY,
                pressure: $0.pressure,
                tiltX: $0.tiltX,
                tiltY: $0.tiltY,
                timestamp: $0.timestamp
            )
        }
    }

    public var isHighlighter: Bool { penStyle == .highlighter }

    /// World-space bounding box including a generous margin for pressure-thickened
    /// freehand outlines (up to ~1.2x strokeWidth radius on Brush/Fountain).
    public var worldBounds: Rect2D {
        Rect2D(x: x, y: y, width: width, height: height).expanded(by: max(strokeWidth * 1.5, 2.0))
    }
}

public struct ShapeElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var angle: Double
    public var strokeColor: String
    public var backgroundColor: String
    public var opacity: Double
    public var strokeWidth: Double
    public var roughness: Int
    public var seed: UInt32
    public var groupIds: [String]
    public var isDeleted: Bool
    public var locked: Bool
    public var customData: [String: JSONValue]

    public var shapeKind: ShapeKind
    /// A style we do not know waits in `extraFields` until one is chosen here.
    public var fillStyle: ShapeFillStyle { didSet { extraFields["fillStyle"] = nil } }
    public var strokeStyle: StrokeStyle { didSet { extraFields["strokeStyle"] = nil } }
    public var cornerRadius: Double
    /// Optional extra control points in local space (lines, polygons, custom shapes).
    public var points: [Point2D]
    public var roundness: Roundness?
    public var frameId: String?
    public var boundElements: [BoundElementRef]?
    public var version: Int
    public var versionNonce: Int
    public var updated: Int
    public var index: String?
    public var extraFields: [String: JSONValue]

    public init(
        id: String = UUID().uuidString,
        x: Double = 0,
        y: Double = 0,
        width: Double,
        height: Double,
        angle: Double = 0,
        strokeColor: String = "#1e1e1e",
        backgroundColor: String = "transparent",
        opacity: Double = 1,
        strokeWidth: Double = 2,
        roughness: Int = 1,
        seed: UInt32 = 1,
        groupIds: [String] = [],
        isDeleted: Bool = false,
        locked: Bool = false,
        customData: [String: JSONValue] = [:],
        shapeKind: ShapeKind = .rectangle,
        fillStyle: ShapeFillStyle = .hachure,
        strokeStyle: StrokeStyle = .solid,
        cornerRadius: Double = 0,
        points: [Point2D] = [],
        roundness: Roundness? = nil,
        frameId: String? = nil,
        boundElements: [BoundElementRef]? = nil,
        version: Int = 1,
        versionNonce: Int = 0,
        updated: Int = 0,
        index: String? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.angle = angle
        self.strokeColor = strokeColor
        self.backgroundColor = backgroundColor
        self.opacity = opacity
        self.strokeWidth = strokeWidth
        self.roughness = roughness
        self.seed = seed
        self.groupIds = groupIds
        self.isDeleted = isDeleted
        self.locked = locked
        self.customData = customData
        self.shapeKind = shapeKind
        self.fillStyle = fillStyle
        self.strokeStyle = strokeStyle
        self.cornerRadius = cornerRadius
        self.points = points
        self.roundness = roundness
        self.frameId = frameId
        self.boundElements = boundElements
        self.version = version
        self.versionNonce = versionNonce
        self.updated = updated
        self.index = index
        self.extraFields = extraFields
    }

    /// Effective corner radius in local units, combining the InkDraw
    /// `cornerRadius` field with Excalidraw's adaptive `roundness`.
    public var effectiveCornerRadius: Double {
        if cornerRadius > 0 { return cornerRadius }
        guard let roundness else { return 0 }
        let limit = min(abs(width), abs(height)) * 0.5
        switch roundness.type {
        case 3:
            let adaptive = min(max(min(abs(width), abs(height)) * 0.25, 8), 32)
            return min(adaptive, limit)
        case 2:
            return min(max(roundness.value ?? 0, 0), limit)
        default:
            return min(max(roundness.value ?? 0, 0), limit)
        }
    }
}

public struct ArrowElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var angle: Double
    public var strokeColor: String
    public var backgroundColor: String
    public var opacity: Double
    public var strokeWidth: Double
    public var roughness: Int
    public var seed: UInt32
    public var groupIds: [String]
    public var isDeleted: Bool
    public var locked: Bool
    public var customData: [String: JSONValue]

    /// Points in local space relative to `(x, y)`. A simple arrow has two points
    /// (start and end); routed arrows may carry more.
    public var points: [Point2D]
    /// A style we do not know waits in `extraFields` until one is chosen here.
    public var strokeStyle: StrokeStyle { didSet { extraFields["strokeStyle"] = nil } }
    public var elbowed: Bool
    public var startBinding: ArrowBinding?
    public var endBinding: ArrowBinding?
    public var arrowheadStartStyle: ArrowheadStyle { didSet { extraFields["startArrowhead"] = nil } }
    public var arrowheadEndStyle: ArrowheadStyle { didSet { extraFields["endArrowhead"] = nil } }
    public var roundness: Roundness?
    public var frameId: String?
    public var boundElements: [BoundElementRef]?
    public var version: Int
    public var versionNonce: Int
    public var updated: Int
    public var index: String?
    public var extraFields: [String: JSONValue]

    public var arrowheadStart: Bool {
        get { arrowheadStartStyle != .none }
        set {
            if newValue {
                if arrowheadStartStyle == .none { arrowheadStartStyle = .arrow }
            } else {
                arrowheadStartStyle = .none
            }
        }
    }

    public var arrowheadEnd: Bool {
        get { arrowheadEndStyle != .none }
        set {
            if newValue {
                if arrowheadEndStyle == .none { arrowheadEndStyle = .arrow }
            } else {
                arrowheadEndStyle = .none
            }
        }
    }

    public var startElementId: String? {
        get { startBinding?.elementId }
        set {
            if let newValue {
                startBinding = ArrowBinding(
                    elementId: newValue,
                    focus: startBinding?.focus ?? 0,
                    gap: startBinding?.gap ?? 0,
                    fixedPoint: startBinding?.fixedPoint
                )
            } else {
                startBinding = nil
            }
        }
    }

    public var endElementId: String? {
        get { endBinding?.elementId }
        set {
            if let newValue {
                endBinding = ArrowBinding(
                    elementId: newValue,
                    focus: endBinding?.focus ?? 0,
                    gap: endBinding?.gap ?? 0,
                    fixedPoint: endBinding?.fixedPoint
                )
            } else {
                endBinding = nil
            }
        }
    }

    public var routingStyle: ArrowRoutingStyle {
        get {
            if elbowed { return .elbowed }
            if roundness != nil { return .curved }
            return .sharp
        }
        set {
            switch newValue {
            case .sharp:
                elbowed = false
                roundness = nil
            case .curved:
                elbowed = false
                roundness = Roundness(type: 2, value: nil)
            case .elbowed:
                elbowed = true
                roundness = nil
            }
        }
    }

    public init(
        id: String = UUID().uuidString,
        x: Double = 0,
        y: Double = 0,
        width: Double,
        height: Double,
        angle: Double = 0,
        strokeColor: String = "#1e1e1e",
        backgroundColor: String = "transparent",
        opacity: Double = 1,
        strokeWidth: Double = 2,
        roughness: Int = 1,
        seed: UInt32 = 1,
        groupIds: [String] = [],
        isDeleted: Bool = false,
        locked: Bool = false,
        customData: [String: JSONValue] = [:],
        points: [Point2D] = [],
        strokeStyle: StrokeStyle = .solid,
        arrowheadStart: Bool = false,
        arrowheadEnd: Bool = true,
        elbowed: Bool = false,
        startElementId: String? = nil,
        endElementId: String? = nil,
        startBinding: ArrowBinding? = nil,
        endBinding: ArrowBinding? = nil,
        arrowheadStartStyle: ArrowheadStyle? = nil,
        arrowheadEndStyle: ArrowheadStyle? = nil,
        roundness: Roundness? = nil,
        frameId: String? = nil,
        boundElements: [BoundElementRef]? = nil,
        version: Int = 1,
        versionNonce: Int = 0,
        updated: Int = 0,
        index: String? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.angle = angle
        self.strokeColor = strokeColor
        self.backgroundColor = backgroundColor
        self.opacity = opacity
        self.strokeWidth = strokeWidth
        self.roughness = roughness
        self.seed = seed
        self.groupIds = groupIds
        self.isDeleted = isDeleted
        self.locked = locked
        self.customData = customData
        self.points = points
        self.strokeStyle = strokeStyle
        self.elbowed = elbowed
        self.startBinding = startBinding ?? startElementId.map {
            ArrowBinding(elementId: $0, focus: 0, gap: 0, fixedPoint: nil)
        }
        self.endBinding = endBinding ?? endElementId.map {
            ArrowBinding(elementId: $0, focus: 0, gap: 0, fixedPoint: nil)
        }
        self.arrowheadStartStyle = arrowheadStartStyle ?? (arrowheadStart ? .arrow : .none)
        self.arrowheadEndStyle = arrowheadEndStyle ?? (arrowheadEnd ? .arrow : .none)
        self.roundness = roundness
        self.frameId = frameId
        self.boundElements = boundElements
        self.version = version
        self.versionNonce = versionNonce
        self.updated = updated
        self.index = index
        self.extraFields = extraFields
    }
}

public struct TextElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var angle: Double
    public var strokeColor: String
    public var backgroundColor: String
    public var opacity: Double
    public var strokeWidth: Double
    public var roughness: Int
    public var seed: UInt32
    public var groupIds: [String]
    public var isDeleted: Bool
    public var locked: Bool
    public var customData: [String: JSONValue]

    public var text: String
    public var originalText: String?
    public var fontSize: Double
    public var fontFamily: FontFamily
    public var textAlign: TextAlign
    public var verticalAlign: VerticalAlign
    public var containerId: String?
    public var lineHeight: Double?
    public var excalidrawFontFamily: Int?
    public var frameId: String?
    public var boundElements: [BoundElementRef]?
    public var version: Int
    public var versionNonce: Int
    public var updated: Int
    public var index: String?
    public var extraFields: [String: JSONValue]

    public init(
        id: String = UUID().uuidString,
        x: Double = 0,
        y: Double = 0,
        width: Double = 0,
        height: Double = 0,
        angle: Double = 0,
        strokeColor: String = "#1e1e1e",
        backgroundColor: String = "transparent",
        opacity: Double = 1,
        strokeWidth: Double = 0,
        roughness: Int = 1,
        seed: UInt32 = 1,
        groupIds: [String] = [],
        isDeleted: Bool = false,
        locked: Bool = false,
        customData: [String: JSONValue] = [:],
        text: String = "",
        originalText: String? = nil,
        fontSize: Double = 20,
        fontFamily: FontFamily = .handDrawn,
        textAlign: TextAlign = .left,
        verticalAlign: VerticalAlign = .top,
        containerId: String? = nil,
        lineHeight: Double? = nil,
        excalidrawFontFamily: Int? = nil,
        frameId: String? = nil,
        boundElements: [BoundElementRef]? = nil,
        version: Int = 1,
        versionNonce: Int = 0,
        updated: Int = 0,
        index: String? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.angle = angle
        self.strokeColor = strokeColor
        self.backgroundColor = backgroundColor
        self.opacity = opacity
        self.strokeWidth = strokeWidth
        self.roughness = roughness
        self.seed = seed
        self.groupIds = groupIds
        self.isDeleted = isDeleted
        self.locked = locked
        self.customData = customData
        self.text = text
        self.originalText = originalText
        self.fontSize = fontSize
        self.fontFamily = fontFamily
        self.textAlign = textAlign
        self.verticalAlign = verticalAlign
        self.containerId = containerId
        self.lineHeight = lineHeight
        self.excalidrawFontFamily = excalidrawFontFamily
        self.frameId = frameId
        self.boundElements = boundElements
        self.version = version
        self.versionNonce = versionNonce
        self.updated = updated
        self.index = index
        self.extraFields = extraFields
    }
}

public struct FrameElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var angle: Double
    public var strokeColor: String
    public var backgroundColor: String
    public var opacity: Double
    public var strokeWidth: Double
    public var roughness: Int
    public var seed: UInt32
    public var groupIds: [String]
    public var isDeleted: Bool
    public var locked: Bool
    public var customData: [String: JSONValue]

    public var name: String?
    public var frameId: String?
    public var boundElements: [BoundElementRef]?
    public var version: Int
    public var versionNonce: Int
    public var updated: Int
    public var index: String?
    public var extraFields: [String: JSONValue]

    public init(
        id: String = UUID().uuidString,
        x: Double = 0,
        y: Double = 0,
        width: Double = 0,
        height: Double = 0,
        angle: Double = 0,
        strokeColor: String = "#1e1e1e",
        backgroundColor: String = "transparent",
        opacity: Double = 1,
        strokeWidth: Double = 1,
        roughness: Int = 0,
        seed: UInt32 = 1,
        groupIds: [String] = [],
        isDeleted: Bool = false,
        locked: Bool = false,
        customData: [String: JSONValue] = [:],
        name: String? = nil,
        frameId: String? = nil,
        boundElements: [BoundElementRef]? = nil,
        version: Int = 1,
        versionNonce: Int = 0,
        updated: Int = 0,
        index: String? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.angle = angle
        self.strokeColor = strokeColor
        self.backgroundColor = backgroundColor
        self.opacity = opacity
        self.strokeWidth = strokeWidth
        self.roughness = roughness
        self.seed = seed
        self.groupIds = groupIds
        self.isDeleted = isDeleted
        self.locked = locked
        self.customData = customData
        self.name = name
        self.frameId = frameId
        self.boundElements = boundElements
        self.version = version
        self.versionNonce = versionNonce
        self.updated = updated
        self.index = index
        self.extraFields = extraFields
    }
}

public struct ImageElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var angle: Double
    public var strokeColor: String
    public var backgroundColor: String
    public var opacity: Double
    public var strokeWidth: Double
    public var roughness: Int
    public var seed: UInt32
    public var groupIds: [String]
    public var isDeleted: Bool
    public var locked: Bool
    public var customData: [String: JSONValue]

    /// Excalidraw `fileId` / `.inkbook` content-addressed `assets/<sha256>` reference.
    public var fileId: String
    public var assetHash: String?
    public var mimeType: String
    public var naturalWidth: Double
    public var naturalHeight: Double
    public var frameId: String?
    public var boundElements: [BoundElementRef]?
    public var version: Int
    public var versionNonce: Int
    public var updated: Int
    public var index: String?
    public var extraFields: [String: JSONValue]

    public init(
        id: String = UUID().uuidString,
        x: Double = 0,
        y: Double = 0,
        width: Double = 0,
        height: Double = 0,
        angle: Double = 0,
        strokeColor: String = "transparent",
        backgroundColor: String = "transparent",
        opacity: Double = 1,
        strokeWidth: Double = 0,
        roughness: Int = 0,
        seed: UInt32 = 1,
        groupIds: [String] = [],
        isDeleted: Bool = false,
        locked: Bool = false,
        customData: [String: JSONValue] = [:],
        fileId: String = "",
        assetHash: String? = nil,
        mimeType: String = "image/png",
        naturalWidth: Double = 0,
        naturalHeight: Double = 0,
        frameId: String? = nil,
        boundElements: [BoundElementRef]? = nil,
        version: Int = 1,
        versionNonce: Int = 0,
        updated: Int = 0,
        index: String? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.angle = angle
        self.strokeColor = strokeColor
        self.backgroundColor = backgroundColor
        self.opacity = opacity
        self.strokeWidth = strokeWidth
        self.roughness = roughness
        self.seed = seed
        self.groupIds = groupIds
        self.isDeleted = isDeleted
        self.locked = locked
        self.customData = customData
        self.fileId = fileId
        self.assetHash = assetHash
        self.mimeType = mimeType
        self.naturalWidth = naturalWidth
        self.naturalHeight = naturalHeight
        self.frameId = frameId
        self.boundElements = boundElements
        self.version = version
        self.versionNonce = versionNonce
        self.updated = updated
        self.index = index
        self.extraFields = extraFields
    }
}

// MARK: - CanvasElement

/// Unified Element enum shared by Boards and Notebook Pages. Every case exposes the
/// common Excalidraw-compatible metadata via computed properties.
public enum CanvasElement: Codable, Equatable, Hashable, Sendable, Identifiable {
    case stroke(StrokeElement)
    case shape(ShapeElement)
    case arrow(ArrowElement)
    case text(TextElement)
    case frame(FrameElement)
    case image(ImageElement)
    case unknown(UnknownElement)

    private enum CodingKeys: String, CodingKey {
        case type
        case element
    }

    private enum ElementTypeKey: String, Codable {
        case stroke, shape, arrow, text, frame, image, unknown
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(ElementTypeKey.self, forKey: .type)
        switch type {
        case .stroke:
            self = .stroke(try container.decode(StrokeElement.self, forKey: .element))
        case .shape:
            self = .shape(try container.decode(ShapeElement.self, forKey: .element))
        case .arrow:
            self = .arrow(try container.decode(ArrowElement.self, forKey: .element))
        case .text:
            self = .text(try container.decode(TextElement.self, forKey: .element))
        case .frame:
            self = .frame(try container.decode(FrameElement.self, forKey: .element))
        case .image:
            self = .image(try container.decode(ImageElement.self, forKey: .element))
        case .unknown:
            self = .unknown(try container.decode(UnknownElement.self, forKey: .element))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .stroke(let element):
            try container.encode(ElementTypeKey.stroke, forKey: .type)
            try container.encode(element, forKey: .element)
        case .shape(let element):
            try container.encode(ElementTypeKey.shape, forKey: .type)
            try container.encode(element, forKey: .element)
        case .arrow(let element):
            try container.encode(ElementTypeKey.arrow, forKey: .type)
            try container.encode(element, forKey: .element)
        case .text(let element):
            try container.encode(ElementTypeKey.text, forKey: .type)
            try container.encode(element, forKey: .element)
        case .frame(let element):
            try container.encode(ElementTypeKey.frame, forKey: .type)
            try container.encode(element, forKey: .element)
        case .image(let element):
            try container.encode(ElementTypeKey.image, forKey: .type)
            try container.encode(element, forKey: .element)
        case .unknown(let element):
            try container.encode(ElementTypeKey.unknown, forKey: .type)
            try container.encode(element, forKey: .element)
        }
    }

    public var kind: ElementKind {
        switch self {
        case .stroke: return .stroke
        case .shape: return .shape
        case .arrow: return .arrow
        case .text: return .text
        case .frame: return .frame
        case .image: return .image
        case .unknown: return .unknown
        }
    }

    public var asStroke: StrokeElement? {
        get {
            if case .stroke(let element) = self { return element }
            return nil
        }
        set {
            if let newValue { self = .stroke(newValue) }
        }
    }

    public var id: String {
        get {
            switch self {
            case .stroke(let e): return e.id
            case .shape(let e): return e.id
            case .arrow(let e): return e.id
            case .text(let e): return e.id
            case .frame(let e): return e.id
            case .image(let e): return e.id
            case .unknown(let e): return e.id
            }
        }
        set {
            switch self {
            case .stroke(var e): e.id = newValue; self = .stroke(e)
            case .shape(var e): e.id = newValue; self = .shape(e)
            case .arrow(var e): e.id = newValue; self = .arrow(e)
            case .text(var e): e.id = newValue; self = .text(e)
            case .frame(var e): e.id = newValue; self = .frame(e)
            case .image(var e): e.id = newValue; self = .image(e)
            case .unknown(var e): e.id = newValue; self = .unknown(e)
            }
        }
    }

    public var x: Double {
        get {
            switch self {
            case .stroke(let e): return e.x
            case .shape(let e): return e.x
            case .arrow(let e): return e.x
            case .text(let e): return e.x
            case .frame(let e): return e.x
            case .image(let e): return e.x
            case .unknown(let e): return e.x
            }
        }
        set {
            switch self {
            case .stroke(var e): e.x = newValue; self = .stroke(e)
            case .shape(var e): e.x = newValue; self = .shape(e)
            case .arrow(var e): e.x = newValue; self = .arrow(e)
            case .text(var e): e.x = newValue; self = .text(e)
            case .frame(var e): e.x = newValue; self = .frame(e)
            case .image(var e): e.x = newValue; self = .image(e)
            case .unknown(var e): e.x = newValue; self = .unknown(e)
            }
        }
    }

    public var y: Double {
        get {
            switch self {
            case .stroke(let e): return e.y
            case .shape(let e): return e.y
            case .arrow(let e): return e.y
            case .text(let e): return e.y
            case .frame(let e): return e.y
            case .image(let e): return e.y
            case .unknown(let e): return e.y
            }
        }
        set {
            switch self {
            case .stroke(var e): e.y = newValue; self = .stroke(e)
            case .shape(var e): e.y = newValue; self = .shape(e)
            case .arrow(var e): e.y = newValue; self = .arrow(e)
            case .text(var e): e.y = newValue; self = .text(e)
            case .frame(var e): e.y = newValue; self = .frame(e)
            case .image(var e): e.y = newValue; self = .image(e)
            case .unknown(var e): e.y = newValue; self = .unknown(e)
            }
        }
    }

    public var width: Double {
        get {
            switch self {
            case .stroke(let e): return e.width
            case .shape(let e): return e.width
            case .arrow(let e): return e.width
            case .text(let e): return e.width
            case .frame(let e): return e.width
            case .image(let e): return e.width
            case .unknown(let e): return e.width
            }
        }
        set {
            switch self {
            case .stroke(var e): e.width = newValue; self = .stroke(e)
            case .shape(var e): e.width = newValue; self = .shape(e)
            case .arrow(var e): e.width = newValue; self = .arrow(e)
            case .text(var e): e.width = newValue; self = .text(e)
            case .frame(var e): e.width = newValue; self = .frame(e)
            case .image(var e): e.width = newValue; self = .image(e)
            case .unknown(var e): e.width = newValue; self = .unknown(e)
            }
        }
    }

    public var height: Double {
        get {
            switch self {
            case .stroke(let e): return e.height
            case .shape(let e): return e.height
            case .arrow(let e): return e.height
            case .text(let e): return e.height
            case .frame(let e): return e.height
            case .image(let e): return e.height
            case .unknown(let e): return e.height
            }
        }
        set {
            switch self {
            case .stroke(var e): e.height = newValue; self = .stroke(e)
            case .shape(var e): e.height = newValue; self = .shape(e)
            case .arrow(var e): e.height = newValue; self = .arrow(e)
            case .text(var e): e.height = newValue; self = .text(e)
            case .frame(var e): e.height = newValue; self = .frame(e)
            case .image(var e): e.height = newValue; self = .image(e)
            case .unknown(var e): e.height = newValue; self = .unknown(e)
            }
        }
    }

    public var angle: Double {
        get {
            switch self {
            case .stroke(let e): return e.angle
            case .shape(let e): return e.angle
            case .arrow(let e): return e.angle
            case .text(let e): return e.angle
            case .frame(let e): return e.angle
            case .image(let e): return e.angle
            case .unknown(let e): return e.angle
            }
        }
        set {
            switch self {
            case .stroke(var e): e.angle = newValue; self = .stroke(e)
            case .shape(var e): e.angle = newValue; self = .shape(e)
            case .arrow(var e): e.angle = newValue; self = .arrow(e)
            case .text(var e): e.angle = newValue; self = .text(e)
            case .frame(var e): e.angle = newValue; self = .frame(e)
            case .image(var e): e.angle = newValue; self = .image(e)
            case .unknown(var e): e.angle = newValue; self = .unknown(e)
            }
        }
    }

    public var strokeColor: String {
        get {
            switch self {
            case .stroke(let e): return e.strokeColor
            case .shape(let e): return e.strokeColor
            case .arrow(let e): return e.strokeColor
            case .text(let e): return e.strokeColor
            case .frame(let e): return e.strokeColor
            case .image(let e): return e.strokeColor
            case .unknown(let e): return e.strokeColor
            }
        }
        set {
            switch self {
            case .stroke(var e): e.strokeColor = newValue; self = .stroke(e)
            case .shape(var e): e.strokeColor = newValue; self = .shape(e)
            case .arrow(var e): e.strokeColor = newValue; self = .arrow(e)
            case .text(var e): e.strokeColor = newValue; self = .text(e)
            case .frame(var e): e.strokeColor = newValue; self = .frame(e)
            case .image(var e): e.strokeColor = newValue; self = .image(e)
            case .unknown(var e): e.strokeColor = newValue; self = .unknown(e)
            }
        }
    }

    public var backgroundColor: String {
        get {
            switch self {
            case .stroke(let e): return e.backgroundColor
            case .shape(let e): return e.backgroundColor
            case .arrow(let e): return e.backgroundColor
            case .text(let e): return e.backgroundColor
            case .frame(let e): return e.backgroundColor
            case .image(let e): return e.backgroundColor
            case .unknown(let e): return e.backgroundColor
            }
        }
        set {
            switch self {
            case .stroke(var e): e.backgroundColor = newValue; self = .stroke(e)
            case .shape(var e): e.backgroundColor = newValue; self = .shape(e)
            case .arrow(var e): e.backgroundColor = newValue; self = .arrow(e)
            case .text(var e): e.backgroundColor = newValue; self = .text(e)
            case .frame(var e): e.backgroundColor = newValue; self = .frame(e)
            case .image(var e): e.backgroundColor = newValue; self = .image(e)
            case .unknown(var e): e.backgroundColor = newValue; self = .unknown(e)
            }
        }
    }

    public var opacity: Double {
        get {
            switch self {
            case .stroke(let e): return e.opacity
            case .shape(let e): return e.opacity
            case .arrow(let e): return e.opacity
            case .text(let e): return e.opacity
            case .frame(let e): return e.opacity
            case .image(let e): return e.opacity
            case .unknown(let e): return e.opacity
            }
        }
        set {
            switch self {
            case .stroke(var e): e.opacity = newValue; self = .stroke(e)
            case .shape(var e): e.opacity = newValue; self = .shape(e)
            case .arrow(var e): e.opacity = newValue; self = .arrow(e)
            case .text(var e): e.opacity = newValue; self = .text(e)
            case .frame(var e): e.opacity = newValue; self = .frame(e)
            case .image(var e): e.opacity = newValue; self = .image(e)
            case .unknown(var e): e.opacity = newValue; self = .unknown(e)
            }
        }
    }

    public var strokeWidth: Double {
        get {
            switch self {
            case .stroke(let e): return e.strokeWidth
            case .shape(let e): return e.strokeWidth
            case .arrow(let e): return e.strokeWidth
            case .text(let e): return e.strokeWidth
            case .frame(let e): return e.strokeWidth
            case .image(let e): return e.strokeWidth
            case .unknown(let e): return e.strokeWidth
            }
        }
        set {
            switch self {
            case .stroke(var e): e.strokeWidth = newValue; self = .stroke(e)
            case .shape(var e): e.strokeWidth = newValue; self = .shape(e)
            case .arrow(var e): e.strokeWidth = newValue; self = .arrow(e)
            case .text(var e): e.strokeWidth = newValue; self = .text(e)
            case .frame(var e): e.strokeWidth = newValue; self = .frame(e)
            case .image(var e): e.strokeWidth = newValue; self = .image(e)
            case .unknown(var e): e.strokeWidth = newValue; self = .unknown(e)
            }
        }
    }

    public var roughness: Int {
        get {
            switch self {
            case .stroke(let e): return e.roughness
            case .shape(let e): return e.roughness
            case .arrow(let e): return e.roughness
            case .text(let e): return e.roughness
            case .frame(let e): return e.roughness
            case .image(let e): return e.roughness
            case .unknown(let e): return e.roughness
            }
        }
        set {
            switch self {
            case .stroke(var e): e.roughness = newValue; self = .stroke(e)
            case .shape(var e): e.roughness = newValue; self = .shape(e)
            case .arrow(var e): e.roughness = newValue; self = .arrow(e)
            case .text(var e): e.roughness = newValue; self = .text(e)
            case .frame(var e): e.roughness = newValue; self = .frame(e)
            case .image(var e): e.roughness = newValue; self = .image(e)
            case .unknown(var e): e.roughness = newValue; self = .unknown(e)
            }
        }
    }

    public var seed: UInt32 {
        get {
            switch self {
            case .stroke(let e): return e.seed
            case .shape(let e): return e.seed
            case .arrow(let e): return e.seed
            case .text(let e): return e.seed
            case .frame(let e): return e.seed
            case .image(let e): return e.seed
            case .unknown(let e): return e.seed
            }
        }
        set {
            switch self {
            case .stroke(var e): e.seed = newValue; self = .stroke(e)
            case .shape(var e): e.seed = newValue; self = .shape(e)
            case .arrow(var e): e.seed = newValue; self = .arrow(e)
            case .text(var e): e.seed = newValue; self = .text(e)
            case .frame(var e): e.seed = newValue; self = .frame(e)
            case .image(var e): e.seed = newValue; self = .image(e)
            case .unknown(var e): e.seed = newValue; self = .unknown(e)
            }
        }
    }

    public var groupIds: [String] {
        get {
            switch self {
            case .stroke(let e): return e.groupIds
            case .shape(let e): return e.groupIds
            case .arrow(let e): return e.groupIds
            case .text(let e): return e.groupIds
            case .frame(let e): return e.groupIds
            case .image(let e): return e.groupIds
            case .unknown(let e): return e.groupIds
            }
        }
        set {
            switch self {
            case .stroke(var e): e.groupIds = newValue; self = .stroke(e)
            case .shape(var e): e.groupIds = newValue; self = .shape(e)
            case .arrow(var e): e.groupIds = newValue; self = .arrow(e)
            case .text(var e): e.groupIds = newValue; self = .text(e)
            case .frame(var e): e.groupIds = newValue; self = .frame(e)
            case .image(var e): e.groupIds = newValue; self = .image(e)
            case .unknown(var e): e.groupIds = newValue; self = .unknown(e)
            }
        }
    }

    public var isDeleted: Bool {
        get {
            switch self {
            case .stroke(let e): return e.isDeleted
            case .shape(let e): return e.isDeleted
            case .arrow(let e): return e.isDeleted
            case .text(let e): return e.isDeleted
            case .frame(let e): return e.isDeleted
            case .image(let e): return e.isDeleted
            case .unknown(let e): return e.isDeleted
            }
        }
        set {
            switch self {
            case .stroke(var e): e.isDeleted = newValue; self = .stroke(e)
            case .shape(var e): e.isDeleted = newValue; self = .shape(e)
            case .arrow(var e): e.isDeleted = newValue; self = .arrow(e)
            case .text(var e): e.isDeleted = newValue; self = .text(e)
            case .frame(var e): e.isDeleted = newValue; self = .frame(e)
            case .image(var e): e.isDeleted = newValue; self = .image(e)
            case .unknown(var e): e.isDeleted = newValue; self = .unknown(e)
            }
        }
    }

    public var locked: Bool {
        get {
            switch self {
            case .stroke(let e): return e.locked
            case .shape(let e): return e.locked
            case .arrow(let e): return e.locked
            case .text(let e): return e.locked
            case .frame(let e): return e.locked
            case .image(let e): return e.locked
            case .unknown(let e): return e.locked
            }
        }
        set {
            switch self {
            case .stroke(var e): e.locked = newValue; self = .stroke(e)
            case .shape(var e): e.locked = newValue; self = .shape(e)
            case .arrow(var e): e.locked = newValue; self = .arrow(e)
            case .text(var e): e.locked = newValue; self = .text(e)
            case .frame(var e): e.locked = newValue; self = .frame(e)
            case .image(var e): e.locked = newValue; self = .image(e)
            case .unknown(var e): e.locked = newValue; self = .unknown(e)
            }
        }
    }

    public var customData: [String: JSONValue] {
        get {
            switch self {
            case .stroke(let e): return e.customData
            case .shape(let e): return e.customData
            case .arrow(let e): return e.customData
            case .text(let e): return e.customData
            case .frame(let e): return e.customData
            case .image(let e): return e.customData
            case .unknown(let e): return e.customData
            }
        }
        set {
            switch self {
            case .stroke(var e): e.customData = newValue; self = .stroke(e)
            case .shape(var e): e.customData = newValue; self = .shape(e)
            case .arrow(var e): e.customData = newValue; self = .arrow(e)
            case .text(var e): e.customData = newValue; self = .text(e)
            case .frame(var e): e.customData = newValue; self = .frame(e)
            case .image(var e): e.customData = newValue; self = .image(e)
            case .unknown(var e): e.customData = newValue; self = .unknown(e)
            }
        }
    }

    public var isHighlighter: Bool {
        if case .stroke(let stroke) = self {
            return stroke.isHighlighter
        }
        return false
    }

    /// Bounding rectangle in world space used for spatial indexing and culling.
    public var worldBounds: Rect2D {
        switch self {
        case .stroke(let e):
            return e.worldBounds
        case .shape(let e):
            return Rect2D(x: e.x, y: e.y, width: e.width, height: e.height)
                .expanded(by: max(e.strokeWidth * 0.5, 0.5))
        case .arrow(let e):
            return Rect2D(x: e.x, y: e.y, width: e.width, height: e.height)
                .expanded(by: max(e.strokeWidth * 0.5, 0.5))
        case .text(let e):
            return Rect2D(x: e.x, y: e.y, width: e.width, height: e.height)
        case .frame(let e):
            return Rect2D(x: e.x, y: e.y, width: e.width, height: e.height)
        case .image(let e):
            return Rect2D(x: e.x, y: e.y, width: e.width, height: e.height)
        case .unknown(let e):
            return Rect2D(x: e.x, y: e.y, width: e.width, height: e.height)
        }
    }

    // MARK: - Excalidraw v2 shared metadata / style accessors

    public var version: Int {
        get {
            switch self {
            case .stroke(let e): return e.version
            case .shape(let e): return e.version
            case .arrow(let e): return e.version
            case .text(let e): return e.version
            case .frame(let e): return e.version
            case .image(let e): return e.version
            case .unknown(let e): return Int(clamped: e.raw["version"]?.numberValue ?? 1)
            }
        }
        set {
            switch self {
            case .stroke(var e): e.version = newValue; self = .stroke(e)
            case .shape(var e): e.version = newValue; self = .shape(e)
            case .arrow(var e): e.version = newValue; self = .arrow(e)
            case .text(var e): e.version = newValue; self = .text(e)
            case .frame(var e): e.version = newValue; self = .frame(e)
            case .image(var e): e.version = newValue; self = .image(e)
            case .unknown(var e): e.raw["version"] = .number(Double(newValue)); self = .unknown(e)
            }
        }
    }

    public var versionNonce: Int {
        get {
            switch self {
            case .stroke(let e): return e.versionNonce
            case .shape(let e): return e.versionNonce
            case .arrow(let e): return e.versionNonce
            case .text(let e): return e.versionNonce
            case .frame(let e): return e.versionNonce
            case .image(let e): return e.versionNonce
            case .unknown(let e): return Int(clamped: e.raw["versionNonce"]?.numberValue ?? 0)
            }
        }
        set {
            switch self {
            case .stroke(var e): e.versionNonce = newValue; self = .stroke(e)
            case .shape(var e): e.versionNonce = newValue; self = .shape(e)
            case .arrow(var e): e.versionNonce = newValue; self = .arrow(e)
            case .text(var e): e.versionNonce = newValue; self = .text(e)
            case .frame(var e): e.versionNonce = newValue; self = .frame(e)
            case .image(var e): e.versionNonce = newValue; self = .image(e)
            case .unknown(var e): e.raw["versionNonce"] = .number(Double(newValue)); self = .unknown(e)
            }
        }
    }

    public var updated: Int {
        get {
            switch self {
            case .stroke(let e): return e.updated
            case .shape(let e): return e.updated
            case .arrow(let e): return e.updated
            case .text(let e): return e.updated
            case .frame(let e): return e.updated
            case .image(let e): return e.updated
            case .unknown(let e): return Int(clamped: e.raw["updated"]?.numberValue ?? 0)
            }
        }
        set {
            switch self {
            case .stroke(var e): e.updated = newValue; self = .stroke(e)
            case .shape(var e): e.updated = newValue; self = .shape(e)
            case .arrow(var e): e.updated = newValue; self = .arrow(e)
            case .text(var e): e.updated = newValue; self = .text(e)
            case .frame(var e): e.updated = newValue; self = .frame(e)
            case .image(var e): e.updated = newValue; self = .image(e)
            case .unknown(var e): e.raw["updated"] = .number(Double(newValue)); self = .unknown(e)
            }
        }
    }

    public var index: String? {
        get {
            switch self {
            case .stroke(let e): return e.index
            case .shape(let e): return e.index
            case .arrow(let e): return e.index
            case .text(let e): return e.index
            case .frame(let e): return e.index
            case .image(let e): return e.index
            case .unknown(let e): return e.raw["index"]?.stringValue
            }
        }
        set {
            switch self {
            case .stroke(var e): e.index = newValue; self = .stroke(e)
            case .shape(var e): e.index = newValue; self = .shape(e)
            case .arrow(var e): e.index = newValue; self = .arrow(e)
            case .text(var e): e.index = newValue; self = .text(e)
            case .frame(var e): e.index = newValue; self = .frame(e)
            case .image(var e): e.index = newValue; self = .image(e)
            case .unknown(var e): e.raw["index"] = newValue.map { .string($0) } ?? .null; self = .unknown(e)
            }
        }
    }

    public var frameId: String? {
        get {
            switch self {
            case .stroke(let e): return e.frameId
            case .shape(let e): return e.frameId
            case .arrow(let e): return e.frameId
            case .text(let e): return e.frameId
            case .frame(let e): return e.frameId
            case .image(let e): return e.frameId
            case .unknown(let e): return e.raw["frameId"]?.stringValue
            }
        }
        set {
            switch self {
            case .stroke(var e): e.frameId = newValue; self = .stroke(e)
            case .shape(var e): e.frameId = newValue; self = .shape(e)
            case .arrow(var e): e.frameId = newValue; self = .arrow(e)
            case .text(var e): e.frameId = newValue; self = .text(e)
            case .frame(var e): e.frameId = newValue; self = .frame(e)
            case .image(var e): e.frameId = newValue; self = .image(e)
            case .unknown(var e): e.raw["frameId"] = newValue.map { .string($0) } ?? .null; self = .unknown(e)
            }
        }
    }

    public var boundElements: [BoundElementRef]? {
        get {
            switch self {
            case .stroke(let e): return e.boundElements
            case .shape(let e): return e.boundElements
            case .arrow(let e): return e.boundElements
            case .text(let e): return e.boundElements
            case .frame(let e): return e.boundElements
            case .image(let e): return e.boundElements
            case .unknown(_): return nil
            }
        }
        set {
            switch self {
            case .stroke(var e): e.boundElements = newValue; self = .stroke(e)
            case .shape(var e): e.boundElements = newValue; self = .shape(e)
            case .arrow(var e): e.boundElements = newValue; self = .arrow(e)
            case .text(var e): e.boundElements = newValue; self = .text(e)
            case .frame(var e): e.boundElements = newValue; self = .frame(e)
            case .image(var e): e.boundElements = newValue; self = .image(e)
            case .unknown(let e): self = .unknown(e)
            }
        }
    }

    public var extraFields: [String: JSONValue] {
        get {
            switch self {
            case .stroke(let e): return e.extraFields
            case .shape(let e): return e.extraFields
            case .arrow(let e): return e.extraFields
            case .text(let e): return e.extraFields
            case .frame(let e): return e.extraFields
            case .image(let e): return e.extraFields
            case .unknown(let e): return e.raw
            }
        }
        set {
            switch self {
            case .stroke(var e): e.extraFields = newValue; self = .stroke(e)
            case .shape(var e): e.extraFields = newValue; self = .shape(e)
            case .arrow(var e): e.extraFields = newValue; self = .arrow(e)
            case .text(var e): e.extraFields = newValue; self = .text(e)
            case .frame(var e): e.extraFields = newValue; self = .frame(e)
            case .image(var e): e.extraFields = newValue; self = .image(e)
            case .unknown(var e): e.raw = newValue; self = .unknown(e)
            }
        }
    }

    public var roundness: Roundness? {
        get {
            switch self {
            case .shape(let e): return e.roundness
            case .arrow(let e): return e.roundness
            default: return nil
            }
        }
        set {
            switch self {
            case .shape(var e): e.roundness = newValue; self = .shape(e)
            case .arrow(var e): e.roundness = newValue; self = .arrow(e)
            default: break
            }
        }
    }

    public var fillStyle: ShapeFillStyle {
        get {
            if case .shape(let e) = self { return e.fillStyle }
            if case .unknown(let e) = self,
               let raw = e.raw["fillStyle"]?.stringValue,
               let parsed = ShapeFillStyle(rawValue: raw)
            {
                return parsed
            }
            return .hachure
        }
        set {
            if case .shape(var e) = self { e.fillStyle = newValue; self = .shape(e) }
        }
    }

    public var strokeStyle: StrokeStyle {
        get {
            switch self {
            case .shape(let e): return e.strokeStyle
            case .arrow(let e): return e.strokeStyle
            case .unknown(let e):
                if let raw = e.raw["strokeStyle"]?.stringValue,
                   let parsed = StrokeStyle(rawValue: raw)
                {
                    return parsed
                }
                return .solid
            default: return .solid
            }
        }
        set {
            switch self {
            case .shape(var e): e.strokeStyle = newValue; self = .shape(e)
            case .arrow(var e): e.strokeStyle = newValue; self = .arrow(e)
            default: break
            }
        }
    }
}

// MARK: - Documents

public enum DocumentKind: String, Codable, CaseIterable, Hashable, Sendable {
    case board
    case notebook
}

public enum PaperTemplate: String, Codable, CaseIterable, Hashable, Sendable {
    case blank
    case ruled
    case grid
    case dotted
    case cornell

    public var displayName: String {
        switch self {
        case .blank: return "Blank"
        case .ruled: return "Ruled"
        case .grid: return "Grid"
        case .dotted: return "Dotted"
        case .cornell: return "Cornell"
        }
    }
}

public enum PaperTheme: String, Codable, CaseIterable, Hashable, Sendable {
    case light
    case cream
    case dark

    public var displayName: String {
        switch self {
        case .light: return "Light"
        case .cream: return "Cream"
        case .dark: return "Dark"
        }
    }
}

public struct NotebookPage: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var template: PaperTemplate
    public var paperTheme: PaperTheme
    public var width: Double
    public var height: Double
    public var elements: [CanvasElement]
    /// Content-addressed asset hash of an imported PDF page backing, if any.
    public var pdfAssetHash: String?
    public var createdAt: Date
    public var modifiedAt: Date

    public static let defaultWidth: Double = 768
    public static let defaultHeight: Double = 1024

    public init(
        id: String = UUID().uuidString,
        template: PaperTemplate = .blank,
        paperTheme: PaperTheme = .light,
        width: Double = NotebookPage.defaultWidth,
        height: Double = NotebookPage.defaultHeight,
        elements: [CanvasElement] = [],
        pdfAssetHash: String? = nil,
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.template = template
        self.paperTheme = paperTheme
        self.width = width
        self.height = height
        self.elements = elements
        self.pdfAssetHash = pdfAssetHash
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }
}

public struct BoardDocument: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var elements: [CanvasElement]
    /// Forward-compatible bag for Excalidraw `appState` fields not yet modeled.
    public var appState: [String: JSONValue]
    /// Embedded binary files referenced by `ImageElement.fileId`.
    public var files: [String: ExcalidrawEmbeddedFile]
    /// Top-level Excalidraw `source` URL.
    public var source: String
    /// Forward-compatible bag for unrecognized top-level document fields.
    public var extraFields: [String: JSONValue]
    public var createdAt: Date
    public var modifiedAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String = "Untitled Board",
        elements: [CanvasElement] = [],
        appState: [String: JSONValue] = [:],
        files: [String: ExcalidrawEmbeddedFile] = [:],
        source: String = "https://inkdraw.app",
        extraFields: [String: JSONValue] = [:],
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.elements = elements
        self.appState = appState
        self.files = files
        self.source = source
        self.extraFields = extraFields
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }
}

public struct NotebookDocument: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var pages: [NotebookPage]
    public var createdAt: Date
    public var modifiedAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String = "Untitled Notebook",
        pages: [NotebookPage] = [NotebookPage(template: .ruled, paperTheme: .light)],
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.pages = pages
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }
}
