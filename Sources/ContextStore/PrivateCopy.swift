import ContextVault
import Foundation

extension NotePrivacy {
    /// The text with `private: true` in its front matter and nothing else
    /// changed: in the header it has, or in a new one on top when it has none
    /// or a damaged one.
    static func marking(_ text: String) -> String {
        var document = MarkdownDocument(parsing: text)
        if document.header != nil, document.text.utf8.elementsEqual(text.utf8) {
            document.setValue("true", for: "private")
            if isPrivate(text: document.text) { return document.text }
        }
        let newline = text.first(where: \.isNewline) == "\r\n" ? "\r\n" : "\n"
        return ["---", "private: true", "---", ""].joined(separator: newline) + text
    }
}
