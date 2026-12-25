import Foundation

/// Text from an AI or a note, made safe and true to show. For screens only:
/// nothing here is ever written to a note.
public enum CleanText {
    /// One line: line breaks and tabs become spaces, hidden characters go. For
    /// what an AI calls itself and says about its work.
    public static func line(_ text: String, limit: Int) -> String {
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

    /// Everything in the text, line breaks and hidden characters by name.
    /// `spaces` also marks each space, for texts that differ in little else.
    public static func visible(_ text: String, spaces: Bool = false) -> String {
        var out = String.UnicodeScalarView()
        /// The last thing named, and how often in a row.
        var name = "", count = 0
        func endRun() {
            if count > 0 { out.append(contentsOf: (count == 1 ? "[\(name)]" : "[\(count) × \(name)]").unicodeScalars) }
            count = 0
        }
        func add(_ next: String) {
            if next != name { endRun() }
            name = next
            count += 1
        }
        for piece in pieces(of: text, keepsJoiners: !spaces) {
            switch piece {
            case .hidden(let scalar): add(hiddenName(scalar)); continue
            case .extraMark: add("extra accent"); continue
            case .shown(let scalar) where spaces && scalar == "\u{A0}": add("non-breaking space"); continue
            case .shown(let scalar) where spaces && scalar != " " && scalar.properties.isWhitespace: add("unusual space"); continue
            default: endRun()
            }
            switch piece {
            case .shown(let scalar): out.append(spaces && scalar == " " ? "·" : scalar)
            case .lineBreak: out.append("↵")
            case .tab: out.append("→")
            case .hidden, .extraMark: break
            }
        }
        endRun()
        return String(out)
    }

    /// Two versions side by side. When they would look the same, the spaces
    /// and every hidden character are marked as well.
    public static func visiblePair(_ a: String, _ b: String) -> (a: String, b: String, looksSame: Bool) {
        guard !a.utf8.elementsEqual(b.utf8), look(a) == look(b) else { return (visible(a), visible(b), false) }
        return (visible(a, spaces: true), visible(b, spaces: true), true)
    }

    /// The start of the text, whole characters only, at most `limit` scalars.
    public static func cut(_ text: String, limit: Int) -> (text: String, isCut: Bool) {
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

    // MARK: - Reading

    /// More accents than this on one letter are not writing.
    static let maxMarks = 8

    private enum Piece {
        case shown(UnicodeScalar), lineBreak, tab, hidden(UnicodeScalar), extraMark
    }

    private static func pieces(of text: String, keepsJoiners: Bool = true) -> [Piece] {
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
                out.append(keepsJoiners && joins(scalar, before, after) ? .shown(scalar) : .hidden(scalar))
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
            // Arabic, Syriac, N'Ko and the scripts of India to Khmer and Mongolian.
            case 0x0600...0x08FF, 0x0900...0x0DFF, 0x1000...0x109F, 0x1780...0x18AF, 0xFB50...0xFDFF, 0xFE70...0xFEFC: true
            default: false
            }
        }
        return shapes(before) && shapes(after)
    }

    /// The text as an eye takes it in.
    private static func look(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for piece in pieces(of: text, keepsJoiners: false) {
            if case .shown(let scalar) = piece { out.append(scalar.properties.isWhitespace ? " " : scalar) }
            if case .lineBreak = piece { out.append("\n") }
            if case .tab = piece { out.append(" ") }
        }
        return String(out).split(separator: " ").joined(separator: " ")
    }

    private static func hiddenName(_ scalar: UnicodeScalar) -> String {
        switch scalar.value {
        case 0x200B: "zero-width space"
        case 0x200C: "zero-width non-joiner"
        case 0x200D: "zero-width joiner"
        case 0xAD: "soft hyphen"
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: "direction mark"
        case 0xE0000...0xE007F: "hidden tag character"
        default: "hidden character"
        }
    }
}
