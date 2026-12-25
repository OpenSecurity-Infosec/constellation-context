import ContextVault
import Foundation

/// Whether an AI must be told this note does not exist (D27).
///
/// Stand-in: the turns code asks only here. Once `ContextVault.NotePrivacy` is
/// on master, replace the whole body with `NotePrivacy.isPrivate(text: text)`.
func noteIsPrivate(_ text: String) -> Bool {
    func has(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
    if has(#"#private(?![\p{L}\p{N}_-])"#, in: text) { return true }
    let text = text.hasPrefix("\u{FEFF}") ? String(text.unicodeScalars.dropFirst()) : text
    guard text.hasPrefix("---") else { return false }
    // An unclosed header parses as body; look through all of it.
    let header = MarkdownDocument(parsing: text).header ?? text
    return has(#"(?m)^\s*["']?private["']?[ \t]*:(?![ \t]*["']?(false|no|off|0)?["']?[ \t]*(#.*)?$)"#, in: header)
        || has(#"(?m)^\s*["']?tags?["']?\s*:.*(?<![\w-])private(?![\w-])"#, in: header)
        || has(#"(?m)^\s*-\s*["']?private(?![\w-])"#, in: header)
}
