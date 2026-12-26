import AppKit
import ContextDomain

/// How code is colored: theme tokens only, so every theme gets a look and
/// nothing here has a color of its own.
enum CodeLook {
    static func token(for kind: CodeTokenKind) -> ThemeToken {
        switch kind {
        case .keyword: .accent
        case .string: .good
        case .number: .live
        case .comment: .tertiary
        case .key: .strategy
        case .type: .warn
        case .punctuation: .secondary
        case .plain: .text
        }
    }

    static func color(_ kind: CodeTokenKind) -> NSColor { ContextTheme.color(token(for: kind)) }

    /// What every character has before its token's color goes on top.
    @MainActor
    static func base() -> [NSAttributedString.Key: Any] {
        [.font: ContextTheme.monoFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: ContextTheme.bodyParagraph(prose: false)]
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
