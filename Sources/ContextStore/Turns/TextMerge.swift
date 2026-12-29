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
    /// The text with the edits made, and the edits that reverse them. One that
    /// begins inside the one before it is not made, and has none.
    static func apply(_ edits: [ByteEdit], to text: [UInt8]) -> (text: [UInt8], inverse: [ByteEdit]) {
        var out: [UInt8] = []
        var inverse: [ByteEdit] = []
        var position = 0
        for edit in edits where edit.range.lowerBound >= position {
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
    /// no clash, and it covers what it would have put there. Edits that clash
    /// with the same hand edit come back as one, unless `joined` is false.
    ///
    /// One that only adds lines below a line stays below it when the person
    /// goes on writing that line: it is widened to the end of the line, with
    /// their words in it. Where it then meets another edit, because two lines
    /// were joined, nobody knows which goes first, and it clashes.
    static func rebase(_ edits: [ByteEdit], from old: [UInt8], to new: [UInt8], joined: Bool = true) -> [ByteEdit] {
        guard old != new else { return edits }
        let texts = Texts(old: old, new: new)
        var clashing: Set<Int> = []
        while true {
            let (out, below) = rebase(edits, texts, clashing: clashing, joined: joined)
            let met = below.filter { edit, place in
                let mine = out[place].range
                return out.indices.contains { i in
                    let other = out[i].range
                    if i < place { return other.upperBound > mine.lowerBound }
                    return i > place && (other.lowerBound < mine.upperBound || other.isEmpty && other.lowerBound == mine.upperBound)
                }
            }
            if met.isEmpty { return out }
            clashing.formUnion(met.map(\.edit))
        }
    }

    private struct Texts {
        var old: [UInt8], new: [UInt8], hunks: [ByteDiff.Hunk], oldText: String, newText: String

        init(old: [UInt8], new: [UInt8]) {
            (self.old, self.new) = (old, new)
            hunks = ByteDiff.hunks(from: old, to: new)
            (oldText, newText) = (String(decoding: old, as: UTF8.self), String(decoding: new, as: UTF8.self))
        }
    }

    /// `below` are the edits that were widened to the end of a line that goes
    /// on, and their places in `out`. Those in `clashing` are not.
    private static func rebase(
        _ edits: [ByteEdit], _ texts: Texts, clashing: Set<Int>, joined: Bool
    ) -> (out: [ByteEdit], below: [(edit: Int, place: Int)]) {
        let old = texts.old, new = texts.new, hunks = texts.hunks
        var out: [ByteEdit] = [], below: [(edit: Int, place: Int)] = []
        /// The group of edits that met the same hand edit, always the last
        /// `made` of `out`.
        var group: (hunks: ClosedRange<Int>, old: Range<Int>, edits: [ByteEdit], made: Int)?

        for (i, edit) in edits.enumerated() {
            if !clashing.contains(i), let widened = goingOn(edit, texts) {
                group = nil
                below.append((i, out.count))
                out.append(widened)
                continue
            }
            let hit = hunks.indices.filter { touches(edit.range, hunks[$0].old) }
            guard let first = hit.first, let last = hit.last else {
                group = nil
                var moved = edit
                moved.range = shifted(edit.range, hunks)
                // An accent typed right after the words belongs to them.
                moved.conflicts = clashing.contains(i) || [\Range<Int>.lowerBound, \.upperBound].contains {
                    isCharacterBoundary(edit.range[keyPath: $0], in: texts.oldText)
                        && !isCharacterBoundary(moved.range[keyPath: $0], in: texts.newText)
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
                out.removeLast(open.made)
            }
            let start = hunks[span.lowerBound], end = hunks[span.upperBound]
            let local = members.map { member in
                var local = member
                local.range = (member.range.lowerBound - region.lowerBound)..<(member.range.upperBound - region.lowerBound)
                return local
            }
            let theirs = (start.new.lowerBound - (start.old.lowerBound - region.lowerBound))
                ..< (end.new.upperBound + (region.upperBound - end.old.upperBound))
            let ours = apply(local, to: Array(old[region]))
            if new[theirs].elementsEqual(ours.text) {
                for (member, place) in zip(members, ours.inverse) {
                    var made = member
                    made.range = (theirs.lowerBound + place.range.lowerBound)..<(theirs.lowerBound + place.range.upperBound)
                    out.append(made)
                }
                group = (span, region, members, members.count)
            } else {
                out.append(ByteEdit(range: theirs, replacement: ours.text, changes: members.flatMap(\.changes), conflicts: true))
                group = (span, region, members, 1)
            }
        }
        return (out, below)
    }

    private static func shifted(_ range: Range<Int>, _ hunks: [ByteDiff.Hunk]) -> Range<Int> {
        let shift = hunks.last { $0.old.upperBound <= range.lowerBound }.map { $0.new.upperBound - $0.old.upperBound } ?? 0
        return (range.lowerBound + shift)..<(range.upperBound + shift)
    }

    /// An edit that only adds lines below a line, whose words stand there still
    /// and go on: up to the end of that line. Nil for every other edit.
    private static func goingOn(_ edit: ByteEdit, _ texts: Texts) -> ByteEdit? {
        let old = texts.old, new = texts.new
        guard let added = linesBelow(edit, in: old) else { return nil }
        var moved = edit
        let hit = texts.hunks.filter { touches(edit.range, $0.old) }
        if let hunk = hit.first {
            // A last word with something right behind it is another word to
            // `ByteDiff`: "Tom…", or any two in Japanese.
            guard hit.count == 1, edit.range.upperBound <= hunk.old.upperBound,
                  new[hunk.new].starts(with: old[hunk.old.lowerBound..<edit.range.upperBound]) else { return nil }
            let shift = hunk.new.lowerBound - hunk.old.lowerBound
            moved.range = (edit.range.lowerBound + shift)..<(edit.range.upperBound + shift)
        } else {
            moved.range = shifted(edit.range, texts.hunks)
        }
        var end = new[moved.range.upperBound...].firstIndex(of: 0x0A) ?? new.count
        if end > moved.range.upperBound, new[end - 1] == 0x0D { end -= 1 }
        guard end > moved.range.upperBound || !hit.isEmpty, isCharacterBoundary(moved.range.lowerBound, in: texts.newText),
              goesOn(String(decoding: new[moved.range], as: UTF8.self), in: String(decoding: new[moved.range.lowerBound..<end], as: UTF8.self)) else { return nil }
        moved.range = moved.range.lowerBound..<end
        moved.replacement = Array(new[moved.range] + added)
        return moved
    }

    /// Whether a line that began as `words` still says them, whatever stands
    /// behind them now. A digit right behind a digit makes another number:
    /// "8" is not "80".
    static func goesOn(_ words: String, in line: String) -> Bool {
        guard line.utf8.starts(with: words.utf8), isCharacterBoundary(words.utf8.count, in: line) else { return false }
        guard let last = words.last, last.isNumber else { return true }
        return line.dropFirst(words.count).first?.isNumber != true
    }

    /// An edit that adds lines below a whole line, put where that line is now
    /// when it was only moved: it stands in both texts once, as it was.
    static func atMovedLine(_ edit: ByteEdit, from old: [UInt8], to new: [UInt8]) -> ByteEdit? {
        guard linesBelow(edit, in: old) != nil else { return nil }
        let start = old[..<edit.range.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        guard old[start..<edit.range.lowerBound].allSatisfy({ $0 == 0x20 || $0 == 0x09 }) else { return nil }
        let line = old[start..<edit.range.upperBound]
        func places(_ text: [UInt8]) -> [Int] {
            text.split(separator: 0x0A, omittingEmptySubsequences: false).filter { ($0.last == 0x0D ? $0.dropLast() : $0).elementsEqual(line) }.map(\.startIndex)
        }
        let there = places(new)
        guard there.count == 1, places(old).count == 1 else { return nil }
        var moved = edit
        let from = there[0] + edit.range.lowerBound - start
        moved.range = from..<(from + edit.range.count)
        return moved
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
