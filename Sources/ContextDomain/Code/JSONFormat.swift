import Foundation

/// The Format action for JSON. Only white space changes: key order,
/// numbers exactly as written, string escapes exactly as written,
/// duplicate keys and (in JSONC) comments and trailing commas are all
/// kept. Text with errors is refused. Formatting never runs by itself.
public enum JSONFormat {
    /// The formatted text, or nil when `text` does not check cleanly.
    public static func format(_ text: String, variant: JSONVariant = .strict) -> String? {
        let check = JSONCheck.check(text, variant: variant)
        guard check.firstError == nil else { return nil }
        let units = Array(text.utf16)
        switch variant {
        case .jsonLines:
            return formatLines(units)
        case .strict, .jsonc:
            return render(JSONLex.tokens(in: units, jsonc: variant == .jsonc), units: units)
        }
    }

    public static func format(_ text: String, fileName: String) -> String? {
        format(text, variant: .forFileName(fileName))
    }

    private static func formatLines(_ units: [UInt16]) -> String? {
        let index = LineIndex(units: units)
        var out: [UInt16] = []
        for line in 0..<index.lineCount {
            guard let range = index.contentRange(ofLine: line, in: units) else { continue }
            let segment = Array(units[range.location..<(range.location + range.length)])
            if segment.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 0xFEFF }) {
                out += segment
            } else {
                // One record per line stays one record per line: only the
                // white space between tokens goes, nothing is re-wrapped.
                if segment.first == 0xFEFF { out.append(0xFEFF) }
                for token in JSONLex.tokens(in: segment, jsonc: false) {
                    out += segment[token.start..<token.end]
                }
            }
            if line + 1 < index.lineCount, let full = index.range(ofLine: line) {
                out += units[(full.location + full.length - breakLength(ofLine: line, in: units))..<(full.location + full.length)]
            }
        }
        return String(decoding: out, as: UTF16.self)
    }

    private static func breakLength(ofLine line: Int, in units: [UInt16]) -> Int {
        let index = LineIndex(units: units)
        guard let full = index.range(ofLine: line), full.length > 0 else { return 0 }
        let end = full.location + full.length
        if end >= 2, units[end - 2] == 13, units[end - 1] == 10 { return 2 }
        let last = units[end - 1]
        return (last == 10 || last == 13) ? 1 : 0
    }

    private static func render(_ tokens: [JSONLex.Token], units: [UInt16]) -> String? {
        var out: [UInt16] = []
        out.reserveCapacity(units.count + tokens.count * 2)
        if tokens.isEmpty { return String(decoding: units, as: UTF16.self) }
        // A leading BOM is kept.
        if units.first == 0xFEFF { out.append(0xFEFF) }

        var depth = 0
        for (index, token) in tokens.enumerated() {
            let previous = index > 0 ? tokens[index - 1] : nil
            let isClosing = token.kind == .closeBrace || token.kind == .closeBracket

            if index > 0, let previous {
                if isClosing {
                    if previous.kind == .openBrace || previous.kind == .openBracket {
                        // Empty container: "{}" or "[]", nothing between.
                    } else {
                        out += Array("\n".utf16)
                        out += indent(depth - 1)
                    }
                } else if previous.kind == .comment {
                    // A line comment must end the line; a block comment
                    // may be followed by a space. Both are safe with a
                    // newline when a container is open, but a block
                    // comment mid-line keeps its line: use a space and
                    // copy the comment's own end. Line comments end at a
                    // break in the source, so printing a space after one
                    // would swallow the next token into the comment.
                    let raw = units[previous.start..<previous.end]
                    if raw.count >= 2, raw.first == 47, raw[raw.index(raw.startIndex, offsetBy: 1)] == 47 {
                        out += Array("\n".utf16)
                        out += indent(depth)
                    } else {
                        out += Array(" ".utf16)
                    }
                } else if previous.kind == .openBrace || previous.kind == .openBracket {
                    out += Array("\n".utf16)
                    out += indent(depth)
                } else if previous.kind == .comma {
                    out += Array("\n".utf16)
                    out += indent(depth)
                } else if previous.kind == .colon {
                    out += Array(" ".utf16)
                } else if token.kind == .comma || token.kind == .colon {
                    // Directly attached to the previous token.
                } else {
                    out += Array(" ".utf16)
                }
            }

            if token.kind == .openBrace || token.kind == .openBracket { depth += 1 }
            if isClosing { depth -= 1 }
            out += units[token.start..<token.end]
        }
        return String(decoding: out, as: UTF16.self)
    }

    private static func indent(_ depth: Int) -> [UInt16] {
        Array(String(repeating: "  ", count: max(0, depth)).utf16)
    }
}
