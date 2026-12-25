import ContextVault
import Foundation

/// Two versions of a note that grew from the same one, joined. Used wherever
/// a person's typing meets what another program wrote.
///
/// - Front matter is joined key by key, apart from the text. A key only one
///   side changed is as that side has it, byte for byte. On one that both
///   changed the person's value wins. The order is the file's.
/// - If either version is private, so is the result.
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
        base: String, mine: String, theirs: String,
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
        if !NotePrivacy.isPrivate(text: text), NotePrivacy.isPrivate(text: plain(mine)) || NotePrivacy.isPrivate(text: plain(theirs)) {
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
    /// before the note was marked private is as private.
    public static func copy(of other: String, beside mine: String) -> String {
        NotePrivacy.isPrivate(text: mine) && !NotePrivacy.isPrivate(text: other) ? NotePrivacy.marking(other) : other
    }

    /// Whether a copy made before has all of `lost` already.
    public static func holds(_ copy: String, _ lost: [String]) -> Bool {
        Set(lost).isSubset(of: split(LineEndings.plain(copy)))
    }

    /// The lines of `text`, below its front matter and in it, that `other`
    /// doesn't have in that place, not even with words added. They were taken
    /// out there, or `other` was made by somebody who never saw them.
    static func missing(of text: String, in other: String) -> [String] {
        parts(of: text, in: other).flatMap(\.missing)
    }

    /// What `base` and `other` surely have in common: `base` without what is
    /// `missing` in `other`. For a join with a version that came from nobody
    /// knows where. Words of the base that aren't in it may be new to its
    /// writer; with this as the base they count as added, and stay.
    static func common(_ base: String, with other: String) -> String {
        let parts = parts(of: base, in: other)
        return parts[0].common.isEmpty ? parts[1].common : "---\n" + parts[0].common + "---\n" + parts[1].common
    }

    /// The front matter without its fences, and the text below it.
    private static func parts(of text: String, in other: String) -> [(common: String, missing: [String])] {
        func split(_ text: String) -> [[UInt8]] {
            let (header, body) = HeaderMerge.split(LineEndings.plain(text.withoutMark))
            return [Array((header?.dropFirst().dropLast().joined() ?? "").utf8), Array(body.utf8)]
        }
        return zip(split(text), split(other)).map { old, new in
            var common: [UInt8] = [], missing: [String] = [], position = 0
            for hunk in ByteDiff.hunks(from: old, to: new, by: .lines) {
                common += old[position..<hunk.old.lowerBound]
                position = hunk.old.upperBound
                let gone = LostLines.of(String(decoding: old[hunk.old], as: UTF8.self), notIn: "", base: String(decoding: new[hunk.new], as: UTF8.self))
                missing += gone
                let known = Set(gone.map { Array($0.utf8) })
                var start = hunk.old.lowerBound
                while start < hunk.old.upperBound {
                    let end = old[start..<hunk.old.upperBound].firstIndex(of: 0x0A) ?? hunk.old.upperBound
                    let next = min(end + 1, hunk.old.upperBound)
                    if !known.contains(Array(old[start..<end])) { common += old[start..<next] }
                    start = next
                }
            }
            common += old[position...]
            return (String(decoding: common, as: UTF8.self), missing)
        }
    }

    static func split(_ text: String) -> [String] {
        text.utf8.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
    }
}
