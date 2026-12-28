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
    public let words: String

    init(text: String, heading: String?) { (self.text, self.heading, words) = (text, heading, Self.trimmed(text)) }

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
public struct NotePieces: Sendable {
    /// The front matter and the title. Nobody but the person changes these.
    public let head: String
    public let hasTitle: Bool
    public let pieces: [NotePiece]
    /// The deepest heading that starts a piece, or `paragraphs`.
    public let cut: Int
    /// The headings below the title, in their order. The first one has level 0
    /// when nothing is above it: it starts a piece wherever the text is cut.
    let marks: [(key: String, level: Int)]

    /// Deeper than any heading: every paragraph is a piece, with the heading
    /// right above it if it has one.
    static let paragraphs = 7

    /// `titled` says whether the first line is a title, for a text that was
    /// made from a note where that is known, and `cut` where to cut it. Two
    /// texts can only be compared piece by piece when both are cut alike.
    public init(_ text: String, titled: Bool? = nil, cut: Int? = nil) {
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

        let below = headings.filter { $0.key >= start }, sorted = below.values.sorted()
        marks = below.keys.sorted().compactMap { line in
            let key = PieceMatch.key(Self.heading(lines[line]))
            return key.isEmpty ? nil : (key, line == start ? 0 : below[line] ?? 0)
        }
        let level = cut ?? sorted.first { level in sorted.count { $0 == level } > 1 } ?? sorted.first ?? Self.paragraphs
        self.cut = level
        var cuts = level < Self.paragraphs ? below.filter { $0.value <= level }.keys.sorted() : []
        if cuts.isEmpty {
            // Paragraphs. A fence with blank lines in it is one.
            let fenced = Self.fenced(lines)
            var isBelowHeading = false
            for index in lines.indices.dropFirst(start) where !Self.isBlank(lines[index]) {
                let isHeading = below[index] != nil
                if index > start, isHeading || (Self.isBlank(lines[index - 1]) && !fenced.contains(index) && !isBelowHeading) { cuts.append(index) }
                isBelowHeading = isHeading
            }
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
    static func fenced(_ lines: [String]) -> Set<Int> {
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
        let same = Dictionary(grouping: note.indices) { note[$0].words }
        for (index, piece) in copy.enumerated() { pair(index, same[piece.words]?.first { free.contains($0) && note[$0].says(piece) }) }
        let headed = Dictionary(grouping: free.sorted()) { note[$0].heading.map(Self.key) ?? "" }
        for (index, piece) in copy.enumerated() where mine[index] == nil {
            guard let key = piece.heading.map(Self.key), !key.isEmpty else { continue }
            pair(index, headed[key]?.first { free.contains($0) })
        }
        let left = free.sorted(), new = copy.indices.filter { mine[$0] == nil }, words = WordIndex(new.isEmpty ? [] : left.map { note[$0].text })
        var pairs: [(likeness: Double, copy: Int, note: Int)] = []
        for index in new {
            for other in words.alike(copy[index].text, atLeast: 0.6) { pairs.append((other.likeness, index, left[other.text])) }
        }
        for one in pairs.sorted(by: { ($1.likeness, $0.copy, $0.note) < ($0.likeness, $1.copy, $1.note) }) where mine[one.copy] == nil && free.contains(one.note) {
            pair(one.copy, one.note)
        }
        self.mine = mine
        moved = Self.outOfOrder(mine)
    }

    /// Two headings with this in common are the same one.
    static func key(_ heading: String) -> String {
        heading.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// All but the longest run that is in the note's order.
    private static func outOfOrder(_ mine: [Int?]) -> Set<Int> {
        let known = mine.indices.compactMap { index in mine[index].map { (index: index, own: $0) } }
        // For each the longest run that ends with it, and the one before it there.
        var length = [Int](repeating: 1, count: known.count), before = [Int?](repeating: nil, count: known.count)
        for this in known.indices {
            for other in 0..<this where known[other].own < known[this].own && length[other] >= length[this] { (length[this], before[this]) = (length[other] + 1, other) }
        }
        var out = Set(known.map(\.index)), at = length.max().flatMap(length.firstIndex)
        while let this = at {
            out.remove(known[this].index)
            at = before[this]
        }
        return out
    }
}
