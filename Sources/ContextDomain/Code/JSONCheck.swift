import Foundation

/// Checks JSON by RFC 8259. It stops at the first error; warnings are for text
/// that is valid but that some programs read differently.
public struct JSONCheck: Sendable {
    public let error: CodeProblem?
    public let warnings: [CodeProblem]
    /// Every token up to the error, comments too.
    let tokens: [JSONToken]
    let units: [UInt16]
    let lines: LineIndex

    public init(_ text: String, variant: JSONVariant = .strict) {
        let units = Array(text.utf16)
        let lines = LineIndex(units: units)
        var parser = JSONParser(units: units, lines: lines, allowsComments: variant == .withComments)
        let start = units.first == 0xFEFF ? 1 : 0
        var fault: JSONFault?
        do throws(JSONFault) {
            if variant == .lines {
                for line in 0..<lines.count {
                    let content = lines.content(of: line, in: units)
                    try parser.parse(max(start, content.lowerBound)..<content.upperBound, mayBeEmpty: true)
                }
            } else {
                try parser.parse(start..<units.count, mayBeEmpty: false)
            }
        } catch { fault = error }
        func problem(_ fault: JSONFault) -> CodeProblem {
            CodeProblem(line: lines.line(at: fault.start) + 1,
                        range: NSRange(location: fault.start, length: fault.end - fault.start), message: fault.message, fix: fault.fix)
        }
        error = fault.map(problem)
        warnings = parser.scanner.warnings.map(problem)
        tokens = parser.tokens
        self.units = units
        self.lines = lines
    }
}

struct JSONFault: Error {
    let start: Int
    let end: Int
    let message: String
    var fix: CodeFix?
}

struct JSONToken {
    enum Kind { case openObject, closeObject, openArray, closeArray, comma, colon, string, scalar, comment }
    let kind: Kind
    let start: Int
    let end: Int

    var isOpener: Bool { kind == .openObject || kind == .openArray }
    var isCloser: Bool { kind == .closeObject || kind == .closeArray }
}

/// Splits JSON into tokens, one at a time.
struct JSONScanner {
    let units: [UInt16]
    let allowsComments: Bool
    var at = 0
    var end = 0
    var warnings: [JSONFault] = []

    private func isDigit(_ offset: Int) -> Bool { offset < end && (48...57).contains(units[offset]) }
    private func isWordPart(_ offset: Int) -> Bool {
        guard offset < end else { return false }
        let unit = units[offset]
        return isDigit(offset) || (65...90).contains(unit) || (97...122).contains(unit)
            || unit == 95 || unit == 46 || unit == 43 || unit == 45
    }

    mutating func next() throws(JSONFault) -> JSONToken? {
        while at < end, [32, 9, 10, 13].contains(units[at]) { at += 1 }
        guard at < end else { return nil }
        let start = at
        let kind: JSONToken.Kind
        switch units[at] {
        case 123: kind = .openObject; at += 1
        case 125: kind = .closeObject; at += 1
        case 91: kind = .openArray; at += 1
        case 93: kind = .closeArray; at += 1
        case 44: kind = .comma; at += 1
        case 58: kind = .colon; at += 1
        case 34: kind = .string; try readString()
        case 47: kind = .comment; try readComment()
        case 39: throw JSONFault(start: at, end: at + 1, message: "JSON uses double quotes, not single quotes.")
        default: kind = .scalar; try readScalar()
        }
        return JSONToken(kind: kind, start: start, end: at)
    }

    private mutating func readComment() throws(JSONFault) {
        let start = at
        let mark = at + 1 < end ? units[at + 1] : 0
        guard mark == 47 || mark == 42 else {
            throw JSONFault(start: start, end: start + 1, message: "This character does not belong in JSON.")
        }
        guard allowsComments else {
            throw JSONFault(start: start, end: start + 2, message: "This kind of JSON file has no comments.")
        }
        at += 2
        if mark == 47 {
            while at < end, units[at] != 10, units[at] != 13 { at += 1 }
            return
        }
        while at + 1 < end {
            if units[at] == 42, units[at + 1] == 47 { at += 2; return }
            at += 1
        }
        throw JSONFault(start: start, end: start + 2, message: "This comment is not closed.")
    }

    private mutating func readString() throws(JSONFault) {
        let start = at
        at += 1
        while at < end {
            switch units[at] {
            case 34: at += 1; return
            case 10, 13: throw JSONFault(start: start, end: at, message: "This text is not closed on its line.")
            case 0..<32: throw JSONFault(start: at, end: at + 1, message: "A control character inside text must be written as an escape.")
            case 92: try readEscape()
            default: at += 1
            }
        }
        throw JSONFault(start: start, end: at, message: "This text is not closed on its line.")
    }

    private mutating func readEscape() throws(JSONFault) {
        let start = at
        guard at + 1 < end, units[at + 1] != 10, units[at + 1] != 13 else { at += 1; return }
        guard units[at + 1] == 117 else {
            guard [34, 92, 47, 98, 102, 110, 114, 116].contains(units[at + 1]) else {
                throw JSONFault(start: start, end: start + 2, message: "JSON does not have this escape.")
            }
            at += 2
            return
        }
        guard let code = hex(at + 2) else {
            throw JSONFault(start: start, end: start + 2, message: "\\u needs four hexadecimal digits after it.")
        }
        at += 6
        if UTF16.isLeadSurrogate(code), at + 1 < end, units[at] == 92, units[at + 1] == 117,
           let second = hex(at + 2), UTF16.isTrailSurrogate(second) {
            at += 6
        } else if UTF16.isSurrogate(code) {
            warnings.append(JSONFault(start: start, end: at, message: "This escape is half a character. Some programs refuse it."))
        }
    }

    private func hex(_ offset: Int) -> UInt16? {
        guard offset + 4 <= end else { return nil }
        var value: UInt16 = 0
        for unit in units[offset..<(offset + 4)] {
            switch unit {
            case 48...57: value = value << 4 | (unit - 48)
            case 65...70, 97...102: value = value << 4 | ((unit | 32) - 87)
            default: return nil
            }
        }
        return value
    }

    /// What the text says, so that `"a"` and `"\u0061"` are the same key.
    func decoded(_ token: JSONToken) -> [UInt16] {
        var result: [UInt16] = []
        var offset = token.start + 1
        while offset < token.end - 1 {
            guard units[offset] == 92 else { result.append(units[offset]); offset += 1; continue }
            switch units[offset + 1] {
            case 117: result.append(hex(offset + 2) ?? 0); offset += 4
            case 98: result.append(8)
            case 102: result.append(12)
            case 110: result.append(10)
            case 114: result.append(13)
            case 116: result.append(9)
            default: result.append(units[offset + 1])
            }
            offset += 2
        }
        return result
    }

    /// A number, or `true`, `false` or `null`.
    private mutating func readScalar() throws(JSONFault) {
        let start = at
        while isWordPart(at) { at += 1 }
        func fault(_ message: String, instead: String? = nil) -> JSONFault {
            let end = max(at, start + 1)
            let fix = instead.map { CodeFix(range: NSRange(location: start, length: end - start), text: $0) }
            return JSONFault(start: start, end: end, message: message, fix: fix)
        }
        guard at > start else {
            if UTF16.isLeadSurrogate(units[at]), at + 1 < end { at += 2 }
            throw fault("This character does not belong in JSON.")
        }
        let first = units[start]
        guard isDigit(start) || first == 45 || first == 43 || first == 46 else {
            let word = at - start <= 9 ? String(decoding: units[start..<at], as: UTF16.self) : ""
            if ["true", "false", "null"].contains(word) { return }
            throw switch word.lowercased() {
            case "true": fault("JSON writes this as true.", instead: "true")
            case "false": fault("JSON writes this as false.", instead: "false")
            case "null", "none", "nil": fault("JSON writes this as null.", instead: "null")
            case "nan", "infinity", "undefined": fault("JSON has no such value.")
            default: fault("Text needs double quotes at both ends.")
            }
        }
        var offset = start
        if first == 43 { throw fault("A number cannot start with a plus sign.") }
        if first == 45 { offset += 1 }
        let whole = offset
        while isDigit(offset) { offset += 1 }
        if offset == whole {
            throw fault(offset < at && units[offset] == 46 ? "A number needs a digit before the point." : "This is not a number JSON knows.")
        }
        if units[whole] == 48, offset > whole + 1 { throw fault("A number cannot start with an extra zero.") }
        if offset < at, units[offset] == 46 {
            offset += 1
            guard isDigit(offset) else { throw fault("A number needs a digit after the point.") }
            while isDigit(offset) { offset += 1 }
        }
        if offset < at, units[offset] | 32 == 101 {
            offset += 1
            if offset < at, units[offset] == 43 || units[offset] == 45 { offset += 1 }
            guard isDigit(offset) else { throw fault("A number needs a digit after the e.") }
            while isDigit(offset) { offset += 1 }
        }
        guard offset == at else { throw fault("This is not a number JSON knows.") }
        if Double(String(decoding: units[start..<at], as: UTF16.self))?.isInfinite == true {
            warnings.append(fault("This number is too large for most programs."))
        }
    }
}

/// Puts the tokens together. It keeps its own stack, so depth is no danger.
struct JSONParser {
    private enum Expected { case value, valueOrClose, key, keyOrClose, colon, commaOrClose, nothing }
    private struct Container {
        let opener: JSONToken
        var keys: Set<[UInt16]> = []
        var isObject: Bool { opener.kind == .openObject }
    }

    let lines: LineIndex
    var scanner: JSONScanner
    private(set) var tokens: [JSONToken] = []
    private var stack: [Container] = []

    init(units: [UInt16], lines: LineIndex, allowsComments: Bool) {
        self.lines = lines
        scanner = JSONScanner(units: units, allowsComments: allowsComments)
    }

    private func lineNumber(_ token: JSONToken) -> Int { lines.line(at: token.start) + 1 }

    private func fault(_ token: JSONToken, _ message: String) -> JSONFault {
        JSONFault(start: token.start, end: token.end, message: message)
    }

    /// Reads one JSON value.
    mutating func parse(_ range: Range<Int>, mayBeEmpty: Bool) throws(JSONFault) {
        scanner.at = range.lowerBound
        scanner.end = range.upperBound
        var expected = Expected.value
        var last: JSONToken?

        while let token = try scanner.next() {
            tokens.append(token)
            if token.kind == .comment { continue }
            switch (expected, token.kind) {
            case (.value, .openObject), (.valueOrClose, .openObject):
                stack.append(Container(opener: token))
                expected = .keyOrClose
            case (.value, .openArray), (.valueOrClose, .openArray):
                stack.append(Container(opener: token))
                expected = .valueOrClose
            case (.value, .string), (.value, .scalar), (.valueOrClose, .string), (.valueOrClose, .scalar):
                expected = stack.isEmpty ? .nothing : .commaOrClose
            case (.key, .string), (.keyOrClose, .string):
                if !stack[stack.count - 1].keys.insert(scanner.decoded(token)).inserted {
                    scanner.warnings.append(fault(token, "This key is here more than once. Most programs keep only the last."))
                }
                expected = .colon
            case (.colon, .colon):
                expected = .value
            case (.commaOrClose, .comma):
                expected = stack[stack.count - 1].isObject ? .key : .value
            case (_, .closeObject), (_, .closeArray):
                try close(token, expected, last)
                expected = stack.isEmpty ? .nothing : .commaOrClose
            default:
                throw unexpected(token, expected, last)
            }
            last = token
        }
        if let open = stack.last {
            throw fault(open.opener, "The \(open.isObject ? "{" : "[") on line \(lineNumber(open.opener)) is never closed.")
        }
        if last == nil, !mayBeEmpty {
            throw JSONFault(start: range.lowerBound, end: range.lowerBound, message: "There is no JSON value here yet.")
        }
    }

    private mutating func close(_ token: JSONToken, _ expected: Expected, _ last: JSONToken?) throws(JSONFault) {
        let isObject = token.kind == .closeObject
        let mark = isObject ? "}" : "]"
        guard let open = stack.last else { throw fault(token, "This \(mark) closes nothing.") }
        guard open.isObject == isObject else {
            throw fault(token, "This \(mark) comes before the \(open.isObject ? "{" : "[") on line \(lineNumber(open.opener)) is closed.")
        }
        if expected == .colon || (expected == .value && isObject), let last {
            throw fault(last, "This key has no value.")
        }
        if expected == .value || expected == .key, !scanner.allowsComments, let last {
            throw JSONFault(
                start: last.start, end: last.end, message: "Nothing comes after this comma. Remove it.",
                fix: CodeFix(range: NSRange(location: last.start, length: last.end - last.start), text: ""))
        }
        stack.removeLast()
    }

    /// Says what is known, and names a fix only where it is the fix.
    private func unexpected(_ token: JSONToken, _ expected: Expected, _ last: JSONToken?) -> JSONFault {
        guard let last else { return fault(token, "A JSON file starts with a value.") }
        let isValue = token.isOpener || token.kind == .string || token.kind == .scalar
        switch expected {
        case .nothing:
            return fault(token, "The JSON value ended on line \(lines.line(at: last.start) + 1). Nothing can follow it.")
        case .key, .keyOrClose:
            if token.kind == .comma { return extraComma(token, last) }
            return fault(token, "Inside { }, each value needs a key in double quotes before it.")
        case .colon:
            guard isValue else { return fault(last, "This key has no value.") }
            return after(last, "A colon is missing after this key.", missing: ":")
        case .value, .valueOrClose:
            if token.kind == .comma, last.kind != .colon { return extraComma(token, last) }
            return last.kind == .colon ? fault(last, "This key has no value.") : fault(token, "A value cannot start with a colon.")
        case .commaOrClose:
            var ahead = scanner
            let following = (try? ahead.next())?.kind
            let isKey = token.kind == .string && following == .colon
            let isObject = stack.last?.isObject == true
            if isValue, isObject == isKey { return after(last, "A comma is missing after line \(lines.line(at: last.start) + 1).", missing: ",") }
            if isKey, let open = stack.last {
                return fault(token, "This key comes before the [ on line \(lineNumber(open.opener)) is closed.")
            }
            return fault(token, isObject ? "Only a comma or } can follow the value before this."
                                         : "Only a comma or ] can follow the value before this.")
        }
    }

    private func extraComma(_ token: JSONToken, _ last: JSONToken) -> JSONFault {
        fault(token, last.kind == .comma ? "There is nothing between these two commas." : "There is nothing before this comma.")
    }

    private func after(_ token: JSONToken, _ message: String, missing: String) -> JSONFault {
        JSONFault(
            start: token.end - 1, end: token.end, message: message,
            fix: CodeFix(range: NSRange(location: token.end, length: 0), text: missing))
    }
}
