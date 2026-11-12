import Foundation

/// Formatting commands for the canvas. Each one is a plain text edit that
/// writes Markdown syntax, so the file stays Markdown and the edit is one
/// undoable change. Running a command again removes what it added.
public enum MarkdownFormat: String, CaseIterable, Sendable {
    case heading1, heading2, heading3, body
    case bold, italic, strikethrough, code
    case bullet, task, quote

    public var title: String {
        switch self {
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .body: "Body"
        case .bold: "Bold"
        case .italic: "Italic"
        case .strikethrough: "Strikethrough"
        case .code: "Code"
        case .bullet: "Bulleted List"
        case .task: "Task"
        case .quote: "Quote"
        }
    }

    /// The edit to make: replace `range` with `replacement`, then select
    /// `selection`. Ranges are UTF-16.
    public struct Edit: Equatable, Sendable {
        public var range: NSRange
        public var replacement: String
        public var selection: NSRange
    }

    public func edit(in text: String, selection: NSRange) -> Edit {
        switch self {
        case .bold: Self.wrap(text, selection, "**")
        case .italic: Self.wrap(text, selection, "*")
        case .strikethrough: Self.wrap(text, selection, "~~")
        case .code: Self.wrap(text, selection, "`")
        case .heading1: Self.linePrefix(text, selection, .heading(1))
        case .heading2: Self.linePrefix(text, selection, .heading(2))
        case .heading3: Self.linePrefix(text, selection, .heading(3))
        case .body: Self.linePrefix(text, selection, .none)
        case .bullet: Self.linePrefix(text, selection, .bullet)
        case .task: Self.linePrefix(text, selection, .task)
        case .quote: Self.linePrefix(text, selection, .quote)
        }
    }

    // MARK: - Inline wrap

    private static func wrap(_ text: String, _ selection: NSRange, _ marker: String) -> Edit {
        let ns = text as NSString
        let m = (marker as NSString).length
        let selected = ns.substring(with: selection)
        // Already wrapped just outside the selection: unwrap.
        if selection.location >= m, NSMaxRange(selection) + m <= ns.length,
           ns.substring(with: NSRange(location: selection.location - m, length: m)) == marker,
           ns.substring(with: NSRange(location: NSMaxRange(selection), length: m)) == marker,
           !extendsMarker(ns, before: selection.location - m, after: NSMaxRange(selection) + m, marker)
        {
            return Edit(
                range: NSRange(location: selection.location - m, length: selection.length + 2 * m),
                replacement: selected,
                selection: NSRange(location: selection.location - m, length: selection.length)
            )
        }
        // The selection includes its own markers: unwrap.
        if selection.length >= 2 * m, selected.hasPrefix(marker), selected.hasSuffix(marker) {
            let inner = (selected as NSString).substring(with: NSRange(location: m, length: selection.length - 2 * m))
            return Edit(range: selection, replacement: inner, selection: NSRange(location: selection.location, length: selection.length - 2 * m))
        }
        return Edit(
            range: selection,
            replacement: marker + selected + marker,
            selection: NSRange(location: selection.location + m, length: selection.length)
        )
    }

    /// Whether the markers around a selection belong to a longer run, as
    /// `*` does inside `**bold**`. Then it isn't this marker's wrap.
    private static func extendsMarker(_ ns: NSString, before: Int, after: Int, _ marker: String) -> Bool {
        guard let c = marker.utf16.first else { return false }
        let left = before > 0 && ns.character(at: before - 1) == c
        let right = after < ns.length && ns.character(at: after) == c
        return left && right
    }

    // MARK: - Line prefix

    private enum Block: Equatable {
        case none, heading(Int), bullet, task, quote

        var prefix: String {
            switch self {
            case .none: ""
            case .heading(let level): String(repeating: "#", count: level) + " "
            case .bullet: "- "
            case .task: "- [ ] "
            case .quote: "> "
            }
        }
    }

    private static func linePrefix(_ text: String, _ selection: NSRange, _ target: Block) -> Edit {
        let ns = text as NSString
        let lines = ns.lineRange(for: selection)
        let original = ns.substring(with: lines)
        var parts = original.components(separatedBy: "\n")
        // A trailing newline leaves an empty last part that isn't a line.
        let endsWithNewline = original.hasSuffix("\n")
        if endsWithNewline { parts.removeLast() }
        if parts.isEmpty { parts = [""] }

        var firstDelta = 0
        for (i, line) in parts.enumerated() {
            let (indent, current, rest) = split(line)
            // Running a command on lines that already have it removes it.
            let next: Block = current == target ? .none : target
            let keepIndent = (next == .bullet || next == .task) ? indent : ""
            let rebuilt = keepIndent + next.prefix + rest
            if i == 0 { firstDelta = (rebuilt as NSString).length - (line as NSString).length }
            parts[i] = rebuilt
        }
        let replacement = parts.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
        let newLength = (replacement as NSString).length
        let newSelection: NSRange
        if parts.count == 1 && selection.length == 0 {
            // Keep the caret on the same character, never inside the prefix.
            let lineEnd = lines.location + newLength - (endsWithNewline ? 1 : 0)
            let caret = min(max(selection.location + firstDelta, lines.location), lineEnd)
            newSelection = NSRange(location: caret, length: 0)
        } else {
            newSelection = NSRange(location: lines.location, length: newLength - (endsWithNewline ? 1 : 0))
        }
        return Edit(range: lines, replacement: replacement, selection: newSelection)
    }

    /// A line's indent, block prefix, and the text after it.
    private static func split(_ line: String) -> (indent: String, block: Block, rest: String) {
        let indent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        let body = String(line.dropFirst(indent.count))
        let hashes = body.prefix(while: { $0 == "#" }).count
        if (1...6).contains(hashes), body.dropFirst(hashes).first == " " {
            return (indent, .heading(hashes), String(body.dropFirst(hashes + 1)))
        }
        for box in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] "] where body.hasPrefix(box) {
            return (indent, .task, String(body.dropFirst(box.count)))
        }
        for bullet in ["- ", "* ", "+ "] where body.hasPrefix(bullet) {
            return (indent, .bullet, String(body.dropFirst(2)))
        }
        if body.hasPrefix("> ") { return (indent, .quote, String(body.dropFirst(2))) }
        if body.hasPrefix(">") { return (indent, .quote, String(body.dropFirst(1))) }
        return (indent, .none, body)
    }
}
