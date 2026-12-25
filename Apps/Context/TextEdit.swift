import Foundation

/// The difference between two texts as replacements, counted in UTF-16 the
/// way NSTextView counts. In order, never overlapping.
struct TextEdit: Equatable {
    struct Change: Equatable {
        /// Where `old` starts in the text the edit is made to.
        var at: Int
        var old: [UInt16]
        var new: [UInt16]

        var end: Int { at + old.count }
        var growth: Int { new.count - old.count }
    }

    var changes: [Change] = []

    var isEmpty: Bool { changes.isEmpty }

    /// The edit that takes this one back, made to the text this one gives.
    var inverse: TextEdit {
        var shift = 0
        return TextEdit(changes: changes.map { change in
            defer { shift += change.growth }
            return Change(at: change.at + shift, old: change.new, new: change.old)
        })
    }

    func applied(to text: String) -> String {
        let units = Array(text.utf16)
        var out: [UInt16] = [], at = 0
        out.reserveCapacity(units.count + changes.reduce(0) { $0 + max(0, $1.growth) })
        for change in changes {
            out += units[at..<change.at]
            out += change.new
            at = change.end
        }
        out += units[at...]
        return String(decoding: out, as: UTF16.self)
    }

    /// This edit and one made to the text it gives, as one edit.
    func followed(by next: TextEdit) -> TextEdit {
        // Both told from the text between them.
        var back = inverse.changes[...], on = next.changes[...]
        var out: [Change] = [], shift = 0
        while let first = [back.first, on.first].compactMap({ $0 }).min(by: { $0.at < $1.at }) {
            let start = first.at
            var end = start, mine: [Change] = [], theirs: [Change] = []
            while true {
                if let change = back.first, change.at <= end { mine.append(back.removeFirst()) }
                else if let change = on.first, change.at <= end { theirs.append(on.removeFirst()) }
                else { break }
                end = max(end, mine.last?.end ?? 0, theirs.last?.end ?? 0)
            }
            var middle = [UInt16](repeating: 0, count: end - start)
            for change in mine + theirs { middle.replaceSubrange((change.at - start)..<(change.end - start), with: change.old) }
            func result(_ changes: [Change]) -> [UInt16] {
                changes.reversed().reduce(into: middle) { $0.replaceSubrange(($1.at - start)..<($1.end - start), with: $1.new) }
            }
            let old = result(mine), new = result(theirs)
            if old != new { out.append(Change(at: start + shift, old: old, new: new)) }
            shift += mine.reduce(0) { $0 + $1.growth }
        }
        return TextEdit(changes: out)
    }

    /// From the first change to the last as one replacement in `text`, which
    /// is the text after this edit.
    func whole(in text: NSString) -> (range: NSRange, replacement: String)? {
        guard let first = changes.first, let last = changes.last else { return nil }
        let growth = changes.reduce(0) { $0 + $1.growth }
        return (NSRange(location: first.at, length: last.end - first.at),
                text.substring(with: NSRange(location: first.at, length: last.end + growth - first.at)))
    }

    // MARK: - Difference

    /// A key at `caret` gives just the letter typed. With `wholeWords`, a word
    /// with one letter changed is a changed word, so two edits to the same
    /// word are seen to meet.
    static func between(_ old: String, _ new: String, wholeWords: Bool, caret: Int? = nil) -> TextEdit {
        if same(old, new) { return TextEdit() }
        let a = Array(old.utf16), b = Array(new.utf16)
        let shorter = min(a.count, b.count)
        var head = 0
        while head < min(shorter, caret ?? shorter), a[head] == b[head] { head += 1 }
        // Never cut a surrogate pair in two.
        while head > 0, isLowSurrogate(a, head) || isLowSurrogate(b, head) { head -= 1 }
        var tail = 0
        while tail < shorter - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        while tail > 0, isLowSurrogate(a, a.count - tail) { tail -= 1 }
        if wholeWords {
            while head > 0, isWord(a[head - 1]) { head -= 1 }
            while tail > 0, isWord(a[a.count - tail]) { tail -= 1 }
        }
        let whole = (old: head..<(a.count - tail), new: head..<(b.count - tail))
        let hunks = refine(whole, a, b, split: lines).flatMap { refine($0, a, b, split: words) }
        return TextEdit(changes: hunks.map { Change(at: $0.old.lowerBound, old: Array(a[$0.old]), new: Array(b[$0.new])) })
    }

    private typealias Hunk = (old: Range<Int>, new: Range<Int>)

    private static func refine(_ hunk: Hunk, _ a: [UInt16], _ b: [UInt16], split: ([UInt16], Range<Int>) -> [Range<Int>]) -> [Hunk] {
        if hunk.old.isEmpty || hunk.new.isEmpty { return hunk.old.isEmpty && hunk.new.isEmpty ? [] : [hunk] }
        let old = split(a, hunk.old), new = split(b, hunk.new)
        // Past this the search costs more than knowing the exact place is worth.
        guard old.count + new.count <= 2000 else { return [hunk] }
        let steps = new.map { b[$0] }.difference(from: old.map { a[$0] })
        var removed = Set<Int>(), inserted = Set<Int>()
        for step in steps {
            switch step {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var out: [Hunk] = []
        var i = 0, j = 0
        func start(_ pieces: [Range<Int>], _ index: Int, _ bounds: Range<Int>) -> Int {
            index < pieces.count ? pieces[index].lowerBound : bounds.upperBound
        }
        while i < old.count || j < new.count {
            let from = (i, j)
            while removed.contains(i) || inserted.contains(j) {
                if removed.contains(i) { i += 1 } else { j += 1 }
            }
            if from != (i, j) {
                out.append((start(old, from.0, hunk.old)..<start(old, i, hunk.old), start(new, from.1, hunk.new)..<start(new, j, hunk.new)))
            } else {
                i += 1
                j += 1
            }
        }
        return out
    }

    private static func lines(_ text: [UInt16], _ range: Range<Int>) -> [Range<Int>] {
        pieces(range) { $0 > range.lowerBound && text[$0 - 1] == newline }
    }

    private static func words(_ text: [UInt16], _ range: Range<Int>) -> [Range<Int>] {
        pieces(range) { $0 > range.lowerBound && !(isWord(text[$0 - 1]) && isWord(text[$0])) }
    }

    private static func pieces(_ range: Range<Int>, startsAt: (Int) -> Bool) -> [Range<Int>] {
        let starts = [range.lowerBound] + range.dropFirst().filter(startsAt)
        return zip(starts, starts.dropFirst() + [range.upperBound]).map { $0..<$1 }
    }

    private static let newline: UInt16 = 0x0A

    /// Letters, digits and anything outside ASCII, as `ByteDiff` has it.
    private static func isWord(_ unit: UInt16) -> Bool {
        unit >= 0x80 || (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit)
    }

    private static func isLowSurrogate(_ text: [UInt16], _ index: Int) -> Bool {
        index < text.count && UTF16.isTrailSurrogate(text[index])
    }

    // MARK: - Places

    /// Where a place in the old text is in the new one: beside the same words.
    /// Text inserted right there goes after it, except whole lines put in
    /// front of the line it starts.
    func place(of index: Int, lineStart: Bool) -> Int {
        var shift = 0
        for change in changes {
            if change.old.isEmpty, change.at == index {
                if lineStart, Self.isLines(change.new) { shift += change.growth }
            } else if change.end <= index {
                shift += change.growth
            } else if change.at < index {
                return change.at + shift + min(index - change.at, change.new.count)
            } else {
                break
            }
        }
        return index + shift
    }

    func place(of range: NSRange, in text: String) -> NSRange {
        let units = text as NSString
        func moved(_ index: Int) -> Int {
            place(of: index, lineStart: index == 0 || (index <= units.length && units.character(at: index - 1) == Self.newline))
        }
        let start = moved(range.location)
        return NSRange(location: start, length: range.length == 0 ? 0 : max(0, moved(NSMaxRange(range)) - start))
    }

    private static func isLines(_ text: [UInt16]) -> Bool { text.last == newline && text.first != newline }

    // MARK: - Two edits to one text

    /// Fits two edits made to the same text together. `weak` comes back as it
    /// must be made after `strong`, and `strong` as it must be made after
    /// `weak`; both ways round give the same text. Where they touch the same
    /// words `strong` has its way, and `clash` says so. The same change on
    /// both sides counts once.
    static func fit(weak: TextEdit, strong: TextEdit) -> (weak: TextEdit, strong: TextEdit, clash: Bool) {
        var w = weak.changes[...], s = strong.changes[...]
        var outWeak: [Change] = [], outStrong: [Change] = []
        var weakGrowth = 0, strongGrowth = 0, clash = false

        while let first = [w.first, s.first].compactMap({ $0 }).min(by: { ($0.at, $0.end) < ($1.at, $1.end) }) {
            var start = first.at, end = first.end
            var mine: [Change] = [], theirs: [Change] = []
            func meets(_ change: Change) -> Bool {
                if start == end { return change.at < start && start < change.end }
                if change.old.isEmpty { return start < change.at && change.at < end }
                return start < change.end && change.at < end
            }
            // Two insertions at one place: whole lines from the weak side go
            // above what the strong side has there.
            if let a = w.first, a.at == start, a.end == end,
               s.first.map({ ($0.at, $0.end) != (start, end) || !a.old.isEmpty || isLines(a.new) || same(a.new, $0.new) }) ?? true {
                mine.append(w.removeFirst())
                if let b = s.first, a.old.isEmpty, b.old.isEmpty, a.at == b.at, same(a.new, b.new) { theirs.append(s.removeFirst()) }
            } else {
                theirs.append(s.removeFirst())
            }
            while true {
                if let next = w.first, meets(next) { mine.append(w.removeFirst()) }
                else if let next = s.first, meets(next) { theirs.append(s.removeFirst()) }
                else { break }
                start = min(start, (mine + theirs).map(\.at).min() ?? start)
                end = max(end, (mine + theirs).map(\.end).max() ?? end)
            }

            if theirs.isEmpty {
                outWeak += mine.map { Change(at: $0.at + strongGrowth, old: $0.old, new: $0.new) }
            } else if mine.isEmpty {
                outStrong += theirs.map { Change(at: $0.at + weakGrowth, old: $0.old, new: $0.new) }
            } else {
                // Everything in the stretch is covered by one side or the other.
                var before = [UInt16](repeating: 0, count: end - start)
                for change in mine + theirs { before.replaceSubrange((change.at - start)..<(change.end - start), with: change.old) }
                func result(_ changes: [Change]) -> [UInt16] {
                    changes.reversed().reduce(into: before) { $0.replaceSubrange(($1.at - start)..<($1.end - start), with: $1.new) }
                }
                let withWeak = result(mine), withStrong = result(theirs)
                if withWeak != withStrong {
                    clash = true
                    outStrong.append(Change(at: start + weakGrowth, old: withWeak, new: withStrong))
                }
            }
            weakGrowth += mine.reduce(0) { $0 + $1.growth }
            strongGrowth += theirs.reduce(0) { $0 + $1.growth }
        }
        return (TextEdit(changes: outWeak), TextEdit(changes: outStrong), clash)
    }

    private static func same(_ a: [UInt16], _ b: [UInt16]) -> Bool { a == b }

    /// Byte for byte, because Swift calls both spellings of é equal. Two
    /// copies of one text share their storage, so this is quick on each key.
    static func same(_ a: String, _ b: String) -> Bool {
        let quick = a.utf8.withContiguousStorageIfAvailable { x in
            b.utf8.withContiguousStorageIfAvailable { y in
                x.count == y.count && (x.baseAddress == y.baseAddress || x.elementsEqual(y))
            }
        }
        return (quick ?? nil) ?? a.utf8.elementsEqual(b.utf8)
    }
}
