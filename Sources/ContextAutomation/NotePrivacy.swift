import ContextVault
import Foundation

/// File-bytes to note text: UTF-8, one leading byte-order mark dropped
/// (it is not part of the note's text). Nil when the bytes are not UTF-8.
enum NoteFileText {
    static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }
}

/// The one privacy check automation tools call (D27). The shared
/// `NotePrivacy` repair lands on `feat/privacy-and-sqlite`; when it
/// merges, this body becomes a call to it and nothing else changes.
/// Until then it implements D27 directly: front matter `private: true`,
/// tag `private`, or `#private` in the text. Whatever cannot be read
/// is private (fail closed).
enum NotePrivacyCheck {
    static func isPrivate(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let text = NoteFileText.decode(data) else { return true }
        let document = MarkdownDocument(parsing: text)
        if document.value(for: "private")?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "true" { return true }
        if document.tags.contains(where: { $0.lowercased() == "private" }) { return true }
        return false
    }
}
