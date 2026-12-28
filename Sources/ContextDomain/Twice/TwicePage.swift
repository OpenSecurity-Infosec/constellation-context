import Foundation

/// The page as it is now, by lines, with the parts that are not plain words:
/// code, addresses, links and the properties at the top.
public final class TwicePage {
    struct Line {
        /// Without its line break.
        var range: Range<Int>
        var isFenced = false, isProperty = false
        var isHeading = false, isBlank = false
        var isPlain: Bool { !isFenced && !isProperty }
    }

    enum Zone { case code, link, properties }

    let units: [UInt16]
    let text: NSString
    let lines: [Line]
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
        if lines[number].isFenced { return .code }
        let known = zones[number] ?? inside(lines[number].range)
        zones[number] = known
        return known.first { $0.range.overlaps(range) }?.zone
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }
    private static let code = regex(#"(?<!`)(`++)(?!`).*?[^`]\1(?!`)"#)
    private static let links = [#"!?\[\[[^\[\]\n]*+\]\]"#, #"\]\([^()\n]*+(?:\([^()\n]*+\)[^()\n]*+)*+\)"#, #"[A-Za-z][A-Za-z0-9+.\-]{0,20}+://[^\s<>"]+"#, #"^ {0,3}\[[^\]\n]+\]:.*"#].map(regex)

    private func inside(_ line: Range<Int>) -> [(range: Range<Int>, zone: Zone)] {
        let words = string(line), whole = NSRange(location: 0, length: line.count)
        func found(_ pattern: NSRegularExpression?, _ zone: Zone) -> [(Range<Int>, Zone)] {
            pattern?.matches(in: words, range: whole).map { (line.lowerBound + $0.range.location..<line.lowerBound + NSMaxRange($0.range), zone) } ?? []
        }
        return found(Self.code, .code) + Self.links.flatMap { found($0, .link) }
    }

    private static func lines(_ units: [UInt16], properties: Int) -> [Line] {
        var out: [Line] = [], at = 0
        var fence: (mark: UInt16, length: Int)?
        while at <= units.count {
            var end = at
            while end < units.count, units[end] != 0x0A { end += 1 }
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
            out.append(line)
            at = end + 1
        }
        return out
    }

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
