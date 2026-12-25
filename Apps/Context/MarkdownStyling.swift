import AppKit

/// Display-only Markdown accents. Delimiters remain editable source text.
@MainActor
enum MarkdownStyling {
    // Made once: this runs on every key.
    private static let fenceTicks = regex("(?s)^ {0,3}(`{3,})[^`\\n]*\\n.*?(?:^ {0,3}\\1`*[ \\t]*(?:\\n|$)|\\z)")
    private static let fenceTildes = regex("(?s)^ {0,3}(~{3,})[^\\n]*\\n.*?(?:^ {0,3}\\1~*[ \\t]*(?:\\n|$)|\\z)")
    private static let codeSpan = regex("`[^`\\n]+`")
    private static let heading = regex("^ {0,3}#{1,6}[ \\t]+[^\\n]+")
    private static let bold = regex("\\*\\*[^*\\n]+\\*\\*|__[^_\\n]+__")
    private static let italic = regex("(?<!\\*)\\*[^*\\n]+\\*(?!\\*)|(?<![\\w_])_[^_\\n]+_(?![\\w_])")
    private static let listMarker = regex("^[ \\t]*(?:[-+*]|[0-9]+[.)])[ \\t]+(?:\\[[ xX]\\])?")
    private static let quote = regex("^ {0,3}>[^\\n]*")
    private static let link = regex("\\[\\[[^\\]\\n]+\\]\\]|\\[[^\\]\\n]+\\]\\([^\\n)]+\\)")

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    /// - Parameter lines: whole lines to style; nil for all of them. Only
    ///   code fences reach over a line, and those are always looked up in all.
    static func apply(to storage: NSTextStorage, lines: NSRange? = nil) {
        let string = storage.string
        let full = NSRange(location: 0, length: storage.length), lines = lines ?? full
        var code: [NSRange] = []
        func matches(_ pattern: NSRegularExpression?, in range: NSRange) -> [NSTextCheckingResult] {
            pattern?.matches(in: string, range: range) ?? []
        }
        func paint(_ pattern: NSRegularExpression?, _ attributes: [NSAttributedString.Key: Any]) {
            for match in matches(pattern, in: lines) where !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                storage.addAttributes(attributes, range: match.range)
            }
        }
        // Match each fence character separately so a longer closing fence is valid.
        // Backtick info strings cannot contain backticks (CommonMark).
        if hasMarks("```", "~~~", in: storage.mutableString, full) {
            let fences = matches(fenceTicks, in: full)
                + matches(fenceTildes, in: full)
            code = fences.map { NSIntersectionRange($0.range, lines) }.filter { $0.length > 0 }
        }
        for match in matches(codeSpan, in: lines) where !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            code.append(match.range)
        }
        paint(heading, [.font: NSFont.systemFont(ofSize: ContextTheme.bodyFont.pointSize * 1.25, weight: .semibold)])
        paint(bold, [.font: NSFont.boldSystemFont(ofSize: ContextTheme.bodyFont.pointSize)])
        paint(italic, [.obliqueness: 0.18])
        paint(listMarker, [.foregroundColor: ContextTheme.color(.secondary)])
        paint(quote, [.foregroundColor: ContextTheme.color(.secondary)])
        paint(link, [.foregroundColor: ContextTheme.color(.accent), .underlineStyle: NSUnderlineStyle.single.rawValue])
        for range in code {
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: ContextTheme.bodyFont.pointSize, weight: .regular), .foregroundColor: ContextTheme.color(.secondary)], range: range)
        }
    }

    static func hasMarks(_ marks: String..., in text: NSString, _ range: NSRange) -> Bool {
        marks.contains { text.range(of: $0, options: .literal, range: range).location != NSNotFound }
    }
}
