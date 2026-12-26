import AppKit
import ContextDomain

/// How code is colored: theme tokens only, so every theme gets a look and
/// nothing here has a color of its own.
enum CodeLook {
    static func token(for kind: CodeTokenKind) -> ThemeToken {
        switch kind {
        case .keyword: .strategy
        case .function: .accent
        case .string: .good
        case .number: .live
        case .comment: .tertiary
        case .key: .accent
        case .type: .warn
        case .punctuation, .plain: .text
        }
    }

    static func color(_ kind: CodeTokenKind) -> NSColor { ContextTheme.color(token(for: kind)) }

    // MARK: Sizes, read off the design at text size 18

    /// A size of the design, for the person's own text size.
    static func scaled(_ size: CGFloat) -> CGFloat { size * ContextSettings.shared.fontSize / CanvasTypography.referenceSize }

    /// Code is set a little smaller than prose, on lines twice its size.
    static var font: NSFont { .monospacedSystemFont(ofSize: scaled(16), weight: .regular) }
    static var lineHeight: CGFloat { scaled(32) }
    /// From the line numbers to the text.
    static let sideInset: CGFloat = 14
    /// Room under a line for the sentence about its problem.
    static var problemRoom: CGFloat { scaled(44) }

    /// What a line of the design has more than AppKit gives the font. It goes
    /// below each line, so half of it belongs to the line that follows.
    static var spareRoom: CGFloat { max(0, lineHeight - ContextTheme.naturalLine(font)) }

    /// What every character has before its token's color goes on top.
    /// `room` is kept free below the paragraph.
    static func base(room: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let font = font, style = NSMutableParagraphStyle()
        style.lineSpacing = spareRoom
        style.paragraphSpacing = room
        style.tabStops = []
        style.defaultTabInterval = 4 * ("0" as NSString).size(withAttributes: [.font: font]).width
        return [.font: font, .foregroundColor: ContextTheme.ink, .paragraphStyle: style]
    }

    /// The characters a problem is drawn under. A problem at one place, such
    /// as a missing comma, gets the character there, or the one before it at
    /// the end of the text. Nil when the text is empty.
    static func underline(_ range: NSRange, textLength length: Int) -> NSRange? {
        guard length > 0 else { return nil }
        let start = min(max(range.location, 0), length - 1)
        if range.length > 0 { return NSRange(location: start, length: min(range.length, length - start)) }
        return NSRange(location: start, length: 1)
    }
}
