import Foundation

/// A number in a text and what it is a number of. The same digits can be
/// another amount: "after 8pm" doesn't say "8 weeks", nor does "January 11"
/// say "11 weeks". `LensGuard` finds them; it wants the same amounts in the
/// same order, while here a sentence may say less than its source and say it
/// in other words: "until 8" for "nothing before 8pm".
struct FillInAmount: Equatable {
    enum Kind: Equatable {
        /// "two weeks", "$400", "90%".
        case unit(Set<String>)
        /// "8pm", or "eight o'clock" without a half of the day.
        case clock(String?)
        /// "January 11", or "the twenty-second" without a month.
        case day(String?)
        /// "40 users": of `noun`.
        case count
        /// A number and no more.
        case plain
        /// No number: "a week", "high".
        case word
    }

    var number: String
    var kind: Kind
    /// The word in front of it: "port" of "port 443".
    var before = ""
    /// The word behind it. "At 8 every evening" is an hour, "at 8 sites" is not.
    var noun = ""
    /// It is all that a sentence says: "Forty."
    var isAlone = false

    /// Whether every amount of `text` is one of `given`.
    static func areBacked(_ text: String, by given: String) -> Bool {
        let want = all(in: text)
        guard !want.isEmpty else { return true }
        let have = all(in: given), stems = Set(FillInAnswer.content(given).map(stem))
        return want.allSatisfy { one in have.contains { one.isBacked(by: $0, among: have, stems) } }
    }

    private func isBacked(by other: FillInAmount, among all: [FillInAmount], _ stems: Set<String>) -> Bool {
        guard number == other.number else { return false }
        switch (kind, other.kind) {
        case (.unit(let mine), .unit(let theirs)): return mine == theirs
        case (.clock(let mine), .clock(let theirs)): return mine == nil || mine == theirs
        case (.clock(nil), .plain): return true
        // "Until 22" may be a day, "at 22" is none.
        case (.clock(nil), .day(nil)): return noun.isEmpty && !["at", "um"].contains(before)
        case (.day(let mine), .day(let theirs)): return mine == nil || theirs == nil || mine == theirs
        // "Eight" alone is no date.
        case (.day, .plain): return Self.articles.contains(other.before)
        case (.count, .count):
            // "3 users and 40 servers" are not "40 users and 3 servers".
            return isSame(noun, other.noun) || !all.contains { isSame(noun, $0.noun) && $0.number != number }
        // "How many users?" "Forty."
        case (.count, .plain):
            return isSame(noun, other.before) || other.isAlone && stems.contains(Self.stem(noun)) || before.count > 2 && before == other.before && !["and", "the", "for", "with", "und"].contains(before)
        case (.count, .clock), (.clock(nil), .count): return isSame(noun, other.noun)
        case (.plain, .unit), (.plain, .word): return false
        // "By the 15th" may leave out the month, "room 15" may not come of it.
        case (.plain, .day(let month)): return month == nil || Self.articles.contains(before)
        case (.plain, _): return true
        case (.word, .word): return true
        default: return false
        }
    }

    private static let articles: Set<String> = ["the", "den", "dem", "am", "zum"]
    private func isSame(_ word: String, _ other: String) -> Bool { !word.isEmpty && Self.stem(word) == Self.stem(other) }

    static func all(in text: String) -> [FillInAmount] {
        let ns = text as NSString, found = LensGuard.found(text)
        let months = LensGuard.dates(text).filter { LensGuard.isMonth($0.name) }
        func read(_ one: (range: NSRange, value: String), _ before: String) -> FillInAmount {
            let parts = one.value.split(separator: " ").map(String.init), first = parts.first ?? "", rest = Set(parts.dropFirst())
            guard first.contains(where: \.isNumber) else {
                // "A week" is one week. "Every week" is not.
                if ns.substring(with: one.range).prefixMatch(of: /an?\s/.ignoresCase()) != nil, first == "a" { return FillInAmount(number: "1", kind: .unit(rest)) }
                return FillInAmount(number: one.value, kind: .word)
            }
            var number = first.hasSuffix(":00") ? String(first.dropLast(3)) : first
            let half = rest.first { ["am", "pm"].contains($0) }
            var units = rest.subtracting(clocks).subtracting(ordinals)
            // "Twenty thousand" is 20,000.
            for (word, times) in [("thousand", 1_000), ("million", 1_000_000)] as [(String, Decimal)] where units.contains(word) {
                guard let value = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")) else { break }
                number = "\(value * times)"
                units.remove(word)
            }
            if let month = months.first(where: { isBeside($0.range, one.range, number, ns) }), units.isEmpty { return FillInAmount(number: number, kind: .day(month.name)) }
            if !units.isEmpty { return FillInAmount(number: number, kind: .unit(units)) }
            if !rest.isDisjoint(with: clocks) { return FillInAmount(number: number, kind: .clock(half)) }
            if !rest.isDisjoint(with: ordinals) { return FillInAmount(number: number, kind: .day(nil)) }
            let after = ns.substring(from: NSMaxRange(one.range)).prefix(40)
            // Addresses, versions and "/24" count nothing, whatever follows.
            if number.contains(".") || after.first == "/" || one.range.location > 0 && ns.character(at: one.range.location - 1) == 0x2F { return FillInAmount(number: number, kind: .plain) }
            if after.lowercased().hasPrefix(" o'clock") || after.lowercased().hasPrefix(" o’clock") { return FillInAmount(number: number, kind: .clock(nil)) }
            let noun = after.first?.isWhitespace == true ? after.dropFirst().prefix(while: \.isLetter).lowercased() : ""
            let counted = noun.count > 1 && !links.contains(noun) ? noun : ""
            // "At 11" is an hour, and so is "until 8 every evening".
            let isHour = hours.contains(before) && Int(number).map { $0 <= 24 } == true
            return FillInAmount(number: number, kind: isHour ? .clock(nil) : counted.isEmpty ? .plain : .count, noun: counted)
        }
        /// What stands around it, from one end of a sentence to the next.
        func isAlone(_ range: NSRange) -> Bool {
            let ends = CharacterSet(charactersIn: ".?!:;\n")
            let start = ns.rangeOfCharacter(from: ends, options: .backwards, range: NSRange(location: 0, length: range.location))
            let end = ns.rangeOfCharacter(from: ends, range: NSRange(location: NSMaxRange(range), length: ns.length - NSMaxRange(range)))
            let from = start.location == NSNotFound ? 0 : NSMaxRange(start), to = end.location == NSNotFound ? ns.length : end.location
            let around = ns.substring(with: NSRange(location: from, length: range.location - from)) + " " + ns.substring(with: NSRange(location: NSMaxRange(range), length: to - NSMaxRange(range)))
            return around.split { !$0.isLetter }.count < 2
        }
        var out = found.map { one -> FillInAmount in
            let start = max(0, one.range.location - 24), lead = ns.substring(with: NSRange(location: start, length: one.range.location - start))
            let before = String(lead.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).last ?? "")
            var amount = read(one, before)
            amount.before = before
            amount.isAlone = isAlone(one.range)
            return amount
        }
        func between(_ i: Int) -> String {
            let start = NSMaxRange(found[i].range)
            return ns.substring(with: NSRange(location: start, length: max(0, found[i + 1].range.location - start)))
        }
        // "$400 a day" and "3 calls a day" are for every day, not for one.
        for i in out.indices.dropLast() where found[i + 1].value.hasPrefix("a ") && between(i).wholeMatch(of: /\s+(?:\p{L}+\s+)?/) != nil {
            (out[i + 1].number, out[i + 1].kind) = (found[i + 1].value, .word)
        }
        // "January 11 to 22" has two days.
        for i in out.indices.dropLast() {
            guard case .day(let month?) = out[i].kind, [.plain, .clock(nil)].contains(out[i + 1].kind), Int(out[i + 1].number).map({ (1...31).contains($0) }) == true,
                  between(i).wholeMatch(of: /(?:st|nd|rd|th)?\s*(?:to|until|till|through|bis|[-–—])\s*(?:the\s+)?/.ignoresCase()) != nil else { continue }
            out[i + 1].kind = .day(month)
        }
        // "Two or three weeks" is two weeks as well.
        for i in out.indices.dropLast().reversed() {
            guard case .unit(let units) = out[i + 1].kind, [.plain, .count, .clock(nil)].contains(out[i].kind) else { continue }
            let between = between(i)
            if between.wholeMatch(of: /[,\s]*(?:to|or|and|maybe|perhaps|bis|oder|und|vielleicht|[-–—])(?:\s+(?:maybe|perhaps|vielleicht))?\s*/.ignoresCase()) != nil { out[i].kind = .unit(units) }
        }
        return out
    }

    /// What stands in front of an hour.
    private static let hours: Set<String> = ["at", "after", "before", "until", "till", "um", "ab", "bis", "nach", "vor"]
    private static let clocks: Set<String> = ["am", "pm", "o'clock", "uhr"], ordinals: Set<String> = ["th", "st", "nd", "rd"]
    /// What can stand behind a number that counts nothing.
    private static let links: Set<String> = [
        "and", "or", "to", "in", "on", "at", "by", "for", "of", "with", "from", "until", "till", "is", "was", "are", "were", "but", "so", "if", "as", "it", "we", "he", "when", "then", "than", "because", "sharp", "local", "that", "this", "the",
        "und", "oder", "bis", "am", "im", "um", "von", "vor", "nach", "ist", "war", "sind", "aber", "wenn", "dann", "als", "mit", "für", "der", "die", "das", "zu", "auf",
    ]

    /// "January 11", "Jan. 11", "11 January", "the 11th of January".
    private static func isBeside(_ month: NSRange, _ number: NSRange, _ digits: String, _ text: NSString) -> Bool {
        guard let day = Int(digits), (1...31).contains(day) else { return false }
        if NSMaxRange(month) <= number.location {
            return text.substring(with: NSRange(location: NSMaxRange(month), length: number.location - NSMaxRange(month))).wholeMatch(of: /\.?,?\s*(?:the\s+)?/) != nil
        }
        guard NSMaxRange(number) <= month.location else { return false }
        return text.substring(with: NSRange(location: NSMaxRange(number), length: month.location - NSMaxRange(number))).wholeMatch(of: /\.?\s*(?:of\s+)?/) != nil
    }

    private static func stem(_ word: String) -> String { String(word.lowercased().prefix(5)) }
}
