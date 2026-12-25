import Foundation

public enum ExcalidrawCodecError: Error, LocalizedError, Equatable {
    case invalidDocument(String)
    case invalidElement(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDocument(let message):
            return "Invalid .excalidraw document: \(message)"
        case .invalidElement(let message):
            return "Invalid Excalidraw element: \(message)"
        }
    }
}

/// Lossless `.excalidraw` v2 JSON codec.
///
/// Every unknown key on the document root, `appState`, each element and each
/// `files` entry is preserved verbatim in an `extraFields` raw JSON bag, and
/// unrecognized element types decode into `CanvasElement.unknown`, so a
/// decode → encode round-trip loses zero data.
public enum ExcalidrawCodec {

    public static let defaultSource = "https://inkdraw.app"

    // MARK: - Public API

    public static func decode(_ data: Data) throws -> BoardDocument {
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ExcalidrawCodecError.invalidDocument("Could not parse JSON")
        }
        guard let root = value.objectValue else {
            throw ExcalidrawCodecError.invalidDocument("Root must be a JSON object")
        }
        return try decode(root: root)
    }

    public static func decode(root: [String: JSONValue]) throws -> BoardDocument {
        if let type = root["type"]?.stringValue, type != "excalidraw" {
            throw ExcalidrawCodecError.invalidDocument("Unexpected type \(type)")
        }
        guard let elementsValue = root["elements"], let elementValues = elementsValue.arrayValue else {
            throw ExcalidrawCodecError.invalidDocument("Missing elements array")
        }

        let files = decodeFiles(root["files"]?.objectValue ?? [:])
        let elements = try elementValues.map { value -> CanvasElement in
            guard let object = value.objectValue else {
                throw ExcalidrawCodecError.invalidElement("Element must be an object")
            }
            return try decodeElement(object, files: files)
        }

        var extraFields = root
        for key in ["type", "version", "source", "elements", "appState", "files"] {
            extraFields.removeValue(forKey: key)
        }

        return BoardDocument(
            id: UUID().uuidString,
            title: "Untitled Board",
            elements: elements,
            appState: root["appState"]?.objectValue ?? [:],
            files: files,
            source: root["source"]?.stringValue ?? defaultSource,
            extraFields: extraFields,
            createdAt: Date(timeIntervalSince1970: 0),
            modifiedAt: Date(timeIntervalSince1970: 0)
        )
    }

    public static func encode(_ board: BoardDocument, prettyPrinted: Bool = true) throws -> Data {
        let root = encodeJSONObject(board)
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        return try encoder.encode(JSONValue.object(root))
    }

    public static func encodeJSONObject(_ board: BoardDocument) -> [String: JSONValue] {
        var root = board.extraFields
        root["type"] = .string("excalidraw")
        root["version"] = .number(2)
        root["source"] = .string(board.source.isEmpty ? defaultSource : board.source)
        root["elements"] = .array(board.elements.map { .object(encodeElement($0)) })
        root["appState"] = .object(board.appState)
        root["files"] = .object(
            board.files.mapValues { .object(encodeFile($0)) }
        )
        return root
    }

    public static func encodeElement(_ element: CanvasElement) -> [String: JSONValue] {
        switch element {
        case .stroke(let stroke):
            return encodeStroke(stroke)
        case .shape(let shape):
            return encodeShape(shape)
        case .arrow(let arrow):
            return encodeArrow(arrow)
        case .text(let text):
            return encodeText(text)
        case .frame(let frame):
            return encodeFrame(frame)
        case .image(let image):
            return encodeImage(image)
        case .unknown(let unknown):
            return unknown.raw
        }
    }

    public static func decodeElement(
        _ object: [String: JSONValue],
        files: [String: ExcalidrawEmbeddedFile] = [:]
    ) throws -> CanvasElement {
        guard let type = object["type"]?.stringValue else {
            throw ExcalidrawCodecError.invalidElement("Element is missing type")
        }
        switch type {
        case "freedraw":
            return .stroke(decodeStroke(object))
        case "rectangle", "diamond", "ellipse", "line":
            return .shape(decodeShape(object, type: type))
        case "arrow":
            return .arrow(decodeArrow(object))
        case "text":
            return .text(decodeText(object))
        case "frame":
            return .frame(decodeFrame(object))
        case "image":
            return .image(decodeImage(object, files: files))
        default:
            return .unknown(UnknownElement(raw: object))
        }
    }

    // MARK: - Shared encode helpers

    private static func applyCommon(
        to dict: inout [String: JSONValue],
        extraFields: [String: JSONValue],
        id: String,
        type: String,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        angle: Double,
        strokeColor: String,
        backgroundColor: String,
        strokeWidth: Double,
        roughness: Int,
        opacity: Double,
        seed: UInt32,
        groupIds: [String],
        isDeleted: Bool,
        locked: Bool,
        customData: [String: JSONValue],
        frameId: String?,
        boundElements: [BoundElementRef]?,
        version: Int,
        versionNonce: Int,
        updated: Int,
        index: String?
    ) {
        dict = extraFields
        dict["id"] = .string(id)
        dict["type"] = .string(type)
        dict["x"] = .number(x)
        dict["y"] = .number(y)
        dict["width"] = .number(width)
        dict["height"] = .number(height)
        dict["angle"] = .number(angle)
        dict["strokeColor"] = .string(strokeColor)
        dict["backgroundColor"] = .string(backgroundColor)
        dict["strokeWidth"] = .number(strokeWidth)
        dict["roughness"] = .number(Double(roughness))
        dict["opacity"] = .number((opacity * 100 * 1e9).rounded() / 1e9)
        dict["groupIds"] = .array(groupIds.map { .string($0) })
        dict["seed"] = .number(Double(seed))
        dict["version"] = .number(Double(version))
        dict["versionNonce"] = .number(Double(versionNonce))
        dict["isDeleted"] = .bool(isDeleted)
        dict["locked"] = .bool(locked)
        dict["updated"] = .number(Double(updated))
        dict["frameId"] = frameId.map { .string($0) } ?? .null
        dict["index"] = index.map { .string($0) } ?? .null
        if let boundElements {
            dict["boundElements"] = .array(boundElements.map { ref in
                .object([
                    "id": .string(ref.id),
                    "type": .string(ref.type.rawValue),
                ])
            })
        } else {
            dict["boundElements"] = .null
        }
        if customData.isEmpty {
            if extraFields["customData"] == .null {
                dict["customData"] = .null
            } else {
                dict.removeValue(forKey: "customData")
            }
        } else {
            dict["customData"] = .object(customData)
        }
    }

    private static func encodePointArray(_ points: [Point2D]) -> JSONValue {
        .array(points.map { point in
            .array([.number(point.x), .number(point.y)])
        })
    }

    private static func encodeRoundness(_ roundness: Roundness?) -> JSONValue {
        guard let roundness else { return .null }
        var object: [String: JSONValue] = ["type": .number(Double(roundness.type))]
        if let value = roundness.value {
            object["value"] = .number(value)
        }
        return .object(object)
    }

    private static func encodeBinding(_ binding: ArrowBinding?) -> JSONValue {
        guard let binding else { return .null }
        var object: [String: JSONValue] = [
            "elementId": .string(binding.elementId),
            "focus": .number(binding.focus),
            "gap": .number(binding.gap),
        ]
        if let fixedPoint = binding.fixedPoint {
            object["fixedPoint"] = .array([.number(fixedPoint.x), .number(fixedPoint.y)])
        } else {
            object["fixedPoint"] = .null
        }
        return .object(object)
    }

    private static func encodeStroke(_ stroke: StrokeElement) -> [String: JSONValue] {
        var dict: [String: JSONValue] = [:]
        applyCommon(
            to: &dict,
            extraFields: stroke.extraFields,
            id: stroke.id,
            type: "freedraw",
            x: stroke.x,
            y: stroke.y,
            width: stroke.width,
            height: stroke.height,
            angle: stroke.angle,
            strokeColor: stroke.strokeColor,
            backgroundColor: stroke.backgroundColor,
            strokeWidth: stroke.strokeWidth,
            roughness: stroke.roughness,
            opacity: stroke.opacity,
            seed: stroke.seed,
            groupIds: stroke.groupIds,
            isDeleted: stroke.isDeleted,
            locked: stroke.locked,
            customData: mergedCustomData(
                stroke.customData,
                inkDraw: ["penStyle": .string(stroke.penStyle.rawValue)]
            ),
            frameId: stroke.frameId,
            boundElements: stroke.boundElements,
            version: stroke.version,
            versionNonce: stroke.versionNonce,
            updated: stroke.updated,
            index: stroke.index
        )
        dict["strokeStyle"] = stroke.extraFields["strokeStyle"] ?? .string(StrokeStyle.solid.rawValue)
        dict["points"] = .array(stroke.points.map { point in
            .array([.number(point.x), .number(point.y)])
        })
        if !stroke.points.isEmpty {
            dict["pressures"] = .array(stroke.points.map { .number($0.pressure) })
        } else if let existing = stroke.extraFields["pressures"] {
            dict["pressures"] = existing
        }
        if let existing = stroke.extraFields["simulatePressure"] {
            dict["simulatePressure"] = existing
        } else {
            dict["simulatePressure"] = .bool(false)
        }
        if let existing = stroke.extraFields["lastCommittedPoint"] {
            dict["lastCommittedPoint"] = existing
        }
        return dict
    }

    private static func encodeShape(_ shape: ShapeElement) -> [String: JSONValue] {
        let isTriangle = shape.shapeKind == .triangle
        let type: String
        switch shape.shapeKind {
        case .rectangle: type = "rectangle"
        case .diamond: type = "diamond"
        case .ellipse: type = "ellipse"
        case .line, .triangle: type = "line"
        }

        var customData: [String: JSONValue] = [:]
        if isTriangle {
            customData = mergedCustomData(
                shape.customData,
                inkDraw: ["shapeKind": .string(ShapeKind.triangle.rawValue)]
            )
        } else {
            customData = shape.customData
        }

        var dict: [String: JSONValue] = [:]
        applyCommon(
            to: &dict,
            extraFields: shape.extraFields,
            id: shape.id,
            type: type,
            x: shape.x,
            y: shape.y,
            width: shape.width,
            height: shape.height,
            angle: shape.angle,
            strokeColor: shape.strokeColor,
            backgroundColor: shape.backgroundColor,
            strokeWidth: shape.strokeWidth,
            roughness: shape.roughness,
            opacity: shape.opacity,
            seed: shape.seed,
            groupIds: shape.groupIds,
            isDeleted: shape.isDeleted,
            locked: shape.locked,
            customData: customData,
            frameId: shape.frameId,
            boundElements: shape.boundElements,
            version: shape.version,
            versionNonce: shape.versionNonce,
            updated: shape.updated,
            index: shape.index
        )
        dict["fillStyle"] = shape.extraFields["fillStyle"] ?? .string(shape.fillStyle.rawValue)
        dict["strokeStyle"] = shape.extraFields["strokeStyle"] ?? .string(shape.strokeStyle.rawValue)
        dict["roundness"] = encodeRoundness(shape.roundness)
        if shape.shapeKind == .line || isTriangle {
            let points: [Point2D]
            if isTriangle {
                points = [
                    Point2D(x: shape.width * 0.5, y: 0),
                    Point2D(x: shape.width, y: shape.height),
                    Point2D(x: 0, y: shape.height),
                    Point2D(x: shape.width * 0.5, y: 0),
                ]
            } else if shape.points.count >= 2 {
                points = shape.points
            } else {
                points = [Point2D(x: 0, y: 0), Point2D(x: shape.width, y: shape.height)]
            }
            dict["points"] = encodePointArray(points)
            dict["lastCommittedPoint"] = shape.extraFields["lastCommittedPoint"] ?? .null
        }
        return dict
    }

    private static func encodeArrow(_ arrow: ArrowElement) -> [String: JSONValue] {
        var dict: [String: JSONValue] = [:]
        applyCommon(
            to: &dict,
            extraFields: arrow.extraFields,
            id: arrow.id,
            type: "arrow",
            x: arrow.x,
            y: arrow.y,
            width: arrow.width,
            height: arrow.height,
            angle: arrow.angle,
            strokeColor: arrow.strokeColor,
            backgroundColor: arrow.backgroundColor,
            strokeWidth: arrow.strokeWidth,
            roughness: arrow.roughness,
            opacity: arrow.opacity,
            seed: arrow.seed,
            groupIds: arrow.groupIds,
            isDeleted: arrow.isDeleted,
            locked: arrow.locked,
            customData: arrow.customData,
            frameId: arrow.frameId,
            boundElements: arrow.boundElements,
            version: arrow.version,
            versionNonce: arrow.versionNonce,
            updated: arrow.updated,
            index: arrow.index
        )
        dict["strokeStyle"] = arrow.extraFields["strokeStyle"] ?? .string(arrow.strokeStyle.rawValue)
        dict["fillStyle"] = arrow.extraFields["fillStyle"] ?? .string(ShapeFillStyle.hachure.rawValue)
        dict["roundness"] = encodeRoundness(arrow.roundness)
        dict["elbowed"] = .bool(arrow.elbowed)
        dict["points"] = encodePointArray(
            arrow.points.count >= 2
                ? arrow.points
                : [Point2D(x: 0, y: 0), Point2D(x: arrow.width, y: arrow.height)]
        )
        dict["startArrowhead"] = arrow.extraFields["startArrowhead"]
            ?? (arrow.arrowheadStartStyle == .none ? .null : .string(arrow.arrowheadStartStyle.rawValue))
        dict["endArrowhead"] = arrow.extraFields["endArrowhead"]
            ?? (arrow.arrowheadEndStyle == .none ? .null : .string(arrow.arrowheadEndStyle.rawValue))
        dict["startBinding"] = encodeBinding(arrow.startBinding)
        dict["endBinding"] = encodeBinding(arrow.endBinding)
        dict["lastCommittedPoint"] = arrow.extraFields["lastCommittedPoint"] ?? .null
        return dict
    }

    private static func encodeFontFamily(_ family: FontFamily) -> Int {
        switch family {
        case .handDrawn: return 1
        case .normal: return 2
        case .code: return 3
        }
    }

    private static func encodeText(_ text: TextElement) -> [String: JSONValue] {
        var dict: [String: JSONValue] = [:]
        applyCommon(
            to: &dict,
            extraFields: text.extraFields,
            id: text.id,
            type: "text",
            x: text.x,
            y: text.y,
            width: text.width,
            height: text.height,
            angle: text.angle,
            strokeColor: text.strokeColor,
            backgroundColor: text.backgroundColor,
            strokeWidth: text.strokeWidth,
            roughness: text.roughness,
            opacity: text.opacity,
            seed: text.seed,
            groupIds: text.groupIds,
            isDeleted: text.isDeleted,
            locked: text.locked,
            customData: text.customData,
            frameId: text.frameId,
            boundElements: text.boundElements,
            version: text.version,
            versionNonce: text.versionNonce,
            updated: text.updated,
            index: text.index
        )
        dict["text"] = .string(text.text)
        dict["originalText"] = .string(text.originalText ?? text.text)
        dict["fontSize"] = .number(text.fontSize)
        dict["fontFamily"] = .number(Double(text.excalidrawFontFamily ?? encodeFontFamily(text.fontFamily)))
        dict["textAlign"] = .string(text.textAlign.rawValue)
        dict["verticalAlign"] = .string(text.verticalAlign.rawValue)
        dict["containerId"] = text.containerId.map { .string($0) } ?? .null
        if let lineHeight = text.lineHeight {
            dict["lineHeight"] = .number(lineHeight)
        }
        return dict
    }

    private static func encodeFrame(_ frame: FrameElement) -> [String: JSONValue] {
        var dict: [String: JSONValue] = [:]
        applyCommon(
            to: &dict,
            extraFields: frame.extraFields,
            id: frame.id,
            type: "frame",
            x: frame.x,
            y: frame.y,
            width: frame.width,
            height: frame.height,
            angle: frame.angle,
            strokeColor: frame.strokeColor,
            backgroundColor: frame.backgroundColor,
            strokeWidth: frame.strokeWidth,
            roughness: frame.roughness,
            opacity: frame.opacity,
            seed: frame.seed,
            groupIds: frame.groupIds,
            isDeleted: frame.isDeleted,
            locked: frame.locked,
            customData: frame.customData,
            frameId: frame.frameId,
            boundElements: frame.boundElements,
            version: frame.version,
            versionNonce: frame.versionNonce,
            updated: frame.updated,
            index: frame.index
        )
        dict["name"] = frame.name.map { .string($0) } ?? .null
        return dict
    }

    private static func encodeImage(_ image: ImageElement) -> [String: JSONValue] {
        var dict: [String: JSONValue] = [:]
        applyCommon(
            to: &dict,
            extraFields: image.extraFields,
            id: image.id,
            type: "image",
            x: image.x,
            y: image.y,
            width: image.width,
            height: image.height,
            angle: image.angle,
            strokeColor: image.strokeColor,
            backgroundColor: image.backgroundColor,
            strokeWidth: image.strokeWidth,
            roughness: image.roughness,
            opacity: image.opacity,
            seed: image.seed,
            groupIds: image.groupIds,
            isDeleted: image.isDeleted,
            locked: image.locked,
            customData: image.customData,
            frameId: image.frameId,
            boundElements: image.boundElements,
            version: image.version,
            versionNonce: image.versionNonce,
            updated: image.updated,
            index: image.index
        )
        dict["fileId"] = .string(image.fileId)
        dict["status"] = image.extraFields["status"] ?? .string("saved")
        dict["scale"] = image.extraFields["scale"] ?? .array([.number(1), .number(1)])
        dict["crop"] = image.extraFields["crop"] ?? .null
        if image.naturalWidth > 0 { dict["naturalWidth"] = .number(image.naturalWidth) }
        if image.naturalHeight > 0 { dict["naturalHeight"] = .number(image.naturalHeight) }
        return dict
    }

    private static func encodeFile(_ file: ExcalidrawEmbeddedFile) -> [String: JSONValue] {
        var dict = file.extraFields
        dict["id"] = .string(file.id)
        dict["mimeType"] = .string(file.mimeType)
        dict["dataURL"] = .string(file.dataURL)
        dict["created"] = .number(Double(file.created))
        dict["lastRetrieved"] = .number(Double(file.lastRetrieved))
        return dict
    }

    private static func mergedCustomData(
        _ base: [String: JSONValue],
        inkDraw additions: [String: JSONValue]
    ) -> [String: JSONValue] {
        var result = base
        var ink = result["inkDraw"]?.objectValue ?? [:]
        for (key, value) in additions {
            ink[key] = value
        }
        result["inkDraw"] = .object(ink)
        return result
    }

    // MARK: - Shared decode helpers

    private static func decodeCommon(_ object: [String: JSONValue]) -> (
        values: [String: JSONValue],
        customData: [String: JSONValue],
        boundElements: [BoundElementRef]?
    ) {
        var remaining = object
        let commonKeys = [
            "id", "type", "x", "y", "width", "height", "angle", "strokeColor",
            "backgroundColor", "strokeWidth", "roughness", "opacity", "groupIds",
            "frameId", "boundElements", "seed", "version", "versionNonce",
            "isDeleted", "locked", "updated", "index", "customData",
        ]
        var values: [String: JSONValue] = [:]
        for key in commonKeys {
            if let value = remaining.removeValue(forKey: key) {
                values[key] = value
            }
        }

        let customData = object["customData"]?.objectValue ?? [:]

        if object["customData"] == .null {
            remaining["customData"] = .null
        }

        var boundElements: [BoundElementRef]?
        if let array = object["boundElements"]?.arrayValue {
            boundElements = array.compactMap { value -> BoundElementRef? in
                guard let refObject = value.objectValue,
                      let id = refObject["id"]?.stringValue,
                      let type = refObject["type"]?.stringValue
                else { return nil }
                return BoundElementRef(id: id, type: BoundElementType(rawValue: type))
            }
        }

        values["extraFields"] = .object(remaining)
        return (values, customData, boundElements)
    }

    private static func dbl(_ values: [String: JSONValue], _ key: String, default fallback: Double = 0) -> Double {
        values[key]?.numberValue ?? fallback
    }

    private static func int(_ values: [String: JSONValue], _ key: String, default fallback: Int = 0) -> Int {
        guard let number = values[key]?.numberValue else { return fallback }
        return Int(clamped: number)
    }

    private static func str(_ values: [String: JSONValue], _ key: String, default fallback: String = "") -> String {
        values[key]?.stringValue ?? fallback
    }

    private static func boolean(_ values: [String: JSONValue], _ key: String, default fallback: Bool = false) -> Bool {
        values[key]?.boolValue ?? fallback
    }

    private static func decodeExtra(_ values: [String: JSONValue]) -> [String: JSONValue] {
        values["extraFields"]?.objectValue ?? [:]
    }

    private static func decodeOpacity(_ values: [String: JSONValue]) -> Double {
        guard let raw = values["opacity"]?.numberValue else { return 1 }
        return min(max(raw / 100.0, 0), 1)
    }

    private static func decodeGroupIds(_ values: [String: JSONValue]) -> [String] {
        values["groupIds"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    private static func decodeSeed(_ values: [String: JSONValue]) -> UInt32 {
        guard let raw = values["seed"]?.numberValue else { return 1 }
        return UInt32(clamping: Int(clamped: raw))
    }

    private static func decodeOptionalString(_ value: JSONValue?) -> String? {
        guard let value, value != .null else { return nil }
        return value.stringValue
    }

    private static func decodePoints(_ value: JSONValue?) -> [Point2D] {
        guard let array = value?.arrayValue else { return [] }
        var points: [Point2D] = []
        points.reserveCapacity(array.count)
        for item in array {
            if let pair = item.arrayValue, pair.count >= 2,
               let x = pair[0].numberValue, let y = pair[1].numberValue
            {
                points.append(Point2D(x: x, y: y))
            }
        }
        return points
    }

    private static func decodeRoundness(_ value: JSONValue?) -> Roundness? {
        guard let object = value?.objectValue, let type = object["type"]?.numberValue else {
            return nil
        }
        return Roundness(type: Int(clamped: type), value: object["value"]?.numberValue)
    }

    private static func decodeBinding(_ value: JSONValue?) -> ArrowBinding? {
        guard let object = value?.objectValue,
              let elementId = object["elementId"]?.stringValue
        else { return nil }
        var fixedPoint: Point2D?
        if let array = object["fixedPoint"]?.arrayValue, array.count >= 2,
           let x = array[0].numberValue, let y = array[1].numberValue
        {
            fixedPoint = Point2D(x: x, y: y)
        }
        return ArrowBinding(
            elementId: elementId,
            focus: object["focus"]?.numberValue ?? 0,
            gap: object["gap"]?.numberValue ?? 0,
            fixedPoint: fixedPoint
        )
    }

    /// Leaves a style name in the extra fields when we have no case for it.
    private static func keepOnlyUnknown<Style: RawRepresentable>(
        _: Style.Type, _ key: String, in extra: inout [String: JSONValue]
    ) where Style.RawValue == String {
        guard let name = extra[key]?.stringValue, Style(rawValue: name) == nil else {
            extra.removeValue(forKey: key)
            return
        }
    }

    private static func decodeArrowhead(_ value: JSONValue?) -> ArrowheadStyle {
        guard let raw = value?.stringValue else { return .none }
        return ArrowheadStyle(rawValue: raw) ?? .none
    }

    // MARK: - Files

    private static func decodeFiles(_ raw: [String: JSONValue]) -> [String: ExcalidrawEmbeddedFile] {
        var result: [String: ExcalidrawEmbeddedFile] = [:]
        for (key, value) in raw {
            guard let object = value.objectValue else { continue }
            var remaining = object
            let id = decodeOptionalString(remaining.removeValue(forKey: "id")) ?? key
            let mimeType = decodeOptionalString(remaining.removeValue(forKey: "mimeType")) ?? "image/png"
            let dataURL = decodeOptionalString(remaining.removeValue(forKey: "dataURL")) ?? ""
            let created = Int(clamped: remaining.removeValue(forKey: "created")?.numberValue ?? 0)
            let lastRetrieved = Int(clamped: remaining.removeValue(forKey: "lastRetrieved")?.numberValue ?? 0)
            result[key] = ExcalidrawEmbeddedFile(
                id: id,
                mimeType: mimeType,
                dataURL: dataURL,
                created: created,
                lastRetrieved: lastRetrieved,
                extraFields: remaining
            )
        }
        return result
    }

    // MARK: - Element decoders

    private static func decodeStroke(_ object: [String: JSONValue]) -> StrokeElement {
        let common = decodeCommon(object)
        let values = common.values
        var extra = decodeExtra(values)

        var penStyle: PenStyle = .ballpoint
        if let inkStyle = common.customData["inkDraw"]?.objectValue?["penStyle"]?.stringValue,
           let parsed = PenStyle(rawValue: inkStyle)
        {
            penStyle = parsed
        }

        let rawPoints = object["points"]?.arrayValue ?? []
        let pressures = object["pressures"]?.arrayValue?.compactMap(\.numberValue) ?? []
        var points: [StrokePoint] = []
        points.reserveCapacity(rawPoints.count)
        for (index, item) in rawPoints.enumerated() {
            guard let pair = item.arrayValue, pair.count >= 2,
                  let x = pair[0].numberValue, let y = pair[1].numberValue
            else { continue }
            let pressure = index < pressures.count ? pressures[index] : 0.5
            points.append(StrokePoint(x: x, y: y, pressure: pressure))
        }

        extra.removeValue(forKey: "points")
        if !rawPoints.isEmpty {
            extra.removeValue(forKey: "pressures")
        }
        if extra["strokeStyle"]?.stringValue == StrokeStyle.solid.rawValue {
            extra.removeValue(forKey: "strokeStyle")
        }
        if extra["simulatePressure"]?.boolValue == false {
            extra.removeValue(forKey: "simulatePressure")
        }

        return StrokeElement(
            id: str(values, "id"),
            x: dbl(values, "x"),
            y: dbl(values, "y"),
            width: dbl(values, "width"),
            height: dbl(values, "height"),
            angle: dbl(values, "angle"),
            strokeColor: str(values, "strokeColor", default: "#1e1e1e"),
            backgroundColor: str(values, "backgroundColor", default: "transparent"),
            opacity: decodeOpacity(values),
            strokeWidth: dbl(values, "strokeWidth", default: 4),
            roughness: int(values, "roughness", default: 0),
            seed: decodeSeed(values),
            groupIds: decodeGroupIds(values),
            isDeleted: boolean(values, "isDeleted"),
            locked: boolean(values, "locked"),
            customData: common.customData,
            points: points,
            penStyle: penStyle,
            frameId: decodeOptionalString(values["frameId"]),
            boundElements: common.boundElements,
            version: int(values, "version", default: 1),
            versionNonce: int(values, "versionNonce"),
            updated: int(values, "updated"),
            index: decodeOptionalString(values["index"]),
            extraFields: extra
        )
    }

    private static func decodeShape(_ object: [String: JSONValue], type: String) -> ShapeElement {
        let common = decodeCommon(object)
        let values = common.values
        var extra = decodeExtra(values)
        for key in ["roundness", "points"] {
            extra.removeValue(forKey: key)
        }
        keepOnlyUnknown(ShapeFillStyle.self, "fillStyle", in: &extra)
        keepOnlyUnknown(StrokeStyle.self, "strokeStyle", in: &extra)
        if extra["lastCommittedPoint"] == .null {
            extra.removeValue(forKey: "lastCommittedPoint")
        }
        var shapeKind: ShapeKind
        switch type {
        case "rectangle": shapeKind = .rectangle
        case "diamond": shapeKind = .diamond
        case "ellipse": shapeKind = .ellipse
        default:
            if common.customData["inkDraw"]?.objectValue?["shapeKind"]?.stringValue == "triangle" {
                shapeKind = .triangle
            } else {
                shapeKind = .line
            }
        }

        let fillStyle = ShapeFillStyle(
            rawValue: object["fillStyle"]?.stringValue ?? ""
        ) ?? .hachure
        let strokeStyle = StrokeStyle(
            rawValue: object["strokeStyle"]?.stringValue ?? ""
        ) ?? .solid
        let roundness = decodeRoundness(object["roundness"])
        let points = decodePoints(object["points"])
        let cornerRadius: Double
        if type == "rectangle", let roundness, roundness.type == 2, let value = roundness.value {
            cornerRadius = value
        } else {
            cornerRadius = 0
        }

        return ShapeElement(
            id: str(values, "id"),
            x: dbl(values, "x"),
            y: dbl(values, "y"),
            width: dbl(values, "width"),
            height: dbl(values, "height"),
            angle: dbl(values, "angle"),
            strokeColor: str(values, "strokeColor", default: "#1e1e1e"),
            backgroundColor: str(values, "backgroundColor", default: "transparent"),
            opacity: decodeOpacity(values),
            strokeWidth: dbl(values, "strokeWidth", default: 2),
            roughness: int(values, "roughness", default: 1),
            seed: decodeSeed(values),
            groupIds: decodeGroupIds(values),
            isDeleted: boolean(values, "isDeleted"),
            locked: boolean(values, "locked"),
            customData: common.customData,
            shapeKind: shapeKind,
            fillStyle: fillStyle,
            strokeStyle: strokeStyle,
            cornerRadius: cornerRadius,
            points: shapeKind == .line ? points : [],
            roundness: roundness,
            frameId: decodeOptionalString(values["frameId"]),
            boundElements: common.boundElements,
            version: int(values, "version", default: 1),
            versionNonce: int(values, "versionNonce"),
            updated: int(values, "updated"),
            index: decodeOptionalString(values["index"]),
            extraFields: extra
        )
    }

    private static func decodeArrow(_ object: [String: JSONValue]) -> ArrowElement {
        let common = decodeCommon(object)
        let values = common.values
        var extra = decodeExtra(values)
        for key in ["roundness", "elbowed", "points", "startBinding", "endBinding"] {
            extra.removeValue(forKey: key)
        }
        keepOnlyUnknown(StrokeStyle.self, "strokeStyle", in: &extra)
        keepOnlyUnknown(ArrowheadStyle.self, "startArrowhead", in: &extra)
        keepOnlyUnknown(ArrowheadStyle.self, "endArrowhead", in: &extra)
        if extra["lastCommittedPoint"] == .null {
            extra.removeValue(forKey: "lastCommittedPoint")
        }
        if extra["fillStyle"]?.stringValue == ShapeFillStyle.hachure.rawValue {
            extra.removeValue(forKey: "fillStyle")
        }
        return ArrowElement(
            id: str(values, "id"),
            x: dbl(values, "x"),
            y: dbl(values, "y"),
            width: dbl(values, "width"),
            height: dbl(values, "height"),
            angle: dbl(values, "angle"),
            strokeColor: str(values, "strokeColor", default: "#1e1e1e"),
            backgroundColor: str(values, "backgroundColor", default: "transparent"),
            opacity: decodeOpacity(values),
            strokeWidth: dbl(values, "strokeWidth", default: 2),
            roughness: int(values, "roughness", default: 1),
            seed: decodeSeed(values),
            groupIds: decodeGroupIds(values),
            isDeleted: boolean(values, "isDeleted"),
            locked: boolean(values, "locked"),
            customData: common.customData,
            points: decodePoints(object["points"]),
            strokeStyle: StrokeStyle(rawValue: object["strokeStyle"]?.stringValue ?? "") ?? .solid,
            arrowheadStart: false,
            arrowheadEnd: false,
            elbowed: object["elbowed"]?.boolValue ?? false,
            startElementId: nil,
            endElementId: nil,
            startBinding: decodeBinding(object["startBinding"]),
            endBinding: decodeBinding(object["endBinding"]),
            arrowheadStartStyle: decodeArrowhead(object["startArrowhead"]),
            arrowheadEndStyle: decodeArrowhead(object["endArrowhead"]),
            roundness: decodeRoundness(object["roundness"]),
            frameId: decodeOptionalString(values["frameId"]),
            boundElements: common.boundElements,
            version: int(values, "version", default: 1),
            versionNonce: int(values, "versionNonce"),
            updated: int(values, "updated"),
            index: decodeOptionalString(values["index"]),
            extraFields: extra
        )
    }

    private static func decodeText(_ object: [String: JSONValue]) -> TextElement {
        let common = decodeCommon(object)
        let values = common.values
        var extra = decodeExtra(values)
        for key in [
            "text", "originalText", "fontSize", "fontFamily", "textAlign",
            "verticalAlign", "containerId", "lineHeight",
        ] {
            extra.removeValue(forKey: key)
        }

        let rawFont = object["fontFamily"]?.numberValue.map { Int(clamped: $0) }
        var family: FontFamily = .handDrawn
        var storedRawFont: Int?
        if let rawFont {
            switch rawFont {
            case 1, 5:
                family = .handDrawn
            case 2, 6, 7, 8:
                family = .normal
            case 3:
                family = .code
            default:
                family = .handDrawn
            }
            if ![1, 2, 3].contains(rawFont) {
                storedRawFont = rawFont
            }
        }

        let textValue = object["text"]?.stringValue ?? ""
        let decodedOriginal = decodeOptionalString(object["originalText"])
        let originalText = decodedOriginal == textValue ? nil : decodedOriginal

        return TextElement(
            id: str(values, "id"),
            x: dbl(values, "x"),
            y: dbl(values, "y"),
            width: dbl(values, "width"),
            height: dbl(values, "height"),
            angle: dbl(values, "angle"),
            strokeColor: str(values, "strokeColor", default: "#1e1e1e"),
            backgroundColor: str(values, "backgroundColor", default: "transparent"),
            opacity: decodeOpacity(values),
            strokeWidth: dbl(values, "strokeWidth", default: 0),
            roughness: int(values, "roughness", default: 1),
            seed: decodeSeed(values),
            groupIds: decodeGroupIds(values),
            isDeleted: boolean(values, "isDeleted"),
            locked: boolean(values, "locked"),
            customData: common.customData,
            text: textValue,
            originalText: originalText,
            fontSize: object["fontSize"]?.numberValue ?? 20,
            fontFamily: family,
            textAlign: TextAlign(rawValue: object["textAlign"]?.stringValue ?? "") ?? .left,
            verticalAlign: VerticalAlign(rawValue: object["verticalAlign"]?.stringValue ?? "") ?? .top,
            containerId: decodeOptionalString(object["containerId"]),
            lineHeight: object["lineHeight"]?.numberValue,
            excalidrawFontFamily: storedRawFont,
            frameId: decodeOptionalString(values["frameId"]),
            boundElements: common.boundElements,
            version: int(values, "version", default: 1),
            versionNonce: int(values, "versionNonce"),
            updated: int(values, "updated"),
            index: decodeOptionalString(values["index"]),
            extraFields: extra
        )
    }

    private static func decodeFrame(_ object: [String: JSONValue]) -> FrameElement {
        let common = decodeCommon(object)
        let values = common.values
        var extra = decodeExtra(values)
        extra.removeValue(forKey: "name")
        return FrameElement(
            id: str(values, "id"),
            x: dbl(values, "x"),
            y: dbl(values, "y"),
            width: dbl(values, "width"),
            height: dbl(values, "height"),
            angle: dbl(values, "angle"),
            strokeColor: str(values, "strokeColor", default: "#1e1e1e"),
            backgroundColor: str(values, "backgroundColor", default: "transparent"),
            opacity: decodeOpacity(values),
            strokeWidth: dbl(values, "strokeWidth", default: 1),
            roughness: int(values, "roughness", default: 0),
            seed: decodeSeed(values),
            groupIds: decodeGroupIds(values),
            isDeleted: boolean(values, "isDeleted"),
            locked: boolean(values, "locked"),
            customData: common.customData,
            name: decodeOptionalString(object["name"]),
            frameId: decodeOptionalString(values["frameId"]),
            boundElements: common.boundElements,
            version: int(values, "version", default: 1),
            versionNonce: int(values, "versionNonce"),
            updated: int(values, "updated"),
            index: decodeOptionalString(values["index"]),
            extraFields: extra
        )
    }

    private static func decodeImage(
        _ object: [String: JSONValue],
        files: [String: ExcalidrawEmbeddedFile]
    ) -> ImageElement {
        let common = decodeCommon(object)
        let values = common.values
        var extra = decodeExtra(values)
        extra.removeValue(forKey: "fileId")
        extra.removeValue(forKey: "naturalWidth")
        extra.removeValue(forKey: "naturalHeight")
        if extra["status"] == .string("saved") { extra.removeValue(forKey: "status") }
        if extra["crop"] == .null { extra.removeValue(forKey: "crop") }
        if let scale = extra["scale"]?.arrayValue,
           scale == [.number(1), .number(1)]
        {
            extra.removeValue(forKey: "scale")
        }
        let fileId = object["fileId"]?.stringValue ?? ""
        let mimeType = files[fileId]?.mimeType
            ?? object["mimeType"]?.stringValue
            ?? "image/png"
        return ImageElement(
            id: str(values, "id"),
            x: dbl(values, "x"),
            y: dbl(values, "y"),
            width: dbl(values, "width"),
            height: dbl(values, "height"),
            angle: dbl(values, "angle"),
            strokeColor: str(values, "strokeColor", default: "transparent"),
            backgroundColor: str(values, "backgroundColor", default: "transparent"),
            opacity: decodeOpacity(values),
            strokeWidth: dbl(values, "strokeWidth", default: 0),
            roughness: int(values, "roughness", default: 0),
            seed: decodeSeed(values),
            groupIds: decodeGroupIds(values),
            isDeleted: boolean(values, "isDeleted"),
            locked: boolean(values, "locked"),
            customData: common.customData,
            fileId: fileId,
            mimeType: mimeType,
            naturalWidth: object["naturalWidth"]?.numberValue ?? 0,
            naturalHeight: object["naturalHeight"]?.numberValue ?? 0,
            frameId: decodeOptionalString(values["frameId"]),
            boundElements: common.boundElements,
            version: int(values, "version", default: 1),
            versionNonce: int(values, "versionNonce"),
            updated: int(values, "updated"),
            index: decodeOptionalString(values["index"]),
            extraFields: extra
        )
    }
}
