import Foundation

/// The one privacy check every module shares (D27): a note is private
/// when its front matter says `private: true`, when its tags include
/// `private`, or when `#private` appears in its text. Whatever cannot
/// be read as UTF-8 text is private (fail closed).
///
/// This is the seam the shared `NotePrivacy` repair lands behind: when
/// it merges, these bodies become calls to it and nothing else changes.
public enum NotePrivacy {
    public static func isPrivate(data: Data) -> Bool {
        guard let text = decode(data) else { return true }
        return isPrivate(text: text)
    }

    public static func isPrivate(text: String) -> Bool {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let document = MarkdownDocument(parsing: text)
        if document.value(for: "private")?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "true" { return true }
        return document.tags.contains { $0.lowercased() == "private" }
    }

    /// UTF-8 text of file bytes, one leading byte-order mark dropped
    /// (it is not part of the note's text). Nil when not UTF-8.
    static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }
}
