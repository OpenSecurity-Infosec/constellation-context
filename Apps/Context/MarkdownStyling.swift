import AppKit

/// Display-only Markdown accents. Delimiters remain editable source text.
@MainActor
enum MarkdownStyling {
    /// - Parameter lines: whole lines to style; nil for all of them. Only
    ///   code fences reach over a line, and those are always looked up in all.
    static func apply(to storage: NSTextStorage, lines: NSRange? = nil) {
        let string = storage.string
        let full = NSRange(location: 0, length: storage.length), lines = lines ?? full
        var code: [NSRange] = []
        func matches(_ pattern: String, in range: NSRange) -> [NSTextCheckingResult] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
            return regex.matches(in: string, range: range)
        }
        func paint(_ pattern: String, _ attributes: [NSAttributedString.Key: Any]) {
            for match in matches(pattern, in: lines) where !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                storage.addAttributes(attributes, range: match.range)
            }
        }
        // Match each fence character separately so a longer closing fence is valid.
        // Backtick info strings cannot contain backticks (CommonMark).
        if hasFence(storage.mutableString, in: full) {
            let fences = matches("(?s)^ {0,3}(`{3,})[^`\\n]*\\n.*?(?:^ {0,3}\\1`*[ \\t]*(?:\\n|$)|\\z)", in: full)
                + matches("(?s)^ {0,3}(~{3,})[^\\n]*\\n.*?(?:^ {0,3}\\1~*[ \\t]*(?:\\n|$)|\\z)", in: full)
            code = fences.map { NSIntersectionRange($0.range, lines) }.filter { $0.length > 0 }
        }
        for match in matches("`[^`\\n]+`", in: lines) where !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            code.append(match.range)
        }
        paint("^ {0,3}#{1,6}[ \\t]+[^\\n]+", [.font: NSFont.systemFont(ofSize: ContextTheme.bodyFont.pointSize * 1.25, weight: .semibold)])
        paint("\\*\\*[^*\\n]+\\*\\*|__[^_\\n]+__", [.font: NSFont.boldSystemFont(ofSize: ContextTheme.bodyFont.pointSize)])
        paint("(?<!\\*)\\*[^*\\n]+\\*(?!\\*)|(?<![\\w_])_[^_\\n]+_(?![\\w_])", [.obliqueness: 0.18])
        paint("^[ \\t]*(?:[-+*]|[0-9]+[.)])[ \\t]+(?:\\[[ xX]\\])?", [.foregroundColor: NSColor.secondaryLabelColor])
        paint("^ {0,3}>[^\\n]*", [.foregroundColor: NSColor.secondaryLabelColor])
        paint("\\[\\[[^\\]\\n]+\\]\\]|\\[[^\\]\\n]+\\]\\([^\\n)]+\\)", [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue])
        for range in code {
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: ContextTheme.bodyFont.pointSize, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor], range: range)
        }
    }

    /// Whether a code fence can begin or end here.
    static func hasFence(_ text: NSString, in range: NSRange) -> Bool {
        text.range(of: "```", options: .literal, range: range).location != NSNotFound
            || text.range(of: "~~~", options: .literal, range: range).location != NSNotFound
    }
}
