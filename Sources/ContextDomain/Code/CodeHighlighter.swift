import Foundation

/// Incremental colouring: tokenizes line by line, carrying a small state
/// from line to line. After an edit it recolours from the edited line and
/// stops as soon as a line's incoming state matches the state that line
/// had before, so a key typed in the middle of a large file touches only
/// a line or two. Results are exactly what tokenizing from scratch gives.
///
/// Colouring stops at `coloringLimitUTF16` UTF-16 units (4,194,304):
/// past that, `tokens()` returns the prefix only and
/// `isColoringTruncated` is true. Line numbers still cover the whole
/// text. Files up to the reader limit (20 MB) open normally as text.
public struct CodeHighlighter: Sendable {
    public static let coloringLimitUTF16 = 4_194_304

    public let language: CodeLanguage
    public private(set) var units: [UInt16]
    public private(set) var isColoringTruncated: Bool

    private struct Line {
        var start: Int
        var contentEnd: Int
        var nextStart: Int
        var entry: LexState = .initial
        var tokens: [RelToken] = []
    }

    private var lines: [Line]

    public init(language: CodeLanguage, text: String) {
        self.language = language
        units = Array(text.utf16)
        isColoringTruncated = units.count > Self.coloringLimitUTF16
        let raw = Self.splitLines(units: units, base: 0, includeTrailingEmpty: true)
        lines = raw.map { Line(start: $0.0, contentEnd: $0.1, nextStart: $0.2) }
        let tokenizer = LineTokenizer(language: language, units: units)
        var state = LexState.initial
        for index in lines.indices {
            lines[index].entry = state
            guard lines[index].start <= Self.coloringLimitUTF16 else { continue }
            let result = tokenizer.lexLine(lo: lines[index].start, hi: lines[index].contentEnd,
                                           entry: state, lineNumber: index + 1)
            lines[index].tokens = result.tokens
            state = result.exitState
        }
    }

    public var text: String { String(decoding: units, as: UTF16.self) }
    public var utf16Length: Int { units.count }
    public var lineCount: Int { lines.count }

    public func lineIndex() -> LineIndex {
        LineIndex(starts: lines.map(\.start), utf16Length: units.count)
    }

    /// Every token, in order. White space has no token; the editor draws
    /// everything else in the plain colour.
    public func tokens() -> [CodeToken] {
        var result: [CodeToken] = []
        for line in lines {
            for token in line.tokens {
                result.append(CodeToken(kind: token.kind,
                                        range: NSRange(location: line.start + token.start,
                                                       length: token.end - token.start)))
            }
        }
        return result
    }

    /// Tokens intersecting a UTF-16 range. Range edges inside a surrogate
    /// pair are moved out to the pair's edges, never into it.
    public func tokens(in range: NSRange) -> [CodeToken] {
        let lo = clampedOffset(range.location, isEnd: false)
        let hi = clampedOffset(range.location + max(0, range.length), isEnd: true)
        guard hi > lo else { return [] }
        var result: [CodeToken] = []
        for line in lines where line.nextStart > lo && line.start < hi {
            for token in line.tokens {
                let start = line.start + token.start
                let end = line.start + token.end
                if start < hi, lo < end {
                    result.append(CodeToken(kind: token.kind,
                                            range: NSRange(location: start, length: end - start)))
                }
            }
        }
        return result
    }

    private func clampedOffset(_ offset: Int, isEnd: Bool) -> Int {
        var value = max(0, min(offset, units.count))
        if value > 0, value < units.count,
           (0xD800...0xDBFF).contains(units[value - 1]), (0xDC00...0xDFFF).contains(units[value]) {
            value = isEnd ? value + 1 : value - 1
        }
        return value
    }

    /// Applies one edit and recolours. Returns the 0-based line range that
    /// was actually re-tokenized (in new line numbering).
    @discardableResult
    public mutating func applyEdit(range: NSRange, replacement: String) -> Range<Int> {
        let replacementUnits = Array(replacement.utf16)
        return applyEdit(range: range, replacementUnits: replacementUnits)
    }

    @discardableResult
    public mutating func applyEdit(range: NSRange, replacementUnits: [UInt16]) -> Range<Int> {
        let lo = max(0, min(range.location, units.count))
        let hi = max(lo, min(range.location + max(0, range.length), units.count))
        guard !lines.isEmpty else {
            units = replacementUnits
            lines = Self.splitLines(units: units, base: 0, includeTrailingEmpty: true)
                .map { Line(start: $0.0, contentEnd: $0.1, nextStart: $0.2) }
            return 0..<lines.count
        }
        let first = lineIndexContaining(lo)
        let lastOld = lineIndexContaining(hi)
        let segmentStart = lines[first].start
        let segmentEnd = lines[lastOld].nextStart
        let firstEntry = lines[first].entry

        var newSegment: [UInt16] = []
        newSegment.reserveCapacity(segmentEnd - segmentStart - (hi - lo) + replacementUnits.count)
        newSegment += units[segmentStart..<lo]
        newSegment += replacementUnits
        newSegment += units[hi..<segmentEnd]

        let deltaUTF16 = replacementUnits.count - (hi - lo)
        units.replaceSubrange(segmentStart..<segmentEnd, with: newSegment)
        isColoringTruncated = units.count > Self.coloringLimitUTF16

        let newSegmentEnd = segmentStart + newSegment.count
        let rawNew = Self.splitLines(units: newSegment, base: segmentStart,
                                     includeTrailingEmpty: newSegmentEnd == units.count)
        let newLines = rawNew.map { Line(start: $0.0, contentEnd: $0.1, nextStart: $0.2) }
        lines.replaceSubrange(first...lastOld, with: newLines)
        let segmentNewCount = rawNew.count

        if deltaUTF16 != 0 {
            for index in (first + segmentNewCount)..<lines.count {
                lines[index].start += deltaUTF16
                lines[index].contentEnd += deltaUTF16
                lines[index].nextStart += deltaUTF16
            }
        }

        let tokenizer = LineTokenizer(language: language, units: units)
        var state = firstEntry
        var index = first
        while index < lines.count {
            if index >= first + segmentNewCount, lines[index].entry == state { break }
            if lines[index].start > Self.coloringLimitUTF16 { break }
            lines[index].entry = state
            let result = tokenizer.lexLine(lo: lines[index].start, hi: lines[index].contentEnd,
                                           entry: state, lineNumber: index + 1)
            lines[index].tokens = result.tokens
            state = result.exitState
            index += 1
        }
        return first..<index
    }

    private func lineIndexContaining(_ offset: Int) -> Int {
        let clamped = max(0, min(offset, units.count))
        var lo = 0
        var hi = lines.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lines[mid].start <= clamped { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Splits `units[base...]` into (start, contentEnd, nextStart) triples
    /// in absolute offsets. A trailing empty line is added only when the
    /// slice ends the text and ends with a break (or is empty).
    static func splitLines(units: [UInt16], base: Int, includeTrailingEmpty: Bool) -> [(Int, Int, Int)] {
        if units.isEmpty {
            return [(base, base, base)]
        }
        var result: [(Int, Int, Int)] = []
        var lineStart = 0
        var i = 0
        var endedWithBreak = false
        while i < units.count {
            let unit = units[i]
            if unit == 10 {
                result.append((base + lineStart, base + i, base + i + 1))
                i += 1
                lineStart = i
                endedWithBreak = true
            } else if unit == 13 {
                let contentEnd = i
                if i + 1 < units.count, units[i + 1] == 10 { i += 1 }
                result.append((base + lineStart, base + contentEnd, base + i + 1))
                i += 1
                lineStart = i
                endedWithBreak = true
            } else {
                i += 1
                endedWithBreak = false
            }
        }
        if lineStart < units.count {
            result.append((base + lineStart, base + units.count, base + units.count))
        } else if includeTrailingEmpty, endedWithBreak {
            result.append((base + units.count, base + units.count, base + units.count))
        }
        if result.isEmpty {
            result.append((base, base + units.count, base + units.count))
        }
        return result
    }
}
