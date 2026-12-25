import Foundation

/// UTF-16 document view for the engine. Everything resolves through
/// grapheme boundaries, so the cursor never lands inside a surrogate
/// pair, a combining sequence, or an emoji ZWJ sequence, and `x`
/// deletes one whole visible character.
struct VimDocument {
    let ns: NSString
    var length: Int { ns.length }

    init(_ text: String) {
        ns = text as NSString
    }

    var string: String { ns as String }

    // MARK: - Grapheme stepping (all local to the cursor)

    func graphemeRange(at offset: Int) -> NSRange? {
        guard offset >= 0, offset < length else { return nil }
        return ns.rangeOfComposedCharacterSequence(at: offset)
    }

    /// End of the grapheme starting at `offset` (clamped to the text).
    func nextBoundary(after offset: Int) -> Int {
        if offset < 0 { return 0 }
        if offset >= length { return length }
        let r = ns.rangeOfComposedCharacterSequence(at: offset)
        return max(offset + 1, NSMaxRange(r))
    }

    /// Start of the grapheme ending at `offset`.
    func prevBoundary(before offset: Int) -> Int {
        if offset <= 0 { return 0 }
        if offset > length { return length }
        let r = ns.rangeOfComposedCharacterSequence(at: offset - 1)
        return min(r.location, offset - 1)
    }

    /// Snap to the start of the grapheme containing `offset`.
    func snapToGraphemeStart(_ offset: Int) -> Int {
        let clamped = min(max(offset, 0), length)
        guard clamped < length else { return length }
        return ns.rangeOfComposedCharacterSequence(at: clamped).location
    }

    /// Snap down to the nearest grapheme boundary at or before `offset`.
    func snapDownToBoundary(_ offset: Int) -> Int {
        let clamped = min(max(offset, 0), length)
        guard clamped < length else { return length }
        let start = ns.rangeOfComposedCharacterSequence(at: clamped).location
        return start <= clamped ? start : clamped
    }

    func grapheme(at offset: Int) -> String? {
        guard let r = graphemeRange(at: offset) else { return nil }
        return ns.substring(with: r)
    }

    func graphemeLength(at offset: Int) -> Int {
        guard let r = graphemeRange(at: offset) else { return 0 }
        return r.length
    }

    /// Normal-mode cursor clamping: on a grapheme, never past the end
    /// except on an empty final line (text ending in a newline, or
    /// empty text), where the end is the only position there is.
    func clampNormalCursor(_ offset: Int) -> Int {
        if length == 0 { return 0 }
        let clamped = min(max(offset, 0), length)
        let snapped = snapToGraphemeStart(clamped)
        if snapped < length {
            if ns.character(at: snapped) == 10, snapped > lineStart(at: snapped) {
                return prevBoundary(before: snapped)
            }
            return snapped
        }
        // snapped == length: past the last grapheme.
        if lastIsNewline { return length }
        return prevBoundary(before: length)
    }

    var lastIsNewline: Bool {
        guard length > 0 else { return false }
        return ns.character(at: length - 1) == 10
    }

    // MARK: - Classification

    enum CharClass: Equatable {
        case blank
        case word
        case punctuation
        case newline
    }

    func classify(_ grapheme: String) -> CharClass {
        guard let first = grapheme.first else { return .blank }
        if first == "\n" { return .newline }
        if first == " " || first == "\t" { return .blank }
        if first.isLetter || first.isNumber || first == "_" { return .word }
        return .punctuation
    }

    func classAt(_ offset: Int) -> CharClass? {
        guard let g = grapheme(at: offset) else { return nil }
        return classify(g)
    }

    func isBlankGrapheme(at offset: Int) -> Bool {
        classAt(offset) == .blank
    }

    // MARK: - Lines (UTF-16 offsets)

    struct LineInfo: Equatable {
        var start: Int
        /// End excluding the newline.
        var endExcludingNewline: Int
        /// End including the newline, or the text end.
        var endIncludingNewline: Int
        var nextStart: Int { endIncludingNewline }

        var isEmpty: Bool { endExcludingNewline == start }

        func contains(_ offset: Int) -> Bool {
            offset >= start && offset < endIncludingNewline
        }
    }

    func lineInfo(at offset: Int) -> LineInfo {
        let clamped = min(max(offset, 0), length)
        var start = clamped
        while start > 0 {
            let prev = prevBoundary(before: start)
            if ns.character(at: prev) == 10 { break }
            start = prev
        }
        var probe = start
        while probe < length {
            if ns.character(at: probe) == 10 { break }
            probe = nextBoundary(after: probe)
        }
        let endExcl = probe
        let endIncl = probe < length ? probe + 1 : probe
        return LineInfo(start: start, endExcludingNewline: endExcl, endIncludingNewline: endIncl)
    }

    func lineStart(at offset: Int) -> Int { lineInfo(at: offset).start }

    /// Start of the line after the one containing `offset`, if any.
    func followingLineStart(after offset: Int) -> Int? {
        let info = lineInfo(at: offset)
        if info.endIncludingNewline < length { return info.endIncludingNewline }
        if info.endIncludingNewline == length, lastIsNewline { return length }
        return nil
    }

    func previousLineStart(before offset: Int) -> Int? {
        let info = lineInfo(at: offset)
        guard info.start > 0 else { return nil }
        return lineInfo(at: info.start - 1).start
    }

    func line(at offset: Int) -> (start: Int, endExcludingNewline: Int) {
        let info = lineInfo(at: offset)
        return (info.start, info.endExcludingNewline)
    }

    func lineText(at offset: Int) -> String {
        let info = lineInfo(at: offset)
        guard info.endExcludingNewline > info.start else { return "" }
        return ns.substring(with: NSRange(location: info.start, length: info.endExcludingNewline - info.start))
    }

    func firstNonBlank(atOrAfter offset: Int, lineEnd: Int) -> Int {
        var p = offset
        while p < lineEnd {
            guard let c = classAt(p), c == .blank else { break }
            p = nextBoundary(after: p)
        }
        return p
    }

    func firstNonBlankOfLine(at offset: Int) -> Int {
        let info = lineInfo(at: offset)
        return firstNonBlank(atOrAfter: info.start, lineEnd: info.endExcludingNewline)
    }

    func lastGraphemeStartOfLine(at offset: Int) -> Int {
        let info = lineInfo(at: offset)
        if info.endExcludingNewline <= info.start { return info.start }
        return prevBoundary(before: info.endExcludingNewline)
    }

    /// Grapheme column (count from the line start) of `offset`.
    func graphemeColumn(of offset: Int, lineStart: Int) -> Int {
        var count = 0
        var p = lineStart
        while p < offset {
            p = nextBoundary(after: p)
            count += 1
        }
        return count
    }

    /// Offset of grapheme column `column` in a line, clamped to the
    /// last grapheme of a non-empty line (or the line start if empty).
    func offsetInLine(lineStart: Int, lineEnd: Int, graphemeColumn column: Int) -> Int {
        var p = lineStart
        var remaining = max(column, 0)
        while remaining > 0, p < lineEnd {
            p = nextBoundary(after: p)
            remaining -= 1
        }
        if p >= lineEnd, lineEnd > lineStart {
            return prevBoundary(before: lineEnd)
        }
        return p
    }

    /// All line starts from the document start up to `offset`, lazily
    /// walked. Only used by whole-document motions (gg/G/H/M/L) and
    /// paragraph/list scans, where the walk is the work.
    func lineStart(atLineIndex index: Int) -> Int? {
        if index == 0 { return 0 }
        var lineIndex = 0
        var p = 0
        while p < length {
            if ns.character(at: p) == 10 {
                lineIndex += 1
                if lineIndex == index { return p + 1 }
            }
            p = nextBoundary(after: p)
        }
        return nil
    }

    func lineIndex(of offset: Int) -> Int {
        var index = 0
        var p = 0
        let limit = min(max(offset, 0), length)
        while p < limit {
            if ns.character(at: p) == 10 { index += 1 }
            p = nextBoundary(after: p)
        }
        return index
    }

    func totalLineCount() -> Int {
        if length == 0 { return 1 }
        var newlines = 0
        var p = 0
        while p < length {
            if ns.character(at: p) == 10 { newlines += 1 }
            p = nextBoundary(after: p)
        }
        return lastIsNewline ? max(newlines, 1) : newlines + 1
    }

    func substring(_ range: NSRange) -> String {
        let loc = min(max(range.location, 0), length)
        let r = NSRange(location: loc, length: min(max(range.length, 0), length - loc))
        guard r.length > 0 else { return "" }
        return ns.substring(with: r)
    }
}
