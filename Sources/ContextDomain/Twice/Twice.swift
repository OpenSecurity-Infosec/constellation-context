import Foundation

/// "Do it twice": when someone has made the same kind of change twice by hand,
/// the rest of it is worked out here, without a model. Pure: lines of text go
/// in, an offer comes out, and nothing is changed.
///
/// It is shy on purpose. A rule is only used when it gives, letter by letter,
/// what the person typed in each of the places it was learned from. A place
/// where it could mean two things is left for the person, with a word about
/// why. When in doubt there is no offer at all.
///
/// Places are UTF-16 and count from the start of the page.

/// One line the person changed by hand.
public struct LineChange: Equatable, Sendable {
    /// Where the line starts in the page as it is now.
    public var start: Int
    /// What it said before the person came to it, and what it says now.
    /// Without the line break.
    public var before: [UInt16]
    public var after: [UInt16]

    public init(start: Int, before: [UInt16], after: [UInt16]) {
        (self.start, self.before, self.after) = (start, before, after)
    }

    public init(start: Int, before: String, after: String) {
        self.init(start: start, before: Array(before.utf16), after: Array(after.utf16))
    }

    public var range: NSRange { NSRange(location: start, length: after.count) }
}

/// What the page would say if the person said yes. Everything in it is by
/// place, from the top.
public struct TwiceOffer: Equatable, Sendable {
    /// What the person did already.
    public struct Done: Equatable, Sendable {
        /// The new words, or the whole line.
        public var range: NSRange
        public var old: String
    }

    /// What would be done.
    public struct Place: Equatable, Sendable {
        public var range: NSRange
        public var old: String
        public var new: String
    }

    /// Looks like the others, but it isn't clear what the person would want.
    public struct Unsure: Equatable, Sendable {
        public var range: NSRange
        public var why: Why
    }

    public enum Why: String, Equatable, Sendable {
        case inCode, inLink, inProperties, otherCase, partOfName, noSuchDate, maybeFraction, otherYear, twoWays, otherShape
    }

    public var rule: TwiceRule
    public var done: [Done]
    public var places: [Place]
    public var unsure: [Unsure]
}

/// What the two changes have in common.
public enum TwiceRule: Hashable, Sendable {
    /// These words became those.
    case words(old: [UInt16], new: [UInt16])
    /// The same marks were put round this word, or round words of one kind.
    case mark(open: [UInt16], close: [UInt16], round: Marked)
    /// Dates written one way were written another. More than one when the two
    /// changes don't say which it is: then all of them have to agree.
    case dates([DateRule])
    /// Lines of one shape got another shape.
    case lines(LineRule)

    public enum Marked: Hashable, Sendable {
        case word([UInt16])
        case kind(WordKind)
    }

    /// Whole lines change, not words in them.
    public var isAboutLines: Bool { if case .lines = self { true } else { false } }

    /// What "Not now" is remembered by. All dates are one pattern: someone who
    /// doesn't want the others written out doesn't want it said another way.
    public var key: String {
        func text(_ units: [UInt16]) -> String { String(decoding: units, as: UTF16.self) }
        switch self {
        case .words(let old, let new): return "words\u{0}\(text(old))\u{0}\(text(new))"
        case .mark(let open, _, .word(let word)): return "mark\u{0}\(text(open))\u{0}\(text(word))"
        case .mark(let open, _, .kind(let kind)): return "mark\u{0}\(text(open))\u{0}\u{0}\(kind.rawValue)"
        case .dates: return "dates"
        case .lines(let rule): return "lines\u{0}\(rule.key)"
        }
    }
}

public enum Twice {
    /// Fewer than this are quicker done by hand.
    public static let fewest = 2
    /// More than this nobody looks through.
    public static let most = 5_000

    /// How much of a line is its mark: "- ", "1. ", "- [ ] " or "## ", with
    /// the spaces before it.
    public static func headLength(of line: String) -> Int { TwiceText.head(Array(line.utf16)) }

    /// The rules that explain the newest of these changes and one before it,
    /// the best first. `changes` has the newest first. Costs nothing to speak
    /// of, so it is asked before the page is looked at.
    public static func rules(in changes: [LineChange]) -> [TwiceRule] {
        guard let newest = changes.first else { return [] }
        let others = changes.dropFirst().filter { $0.before != $0.after }
        var found: [TwiceRule] = []
        func add(_ rule: TwiceRule?) { if let rule, !found.contains(rule) { found.append(rule) } }
        let mine = WordChanges(newest), theirs = others.map(WordChanges.init)
        // What says all that was done in both lines comes first, then a new
        // shape for the line, then one of several things done in it.
        for other in theirs { add(mine.rule(with: other, all: true)) }
        for other in others { LineRule.learn(from: newest, other).map { add(.lines($0)) } }
        for other in theirs { add(mine.rule(with: other, all: false)) }
        add(mine.ruleWithin())
        return found
    }

    /// The places on the page a rule fits, or nil when it isn't worth saying.
    public static func offer(_ rule: TwiceRule, after changes: [LineChange], in page: String) -> TwiceOffer? {
        offer(rule, after: changes, in: TwicePage(page))
    }

    public static func offer(_ rule: TwiceRule, after changes: [LineChange], in page: TwicePage) -> TwiceOffer? {
        guard let newest = changes.first else { return nil }
        // Only lines that still say what the person wrote there.
        let changes = changes.filter { page.says($0.after, at: $0.range) }
        guard changes.first == newest else { return nil }
        let found: TwiceOffer? = switch rule {
        case .words, .mark, .dates: WordFinder(rule: rule, page: page).offer(changes)
        case .lines(let lines): lines.offer(changes, in: page)
        }
        guard let found, found.done.count >= 2, found.places.count >= fewest, found.places.count <= most else { return nil }
        return found
    }
}
