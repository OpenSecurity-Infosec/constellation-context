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
        /// "40 users".
        case count(String)
        /// A number and no more.
        case plain
        /// No number: "a week", "high".
        case word
    }

    var number: String
    var kind: Kind
    /// The word in front of it: "port" of "port 443".
    var before = ""

    /// Whether every amount of `text` is one of `given`.
    static func areBacked(_ text: String, by given: String) -> Bool {
        let want = all(in: text)
        guard !want.isEmpty else { return true }
        let have = all(in: given), stems = Set(FillInAnswer.content(given).map(stem))
        return want.allSatisfy { one in have.contains { one.isBacked(by: $0, stems) } }
    }

    private func isBacked(by other: FillInAmount, _ stems: Set<String>) -> Bool {
        guard number == other.number else { return false }
        switch (kind, other.kind) {
        case (.unit(let mine), .unit(let theirs)): return mine == theirs
        case (.clock(let mine), .clock(let theirs)): return mine == nil || mine == theirs
        case (.clock(nil), .plain): return true
        case (.day(let mine), .day(let theirs)): return mine == nil || theirs == nil || mine == theirs
        case (.day, .plain): return true
        case (.count, .count): return true
        // "How many users?" "Forty."
        case (.count(let noun), .plain): return stems.contains(Self.stem(noun)) || before.count > 2 && before == other.before
        case (.plain, .unit), (.plain, .word): return false
        // "By the 15th" may leave out the month, "room 15" may not come of it.
        case (.plain, .day(let month)): return month == nil || ["the", "den", "dem", "am", "zum"].contains(before)
        case (.plain, _): return true
        case (.word, .word): return true
        default: return false
        }
    }

    static func all(in text: String) -> [FillInAmount] {
        let ns = text as NSString, found = LensGuard.found(text)
        let months = LensGuard.dates(text).filter { LensGuard.isMonth($0.name) }
        func read(_ one: (range: NSRange, value: String), _ before: String) -> FillInAmount {
            let parts = one.value.split(separator: " ").map(String.init), first = parts.first ?? "", rest = Set(parts.dropFirst())
            guard first.contains(where: \.isNumber) else { return FillInAmount(number: one.value, kind: .word) }
            let number = first.hasSuffix(":00") ? String(first.dropLast(3)) : first
            let half = rest.first { ["am", "pm"].contains($0) }, units = rest.subtracting(clocks).subtracting(ordinals)
            if let month = months.first(where: { isBeside($0.range, one.range, number, ns) }), units.isEmpty { return FillInAmount(number: number, kind: .day(month.name)) }
            if !units.isEmpty { return FillInAmount(number: number, kind: .unit(units)) }
            if !rest.isDisjoint(with: clocks) { return FillInAmount(number: number, kind: .clock(half)) }
            if !rest.isDisjoint(with: ordinals) { return FillInAmount(number: number, kind: .day(nil)) }
            let after = ns.substring(from: NSMaxRange(one.range)).prefix(40)
            if after.lowercased().hasPrefix(" o'clock") || after.lowercased().hasPrefix(" o’clock") { return FillInAmount(number: number, kind: .clock(nil)) }
            let noun = after.first?.isWhitespace == true ? after.dropFirst().prefix(while: \.isLetter).lowercased() : ""
            if noun.count > 1, !links.contains(noun) { return FillInAmount(number: number, kind: .count(noun)) }
            // "At 11" is an hour.
            return FillInAmount(number: number, kind: before == "at" && Int(number).map { $0 <= 24 } == true ? .clock(nil) : .plain)
        }
        var out = found.map { one -> FillInAmount in
            let start = max(0, one.range.location - 24), lead = ns.substring(with: NSRange(location: start, length: one.range.location - start))
            let before = String(lead.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).last ?? "")
            var amount = read(one, before)
            amount.before = before
            return amount
        }
        // "Two or three weeks" is two weeks as well.
        for i in out.indices.dropLast().reversed() {
            guard case .unit(let units) = out[i + 1].kind else { continue }
            switch out[i].kind {
            case .plain, .count: break
            default: continue
            }
            let start = NSMaxRange(found[i].range), between = ns.substring(with: NSRange(location: start, length: max(0, found[i + 1].range.location - start)))
            if between.wholeMatch(of: /[,\s]*(?:to|or|and|maybe|perhaps|bis|oder|und|vielleicht|[-–—])(?:\s+(?:maybe|perhaps|vielleicht))?\s*/.ignoresCase()) != nil { out[i].kind = .unit(units) }
        }
        return out
    }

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
