import Foundation

/// Whether a note is private, as a pure function over its text.
///
/// A note is private when any of these hold:
/// - front matter has `private: true`,
/// - front matter `tags:` contains `private`,
/// - the body has the tag `#private` outside any code.
///
/// Code means fenced blocks (``` or ~~~), indented code lines, and
/// inline `` `code` `` spans. When front matter is broken (for
/// example an unclosed `---` fence) but still mentions private
/// settings, the note is treated as private (fail closed).
public enum NotePrivacy {
    public static func isPrivate(_ document: MarkdownDocument) -> Bool {
        isPrivate(text: document.text)
    }

    public static func isPrivate(text: String) -> Bool {
        let document = MarkdownDocument(parsing: text)
        if frontMatterSaysPrivate(document) { return true }
        if brokenFrontMatterMentionsPrivate(text, document: document) { return true }
        return bodyHasPrivateTagOutsideCode(document.body)
    }

    // MARK: - Front matter

    private static func frontMatterSaysPrivate(_ document: MarkdownDocument) -> Bool {
        if let value = document.value(for: "private")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           value == "true" || value == "yes" {
            return true
        }
        let frontTags = (document.list(for: "tags") + document.list(for: "tag"))
            .flatMap { $0.split(separator: ",").map { normalizeTag(String($0)) } }
        if frontTags.contains("private") { return true }
        return false
    }

    private static func brokenFrontMatterMentionsPrivate(_ text: String, document: MarkdownDocument) -> Bool {
        // Only scan a leading front-matter-like block: text starting
        // with a `---` fence. When the fence never closes (broken),
        // MarkdownDocument treats everything as body, so scan the
        // lines up to the closing fence when present, else the
        // leading block up to the first blank line.
        let trimmed = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard trimmed.hasPrefix("---\n") || trimmed.hasPrefix("---\r\n") || trimmed == "---" else {
            return false
        }
        // Intact front matter was already checked precisely above.
        // Fallbacks below also cover malformed value lines inside a
        // closed header (tabs, odd spacing). They only fire when the
        // header text itself mentions private settings.
        guard let header = document.header else {
            // Unclosed fence: scan the leading block.
            var lines: [String] = []
            for line in trimmed.components(separatedBy: "\n") {
                if line.trimmingCharacters(in: .whitespaces).isEmpty && !lines.isEmpty { break }
                lines.append(line)
            }
            return mentionsPrivate(lines.joined(separator: "\n"))
        }
        return mentionsPrivate(header)
    }

    private static func mentionsPrivate(_ headerText: String) -> Bool {
        // `private: true` (tolerant of spacing/case/quotes).
        if matches(headerText, #"(?i)\bprivate\b\s*:\s*["']?(true|yes)\b"#) { return true }
        // tags list mentioning private, e.g. `tags: [private]` or `- private`.
        for line in headerText.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.lowercased().hasPrefix("tags:") || t.lowercased().hasPrefix("tag:") {
                if t.lowercased().contains("private") { return true }
            }
            if (t.hasPrefix("- ") || t == "-"),
               normalizeTag(String(t.dropFirst()).trimmingCharacters(in: .whitespaces)) == "private" {
                return true
            }
        }
        return false
    }

    // MARK: - Body tag outside code

    private static func bodyHasPrivateTagOutsideCode(_ body: String) -> Bool {
        var sawPrivate = false
        for line in textOutsideFences(body) {
            if line.hasPrefix("    ") || line.hasPrefix("\t") { continue } // indented code
            let withoutInlineCode = stripInlineCode(line)
            if matches(withoutInlineCode, #"(?:^|[\s(\[{])#private\b"#) {
                sawPrivate = true
            }
        }
        return sawPrivate
    }

    /// Lines with fenced code blocks (``` / ~~~) removed.
    private static func textOutsideFences(_ body: String) -> [String] {
        var out: [String] = []
        var fenceMarker: String?
        for rawLine in body.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let activeFence = fenceMarker {
                if trimmed.hasPrefix(activeFence) { fenceMarker = nil }
                continue
            }
            if trimmed.hasPrefix("```") { fenceMarker = "```"; continue }
            if trimmed.hasPrefix("~~~") { fenceMarker = "~~~"; continue }
            out.append(line)
        }
        return out
    }

    /// Removes inline code spans delimited by equal-length backtick runs.
    private static func stripInlineCode(_ line: String) -> String {
        var result = ""
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "`" {
                var ticks = 0
                var j = i
                while j < line.endIndex, line[j] == "`" { ticks += 1; j = line.index(after: j) }
                let fence = String(repeating: "`", count: ticks)
                if let close = line.range(of: fence, range: j..<line.endIndex) {
                    result.append(String(repeating: " ", count: ticks))
                    i = close.upperBound
                    continue
                }
                result.append(contentsOf: line[i..<j])
                i = j
            } else {
                result.append(line[i])
                i = line.index(after: i)
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func normalizeTag(_ tag: String) -> String {
        var t = tag.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasPrefix("#") { t.removeFirst() }
        return t
    }

    // Compiled once: these run per note during an index build.
    private static let privateColonRegex = try? NSRegularExpression(
        pattern: #"(?i)\bprivate\b\s*:\s*["']?(true|yes)\b"#)
    private static let privateTagRegex = try? NSRegularExpression(
        pattern: #"(?:^|[\s(\[{])#private\b"#)

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        let regex: NSRegularExpression?
        switch pattern {
        case #"(?i)\bprivate\b\s*:\s*["']?(true|yes)\b"#: regex = privateColonRegex
        case #"(?:^|[\s(\[{])#private\b"#: regex = privateTagRegex
        default: regex = try? NSRegularExpression(pattern: pattern)
        }
        guard let regex else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }
}
