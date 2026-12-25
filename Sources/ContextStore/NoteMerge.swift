import ContextVault
import Foundation

/// Two versions of a note that grew from the same one, joined. Used wherever
/// a person's typing meets what another program wrote.
///
/// - Front matter is joined key by key, apart from the text. A key only one
///   side changed is as that side has it, byte for byte. On one that both
///   changed the person's value wins. The order is the file's.
/// - If either version is hidden from AIs, by `#private` or by one of the
///   person's own tags, the result is marked private: a join that dropped the
///   tag would show an AI the words that were under it.
/// - A file that is empty now takes nothing from a person who is typing: all
///   of their text stays.
/// - Line endings are the file's.
public struct NoteMerge: Equatable, Sendable {
    public var text: String
    /// Lines the file gained that are not in `text`, because the person
    /// changed the same words. Empty when no words get lost.
    public var lost: [String]

    /// `body` joins the texts below the front matter, which have LF only, and
    /// says whether they clashed. The person's words must win there.
    public static func join(
        base: String, mine: String, theirs: String, hidden: HiddenFromAIs = .onlyPrivate,
        body: (_ base: String, _ mine: String, _ theirs: String) -> (text: String, clash: Bool)
    ) -> NoteMerge {
        func plain(_ text: String) -> String {
            LineEndings.plain(text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text)
        }
        if isBlank(theirs), !isBlank(base), !mine.isSame(as: base) { return NoteMerge(text: mine, lost: []) }
        let b = HeaderMerge.split(plain(base)), m = HeaderMerge.split(plain(mine)), t = HeaderMerge.split(plain(theirs))
        let words = body(b.body, m.body, t.body)
        let header = HeaderMerge.join(base: b.header, mine: m.header, theirs: t.header)
        var top = header.text, lost = header.lost
        if !top.isEmpty, !top.hasSuffix("\n"), !words.text.isEmpty { top += "\n" }
        var text = top + words.text
        if !hidden.hides(text: text), hidden.hides(text: plain(mine)) || hidden.hides(text: plain(theirs)) {
            text = NotePrivacy.marking(text)
            lost.removeAll { HeaderMerge.key(of: $0[...]) == "private" }
        }
        if words.clash { lost += LostLines.of(t.body, notIn: words.text, base: b.body) }
        text = LineEndings.restored(text, like: theirs, or: mine)
        return NoteMerge(text: theirs.unicodeScalars.first == "\u{FEFF}" ? "\u{FEFF}" + text : text, lost: lost)
    }

    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.properties.isWhitespace || $0 == "\u{FEFF}" }
    }

    /// `other` as it may be kept beside a note that says `mine`: a version from
    /// before the note was hidden from AIs is as hidden.
    public static func copy(of other: String, beside mine: String, hidden: HiddenFromAIs = .onlyPrivate) -> String {
        hidden.hides(text: mine) && !hidden.hides(text: other) ? NotePrivacy.marking(other) : other
    }

    /// A copy that goes out of a folder no AI may see has nothing left that says
    /// so, and is marked private.
    public static func outOfHiddenFolder(_ text: String) -> String {
        NotePrivacy.isPrivate(text: text) ? text : NotePrivacy.marking(text)
    }

    /// Whether a copy made before has all of `lost` already.
    public static func holds(_ copy: String, _ lost: [String]) -> Bool {
        Set(lost).isSubset(of: split(LineEndings.plain(copy)))
    }

    /// What `base` and `other` surely have in common: `base` without the lines
    /// that `other` doesn't have in that place, not even with words added. For
    /// a join with a version that came from nobody knows where: its writer may
    /// never have seen those lines. With this as the base they count as added
    /// by whoever has them, and stay.
    static func common(_ base: String, with other: String) -> String {
        /// The front matter without its fences, and the text below it.
        func split(_ text: String) -> (header: [UInt8], body: [UInt8]) {
            let (header, body) = HeaderMerge.split(LineEndings.plain(text.withoutMark))
            return (Array((header?.dropFirst().dropLast().joined() ?? "").utf8), Array(body.utf8))
        }
        func common(_ old: [UInt8], _ new: [UInt8]) -> String {
            var out: [UInt8] = [], position = 0
            for hunk in ByteDiff.hunks(from: old, to: new, by: .lines) {
                out += old[position..<hunk.old.lowerBound]
                position = hunk.old.upperBound
                let gone = LostLines.of(
                    String(decoding: old[hunk.old], as: UTF8.self), notIn: "", base: String(decoding: new[hunk.new], as: UTF8.self))
                let lines = Set(gone.map { Array($0.utf8) })
                var start = hunk.old.lowerBound
                while start < position {
                    let end = old[start..<position].firstIndex(of: 0x0A) ?? position, next = min(end + 1, position)
                    if !lines.contains(Array(old[start..<end])) { out += old[start..<next] }
                    start = next
                }
            }
            return String(decoding: out + old[position...], as: UTF8.self)
        }
        let b = split(base), o = split(other), header = common(b.header, o.header), body = common(b.body, o.body)
        return header.isEmpty ? body : "---\n" + header + "---\n" + body
    }

    static func split(_ text: String) -> [String] {
        text.utf8.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
    }
}
