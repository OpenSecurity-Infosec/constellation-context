import Foundation

/// `clientInfo.name` as the name an AI's level and turns are kept under.
/// Shared by the MCP server (which first hears the name) and by Settings
/// (which shows and adds names), so both clean them the same way.
public enum AgentName {
    /// One line of at most 64 characters without anything hidden. Nil when
    /// nothing is left.
    public static func clean(_ name: String?) -> String? {
        guard let name else { return nil }
        // An empty Braille cell looks like a space and isn't one.
        let start = String(String.UnicodeScalarView(name.unicodeScalars.prefix(1_000).map { $0 == "\u{2800}" ? " " : $0 }))
        let line = cleanLine(start, limit: 64)
        return line.isEmpty ? nil : line
    }

    /// One line: line breaks and tabs become spaces, hidden characters go.
    /// The same reading as `CleanText.line` in ContextStore, which stays
    /// there for screens over turn text.
    private static func cleanLine(_ text: String, limit: Int) -> String {
        var out = String.UnicodeScalarView()
        for piece in pieces(of: text) {
            switch piece {
            case .shown(let scalar): out.append(scalar)
            case .lineBreak, .tab: out.append(" ")
            case .hidden, .extraMark: break
            }
        }
        let words = String(out).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let (short, isCut) = cut(words, limit: limit - 1)
        return isCut ? short + "…" : words
    }

    /// The start of the text, whole characters only, at most `limit` scalars.
    private static func cut(_ text: String, limit: Int) -> (text: String, isCut: Bool) {
        guard text.unicodeScalars.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) != nil else { return (text, false) }
        var end = text.startIndex, used = 0
        while end < text.endIndex {
            let next = text.index(after: end)
            used += text.unicodeScalars.distance(from: end, to: next)
            if used > limit { break }
            end = next
        }
        return (String(text[..<end]), end < text.endIndex)
    }

    /// More accents than this on one letter are not writing.
    private static let maxMarks = 8

    private enum Piece {
        case shown(UnicodeScalar), lineBreak, tab, hidden(UnicodeScalar), extraMark
    }

    private static func pieces(of text: String) -> [Piece] {
        let scalars = Array(text.unicodeScalars)
        var out: [Piece] = []
        out.reserveCapacity(scalars.count)
        var marks = 0
        for (i, scalar) in scalars.enumerated() {
            if scalar.isASCII, scalar.value >= 32, scalar.value != 127 {
                marks = 0
                out.append(.shown(scalar))
                continue
            }
            let before = i > 0 ? scalars[i - 1] : nil, after = i + 1 < scalars.count ? scalars[i + 1] : nil
            let kind = scalar.properties.generalCategory
            if scalar == "\n", before == "\r" { continue }
            switch scalar {
            case "\r", "\n", "\u{2028}", "\u{2029}", "\u{85}": out.append(.lineBreak); marks = 0
            case "\t": out.append(.tab); marks = 0
            case "\u{200C}", "\u{200D}":
                out.append(joins(scalar, before, after) ? .shown(scalar) : .hidden(scalar))
            case "\u{FE0E}", "\u{FE0F}":
                out.append(before.map { $0.properties.isEmoji } == true ? .shown(scalar) : .hidden(scalar))
            case _ where kind == .control || kind == .format
                || scalar.properties.isDefaultIgnorableCodePoint:
                out.append(.hidden(scalar))
            case _ where kind == .nonspacingMark || kind == .enclosingMark:
                marks += 1
                out.append(marks > maxMarks ? .extraMark : .shown(scalar))
            default: out.append(.shown(scalar)); marks = 0
            }
        }
        return out
    }

    /// Whether a zero-width joiner or non-joiner is part of the writing: inside
    /// an emoji, or in a script whose letters change shape beside it.
    private static func joins(_ joiner: UnicodeScalar, _ before: UnicodeScalar?, _ after: UnicodeScalar?) -> Bool {
        guard let before, let after else { return false }
        if joiner == "\u{200D}", after.properties.isEmoji, !after.isASCII {
            return before.properties.isEmoji && !before.isASCII || before == "\u{FE0F}"
        }
        func shapes(_ scalar: UnicodeScalar) -> Bool {
            switch scalar.value {
            case 0x0600...0x08FF, 0x0900...0x0DFF, 0x1000...0x109F, 0x1780...0x18AF, 0xFB50...0xFDFF, 0xFE70...0xFEFC: true
            default: false
            }
        }
        return shapes(before) && shapes(after)
    }
}
