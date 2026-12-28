import Foundation

/// Which parts of a note can be pulled longer or shorter: running text, and
/// long enough that there is something to leave out. Headings, lists, quotes,
/// tables, code, math and the header are never touched.
public enum StretchParagraphs {
    /// With fewer words than this there is nothing shorter to say.
    public static let fewestWords = 24
    /// With more it is not a paragraph anyone pulls, and too much to send.
    public static let mostWords = 4_000

    /// The paragraphs of a note.
    ///
    /// A long line is a paragraph of its own, as the page draws it. Short
    /// lines one after another are one paragraph, as Markdown has it: text
    /// that was wrapped by hand, or thoughts typed line by line.
    ///
    /// Runs after each edit of a page someone points at, so most lines are
    /// known by their first letter, without making a string of them.
    ///
    /// - Parameters:
    ///   - skipsFirstLine: the first line is drawn as the note's title.
    ///   - isStretched: a line that was made shorter before. It is a paragraph
    ///     however short, so that its words can come back. Only asked about
    ///     short lines of running text.
    public static func find(in text: NSString, skipsFirstLine: Bool, isStretched: (NSRange) -> Bool = { _ in false }) -> StretchPage {
        var units = [UInt16](repeating: 0, count: text.length)
        text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
        let lines = units.withUnsafeBufferPointer(split)
        func bare(_ line: Line) -> String { text.substring(with: line.range).trimmingCharacters(in: .whitespaces) }

        var plain = Array(repeating: false, count: lines.count)
        var index = 0
        if let first = lines.first, first.first == 0x2D, bare(first) == "---",
           let end = lines.indices.dropFirst().first(where: { (lines[$0].first == 0x2D || lines[$0].first == 0x2E) && ["---", "..."].contains(bare(lines[$0])) }) {
            index = end + 1
        }
        if index == 0, skipsFirstLine { index = 1 }
        var fence: Character?, fenceLength = 0, inMath = false, inComment = false, inHTML = false, inList = false
        while index < lines.count {
            defer { index += 1 }
            let line = lines[index]
            if let mark = fence {
                guard line.first == mark.utf16.first else { continue }
                let bare = bare(line), run = bare.prefix { $0 == mark }.count
                if run >= fenceLength, run == bare.count { fence = nil }
                continue
            }
            if inMath { if bare(line).hasSuffix("$$") { inMath = false }; continue }
            if inComment { if bare(line).contains("%%") { inComment = false }; continue }
            guard let first = line.first else { inHTML = false; continue }
            if inHTML { continue }
            if line.indent == 0, isLetter(first) {
                inList = false
                plain[index] = true
                continue
            }
            if isListItem(units[(line.range.location + line.indent)..<NSMaxRange(line.range)]) { inList = true; continue }
            let bare = bare(line)
            if let mark = bare.first, mark == "`" || mark == "~" {
                let run = bare.prefix { $0 == mark }.count
                if run >= 3 { (fence, fenceLength) = (mark, run); continue }
            }
            if bare.hasPrefix("$$") { inMath = !(bare.count > 3 && bare.hasSuffix("$$")); continue }
            if bare.hasPrefix("%%") { inComment = !bare.dropFirst(2).contains("%%"); continue }
            if bare.hasPrefix("<"), let next = bare.dropFirst().first, next.isLetter || next == "!" || next == "/" { inHTML = true; continue }
            if line.hasTabIndent || line.indent >= 4 || (inList && line.indent >= 2) { continue }
            inList = false
            plain[index] = isPlain(bare)
        }
        // A table without outer bars is known by the line under its head.
        func hasBar(_ line: Line) -> Bool { units[line.range.location..<NSMaxRange(line.range)].contains(0x7C) }
        for i in lines.indices {
            guard let first = lines[i].first, [0x7C, 0x3A, 0x2D].contains(first), hasBar(lines[i]) else { continue }
            let line = units[lines[i].range.location..<NSMaxRange(lines[i].range)]
            guard line.contains(0x2D), line.allSatisfy({ [0x7C, 0x3A, 0x2D, 0x20, 0x09].contains($0) }) else { continue }
            if i > 0 { plain[i - 1] = false }
            var next = i
            while next < lines.count, hasBar(lines[next]) { plain[next] = false; next += 1 }
        }
        var found: [NSRange] = [], run: (first: Int, last: Int, words: Int)?
        func endRun() {
            defer { run = nil }
            guard let run, (fewestWords...mostWords).contains(run.words) else { return }
            found.append(NSUnionRange(lines[run.first].range, lines[run.last].range))
        }
        for i in lines.indices {
            guard plain[i] else { endRun(); continue }
            if lines[i].words >= fewestWords || isStretched(lines[i].range) {
                endRun()
                if lines[i].words <= mostWords { found.append(lines[i].range) }
            } else {
                run = (run?.first ?? i, i, (run?.words ?? 0) + lines[i].words)
            }
        }
        endRun()
        return StretchPage(paragraphs: found, lines: zip(lines, plain).compactMap { $1 ? $0.range : nil })
    }

    public static func words(in text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    private struct Line {
        var range: NSRange
        /// The first letter that is no space, nil on an empty line.
        var first: UInt16?
        var indent = 0
        var hasTabIndent = false
        var words = 0
    }

    private static func split(_ units: UnsafeBufferPointer<UInt16>) -> [Line] {
        var lines: [Line] = [], line = Line(range: NSRange(location: 0, length: 0)), inWord = false, at = 0
        while at < units.count {
            let unit = units[at]
            at += 1
            if unit == 0x0A || unit == 0x0D || unit == 0x85 || unit == 0x2028 || unit == 0x2029 {
                line.range.length = at - 1 - line.range.location
                lines.append(line)
                if unit == 0x0D, at < units.count, units[at] == 0x0A { at += 1 }
                (line, inWord) = (Line(range: NSRange(location: at, length: 0)), false)
            } else if isSpace(unit) {
                inWord = false
                if line.first == nil {
                    line.indent += 1
                    if unit == 0x09 { line.hasTabIndent = true }
                }
            } else {
                if line.first == nil { line.first = unit }
                if !inWord { (line.words, inWord) = (line.words + 1, true) }
            }
        }
        if line.range.location < units.count {
            line.range.length = units.count - line.range.location
            lines.append(line)
        }
        return lines
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        if unit < 0x80 { return unit == 0x20 || (unit >= 0x09 && unit <= 0x0D) }
        return unit == 0xA0 || unit == 0x1680 || (unit >= 0x2000 && unit <= 0x200A) || unit == 0x202F || unit == 0x205F || unit == 0x3000
    }

    /// No Markdown starts with it. Every mark that does is in ASCII.
    private static func isLetter(_ unit: UInt16) -> Bool {
        unit >= 0x80 || (unit >= 0x61 && unit <= 0x7A) || (unit >= 0x41 && unit <= 0x5A)
    }

    static func isListItem(_ bare: String) -> Bool { isListItem(Array(bare.utf16)[...]) }

    private static func isListItem(_ bare: ArraySlice<UInt16>) -> Bool {
        func endsMark(_ rest: ArraySlice<UInt16>) -> Bool { rest.first.map { $0 == 0x20 || $0 == 0x09 } ?? true }
        guard let first = bare.first else { return false }
        if first == 0x2D || first == 0x2A || first == 0x2B { return endsMark(bare.dropFirst()) }
        let rest = bare.drop { $0 >= 0x30 && $0 <= 0x39 }
        guard (1...9).contains(bare.count - rest.count), let mark = rest.first else { return false }
        return (mark == 0x2E || mark == 0x29) && endsMark(rest.dropFirst())
    }

    /// Whether a line on its own is running text and no other Markdown.
    static func isPlain(_ bare: String) -> Bool {
        guard let first = bare.first, !isListItem(bare) else { return false }
        if first == ">" || first == "|" || bare.hasPrefix("![") || bare.hasPrefix("::") { return false }
        if first == "#", bare.drop(while: { $0 == "#" }).first.map({ $0 == " " || $0 == "\t" }) ?? true { return false }
        // Only tags: they say what the note is about and are not a sentence.
        if bare.split(separator: " ").allSatisfy({ $0.hasPrefix("#") }) { return false }
        // A footnote or a link's address.
        if first == "[", let close = bare.range(of: "]:"), !bare[..<close.lowerBound].contains(" ") { return false }
        let marks = Set(bare.filter { $0 != " " })
        return !(marks.count == 1 && ["-", "*", "_", "="].contains(first))
    }
}

/// What `StretchParagraphs.find` found: ranges without their last line break,
/// top to bottom.
public struct StretchPage: Equatable, Sendable {
    public var paragraphs: [NSRange]
    /// Every line of running text, also the ones too short to be pulled.
    var lines: [NSRange]

    public func paragraph(at index: Int) -> NSRange? { Self.range(at: index, in: paragraphs) }
    public func line(at index: Int) -> NSRange? { Self.range(at: index, in: lines) }

    private static func range(at index: Int, in ranges: [NSRange]) -> NSRange? {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(ranges[middle]) < index { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].location <= index ? ranges[low] : nil
    }
}
