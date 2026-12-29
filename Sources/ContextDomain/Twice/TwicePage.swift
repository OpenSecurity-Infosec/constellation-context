import Foundation

/// The page as it is now, by lines, with the parts that are not plain words:
/// code, addresses, links and the properties at the top.
public final class TwicePage {
    struct Line {
        /// Without its line break.
        var range: Range<Int>
        var isFenced = false, isProperty = false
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

    private static func regex(_ pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }
    private static let links = [#"!?\[\[[^\[\]\n]*+\]\]"#, #"\]\([^()\n]*+(?:\([^()\n]*+\)[^()\n]*+)*+\)"#, #"[A-Za-z][A-Za-z0-9+.\-]{0,20}+://[^\s<>"]+"#, #"^ {0,3}\[[^\]\n]+\]:.*"#].map(regex)

    private static let tag = regex(#"</?[A-Za-z][A-Za-z0-9\-]*+(?:\s[^<>\n]*+)?/?>"#)
    /// A link with the words that are read, and not only its address.
    private static let wholeLinks = [#"!?\[\[[^\[\]\n]*+\]\]"#, #"!?\[[^\[\]\n]*+\](?:\([^()\n]*+(?:\([^()\n]*+\)[^()\n]*+)*+\)|\[[^\[\]\n]*+\])"#, #"[A-Za-z][A-Za-z0-9+.\-]{0,20}+://[^\s<>"]+"#].map(regex)

    private func inside(_ line: Range<Int>) -> [(range: Range<Int>, zone: Zone)] {
        Self.zones(Array(units[line]), links: Self.links).map { (line.lowerBound + $0.range.lowerBound..<line.lowerBound + $0.range.upperBound, $0.zone) }
    }

    private static func zones(_ line: [UInt16], links: [NSRegularExpression?]) -> [(range: Range<Int>, zone: Zone)] {
        let words = TwiceText.string(line), whole = NSRange(location: 0, length: line.count)
        func found(_ pattern: NSRegularExpression?, _ zone: Zone) -> [(Range<Int>, Zone)] {
            pattern?.matches(in: words, range: whole).map { ($0.range.location..<NSMaxRange($0.range), zone) } ?? []
        }
        // Most lines have neither a link nor an address.
        let links = line.contains(0x5B) || line.contains(0x5D) || line.contains(0x2F) ? links : []
        return (line.contains(0x60) ? codeSpans(line).map { ($0, .code) } : []) + (line.contains(0x3C) ? found(tag, .code) : []) + links.flatMap { found($0, .link) }
    }

    /// Code, links, addresses and tags of one line, whole and in order. What
    /// looks like a link in code is code.
    static func spans(_ line: [UInt16]) -> [(words: [UInt16], zone: Zone)] {
        let all = zones(line, links: wholeLinks), code = all.filter { $0.zone == .code }.map(\.range)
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
        var fence: (mark: UInt16, length: Int)?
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
                let mark = fenceMark(units, line.range)
                if let open = fence {
                    line.isFenced = true
                    if let mark, mark.mark == open.mark, mark.length >= open.length, mark.isBare { fence = nil }
                } else if let mark, mark.mark == 0x7E || !mark.hasTick {
                    line.isFenced = true
                    fence = (mark.mark, mark.length)
                }
            }
            line.isBlank = line.range.allSatisfy { TwiceText.isSpace(units[$0]) }
            line.isHeading = line.isPlain && TwiceText.isHeading(units[line.range])
            if !line.isPlain || line.isHeading {
                (isBelowWords, isInList) = (false, false)
            } else if line.isBlank {
                isBelowWords = false
            } else {
                let words = Array(units[line.range]), start = words.prefix(while: TwiceText.isSpace)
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

    private static func fenceMark(_ units: [UInt16], _ line: Range<Int>) -> (mark: UInt16, length: Int, isBare: Bool, hasTick: Bool)? {
        var at = line.lowerBound
        while at < line.upperBound, at - line.lowerBound < 3, units[at] == 0x20 { at += 1 }
        guard at < line.upperBound, units[at] == 0x60 || units[at] == 0x7E else { return nil }
        let mark = units[at], start = at
        while at < line.upperBound, units[at] == mark { at += 1 }
        guard at - start >= 3 else { return nil }
        let rest = units[at..<line.upperBound]
        return (mark, at - start, rest.allSatisfy(TwiceText.isSpace), rest.contains(0x60))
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
