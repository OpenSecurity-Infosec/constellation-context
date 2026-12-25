import Foundation

/// File-bytes to note text: UTF-8, one leading byte-order mark dropped
/// (it is not part of the note's text). Nil when the bytes are not UTF-8.
///
/// The privacy decision itself is the shared `NotePrivacy` in
/// ContextVault (`isPrivate(data:)` / `isPrivate(text:)`); automation
/// tools call it on the bytes they already read.
enum NoteFileText {
    static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }
}
