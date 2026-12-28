import Foundation

/// Which words are in which texts, so that one text can be held against many
/// without reading them all again.
struct WordIndex {
    private var counts: [Int] = []
    private var places: [String: [(text: Int, count: Int)]] = [:]
    /// Every word counts, even in a text of only a few.
    private let all: Bool

    init(_ texts: [String], all: Bool = false) {
        self.all = all
        for (index, text) in texts.enumerated() {
            let bag = Self.bag(text, all: all)
            counts.append(bag.values.reduce(0, +))
            for (word, count) in bag { places[word, default: []].append((index, count)) }
        }
    }

    /// The texts that are at least so much like this one, from 0 to 1, in their
    /// order. A few words say nothing.
    func alike(_ text: String, atLeast least: Double) -> [(text: Int, likeness: Double)] {
        let bag = Self.bag(text, all: all), count = bag.values.reduce(0, +), fewest = all ? 1 : 4
        guard count >= fewest else { return [] }
        var shared = [Int](repeating: 0, count: counts.count)
        for (word, here) in bag {
            for place in places[word] ?? [] { shared[place.text] += min(here, place.count) }
        }
        return shared.indices.compactMap { index in
            guard shared[index] > 0, counts[index] >= fewest else { return nil }
            let likeness = 2 * Double(shared[index]) / Double(count + counts[index])
            return likeness >= least ? (index, likeness) : nil
        }
    }

    /// How many of the words of one text are in the other too, from 0 to 1.
    static func share(of first: String, in second: String) -> Double {
        let one = bag(first, all: true), other = bag(second, all: true)
        let shared = one.reduce(0) { $0 + min($1.value, other[$1.key] ?? 0) }
        return Double(shared) / Double(max(1, one.values.reduce(0, +)))
    }

    /// Every word of a text.
    static func words(of text: String) -> Set<String> { Set(bag(text, all: true).keys) }

    /// Without words such as "the" and "of", which any two pieces share.
    private static func bag(_ text: String, all: Bool = false) -> [String: Int] {
        var out: [String: Int] = [:]
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where all || word.count > 3 || !word.utf8.allSatisfy({ (97...122).contains($0) }) {
            out[String(word), default: 0] += 1
        }
        return out
    }
}

/// A copy beside the note as it is now, all three texts cut alike. A piece on
/// one side is then never only a part of one on the other.
public struct CopyPieces: Sendable {
    public let original, changed, now: NotePieces
    public let cut: Int

    /// `cut` when it was settled before.
    public init(_ file: CopiedFile, beside text: String, cut: Int? = nil) {
        // Still the same kind of note, whatever was done to it since.
        let original = NotePieces(file.original), hasTitle = original.hasTitle
        let changed = NotePieces(file.changed, titled: hasTitle), now = NotePieces(text, titled: hasTitle)
        let level = cut ?? Self.level(original, changed, now)
        func again(_ pieces: NotePieces, _ text: String) -> NotePieces { pieces.cut == level ? pieces : NotePieces(text, titled: hasTitle, cut: level) }
        self.cut = level
        (self.original, self.changed, self.now) = (again(original, file.original), again(changed, file.changed), again(now, text))
    }

    /// Deep enough for each of them, and for a heading that two of them have to
    /// start a piece in both or be in the same piece in both. So too for the
    /// same words under two headings.
    private static func level(_ original: NotePieces, _ changed: NotePieces, _ now: NotePieces) -> Int {
        // A note the person emptied since says nothing about the other two.
        var cut = max(original.cut, changed.cut, now.marks.isEmpty ? 0 : now.cut)
        func deeper() -> Int? {
            let all = [original, changed, now].map { places($0, cut) }
            for one in all {
                for other in all {
                    for (key, here) in one {
                        guard let there = other[key], there.level > cut else { continue }
                        if here.level <= cut || here.pieces.isDisjoint(with: there.pieces) { return there.level }
                    }
                }
            }
            return nil
        }
        while let next = deeper() { cut = next }
        return cut
    }

    /// For each heading, and for the words below one, its level, the highest
    /// where there are more of them, and the headings of the pieces it is in.
    private static func places(_ note: NotePieces, _ cut: Int) -> [String: (level: Int, pieces: Set<String>)] {
        var out: [String: (level: Int, pieces: Set<String>)] = [:], piece = ""
        for mark in note.marks {
            if mark.level <= cut { piece = mark.key }
            for key in [mark.key, mark.body].compactMap({ $0 }) {
                var place = out[key] ?? (mark.level, [])
                place.level = min(place.level, mark.level)
                place.pieces.insert(piece)
                out[key] = place
            }
        }
        return out
    }
}
