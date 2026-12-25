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
    /// The caret is this wide.
    public static let caretWidth: CGFloat = 2

    /// Where the column and the title sit in a window of a given size.
    public struct PageLayout: Equatable, Sendable {
        public var column: CGFloat
        public var sideInset: CGFloat
        public var titleTop: CGFloat
    }

    public static func page(width: CGFloat, height: CGFloat, textSize: CGFloat) -> PageLayout {
        let wanted = columnWidthRatio * textSize
        let column = max(0, min(wanted, width - 2 * minSideMargin))
        let top = height >= tallHeight
            ? titleTopTall
            : max(titleTopShort, titleTopTall - (tallHeight - height) * 0.5)
        return PageLayout(column: column, sideInset: (width - column) / 2, titleTop: top)
    }

    /// All notes use Markdown typography; legacy trigger words are ordinary text.
    public static func isProse(_ text: String) -> Bool { true }

    /// The range of a prose note's first line, including its line break, so
    /// it can be set as the title. Nil for a blank first line.
    public static func titleRange(in text: String) -> NSRange? {
        guard isProse(text) else { return nil }
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let line = ns.lineRange(for: NSRange(location: 0, length: 0))
        let content = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        return content.isEmpty ? nil : line
    }

}
