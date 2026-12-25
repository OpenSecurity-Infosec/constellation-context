import Foundation

/// Joins two sets of edits to one text when they touch different lines.
enum LineMerge {
    /// The text with both sets of edits, or nil when they meet: the same line
    /// changed on both sides, or lines added at the same place. The same edit
    /// on both sides counts once.
    static func merge(base: String, mine: String, theirs: String) -> String? {
        let joined = join(base: base, mine: mine, theirs: theirs)
        return joined.clash ? nil : joined.text
    }

    /// The same, but where they meet `mine` has its way and `clash` is set.
    static func join(base: String, mine: String, theirs: String) -> (text: String, clash: Bool) {
        let old = Array(base.utf8), a = Array(mine.utf8), b = Array(theirs.utf8)
        if a == old || a == b { return (theirs, false) }
        if b == old { return (mine, false) }

        let edits = ByteDiff.hunks(from: old, to: a, by: .lines).map { (old: $0.old, text: a[$0.new]) }
        var all = edits, clash = false, first = 0
        for hunk in ByteDiff.hunks(from: old, to: b, by: .lines) {
            // Both are in order, so what ends above this one is done with.
            while first < edits.count, edits[first].old.upperBound < hunk.old.lowerBound { first += 1 }
            let near = edits[first...].prefix { $0.old.lowerBound <= hunk.old.upperBound }
            let text = b[hunk.new]
            if near.contains(where: { $0.old == hunk.old && $0.text.elementsEqual(text) }) { continue }
            if near.contains(where: { meet($0.old, hunk.old) }) {
                clash = true
                continue
            }
            all.append((hunk.old, text))
        }
        all.sort { ($0.old.lowerBound, $0.old.upperBound) < ($1.old.lowerBound, $1.old.upperBound) }

        var out: [UInt8] = []
        /// False when it would glue two lines together, which happens only
        /// where one side took the newline off what was the last line.
        func add(_ piece: ArraySlice<UInt8>) -> Bool {
            if let last = out.last, last != 0x0A, !piece.isEmpty { return false }
            out += piece
            return true
        }
        var position = 0
        for edit in all {
            guard add(old[position..<edit.old.lowerBound]), add(edit.text) else { return (mine, true) }
            position = edit.old.upperBound
        }
        guard add(old[position...]) else { return (mine, true) }
        return (String(decoding: out, as: UTF8.self), clash)
    }

    private static func meet(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
        if a.isEmpty && b.isEmpty { return a.lowerBound == b.lowerBound }
        // Lines added right above or below a changed one have a clear place.
        if a.isEmpty { return b.lowerBound < a.lowerBound && a.lowerBound < b.upperBound }
        if b.isEmpty { return a.lowerBound < b.lowerBound && b.lowerBound < a.upperBound }
        return a.overlaps(b)
    }
}
