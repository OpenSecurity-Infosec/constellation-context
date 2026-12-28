import ContextDomain
import ContextVault
import Foundation

/// One part of a note that can be taken over whole: a heading with all that
/// stands under it, or a paragraph where the note has no headings.
public struct NotePiece: Equatable, Sendable {
    /// Its lines and the blank ones behind them, with LF.
    public let text: String
    /// The words of its heading, without the marks.
    public let heading: String?

    /// Without the blank lines behind it. Two pieces that differ only there
    /// say the same.
    public var words: String { Self.trimmed(text) }
    /// Without its heading either.
    public var body: String {
        guard heading != nil else { return words }
        return Self.trimmed(String(text.drop { $0 != "\n" }.drop { $0 == "\n" }))
    }

    func says(_ other: NotePiece) -> Bool { words.isSame(as: other.words) }

    static func trimmed(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
        return String(text[..<end])
    }
}

/// A note cut into its pieces. The head and the pieces one after the other are
/// the note, byte for byte (with LF).
public struct NotePieces: Equatable, Sendable {
    /// The front matter and the title. Nobody but the person changes these.
    public let head: String
    public let hasTitle: Bool
    public let pieces: [NotePiece]

    /// `titled` says whether the first line is a title, for a text that was
    /// made from a note where that is known.
    public init(_ text: String, titled: Bool? = nil) {
        let document = MarkdownDocument(parsing: LineEndings.plain(text.withoutMark))
        let lines = Self.lines(document.body), headings = Self.headings(lines)
        let first = lines.firstIndex { !Self.isBlank($0) } ?? lines.count
        var isTitled = false
        if first < lines.count {
            if let titled {
                isTitled = titled
            } else if let level = headings[first] {
                // A heading like all the others is the first piece's own.
                isTitled = headings.filter { $0.key != first }.values.allSatisfy { $0 > level }
            } else {
                isTitled = lines[first].count <= 120
            }
        }
        var start = isTitled ? first + 1 : first
        while start < lines.count, Self.isBlank(lines[start]) { start += 1 }
        hasTitle = isTitled
        head = (document.header ?? "") + lines[..<start].joined()

        let below = headings.filter { $0.key >= start }
        var cuts: [Int]
        if below.isEmpty {
            // Paragraphs. A fence with blank lines in it is one.
            let fenced = Self.fenced(lines)
            cuts = lines.indices.filter { $0 > start && !Self.isBlank(lines[$0]) && Self.isBlank(lines[$0 - 1]) && !fenced.contains($0) }
        } else {
            let levels = below.values.sorted()
            let level = levels.first { level in levels.count { $0 == level } > 1 } ?? levels[0]
            cuts = below.filter { $0.value <= level }.keys.sorted()
        }
        if start < lines.count, cuts.first != start { cuts.insert(start, at: 0) }
        pieces = zip(cuts, cuts.dropFirst() + [lines.count]).map { from, to in
            NotePiece(text: lines[from..<to].joined(), heading: headings[from].map { _ in Self.heading(lines[from]) })
        }
    }

    public var text: String { head + pieces.map(\.text).joined() }

    /// The words of the title line. Nil without one.
    public var title: String? {
        guard hasTitle else { return nil }
        let body = MarkdownDocument(parsing: head).body
        return Self.lines(body).first { !Self.isBlank($0) }.map(Self.heading)
    }

    /// What a model wrote for this note, as the whole note would be: with the
    /// person's own front matter and title, whatever it made of them. Nil when
    /// nothing is left.
    public func rewritten(_ reply: String) -> String? {
        var lines = Self.lines(MarkdownDocument(parsing: LineEndings.plain(reply)).body)[...]
        while let line = lines.first, Self.isBlank(line) { lines.removeFirst() }
        if let title, let line = lines.first {
            let headings = Self.headings(Array(lines))
            let isAbove = headings[0].map { level in level == 1 && headings.count > 1 && headings.filter { $0.key != 0 }.values.allSatisfy { $0 > 1 } } ?? false
            if isAbove || PieceMatch.key(Self.heading(line)) == PieceMatch.key(title) { lines.removeFirst() }
            while let line = lines.first, Self.isBlank(line) { lines.removeFirst() }
        }
        let body = NotePiece.trimmed(lines.joined())
        guard !body.isEmpty else { return nil }
        return head + (head.isEmpty || head.hasSuffix("\n") ? "" : "\n\n") + body + "\n"
    }

    // MARK: - Lines

    /// Each with the line break at its end.
    static func lines(_ text: String) -> [String] {
        var out: [String] = [], bytes = text.utf8[...]
        while !bytes.isEmpty {
            let end = bytes.firstIndex(of: 0x0A).map { bytes.index(after: $0) } ?? bytes.endIndex
            out.append(String(decoding: bytes[..<end], as: UTF8.self))
            bytes = bytes[end...]
        }
        return out
    }

    static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    /// The words of a line without a heading's marks.
    static func heading(_ line: String) -> String {
        var words = line.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard words.first == "#" else { return String(words) }
        words = words.drop { $0 == "#" }
        return words.trimmingCharacters(in: .whitespaces)
    }

    /// The level of each line that is a heading. None inside a fence.
    private static func headings(_ lines: [String]) -> [Int: Int] {
        let fenced = fenced(lines)
        var out: [Int: Int] = [:]
        for (index, line) in lines.enumerated() where line.hasPrefix("#") && !fenced.contains(index) {
            let level = line.prefix { $0 == "#" }.count
            if level <= 6, line.dropFirst(level).first?.isWhitespace == true { out[index] = level }
        }
        return out
    }

    /// The lines inside fences of code, their last ones included.
    private static func fenced(_ lines: [String]) -> Set<Int> {
        var out: Set<Int> = [], open: (mark: Character, count: Int)?
        for (index, line) in lines.enumerated() {
            let words = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let mark = words.first ?? " ", count = words.prefix { $0 == mark }.count
            if let fence = open {
                out.insert(index)
                if mark == fence.mark, count >= fence.count, count == words.count { open = nil }
            } else if mark == "`" || mark == "~", count >= 3 {
                open = (mark, count)
            }
        }
        return out
    }
}

/// Which piece of a note each piece of its copy stands for: the same words, the
/// same heading, or else most of the same words. So a piece that was moved or
/// got another heading is still known.
public struct PieceMatch: Equatable, Sendable {
    /// For each piece of the copy the piece of the note, if there is one.
    public let mine: [Int?]
    /// The pieces of the copy that stand in another order than in the note.
    public let moved: Set<Int>

    public init(note: [NotePiece], copy: [NotePiece]) {
        var mine = [Int?](repeating: nil, count: copy.count), free = Set(note.indices)
        func pair(_ index: Int, _ other: Int?) {
            guard let other else { return }
            mine[index] = other
            free.remove(other)
        }
        for (index, piece) in copy.enumerated() { pair(index, free.sorted().first { note[$0].says(piece) }) }
        for (index, piece) in copy.enumerated() where mine[index] == nil {
            guard let key = piece.heading.map(Self.key), !key.isEmpty else { continue }
            pair(index, free.sorted().first { note[$0].heading.map(Self.key) == key })
        }
        let bags = free.reduce(into: [:]) { $0[$1] = Bag(note[$1].text) }
        var pairs: [(likeness: Double, copy: Int, note: Int)] = []
        for (index, piece) in copy.enumerated() where mine[index] == nil {
            let bag = Bag(piece.text)
            for (other, words) in bags {
                let likeness = bag.likeness(to: words)
                if likeness >= 0.6 { pairs.append((likeness, index, other)) }
            }
        }
        for one in pairs.sorted(by: { ($1.likeness, $0.copy, $0.note) < ($0.likeness, $1.copy, $1.note) }) where mine[one.copy] == nil && free.contains(one.note) {
            pair(one.copy, one.note)
        }
        self.mine = mine
        moved = Self.outOfOrder(mine)
    }

    /// The one that has most of the same words, or else the same heading.
    static func closest(to piece: NotePiece, in others: [NotePiece]) -> NotePiece? {
        let bag = Bag(piece.text)
        var best: (piece: NotePiece, likeness: Double)?
        for other in others {
            let likeness = bag.likeness(to: Bag(other.text))
            if likeness >= 0.5, likeness > best?.likeness ?? 0 { best = (other, likeness) }
        }
        return best?.piece ?? piece.heading.flatMap { heading in others.first { $0.heading.map(key) == key(heading) } }
    }

    /// Two headings with this in common are the same one.
    static func key(_ heading: String) -> String {
        heading.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// All but the longest run that is in the note's order.
    private static func outOfOrder(_ mine: [Int?]) -> Set<Int> {
        let known = mine.indices.filter { mine[$0] != nil }
        var best: [Int: [Int]] = [:]
        for index in known {
            let before = known.prefix { $0 < index }.filter { (mine[$0] ?? 0) < (mine[index] ?? 0) }.compactMap { best[$0] }
            best[index] = (before.max { $0.count < $1.count } ?? []) + [index]
        }
        return Set(known).subtracting(best.values.max { ($0.count, $1.last ?? 0) < ($1.count, $0.last ?? 0) } ?? [])
    }

    private struct Bag {
        var counts: [String: Int] = [:], count = 0

        /// Without words such as "the" and "of", which any two pieces share.
        init(_ text: String) {
            for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where word.count > 3 || !word.utf8.allSatisfy({ (97...122).contains($0) }) {
                counts[String(word), default: 0] += 1
                count += 1
            }
        }

        /// How much of both is the same, from 0 to 1. A few words say nothing.
        func likeness(to other: Bag) -> Double {
            guard min(count, other.count) >= 4 else { return 0 }
            return 2 * Double(counts.reduce(0) { $0 + min($1.value, other.counts[$1.key] ?? 0) }) / Double(count + other.count)
        }
    }
}
