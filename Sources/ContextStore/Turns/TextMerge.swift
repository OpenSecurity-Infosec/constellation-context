import Foundation

/// A replacement of a byte range. A list of them is always in order and
/// never overlaps.
struct ByteEdit: Equatable {
    var range: Range<Int>
    var replacement: [UInt8]
    /// Ids of the changes it carries out.
    var changes: [Int]
    /// The person changed the same words; `range` covers theirs.
    var conflicts = false
}

enum TextMerge {
    /// The text with the edits made, and the edits that reverse them.
    static func apply(_ edits: [ByteEdit], to text: [UInt8]) -> (text: [UInt8], inverse: [ByteEdit]) {
        var out: [UInt8] = []
        var inverse: [ByteEdit] = []
        var position = 0
        for edit in edits {
            out += text[position..<edit.range.lowerBound]
            let start = out.count
            out += edit.replacement
            inverse.append(ByteEdit(range: start..<out.count, replacement: Array(text[edit.range]), changes: edit.changes))
            position = edit.range.upperBound
        }
        out += text[position...]
        return (out, inverse)
    }

    /// Moves edits made against `old` onto `new`, which the person may have
    /// edited since. An edit whose words are untouched only shifts. One whose
    /// words were touched comes back marked `conflicts`, widened to cover the
    /// person's edit, with a replacement that would discard it there and
    /// nowhere else. When the person already made the very same edit there is
    /// no clash. Edits that met the same hand edit come back as one, unless
    /// `joined` is false.
    ///
    /// One that only adds lines below a line stays below it when the person
    /// goes on writing that line: it is widened to the end of the line, with
    /// their words in it.
    static func rebase(_ edits: [ByteEdit], from old: [UInt8], to new: [UInt8], joined: Bool = true) -> [ByteEdit] {
        guard old != new else { return edits }
        /// Those that were widened, and as they were.
        var narrow: [Int: ByteEdit] = [:]
        let hunks = ByteDiff.hunks(from: old, to: new)
        let oldText = String(decoding: old, as: UTF8.self), newText = String(decoding: new, as: UTF8.self)
        var out: [ByteEdit] = []
        /// The group of clashing edits being built, always `out.last`.
        var group: (hunks: ClosedRange<Int>, old: Range<Int>, edits: [ByteEdit])?

        for edit in edits {
            let hit = hunks.indices.filter { touches(edit.range, hunks[$0].old) }
            guard let first = hit.first, let last = hit.last else {
                group = nil
                let shift = hunks.last { $0.old.upperBound <= edit.range.lowerBound }
                    .map { $0.new.upperBound - $0.old.upperBound } ?? 0
                var moved = edit
                moved.range = (edit.range.lowerBound + shift)..<(edit.range.upperBound + shift)
                // An accent typed right after the words belongs to them.
                moved.conflicts = [\Range<Int>.lowerBound, \.upperBound].contains {
                    isCharacterBoundary(edit.range[keyPath: $0], in: oldText)
                        && !isCharacterBoundary(moved.range[keyPath: $0], in: newText)
                }
                if !moved.conflicts, let added = linesBelow(edit, in: old), !endsLine(moved.range.upperBound, in: new) {
                    narrow[out.count] = moved
                    var end = new[moved.range.upperBound...].firstIndex(of: 0x0A) ?? new.count
                    if new[end - 1] == 0x0D { end -= 1 }
                    moved.range = moved.range.lowerBound..<end
                    moved.replacement = Array(new[moved.range] + added)
                }
                out.append(moved)
                continue
            }
            var span = first...last
            var region = min(edit.range.lowerBound, hunks[first].old.lowerBound)
                ..< max(edit.range.upperBound, hunks[last].old.upperBound)
            var members = [edit]
            if joined, let open = group, open.hunks.upperBound >= first {
                span = open.hunks.lowerBound...max(last, open.hunks.upperBound)
                region = open.old.lowerBound..<max(region.upperBound, open.old.upperBound)
                members = open.edits + members
                out.removeLast()
            }
            group = (span, region, members)
            let start = hunks[span.lowerBound], end = hunks[span.upperBound]
            let local = members.map { member in
                var local = member
                local.range = (member.range.lowerBound - region.lowerBound)..<(member.range.upperBound - region.lowerBound)
                return local
            }
            let theirs = (start.new.lowerBound - (start.old.lowerBound - region.lowerBound))
                ..< (end.new.upperBound + (region.upperBound - end.old.upperBound))
            let ours = apply(local, to: Array(old[region])).text
            out.append(ByteEdit(
                range: theirs, replacement: ours, changes: members.flatMap(\.changes),
                conflicts: !new[theirs].elementsEqual(ours)
            ))
        }
        // Two lines were joined, and each has something to go below it.
        for (i, plain) in narrow where out.indices.contains(where: { $0 != i && out[$0].range.overlaps(out[i].range) }) {
            out[i] = plain
            out[i].conflicts = true
        }
        return out
    }

    /// What an edit adds below a line it leaves as it is, or nil when it does
    /// anything else.
    static func linesBelow(_ edit: ByteEdit, in text: [UInt8]) -> ArraySlice<UInt8>? {
        let added = edit.replacement.dropFirst(edit.range.count)
        guard !edit.range.isEmpty, added.first == 0x0A || added.starts(with: [0x0D, 0x0A]), text[edit.range.upperBound - 1] != 0x0A,
              endsLine(edit.range.upperBound, in: text), edit.replacement.starts(with: text[edit.range]) else { return nil }
        return added
    }

    private static func endsLine(_ offset: Int, in text: [UInt8]) -> Bool {
        offset == text.count || text[offset] == 0x0A || text[offset...].starts(with: [0x0D, 0x0A])
    }

    /// Whether the person's edit reached the words of ours. Typing right
    /// beside them doesn't, except where ours is a bare position (putting
    /// back deleted words): then which side it belongs on is unknown.
    private static func touches(_ edit: Range<Int>, _ hunk: Range<Int>) -> Bool {
        if edit.isEmpty && hunk.isEmpty { return edit.lowerBound == hunk.lowerBound }
        if edit.isEmpty { return hunk.lowerBound < edit.lowerBound && edit.lowerBound < hunk.upperBound }
        if hunk.isEmpty { return edit.lowerBound < hunk.lowerBound && hunk.lowerBound < edit.upperBound }
        return edit.overlaps(hunk)
    }

    static func isCharacterBoundary(_ offset: Int, in text: String) -> Bool {
        let index = text.utf8.index(text.utf8.startIndex, offsetBy: offset)
        return String.Index(index, within: text) != nil
    }
}

enum TextSearch {
    /// Start of every place `needle` occurs, overlapping ones included, byte
    /// for byte and on whole characters: `e` is not found inside `e` + accent.
    /// Linear time, whatever an AI sends.
    static func matches(of needle: [UInt8], in text: [UInt8]) -> [Int] {
        guard !needle.isEmpty, needle.count <= text.count else { return [] }
        var fallback = [Int](repeating: 0, count: needle.count)
        var k = 0
        for i in needle.indices.dropFirst() {
            while k > 0, needle[i] != needle[k] { k = fallback[k - 1] }
            if needle[i] == needle[k] { k += 1 }
            fallback[i] = k
        }
        let string = String(decoding: text, as: UTF8.self)
        var out: [Int] = []
        k = 0
        for i in text.indices {
            while k > 0, text[i] != needle[k] { k = fallback[k - 1] }
            if text[i] == needle[k] { k += 1 }
            guard k == needle.count else { continue }
            let start = i + 1 - needle.count
            if TextMerge.isCharacterBoundary(start, in: string), TextMerge.isCharacterBoundary(i + 1, in: string) {
                out.append(start)
            }
            k = fallback[k - 1]
        }
        return out
    }

    /// The passage most like `needle`: the stretch of the same length that
    /// shares the most letter pairs with it, widened to whole lines when they
    /// are short. Nil when nothing is much alike.
    static func nearest(to needle: String, in text: String, limit: Int = 600) -> String? {
        func pairs(_ s: String) -> [UInt64] {
            let scalars = s.unicodeScalars.map { (65...90).contains($0.value) ? $0.value + 32 : $0.value }
            return zip(scalars, scalars.dropFirst()).map { UInt64($0) << 32 | UInt64($1) }
        }
        let want = pairs(needle), have = pairs(text)
        guard !want.isEmpty, !have.isEmpty else { return nil }
        var left: [UInt64: Int] = [:]
        for pair in want { left[pair, default: 0] += 1 }
        let window = min(want.count, have.count)
        var shared = 0, best = 0, bestStart = 0
        for i in have.indices {
            if let n = left[have[i]] {
                if n > 0 { shared += 1 }
                left[have[i]] = n - 1
            }
            if i >= window, let n = left[have[i - window]] {
                if n >= 0 { shared -= 1 }
                left[have[i - window]] = n + 1
            }
            if i >= window - 1, shared > best {
                best = shared
                bestStart = i + 1 - window
            }
        }
        guard Double(best) >= 0.4 * Double(want.count) else { return nil }
        let scalars = text.unicodeScalars
        let start = scalars.index(scalars.startIndex, offsetBy: bestStart)
        let end = scalars.index(start, offsetBy: window + 1, limitedBy: scalars.endIndex) ?? scalars.endIndex
        let lines = text.lineRange(for: start..<end)
        let wide = text[lines].trimmingCharacters(in: .newlines)
        if wide.count <= limit { return wide }
        return String(text[text.rangeOfComposedCharacterSequences(for: start..<end)].prefix(limit))
    }
}
