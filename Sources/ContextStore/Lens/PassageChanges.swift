import ContextDomain
import Foundation

/// Words an AI saved in a note and the person kept, where they are in the text
/// as it is now, and what stood there before.
public struct PassageChange: Equatable, Sendable {
    /// Some words of a change, in the order they are read.
    public struct Run: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case same, added, removed }
        public var kind: Kind
        public var text: String
        /// Where it is in the text now. Empty for words that are gone.
        public var range: NSRange
    }

    public var turn: String
    public var agent: String
    public var date: Date
    /// UTF-16, in the text now. Empty where words were only taken out.
    public var range: NSRange
    public var runs: [Run]
}

extension Workspace {
    /// What the AIs changed in a note and is still there, top to bottom. Reads
    /// no disk. Words that were edited since are left out, by hand or by a
    /// later AI: what they were before is no longer known for sure. Slow in a
    /// long note with a long history, so call it off the main thread.
    public static func passageChanges(for path: String, in text: String, turns: [AgentTurn]) -> [PassageChange] {
        var text = text
        text.makeContiguousUTF8()
        let bytes = Array(text.utf8)
        var out: [PassageChange] = []
        for turn in turns.sorted(by: { $0.started > $1.started }) {
            for save in turn.saves.reversed() where save.path == path {
                guard !Task.isCancelled else { return [] }
                guard let after = save.after else { continue }
                let edits = save.inverse.map { ByteEdit(range: $0.spot.range, replacement: Array($0.original), changes: $0.changes) }
                for edit in TextMerge.rebase(edits, from: turn.text(after), to: bytes, joined: false) where !edit.conflicts {
                    let range = utf16Range(edit.range, in: text)
                    let old = String(decoding: edit.replacement, as: UTF8.self), new = String(decoding: bytes[edit.range], as: UTF8.self)
                    // The newest change to the same words is the one that counts.
                    guard old != new, !out.contains(where: { meets($0.range, range) }) else { continue }
                    out.append(PassageChange(turn: turn.id, agent: turn.agent, date: turn.started, range: range, runs: WordDiff.runs(old, new, at: range.location)))
                }
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    private static func meets(_ a: NSRange, _ b: NSRange) -> Bool {
        if a.length == 0 || b.length == 0 { return a.location <= NSMaxRange(b) && b.location <= NSMaxRange(a) }
        return NSIntersectionRange(a, b).length > 0
    }
}

/// Which words came and which went, by whole words.
enum WordDiff {
    /// More than this is a rewrite: all of the old goes and all of the new comes.
    private static let most = 1_500

    static func runs(_ old: String, _ new: String, at start: Int) -> [PassageChange.Run] {
        let x = tokens(old), y = tokens(new)
        var head = 0
        while head < x.count, head < y.count, x[head] == y[head] { head += 1 }
        var tail = 0
        while tail < x.count - head, tail < y.count - head, x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
        var out: [PassageChange.Run] = [], place = start
        func add(_ kind: PassageChange.Run.Kind, _ token: Substring) {
            let length = kind == .removed ? 0 : token.utf16.count
            if var last = out.last, last.kind == kind {
                last.text += token
                last.range.length += length
                out[out.count - 1] = last
            } else {
                out.append(.init(kind: kind, text: String(token), range: NSRange(location: place, length: length)))
            }
            place += length
        }
        for token in y[..<head] { add(.same, token) }
        let a = Array(x[head..<(x.count - tail)]), b = Array(y[head..<(y.count - tail)])
        if a.count > most || b.count > most {
            a.forEach { add(.removed, $0) }
            b.forEach { add(.added, $0) }
        } else {
            var same = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in a.indices.reversed() {
                for j in b.indices.reversed() { same[i][j] = a[i] == b[j] ? same[i + 1][j + 1] + 1 : max(same[i + 1][j], same[i][j + 1]) }
            }
            var i = 0, j = 0
            // A lone space between two changed words belongs to them, or the
            // eye has to jump from word to word.
            func isWord(_ token: Substring) -> Bool { token.contains { !$0.isWhitespace } }
            var gone: [Substring] = [], came: [Substring] = []
            func flush() {
                gone.forEach { add(.removed, $0) }
                came.forEach { add(.added, $0) }
                (gone, came) = ([], [])
            }
            while i < a.count || j < b.count {
                if i < a.count, j < b.count, a[i] == b[j] {
                    if isWord(a[i]) || (gone.isEmpty && came.isEmpty) || !changesNext(a, i + 1, b, j + 1) {
                        flush()
                        add(.same, b[j])
                    } else {
                        gone.append(a[i])
                        came.append(b[j])
                    }
                    (i, j) = (i + 1, j + 1)
                } else if j == b.count || (i < a.count && same[i + 1][j] >= same[i][j + 1]) {
                    gone.append(a[i])
                    i += 1
                } else {
                    came.append(b[j])
                    j += 1
                }
            }
            flush()
        }
        for token in y[(y.count - tail)...] { add(.same, token) }
        return out
    }

    private static func changesNext(_ a: [Substring], _ i: Int, _ b: [Substring], _ j: Int) -> Bool {
        guard i < a.count, j < b.count else { return false }
        return a[i] != b[j]
    }

    /// Words and the spaces between them.
    static func tokens(_ text: String) -> [Substring] {
        var out: [Substring] = [], start = text.startIndex, isSpace = text.first?.isWhitespace
        for index in text.indices {
            let now = text[index].isWhitespace
            if now != isSpace { out.append(text[start..<index]); (start, isSpace) = (index, now) }
        }
        if start < text.endIndex { out.append(text[start...]) }
        return out
    }
}
