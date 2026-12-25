import Foundation

/// A strict JSON parser of our own (iterative, so nesting depth is bounded
/// by memory, not the call stack). It finds the first error and says where
/// it belongs: a missing comma is reported at the end of the value before
/// it, on that value's line.
///
/// Deliberate differences from `JSONSerialization` with `.allowFragments`
/// (strict mode), each verified against Foundation:
/// - trailing commas are errors here; Foundation accepts them;
/// - numbers overflowing `Double` are errors here, including negative
///   ones (-1e400); Foundation accepts the negative overflow;
/// - nesting past about 512 levels is accepted here; Foundation refuses;
/// - a top-level scalar needs `.allowFragments` in Foundation's default
///   options, while here any single top-level value is accepted;
/// - duplicate keys are accepted in both, but here each one after the
///   first also produces a warning.
public enum JSONCheck {
    public static func check(_ text: String, variant: JSONVariant = .strict) -> JSONCheckResult {
        let units = Array(text.utf16)
        switch variant {
        case .strict, .jsonc:
            var parser = JSONParser(units: units, jsonc: variant == .jsonc)
            return parser.run()
        case .jsonLines:
            return checkLines(units)
        }
    }

    public static func check(_ text: String, fileName: String) -> JSONCheckResult {
        check(text, variant: .forFileName(fileName))
    }

    private static func checkLines(_ units: [UInt16]) -> JSONCheckResult {
        let index = LineIndex(units: units)
        var warnings: [CodeProblem] = []
        for line in 0..<index.lineCount {
            guard let range = index.contentRange(ofLine: line, in: units) else { continue }
            let segment = Array(units[range.location..<(range.location + range.length)])
            if segment.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 0xFEFF }) { continue }
            var parser = JSONParser(units: segment, jsonc: false)
            let result = parser.run()
            func shifted(_ problem: CodeProblem) -> CodeProblem {
                CodeProblem(
                    severity: problem.severity,
                    line: problem.line + line,
                    column: problem.column,
                    range: NSRange(location: problem.range.location + range.location,
                                   length: problem.range.length),
                    message: problem.message)
            }
            warnings += result.warnings.map(shifted)
            if let error = result.firstError {
                return JSONCheckResult(warnings: warnings, firstError: shifted(error))
            }
        }
        return JSONCheckResult(warnings: warnings, firstError: nil)
    }
}

enum JSONLex {
    enum Kind: Equatable {
        case openBrace, closeBrace, openBracket, closeBracket, comma, colon
        case string, number, word, comment
    }

    struct Token: Equatable {
        let kind: Kind
        let start: Int // UTF-16 offset
        let end: Int
    }

    /// Tokens of text already known to be valid. White space is dropped;
    /// comments (JSONC) become tokens so formatting can keep them.
    static func tokens(in units: [UInt16], jsonc: Bool) -> [Token] {
        var result: [Token] = []
        var i = 0
        if i < units.count, units[i] == 0xFEFF { i += 1 }
        while i < units.count {
            let unit = units[i]
            if unit == 32 || unit == 9 || unit == 10 || unit == 13 {
                i += 1
                continue
            }
            if jsonc, unit == 47, i + 1 < units.count, units[i + 1] == 47 {
                let start = i
                while i < units.count, units[i] != 10, units[i] != 13 { i += 1 }
                result.append(Token(kind: .comment, start: start, end: i))
                continue
            }
            if jsonc, unit == 47, i + 1 < units.count, units[i + 1] == 42 {
                let start = i
                i += 2
                while i + 1 < units.count, !(units[i] == 42 && units[i + 1] == 47) { i += 1 }
                i = min(units.count, i + 2)
                result.append(Token(kind: .comment, start: start, end: i))
                continue
            }
            let start = i
            switch unit {
            case 123: i += 1; result.append(Token(kind: .openBrace, start: start, end: i))
            case 125: i += 1; result.append(Token(kind: .closeBrace, start: start, end: i))
            case 91: i += 1; result.append(Token(kind: .openBracket, start: start, end: i))
            case 93: i += 1; result.append(Token(kind: .closeBracket, start: start, end: i))
            case 44: i += 1; result.append(Token(kind: .comma, start: start, end: i))
            case 58: i += 1; result.append(Token(kind: .colon, start: start, end: i))
            case 34:
                i += 1
                while i < units.count {
                    if units[i] == 92 { i += 2; continue }
                    if units[i] == 34 { i += 1; break }
                    i += 1
                }
                result.append(Token(kind: .string, start: start, end: min(i, units.count)))
            case 45, 48...57:
                while i < units.count {
                    let c = units[i]
                    if (48...57).contains(c) || c == 46 || c == 101 || c == 69 || c == 43 || c == 45 {
                        i += 1
                    } else { break }
                }
                result.append(Token(kind: .number, start: start, end: i))
            default:
                while i < units.count, (65...90).contains(units[i]) || (97...122).contains(units[i]) { i += 1 }
                if i == start { i += 1 }
                result.append(Token(kind: .word, start: start, end: i))
            }
        }
        return result
    }
}

struct JSONParser {
    let units: [UInt16]
    let jsonc: Bool
    let index: LineIndex
    var pos = 0
    var warnings: [CodeProblem] = []
    var failure: CodeProblem?
    var rootDone = false

    private enum FrameState {
        case keyOrEnd, key, colon, value, valueOrEnd, commaOrEnd
    }

    private struct Frame {
        var isObject: Bool
        var state: FrameState
        var keys: Set<String> = []
        var openOffset: Int
        var commaOffset: Int = 0
        var lastValueEnd: Int = 0
        var lastKeyEnd: Int = 0
    }

    private var stack: [Frame] = []

    init(units: [UInt16], jsonc: Bool) {
        self.units = units
        self.jsonc = jsonc
        index = LineIndex(units: units)
    }

    private func problem(_ offset: Int, _ length: Int, _ message: String,
                         severity: CodeProblem.Severity = .error) -> CodeProblem {
        let clamped = max(0, min(offset, units.count))
        let len = max(0, min(length, units.count - clamped))
        let place = index.lineColumn(ofUTF16Offset: clamped)
        return CodeProblem(severity: severity, line: place.line, column: place.column,
                           range: NSRange(location: clamped, length: len), message: message)
    }

    private mutating func fail(_ offset: Int, _ length: Int, _ message: String) -> Bool {
        failure = problem(offset, length, message)
        return false
    }

    private mutating func skipWhiteSpaceAndComments() -> Bool {
        while pos < units.count {
            let unit = units[pos]
            if unit == 32 || unit == 9 || unit == 10 || unit == 13 { pos += 1; continue }
            if jsonc, unit == 47, pos + 1 < units.count, units[pos + 1] == 47 {
                pos += 2
                while pos < units.count, units[pos] != 10, units[pos] != 13 { pos += 1 }
                continue
            }
            if jsonc, unit == 47, pos + 1 < units.count, units[pos + 1] == 42 {
                let start = pos
                pos += 2
                var closed = false
                while pos + 1 < units.count {
                    if units[pos] == 42, units[pos + 1] == 47 { pos += 2; closed = true; break }
                    pos += 1
                }
                if !closed { return fail(start, max(1, units.count - start), "This comment is not closed.") }
                continue
            }
            break
        }
        return true
    }

    private func hex4(at start: Int) -> UInt16? {
        var value: UInt16 = 0
        for k in 0..<4 {
            guard start + k < units.count else { return nil }
            let c = units[start + k]
            let digit: UInt16
            switch c {
            case 48...57: digit = c - 48
            case 65...70: digit = c - 55
            case 97...102: digit = c - 87
            default: return nil
            }
            value = value * 16 + digit
        }
        return value
    }

    private mutating func parseString() -> (decoded: String, start: Int, end: Int)? {
        let start = pos
        pos += 1
        var decoded: [UInt16] = []
        while pos < units.count {
            let unit = units[pos]
            if unit == 34 {
                pos += 1
                return (String(decoding: decoded, as: UTF16.self), start, pos)
            }
            if unit == 10 || unit == 13 {
                _ = fail(start, max(1, pos - start), "This text is not closed.")
                return nil
            }
            if unit < 0x20 {
                _ = fail(pos, 1, "A control character cannot be inside text.")
                return nil
            }
            if unit == 92 {
                let escapeStart = pos
                pos += 1
                guard pos < units.count else {
                    _ = fail(start, max(1, pos - start), "This text is not closed.")
                    return nil
                }
                switch units[pos] {
                case 34: decoded.append(34); pos += 1
                case 92: decoded.append(92); pos += 1
                case 47: decoded.append(47); pos += 1
                case 98: decoded.append(8); pos += 1
                case 102: decoded.append(12); pos += 1
                case 110: decoded.append(10); pos += 1
                case 114: decoded.append(13); pos += 1
                case 116: decoded.append(9); pos += 1
                case 117:
                    guard let first = hex4(at: pos + 1) else {
                        _ = fail(escapeStart, 6, "This escape is not written correctly.")
                        return nil
                    }
                    if (0xD800...0xDBFF).contains(first) {
                        guard pos + 6 < units.count, units[pos + 5] == 92, units[pos + 6] == 117,
                              let second = hex4(at: pos + 7), (0xDC00...0xDFFF).contains(second) else {
                            _ = fail(escapeStart, 6, "This escape is not a whole character.")
                            return nil
                        }
                        decoded.append(first); decoded.append(second); pos += 11
                    } else if (0xDC00...0xDFFF).contains(first) {
                        _ = fail(escapeStart, 6, "This escape is not a whole character.")
                        return nil
                    } else {
                        decoded.append(first); pos += 5
                    }
                default:
                    _ = fail(escapeStart, 2, "This escape is not allowed in JSON.")
                    return nil
                }
                continue
            }
            decoded.append(unit)
            pos += 1
        }
        _ = fail(start, max(1, units.count - start), "This text is not closed.")
        return nil
    }

    private mutating func parseNumber() -> Int? {
        let start = pos
        func isDigit(_ at: Int) -> Bool { at < units.count && (48...57).contains(units[at]) }
        if pos < units.count, units[pos] == 45 { pos += 1 }
        guard isDigit(pos) else {
            _ = fail(start, max(1, pos - start), "This number is not written correctly.")
            return nil
        }
        if units[pos] == 48 {
            pos += 1
            if isDigit(pos) {
                _ = fail(start, pos - start + 1, "Numbers cannot start with zero.")
                return nil
            }
        } else {
            while isDigit(pos) { pos += 1 }
        }
        if pos < units.count, units[pos] == 46 {
            pos += 1
            guard isDigit(pos) else {
                _ = fail(start, max(1, pos - start), "This number is not written correctly.")
                return nil
            }
            while isDigit(pos) { pos += 1 }
        }
        if pos < units.count, units[pos] == 101 || units[pos] == 69 {
            pos += 1
            if pos < units.count, units[pos] == 43 || units[pos] == 45 { pos += 1 }
            guard isDigit(pos) else {
                _ = fail(start, max(1, pos - start), "This number is not written correctly.")
                return nil
            }
            while isDigit(pos) { pos += 1 }
        }
        if pos < units.count {
            let next = units[pos]
            if (48...57).contains(next) || (65...90).contains(next) || (97...122).contains(next) || next == 46 || next == 95 {
                _ = fail(start, pos - start + 1, "This number is not written correctly.")
                return nil
            }
        }
        let raw = String(decoding: units[start..<pos], as: UTF16.self)
        if let value = Double(raw), value.isInfinite {
            _ = fail(start, pos - start, "This number is too large.")
            return nil
        }
        return pos
    }

    private mutating func parseLiteral(_ word: [UInt16]) -> Bool {
        let start = pos
        for expected in word {
            guard pos < units.count, units[pos] == expected else {
                return fail(start, max(1, pos - start), "This word is not written correctly.")
            }
            pos += 1
        }
        if pos < units.count {
            let next = units[pos]
            if (48...57).contains(next) || (65...90).contains(next) || (97...122).contains(next) {
                return fail(start, pos - start + 1, "This word is not written correctly.")
            }
        }
        return true
    }

    private mutating func completeValue(end: Int) {
        if stack.isEmpty {
            rootDone = true
        } else {
            stack[stack.count - 1].state = .commaOrEnd
            stack[stack.count - 1].lastValueEnd = end
        }
    }

    private mutating func unclosed(_ frame: Frame) -> Bool {
        let name = frame.isObject ? "brace" : "bracket"
        return fail(frame.openOffset, 1, "The opening \(name) is not closed.")
    }

    /// Parses the start of a value at pos (white space already skipped).
    private mutating func parseValueBegin() -> Bool {
        guard pos < units.count else {
            return fail(pos, 0, "This file needs a JSON value.")
        }
        switch units[pos] {
        case 123:
            stack.append(Frame(isObject: true, state: .keyOrEnd, openOffset: pos))
            pos += 1
            return true
        case 91:
            stack.append(Frame(isObject: false, state: .valueOrEnd, openOffset: pos))
            pos += 1
            return true
        case 34:
            guard let parsed = parseString() else { return false }
            completeValue(end: parsed.end)
            return true
        case 116:
            guard parseLiteral(Array("true".utf16)) else { return false }
            completeValue(end: pos)
            return true
        case 102:
            guard parseLiteral(Array("false".utf16)) else { return false }
            completeValue(end: pos)
            return true
        case 110:
            guard parseLiteral(Array("null".utf16)) else { return false }
            completeValue(end: pos)
            return true
        case 45, 48...57:
            guard let end = parseNumber() else { return false }
            completeValue(end: end)
            return true
        case 39:
            return fail(pos, 1, "Single quotes are not used in JSON. Use double quotes for text.")
        case 43:
            return fail(pos, 1, "Numbers do not start with a plus sign.")
        default:
            return fail(pos, 1, "This character does not belong in JSON.")
        }
    }

    mutating func run() -> JSONCheckResult {
        if pos < units.count, units[pos] == 0xFEFF { pos += 1 }
        while failure == nil {
            if stack.isEmpty {
                if rootDone {
                    if !skipWhiteSpaceAndComments() { break }
                    if pos < units.count {
                        _ = fail(pos, 1, "Text after the end of the JSON value is not allowed.")
                    }
                    break
                }
                if !skipWhiteSpaceAndComments() { break }
                if pos >= units.count {
                    _ = fail(0, min(1, units.count), "This file needs a JSON value.")
                    break
                }
                if !parseValueBegin() { break }
                continue
            }

            let topIndex = stack.count - 1
            let frame = stack[topIndex]
            switch frame.state {
            case .keyOrEnd, .key:
                if !skipWhiteSpaceAndComments() { break }
                if pos >= units.count { _ = unclosed(frame); break }
                let unit = units[pos]
                if unit == 125 {
                    if frame.state == .key, !jsonc {
                        _ = fail(frame.commaOffset, 1, "A trailing comma is not allowed here.")
                        break
                    }
                    pos += 1
                    stack.removeLast()
                    completeValue(end: pos)
                    continue
                }
                if unit == 34 {
                    guard let parsed = parseString() else { break }
                    if stack[topIndex].keys.contains(parsed.decoded) {
                        warnings.append(problem(parsed.start, max(1, parsed.end - parsed.start),
                                                "This key is used more than once, so every use but the last is ignored.",
                                                severity: .warning))
                    } else {
                        stack[topIndex].keys.insert(parsed.decoded)
                    }
                    stack[topIndex].lastKeyEnd = parsed.end
                    stack[topIndex].state = .colon
                    continue
                }
                if unit == 39 {
                    _ = fail(pos, 1, "Single quotes are not used in JSON. Use double quotes for text.")
                    break
                }
                _ = fail(pos, 1, "Each key needs to be text in double quotes.")
                break
            case .colon:
                if !skipWhiteSpaceAndComments() { break }
                if pos >= units.count { _ = unclosed(frame); break }
                if units[pos] == 58 {
                    pos += 1
                    stack[topIndex].state = .value
                    continue
                }
                let line = index.lineColumn(ofUTF16Offset: max(0, frame.lastKeyEnd - 1)).line
                _ = fail(frame.lastKeyEnd, frame.lastKeyEnd < units.count ? 1 : 0,
                         "A colon is missing after line \(line).")
                break
            case .value, .valueOrEnd:
                if !skipWhiteSpaceAndComments() { break }
                if pos >= units.count { _ = unclosed(frame); break }
                if units[pos] == 93, !frame.isObject {
                    if frame.state == .value, !jsonc {
                        _ = fail(frame.commaOffset, 1, "A trailing comma is not allowed here.")
                        break
                    }
                    pos += 1
                    stack.removeLast()
                    completeValue(end: pos)
                    continue
                }
                if !parseValueBegin() { break }
            case .commaOrEnd:
                if !skipWhiteSpaceAndComments() { break }
                if pos >= units.count { _ = unclosed(frame); break }
                let unit = units[pos]
                let closing: UInt16 = frame.isObject ? 125 : 93
                let otherClosing: UInt16 = frame.isObject ? 93 : 125
                if unit == 44 {
                    stack[topIndex].commaOffset = pos
                    stack[topIndex].state = frame.isObject ? .key : .value
                    pos += 1
                    continue
                }
                if unit == closing {
                    pos += 1
                    stack.removeLast()
                    completeValue(end: pos)
                    continue
                }
                if unit == otherClosing {
                    _ = fail(pos, 1, "This bracket does not match the one that opens this value.")
                    break
                }
                let at = frame.lastValueEnd
                let line = at > 0 ? index.lineColumn(ofUTF16Offset: at - 1).line : 1
                _ = fail(at, at < units.count ? 1 : 0, "A comma is missing after line \(line).")
                break
            }
            if failure != nil { break }
        }
        return JSONCheckResult(warnings: warnings, firstError: failure)
    }

}
