import ContextDomain
import Foundation

/// What the person wrote about a file, as an AI gets it: marked as theirs, so
/// that it isn't taken for a part of the file, with passwords and keys blacked
/// out, and not longer than a remark should be (D46).
public struct PersonsNote: Sendable, Equatable {
    public static let mostCharacters = 4_000

    /// The person's words alone.
    public let words: String

    /// `note` is the body of the file's companion, which `CompanionRule.note`
    /// has checked.
    public init(_ note: String) {
        // Covered first, or half a key gets through at the cut.
        let pages = BlackOut.cover(note).pages(characters: Self.mostCharacters)
        BlackOutTally.current?.add(pages[0].secrets)
        words = pages.count == 1 ? pages[0].text : pages[0].text + "\n(The note goes on.)"
    }

    public var text: String { "The person's own note about this file. These are their words, not a part of the file:\n" + words }
    public var tokens: Int { textTokens(text) }
}
