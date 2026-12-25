import Foundation

/// Caller-supplied text echoed back in an error message, cut down and
/// flattened so a hostile or huge value cannot flood the reply. Secrets go
/// before the cut, which would leave half a key that looks like nothing.
///
/// Only the beginning is read, however long the text is.
public func truncatedForMessage(_ text: String, limit: Int = 60) -> String {
    let whole = text.drop { $0.isWhitespace }
    var start = whole.prefix(limit + 1_000)
    let isCut = start.endIndex < whole.endIndex
    // The last word goes on past what was read, so it may be half a secret.
    if isCut { start = start[..<(start.lastIndex { $0.isWhitespace } ?? start.startIndex)] }
    let flattened = blackedOut(String(start))
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard flattened.count > limit || isCut else { return flattened }
    return String(flattened.prefix(limit)) + "…"
}

/// Ranks candidate names by likeness to `query`: edit distance first,
/// then the length of the shared prefix, then alphabetical order.
public enum ClosestNames {
    /// Characters of the query and each candidate that take part in the
    /// edit-distance comparison. A hostile or huge path must not turn the
    /// suggestion ranking into quadratic work.
    public static let comparisonLimit = 200

    public static func rank(_ query: String, among candidates: [String], limit: Int = 3) -> [String] {
        let loweredQuery = String(query.lowercased().prefix(comparisonLimit))
        return candidates
            .sorted { lhs, rhs in
                let left = score(lhs.lowercased(), query: loweredQuery)
                let right = score(rhs.lowercased(), query: loweredQuery)
                if left.distance != right.distance { return left.distance < right.distance }
                if left.prefix != right.prefix { return left.prefix > right.prefix }
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
            .prefix(limit)
            .map { truncatedForMessage($0, limit: 80) }
    }

    /// "No project called X. Closest: Y, Z." — or says there are none yet.
    public static func unknownMessage(kind: String, query: String, candidates: [String]) -> String {
        let shown = truncatedForMessage(query)
        guard !candidates.isEmpty else {
            return "No \(kind) called \(shown). There are no \(kind)s yet."
        }
        let closest = rank(query, among: candidates)
        return "No \(kind) called \(shown). Closest: \(closest.joined(separator: ", "))."
    }

    private static func score(_ candidate: String, query: String) -> (distance: Int, prefix: Int) {
        let capped = String(candidate.prefix(comparisonLimit))
        return (editDistance(capped, query), commonPrefix(capped, query))
    }

    static func commonPrefix(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (left, right) in zip(lhs, rhs) {
            if left != right { break }
            count += 1
        }
        return count
    }

    /// Levenshtein distance over characters.
    public static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        var current = [Int](repeating: 0, count: right.count + 1)
        for (i, leftChar) in left.enumerated() {
            current[0] = i + 1
            for (j, rightChar) in right.enumerated() {
                let substitution = previous[j] + (leftChar == rightChar ? 0 : 1)
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, substitution)
            }
            swap(&previous, &current)
        }
        return previous[right.count]
    }
}

/// A tool failure the model can correct. Thrown by tools and argument
/// helpers; the MCP layer turns it into an `isError` result whose text is
/// `message`. Messages name the argument and the expected type, suggest
/// the closest known names, and never carry a full disk path, note text,
/// or a raw Swift error.
public enum ToolError: Error, Sendable, Equatable {
    /// A ready-written, model-actionable message.
    case message(String)
    case unknownProject(name: String, available: [String])
    case unknownTool(name: String, available: [String])
    case missingArgument(name: String, expected: String)
    case wrongType(argument: String, expected: String, actual: String)

    public var message: String {
        switch self {
        case .message(let text):
            return text
        case .unknownProject(let name, let available):
            return ClosestNames.unknownMessage(kind: "project", query: name, candidates: available)
        case .unknownTool(let name, let available):
            return ClosestNames.unknownMessage(kind: "tool", query: name, candidates: available)
                .replacingOccurrences(of: "No tool called", with: "Unknown tool")
        case .missingArgument(let name, let expected):
            return "Missing required argument `\(name)`: expected \(expected)."
        case .wrongType(let name, let expected, let actual):
            return "Argument `\(name)` must be \(expected), got \(actual)."
        }
    }
}

extension Dictionary where Key == String, Value == JSONValue {
    /// A required string argument, or a `ToolError` naming what was wrong.
    public func requiredString(_ name: String) throws -> String {
        guard let value = self[name] else {
            throw ToolError.missingArgument(name: name, expected: "a string")
        }
        guard let string = value.stringValue else {
            throw ToolError.wrongType(argument: name, expected: "a string", actual: value.typeName)
        }
        return string
    }

    public func requiredInteger(_ name: String) throws -> Int64 {
        guard let value = self[name] else {
            throw ToolError.missingArgument(name: name, expected: "an integer")
        }
        guard let integer = value.integerValue else {
            throw ToolError.wrongType(argument: name, expected: "an integer", actual: value.typeName)
        }
        return integer
    }

    /// Accepts an integer or a number; booleans are neither.
    public func requiredNumber(_ name: String) throws -> Double {
        guard let value = self[name] else {
            throw ToolError.missingArgument(name: name, expected: "a number")
        }
        guard let number = value.doubleValue else {
            throw ToolError.wrongType(argument: name, expected: "a number", actual: value.typeName)
        }
        return number
    }

    public func requiredBool(_ name: String) throws -> Bool {
        guard let value = self[name] else {
            throw ToolError.missingArgument(name: name, expected: "a boolean")
        }
        guard let bool = value.boolValue else {
            throw ToolError.wrongType(argument: name, expected: "a boolean", actual: value.typeName)
        }
        return bool
    }

    public func requiredArray(_ name: String) throws -> [JSONValue] {
        guard let value = self[name] else {
            throw ToolError.missingArgument(name: name, expected: "an array")
        }
        guard let array = value.arrayValue else {
            throw ToolError.wrongType(argument: name, expected: "an array", actual: value.typeName)
        }
        return array
    }

    public func requiredObject(_ name: String) throws -> [String: JSONValue] {
        guard let value = self[name] else {
            throw ToolError.missingArgument(name: name, expected: "an object")
        }
        guard let object = value.objectValue else {
            throw ToolError.wrongType(argument: name, expected: "an object", actual: value.typeName)
        }
        return object
    }

    /// Refuses arguments the tool does not know, naming the known ones so
    /// the caller can correct the call instead of being silently ignored.
    public func rejectedUnknownArguments(_ allowed: Set<String>) throws {
        let unknown = keys.filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else {
            let shown = unknown.map { truncatedForMessage($0, limit: 60) }.joined(separator: ", ")
            throw ToolError.message(
                "Unknown argument(s): \(shown). Known arguments: \(allowed.sorted().joined(separator: ", ")).")
        }
    }

    public func optionalInteger(_ name: String) throws -> Int64? {
        guard let value = self[name], !value.isNull else { return nil }
        guard let integer = value.integerValue else {
            throw ToolError.wrongType(argument: name, expected: "an integer", actual: value.typeName)
        }
        return integer
    }

    public func optionalString(_ name: String) throws -> String? {
        guard let value = self[name], !value.isNull else { return nil }
        guard let string = value.stringValue else {
            throw ToolError.wrongType(argument: name, expected: "a string", actual: value.typeName)
        }
        return string
    }
}
