import Foundation

/// How the canvas sets type. Display only: the file on disk stays plain
/// Markdown, and nothing here changes the text.
public enum CanvasTypography {
    /// The text size the design was drawn at. Every length below is the
    /// design's value at this size, kept as a ratio so it scales with the text.
    public static let referenceSize: CGFloat = 18
    /// Title size relative to the body size (36 at 18).
    public static let titleScale: CGFloat = 36 / 18
    /// Title line height relative to the body size (46 at 18).
    public static let titleLineHeight: CGFloat = 46 / 18
    /// Body line height relative to the body size (28 at 18).
    public static let bodyLineHeight: CGFloat = 28 / 18
    /// Space between two body lines (10 at 18). Each line is a paragraph.
    public static let paragraphSpacing: CGFloat = 10 / 18
    /// Space between the title and the body (30 at 18).
    public static let titleSpacing: CGFloat = 30 / 18
    /// A heading below the title is about as large as the text and semibold
    /// (18 beside 17 on the canvas); a second top heading in one note is a
    /// little larger.
    public static func headingScale(_ level: Int) -> CGFloat { level == 1 ? 23 / 18 : level == 2 ? 20 / 18 : 1 }
    /// Line height of a heading below the title.
    public static func headingLineHeight(_ level: Int) -> CGFloat { level == 1 ? 32 / 18 : 28 / 18 }
    /// More room above a heading than above a line, and less below it.
    public static let headingAbove: CGFloat = 4 / 18
    public static let headingBelow: CGFloat = 6 / 18
    /// Width of the column of text (640 at 18).
    public static let columnWidthRatio: CGFloat = 640 / 18
    /// The column never comes closer than this to a side of the window.
    public static let minSideMargin: CGFloat = 32
    /// The title starts this far from the window's top in a tall window.
    public static let titleTopTall: CGFloat = 96
    /// A window at least this tall gets the full top space.
    public static let tallHeight: CGFloat = 640
    /// Least top space, in a very short window.
    public static let titleTopShort: CGFloat = 36

    // MARK: A page of the writing look (boards 37 to 39)

    /// Text size relative to the usual body size (21 at 18).
    public static let writingScale: CGFloat = 21 / 18
    /// Its line height (36 at 18), the space between two paragraphs (28) and
    /// under the title (34), all relative to the usual body size.
    public static let writingLineHeight: CGFloat = 36 / 18
    public static let writingSpacing: CGFloat = 28 / 18
    public static let writingTitleSpacing: CGFloat = 34 / 18
    /// Width of its column (680 at 18): as many words to a line as elsewhere.
    public static let writingColumnRatio: CGFloat = 680 / 18

    // MARK: A table in the text (boards 16 and 25)

    /// Size of its words and of its head relative to the body size.
    public static let tableScale: CGFloat = 16 / 18
    public static let tableHeadScale: CGFloat = 13 / 18
    /// Line height of its words, and the space above and below them in a row.
    public static let tableLineHeight: CGFloat = 24 / 18
    public static let tableRowSpacing: CGFloat = 11 / 18

    /// The caret is this wide.
    public static let caretWidth: CGFloat = 2

    /// Where the column and the title sit in a window of a given size.
    public struct PageLayout: Equatable, Sendable {
        public var column: CGFloat
        public var sideInset: CGFloat
        public var titleTop: CGFloat
    }

    public static func page(width: CGFloat, height: CGFloat, textSize: CGFloat, columnRatio: CGFloat = columnWidthRatio) -> PageLayout {
        let wanted = columnRatio * textSize
        let column = max(0, min(wanted, width - 2 * minSideMargin))
        let top = height >= tallHeight
            ? titleTopTall
            : max(titleTopShort, titleTopTall - (tallHeight - height) * 0.5)
        return PageLayout(column: column, sideInset: (width - column) / 2, titleTop: top)
    }

    /// All notes use Markdown typography; legacy trigger words are ordinary text.
    public static func isProse(_ text: String) -> Bool { true }

    /// The range of a prose note's first line, including its line break, so
    /// it can be set as the title. Nil for a blank first line. In a note with
    /// properties at the top it is the first line below them.
    public static func titleRange(in text: String) -> NSRange? { titleRange(in: text as NSString) }

    public static func titleRange(in ns: NSString) -> NSRange? {
        guard ns.length > 0 else { return nil }
        if let properties = propertiesRange(in: ns) { return titleRange(in: ns, afterProperties: NSMaxRange(properties)) }
        let line = ns.lineRange(for: NSRange(location: 0, length: 0))
        // A note can begin with a table, and its head is no title.
        guard !MarkdownTable.isHead(ns, line) else { return nil }
        let content = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        return content.isEmpty ? nil : line
    }

    /// Callers that already parsed a header can supply its end, including
    /// when a YAML reader accepted blank lines or a `...` closing fence.
    public static func titleRange(in ns: NSString, afterProperties end: Int) -> NSRange? {
        guard end >= 0, end < ns.length else { return nil }
        let words = ns.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: NSRange(location: end, length: ns.length - end))
        guard words.location != NSNotFound else { return nil }
        let line = ns.lineRange(for: words)
        return MarkdownTable.isHead(ns, line) ? nil : line
    }

    /// The lines from `---` to `---` at the very top of a note, where
    /// Obsidian keeps its properties. Nil when there are none.
    public static func propertiesRange(in text: NSString) -> NSRange? {
        guard text.length > 4, text.hasPrefix("---") else { return nil }
        func isRule(_ line: NSRange) -> Bool { text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == "---" }
        var line = text.lineRange(for: NSRange(location: 0, length: 0))
        guard isRule(line) else { return nil }
        for _ in 0..<200 {
            let next = NSMaxRange(line)
            guard next < text.length else { return nil }
            line = text.lineRange(for: NSRange(location: next, length: 0))
            // A blank line means that the first one was only a rule.
            if text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            if isRule(line) || text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == "..." {
                return NSRange(location: 0, length: NSMaxRange(line))
            }
        }
        return nil
    }
}
