import Foundation

/// When a suggestion may appear, judged from the text at the cursor.
/// `.none` also covers every place a suggestion must never appear:
/// a heading, a table row, front matter, fenced or indented code, and
/// a line with text after the cursor.
public enum SuggestMoment: Equatable, Sendable {
    case sentenceEnd
    case midSentence
    case emptyLine
    case none
}

/// What the whole note says about its lines, built once per document
/// and reused on every key: which lines sit in front matter, in a
/// fenced code block, or in an indented code block. Building it is
/// one pass over the document; asking it is a binary search over line
/// starts plus a set lookup, so the per-key cost stays proportional
/// to the current line, not the note.
public struct SuggestNoteShape: Sendable {
    /// Character offset of each line's first character, ascending.
    public let lineCharacterStarts: [Int]
    /// Lines that are front matter, fenced code (fences included), or
    /// indented code.
    public let excludedLines: Set<Int>
    /// Lines that begin a paragraph (the first line, and any line
    /// after a blank line), ascending. Used to end the quiet period.
    public let paragraphStartLines: [Int]

    public init(document: String) {
        var starts: [Int] = [0]
        var excluded: Set<Int> = []
        var paragraphStarts: [Int] = [0]
        var lines: [Substring] = []
        // One pass, slicing line by line without copying the note.
        // Character offsets accumulate per line (O(n) overall);
        // `distance(from:)` per line would be O(n^2) on a 1 MB note.
        var cursor = document.startIndex
        var charOffset = 0
        while cursor < document.endIndex {
            let end = document[cursor...].firstIndex(where: \.isNewline) ?? document.endIndex
            let segment = document[cursor..<end]
            if end < document.endIndex {
                charOffset += segment.count + 1
                starts.append(charOffset)
            }
            lines.append(segment)
            cursor = end < document.endIndex ? document.index(after: end) : end
        }
        if lines.isEmpty { lines = [""] }
        // A trailing newline starts one more (empty) line; starts has
        // it, so lines must too, or an unclosed fence/front matter
        // would leave that last line unexcluded.
        while lines.count < starts.count { lines.append("") }

        // Front matter: a `---` fence as the first non-blank line,
        // running to the next plain `---` line. Unclosed counts as
        // front matter to the end of the note (doubt is private).
        var first = 0
        while first < lines.count, Self.isBlank(lines[first]) { first += 1 }
        if first < lines.count, lines[first].trimmingCharacters(in: .whitespaces).hasPrefix("---") {
            var closed = false
            for index in first..<lines.count {
                excluded.insert(index)
                if index > first, Self.isClosingFence(lines[index]) {
                    closed = true
                    break
                }
            }
            _ = closed
        }

        // Fenced code, and indented code (four spaces or a tab after
        // a blank line, continuing while indented or blank).
        var openFenceChar: Character?
        var fenceLength = 0
        var previousBlank = true
        var previousIndentedCode = false
        for index in lines.indices {
            let raw = lines[index]
            let line = raw.drop { $0 == " " }
            if let fenceChar = openFenceChar {
                excluded.insert(index)
                let run = line.prefix { $0 == fenceChar }.count
                if run >= fenceLength, Self.isBlank(line.dropFirst(run)) {
                    openFenceChar = nil
                }
                previousBlank = Self.isBlank(raw)
                previousIndentedCode = false
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let ch = line.first ?? "`"
                let run = line.prefix { $0 == ch }.count
                if run >= 3, !line.dropFirst(run).contains("`") || ch == "~" {
                    openFenceChar = ch
                    fenceLength = run
                    excluded.insert(index)
                    previousBlank = false
                    previousIndentedCode = false
                    continue
                }
            }
            let indented = raw.hasPrefix("    ") || raw.hasPrefix("\t")
            if indented && (previousBlank || previousIndentedCode) && !Self.isBlank(raw) {
                excluded.insert(index)
                previousIndentedCode = true
            } else {
                previousIndentedCode = false
            }
            previousBlank = Self.isBlank(raw)
        }

        // Paragraph starts, skipping the front-matter block.
        paragraphStarts = []
        var seenContent = false
        for index in lines.indices {
            if excluded.contains(index) && paragraphStarts.isEmpty && !seenContent { continue }
            if index == 0 || Self.isBlank(lines[index - 1]) {
                paragraphStarts.append(index)
            }
            if !Self.isBlank(lines[index]) { seenContent = true }
        }
        if !paragraphStarts.contains(0), !excluded.contains(0) {
            paragraphStarts.insert(0, at: 0)
        }

        self.lineCharacterStarts = starts
        self.excludedLines = excluded
        self.paragraphStartLines = paragraphStarts
    }

    static func isBlank(_ line: Substring) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" }
    }

    static func isClosingFence(_ line: Substring) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("---") && Self.isBlank(trimmed.dropFirst(3))
    }

    public var lineCount: Int { lineCharacterStarts.count }

    /// The line containing a character offset (0-based from the
    /// document start), by binary search.
    public func lineIndex(forCharacterOffset offset: Int) -> Int {
        var low = 0
        var high = lineCharacterStarts.count - 1
        var answer = 0
        while low <= high {
            let mid = (low + high) / 2
            if lineCharacterStarts[mid] <= offset {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    public func isExcluded(line: Int) -> Bool {
        excludedLines.contains(line)
    }

    /// Which paragraph (0-based count of paragraph starts up to this
    /// line) a line belongs to.
    public func paragraphIndex(forLine line: Int) -> Int {
        var low = 0
        var high = paragraphStartLines.count - 1
        var answer = 0
        while low <= high {
            let mid = (low + high) / 2
            if paragraphStartLines[mid] <= line {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }
}

/// The moment rules. Line-local by design: every check reads only the
/// current line (and, with a shape, whether that line is excluded),
/// so the cost per key does not grow with the note.
public enum SuggestRules {
    /// Sentence-ending punctuation, Latin and CJK (plus Arabic ؟).
    static let sentencePunctuation: Set<Character> = [".", "!", "?", "。", "！", "？", "؟", "…"]
    static let closingQuotesAndBrackets: Set<Character> = ["\"", "”", "“", "’", "'", ")", "]", "}", "»", "›", "」", "』", "）", "】", "〕"]
    static let noSpaceBefore: Set<Character> = [
        ",", ".", "!", "?", ";", ":", "%", ")", "]", "}",
        "。", "、", "！", "？", "；", "：", "）", "」", "』", "…", "・",
    ]

    /// Words whose trailing full stop does not end a sentence, so a
    /// suggestion never starts right after them. Compared lowercased,
    /// without the final stop.
    static let abbreviations: Set<String> = [
        "e.g", "i.e", "etc", "vs", "viz", "cf", "ca", "al",
        "dr", "mr", "mrs", "ms", "prof", "sr", "jr", "st", "mt", "ft",
        "approx", "dept", "est", "fig", "no", "vol", "pp", "ed", "eds",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "a.m", "p.m", "u.s", "u.k", "ph.d", "m.d",
        // German and a few others.
        "z.b", "bzw", "ca", "nr", "bzw", "evtl", "ggf", "inkl", "bzgl",
        "s", "b", // "z. B." fragments are caught by the single-letter rule too
    ]

    /// The moment at the cursor, from the text before and after it.
    /// `cursorLine` is the 0-based line of the cursor in the document
    /// the shape was built from; pass it (with the shape) to have
    /// front matter and fences honoured. Without a shape, only what
    /// the current line itself shows can be excluded.
    public static func moment(
        before: String, after: String,
        shape: SuggestNoteShape? = nil, cursorLine: Int? = nil
    ) -> SuggestMoment {
        // Text after the cursor on the same line: never.
        if !after.isEmpty, !after.hasPrefix("\n") { return .none }

        // The current line, read backwards from the cursor: O(line).
        var lineStart = before.endIndex
        while lineStart > before.startIndex {
            let prev = before.index(before: lineStart)
            if before[prev] == "\n" { break }
            lineStart = prev
        }
        let line = before[lineStart..<before.endIndex]
        let endTrimmed = line.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        let core = String(endTrimmed.reversed())

        if let shape, let cursorLine, shape.isExcluded(line: cursorLine) { return .none }

        // Headings and table rows, by what the line itself shows.
        let lead = core.drop { $0 == " " || $0 == "\t" }
        if isHeadingLine(lead) { return .none }
        if lead.hasPrefix("|") { return .none }
        if lead.hasPrefix("```") || lead.hasPrefix("~~~") { return .none }

        if core.isEmpty { return .emptyLine }

        // Right after an abbreviation (optionally closed) never:
        // "Dr.|", "e.g.|", "Dr. |".
        if endsWithAbbreviation(core) { return .none }

        if endsWithSentenceEnd(core) { return .sentenceEnd }

        // Partway through a sentence: at least four words since the
        // last sentence end, after a space; or, for scripts without
        // spaces (Chinese, Japanese), at least twelve characters of
        // the same kind since the last sentence end.
        guard line.last == " " || line.last == "\t" || isCJK(line.last) else { return .none }
        let segment = currentSentenceSegment(core)
        if segment.split(whereSeparator: { $0.isWhitespace }).count >= 4 { return .midSentence }
        if segment.last.map(isCJK) == true, segment.count(where: isCJK) >= 12 { return .midSentence }
        return .none
    }

    /// The moment at a character offset in a whole document. With a
    /// shape built from the same document this reads only the current
    /// line. Without one it still honours fences and front matter by
    /// falling back to the line-local rules only when the shape is
    /// absent (the caller then owns that limitation).
    public static func moment(document: String, characterOffset: Int, shape: SuggestNoteShape? = nil) -> SuggestMoment {
        let offset = min(max(0, characterOffset), document.count)
        let shape = shape ?? SuggestNoteShape(document: document)
        let lineIndex = shape.lineIndex(forCharacterOffset: offset)
        let before = String(document.prefix(offset))
        let after = String(document.suffix(document.count - offset))
        return moment(before: before, after: after, shape: shape, cursorLine: lineIndex)
    }

    static func isHeadingLine(_ lead: Substring) -> Bool {
        guard lead.first == "#" else { return false }
        let hashes = lead.prefix { $0 == "#" }.count
        guard hashes <= 6 else { return false }
        let rest = lead.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    /// True when the text ends (past optional closing quotes and
    /// brackets) with sentence-ending punctuation that is not an
    /// abbreviation's full stop or a single initial's stop.
    static func endsWithSentenceEnd(_ core: String) -> Bool {
        guard let punct = sentenceEndPunctuation(in: core) else { return false }
        return !isAbbreviationStop(in: core, beforePunctuation: punct)
    }

    /// The last sentence punctuation, skipping closing quotesparens.
    /// Returns the offset (character count from the end) of it.
    static func sentenceEndPunctuation(in core: String) -> Int? {
        var fromEnd = 0
        for ch in core.reversed() {
            if closingQuotesAndBrackets.contains(ch) {
                fromEnd += 1
                continue
            }
            if sentencePunctuation.contains(ch) { return fromEnd }
            return nil
        }
        return nil
    }

    static func endsWithAbbreviation(_ core: String) -> Bool {
        guard let fromEnd = sentenceEndPunctuation(in: core) else { return false }
        return isAbbreviationStop(in: core, beforePunctuation: fromEnd)
    }

    /// Whether the stop at `fromEnd` characters from the end belongs
    /// to an abbreviation or a single-letter initial ("Dr.", "e.g.",
    /// "J. Smith").
    static func isAbbreviationStop(in core: String, beforePunctuation fromEnd: Int) -> Bool {
        let chars = Array(core)
        let stop = chars.count - 1 - fromEnd
        guard stop >= 1, chars[stop] == "." else { return false }
        // Word characters (letters and stops) before it.
        var start = stop - 1
        while start > 0, chars[start - 1].isLetter || chars[start - 1].isNumber || chars[start - 1] == "." {
            start -= 1
        }
        let word = String(chars[start...stop - 1])
        let lowered = word.lowercased()
        if abbreviations.contains(lowered) { return true }
        // A single letter is an initial, not a sentence end. The
        // same covers the fragments of "e.g." and "z. B.". (An emoji
        // or symbol before the stop is not an initial.)
        if word.count == 1, word.first?.isLetter == true { return true }
        // A number alone at the start of the line is a list marker
        // ("12. "), not a sentence end; "in 2024." still ends one.
        if start == 0, word.allSatisfy(\.isNumber) { return true }
        return false
    }

    /// Text since the last sentence end within the checked core,
    /// closing quotes included in the search.
    static func currentSentenceSegment(_ core: String) -> String {
        var index = core.endIndex
        var seenPunctuation = false
        while index > core.startIndex {
            let prev = core.index(before: index)
            let ch = core[prev]
            if closingQuotesAndBrackets.contains(ch), !seenPunctuation {
                index = prev
                continue
            }
            if sentencePunctuation.contains(ch) {
                // Stop after an abbreviation is not a boundary.
                if isAbbreviationStop(in: core, beforePunctuation: core.distance(from: prev, to: core.endIndex) - 1) {
                    index = prev
                    continue
                }
                return String(core[index...])
            }
            seenPunctuation = true
            index = prev
        }
        return core
    }

    /// Han, kana and hangul: scripts written without spaces between
    /// words. Hiragana, katakana, han and hangul syllables.
    public static func isCJK(_ ch: Character?) -> Bool {
        guard let ch, ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x3040...0x30FF).contains(v)   // hiragana and katakana
            || (0x3400...0x9FFF).contains(v)   // han
            || (0xAC00...0xD7AF).contains(v)   // hangul syllables
            || (0x1100...0x11FF).contains(v)   // hangul jamo
            || (0x31F0...0x31FF).contains(v)
    }

    public static func isCJK(_ ch: Character) -> Bool { isCJK(ch as Character?) }
}
