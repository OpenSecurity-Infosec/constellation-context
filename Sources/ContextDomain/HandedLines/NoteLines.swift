import Foundation

/// One line of a note, by its place in the note's bytes.
public struct NoteLine: Equatable, Sendable {
    public enum Box: Equatable, Sendable { case none, open, ticked }

    /// UTF-8 offsets, without the line end.
    public let range: Range<Int>
    /// Columns, with a tab going on to the next multiple of four.
    public let indent: Int
    /// The white space it begins with.
    let lead: String
    /// Bytes of `- ` or `12. `. 0 without one.
    let markerWidth: Int
    public let box: Box
    /// The line without indentation, list marker, box and spaces at the end:
    /// what stays the same when it is ticked, moved or indented.
    public let words: String
    public let isBlank: Bool

    init(_ bytes: [UInt8], _ range: Range<Int>) {
        func isSpace(_ i: Int) -> Bool { bytes[i] == 0x20 || bytes[i] == 0x09 }
        var at = range.lowerBound, stop = range.upperBound, columns = 0
        while at < stop, isSpace(at) {
            columns += bytes[at] == 0x09 ? 4 - columns % 4 : 1
            at += 1
        }
        while stop > at, isSpace(stop - 1) { stop -= 1 }
        self.range = range
        indent = columns
        lead = String(decoding: bytes[range.lowerBound..<at], as: UTF8.self)
        isBlank = at == stop

        let start = at
        func skipSpaces() { while at < stop, isSpace(at) { at += 1 } }
        var markerEnd = at
        if at < stop, [0x2D, 0x2A, 0x2B].contains(bytes[at]) {
            markerEnd = at + 1
        } else if at + 3 <= stop, bytes[at..<(at + 3)].elementsEqual("•".utf8) {
            markerEnd = at + 3
        } else {
            while markerEnd < stop, (0x30...0x39).contains(bytes[markerEnd]) { markerEnd += 1 }
            markerEnd = markerEnd > at && markerEnd < stop && [0x2E, 0x29].contains(bytes[markerEnd]) ? markerEnd + 1 : at
        }
        if markerEnd > at, markerEnd < stop, isSpace(markerEnd) {
            at = markerEnd
            skipSpaces()
        }
        markerWidth = at - start

        var box = Box.none
        if at + 3 <= stop, bytes[at] == 0x5B, bytes[at + 2] == 0x5D, at + 3 == stop || isSpace(at + 3) {
            switch bytes[at + 1] {
            case 0x20: box = .open
            case 0x78, 0x58: box = .ticked
            default: break
            }
            if box != .none {
                at += 3
                skipSpaces()
            }
        }
        self.box = box
        words = String(decoding: bytes[at..<stop], as: UTF8.self)
    }
}

/// A note as lines, to find one of them again after the note was edited and to
/// put an answer below it. Pure: it changes nothing.
public struct NoteLines: Sendable {
    public let bytes: [UInt8]
    public let lines: [NoteLine]

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
        var lines: [NoteLine] = [], start = 0
        for i in bytes.indices where bytes[i] == 0x0A {
            lines.append(NoteLine(bytes, start..<(i > start && bytes[i - 1] == 0x0D ? i - 1 : i)))
            start = i + 1
        }
        lines.append(NoteLine(bytes, start..<bytes.count))
        self.lines = lines
    }

    public init(_ text: String) { self.init(Array(text.utf8)) }

    // MARK: - Finding a line again

    /// Where the checkbox line `index` of `base` is now. It may have been
    /// moved, indented, ticked or reworded, and other lines may have come and
    /// gone. Nil when it is gone, and also when two lines could be it: an
    /// answer under the wrong line is worse than none.
    public func place(of index: Int, from base: NoteLines) -> Int? {
        guard base.lines.indices.contains(index) else { return nil }
        if bytes == base.bytes { return index }
        let mine = base.lines[index]
        guard !mine.words.isEmpty else { return nil }
        let there = base.lines.indices.filter { base.lines[$0].box != .none && base.lines[$0].words == mine.words }
        var here = lines.indices.filter { lines[$0].box != .none && lines[$0].words == mine.words }
        // If the original became prose and a new box has the same words,
        // neither is a safe destination for the answer.
        // Counting prose lines misses a swap between two sections. After
        // an edit, even one prose twin makes the identity uncertain.
        if !here.isEmpty, lines.contains(where: { $0.box == .none && $0.words == mine.words }) { return nil }
        if here.isEmpty, !base.lines.contains(where: { $0.box == .none && $0.words == mine.words }) {
            // The person may have taken the box away.
            here = lines.indices.filter { lines[$0].words == mine.words }
        }
        if here.isEmpty { return reworded(index, from: base) }
        if here.count == 1, there.count == 1 { return here[0] }

        // The same words more than once: what stands around them decides.
        let scores = here.map { likeness(ofPlace: $0, to: index, in: base) }
        guard let best = scores.max(), best > 0 else { return nil }
        let winners = zip(here, scores).filter { $0.1 == best }.map(\.0)
        guard here.count == there.count else { return best == 2 && winners.count == 1 ? winners[0] : nil }
        if winners.count == 1 { return winners[0] }
        guard let nth = there.firstIndex(of: index), winners.contains(here[nth]) else { return nil }
        return here[nth]
    }

    /// The new line that has most of the old one's letters, in the same
    /// surroundings, when no other line that went away is as much like it.
    private func reworded(_ index: Int, from base: NoteLines) -> Int? {
        let old = Set(base.lines.filter { $0.box != .none }.map(\.words)), now = Set(lines.filter { $0.box != .none }.map(\.words))
        let mine = base.lines[index].words
        let found = lines.indices.filter { lines[$0].box != .none && !old.contains(lines[$0].words) }
            .map { (line: $0, likeness: Self.likeness(mine, lines[$0].words)) }
            .filter { $0.likeness >= 0.7 && likeness(ofPlace: $0.line, to: index, in: base) > 0 }
            .sorted { $0.likeness > $1.likeness }
        guard let best = found.first, found.count == 1 || found[1].likeness < best.likeness else { return nil }
        let words = lines[best.line].words
        let isAnothers = base.lines.indices.contains {
            $0 != index && base.lines[$0].box != .none && !now.contains(base.lines[$0].words)
                && Self.likeness(base.lines[$0].words, words) >= best.likeness
        }
        return isAnothers ? nil : best.line
    }

    /// How much of the shorter text's letter pairs the other has, 0 to 1.
    static func likeness(_ a: String, _ b: String) -> Double {
        func pairs(_ text: String) -> [String] {
            let letters = Array(text.lowercased())
            return zip(letters, letters.dropFirst()).map { String([$0, $1]) }
        }
        let a = pairs(a), b = pairs(b)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var left: [String: Int] = [:]
        for pair in a { left[pair, default: 0] += 1 }
        var shared = 0
        for pair in b {
            guard let count = left[pair], count > 0 else { continue }
            left[pair] = count - 1
            shared += 1
        }
        return Double(shared) / Double(min(a.count, b.count))
    }

    /// How many of the lines before and after are the same, 0 to 2.
    private func likeness(ofPlace here: Int, to there: Int, in base: NoteLines) -> Int {
        let a = neighbours(of: here), b = base.neighbours(of: there)
        return (a.before == b.before ? 1 : 0) + (a.after == b.after ? 1 : 0)
    }

    /// The lines around one, without what belongs below another line, so that
    /// an answer that comes in makes no difference.
    private func neighbours(of index: Int) -> (before: String?, after: String?) {
        func counts(_ i: Int) -> Bool { !lines[i].isBlank && lines[i].indent <= lines[index].indent }
        return (
            lines[..<index].indices.last(where: counts).map { lines[$0].words },
            lines[(index + 1)...].indices.first(where: counts).map { lines[$0].words }
        )
    }

    // MARK: - Answering below a line

    /// Where text that goes below everything that belongs to line `index`
    /// starts: the end of its last line, before the line end.
    public func end(ofItem index: Int) -> Int {
        var last = index
        for i in lines.indices.dropFirst(index + 1) where !lines[i].isBlank {
            guard lines[i].indent > lines[index].indent else { break }
            last = i
        }
        return lines[last].range.upperBound
    }

    /// `text` as one list item that belongs to line `index`, beginning with a
    /// line end, to go in at `end(ofItem:)`.
    public func answer(_ text: String, by heading: String, below index: Int) -> String {
        let item = lines[index]
        var pad = item.lead + (item.lead.hasSuffix("\t") ? "\t" : String(repeating: " ", count: min(max(item.markerWidth, 2), 4)))
        if index + 1 < lines.count, case let child = lines[index + 1], child.markerWidth > 0, (2...4).contains(child.indent - item.indent) {
            pad = child.lead
        }
        let plain = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var body = plain.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while body.first?.allSatisfy(\.isWhitespace) == true { body.removeFirst() }
        while body.last?.allSatisfy(\.isWhitespace) == true { body.removeLast() }
        var out = pad + "- " + heading + ":"
        if let first = body.first, !Self.beginsBlock(first) {
            out += " " + first.trimmingCharacters(in: .whitespaces)
            body.removeFirst()
        }
        let lineEnd = hasReturns ? "\r\n" : "\n"
        return ([out] + body.map { $0.allSatisfy(\.isWhitespace) ? "" : pad + "  " + $0 }).map { lineEnd + $0 }.joined()
    }

    private var hasReturns: Bool {
        guard let end = bytes.firstIndex(of: 0x0A), end > 0 else { return false }
        return bytes[end - 1] == 0x0D
    }

    /// Whether a line means something only at the start of a line: a list, a
    /// heading, a quote, a table or a fence.
    private static func beginsBlock(_ line: String) -> Bool {
        if line.first?.isWhitespace == true { return true }
        if ["#", ">", "|", "```", "~~~", "$$"].contains(where: line.hasPrefix) { return true }
        return NoteLine(Array(line.utf8), 0..<line.utf8.count).markerWidth > 0
    }
}
