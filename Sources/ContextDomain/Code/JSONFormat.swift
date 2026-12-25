import Foundation

/// The Format action for JSON. It changes only the white space between tokens:
/// order, numbers, escapes, comments and the file's line ends stay as they are.
public enum JSONFormat {
    public struct Refusal: Error, Equatable {
        /// One plain sentence.
        public let message: String
    }

    public static func format(_ text: String, variant: JSONVariant = .strict) throws(Refusal) -> String {
        let check = JSONCheck(text, variant: variant)
        if let error = check.error { throw Refusal(message: error.message) }
        let result = variant == .lines ? packLines(check) : try layOut(check)
        return String(decoding: result, as: UTF16.self)
    }

    /// JSON Lines: a value stays on its line and loses the space inside it.
    private static func packLines(_ check: JSONCheck) -> [UInt16] {
        var out: [UInt16] = check.units.first == 0xFEFF ? [0xFEFF] : []
        var tokens = check.tokens[...]
        for line in 0..<check.lines.count {
            let end = check.lines.content(of: line, in: check.units).upperBound
            while let token = tokens.first, token.start < end {
                out += check.units[token.start..<token.end]
                tokens.removeFirst()
            }
            out += check.units[end..<check.lines.range(of: line).upperBound]
        }
        return out
    }

    private enum Gap { case none, space, line }

    private static func layOut(_ check: JSONCheck) throws(Refusal) -> [UInt16] {
        let units = check.units
        let tokens = check.tokens
        let lines = check.lines
        let firstLine = lines.range(of: 0)
        let ownBreak = Array(units[lines.content(of: 0, in: units).upperBound..<firstLine.upperBound])
        let lineEnd: [UInt16] = ownBreak.isEmpty ? [10] : ownBreak
        // Indents add up in deep nesting: 100,000 brackets would fill gigabytes.
        let longest = units.count * 32 + 65_536

        var out: [UInt16] = units.first == 0xFEFF ? [0xFEFF] : []
        var depth = 0
        for (index, token) in tokens.enumerated() {
            if token.isCloser { depth -= 1 }
            if index > 0 {
                let previous = tokens[index - 1]
                let breaks = lines.line(at: token.start) - lines.line(at: previous.end)
                switch try gap(before: index, in: tokens, breaks: breaks, units: units, lines: lines) {
                case .none: break
                case .space: out.append(32)
                case .line:
                    // A blank line may be what sets a comment apart.
                    if breaks > 1, previous.kind == .comment || token.kind == .comment { out += lineEnd }
                    out += lineEnd
                    out += repeatElement(32, count: depth * 2)
                }
            }
            if token.isOpener { depth += 1 }
            out += units[token.start..<token.end]
            if out.count > longest { throw Refusal(message: "This JSON is nested too deeply to format.") }
        }
        if let last = units.last, last == 10 || last == 13 { out += lineEnd }
        return out
    }

    /// What goes before a token. A comment stays on the line of what it is about.
    private static func gap(before index: Int, in tokens: [JSONToken], breaks: Int,
                            units: [UInt16], lines: LineIndex) throws(Refusal) -> Gap {
        let token = tokens[index]
        let previous = tokens[index - 1]
        if token.kind == .comment {
            if breaks > 0 { return .line }
            let isLast = index + 1 == tokens.count
            if isLast || lines.line(at: tokens[index + 1].start) > lines.line(at: token.end) { return .space }
            // More follows on the same line.
            switch previous.kind {
            case .comma:
                throw Refusal(message: "The comment on line \(lines.line(at: token.start) + 1) could belong to what is before it or after it. Give it its own line first.")
            case .openObject, .openArray: return tokens[index + 1].isCloser ? .space : .line
            default: return .space
            }
        }
        if previous.kind == .comment {
            if breaks > 0 { return .line }
            if token.kind == .comma || token.kind == .colon { return .none }
            guard token.isCloser else { return .space }
            return index > 1 && tokens[index - 2].isOpener && lines.line(at: tokens[index - 2].start) == lines.line(at: previous.start)
                ? .space : .line
        }
        if token.kind == .comma || token.kind == .colon { return .none }
        if token.isCloser { return previous.isOpener ? .none : .line }
        return previous.kind == .colon ? .space : .line
    }
}
