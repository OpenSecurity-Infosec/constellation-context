import Foundation

/// One replacement in a text, in UTF-16.
public struct HandEdit: Equatable, Sendable {
    /// Where it was in the text it was made to, after the ones before it.
    public var at: Int
    public var old: [UInt16]
    public var new: [UInt16]

    public init(at: Int, old: [UInt16], new: [UInt16]) { (self.at, self.old, self.new) = (at, old, new) }
}

/// The lines the person changed by hand on the open page, and what each said
/// before. A few lines, in memory: never saved, never logged, and gone with
/// the page. It is told of every edit, so it does next to nothing: only the
/// first letter in another line reads that line.
public struct HandHistory: Sendable {
    public enum Source: Sendable {
        /// Typed, pasted, cut or deleted by the person, or Vim's.
        case hand
        /// ⌘Z or ⇧⌘Z of whatever it was.
        case step
        /// An AI, another program, another window, a command.
        case other
    }

    /// The lines kept, and the length of the longest one worth keeping.
    public static let most = 16, longest = 2_000

    private struct Line: Equatable {
        var start: Int
        /// Now, without the line break.
        var length: Int
        var before: [UInt16]
        /// The last undo or redo was in this line.
        var isStepped = false
        var end: Int { start + length }
    }

    /// The one changed last comes last.
    private var lines: [Line] = []

    public init() {}

    public var isEmpty: Bool { lines.isEmpty }
    public var count: Int { lines.count }

    public mutating func forget() { lines = [] }

    /// - Parameter text: the page after all of these edits.
    public mutating func follow(_ edits: [HandEdit], by source: Source, in text: NSString) {
        guard !edits.isEmpty else { return }
        for edit in edits { follow(edit, by: source) }
        // Taken back all the way: the person changed nothing here.
        if source == .step {
            lines.removeAll { $0.isStepped && $0.length == $0.before.count && $0.end <= text.length && Self.read($0, text) == $0.before }
            for index in lines.indices { lines[index].isStepped = false }
        }
        if source == .hand { note(edits, in: text) }
    }

    /// Moves the lines, and drops those that were joined, split or changed by
    /// somebody else.
    private mutating func follow(_ edit: HandEdit, by source: Source) {
        let growth = edit.new.count - edit.old.count, end = edit.at + edit.old.count, lineBreak: UInt16 = 0x0A
        let hasBreak = edit.old.contains(lineBreak) || edit.new.contains(lineBreak)
        var inside: Line?
        lines = lines.compactMap { line in
            var line = line
            // Above it. What ends right at its start is above it when there is
            // a line break in between as before.
            if end < line.start || end == line.start && (edit.new.isEmpty && edit.old.isEmpty || hasBreak && (edit.old.isEmpty || edit.old.last == lineBreak) && edit.new.last == lineBreak) {
                line.start += growth
                return line
            }
            // Below it, the same way round.
            if edit.at > line.end || edit.at == line.end && hasBreak && (edit.old.isEmpty || edit.old.first == lineBreak) && edit.new.first == lineBreak { return line }
            guard !hasBreak, source != .other else { return nil }
            line.length += growth
            guard source == .hand else {
                line.isStepped = true
                return line
            }
            inside = line
            return nil
        }
        if let inside { lines.append(inside) }
    }

    /// The lines of these edits that aren't known yet. What they said before
    /// is what they say now with the edits taken back. The edits go down the
    /// page, so a later one doesn't move one before it.
    private mutating func note(_ edits: [HandEdit], in text: NSString) {
        var index = 0
        while index < edits.count {
            let at = edits[index].at
            guard at <= text.length else { return }
            var start = 0, end = 0
            text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: at, length: 0))
            var next = index + 1
            while next < edits.count, edits[next].at <= end { next += 1 }
            defer { index = next }
            guard end - start <= Self.longest, !lines.contains(where: { $0.start == start }) else { continue }
            var before = [UInt16](repeating: 0, count: end - start)
            text.getCharacters(&before, range: NSRange(location: start, length: end - start))
            var isOneLine = true
            for number in (index..<next).reversed() {
                let edit = edits[number], from = edits[number].at - start
                guard !edit.old.contains(0x0A), !edit.new.contains(0x0A), from + edit.new.count <= before.count else { isOneLine = false; break }
                before.replaceSubrange(from..<from + edit.new.count, with: edit.old)
            }
            // An empty line that gets words was written, not changed.
            guard isOneLine, before.contains(where: { !TwiceText.isSpace($0) }) else { continue }
            lines.append(Line(start: start, length: end - start, before: before))
            if lines.count > Self.most { lines.removeFirst() }
        }
    }

    private static func read(_ line: Line, _ text: NSString) -> [UInt16] {
        var units = [UInt16](repeating: 0, count: line.length)
        text.getCharacters(&units, range: NSRange(location: line.start, length: line.length))
        return units
    }

    /// The lines that say something else than before the person came, the one
    /// changed last first. Empty when that one is as it was.
    public func changes(in text: NSString) -> [LineChange] {
        let all = lines.reversed().compactMap { line -> LineChange? in
            guard line.length <= Self.longest * 2, line.start >= 0, line.end <= text.length,
                  line.start == 0 || Self.isBreak(text.character(at: line.start - 1)),
                  line.end == text.length || Self.isBreak(text.character(at: line.end)) else { return nil }
            let after = Self.read(line, text)
            return after.contains(where: Self.isBreak) ? nil : LineChange(start: line.start, before: line.before, after: after)
        }
        guard let newest = all.first, newest.before != newest.after else { return [] }
        return all.filter { $0.before != $0.after }
    }

    private static func isBreak(_ unit: UInt16) -> Bool { unit == 0x0A || unit == 0x0D }
}
