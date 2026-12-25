import Foundation

/// How a motion's endpoints become an operator range.
enum VimMotionKind: Equatable {
    case inclusive
    case exclusive
    case linewise
    /// `w`/`W` keep their flavour for the dw-at-line-end quirk.
    case wordForward(big: Bool)
    case linewiseExclusive
}

struct VimMotionResult: Equatable {
    var target: Int
    var kind: VimMotionKind
    /// False when the motion cannot move (beeps in Vim).
    var moved: Bool
}

enum VimFindKind: Equatable, Sendable {
    case forwardChar
    case backwardChar
    case forwardTill
    case backwardTill
}

/// Pure motion arithmetic over a ``VimDocument``. Every function works
/// from the cursor outward and stops where the motion stops.
enum VimMotion {

    private static func isSeparator(_ c: VimDocument.CharClass?) -> Bool {
        c == .blank || c == .newline
    }

    // MARK: - Word motions

    static func nextWordStart(doc: VimDocument, from cursor: Int, big: Bool, count: Int) -> Int {
        var p = cursor
        for _ in 0..<max(count, 1) {
            guard p < doc.length else { break }
            if let c = doc.classAt(p), !isSeparator(c) {
                if big {
                    while p < doc.length, let cc = doc.classAt(p), !isSeparator(cc) {
                        p = doc.nextBoundary(after: p)
                    }
                } else {
                    let run = c
                    while p < doc.length, doc.classAt(p) == run {
                        p = doc.nextBoundary(after: p)
                    }
                }
            }
            while p < doc.length, let c = doc.classAt(p), isSeparator(c) {
                p = doc.nextBoundary(after: p)
            }
        }
        return p
    }

    static func wordEnd(doc: VimDocument, from cursor: Int, big: Bool, count: Int) -> Int {
        var p = cursor
        for _ in 0..<max(count, 1) {
            guard p < doc.length else { break }
            p = doc.nextBoundary(after: p)
            while p < doc.length, let c = doc.classAt(p), isSeparator(c) {
                p = doc.nextBoundary(after: p)
            }
            guard p < doc.length, let c = doc.classAt(p) else { break }
            if big {
                while p < doc.length, let cc = doc.classAt(p), !isSeparator(cc) {
                    p = doc.nextBoundary(after: p)
                }
            } else {
                let run = c
                while p < doc.length, doc.classAt(p) == run {
                    p = doc.nextBoundary(after: p)
                }
            }
            p = doc.prevBoundary(before: p)
        }
        return p
    }

    static func prevWordStart(doc: VimDocument, from cursor: Int, big: Bool, count: Int) -> Int {
        var p = cursor
        for _ in 0..<max(count, 1) {
            guard p > 0 else { break }
            p = doc.prevBoundary(before: p)
            while p > 0, let c = doc.classAt(p), isSeparator(c) {
                p = doc.prevBoundary(before: p)
            }
            guard p > 0, let c = doc.classAt(p), !isSeparator(c) else { break }
            if big {
                while p > 0, let cc = doc.classAt(p), !isSeparator(cc) {
                    p = doc.prevBoundary(before: p)
                }
            } else {
                let run = c
                while p > 0, doc.classAt(p) == run {
                    p = doc.prevBoundary(before: p)
                }
            }
            // If we walked onto a separator boundary the loop above
            // stops at the grapheme before the run; step forward.
            if p > 0, let c = doc.classAt(p), isSeparator(c) {
                p = doc.nextBoundary(after: p)
            }
        }
        return p
    }

    /// `ge`/`gE`: end of the previous word. From inside a word this is
    /// the end of the word before it (probed against real Vim); from
    /// on whitespace it is the end of the word before the gap.
    static func prevWordEnd(doc: VimDocument, from cursor: Int, big: Bool, count: Int) -> Int {
        var p = cursor
        for _ in 0..<max(count, 1) {
            guard p > 0 else { break }
            let onSeparator = isSeparator(doc.classAt(p))
            var q = doc.prevBoundary(before: p)
            while q > 0, let c = doc.classAt(q), isSeparator(c) {
                q = doc.prevBoundary(before: q)
            }
            if onSeparator {
                if q == p { break }
                p = q
                continue
            }
            // Walk back over the run we landed in to its start, then
            // over the gap before it: land on the previous run's end.
            guard let runClass = doc.classAt(q), !isSeparator(runClass) else { p = q; continue }
            var runStart = q
            while runStart > 0 {
                let prev = doc.prevBoundary(before: runStart)
                let matches = big
                    ? (doc.classAt(prev).map { !isSeparator($0) } ?? false)
                    : doc.classAt(prev) == runClass
                guard matches else { break }
                runStart = prev
            }
            if runStart == 0 {
                if q == p { break }
                p = runStart
                continue
            }
            var before = doc.prevBoundary(before: runStart)
            while before > 0, let c = doc.classAt(before), isSeparator(c) {
                before = doc.prevBoundary(before: before)
            }
            if before == p { break }
            p = before
        }
        return p
    }

    // MARK: - Simple motions

    static func motion(
        _ key: Character,
        doc: VimDocument,
        cursor: Int,
        count: Int,
        goalColumn: Int?
    ) -> VimMotionResult? {
        let n = max(count, 1)
        switch key {
        case "h":
            var p = cursor
            let lineStart = doc.lineStart(at: cursor)
            for _ in 0..<n where p > lineStart { p = doc.prevBoundary(before: p) }
            return VimMotionResult(target: p, kind: .exclusive, moved: p != cursor)
        case "l":
            var p = cursor
            let lineEnd = doc.line(at: cursor).endExcludingNewline
            for _ in 0..<n where p < lineEnd { p = doc.nextBoundary(after: p) }
            let target = min(p, doc.length)
            // `l` at end of line lands on the newline (virtual EOL);
            // clampNormalCursor keeps it there as end-of-line.
            let clamped = target >= lineEnd ? lineEnd : target
            return VimMotionResult(target: clamped, kind: .exclusive, moved: clamped != cursor)
        case "j", "k":
            let down = key == "j"
            let startLine = doc.lineStart(at: cursor)
            let goal = goalColumn ?? doc.graphemeColumn(of: cursor, lineStart: startLine)
            var targetLineStart: Int? = down
                ? doc.followingLineStart(after: cursor)
                : doc.previousLineStart(before: cursor)
            var moved = false
            var lineStart = startLine
            for _ in 0..<n {
                guard let next = targetLineStart else { break }
                moved = true
                lineStart = next
                targetLineStart = down
                    ? doc.followingLineStart(after: next)
                    : doc.previousLineStart(before: next)
            }
            guard moved else {
                return VimMotionResult(target: cursor, kind: .linewise, moved: false)
            }
            let info = doc.lineInfo(at: lineStart)
            let dest = doc.offsetInLine(
                lineStart: info.start,
                lineEnd: info.endExcludingNewline,
                graphemeColumn: goal
            )
            return VimMotionResult(target: dest, kind: .linewise, moved: true)
        case "w":
            let t = nextWordStart(doc: doc, from: cursor, big: false, count: n)
            return VimMotionResult(target: t, kind: .wordForward(big: false), moved: t != cursor)
        case "W":
            let t = nextWordStart(doc: doc, from: cursor, big: true, count: n)
            return VimMotionResult(target: t, kind: .wordForward(big: true), moved: t != cursor)
        case "b":
            let t = prevWordStart(doc: doc, from: cursor, big: false, count: n)
            return VimMotionResult(target: t, kind: .exclusive, moved: t != cursor)
        case "B":
            let t = prevWordStart(doc: doc, from: cursor, big: true, count: n)
            return VimMotionResult(target: t, kind: .exclusive, moved: t != cursor)
        case "e":
            let t = wordEnd(doc: doc, from: cursor, big: false, count: n)
            return VimMotionResult(target: t, kind: .inclusive, moved: t != cursor)
        case "E":
            let t = wordEnd(doc: doc, from: cursor, big: true, count: n)
            return VimMotionResult(target: t, kind: .inclusive, moved: t != cursor)
        case "0":
            let t = doc.lineStart(at: cursor)
            return VimMotionResult(target: t, kind: .exclusive, moved: t != cursor)
        case "^":
            let t = doc.firstNonBlankOfLine(at: cursor)
            return VimMotionResult(target: t, kind: .exclusive, moved: t != cursor)
        case "$":
            var lineCursor = cursor
            if n > 1 {
                for _ in 1..<n {
                    if let next = doc.followingLineStart(after: lineCursor) {
                        lineCursor = next
                    } else { break }
                }
            }
            let t = doc.lastGraphemeStartOfLine(at: lineCursor)
            return VimMotionResult(target: t, kind: .inclusive, moved: true)
        case "G":
            let total = doc.totalLineCount()
            let lineIndex = count == 0 ? total - 1 : min(max(count - 1, 0), total - 1)
            guard let start = doc.lineStart(atLineIndex: lineIndex) else {
                return VimMotionResult(target: cursor, kind: .linewise, moved: false)
            }
            return VimMotionResult(target: doc.firstNonBlankOfLine(at: start), kind: .linewise, moved: true)
        case "{":
            let t = prevParagraphLine(doc: doc, from: cursor)
            return VimMotionResult(target: t, kind: .linewiseExclusive, moved: t != cursor)
        case "}":
            let t = nextParagraphLine(doc: doc, from: cursor)
            return VimMotionResult(target: t, kind: .linewiseExclusive, moved: t != cursor)
        case "%":
            if let t = matchBracket(doc: doc, from: cursor) {
                return VimMotionResult(target: t, kind: .inclusive, moved: t != cursor)
            }
            return VimMotionResult(target: cursor, kind: .inclusive, moved: false)
        default:
            return nil
        }
    }

    static func ggTarget(doc: VimDocument, count: Int?) -> Int {
        let lineIndex = ((count ?? 1) - 1)
        let start = doc.lineStart(atLineIndex: max(lineIndex, 0)) ?? 0
        return doc.firstNonBlankOfLine(at: start)
    }

    /// Paragraph motion `{`: previous blank line (or document start).
    static func prevParagraphLine(doc: VimDocument, from cursor: Int) -> Int {
        guard var p = doc.previousLineStart(before: doc.lineStart(at: cursor)) else { return 0 }
        while true {
            if doc.lineInfo(at: p).isEmpty { return p }
            guard let prev = doc.previousLineStart(before: p) else { return 0 }
            p = prev
        }
    }

    /// Paragraph motion `}`: next blank line (or document end line).
    static func nextParagraphLine(doc: VimDocument, from cursor: Int) -> Int {
        guard var p = doc.followingLineStart(after: cursor) else {
            // Last line: go to its start (Vim lands at the paragraph end).
            return doc.lineStart(at: doc.length)
        }
        while p < doc.length {
            if doc.lineInfo(at: p).isEmpty { return p }
            guard let next = doc.followingLineStart(after: p) else {
                return doc.lineStart(at: p)
            }
            p = next
        }
        return p
    }

    // MARK: - Brackets

    static func bracketPair(for char: String) -> (open: String, close: String)? {
        switch char {
        case "(": return ("(", ")")
        case ")": return ("(", ")")
        case "[": return ("[", "]")
        case "]": return ("[", "]")
        case "{": return ("{", "}")
        case "}": return ("{", "}")
        default: return nil
        }
    }

    static func matchBracket(doc: VimDocument, from cursor: Int) -> Int? {
        guard let under = doc.grapheme(at: cursor) else { return nil }
        var searchFrom = cursor
        if bracketPair(for: under) == nil {
            // Vim: search forward on the line for a bracket.
            let lineEnd = doc.line(at: cursor).endExcludingNewline
            var found: Int?
            var p = cursor
            while p < lineEnd {
                if let g = doc.grapheme(at: p), bracketPair(for: g) != nil { found = p; break }
                p = doc.nextBoundary(after: p)
            }
            guard let f = found else { return nil }
            searchFrom = f
        }
        guard let g = doc.grapheme(at: searchFrom), let pair = bracketPair(for: g) else { return nil }
        if g == pair.open {
            return scanForwardForMatch(doc: doc, from: searchFrom, pair: pair)
        } else {
            return scanBackwardForMatch(doc: doc, from: searchFrom, pair: pair)
        }
    }

    static func scanForwardForMatch(doc: VimDocument, from start: Int, pair: (open: String, close: String)) -> Int? {
        var depth = 0
        var p = start
        while p < doc.length {
            guard let g = doc.grapheme(at: p) else { break }
            if g == pair.open { depth += 1 }
            if g == pair.close {
                depth -= 1
                if depth == 0 { return p }
            }
            p = doc.nextBoundary(after: p)
        }
        return nil
    }

    static func scanBackwardForMatch(doc: VimDocument, from start: Int, pair: (open: String, close: String)) -> Int? {
        var depth = 0
        var p = start
        while p >= 0 {
            guard let g = doc.grapheme(at: p) else { break }
            if g == pair.close { depth += 1 }
            if g == pair.open {
                depth -= 1
                if depth == 0 { return p }
            }
            if p == 0 { break }
            p = doc.prevBoundary(before: p)
        }
        return nil
    }

    // MARK: - f F t T ; ,

    static func findChar(
        doc: VimDocument,
        from cursor: Int,
        char: Character,
        kind: VimFindKind,
        count: Int
    ) -> VimMotionResult? {
        let line = doc.line(at: cursor)
        let forward = kind == .forwardChar || kind == .forwardTill
        var p = cursor
        var found: Int?
        for _ in 0..<max(count, 1) {
            found = nil
            if forward {
                p = doc.nextBoundary(after: p)
                while p < line.endExcludingNewline {
                    if doc.grapheme(at: p) == String(char) { found = p; break }
                    p = doc.nextBoundary(after: p)
                }
            } else {
                guard p > line.start else { break }
                p = doc.prevBoundary(before: p)
                while p >= line.start {
                    if doc.grapheme(at: p) == String(char) { found = p; break }
                    if p == line.start { break }
                    p = doc.prevBoundary(before: p)
                }
            }
            guard found != nil else { break }
        }
        guard let hit = found else {
            return VimMotionResult(target: cursor, kind: .exclusive, moved: false)
        }
        switch kind {
        case .forwardChar:
            return VimMotionResult(target: hit, kind: .inclusive, moved: true)
        case .backwardChar:
            return VimMotionResult(target: hit, kind: .inclusive, moved: true)
        case .forwardTill:
            let t = doc.prevBoundary(before: hit)
            return VimMotionResult(target: t, kind: .inclusive, moved: t != cursor)
        case .backwardTill:
            let t = doc.nextBoundary(after: hit)
            let clamped = doc.clampNormalCursor(t)
            return VimMotionResult(target: clamped, kind: .inclusive, moved: clamped != cursor)
        }
    }
}
