import Foundation

/// One piece of Markdown syntax in a note, found for display styling on the
/// canvas. Ranges are UTF-16 (`NSRange`) so they apply straight to a text
/// view. Display only: nothing here changes the text.
public struct MarkdownSpan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(Int)
        case bold, italic, strikethrough, code
        case codeBlock
        case quote
        case listMarker
        case task(done: Bool)
        case rule
        case link
        case frontmatter
    }

    public var kind: Kind
    public var range: NSRange
    /// Syntax characters inside `range` that recede (`##`, `**`, backticks).
    public var markers: [NSRange]

    public init(_ kind: Kind, _ range: NSRange, markers: [NSRange] = []) {
        self.kind = kind
        self.range = range
        self.markers = markers
    }

    /// Whole-line kinds, styled before inline ones so inline styles layer on.
    public var isBlock: Bool {
        switch kind {
        case .heading, .codeBlock, .quote, .task, .rule, .frontmatter: true
        default: false
        }
    }
}

/// Finds the Markdown a note uses: ATX headings, emphasis, code, quotes,
/// lists, tasks, rules, links, wikilinks, fenced code, and frontmatter.
/// A line scanner plus a few inline patterns, not a full CommonMark parser;
/// it only has to style what people type.
public enum MarkdownSyntax {
    public static func spans(in text: String) -> [MarkdownSpan] {
        let ns = text as NSString
        var spans: [MarkdownSpan] = []
        var location = 0
        var lineIndex = 0
        var frontmatterStart: Int?
        var fence: (start: Int, opener: NSRange, char: Character)?

        while location < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
            let content = contentRange(of: lineRange, in: ns)
            let line = ns.substring(with: content)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isFirst = lineIndex == 0
            location = NSMaxRange(lineRange)
            lineIndex += 1

            // Frontmatter: `---` on the first line, closed by `---` or `...`.
            if isFirst, trimmed == "---", line == trimmed {
                frontmatterStart = content.location
                continue
            }
            if let start = frontmatterStart {
                if line == "---" || line == "..." {
                    spans.append(MarkdownSpan(.frontmatter, NSRange(location: start, length: NSMaxRange(content) - start)))
                    frontmatterStart = nil
                }
                continue
            }

            // Fenced code: everything between ``` (or ~~~) lines is code.
            if let open = fence {
                if trimmed.hasPrefix(String(repeating: open.char, count: 3)), leadingSpaces(line) <= 3 {
                    let range = NSRange(location: open.start, length: NSMaxRange(content) - open.start)
                    spans.append(MarkdownSpan(.codeBlock, range, markers: [open.opener, content]))
                    fence = nil
                }
                continue
            }
            if leadingSpaces(line) <= 3, let char = trimmed.first, char == "`" || char == "~",
               trimmed.hasPrefix(String(repeating: char, count: 3))
            {
                fence = (content.location, content, char)
                continue
            }

            lineSpans(line, at: content.location, into: &spans)
        }
        // An unclosed fence styles to the end, so a block reads as code while
        // it's being typed.
        if let open = fence {
            spans.append(MarkdownSpan(.codeBlock, NSRange(location: open.start, length: ns.length - open.start), markers: [open.opener]))
        }
        return spans
    }

    // MARK: - Lines

    private static func lineSpans(_ line: String, at offset: Int, into spans: inout [MarkdownSpan]) {
        let ns = line as NSString
        let whole = NSRange(location: 0, length: ns.length)
        func shifted(_ r: NSRange) -> NSRange { NSRange(location: r.location + offset, length: r.length) }

        if let m = Pattern.rule?.firstMatch(in: line, range: whole) {
            spans.append(MarkdownSpan(.rule, shifted(m.range)))
            return
        }
        // Where inline syntax starts: after a heading, quote, or list marker.
        var inlineStart = 0
        if let m = Pattern.heading?.firstMatch(in: line, range: whole) {
            let level = m.range(at: 1).length
            spans.append(MarkdownSpan(.heading(level), shifted(whole), markers: [shifted(m.range)]))
            inlineStart = NSMaxRange(m.range)
        } else if let m = Pattern.quote?.firstMatch(in: line, range: whole) {
            spans.append(MarkdownSpan(.quote, shifted(whole), markers: [shifted(m.range)]))
            inlineStart = NSMaxRange(m.range)
        } else if let m = Pattern.task?.firstMatch(in: line, range: whole) {
            let box = m.range(at: 3)
            let done = ns.substring(with: box).lowercased() == "x"
            spans.append(MarkdownSpan(.listMarker, shifted(m.range(at: 2))))
            let rest = NSRange(location: box.location - 1, length: ns.length - box.location + 1)
            spans.append(MarkdownSpan(.task(done: done), shifted(rest), markers: [shifted(NSRange(location: box.location - 1, length: 3))]))
            inlineStart = NSMaxRange(m.range)
        } else if let m = Pattern.list?.firstMatch(in: line, range: whole) {
            spans.append(MarkdownSpan(.listMarker, shifted(m.range(at: 2))))
            inlineStart = NSMaxRange(m.range)
        }
        inlineSpans(line, from: inlineStart, at: offset, into: &spans)
    }

    // MARK: - Inline

    private static func inlineSpans(_ line: String, from start: Int, at offset: Int, into spans: inout [MarkdownSpan]) {
        let ns = line as NSString
        let range = NSRange(location: start, length: ns.length - start)
        guard range.length > 0 else { return }
        func shifted(_ r: NSRange) -> NSRange { NSRange(location: r.location + offset, length: r.length) }

        // Code spans first; nothing inside them is Markdown.
        var taken: [NSRange] = []
        for m in Pattern.code?.matches(in: line, range: range) ?? [] {
            let r = m.range
            spans.append(MarkdownSpan(.code, shifted(r), markers: [
                shifted(NSRange(location: r.location, length: 1)),
                shifted(NSRange(location: NSMaxRange(r) - 1, length: 1)),
            ]))
            taken.append(r)
        }
        func free(_ r: NSRange) -> Bool { !taken.contains { NSIntersectionRange($0, r).length > 0 } }

        for m in Pattern.wikilink?.matches(in: line, range: range) ?? [] where free(m.range) {
            let open = m.range(at: 1)
            let close = NSRange(location: NSMaxRange(m.range) - 2, length: 2)
            spans.append(MarkdownSpan(.link, shifted(m.range), markers: [shifted(open), shifted(close)]))
            taken.append(m.range)
        }
        for m in Pattern.link?.matches(in: line, range: range) ?? [] where free(m.range) {
            let open = NSRange(location: m.range.location, length: m.range(at: 1).location - m.range.location)
            let tail = NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1)))
            spans.append(MarkdownSpan(.link, shifted(m.range), markers: [shifted(open), shifted(tail)]))
            taken.append(m.range)
        }
        let delimited: [(NSRegularExpression?, MarkdownSpan.Kind)] = [
            (Pattern.bold, .bold), (Pattern.strike, .strikethrough),
            (Pattern.italicStar, .italic), (Pattern.italicUnderscore, .italic),
        ]
        for (pattern, kind) in delimited {
            for m in pattern?.matches(in: line, range: range) ?? [] where free(m.range) {
                let width = m.range(at: 1).length
                spans.append(MarkdownSpan(kind, shifted(m.range), markers: [
                    shifted(NSRange(location: m.range.location, length: width)),
                    shifted(NSRange(location: NSMaxRange(m.range) - width, length: width)),
                ]))
            }
        }
    }

    // MARK: - Helpers

    private static func contentRange(of lineRange: NSRange, in ns: NSString) -> NSRange {
        var end = NSMaxRange(lineRange)
        while end > lineRange.location {
            let c = ns.character(at: end - 1)
            guard c == 0x0A || c == 0x0D else { break }
            end -= 1
        }
        return NSRange(location: lineRange.location, length: end - lineRange.location)
    }

    private static func leadingSpaces(_ line: String) -> Int {
        line.prefix(while: { $0 == " " }).count
    }

    private enum Pattern {
        // Literal patterns, covered by the tests. A pattern that failed to
        // compile would match nothing rather than crash.
        static let heading: NSRegularExpression? = make(#"^ {0,3}(#{1,6})(?:[ \t]+|$)"#)
        static let rule: NSRegularExpression? = make(#"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
        static let quote: NSRegularExpression? = make(#"^ {0,3}>[ \t]?"#)
        static let task: NSRegularExpression? = make(#"^([ \t]*)([-*+]|\d+[.)])[ \t]+\[([ xX])\](?:[ \t]+|$)"#)
        static let list: NSRegularExpression? = make(#"^([ \t]*)([-*+]|\d+[.)])[ \t]+"#)
        static let code: NSRegularExpression? = make(#"`[^`\n]+`"#)
        static let wikilink: NSRegularExpression? = make(#"(!?\[\[)[^\[\]\n]+\]\]"#)
        static let link: NSRegularExpression? = make(#"!?\[([^\[\]\n]+)\]\([^()\s]+\)"#)
        static let bold: NSRegularExpression? = make(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
        static let strike: NSRegularExpression? = make(#"(~~)(?=\S)(.+?)(?<=\S)~~"#)
        static let italicStar: NSRegularExpression? = make(#"(?<![*\w])(\*)(?![*\s])(.+?)(?<![*\s])\*(?![*\w])"#)
        static let italicUnderscore: NSRegularExpression? = make(#"(?<![_\w])(_)(?![_\s])(.+?)(?<![_\s])_(?![_\w])"#)

        private static func make(_ pattern: String) -> NSRegularExpression? {
            try? NSRegularExpression(pattern: pattern)
        }
    }
}
