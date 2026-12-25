import Foundation

/// Where two texts differ, in bytes. Bytes and not characters, because
/// Swift calls `é` and `e` + accent equal and a note must keep the one it has.
struct ByteDiff {
    struct Hunk: Equatable {
        var old: Range<Int>
        var new: Range<Int>
    }

    enum Unit { case lines, words }

    /// Differences in order; everything between them is identical. Compares
    /// lines first, then, unless whole lines are asked for, words inside the
    /// lines that differ. Never splits a word, so `cat` becoming `cats` is a
    /// changed word and not an added `s`.
    static func hunks(from old: [UInt8], to new: [UInt8], by unit: Unit = .words) -> [Hunk] {
        if old == new { return [] }
        let whole = Hunk(old: 0..<old.count, new: 0..<new.count)
        let changed = refine(whole, old, new, split: lines, limit: 2000)
        guard unit == .words else { return changed }
        return changed.flatMap { refine($0, old, new, split: words, limit: 1000) }
    }

    private static func refine(
        _ hunk: Hunk, _ old: [UInt8], _ new: [UInt8],
        split: ([UInt8], Range<Int>) -> [Range<Int>], limit: Int
    ) -> [Hunk] {
        let a = split(old, hunk.old), b = split(new, hunk.new)
        var ids: [ArraySlice<UInt8>: Int] = [:]
        func number(_ piece: ArraySlice<UInt8>) -> Int {
            if let id = ids[piece] { return id }
            ids[piece] = ids.count
            return ids.count - 1
        }
        let x = a.map { number(old[$0]) }, y = b.map { number(new[$0]) }
        func offset(_ pieces: [Range<Int>], _ index: Int, _ bounds: Range<Int>) -> Int {
            index < pieces.count ? pieces[index].lowerBound : bounds.upperBound
        }
        return differences(x, y, limit: limit).map {
            Hunk(
                old: offset(a, $0.old.lowerBound, hunk.old)..<offset(a, $0.old.upperBound, hunk.old),
                new: offset(b, $0.new.lowerBound, hunk.new)..<offset(b, $0.new.upperBound, hunk.new)
            )
        }
    }

    private static func lines(_ text: [UInt8], _ range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = range.lowerBound
        for i in range where text[i] == 0x0A {
            out.append(start..<(i + 1))
            start = i + 1
        }
        if start < range.upperBound { out.append(start..<range.upperBound) }
        return out
    }

    /// Runs of letters and digits (any non-ASCII byte counts as one), and
    /// every other byte by itself.
    private static func words(_ text: [UInt8], _ range: Range<Int>) -> [Range<Int>] {
        func isWord(_ b: UInt8) -> Bool {
            b >= 0x80 || (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
        }
        var out: [Range<Int>] = []
        var i = range.lowerBound
        while i < range.upperBound {
            var end = i + 1
            if isWord(text[i]) { while end < range.upperBound, isWord(text[end]) { end += 1 } }
            out.append(i..<end)
            i = end
        }
        return out
    }

    /// Myers' shortest edit script. Texts more than `limit` edits apart come
    /// back as one difference, which callers treat as "all of it changed".
    private static func differences(_ a: [Int], _ b: [Int], limit: Int) -> [Hunk] {
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let n = a.count - head - tail, m = b.count - head - tail
        let all = Hunk(old: head..<(head + n), new: head..<(head + m))
        if n == 0 && m == 0 { return [] }
        if n == 0 || m == 0 { return [all] }

        // trace[d][(k + d) / 2] is the furthest x on diagonal k after d edits.
        var trace: [[Int32]] = []
        var found = false
        search: for d in 0...min(n + m, limit) {
            var row = [Int32](repeating: -1, count: d + 1)
            for i in 0...d {
                let k = 2 * i - d
                var x = 0
                if d > 0 {
                    let down = i <= d - 1 ? Int(trace[d - 1][i]) : -1
                    let right = i >= 1 ? Int(trace[d - 1][i - 1]) + 1 : -1
                    x = max(down, right)
                }
                var y = x - k
                // Off the grid: keep the value so neighbours stay in order.
                if x <= n, y <= m, y >= 0 {
                    while x < n, y < m, a[head + x] == b[head + y] { x += 1; y += 1 }
                }
                row[i] = Int32(x)
                if x >= n, y >= m, k == n - m {
                    trace.append(row)
                    found = true
                    break search
                }
            }
            trace.append(row)
        }
        guard found else { return [all] }

        // Walk back, collecting single-step edits, then join neighbours.
        var steps: [Hunk] = []
        var x = n, y = m
        for d in stride(from: trace.count - 1, to: 0, by: -1) {
            let k = x - y, i = (k + d) / 2
            let down = i <= d - 1 ? Int(trace[d - 1][i]) : -1
            let right = i >= 1 ? Int(trace[d - 1][i - 1]) + 1 : -1
            if right > down {
                x = right - 1
                y = right - k
                steps.append(Hunk(old: (head + x)..<(head + x + 1), new: (head + y)..<(head + y)))
            } else {
                x = down
                y = down - k - 1
                steps.append(Hunk(old: (head + x)..<(head + x), new: (head + y)..<(head + y + 1)))
            }
        }
        var out: [Hunk] = []
        for step in steps.reversed() {
            if let last = out.last, last.old.upperBound == step.old.lowerBound, last.new.upperBound == step.new.lowerBound {
                out[out.count - 1] = Hunk(
                    old: last.old.lowerBound..<step.old.upperBound,
                    new: last.new.lowerBound..<step.new.upperBound
                )
            } else {
                out.append(step)
            }
        }
        return out
    }
}
