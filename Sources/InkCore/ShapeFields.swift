import Foundation

/// Checks the type of every field the codec reads. It puts a default in place
/// of a value it cannot read, so `"x": "wide"` would draw a shape at 0.
///
/// A missing field is fine, and so is `null`, except for a position or a size:
/// `null` is what JavaScript writes for a number that was not one. Lists of
/// ids may hold entries we do not know, because nothing is made up for those.
enum ShapeFields {
    static func areReadable(_ shape: JSONValue) -> Bool {
        guard let fields = shape.objectValue else { return false }
        func all(_ keys: [String], _ isRight: (JSONValue) -> Bool) -> Bool {
            keys.allSatisfy { key in fields[key].map { $0 == .null || isRight($0) } ?? true }
        }
        func isNumber(_ value: JSONValue) -> Bool { value.numberValue != nil }
        func isText(_ value: JSONValue) -> Bool { value.stringValue != nil }
        func isYesOrNo(_ value: JSONValue) -> Bool { value.boolValue != nil }
        func isList(_ value: JSONValue) -> Bool { value.arrayValue != nil }
        func isPoint(_ value: JSONValue) -> Bool {
            guard let numbers = value.arrayValue, numbers.count >= 2 else { return false }
            return isNumber(numbers[0]) && isNumber(numbers[1])
        }
        func isBinding(_ value: JSONValue) -> Bool {
            guard value["elementId"]?.stringValue != nil else { return false }
            return ["focus", "gap"].allSatisfy { value[$0].map { $0 == .null || isNumber($0) } ?? true }
                && value["fixedPoint"].map { $0 == .null || isPoint($0) } ?? true
        }
        func isRoundness(_ value: JSONValue) -> Bool {
            value["type"]?.numberValue != nil && value["value"].map { $0 == .null || isNumber($0) } ?? true
        }

        guard ["x", "y", "width", "height", "points"].allSatisfy({ fields[$0] != .null }),
              all(["x", "y", "width", "height", "angle", "strokeWidth", "roughness", "opacity", "seed",
                   "version", "versionNonce", "updated"], isNumber),
              all(["strokeColor", "backgroundColor", "frameId"], isText),
              all(["isDeleted", "locked"], isYesOrNo),
              all(["groupIds", "boundElements"], isList),
              all(["customData"], { $0.objectValue != nil })
        else { return false }

        let areStyles = all(["fillStyle", "strokeStyle"], isText) && all(["roundness"], isRoundness)
        let arePoints = all(["points"], { $0.arrayValue?.allSatisfy(isPoint) == true })
        switch fields["type"]?.stringValue {
        case "rectangle", "diamond", "ellipse": return areStyles
        case "line": return areStyles && arePoints
        case "arrow":
            return areStyles && arePoints && all(["startArrowhead", "endArrowhead"], isText)
                && all(["startBinding", "endBinding"], isBinding) && all(["elbowed"], isYesOrNo)
        case "freedraw":
            return arePoints && all(["pressures"], { $0.arrayValue?.allSatisfy(isNumber) == true })
        case "text":
            return all(["text", "originalText", "textAlign", "verticalAlign", "containerId"], isText)
                && all(["fontSize", "fontFamily", "lineHeight"], isNumber)
        case "image": return all(["fileId"], isText) && all(["naturalWidth", "naturalHeight"], isNumber)
        case "frame": return all(["name"], isText)
        default: return true
        }
    }
}
