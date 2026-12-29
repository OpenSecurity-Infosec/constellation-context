import Foundation

/// A day as a note says it. The year is often left out.
struct DateValue: Hashable, Sendable {
    var year: Int?
    var month: Int
    var day: Int

    /// Whether there is such a day. 29 February counts without a year.
    var isReal: Bool {
        guard (1...12).contains(month) else { return false }
        let year = year ?? 2024, isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        return (1...[31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]).contains(day)
    }
}

/// The ways of writing a date that are known here.
public enum DateStyle: Hashable, Sendable {
    public enum Year: Hashable, Sendable { case none, short, full }
    /// 3/14, 14/3, 03/14, with or without a year.
    case numbers(monthFirst: Bool, year: Year, isPadded: Bool)
    /// 2026-03-14
    case iso
    /// March 14, Mar 14, 14 March 2026
    case name(monthFirst: Bool, isLong: Bool, hasYear: Bool)

    static let all: [DateStyle] = {
        var out: [DateStyle] = [.iso]
        for monthFirst in [true, false] {
            for year in [Year.none, .short, .full] { for isPadded in [false, true] { out.append(.numbers(monthFirst: monthFirst, year: year, isPadded: isPadded)) } }
            for isLong in [true, false] { for hasYear in [true, false] { out.append(.name(monthFirst: monthFirst, isLong: isLong, hasYear: hasYear)) } }
        }
        return out
    }()

    var hasYear: Bool {
        switch self {
        case .iso: true
        case .numbers(_, let year, _): year != .none
        case .name(_, _, let hasYear): hasYear
        }
    }

    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    private static let short = months.map { String($0.prefix(3)) }

    private static func month(_ word: String, isLong: Bool) -> Int? {
        (isLong ? months : short).firstIndex { $0.caseInsensitiveCompare(word) == .orderedSame }.map { $0 + 1 }
    }

    /// The numbers in it, whether or not there is such a day. A zero in front
    /// is read in every style.
    func read(_ text: String) -> DateValue? {
        func number(_ part: Substring, _ digits: ClosedRange<Int>) -> Int? {
            digits.contains(part.utf8.count) && part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
        }
        switch self {
        case .iso:
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, let year = number(parts[0], 4...4), let month = number(parts[1], 2...2), let day = number(parts[2], 2...2) else { return nil }
            return DateValue(year: year, month: month, day: day)
        case .numbers(let monthFirst, let year, _):
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == (year == .none ? 2 : 3), let one = number(parts[0], 1...2), let two = number(parts[1], 1...2) else { return nil }
            var value = DateValue(year: nil, month: monthFirst ? one : two, day: monthFirst ? two : one)
            if year != .none {
                guard let read = number(parts[2], year == .full ? 4...4 : 2...2) else { return nil }
                value.year = year == .full ? read : 2000 + read
            }
            return value
        case .name(let monthFirst, let isLong, let hasYear):
            var words = text.split(separator: " ", omittingEmptySubsequences: false)
            guard words.count == (hasYear ? 3 : 2) else { return nil }
            var value = DateValue(year: nil, month: 0, day: 0)
            if hasYear {
                guard let year = number(words[2], 4...4) else { return nil }
                value.year = year
                if monthFirst {
                    guard words[1].last == "," else { return nil }
                    words[1].removeLast()
                }
            }
            guard let month = Self.month(String(words[monthFirst ? 0 : 1]), isLong: isLong), let day = number(words[monthFirst ? 1 : 0], 1...2) else { return nil }
            (value.month, value.day) = (month, day)
            return value
        }
    }

    /// Nil when the style asks for a year that isn't known.
    func write(_ date: DateValue) -> String? {
        guard date.isReal, !hasYear || date.year != nil else { return nil }
        let year = date.year ?? 0
        func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
        switch self {
        case .iso: return String(repeating: "0", count: max(0, 4 - "\(year)".count)) + "\(year)-\(two(date.month))-\(two(date.day))"
        case .numbers(let monthFirst, let style, let isPadded):
            let month = isPadded ? two(date.month) : "\(date.month)", day = isPadded ? two(date.day) : "\(date.day)"
            let both = monthFirst ? "\(month)/\(day)" : "\(day)/\(month)"
            guard style != .short || (2000..<2100).contains(year) else { return nil }
            return both + (style == .none ? "" : "/" + (style == .short ? two(year - 2000) : "\(year)"))
        case .name(let monthFirst, let isLong, let hasYear):
            let month = (isLong ? Self.months : Self.short)[date.month - 1]
            return (monthFirst ? "\(month) \(date.day)" : "\(date.day) \(month)") + (hasYear ? (monthFirst ? ", \(year)" : " \(year)") : "")
        }
    }
}

/// Dates written one way are to be written another.
public struct DateRule: Hashable, Sendable {
    public var from: DateStyle
    public var to: DateStyle
    /// The new way doesn't say the year, and both of the person's were this
    /// one. Another year would be lost.
    public var onlyYear: Int?

    enum Answer: Equatable { case text(String), otherYear, noSuchDate, isNoDate }

    func answer(_ text: String) -> Answer {
        guard let date = from.read(text) else { return .isNoDate }
        guard date.isReal else { return .noSuchDate }
        if let onlyYear, date.year != onlyYear { return .otherYear }
        return to.write(date).map(Answer.text) ?? .isNoDate
    }

    /// Every rule that turns the first text into the second.
    static func all(from old: String, to new: String) -> [DateRule] {
        DateStyle.all.flatMap { from -> [DateRule] in
            guard let date = from.read(old), date.isReal else { return [] }
            // A zero in front is read in both, so one of them will do.
            if case .numbers(_, _, true) = from { return [] }
            return DateStyle.all.filter { $0.write(date).map { Array($0.utf8) == Array(new.utf8) } == true }.map {
                DateRule(from: from, to: $0, onlyYear: from.hasYear && !$0.hasYear ? date.year : nil)
            }
        }
    }

    /// The rules both changes allow.
    static func common(_ mine: [DateRule], _ theirs: [DateRule]) -> [DateRule] {
        mine.compactMap { rule in
            guard let other = theirs.first(where: { $0.from == rule.from && $0.to == rule.to }) else { return nil }
            var rule = rule
            if other.onlyYear != rule.onlyYear { rule.onlyYear = nil }
            return rule
        }
    }

    // MARK: - Finding dates

    private static let pattern = {
        let month = "(?:" + DateStyle.months.map { $0 == "May" ? "May" : "\($0.prefix(3))(?:\($0.dropFirst(3)))?" }.joined(separator: "|") + ")"
        return try? NSRegularExpression(pattern: #"\d{4}-\d{2}-\d{2}|\d{1,2}/\d{1,2}(?:/(?:\d{4}|\d{2}))?|\#(month) \d{1,2}(?:, \d{4})?(?!\d)|\d{1,2} \#(month)(?: \d{4})?"#, options: [.caseInsensitive])
    }()

    /// What looks like a date in a line, and isn't part of a longer name.
    static func dates(in units: [UInt16]) -> [Range<Int>] {
        guard let pattern, units.contains(where: TwiceText.isDigit) else { return [] }
        return pattern.matches(in: TwiceText.string(units), range: NSRange(location: 0, length: units.count)).map { $0.range.location..<NSMaxRange($0.range) }
            .filter { TwiceText.name(around: $0, in: units) == $0 }
    }

    /// Two numbers and no year: `3/14`, but also "9/12 passed" and "4/5 stars".
    static func isTwoNumbers(_ units: ArraySlice<UInt16>) -> Bool { units.count { $0 == 0x2F } == 1 }

    /// "we may 3 times", "they march 12 miles": months that are words too.
    static func isSmallWord(_ units: ArraySlice<UInt16>) -> Bool {
        let words = TwiceText.string(units).split(separator: " ")
        return words.count == 2 && words.contains { $0 == "may" || $0 == "march" }
    }

    static func hasSmallMonth(_ units: [UInt16]) -> Bool { units.first { (65...90).contains($0) || (97...122).contains($0) }.map { $0 >= 97 } ?? false }
}

/// Where a date stands in its line. `9/12` is a day of the year or the number
/// of tests that passed, and only its place can tell.
enum DateStand: Hashable {
    case start(isListed: Bool)
    case cell(table: Int, column: Int)
    /// Right behind this word.
    case after(String)

    static func of(_ range: Range<Int>, in units: [UInt16], table: Int?) -> DateStand? {
        // Bold, or in brackets, it stands where it would without them.
        var end = range.lowerBound
        while end > 0, TwiceText.isSpace(units[end - 1]) || "*_(\"\u{201C}".utf16.contains(units[end - 1]) { end -= 1 }
        if let table, end == 0 || units[end - 1] == 0x7C { return .cell(table: table, column: units[..<end].count { $0 == 0x7C }) }
        if TwiceText.head(units) >= end { return .start(isListed: TwiceText.headKind(units).isListed) }
        return TwiceText.isWord(units[end - 1]) ? TwiceText.words(Array(units[..<end])).last.map(DateStand.after) : nil
    }

    /// Behind these a day follows.
    private static let beforeDates = Set(["on", "due", "until", "till", "since"])
    /// Numbers that are said for something else at least as often.
    private static let seldomDates = Set(["1/2", "1/3", "2/3", "1/4", "3/4", "1/8", "3/8", "5/8", "7/8", "4/5", "5/5", "10/10", "24/7"])
    /// Behind these numbers they count something.
    private static let counted = Set("""
    of a an cup cups tsp tbsp teaspoon teaspoons tablespoon tablespoons oz ounce ounces lb lbs pound pounds g kg ml l liter liters litre litres pint pints inch inches mile miles
    hour hours day days week weeks month months year years page pages point points star stars passed failed done complete completed percent times
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// What was done to the things that were counted: "7/9 hosts scanned".
    private static let outcomes = Set("""
    pass passes passing passed fail fails failing failed done scanned patched fixed finished tested covered left remaining missing open closed ok green red ready down up
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// These have a number of their own: "Room 5 March meeting".
    private static let numbered = Set("""
    room page item step no number version chapter section part team group phase week day level floor gate suite bay table lot unit building line route bus box question task ticket sprint
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let before = try? NSRegularExpression(pattern: #"(?<![\w/.:\-])(\d{1,2})(?:st|nd|rd|th)?(?:\s*[-\x{2013}\x{2014},&/+]\s*(?:and\s+|or\s+)?|\s+(?:to|and|or|until|till)\s+)$"#, options: [.caseInsensitive])
    private static let behind = try? NSRegularExpression(pattern: #"^(?:\s*[-\x{2013}\x{2014},&/+]\s*(?:and\s+|or\s+)?|\s+(?:to|and|or|until|till)\s+)(\d{1,2})(?:st|nd|rd|th)?(?![\w/:]|[.\-]\w)"#, options: [.caseInsensitive])
    private static let year = try? NSRegularExpression(pattern: #"^,?\s*(?:\d{4}|['\x{2019}]\d{2})(?!\d)"#)

    /// More belongs to it than was found: the other days of "14–16 March", or
    /// a year that is written in another way. Changed alone it would be cut
    /// off from them.
    static func isPart(_ range: Range<Int>, in units: [UInt16], besides dates: [Range<Int>]) -> Bool {
        func number(_ pattern: NSRegularExpression?, _ part: Range<Int>) -> Bool {
            guard let found = pattern?.firstMatch(in: TwiceText.string(units[part]), range: NSRange(location: 0, length: part.count)) else { return false }
            guard found.numberOfRanges > 1 else { return true }
            let place = part.lowerBound + found.range(at: 1).location
            return !dates.contains { $0.contains(place) }
        }
        if number(before, 0..<range.lowerBound) || number(behind, range.upperBound..<units.count) || number(year, range.upperBound..<units.count) { return true }
        guard TwiceText.isDigit(units[range.lowerBound]), units[range].contains(0x20), units[..<range.lowerBound].last.map(TwiceText.isSpace) == true else { return false }
        return TwiceText.words(Array(units[..<range.lowerBound])).last.map(numbered.contains) ?? false
    }

    /// - Parameters:
    ///   - stands: where the person's own two stand.
    ///   - last: where the date before it in this line ends.
    static func isDate(_ range: Range<Int>, in units: [UInt16], table: Int?, like stands: Set<DateStand>, after last: Int?) -> Bool {
        let words = TwiceText.words(Array(units[range.upperBound...].prefix(60))), next = words.first ?? ""
        let isNextRight = units[range.upperBound...].prefix { TwiceText.isSpace($0) }.count > 0 && units[range.upperBound...].first { !TwiceText.isSpace($0) }.map(TwiceText.isWord) ?? false
        if isNextRight {
            if counted.contains(next) || ["scanned", "patched", "fixed", "tested", "covered"].contains(next) { return false }
            if words.count > 1, next.hasSuffix("s"), !next.hasSuffix("ss"), outcomes.contains(words[1]) || words[1].count > 4 && words[1].hasSuffix("ed") { return false }
        }
        // "3/14 to 3/20", "4/2 or 4/9"
        if let last, last <= range.lowerBound {
            let between = TwiceText.string(units[last..<range.lowerBound]).lowercased().split { " ,\u{A0}".contains($0) }
            if between.count <= 1, ["", "to", "and", "or", "until", "till", "-", "\u{2013}", "\u{2014}", "&"].contains(between.first ?? "") { return true }
        }
        guard let stand = of(range, in: units, table: table) else { return false }
        let isSeldom = seldomDates.contains(TwiceText.string(units[range]))
        if case .after(let word) = stand, TwiceText.days.contains(word) || beforeDates.contains(word) || word == "by" && !isSeldom { return true }
        guard stands.contains(stand) else { return false }
        return switch stand {
        case .cell: true
        case .start: !["10/10", "24/7"].contains(TwiceText.string(units[range]))
        case .after: !isSeldom
        }
    }
}
