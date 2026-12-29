import Foundation

/// A note's text as the changes to it are placed in it. The page has LF and no
/// mark at the start, the file may have CRLF: both are read here with the same
/// line ends, so that the page and Keep place the changes alike. Lines the same
/// turn added and the person kept are left out: they are nobody's line, and
/// "Tom does." isn't the line that said "Tom", also when "it" is typed in it.
struct ComparedText {
    /// What a change adds, line by line, without line ends.
    typealias Lines = [ArraySlice<UInt8>]

    private(set) var bytes: [UInt8]
    /// Where each byte begins and ends in the note. Nil when it is all the same.
    private var origin: (starts: [Int], ends: [Int])?
    /// Where lines were left out.
    private var gaps: [Int] = []
    private let note: [UInt8]
    /// For each line end of the note whether it is CRLF. Empty when none is.
    private let ends: [Bool]

    /// With the line ends of `base`, or LF. `old` is the text the note is compared
    /// with: a line it has too is as it was.
    init(_ note: [UInt8], like base: [UInt8] = [], without added: [Lines], since old: [UInt8]? = nil) {
        (self.note, bytes) = (note, note)
        ends = note.contains(0x0D) ? LineEndings.split(note).returns : []
        matchEnds(of: base)
        leaveOut(added, old)
    }

    // MARK: - From the note and back

    /// Where words of the note that stand in none of the lines left out are here.
    func range(_ range: Range<Int>) -> Range<Int> {
        guard let origin else { return range }
        func place(_ offset: Int) -> Int {
            var first = 0, end = origin.starts.count
            while first < end {
                let middle = (first + end) / 2
                if origin.starts[middle] < offset { first = middle + 1 } else { end = middle }
            }
            return first
        }
        return place(range.lowerBound)..<place(range.upperBound)
    }

    /// The same edit in the note, with the note's own line ends. One that would
    /// go over lines that were left out clashes. `adds` is what it adds below a
    /// line.
    func inNote(_ edit: ByteEdit, adds: ArraySlice<UInt8>?) -> ByteEdit {
        guard origin != nil || adds != nil else { return edit }
        var out = edit
        if let origin {
            let range = edit.range
            func end(_ offset: Int) -> Int { offset > 0 ? origin.ends[offset - 1] : origin.starts.first ?? note.count }
            let last = end(range.upperBound), first = range.isEmpty ? last : origin.starts[range.lowerBound]
            out.range = first..<max(first, last)
            if gaps.contains(where: { range.lowerBound < $0 && $0 < range.upperBound }) { out.conflicts = true }
        }
        if !out.conflicts, edit.made != nil {
            out.replacement = Array(note[out.range])
        } else if !out.conflicts, let adds {
            out.replacement = note[out.range] + withEnds(Array(adds))
        } else {
            out.replacement = withEnds(edit.replacement)
        }
        return out
    }

    private func withEnds(_ words: [UInt8]) -> [UInt8] {
        // A note of one line says nothing about its line ends.
        guard words.contains(0x0A), words.contains(0x0D) || !ends.isEmpty, note.contains(0x0A) else { return words }
        let plain = LineEndings.split(words).plain
        guard ends.contains(true) else { return plain }
        if !ends.contains(false) { return plain.flatMap { $0 == 0x0A ? [0x0D, 0x0A] : [$0] } }
        return Array(LineEndings.restored(String(decoding: plain, as: UTF8.self), like: String(decoding: note, as: UTF8.self)).utf8)
    }

    // MARK: - Line ends

    private static let mark: [UInt8] = [0xEF, 0xBB, 0xBF]

    private mutating func matchEnds(of base: [UInt8]) {
        let isMarked = note.starts(with: Self.mark), wantsMark = base.starts(with: Self.mark)
        guard isMarked != wantsMark || note.contains(0x0D) || base.contains(0x0D) else { return }
        let skipped = isMarked ? Self.mark.count : 0
        let (plain, own) = LineEndings.split(Array(note.dropFirst(skipped))), theirs = LineEndings.split(base).returns
        let wanted = theirs.contains(true) && theirs.contains(false)
            ? LineEndings.split(Array(LineEndings.restored(String(decoding: plain, as: UTF8.self), like: String(decoding: base, as: UTF8.self)).utf8)).returns
            : Array(repeating: theirs.first ?? false, count: own.count)
        guard own != wanted || isMarked != wantsMark else { return }
        var out: [UInt8] = [], starts: [Int] = [], ends: [Int] = []
        func add(_ byte: UInt8, _ from: Int, _ to: Int) { out.append(byte); starts.append(from); ends.append(to) }
        if wantsMark { for (i, byte) in Self.mark.enumerated() { isMarked ? add(byte, i, i + 1) : add(byte, 0, 0) } }
        var at = skipped, line = 0
        for byte in plain {
            guard byte == 0x0A else { add(byte, at, at + 1); at += 1; continue }
            let had = own[line], wants = wanted[line]
            line += 1
            switch (had, wants) {
            case (true, true): add(0x0D, at, at + 1); add(byte, at + 1, at + 2)
            case (false, true): add(0x0D, at, at); add(byte, at, at + 1)
            case (true, false): add(byte, at, at + 2)
            case (false, false): add(byte, at, at + 1)
            }
            at += had ? 2 : 1
        }
        (bytes, origin) = (out, (starts, ends))
    }

    // MARK: - Lines the turn added

    /// Each place where whole lines of `text` are those of one of `added`, from
    /// the end of the line above them to their own end.
    static func places(of added: [Lines], in text: [UInt8]) -> [(range: Range<Int>, added: Int)] {
        let known = Dictionary(grouping: added.indices.filter { !added[$0].isEmpty }) { added[$0][0] }
        guard !known.isEmpty else { return [] }
        let lines = lines(of: text[...])
        var out: [(range: Range<Int>, added: Int)] = [], i = 1
        while i < lines.count {
            // The longest, when one goes on where another ends.
            let found = known[lines[i], default: []].filter { lines[i...].starts(with: added[$0]) }.max { added[$0].count < added[$1].count }
            guard let found else { i += 1; continue }
            let count = added[found].count
            out.append((lines[i - 1].endIndex..<lines[i + count - 1].endIndex, found))
            i += count
        }
        return out
    }

    /// Without the CR of a line end.
    static func lines(of text: ArraySlice<UInt8>) -> Lines {
        text.split(separator: 0x0A, omittingEmptySubsequences: false).map { $0.last == 0x0D ? $0.dropLast() : $0 }
    }

    /// The line that is most like each of the added ones that isn't there as it
    /// was: the person went on in it. When much is new nobody can tell.
    private static func changed(_ added: [Lines], in text: [UInt8], since old: [UInt8], without taken: [Range<Int>]) -> [Range<Int>] {
        guard !added.isEmpty else { return [] }
        func pairs(_ line: ArraySlice<UInt8>) -> [UInt64: Int] {
            let signs = Array(String(decoding: line, as: UTF8.self).lowercased().unicodeScalars)
            return Dictionary(zip(signs, signs.dropFirst()).map { (UInt64($0.value) << 32 | UInt64($1.value), 1) }, uniquingKeysWith: +)
        }
        let known = Set(lines(of: old[...])), all = lines(of: text[...])
        var new = all.indices.dropFirst().filter { i in !known.contains(all[i]) && !taken.contains { $0.contains(all[i].startIndex) } }.map { (line: $0, pairs: pairs(all[$0])) }
        guard new.count <= 100 else { return [] }
        return added.compactMap { one in
            guard one.count == 1, case let own = pairs(one[0]), !own.isEmpty else { return nil }
            let shares = new.map { line in
                2 * Double(own.reduce(0) { $0 + min($1.value, line.pairs[$1.key] ?? 0) }) / Double(own.values.reduce(0, +) + line.pairs.values.reduce(0, +))
            }
            guard let best = shares.indices.max(by: { shares[$0] < shares[$1] }), shares[best] >= 0.5 else { return nil }
            let line = new.remove(at: best).line
            return all[line - 1].endIndex..<all[line].endIndex
        }
    }

    private mutating func leaveOut(_ added: [Lines], _ old: [UInt8]?) {
        let same = Self.places(of: added, in: bytes), rest = Set(added.indices).subtracting(same.map(\.added)).sorted()
        let changed = old.map { Self.changed(rest.map { added[$0] }, in: bytes, since: $0, without: same.map(\.range)) } ?? []
        let places = (same.map(\.range) + changed).sorted { $0.lowerBound < $1.lowerBound }
        guard !places.isEmpty else { return }
        let was = origin ?? (Array(bytes.indices), bytes.indices.map { $0 + 1 })
        var out: [UInt8] = [], starts: [Int] = [], ends: [Int] = [], at = 0
        func keep(_ range: Range<Int>) { out += bytes[range]; starts += was.starts[range]; ends += was.ends[range] }
        for place in places {
            keep(at..<place.lowerBound)
            gaps.append(out.count)
            at = place.upperBound
        }
        keep(at..<bytes.count)
        (bytes, origin) = (out, (starts, ends))
    }
}
