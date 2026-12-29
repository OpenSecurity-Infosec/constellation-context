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
    urgent asap someday tbd tba noon midnight tonight small large
    """.split(whereSeparator: \.isWhitespace).map(String.init)).union(days).union(months)

    static let days = Set("monday tuesday wednesday thursday friday saturday sunday mon tue tues wed thu thur thurs fri sat sun".split(separator: " ").map(String.init))
    static let months = Set(DateStyle.months.flatMap { [$0.lowercased(), String($0.lowercased().prefix(3))] } + ["sept"])

    /// A sentence goes on behind these, so what they begin is no name and no
    /// label.
    static let openers = Set("""
    if but and or nor so because since when while until although though as then not yes no we i you they he she it its it's that this these those there which who what where how why please
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    /// Not names either, where a name is expected.
    static let nobody = Set("back everyone everybody someone somebody anyone anybody nobody".split(separator: " ").map(String.init))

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
        return words.contains(where: states.contains) && words.allSatisfy { states.contains($0) || common.contains($0) || $0.utf16.allSatisfy(isDigit) }
    }

    /// Another number of the same thing, as in P2 and P1 or 2h and 3h, or
    /// another person: news about the one it stands with.
    static func isOtherValue(_ old: [UInt16], _ new: [UInt16]) -> Bool {
        func letters(_ units: [UInt16]) -> String { string(units.filter { !isDigit($0) }).lowercased() }
        guard let first = old.first, let first2 = new.first else { return false }
        return first == 0x40 && first2 == 0x40 || isDigit(first) && isDigit(first2) || old.contains(where: isDigit) && new.contains(where: isDigit) && letters(old) == letters(new)
    }

    /// Ticks, crosses, clocks, coloured dots and every emoji.
    static func isStateSign(_ units: [UInt16]) -> Bool {
        string(units).unicodeScalars.contains { scalar in
            [0x1F000...0x1FAFF, 0x2600...0x2793, 0x2795...0x2797, 0x231A...0x231B, 0x23E9...0x23FA, 0x2B1B...0x2B1C, 0x2B50...0x2B55].contains { $0.contains(scalar.value) } || isShape(scalar)
        }
    }

    /// `●`, which is a state or a bullet from another app.
    static func isShape(_ scalar: Unicode.Scalar) -> Bool { (0x25A0...0x25FF).contains(scalar.value) }

    // MARK: - Another ending

    /// Words that change inside.
    private static let forms: [String: Int] = """
    write wrote written writing, run ran, buy bought, person people, man men, woman women, child children, foot feet, tooth teeth, mouse mice, send sent, go goes went gone, take took taken, give gave given,
    get got gotten, make made, do does did done, see saw seen, say said, come came, find found, think thought, bring brought, build built, break broke broken, speak spoke spoken, begin began begun,
    know knew known, meet met, pay paid, leave left, lose lost, keep kept, hold held, tell told, feel felt, sell sold, stand stood, win won, choose chose chosen, drive drove driven, eat ate eaten,
    fall fell fallen, grow grew grown, hear heard, lead led, rise rose risen, sit sat, spend spent, teach taught, throw threw thrown, understand understood, wear wore worn, draw drew drawn, fly flew flown,
    catch caught, forget forgot forgotten, hide hid hidden, show showed shown, steal stole stolen, wake woke woken, is are was were be been, has have had, analysis analyses, basis bases, criterion criteria,
    index indices, appendix appendices, life lives, leaf leaves, half halves, knife knives, shelf shelves, wife wives, thief thieves, good better best, bad worse worst
    """.split(separator: ",").enumerated().reduce(into: [:]) { forms, group in
        for word in group.element.split(whereSeparator: \.isWhitespace) { forms[String(word)] = group.offset }
    }

    /// What a word may be without its ending.
    private static func stems(_ word: String) -> Set<String> {
        var out: Set<String> = [word]
        for ending in ["'s", "\u{2019}s", "s'", "s\u{2019}", "s", "es", "ed", "d", "ing", "er", "est", "ly", "'", "\u{2019}"] where word.hasSuffix(ending) {
            let stem = String(word.dropLast(ending.count))
            guard stem.count > 1 else { continue }
            out.insert(stem)
            guard ["ed", "ing", "er", "est"].contains(ending) else { continue }
            out.insert(stem + "e")
            // "plan" and "planned"
            if let last = stem.last, stem.dropLast().last == last { out.insert(String(stem.dropLast())) }
        }
        for ending in ["ies", "ied", "ier", "iest", "ily"] where word.hasSuffix(ending) && word.count > ending.count + 1 { out.insert(word.dropLast(ending.count) + "y") }
        return out
    }

    /// "client" and "clients", "policy" and "policies", "write" and "wrote":
    /// right in one sentence and wrong in the next.
    static func isOtherEnding(_ one: [UInt16], _ two: [UInt16]) -> Bool {
        let ones = string(one).lowercased().split(whereSeparator: \.isWhitespace).map(String.init), twos = string(two).lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard ones.count == twos.count, ones != twos else { return false }
        return zip(ones, twos).allSatisfy { a, b in
            if a == b { return true }
            if let group = forms[a], group == forms[b] { return true }
            let (short, long) = a.utf16.count < b.utf16.count ? (a, b) : (b, a), rest = Array(long.utf16.dropFirst(short.utf16.count))
            if long.hasPrefix(short), rest.count <= 3, rest.allSatisfy({ isWord($0) && !isDigit($0) || $0 == 0x27 || $0 == 0x2019 }) { return true }
            return !stems(a).isDisjoint(with: stems(b))
        }
    }
}

/// One piece of a line that was replaced by another.
struct WordHunk: Equatable {
    var old: Range<Int>
    var new: Range<Int>
}
