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
    /// changed word and not an added `s`. By lines there is no limit to how
    /// far apart the texts may be: see `differencesInPieces`.
    static func hunks(from old: [UInt8], to new: [UInt8], by unit: Unit = .words) -> [Hunk] {
        if old == new { return [] }
        let whole = Hunk(old: 0..<old.count, new: 0..<new.count)
        let changed = refine(whole, old, new, split: lines, limit: 2000, inPieces: unit == .lines)
        guard unit == .words else { return changed }
        return changed.flatMap { refine($0, old, new, split: words, limit: 1000) }
    }

    private static func refine(
        _ hunk: Hunk, _ old: [UInt8], _ new: [UInt8],
        split: ([UInt8], Range<Int>) -> [Range<Int>], limit: Int, inPieces: Bool = false
    ) -> [Hunk] {
        let a = split(old, hunk.old), b = split(new, hunk.new)
        var ids: [Piece: Int] = [:]
        func number(_ bytes: ArraySlice<UInt8>) -> Int {
            let piece = Piece(bytes: bytes)
            if let id = ids[piece] { return id }
            ids[piece] = ids.count
            return ids.count - 1
        }
        let x = a.map { number(old[$0]) }, y = b.map { number(new[$0]) }
        func offset(_ pieces: [Range<Int>], _ index: Int, _ bounds: Range<Int>) -> Int {
            index < pieces.count ? pieces[index].lowerBound : bounds.upperBound
        }
        return (inPieces ? differencesInPieces(x, y, limit: limit) : differences(x, y, limit: limit)).map {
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
        guard let found = script(a, b, from: head, head, n, m, limit: limit), found.isWhole else { return [all] }
        return joined(found.steps)
    }

    /// The same, but texts too far apart are taken in pieces. Lines that are
    /// in both once, and in the same order, hold them together; between those
    /// the script is made `piece` edits at a time, each going on from where
    /// the last got furthest. The time grows with the texts, and separate
    /// edits stay separate.
    private static func differencesInPieces(_ a: [Int], _ b: [Int], limit: Int) -> [Hunk] {
        let whole = differences(a, b, limit: limit)
        guard whole.count == 1, let all = whole.first, !all.old.isEmpty, !all.new.isEmpty else { return whole }
        let piece = 100
        var steps: [Hunk] = [], x = all.old.lowerBound, y = all.new.lowerBound
        for anchor in anchors(a, all.old, b, all.new) + [(all.old.upperBound, all.new.upperBound)] {
            while x < anchor.0 || y < anchor.1 {
                guard x < anchor.0, y < anchor.1, let part = script(a, b, from: x, y, anchor.0 - x, anchor.1 - y, limit: piece) else {
                    steps.append(Hunk(old: x..<anchor.0, new: y..<anchor.1))
                    (x, y) = anchor
                    break
                }
                steps += part.steps
                (x, y) = part.end
            }
        }
        return joined(steps)
    }

    /// Lines found once in either text, as many as keep their order.
    private static func anchors(_ a: [Int], _ old: Range<Int>, _ b: [Int], _ new: Range<Int>) -> [(Int, Int)] {
        func once(_ text: [Int], _ range: Range<Int>) -> [Int: Int] {
            var places: [Int: Int] = [:]
            for i in range { places[text[i]] = places[text[i]] == nil ? i : -1 }
            return places
        }
        let inOld = once(a, old), inNew = once(b, new)
        let pairs = old.compactMap { i -> (Int, Int)? in
            guard inOld[a[i]] == i, let j = inNew[a[i]], j >= 0 else { return nil }
            return (i, j)
        }
        // The longest run of pairs that go up on both sides.
        var ends: [Int] = [], before = [Int](repeating: -1, count: pairs.count)
        for (n, pair) in pairs.enumerated() {
            var low = 0, high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[ends[middle]].1 < pair.1 { low = middle + 1 } else { high = middle }
            }
            if low > 0 { before[n] = ends[low - 1] }
            if low == ends.count { ends.append(n) } else { ends[low] = n }
        }
        var out: [(Int, Int)] = [], at = ends.last ?? -1
        while at >= 0 {
            out.append(pairs[at])
            at = before[at]
        }
        return out.reversed()
    }

    /// The steps from (`startA`, `startB`) to the end of the next `n` and `m`
    /// pieces, or, when `limit` steps don't reach it, to the place they get
    /// furthest. Nil when that is nowhere.
    private static func script(
        _ a: [Int], _ b: [Int], from startA: Int, _ startB: Int, _ n: Int, _ m: Int, limit: Int
    ) -> (steps: [Hunk], end: (Int, Int), isWhole: Bool)? {
        if n == 0 || m == 0 {
            let end = (startA + n, startB + m)
            return ([Hunk(old: startA..<end.0, new: startB..<end.1)], end, true)
        }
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
                    while x < n, y < m, a[startA + x] == b[startB + y] { x += 1; y += 1 }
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
        var x = n, y = m
        if !found, let row = trace.last {
            let d = trace.count - 1
            var best = 0
            for (i, end) in row.enumerated() {
                let k = 2 * i - d, across = Int(end), down = across - k
                guard across >= 0, across <= n, down >= 0, down <= m else { continue }
                // As far on both sides if there is a choice.
                let gain = 2 * (across + down) - (abs(k) * 2 > across + down ? 1 : 0)
                if gain > best { (best, x, y) = (gain, across, down) }
            }
            if best == 0 { return nil }
        }
        let end = (startA + x, startB + y)

        // Walk back, collecting single-step edits, then join neighbours.
        var steps: [Hunk] = []
        for d in stride(from: trace.count - 1, to: 0, by: -1) {
            let k = x - y, i = (k + d) / 2
            let down = i <= d - 1 ? Int(trace[d - 1][i]) : -1
            let right = i >= 1 ? Int(trace[d - 1][i - 1]) + 1 : -1
            if right > down {
                x = right - 1
                y = right - k
                steps.append(Hunk(old: (startA + x)..<(startA + x + 1), new: (startB + y)..<(startB + y)))
            } else {
                x = down
                y = down - k - 1
                steps.append(Hunk(old: (startA + x)..<(startA + x), new: (startB + y)..<(startB + y + 1)))
            }
        }
        return (steps.reversed(), end, found)
    }

    /// Neighbours made one.
    private static func joined(_ steps: [Hunk]) -> [Hunk] {
        var out: [Hunk] = []
        for step in steps {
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

/// A run of bytes as a key. An array's own hash takes them one at a time.
struct Piece: Hashable {
    let bytes: ArraySlice<UInt8>

    func hash(into hasher: inout Hasher) {
        bytes.withUnsafeBytes { hasher.combine(bytes: $0) }
    }

    static func == (a: Piece, b: Piece) -> Bool {
        a.bytes.count == b.bytes.count && a.bytes.withUnsafeBytes { x in
            b.bytes.withUnsafeBytes { y in 
                guard let x0 = x.baseAddress, let y0 = y.baseAddress else { return true }
                return memcmp(x0, y0, x.count) == 0
             }
        }
    }
}
