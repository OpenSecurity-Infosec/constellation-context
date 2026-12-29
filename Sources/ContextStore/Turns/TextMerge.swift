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
    /// The person made the very same edit already. Its place in the old text.
    var made: Range<Int>?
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
    /// no clash, and it covers what it would have put there. Unless the words it
    /// takes out were only moved: then it clashes where they are now. Edits that clash
    /// with the same hand edit come back as one, unless `joined` is false.
    ///
    /// One that only adds lines below a line stays below it when the person
    /// writes on in that line, in front of its words or behind them (`places`):
    /// it is widened to the end of the line, with their words in it. Where it
    /// then meets another edit, because two lines were joined, nobody knows
    /// which goes first, and it clashes.
    static func rebase(_ edits: [ByteEdit], from old: [UInt8], to new: [UInt8], joined: Bool = true) -> [ByteEdit] {
        guard old != new else { return edits }
        let texts = Texts(old: old, new: new)
        var clashing: Set<Int> = []
        while true {
            let (out, below) = rebase(edits, texts, clashing: clashing, joined: joined)
            let met = below.filter { _, place, _ in
                let mine = out[place].range
                return out.indices.contains { i in
                    let other = out[i].range
                    if i < place { return other.upperBound > mine.lowerBound }
                    return i > place && (other.lowerBound < mine.upperBound || other.isEmpty && other.lowerBound == mine.upperBound)
                }
            }
            if met.isEmpty { return movedAway(out, texts) }
            // One that was only guessed to be there gives way first.
            let guessed = met.filter { !$0.isSure }
            clashing.formUnion((guessed.isEmpty ? met : guessed).map(\.edit))
        }
    }

    private final class Texts {
        let old: [UInt8], new: [UInt8], hunks: [ByteDiff.Hunk], oldText: String, newText: String
        /// Whole lines that differ. Only asked for when a line was written on in.
        lazy var lines = ByteDiff.hunks(from: old, to: new, by: .lines)

        init(old: [UInt8], new: [UInt8]) {
            (self.old, self.new) = (old, new)
            hunks = ByteDiff.hunks(from: old, to: new)
            (oldText, newText) = (String(decoding: old, as: UTF8.self), String(decoding: new, as: UTF8.self))
        }
    }

    /// `below` are the edits that only add lines below one line that was written
    /// in, which are on that line alone, and their places in `out`. Those in `clashing` are not.
    private static func rebase(
        _ edits: [ByteEdit], _ texts: Texts, clashing: Set<Int>, joined: Bool
    ) -> (out: [ByteEdit], below: [(edit: Int, place: Int, isSure: Bool)]) {
        let old = texts.old, new = texts.new, hunks = texts.hunks
        var out: [ByteEdit] = [], below: [(edit: Int, place: Int, isSure: Bool)] = []
        /// The group of edits that met the same hand edit, always the last
        /// `made` of `out`.
        var group: (hunks: ClosedRange<Int>, old: Range<Int>, edits: [ByteEdit], made: Int)?

        for (i, edit) in edits.enumerated() {
            if !clashing.contains(i), let (there, isSure) = goingOn(edit, texts) ?? broken(edit, texts).map({ ($0, true) }) {
                group = nil
                below.append((i, out.count, isSure))
                out.append(there)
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
                    made.made = member.range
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

    /// Words an edit takes out may be gone from their place and stand in
    /// another: the person moved their line, or made two lines one. To call that
    /// done would be a lie. It has to be plain, so the words are there once in
    /// both texts, and then the person is asked about them there.
    private static func movedAway(_ edits: [ByteEdit], _ texts: Texts) -> [ByteEdit] {
        guard edits.contains(where: { $0.made != nil }) else { return edits }
        func isBlank(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }
        let old = texts.old, new = texts.new
        var out = edits
        for i in edits.indices {
            guard let was = edits[i].made else { continue }
            let before = old[was], after = edits[i].replacement
            let head = zip(before, after).prefix { $0 == $1 }.count, tail = zip(before.dropFirst(head).reversed(), after.dropFirst(head).reversed()).prefix { $0 == $1 }.count
            // Only one that puts nothing there.
            guard head + tail == after.count else { continue }
            var words = before.dropFirst(head).dropLast(tail).drop(while: isBlank)
            while let last = words.last, isBlank(last) { words.removeLast() }
            guard !words.isEmpty, TextSearch.matches(of: Array(words), in: old).count == 1 else { continue }
            let there = TextSearch.matches(of: Array(words), in: new)
            guard there.count == 1 else { continue }
            var range = there[0]..<(there[0] + words.count)
            // A line of its own goes with its line break.
            let start = lineStart(range.lowerBound, in: new), end = new[range.upperBound...].firstIndex(of: 0x0A).map { $0 + 1 } ?? new.count
            if new[start..<range.lowerBound].allSatisfy(isBlank), new[range.upperBound..<end].allSatisfy(isBlank) { range = start..<end }
            // And no other edit is in the way.
            guard !out.indices.contains(where: { $0 != i && (out[$0].range.isEmpty ? range.contains(out[$0].range.lowerBound) || out[$0].range.lowerBound == range.upperBound : out[$0].range.overlaps(range)) }) else { continue }
            out[i] = ByteEdit(range: range, replacement: [], changes: edits[i].changes, conflicts: true)
        }
        return out == edits ? edits : out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func shifted(_ range: Range<Int>, _ hunks: [ByteDiff.Hunk]) -> Range<Int> {
        let shift = hunks.last { $0.old.upperBound <= range.lowerBound }.map { $0.new.upperBound - $0.old.upperBound } ?? 0
        return (range.lowerBound + shift)..<(range.upperBound + shift)
    }

    /// An edit that only adds lines below a line, whose words stand there still
    /// though the line has more now: from those words to the end of the line.
    /// Nil for every other edit, and when the line is as it was.
    private static func goingOn(_ edit: ByteEdit, _ texts: Texts) -> (ByteEdit, isSure: Bool)? {
        let old = texts.old, new = texts.new
        guard let added = linesBelow(edit, in: old) else { return nil }
        var moved = edit, isSure = true
        let isHit = texts.hunks.contains { touches(edit.range, $0.old) }, shift = shifted(edit.range, texts.hunks)
        // A short word may be found again in a line that never said it.
        if isHit || isElsewhere(shift, than: edit.range, texts) {
            // A word with something right beside it is another word to
            // `ByteDiff`: "Tom…", or any two in Japanese.
            guard let there = stillThere(edit.range, texts) else { return nil }
            moved.range = there.start..<(there.start + edit.range.count)
            isSure = there.isSure
        } else {
            moved.range = shift
        }
        var end = new[moved.range.upperBound...].firstIndex(of: 0x0A) ?? new.count
        if end > moved.range.upperBound, new[end - 1] == 0x0D { end -= 1 }
        guard moved.range != shift || isHit || end > moved.range.upperBound else { return nil }
        if moved.range == shift, !isHit {
            let start = lineStart(moved.range.lowerBound, in: new)
            guard places(of: Array(old[edit.range]), in: Array(new[start..<end])).contains(moved.range.lowerBound - start) else { return nil }
        }
        moved.range = moved.range.lowerBound..<end
        moved.replacement = Array(new[moved.range] + added)
        return (moved, isSure)
    }

    /// The lines that differ, with the one that `words` are in among them, and
    /// those that took their place.
    private static func changedLines(around words: Range<Int>, _ texts: Texts) -> (old: [Range<Int>], new: [Range<Int>])? {
        let old = texts.old, new = texts.new
        let first = lineStart(words.lowerBound, in: old), last = old[words.upperBound...].firstIndex(of: 0x0A).map { $0 + 1 } ?? old.count
        let changed = texts.lines.filter { $0.old.lowerBound < last && $0.old.upperBound > first }
        guard let from = changed.first, let to = changed.last else { return nil }
        let start = from.new.lowerBound - max(0, from.old.lowerBound - first), end = to.new.upperBound + max(0, last - to.old.upperBound)
        guard start < end else { return nil }
        func lines(_ range: Range<Int>, _ text: [UInt8]) -> [Range<Int>] {
            text[range].split(separator: 0x0A, omittingEmptySubsequences: false).map { $0.startIndex..<($0.last == 0x0D ? $0.endIndex - 1 : $0.endIndex) }
        }
        return (lines(min(first, from.old.lowerBound)..<max(last, to.old.upperBound), old), lines(start..<end, new))
    }

    /// With as many lines as before, whether `place` is in another one than the
    /// line of `words`.
    private static func isElsewhere(_ place: Range<Int>, than words: Range<Int>, _ texts: Texts) -> Bool {
        let start = lineStart(place.lowerBound, in: texts.new), end = texts.new[place.upperBound...].firstIndex(of: 0x0A) ?? texts.new.count
        // As it was, and most lines are.
        if place.count == end - start || words.count > 4 { return false }
        guard let (was, now) = changedLines(around: words, texts), was.count == now.count, let there = zip(was, now).first(where: { $0.0.contains(words.lowerBound) })?.1 else { return false }
        return !(there.lowerBound...there.upperBound).contains(place.lowerBound)
    }

    /// Where the words of a line that was written in stand now, among the lines
    /// that took its place. The words of another line of the old text are not
    /// them, however much alike.
    private static func stillThere(_ words: Range<Int>, _ texts: Texts) -> (start: Int, isSure: Bool)? {
        let old = texts.old, new = texts.new
        guard let (was, now) = changedLines(around: words, texts), let start = now.first?.lowerBound, let end = now.last?.upperBound else { return nil }
        // Where the first of them would be if only something came behind.
        let near = texts.hunks.last { $0.old.lowerBound <= words.lowerBound }.map { hunk in
            words.lowerBound < hunk.old.upperBound ? hunk.new.lowerBound : words.lowerBound + hunk.new.upperBound - hunk.old.upperBound
        } ?? words.lowerBound
        // With as many lines as before, each of them should be where it was: "8" in
        // front of the words of the next line is not the line that said "8".
        var taken: [Range<Int>] = []
        if was.count == now.count {
            for (line, there) in zip(was, now) {
                let isOwn = line.contains(words.lowerBound), own = isOwn ? old[words] : old[line].drop { $0 == 0x20 || $0 == 0x09 }
                let found = places(of: Array(own), in: Array(new[there])).map { $0 + there.lowerBound }
                if isOwn, let place = found.min(by: { abs($0 - near) < abs($1 - near) }) { return (place, true) }
                if !isOwn, !found.isEmpty { taken.append(there) }
            }
        }
        return places(of: Array(old[words]), in: Array(new[start..<end])).map { $0 + start }.filter { place in
            guard !taken.contains(where: { $0.contains(place) }), was.count != now.count || words.count > 4 else { return false }
            // The change before it, and so the place these words had.
            let end = place + words.count, before = texts.hunks.last { $0.new.lowerBound < end }
            // Nothing says where it is from.
            if let before, before.new.upperBound > place || before.new.isEmpty && before.new.lowerBound > place { return true }
            let was = place + (before.map { $0.old.upperBound - $0.new.upperBound } ?? 0)
            return was < words.upperBound && was + words.count > words.lowerBound
        }.min { abs($0 - near) < abs($1 - near) }.map { ($0, false) }
    }

    /// The clash of an edit that only adds lines below a line whose words were
    /// written over: that line against its old words, and no line beside it that
    /// was written in as well. Nil when nobody can tell which line it is now.
    private static func broken(_ edit: ByteEdit, _ texts: Texts) -> ByteEdit? {
        guard linesBelow(edit, in: texts.old) != nil, texts.hunks.contains(where: { touches(edit.range, $0.old) }) || isElsewhere(shifted(edit.range, texts.hunks), than: edit.range, texts),
              let (was, now) = changedLines(around: edit.range, texts), was.count == now.count,
              let (line, there) = zip(was, now).first(where: { $0.0.contains(edit.range.lowerBound) }) else { return nil }
        return ByteEdit(range: there, replacement: Array(texts.old[line.lowerBound..<edit.range.lowerBound] + edit.replacement), changes: edit.changes, conflicts: true)
    }

    private static func lineStart(_ offset: Int, in text: [UInt8]) -> Int { text[..<offset].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0 }

    /// Where a line still says `words`, in bytes: the one rule for whether it is
    /// the line that something was added below. It is as long as its own words
    /// stand there in one piece, whatever is in front of them and behind them.
    /// Only a digit right beside a digit makes another line: "8" is not "80".
    static func places(of words: String, in line: String) -> [Int] { places(of: Array(words.utf8), in: Array(line.utf8)) }

    private static func places(of words: [UInt8], in line: [UInt8]) -> [Int] {
        let found = TextSearch.matches(of: words, in: line)
        guard !found.isEmpty else { return [] }
        let own = String(decoding: words, as: UTF8.self), text = String(decoding: line, as: UTF8.self)
        return found.filter { start in
            let from = text.utf8.index(text.startIndex, offsetBy: start), to = text.utf8.index(from, offsetBy: words.count)
            if own.first?.isNumber == true, from > text.startIndex, text[text.index(before: from)].isNumber { return false }
            return !(own.last?.isNumber == true && to < text.endIndex && text[to].isNumber)
        }
    }

    /// An edit that adds lines below a whole line, put where that line is now
    /// when it was moved, and widened like one in `goingOn` when it was written
    /// on in since. Both texts have one line only that says its words (`places`).
    /// Something may stand in front of them there: they were kept once, taken
    /// back, and moved again.
    ///
    /// A few letters may be in a line that never was this one: "web app" in "the
    /// web app". Those have to begin the line (`isFirst`), as no part of a longer
    /// word (`isInWord`), and no other line of the person's may have become it
    /// (`mayBeAnother`).
    static func atMovedLine(_ edit: ByteEdit, from old: [UInt8], to new: [UInt8]) -> ByteEdit? {
        guard let added = linesBelow(edit, in: old) else { return nil }
        let start = lineStart(edit.range.lowerBound, in: old), words = Array(old[edit.range])
        let line = old[start..<edit.range.upperBound]
        /// From the words to the end of the line, for each line that says them.
        func saying(_ text: [UInt8]) -> [Range<Int>] {
            var out: [Range<Int>] = [], last = -1
            for place in TextSearch.matches(of: words, in: text) {
                let start = lineStart(place, in: text)
                var end = text[place...].firstIndex(of: 0x0A) ?? text.count
                if end > place + words.count, text[end - 1] == 0x0D { end -= 1 }
                guard start != last, places(of: words, in: Array(text[start..<end])).contains(place - start) else { continue }
                last = start
                out.append(place..<end)
            }
            return out
        }
        var moved = edit
        let there = places(ofLine: line, in: new)
        if there.count == 1, places(ofLine: line, in: old).count == 1 {
            let from = there[0] + edit.range.lowerBound - start
            moved.range = from..<(from + edit.range.count)
            return moved
        }
        guard there.isEmpty else { return nil }
        var was = saying(old), now = saying(new)
        let isShort = !isLong(words)
        if isShort {
            was.removeAll { !isFirst($0, in: old) }
            now.removeAll { !isFirst($0, in: new) }
            // "web apps" may be it as well, when it is new.
            guard now.count <= was.count else { return nil }
            was.removeAll { isInWord(words, $0, in: old) }
            now.removeAll { isInWord(words, $0, in: new) }
        }
        guard was.count == 1, now.count == 1 else { return nil }
        if isShort, was[0].lowerBound != edit.range.lowerBound || mayBeAnother(lineStart(now[0].lowerBound, in: new)..<now[0].upperBound, than: line, old, new) { return nil }
        moved.range = now[0]
        moved.replacement = Array(new[now[0]] + added)
        return moved
    }

    private static func places(ofLine line: ArraySlice<UInt8>, in text: [UInt8]) -> [Int] {
        text.split(separator: 0x0A, omittingEmptySubsequences: false).filter { ($0.last == 0x0D ? $0.dropLast() : $0).elementsEqual(line) }.map(\.startIndex)
    }

    /// Whether an edit that adds lines below a line was put (`there`) below another
    /// line of the old text, which has its words too and is there as it was: "Tom"
    /// was moved or changed, and "ask Tom" is what it is below now.
    static func isBelowAnother(_ edit: ByteEdit, at there: ByteEdit, from old: [UInt8], to new: [UInt8]) -> Bool {
        guard linesBelow(edit, in: old) != nil else { return false }
        let line = new[lineStart(there.range.lowerBound, in: new)..<there.range.upperBound]
        guard !line.elementsEqual(old[lineStart(edit.range.lowerBound, in: old)..<edit.range.upperBound]) else { return false }
        let was = places(ofLine: line, in: old).count
        return was > 0 && places(ofLine: line, in: new).count <= was
    }

    /// Enough words, or letters, that no other line says them by chance.
    private static func isLong(_ words: [UInt8]) -> Bool {
        let text = String(decoding: words, as: UTF8.self)
        return text.count > 9 || text.split(whereSeparator: \.isWhitespace).count > 2
    }

    /// Whether nothing but a mark stands in front of what goes from here to the
    /// end of a line.
    private static func isFirst(_ place: Range<Int>, in text: [UInt8]) -> Bool {
        let start = lineStart(place.lowerBound, in: text)
        return markLength(text[start..<place.upperBound]) >= place.lowerBound - start
    }

    /// Whether a longer word begins with the last of the `words` that stand there:
    /// "web apps" isn't "web app".
    private static func isInWord(_ words: [UInt8], _ place: Range<Int>, in text: [UInt8]) -> Bool {
        let own = String(decoding: words, as: UTF8.self)
        func isOfWord(_ sign: Character) -> Bool { sign.isLetter || sign.isNumber }
        guard let last = own.last, isOfWord(last), let next = String(decoding: text[(place.lowerBound + words.count)..<place.upperBound].prefix(64), as: UTF8.self).first, isOfWord(next) else { return false }
        // Japanese and Chinese have no space between two words. A run of
        // katakana is one word, and one or two signs may be a part of one.
        func isIn(_ ranges: [ClosedRange<UInt32>], _ sign: Character) -> Bool { sign.unicodeScalars.first.map { one in ranges.contains { $0.contains(one.value) } } ?? false }
        let katakana: [ClosedRange<UInt32>] = [0x30A0...0x30FF], all = [0x3040...0x309F, 0x3400...0x9FFF] + katakana
        return !isIn(all, last) || !isIn(all, next) || last.isNumber || isIn(katakana, last) && isIn(katakana, next) || own.count(where: isOfWord) < 3
    }

    /// How much of a line is spaces and the mark of a list, a task, a heading or
    /// a quote. Also one that is only half typed: "- [".
    private static func markLength(_ line: ArraySlice<UInt8>) -> Int {
        func skipSpaces(_ rest: ArraySlice<UInt8>) -> ArraySlice<UInt8> { rest.drop { $0 == 0x20 || $0 == 0x09 } }
        var rest = skipSpaces(line)
        let digits = rest.prefix { (0x30...0x39).contains($0) }.count
        if digits > 0 {
            let behind = rest.dropFirst(digits)
            guard behind.first == 0x2E || behind.first == 0x29, let space = behind.dropFirst().first, space == 0x20 || space == 0x09 else { return line.count - rest.count }
            rest = behind.dropFirst()
        } else if let sign = rest.first, "-*+>#".utf8.contains(sign) {
            rest = rest.drop { $0 == sign }
        } else if rest.starts(with: "•".utf8) {
            rest = rest.dropFirst(3)
        }
        rest = skipSpaces(rest)
        if rest.first == 0x5B {
            rest = rest.dropFirst()
            if let sign = rest.first, " xX".utf8.contains(sign) && (sign == 0x20 || rest.dropFirst().first == 0x5D) { rest = rest.dropFirst() }
            if rest.first == 0x5D { rest = skipSpaces(rest.dropFirst()) }
        }
        return line.count - rest.count
    }

    /// Whether the line at `there` may be one that stood elsewhere and was
    /// written over, and not the short one that was `own`: "web" became "web
    /// app, later" when "web app" was deleted. For every other line that is gone,
    /// what is most like it now has to be another line than this. One with the
    /// same words in it has to be found again.
    private static func mayBeAnother(_ there: Range<Int>, than own: ArraySlice<UInt8>, _ old: [UInt8], _ new: [UInt8]) -> Bool {
        func lines(_ text: [UInt8], without start: Int) -> [ArraySlice<UInt8>] {
            text.split(separator: 0x0A).filter { $0.startIndex != start }.map { line in
                let line = line.last == 0x0D ? line.dropLast() : line
                return line.dropFirst(markLength(line))
            }.filter { !$0.isEmpty }
        }
        /// The lines of the one that the other hasn't.
        func only(_ some: [ArraySlice<UInt8>], not others: [ArraySlice<UInt8>]) -> [ArraySlice<UInt8>] {
            var left = Dictionary(grouping: others) { $0 }.mapValues(\.count)
            return some.filter { line in
                guard let count = left[line], count > 0 else { return true }
                left[line] = count - 1
                return false
            }
        }
        let was = lines(old, without: own.startIndex), now = lines(new, without: there.lowerBound)
        let gone = only(was, not: now)
        guard !gone.isEmpty else { return false }
        // So much is new that nobody can tell.
        guard gone.count <= 20 else { return true }
        let line = String(decoding: new[there], as: UTF8.self), words = Array(own.dropFirst(markLength(own)))
        let text = ([line] + only(now, not: was).map { String(decoding: $0, as: UTF8.self) }).joined(separator: "\n")
        return gone.contains { one in
            guard let like = TextSearch.nearest(to: String(decoding: one, as: UTF8.self), in: text) else { return !places(of: words, in: Array(one)).isEmpty }
            return like.hasPrefix(line) || line.contains(like)
        }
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
