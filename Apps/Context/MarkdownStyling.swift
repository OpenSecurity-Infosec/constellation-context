import AppKit
import ContextDomain

/// One pair of Markdown marks, or the marks in front of a heading. Every part
/// of it carries the same object, so that they come and go together.
/// `QuietMarks` leaves them out of the drawing; the text always has them.
final class QuietMark: NSObject, Sendable {}

extension NSAttributedString.Key {
    static let quietMark = NSAttributedString.Key("ContextQuietMark")
}

/// Display-only Markdown accents. Delimiters remain editable source text.
@MainActor
enum MarkdownStyling {
    // Made once: this runs on every key.
    private static let fenceTicks = regex("(?s)^ {0,3}(`{3,})[^`\\n]*\\n.*?(?:^ {0,3}\\1`*[ \\t]*(?:\\n|$)|\\z)")
    private static let fenceTildes = regex("(?s)^ {0,3}(~{3,})[^\\n]*\\n.*?(?:^ {0,3}\\1~*[ \\t]*(?:\\n|$)|\\z)")
    private static let codeSpan = regex(#"(?<![\\`])(`++)([^\n]*?[^`\n])\1(?!`)"#)
    private static let heading = regex(#"^ {0,3}(#{1,6})[ \t]+"#)
    private static let listMarker = regex("^[ \\t]*(?:[-+*]|[0-9]+[.)])[ \\t]+(?:\\[[ xX]\\])?")
    private static let quote = regex("^ {0,3}>[^\\n]*")
    // Before a | is the note's name, and after it what is read.
    private static let wikiLink = regex(#"(?<!\\)\[\[(?:[^\[\]\n|]++\|(?=[^\[\]\n]))?([^\[\]\n]++)\]\]"#)
    private static let webLink = regex(#"(?<![\\\]])\[((?=[^\]\n]*[^\s\]])[^\[\]\n]++(?:\[[^\[\]\n]*+\][^\[\]\n]*+)*+)\]\(([^()\n]++(?:\([^()\n]*+\)[^()\n]*+)*+)\)"#)
    private static let address = regex(#"[A-Za-z][A-Za-z0-9+.\-]*://[^\s<>"'*)\]]+"#)

    // Emphasis as CommonMark has it, near enough: a mark touches the words it
    // is for, `2 * 3 * 4` and `a_snake_name` are no emphasis, `\*` is no mark.
    private static func starred(_ count: Int) -> NSRegularExpression? {
        let mark = String(repeating: "\\*", count: count)
        let inside = count == 2 ? #"[^*\n]*+(?:\*(?!\*)[^*\n]*+)*+"# : #"[^*\n]++"#
        return regex(#"(?<![\\*])(?:(?<!\w)|(?="# + mark + #"\w))"# + mark + #"(?![\s*])"# + inside
            + #"(?<![\s\\*])(?:(?<=\w)"# + mark + "|" + mark + #"(?!\w))(?!\*)"#)
    }

    private static let strongEmphasis = starred(3), strong = starred(2), emphasis = starred(1)
    private static let strongLines = regex(#"(?<![\\\w])__(?![\s_])[^_\n]*+(?:_(?!_)[^_\n]*+)*+(?<![\s\\_])__(?!\w)"#)
    private static let emphasisLines = regex(#"(?<![\\\w])_(?![\s_])[^_\n]*+(?:_(?=\w)[^_\n]*+)*+(?<![\s\\_])_(?!\w)"#)

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    /// Ranges in order, for asking quickly whether something meets one.
    private struct Ranges {
        private var all: [NSRange]

        init(_ ranges: [NSRange]) {
            all = []
            for range in ranges.sorted(by: { $0.location < $1.location }) where range.length > 0 {
                if let last = all.last, range.location < NSMaxRange(last) { all[all.count - 1] = NSUnionRange(last, range) } else { all.append(range) }
            }
        }

        func meets(_ range: NSRange) -> Bool {
            var low = 0, high = all.count
            while low < high {
                let middle = (low + high) / 2
                if NSMaxRange(all[middle]) > range.location { high = middle } else { low = middle + 1 }
            }
            return low < all.count && all[low].location < NSMaxRange(range)
        }
    }

    /// - Parameter lines: whole lines to style; nil for all of them. Only
    ///   code fences reach over a line, and those are always looked up in all.
    /// - Parameter title: the line set as the title, whose type stays.
    static func apply(to storage: NSTextStorage, lines: NSRange? = nil, title: NSRange? = nil) {
        let string = storage.string, text = storage.mutableString
        let full = NSRange(location: 0, length: storage.length), lines = lines ?? full
        func matches(_ pattern: NSRegularExpression?, in range: NSRange) -> [NSTextCheckingResult] {
            pattern?.matches(in: string, range: range) ?? []
        }
        func quiet(_ marks: NSRange...) {
            let mark = QuietMark()
            for range in marks { storage.addAttribute(.quietMark, value: mark, range: range) }
        }
        func edge(_ range: NSRange, _ length: Int, atEnd: Bool = false) -> NSRange {
            NSRange(location: atEnd ? NSMaxRange(range) - length : range.location, length: length)
        }
        func isBlank(_ range: NSRange) -> Bool {
            text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: range).location == NSNotFound
        }
        let size = ContextTheme.bodyFont.pointSize
        storage.beginEditing()
        defer { storage.endEditing() }

        // Match each fence character separately so a longer closing fence is valid.
        // Backtick info strings cannot contain backticks (CommonMark).
        var fences: [NSRange] = []
        if hasMarks("```", "~~~", in: text, full) {
            fences = (matches(fenceTicks, in: full) + matches(fenceTildes, in: full))
                .map { NSIntersectionRange($0.range, lines) }.filter { $0.length > 0 }
        }
        // The lines at the top that Obsidian calls properties are no Markdown.
        let properties = CanvasTypography.propertiesRange(in: text).map { NSIntersectionRange($0, lines) }
        if let properties, properties.length > 0 { storage.addAttribute(.foregroundColor, value: ContextTheme.color(.tertiary), range: properties) }
        let plain = Ranges(fences + [properties].compactMap { $0 })

        var code = fences, spans: [NSTextCheckingResult] = []
        for match in matches(codeSpan, in: lines) where !plain.meets(match.range) {
            spans.append(match)
            code.append(match.range)
        }
        let isCode = Ranges(code + [properties].compactMap { $0 })

        var types: [Int: [NSAttributedString.Key: Any]] = [:]
        for match in matches(heading, in: lines) where !isCode.meets(match.range) {
            let line = text.lineRange(for: match.range)
            if line.location != title?.location {
                let level = match.range(at: 1).length
                let type = types[level] ?? [.font: ContextTheme.headingFont(level), .paragraphStyle: ContextTheme.headingParagraph(level)]
                types[level] = type
                storage.addAttributes(type, range: line)
            }
            // While it shows, it recedes.
            storage.addAttribute(.foregroundColor, value: ContextTheme.color(.tertiary), range: match.range)
            let end = NSMaxRange(match.range)
            if !isBlank(NSRange(location: end, length: NSMaxRange(line) - end)) { quiet(match.range) }
        }

        // What is a name or an address and not words: its * and _ are its own.
        var names = code + [properties].compactMap { $0 }, links: [NSRange] = []
        func isEmbed(_ range: NSRange) -> Bool { range.location > lines.location && text.character(at: range.location - 1) == 0x21 }
        if hasMarks("[[", in: text, lines) {
            for match in matches(wikiLink, in: lines) where !isCode.meets(match.range) {
                links.append(match.range)
                names.append(match.range)
                let words = match.range(at: 1)
                if !isEmbed(match.range), !isBlank(words) { quiet(edge(match.range, words.location - match.range.location), edge(match.range, 2, atEnd: true)) }
            }
        }
        if hasMarks("](", in: text, lines) {
            for match in matches(webLink, in: lines) where !isCode.meets(match.range) {
                links.append(match.range)
                let end = NSMaxRange(match.range(at: 1)), rest = NSRange(location: end, length: NSMaxRange(match.range) - end)
                names.append(rest)
                if !isEmbed(match.range) { quiet(edge(match.range, 1), rest) }
            }
        }
        if hasMarks("://", in: text, lines) { names += matches(address, in: lines).map(\.range) }
        let isName = Ranges(names)

        func emphasize(_ pattern: NSRegularExpression?, _ length: Int, strong: Bool, slanted: Bool) {
            for match in matches(pattern, in: lines) {
                let start = edge(match.range, length), end = edge(match.range, length, atEnd: true)
                guard !isName.meets(start), !isName.meets(end) else { continue }
                var fonts: [(NSFont, NSRange)] = []
                storage.enumerateAttribute(.font, in: match.range) { font, part, _ in
                    var font = font as? NSFont ?? ContextTheme.bodyFont
                    if strong { font = ContextTheme.strongFont(on: font) }
                    if slanted { font = ContextTheme.slantedFont(on: font) }
                    fonts.append((font, part))
                }
                for (font, part) in fonts { storage.addAttribute(.font, value: font, range: part) }
                quiet(start, end)
            }
        }
        if hasMarks("*", in: text, lines) {
            emphasize(strongEmphasis, 3, strong: true, slanted: true)
            emphasize(strong, 2, strong: true, slanted: false)
        }
        // Slanted last, so that it goes over what is bold already.
        if hasMarks("_", in: text, lines) {
            emphasize(strongLines, 2, strong: true, slanted: false)
            emphasize(emphasisLines, 1, strong: false, slanted: true)
        }
        if hasMarks("*", in: text, lines) { emphasize(emphasis, 1, strong: false, slanted: true) }

        for pattern in [listMarker, quote] {
            for match in matches(pattern, in: lines) where !isCode.meets(match.range) {
                storage.addAttribute(.foregroundColor, value: ContextTheme.color(.secondary), range: match.range)
            }
        }
        for range in links {
            storage.addAttributes([.foregroundColor: ContextTheme.color(.accent), .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        let mono: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: ContextTheme.color(.secondary)]
        for range in fences { storage.addAttributes(mono, range: range) }
        for match in spans {
            storage.addAttributes(mono, range: match.range)
            let ticks = match.range(at: 1).length
            if !isBlank(match.range(at: 2)) { quiet(edge(match.range, ticks), edge(match.range, ticks, atEnd: true)) }
        }
    }

    /// The address of the `[words](address)` around a place, as it is written.
    static func address(at index: Int, in text: NSString) -> String? {
        let line = text.lineRange(for: NSRange(location: min(index, text.length), length: 0))
        let match = webLink?.matches(in: text as String, range: line).first { $0.range.location <= index && index <= NSMaxRange($0.range) }
        // A title may stand behind the address: [words](address "title").
        return match.flatMap { text.substring(with: $0.range(at: 2)).split(separator: " ").first.map(String.init) }
    }

    static func hasMarks(_ marks: String..., in text: NSString, _ range: NSRange) -> Bool {
        marks.contains { text.range(of: $0, options: .literal, range: range).location != NSNotFound }
    }
}
