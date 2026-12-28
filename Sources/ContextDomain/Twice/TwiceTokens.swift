import Foundation

/// Words, spaces and single signs of one line, in UTF-16.
struct TwiceTokens {
    let units: [UInt16]
    let ranges: [Range<Int>]

    init(_ units: [UInt16]) {
        self.units = units
        var out: [Range<Int>] = [], at = 0
        while at < units.count {
            var end = at + 1
            if TwiceText.isWord(units, at) { while end < units.count, TwiceText.isWord(units, end) { end += 1 } }
            out.append(at..<end)
            at = end
        }
        ranges = out
    }

    var count: Int { ranges.count }
    subscript(_ index: Int) -> [UInt16] { Array(units[ranges[index]]) }
    var all: [[UInt16]] { ranges.map { Array(units[$0]) } }
}

enum TwiceText {
    static let space: UInt16 = 0x20

    static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0xA0 }
    static func isDigit(_ unit: UInt16) -> Bool { (48...57).contains(unit) }

    /// A letter or a digit of any script, or half of a sign that needs two.
    static func isWord(_ units: [UInt16], _ index: Int) -> Bool { isWord(units[index]) }

    static func isWord(_ unit: UInt16) -> Bool {
        if unit < 0x80 { return isDigit(unit) || (65...90).contains(unit) || (97...122).contains(unit) }
        guard let scalar = Unicode.Scalar(unit) else { return true }
        // The one that joins emoji to one sign.
        return unit == 0x200D || CharacterSet.alphanumerics.contains(scalar)
    }

    static func string(_ units: some Sequence<UInt16>) -> String { String(decoding: Array(units), as: UTF16.self) }

    /// Signs that can stand inside a name: `client_id`, `client.com`, `3/14`.
    private static let joiners = Set("_-./@#\\:'\u{2019}&+".utf16)
    /// These two belong to the word they stand in front of.
    private static let leaders = Set("@#".utf16)

    /// The whole name around a part of a line. A word is by itself when that
    /// is the word. `client’s` is the word and an ending, and counts as such.
    static func name(around range: Range<Int>, in units: [UInt16]) -> Range<Int> {
        var low = range.lowerBound, high = range.upperBound
        func isEnding(_ at: Int) -> Bool {
            guard at + 1 < units.count, units[at] == 0x27 || units[at] == 0x2019, units[at + 1] == 0x73 else { return false }
            return at + 2 >= units.count || !isWord(units[at + 2])
        }
        while true {
            if low > 0, isWord(units[low - 1]) { low -= 1; continue }
            if low > 1, joiners.contains(units[low - 1]), isWord(units[low - 2]) { low -= 2; continue }
            if low > 0, leaders.contains(units[low - 1]) { low -= 1; continue }
            break
        }
        while true {
            if high < units.count, isWord(units[high]) { high += 1; continue }
            if high + 1 < units.count, joiners.contains(units[high]), isWord(units[high + 1]), !isEnding(high) { high += 2; continue }
            break
        }
        return low..<high
    }

    /// Where the words of a line differ, as pieces of both, and nothing in
    /// between that is the same.
    static func difference(_ old: TwiceTokens, _ new: TwiceTokens) -> [WordHunk] {
        let steps = new.all.difference(from: old.all)
        var removed = Set<Int>(), inserted = Set<Int>()
        for step in steps {
            switch step {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        func start(_ tokens: TwiceTokens, _ index: Int) -> Int { index < tokens.count ? tokens.ranges[index].lowerBound : tokens.units.count }
        var out: [WordHunk] = [], i = 0, j = 0
        while i < old.count || j < new.count {
            let from = (i, j)
            while removed.contains(i) || inserted.contains(j) {
                if removed.contains(i) { i += 1 } else { j += 1 }
            }
            if from != (i, j) {
                out.append(WordHunk(old: start(old, from.0)..<start(old, i), new: start(new, from.1)..<start(new, j)))
            } else {
                i += 1
                j += 1
            }
        }
        return out
    }

    // MARK: - What is too common, or says how things stand

    /// Changing one of these twice says nothing about the others: "their" is
    /// right in some places and wrong in others.
    static let common = Set("""
    a an the and or but nor so yet if then than as at by for from in into of off on onto out over to up upon with within without about above after again against all also am any are
    be because been before being below between both can cannot could did do does doing done down during each either else ever every few further get gets got had has have having he her here hers
    him his how however i is it its just least less let like made make makes many may me might more most much must my near neither never next no none not now one once only other others our ours
    own per quite rather really said same say says see seen she should since some still such take than that their theirs them there these they they're this those though through thus till too
    two three under until us use used very was we well went were what when where whether which while who whom whose why will would you your yours you're first second last new old good bad
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Changing one of these twice is news about two things and not about all
    /// the others.
    static let states = Set("""
    open opened closed close done todo doing pending yes no true false high medium low critical severe info informational draft final on off new fixed fixing blocked active inactive paid unpaid
    sent unsent ready wip ok okay pass passed fail failed started finished complete completed incomplete cancelled canceled confirmed unconfirmed accepted rejected approved waiting progress
    scheduled planned late overdue read unread resolved unresolved won lost red amber yellow green never now today tomorrow yesterday
    monday tuesday wednesday thursday friday saturday sunday mon tue wed thu thurs fri sat sun
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func words(_ units: [UInt16]) -> [String] {
        let tokens = TwiceTokens(units)
        return tokens.ranges.filter { isWord(units[$0.lowerBound]) }.map { string(units[$0]).lowercased() }
    }

    /// Whether finding these words again means the same thing was meant.
    static func isTelling(_ units: [UInt16]) -> Bool {
        let words = words(units)
        guard words.contains(where: { $0.count > 1 && !common.contains($0) && $0.contains(where: \.isLetter) }) else { return false }
        return !isState(units)
    }

    static func isState(_ units: [UInt16]) -> Bool {
        let words = words(units)
        return !words.isEmpty && words.allSatisfy { states.contains($0) || common.contains($0) } && words.contains(where: states.contains)
    }
}

/// One piece of a line that was replaced by another.
struct WordHunk: Equatable {
    var old: Range<Int>
    var new: Range<Int>
}
