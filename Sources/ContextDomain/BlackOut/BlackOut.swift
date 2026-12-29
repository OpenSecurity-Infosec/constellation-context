import Foundation

/// Blacks out passwords, keys and tokens in words on their way to an AI.
///
/// It knows common shapes, and the value where a sentence says plainly which
/// word it is: "the wifi password is sunflower". So it is a safety net and not a
/// promise. It is never used on the person's own screen, on ⌘C or on anything in
/// the vault.
///
/// Most texts have to come back whole, a note to tidy say. So only the value
/// goes, no line does, and what is not clear stays: "the password is ready".
///
/// Call it on a whole text, before the text is cut into pages: half a key
/// looks like nothing.
public enum BlackOut {
    /// The same for every secret, so it tells nothing about any of them.
    public static let mark = "[blacked out]"

    public static func cover(_ text: String) -> Covered { cover([text])[0] }

    /// For texts that go to an AI together, such as what it is told and the page:
    /// a value that one of them names is hidden in all of them. So is `more`,
    /// which `BlackOutNames` heard in texts that were covered before.
    public static func cover(_ texts: [String], hiding more: [String] = []) -> [Covered] {
        let looks = texts.map(Look.init), values = looks.flatMap(\.values)
        BlackOutNames.current?.add(values)
        return looks.map { $0.covered(with: values + more) }
    }

    /// Only `values`, in a text that was covered by itself already.
    public static func hide(_ values: [String], in text: String) -> Covered {
        guard !values.isEmpty else { return Covered(text: text, spots: []) }
        return cover(Array(text.utf8), places(of: values, in: text), text)
    }

    private static func places(of values: [String], in text: String) -> [Range<Int>] {
        let found = SecretValues(values).found(in: text), counts = Dictionary(found.map { ($0.letters, 1) }, uniquingKeysWith: +)
        // A word that a text is full of is hidden beside its name only.
        return found.filter { one in counts[one.letters, default: 0] < 10 || !one.letters.allSatisfy { $0 > 57 } }.map(\.place)
    }

    /// Without what sentences say, for a rule that asks about a single word:
    /// "the password is" makes a secret of any.
    public static func coverShapes(_ text: String) -> Covered {
        var copy = text
        let bytes = Array(text.utf8)
        return cover(bytes, copy.withUTF8 { SecretScanner.scan($0) }, text)
    }

    /// One text and what was found in it.
    private struct Look {
        let text: String, bytes: [UInt8]
        /// What is a secret where it stands.
        let own: [Range<Int>]
        /// And what is one wherever it stands.
        let values: [String]

        init(_ text: String) {
            var copy = text
            let shapes = copy.withUTF8 { SecretScanner.scan($0) }
            (self.text, bytes) = (text, Array(text.utf8))
            let said = SecretSaid(in: bytes, shapes: shapes)
            own = said.places.isEmpty ? shapes : said.places + shapes
            values = said.values + SecretSaid.labelled(shapes, bytes)
        }

        func covered(with values: [String]) -> Covered {
            cover(bytes, values.isEmpty ? own : own + places(of: values, in: text), text)
        }
    }

    private static func cover(_ bytes: [UInt8], _ found: [Range<Int>], _ text: String) -> Covered {
        guard !found.isEmpty else { return Covered(text: text, spots: []) }
        var places: [Range<Int>] = []
        for range in found.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = places.last, range.lowerBound < last.upperBound { places[places.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound) } else { places.append(range) }
        }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var spots: [Covered.Spot] = []
        var at = 0
        for range in places {
            out.append(contentsOf: bytes[at..<range.lowerBound])
            let start = out.count
            out.append(contentsOf: mark.utf8)
            spots.append(Covered.Spot(source: range, covered: start..<out.count, secret: number(of: bytes[range])))
            at = range.upperBound
        }
        out.append(contentsOf: bytes[at...])
        return Covered(text: String(decoding: out, as: UTF8.self), spots: spots)
    }

    /// A value whose label stands apart from it, such as a column's name.
    /// Nil when the label doesn't name a secret or the value is plain words.
    public static func cover(value: String, label: String) -> Covered? {
        guard SecretScanner.isSecret(value: value, label: label) else { return nil }
        let bytes = Array(value.utf8)
        return Covered(text: mark, spots: [Covered.Spot(source: 0..<bytes.count, covered: 0..<mark.utf8.count, secret: number(of: bytes[...]))])
    }

    /// "Sunflower" and "sunflower" are one.
    private static func number(of secret: some Sequence<UInt8>) -> Int {
        var hasher = Hasher()
        for byte in secret { hasher.combine((65...90).contains(byte) ? byte | 0x20 : byte) }
        return hasher.finalize()
    }

    /// True when text an AI sends back holds the mark. Writing it to a note
    /// would put the mark where the person's password was, and looking for it
    /// finds nothing, so every tool that writes or matches text refuses it.
    public static func holdsMark(_ text: String) -> Bool {
        // Letters that only look alike, and spaces, lines, dashes and
        // underscores make no difference. The brackets are part of the mark:
        // "the windows were blacked out" is prose, "[blacked-out]" is not.
        let plain = SecretScanner.plain(text).filter { $0 != 92 && $0 != 32 && $0 != 45 && $0 != 95 && !(9...13).contains($0) }
        return String(String(decoding: plain, as: UTF8.self).lowercased().map { alike[$0] ?? $0 }).contains(plainMark)
    }

    /// Greek and Cyrillic letters that look like those of the mark.
    private static let alike = Dictionary(uniqueKeysWithValues: zip("аαсϲеεкκоοօԁтτυвβьӏι", "aacceekkooodttubbbll"))
    private static let plainMark = mark.replacingOccurrences(of: " ", with: "")

    /// Drops the start of a mark that was cut off at the end of `text`.
    public static func withoutCutMark(_ text: Substring) -> Substring {
        for count in (2..<mark.count).reversed() where text.hasSuffix(mark.prefix(count)) { return text.dropLast(count) }
        return text
    }

    /// What to tell an AI that sent the mark back.
    public static let markRefusal =
        "The text holds \(mark), which stands for a password or key Context didn't show you. "
        + "Nothing was changed. Leave that part out, or work on the words around it, and try again."

    /// "2 passwords or keys were blacked out." Nil for none.
    public static func line(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "1 password or key was blacked out."
        default: "\(count) passwords or keys were blacked out."
        }
    }

    /// What to say of a picture whose words nobody could read.
    public static let uncheckedPictures = "Context can't read the words in pictures of this kind yet, so it did not check them for passwords."
}

/// A text with its secrets blacked out.
public struct Covered: Sendable, Equatable {
    public struct Spot: Sendable, Equatable {
        /// UTF-8 offsets in the text that came in.
        public let source: Range<Int>
        /// UTF-8 offsets of the mark in `text`.
        public let covered: Range<Int>
        /// Tells two secrets apart without holding either. It differs on
        /// every launch, so it is of no use to anyone else.
        let secret: Int
    }

    public let text: String
    public let spots: [Spot]

    /// Which secrets were covered. One that is there twice counts once.
    public var secrets: Set<Int> { Set(spots.map(\.secret)) }
    public var count: Int { secrets.count }

    /// One page of the covered text.
    public struct Page: Sendable, Equatable {
        public let text: String
        /// Where it is in the text that came in, as UTF-8 offsets.
        public let source: Range<Int>
        public let secrets: Set<Int>
    }

    /// At least one page, of at most `characters` each. Joined, they are
    /// `text`. A mark is never cut in two.
    public func pages(characters: Int) -> [Page] {
        var pages: [Page] = []
        var start = text.startIndex, offset = 0, next = 0
        repeat {
            var end = text.index(start, offsetBy: characters, limitedBy: text.endIndex) ?? text.endIndex
            var stop = offset + text.utf8.distance(from: start, to: end)
            var last = next
            while last < spots.count, spots[last].covered.lowerBound < stop { last += 1 }
            if last > next, spots[last - 1].covered.upperBound > stop, spots[last - 1].covered.lowerBound > offset {
                last -= 1
                stop = spots[last].covered.lowerBound
                end = text.utf8.index(start, offsetBy: stop - offset)
            }
            pages.append(Page(
                text: String(text[start..<end]), source: source(offset)..<source(stop),
                secrets: Set(spots[next..<last].map(\.secret))))
            (start, offset, next) = (end, stop, last)
        } while start < text.endIndex
        return pages
    }

    /// Where an offset in `text` was in the text that came in.
    private func source(_ offset: Int) -> Int {
        var low = 0, high = spots.count
        while low < high {
            let middle = (low + high) / 2
            if spots[middle].covered.upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        if low < spots.count, spots[low].covered.lowerBound < offset { return spots[low].source.upperBound }
        guard low > 0 else { return offset }
        return offset - spots[low - 1].covered.upperBound + spots[low - 1].source.upperBound
    }
}

/// Counts what was blacked out while one answer was made, however deep in the
/// work it happened. The answer then says the number once.
public final class BlackOutTally: @unchecked Sendable {
    @TaskLocal public static var current: BlackOutTally?

    private let lock = NSLock()
    private var secrets: Set<Int> = []

    public init() {}

    public func add(_ more: Set<Int>) { lock.withLock { secrets.formUnion(more) } }
    public var count: Int { lock.withLock { secrets.count } }
}

/// What texts call a password while they are read one after the other. They go to
/// an AI together, so what one of them names is hidden in the others too. It
/// holds the words themselves: they are never sent, shown or written down.
public final class BlackOutNames: @unchecked Sendable {
    @TaskLocal public static var current: BlackOutNames?

    private let lock = NSLock()
    private var all: Set<String> = []

    public init() {}

    func add(_ more: [String]) { if !more.isEmpty { lock.withLock { all.formUnion(more) } } }
    public var values: [String] { lock.withLock { all.sorted() } }
}

/// Words that something keeps to hide them later. They don't print with it, so
/// they can't end up in a log or a failure message.
public struct UnsentWords: Sendable, Equatable, ExpressibleByArrayLiteral, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let words: [String]

    public init(_ words: [String]) { self.words = words }
    public init(arrayLiteral words: String...) { self.words = words }

    public var description: String { "\(words.count) unsent" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The words of a file, blacked out across all its passages at once, because
/// a label and its password are often on two lines, and so in two passages.
public struct CoveredPassages: Sendable {
    /// In the same order and with the same ids as those that came in.
    public let passages: [Passage]
    /// The words of each, and where its marks are.
    public let texts: [Covered]
    /// The secrets each passage holds, or an empty set.
    public var secrets: [Set<Int>] { texts.map(\.secrets) }

    /// - Parameter passages: what is left after the person's own marks.
    public init(_ passages: [Passage]) {
        var joined = "", starts: [Int] = []
        for passage in passages {
            if !joined.isEmpty, joined.utf8.last != UInt8(ascii: "\n") { joined += "\n" }
            starts.append(joined.utf8.count)
            joined += passage.text
        }
        let spots = BlackOut.cover(joined).spots
        var covered: [Passage] = [], texts: [Covered] = []
        var next = 0
        for (passage, start) in zip(passages, starts) {
            let bytes = Array(passage.text.utf8), end = start + bytes.count
            while next < spots.count, spots[next].source.upperBound <= start { next += 1 }
            var out: [UInt8] = [], here: [Covered.Spot] = [], at = 0, index = next
            while index < spots.count, spots[index].source.lowerBound < end {
                let from = max(0, spots[index].source.lowerBound - start), to = min(bytes.count, spots[index].source.upperBound - start)
                out += bytes[at..<from]
                here.append(Covered.Spot(source: from..<to, covered: out.count..<out.count + BlackOut.mark.utf8.count, secret: spots[index].secret))
                out += Array(BlackOut.mark.utf8)
                // A blank line after the secret still parts two paragraphs.
                if to == bytes.count { out += bytes[from..<to].reversed().prefix { $0 == 10 || $0 == 13 }.reversed() }
                at = to
                index += 1
            }
            out += bytes[at...]
            let text = here.isEmpty ? passage.text : String(decoding: out, as: UTF8.self)
            texts.append(Covered(text: text, spots: here))
            covered.append(here.isEmpty ? passage : Passage(
                id: passage.id, text: text, place: passage.place, areas: passage.areas))
        }
        self.passages = covered
        self.texts = texts
    }

    /// What to paint over in a picture. Nil if a secret has no known place:
    /// then no picture can be sent.
    public var areasToCover: [PassageArea]? {
        let marked = zip(passages, secrets).filter { !$1.isEmpty }.map(\.0)
        guard marked.allSatisfy({ !$0.areas.isEmpty }) else { return nil }
        return marked.flatMap(\.areas)
    }
}
