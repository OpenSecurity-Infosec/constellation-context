import Foundation

/// The page as it is now, by lines, with the parts that are not plain words:
/// code, addresses, links and the properties at the top.
public final class TwicePage {
    struct Line {
        /// Without its line break.
        var range: Range<Int>
        var isFenced = false, isProperty = false
        /// Code in an item of a list: the list goes on behind it.
        var isInItem = false
        /// Code by its four spaces, after an empty line and outside a list.
        var isIndented = false
        var isHeading = false, isBlank = false
        /// The number of the first line of the table it is a row of.
        var table: Int?
        var isPlain: Bool { !isFenced && !isProperty && !isIndented }
    }

    enum Zone { case code, link, properties }

    let units: [UInt16]
    let text: NSString
    let lines: [Line]
    let effort = TwiceEffort()
    private var zones: [Int: [(range: Range<Int>, zone: Zone)]] = [:]

    public init(_ page: String) {
        units = Array(page.utf16)
        text = page as NSString
        lines = Self.lines(units, properties: CanvasTypography.propertiesRange(in: page as NSString).map(NSMaxRange) ?? 0)
    }

    func says(_ words: [UInt16], at range: NSRange) -> Bool {
        range.location >= 0 && NSMaxRange(range) <= units.count && units[range.location..<NSMaxRange(range)].elementsEqual(words)
    }

    func string(_ range: Range<Int>) -> String { TwiceText.string(units[range]) }

    /// The number of the line a place is in.
    func line(at place: Int) -> Int {
        var low = 0, high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].range.lowerBound <= place { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// What a part of the page is, when it is more than words.
    func zone(of range: Range<Int>) -> Zone? {
        let number = line(at: range.lowerBound)
        if lines[number].isProperty { return .properties }
        if lines[number].isFenced || lines[number].isIndented { return .code }
        let known = zones[number] ?? inside(lines[number].range)
        zones[number] = known
        return known.first { $0.range.overlaps(range) }?.zone
    }

    /// Whether a place is in the words of a link, or only of a picture's: one
    /// link in another is no link any more, and a picture's words are plain.
    func isInLink(_ range: Range<Int>, onlyPictures: Bool = false) -> Bool {
        let line = lines[line(at: range.lowerBound)].range, words = Array(units[line])
        guard words.contains(0x5B) else { return false }
        return (Self.zones(words, links: Self.wholeLinks).map(\.range) + named(in: words)).contains { link in
            (line.lowerBound + link.lowerBound..<line.lowerBound + link.upperBound).overlaps(range) && (!onlyPictures || words[link.lowerBound] == 0x21)
        }
    }

    /// The names `[name]: address` gives an address to.
    private lazy var names: Set<String> = lines.reduce(into: []) { names, line in
        guard line.isPlain, units[line.range].first(where: { !TwiceText.isSpace($0) && $0 != 0x3E }) == 0x5B else { return }
        let words = string(line.range)
        guard let found = Self.definition?.firstMatch(in: words, range: NSRange(location: 0, length: line.range.count)) else { return }
        names.insert(Self.name((words as NSString).substring(with: found.range(at: 1))))
    }

    private static func name(_ words: String) -> String { words.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// `[name]` by itself is a link when the page says where it goes.
    private func named(in line: [UInt16]) -> [Range<Int>] {
        guard line.contains(0x5B), !names.isEmpty else { return [] }
        let words = TwiceText.string(line)
        return (Self.shortLink?.matches(in: words, range: NSRange(location: 0, length: line.count)) ?? []).compactMap {
            names.contains(Self.name((words as NSString).substring(with: $0.range(at: 1)))) ? $0.range.location..<NSMaxRange($0.range) : nil
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }
    /// Its own name, at the end of a block, and a note's number: other places
    /// find it by that name.
    private static let ends = [#"\[\^[^\[\]\s]+\]"#, #"(?:(?<=\s)|^)\^[A-Za-z0-9\-]+(?=\s*$)"#, #"^[ \t>]*\[[^\]\n]+\]:.*"#]
    private static let links = ([#"!?\[\[[^\[\]\n]*+\]\]"#, #"\]\([^()\n]*+(?:\([^()\n]*+\)[^()\n]*+)*+\)"#, #"\]\[[^\[\]\n]*+\]"#, #"[A-Za-z][A-Za-z0-9+.\-]{0,20}+://[^\s<>"]+"#] + ends).map(regex)
    private static let definition = regex(#"^[ \t>]*\[([^\]\n]+)\]:"#), shortLink = regex(#"(?<!\])\[([^\[\]\n]++)\](?:\[\])?(?![\[(])"#)

    private static let tag = regex(#"</?[A-Za-z][A-Za-z0-9\-]*+(?:\s[^<>\n]*+)?/?>"#)
    private static let math = regex(#"\$\$[^$\n]++\$\$|(?<![\\$])\$(?=[^\s$])[^$\n]*+(?<=\S)\$(?![\d$])"#)
    /// `client:: Halden` is a field with a name, and `📅 2026-04-01` a task's
    /// day: other apps read them by these letters.
    private static let field = regex(#"(?:^[ \t>]*(?:[-*+][ \t]+)?(?:\[.\][ \t]+)?|[\[(])\w[\w \-]*+::(?:[ \t]*\d{4}-\d{2}-\d{2})?"#)
    private static let taskDay = regex(#"[\x{1F4C5}\x{1F6EB}\x{23F3}\x{2705}\x{274C}\x{2795}]\x{FE0F}?\s*\d{4}-\d{2}-\d{2}"#)
    /// A link with the words that are read, and not only its address.
    private static let wholeLinks = ([#"!?\[\[[^\[\]\n]*+\]\]"#, #"!?\[[^\[\]\n]*+\](?:\([^()\n]*+(?:\([^()\n]*+\)[^()\n]*+)*+\)|\[[^\[\]\n]*+\])"#, #"[A-Za-z][A-Za-z0-9+.\-]{0,20}+://[^\s<>"]+"#] + ends).map(regex)

    private func inside(_ line: Range<Int>) -> [(range: Range<Int>, zone: Zone)] {
        let words = Array(units[line])
        return (Self.zones(words, links: Self.links) + Self.others(words) + named(in: words).map { ($0, .link) }).map { (line.lowerBound + $0.range.lowerBound..<line.lowerBound + $0.range.upperBound, $0.zone) }
    }

    private static func zones(_ line: [UInt16], links: [NSRegularExpression?]) -> [(range: Range<Int>, zone: Zone)] {
        let words = TwiceText.string(line)
        func found(_ pattern: NSRegularExpression?, _ zone: Zone) -> [(Range<Int>, Zone)] { all(pattern, words, line.count).map { ($0, zone) } }
        // Most lines have neither a link nor an address.
        let links = line.contains(0x5B) || line.contains(0x5D) || line.contains(0x2F) || line.contains(0x5E) ? links : []
        return (line.contains(0x60) ? codeSpans(line).map { ($0, .code) } : []) + (line.contains(0x3C) ? found(tag, .code) : []) + links.flatMap { found($0, .link) }
    }

    private static func all(_ pattern: NSRegularExpression?, _ words: String, _ length: Int) -> [Range<Int>] {
        pattern?.matches(in: words, range: NSRange(location: 0, length: length)).map { $0.range.location..<NSMaxRange($0.range) } ?? []
    }

    /// Math, and what other apps read by its letters.
    private static func others(_ line: [UInt16]) -> [(range: Range<Int>, zone: Zone)] {
        let hasMath = line.contains(0x24), hasField = zip(line, line.dropFirst()).contains { $0 == 0x3A && $1 == 0x3A }, hasDay = line.contains(0x2D) && line.contains { $0 > 0x2000 }
        guard hasMath || hasField || hasDay else { return [] }
        let words = TwiceText.string(line)
        return (hasMath ? all(math, words, line.count).map { ($0, .code) } : []) + (hasField ? all(field, words, line.count).map { ($0, .properties) } : []) + (hasDay ? all(taskDay, words, line.count).map { ($0, .properties) } : [])
    }

    /// Code, links, addresses and tags of one line, whole and in order. What
    /// looks like a link in code is code.
    static func spans(_ line: [UInt16]) -> [(words: [UInt16], zone: Zone)] {
        let all = zones(line, links: wholeLinks) + others(line), code = all.filter { $0.zone == .code }.map(\.range)
        return all.filter { one in one.zone == .code || !code.contains { $0.overlaps(one.range) } }.map { (Array(line[$0.range]), $0.zone) }
    }

    /// From some ticks to the next that are as many. In one go: a line full
    /// of ticks that never close costs no more than any other.
    private static func codeSpans(_ line: [UInt16]) -> [Range<Int>] {
        var ticks: [Range<Int>] = [], at = 0
        while at < line.count {
            var end = at + 1
            if line[at] == 0x60 {
                while end < line.count, line[end] == 0x60 { end += 1 }
                ticks.append(at..<end)
            }
            at = end
        }
        var partner = [Int?](repeating: nil, count: ticks.count), last: [Int: Int] = [:]
        for index in ticks.indices.reversed() {
            partner[index] = last[ticks[index].count]
            last[ticks[index].count] = index
        }
        var out: [Range<Int>] = [], index = 0
        while index < ticks.count {
            guard let close = partner[index] else { index += 1; continue }
            out.append(ticks[index].lowerBound..<ticks[close].upperBound)
            index = close + 1
        }
        return out
    }

    private static func lines(_ units: [UInt16], properties: Int) -> [Line] {
        var out: [Line] = [], at = 0
        var fence: Fence?
        /// The lines in a row that have a "|", up to here.
        var row: (first: Int, isTable: Bool)?
        // Whether four spaces make code here: not right below words, where
        // they only go on, and not in a list.
        var isBelowWords = false, isInList = false
        while at <= units.count {
            var end = at, hasBar = false
            while end < units.count, units[end] != 0x0A {
                if units[end] == 0x7C { hasBar = true }
                end += 1
            }
            var line = Line(range: at..<(end > at && units[end - 1] == 0x0D ? end - 1 : end))
            line.isProperty = at < properties
            if !line.isProperty {
                if let open = fence, case let (start, quotes) = behindQuotes(units, line.range, atMost: open.quotes), quotes == open.quotes {
                    line.isFenced = true
                    if open.isClosed(by: units, start..<line.range.upperBound) { fence = nil }
                } else {
                    // A quote that ends takes its code with it.
                    fence = Fence(units, line.range, mayIndent: isInList || isBelowWords)
                    line.isFenced = fence != nil
                    if let fence { isInList = fence.isListed || isInList && fence.column > 0 }
                }
                line.isInItem = line.isFenced && isInList
            }
            line.isBlank = line.range.allSatisfy { TwiceText.isSpace(units[$0]) }
            line.isHeading = line.isPlain && TwiceText.isHeading(units[line.range])
            let inQuote = units[behindQuotes(units, line.range).start..<line.range.upperBound]
            if line.isFenced {
                isBelowWords = false
            } else if !line.isPlain || line.isHeading {
                (isBelowWords, isInList) = (false, false)
            } else if inQuote.allSatisfy(TwiceText.isSpace) {
                isBelowWords = false
            } else {
                let words = Array(units[line.range]), start = inQuote.prefix(while: TwiceText.isSpace)
                if !isBelowWords, !isInList, start.contains(0x09) || start.count >= 4 {
                    line.isIndented = true
                } else {
                    isBelowWords = true
                    if TwiceText.headKind(words).isListed { isInList = true } else if start.isEmpty { isInList = false }
                }
            }
            if hasBar, line.isPlain {
                let isTable = units[line.range].first { !TwiceText.isSpace($0) } == 0x7C || isDelimiter(units[line.range])
                let known = row ?? (out.count, false)
                row = (known.first, known.isTable || isTable)
                line.table = known.first
            } else {
                row = nil
            }
            // Lines with a "|" and no table round them are words. The rows
            // above are told when the first of them says that it is a table.
            if let row, !row.isTable { line.table = nil } else if let row, out.last?.table == nil {
                for index in row.first..<out.count { out[index].table = row.first }
            }
            out.append(line)
            at = end + 1
        }
        return out
    }

    /// The line under a table's head: `--- | :--:`
    private static func isDelimiter(_ line: ArraySlice<UInt16>) -> Bool { line.contains(0x2D) && line.allSatisfy { "|-: \t".utf16.contains($0) } }

    /// Where a line goes on behind its quote marks, and one space.
    private static func behindQuotes(_ units: [UInt16], _ line: Range<Int>, atMost most: Int = .max) -> (start: Int, quotes: Int) {
        var at = line.lowerBound, quotes = 0
        while quotes < most {
            var next = at
            while next < line.upperBound, TwiceText.isSpace(units[next]) { next += 1 }
            guard next < line.upperBound, units[next] == 0x3E else { break }
            (at, quotes) = (next + 1, quotes + 1)
            if at < line.upperBound, units[at] == 0x20 { at += 1 }
        }
        return (at, quotes)
    }

    /// The line that begins a block of code: at the edge, in an item of a
    /// list, however far in, or in a quote.
    private struct Fence {
        var mark: UInt16, length: Int
        /// How many quote marks are before it. The code goes on as long as
        /// the lines have them too.
        var quotes = 0
        /// How far in it is, behind the quote marks.
        var column = 0
        /// It is on the line of a bullet or a number.
        var isListed = false

        /// - Parameter mayIndent: in a list, or right below words. Anywhere
        ///   else four spaces make code of the line itself.
        init?(_ units: [UInt16], _ line: Range<Int>, mayIndent: Bool) {
            var at = line.lowerBound, mayIndent = mayIndent, indent = 0
            while true {
                indent = TwicePage.skipSpaces(units, &at, line.upperBound)
                guard at < line.upperBound, indent < 4 || mayIndent else { return nil }
                if units[at] == 0x3E {
                    (quotes, column, at) = (quotes + 1, 0, at + 1)
                    if at < line.upperBound, units[at] == 0x20 { at += 1 }
                    continue
                }
                column += indent
                let digits = units[at..<line.upperBound].prefix(while: TwiceText.isDigit).count
                let next = "-*+".utf16.contains(units[at]) ? at + 1 : (1...9).contains(digits) && at + digits < line.upperBound && ".)".utf16.contains(units[at + digits]) ? at + digits + 1 : at
                guard next > at, next < line.upperBound, TwiceText.isSpace(units[next]) else { break }
                (column, at, isListed, mayIndent) = (column + next - at, next, true, true)
            }
            guard let run = Fence.run(units, at..<line.upperBound), run.mark == 0x7E || !run.rest.contains(0x60) else { return nil }
            (mark, length) = (run.mark, run.length)
        }

        private static func run(_ units: [UInt16], _ part: Range<Int>) -> (mark: UInt16, length: Int, rest: ArraySlice<UInt16>)? {
            guard let mark = units[part].first, mark == 0x60 || mark == 0x7E else { return nil }
            let length = units[part].prefix { $0 == mark }.count
            return length >= 3 ? (mark, length, units[part].dropFirst(length)) : nil
        }

        /// As many marks or more, nothing behind them, and not so far in that
        /// they are part of the code.
        func isClosed(by units: [UInt16], _ part: Range<Int>) -> Bool {
            var at = part.lowerBound
            let indent = TwicePage.skipSpaces(units, &at, part.upperBound)
            guard indent < column + 4, let run = Fence.run(units, at..<part.upperBound) else { return false }
            return run.mark == mark && run.length >= length && run.rest.allSatisfy(TwiceText.isSpace)
        }
    }

    /// How far in the next letter is. A tab goes on to the next fourth place.
    private static func skipSpaces(_ units: [UInt16], _ at: inout Int, _ end: Int) -> Int {
        var column = 0
        while at < end, TwiceText.isSpace(units[at]) {
            column += units[at] == 0x09 ? 4 - column % 4 : 1
            at += 1
        }
        return column
    }
}

extension TwiceText {
    static func isHeading(_ line: ArraySlice<UInt16>) -> Bool {
        let marks = line.drop { $0 == 0x20 }.prefix { $0 == 0x23 }.count
        guard (1...6).contains(marks) else { return false }
        let rest = line.drop { $0 == 0x20 }.dropFirst(marks)
        return rest.first.map(isSpace) ?? true
    }

    /// How much of a line stands before its words: indents, quote marks, a
    /// bullet or a number, a checkbox, the marks of a heading.
    static func head(_ units: [UInt16]) -> Int {
        var at = 0
        func skipSpaces() { while at < units.count, isSpace(units[at]) { at += 1 } }
        skipSpaces()
        while at < units.count, units[at] == 0x3E { at += 1; skipSpaces() }
        let marks = units[at...].prefix { $0 == 0x23 }.count
        if (1...6).contains(marks), at + marks < units.count, isSpace(units[at + marks]) { at += marks; skipSpaces(); return at }
        let digits = units[at...].prefix(while: isDigit).count
        var next = at
        if at < units.count, "-*+".utf16.contains(units[at]) { next = at + 1 } else if (1...9).contains(digits), at + digits < units.count, ".)".utf16.contains(units[at + digits]) { next = at + digits + 1 }
        guard next > at, next < units.count, isSpace(units[next]) else { return at }
        at = next
        skipSpaces()
        if let box = checkbox(units, at) { _ = box; at += 3; skipSpaces() }
        return at
    }

    /// What kind of line it is, by what stands before its words.
    struct HeadKind: Hashable {
        enum Mark { case none, bullet, number, heading }
        var isQuote = false, mark = Mark.none, hasBox = false
        var isListed: Bool { mark == .bullet || mark == .number }
    }

    static func headKind(_ units: [UInt16]) -> HeadKind {
        let marks = units[..<head(units)].filter { !isSpace($0) }, rest = marks.drop { $0 == 0x3E }
        var kind = HeadKind(isQuote: marks.first == 0x3E, hasBox: box(units) != nil)
        if let first = rest.first { kind.mark = first == 0x23 ? .heading : isDigit(first) ? .number : .bullet }
        return kind
    }

    /// `[ ]` or `[x]` at a place: what is in it.
    static func checkbox(_ units: [UInt16], _ at: Int) -> UInt16? {
        guard at + 2 < units.count, units[at] == 0x5B, units[at + 2] == 0x5D, at + 3 == units.count || isSpace(units[at + 3]) else { return nil }
        return units[at + 1]
    }

    /// The state of the line's checkbox, if it has one.
    static func box(_ units: [UInt16]) -> UInt16? {
        let head = head(units)
        guard let open = units[..<head].lastIndex(of: 0x5B) else { return nil }
        return checkbox(units, open)
    }
}
