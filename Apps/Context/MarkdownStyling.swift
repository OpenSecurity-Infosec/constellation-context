import AppKit
import ContextDomain

/// One pair of Markdown marks, or the marks in front of a heading. Every part
/// of it carries the same object, so that they come and go together.
/// `QuietMarks` leaves them out of the drawing; the text always has them.
final class QuietMark: NSObject, Sendable {
    /// Where it starts in its line. No two in one line start at one place, and
    /// a line that is styled again has the same marks as before.
    let start: Int

    init(start: Int) { self.start = start }

    override func isEqual(_ object: Any?) -> Bool { (object as? QuietMark)?.start == start }
    override var hash: Int { start }
}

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
    // Before a | is the note's name, and after it what is read. No space
    // inside the brackets: `[[ -f key.pem ]]` is a test in a shell script.
    private static let wikiLink = regex(#"(?<!\\)\[\[(?!\s)(?:[^\[\]\n|]++\|(?=[^\[\]\n]))?([^\[\]\n]++)(?<!\s)\]\]"#)
    // An address has no spaces, unless it is in <>. Behind it can be a title.
    // Anything else in round brackets is the person's own words.
    private static let webLink = regex(#"(?<![\\\]])\[((?=[^\S\n]*+[^\s\]])[^\[\]\n]++(?:\[[^\[\]\n]*+\][^\[\]\n]*+)*+)\]\((<[^<>\n]++>|(?!<)(?=[^\s)])[^\s()]*+(?:\([^\s()]*+\)[^\s()]*+)*+)(?:[ \t]++(?:"[^"\n]*+"|'[^'\n]*+'|\([^()\n]*+\)))?[ \t]*+\)"#)
    private static let address = regex(#"[A-Za-z][A-Za-z0-9+.\-]{0,20}+://[^\s<>"'*)\]]+"#)

    // Emphasis as CommonMark has it, near enough: a mark touches the words it
    // is for, `2 * 3 * 4` and `a_snake_name` are no emphasis, `\*` is no mark.
    // Each stops at the next mark that could begin another one. A pattern that
    // runs on over them took 14 seconds for one long line of JSON.
    private static func starred(_ count: Int) -> NSRegularExpression? {
        let mark = String(repeating: "\\*", count: count)
        let inside = count == 2 ? #"[^*\n]*+(?:\*(?!\*)[^*\n]*+)*+"# : #"[^*\n]++"#
        return regex(#"(?<![\\*])(?:(?<!\w)|(?="# + mark + #"\w))"# + mark + #"(?![\s*])"# + inside
            + #"(?<![\s\\*])(?:(?<=\w)"# + mark + "|" + mark + #"(?!\w))(?!\*)"#)
    }

    private static let strongEmphasis = starred(3), strong = starred(2), emphasis = starred(1)
    private static let strongLines = regex(#"(?<![\\\w])__(?![\s_])[^_\n]*+(?:_(?!_)[^_\n]*+)*+(?<![\s\\_])__(?!\w)"#)
    private static let emphasisLines = regex(#"(?<![\\\w])_(?![\s_])[^_\n]*+(?:(?:(?<=\w)_(?=\w)|(?<=\\)_)[^_\n]*+)*+(?<![\s\\_])_(?!\w)"#)

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    private enum Made: Hashable { case heading(Int, CGFloat), strong(NSFont), slanted(NSFont), code(CGFloat) }
    private static var made: [Made: NSFont] = [:]

    /// Each font is made once. This runs on every key, and AppKit has been
    /// seen to answer with no font at all when asked for very many.
    private static func font(_ which: Made) -> NSFont {
        if let known = made[which] { return known }
        let font = switch which {
        case .heading(let level, _): ContextTheme.headingFont(level)
        case .strong(let font): ContextTheme.strongFont(on: font)
        case .slanted(let font): ContextTheme.slantedFont(on: font)
        case .code(let size): NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        made[which] = font
        return font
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

        /// The first that ends behind a place.
        private func first(after place: Int) -> Int {
            var low = 0, high = all.count
            while low < high {
                let middle = (low + high) / 2
                if NSMaxRange(all[middle]) > place { high = middle } else { low = middle + 1 }
            }
            return low
        }

        func meets(_ range: NSRange) -> Bool {
            let index = first(after: range.location)
            return index < all.count && all[index].location < NSMaxRange(range)
        }

        func parts(in range: NSRange) -> [NSRange] {
            all[first(after: range.location)...].prefix { $0.location < NSMaxRange(range) }.map { NSIntersectionRange($0, range) }
        }
    }

    /// - Parameter lines: whole lines to style; nil for all of them. Only
    ///   code fences reach over a line, and those are always looked up in all.
    /// - Parameter title: the line set as the title, whose type stays.
    static func apply(to storage: NSTextStorage, lines: NSRange? = nil, title: NSRange? = nil) {
        let text = storage.mutableString
        let full = NSRange(location: 0, length: storage.length), lines = lines ?? full
        // Match each fence character separately so a longer closing fence is valid.
        // Backtick info strings cannot contain backticks (CommonMark).
        var fences: [NSRange] = []
        if hasMarks("```", "~~~", in: text, full) {
            let string = storage.string
            fences = [fenceTicks, fenceTildes].flatMap { $0?.matches(in: string, range: full) ?? [] }.map(\.range)
        }
        let isFence = Ranges(fences)
        // The lines at the top that Obsidian calls properties are no Markdown.
        let properties = PageParts.propertiesEnd(text).map { NSRange(location: 0, length: $0) }
        storage.beginEditing()
        defer { storage.endEditing() }
        // A part at a time, from the top. An attributed string keeps its runs
        // in a row, and putting one in moves all that come after it: a pass
        // over the whole of a long note for each kind of mark took minutes.
        var start = lines.location
        while start < NSMaxRange(lines) {
            let end = min(start + 8_000, NSMaxRange(lines))
            let part = text.lineRange(for: NSRange(location: start, length: end - start))
            apply(to: storage, part: part, fences: isFence.parts(in: part), properties: properties.map { NSIntersectionRange($0, part) }.flatMap { $0.length > 0 ? $0 : nil }, title: title)
            start = NSMaxRange(part)
        }
    }

    /// Places in here count from the start of `part`, except in `storage`.
    private static func apply(to storage: NSTextStorage, part: NSRange, fences: [NSRange], properties: NSRange?, title: NSRange?) {
        let string = storage.mutableString.substring(with: part), text = string as NSString
        let lines = NSRange(location: 0, length: part.length), size = ContextSettings.shared.fontSize
        func shift(_ range: NSRange, by offset: Int) -> NSRange { NSRange(location: range.location + offset, length: range.length) }
        func matches(_ pattern: NSRegularExpression?) -> [NSTextCheckingResult] { pattern?.matches(in: string, range: lines) ?? [] }
        func set(_ attributes: [NSAttributedString.Key: Any], _ range: NSRange) { storage.addAttributes(attributes, range: shift(range, by: part.location)) }
        // Asked for every mark, and the text can be one very long line.
        var known = NSRange(location: 0, length: 0)
        func line(at place: Int) -> NSRange {
            if !NSLocationInRange(place, known) { known = text.lineRange(for: NSRange(location: place, length: 0)) }
            return known
        }
        var marks: [NSRange] = []
        func quiet(_ parts: NSRange...) {
            guard let first = parts.first?.location else { return }
            let mark = QuietMark(start: first - line(at: first).location)
            for range in parts { set([.quietMark: mark], range) }
            marks += parts
        }
        func edge(_ range: NSRange, _ length: Int, atEnd: Bool = false) -> NSRange {
            NSRange(location: atEnd ? NSMaxRange(range) - length : range.location, length: length)
        }
        func isBlank(_ range: NSRange) -> Bool {
            text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: range).location == NSNotFound
        }
        let fences = fences.map { shift($0, by: -part.location) }, properties = properties.map { [shift($0, by: -part.location)] } ?? []
        for range in properties { set([.foregroundColor: ContextTheme.color(.tertiary)], range) }
        let isPlain = Ranges(fences + properties)
        let spans = hasMarks("`", in: text, lines) ? matches(codeSpan).filter { !isPlain.meets($0.range) } : []
        var names = fences + properties + spans.map(\.range)
        let isCode = Ranges(names)

        if hasMarks("#", in: text, lines) {
            var types: [Int: [NSAttributedString.Key: Any]] = [:]
            for match in matches(heading) where !isCode.meets(match.range) {
                let line = line(at: match.range.location), end = NSMaxRange(match.range)
                if line.location + part.location != title?.location {
                    let level = match.range(at: 1).length
                    let type = types[level] ?? [.font: Self.font(.heading(level, size)), .paragraphStyle: ContextTheme.headingParagraph(level)]
                    types[level] = type
                    set(type, line)
                }
                // Also when nothing stands behind it, and it always shows.
                set([.foregroundColor: ContextTheme.color(.tertiary)], match.range)
                if !isBlank(NSRange(location: end, length: NSMaxRange(line) - end)) { quiet(match.range) }
            }
        }

        // What is a name or an address and not words: its * and _ are its own.
        var links: [NSRange] = []
        func isEmbed(_ range: NSRange) -> Bool { range.location > 0 && text.character(at: range.location - 1) == 0x21 }
        if hasMarks("[[", in: text, lines) {
            for match in matches(wikiLink) where !isCode.meets(match.range) {
                links.append(match.range)
                names.append(match.range)
                let words = match.range(at: 1)
                if !isEmbed(match.range), !isBlank(words) { quiet(edge(match.range, words.location - match.range.location), edge(match.range, 2, atEnd: true)) }
            }
        }
        if hasMarks("](", in: text, lines) {
            for match in matches(webLink) where !isCode.meets(match.range) {
                links.append(match.range)
                let end = NSMaxRange(match.range(at: 1)), rest = NSRange(location: end, length: NSMaxRange(match.range) - end)
                names.append(rest)
                if !isEmbed(match.range) { quiet(edge(match.range, 1), rest) }
            }
        }
        if hasMarks("://", in: text, lines) { names += matches(address).map(\.range) }
        let isName = Ranges(names)

        func emphasize(_ pattern: NSRegularExpression?, _ length: Int, strong: Bool, slanted: Bool) {
            for match in matches(pattern) {
                let start = edge(match.range, length), end = edge(match.range, length, atEnd: true)
                guard !isName.meets(start), !isName.meets(end) else { continue }
                var fonts: [(NSFont, NSRange)] = []
                storage.enumerateAttribute(.font, in: shift(match.range, by: part.location)) { font, run, _ in
                    var font = font as? NSFont ?? ContextTheme.bodyFont
                    if strong { font = Self.font(.strong(font)) }
                    if slanted { font = Self.font(.slanted(font)) }
                    fonts.append((font, run))
                }
                for (font, run) in fonts { storage.addAttribute(.font, value: font, range: run) }
                quiet(start, end)
            }
        }
        let hasStars = hasMarks("*", in: text, lines)
        if hasStars {
            emphasize(strongEmphasis, 3, strong: true, slanted: true)
            emphasize(strong, 2, strong: true, slanted: false)
        }
        // Slanted last, so that it goes over what is bold already.
        if hasMarks("_", in: text, lines) {
            emphasize(strongLines, 2, strong: true, slanted: false)
            emphasize(emphasisLines, 1, strong: false, slanted: true)
        }
        if hasStars { emphasize(emphasis, 1, strong: false, slanted: true) }

        for match in matches(listMarker) + matches(quote) where !isCode.meets(match.range) {
            set([.foregroundColor: ContextTheme.color(.secondary)], match.range)
        }
        for range in links { set([.foregroundColor: ContextTheme.color(.accent), .underlineStyle: NSUnderlineStyle.single.rawValue], range) }
        let mono: [NSAttributedString.Key: Any] = [
            .font: font(.code(size)), .foregroundColor: ContextTheme.color(.secondary),
        ]
        for range in fences { set(mono, range) }
        for match in spans {
            set(mono, match.range)
            let ticks = match.range(at: 1).length
            if !isBlank(match.range(at: 2)) { quiet(edge(match.range, ticks), edge(match.range, ticks, atEnd: true)) }
        }
        // While they show, they recede behind the words.
        for range in marks {
            storage.removeAttribute(.underlineStyle, range: shift(range, by: part.location))
            set([.foregroundColor: ContextTheme.color(.tertiary)], range)
        }
    }

    /// The address of the `[words](address)` around a place, as it is written.
    static func address(at index: Int, in text: NSString) -> String? {
        let line = text.lineRange(for: NSRange(location: min(index, text.length), length: 0))
        let match = webLink?.matches(in: text as String, range: line).first { $0.range.location <= index && index <= NSMaxRange($0.range) }
        return match.map { text.substring(with: $0.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "<>")) }
    }

    static func hasMarks(_ marks: String..., in text: NSString, _ range: NSRange) -> Bool {
        marks.contains { text.range(of: $0, options: .literal, range: range).location != NSNotFound }
    }
}
