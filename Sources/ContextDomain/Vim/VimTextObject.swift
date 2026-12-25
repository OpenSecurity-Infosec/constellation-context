import Foundation

struct VimTextObjectRange: Equatable {
    var range: NSRange
    var linewise: Bool
}

public enum VimTextObject: Sendable {

    /// Range of a quoted string on the cursor's line. `around` includes
    /// the quotes (and, in the engine, trailing whitespace).
    ///
    /// Pairs are scanned left to right on the line; a backslash escapes
    /// the next whole grapheme (so `\\` is an escaped backslash and a
    /// following quote still counts, and skipping never lands inside
    /// an emoji). An unpaired final quote is ignored. The pair chosen
    /// is the first whose closing quote is at or after the cursor, so
    /// a cursor before the quotes (or between pairs) jumps forward to
    /// the next pair, as Vim does. No pair at/after the cursor: nil.
    public static func quoted(_ quote: Character, around: Bool, in text: String, at cursor: Int) -> NSRange? {
        guard let family = QuoteFamily(quote) else { return nil }
        let doc = VimDocument(text)
        guard cursor >= 0, cursor <= doc.length else { return nil }
        let line = doc.lineInfo(at: min(cursor, doc.length))
        var pairs: [(open: Int, close: Int)] = []
        var open: Int?
        var i = line.start
        while i < line.endExcludingNewline {
            guard let g = doc.grapheme(at: i) else { break }
            if g == "\\" {
                i = doc.nextBoundary(after: doc.nextBoundary(after: i))
                continue
            }
            if open == nil, g == family.open {
                open = i
            } else if let o = open, g == family.close {
                pairs.append((o, i))
                open = nil
            }
            i = doc.nextBoundary(after: i)
        }
        for pair in pairs where cursor <= pair.close {
            if around {
                return NSRange(location: pair.open, length: pair.close - pair.open + 1)
            }
            return NSRange(location: pair.open + 1, length: max(pair.close - pair.open - 1, 0))
        }
        return nil
    }

    /// Quote families pair an opening glyph with its closing glyph.
    /// Straight quotes pair with themselves. Curly quotes are their own
    /// families, so `ci\u{201D}` finds a \u{201C}...\u{201D} pair in prose.
    struct QuoteFamily {
        var open: String
        var close: String
        init?(_ quote: Character) {
            switch quote {
            case "\"", "\u{201C}", "\u{201D}":
                if quote == "\"" { open = "\""; close = "\"" }
                else { open = "\u{201C}"; close = "\u{201D}" }
            case "'", "\u{2018}", "\u{2019}":
                if quote == "'" { open = "'"; close = "'" }
                else { open = "\u{2018}"; close = "\u{2019}" }
            case "`":
                open = "`"; close = "`"
            default:
                return nil
            }
        }
    }

    // MARK: - Dispatch

    static func object(
        prefix: Character,
        char: Character,
        doc: VimDocument,
        cursor: Int,
        count: Int
    ) -> VimTextObjectRange? {
        let around = prefix == "a"
        switch char {
        case "w":
            return wordObject(doc: doc, cursor: cursor, big: false, around: around)
        case "W":
            return wordObject(doc: doc, cursor: cursor, big: true, around: around)
        case "\"", "'", "`", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}":
            guard let r = quoted(char, around: around, in: doc.string, at: cursor) else { return nil }
            var result = r
            if around { result = extendQuoteAround(doc: doc, range: r) }
            return VimTextObjectRange(range: result, linewise: false)
        case "(", ")", "[", "]", "{", "}", "<", ">":
            return bracketObject(doc: doc, cursor: cursor, char: char, around: around, count: count)
        case "s":
            return sentenceObject(doc: doc, cursor: cursor, around: around)
        case "p":
            return paragraphObject(doc: doc, cursor: cursor, around: around)
        case "t":
            return tagObject(doc: doc, cursor: cursor, around: around)
        case "l":
            return listItemObject(doc: doc, cursor: cursor, around: around)
        case "h":
            return headingObject(doc: doc, cursor: cursor, around: around)
        default:
            return nil
        }
    }

    /// Vim's `a"` takes trailing whitespace after the closing quote,
    /// or leading whitespace before the opening quote when there is none.
    static func extendQuoteAround(doc: VimDocument, range: NSRange) -> NSRange {
        let lineEnd = doc.line(at: range.location).endExcludingNewline
        var end = NSMaxRange(range)
        var trailing = end
        while trailing < lineEnd, doc.classAt(trailing) == .blank {
            trailing = doc.nextBoundary(after: trailing)
        }
        if trailing > end { return NSRange(location: range.location, length: trailing - range.location) }
        let lineStart = doc.lineStart(at: range.location)
        var start = range.location
        while start > lineStart {
            let prev = doc.prevBoundary(before: start)
            guard doc.classAt(prev) == .blank else { break }
            start = prev
        }
        return NSRange(location: start, length: NSMaxRange(range) - start)
    }

    // MARK: - Words

    static func wordObject(doc: VimDocument, cursor: Int, big: Bool, around: Bool) -> VimTextObjectRange? {
        guard cursor < doc.length, let cls = doc.classAt(cursor) else { return nil }
        if cls == .newline { return nil }
        let line = doc.line(at: cursor)
        func sameRun(_ offset: Int) -> Bool {
            guard let c = doc.classAt(offset) else { return false }
            if big { return c != .blank && c != .newline }
            return c == cls
        }
        var start = cursor
        while start > line.start {
            let prev = doc.prevBoundary(before: start)
            guard sameRun(prev) else { break }
            start = prev
        }
        var end = cursor
        while end < line.endExcludingNewline, sameRun(end) {
            end = doc.nextBoundary(after: end)
        }
        if !around {
            return VimTextObjectRange(range: NSRange(location: start, length: end - start), linewise: false)
        }
        var trailEnd = end
        while trailEnd < line.endExcludingNewline, doc.classAt(trailEnd) == .blank {
            trailEnd = doc.nextBoundary(after: trailEnd)
        }
        if trailEnd > end {
            return VimTextObjectRange(range: NSRange(location: start, length: trailEnd - start), linewise: false)
        }
        var leadStart = start
        while leadStart > line.start {
            let prev = doc.prevBoundary(before: leadStart)
            guard doc.classAt(prev) == .blank else { break }
            leadStart = prev
        }
        return VimTextObjectRange(range: NSRange(location: leadStart, length: end - leadStart), linewise: false)
    }

    // MARK: - Brackets

    static func bracketObject(
        doc: VimDocument,
        cursor: Int,
        char: Character,
        around: Bool,
        count: Int
    ) -> VimTextObjectRange? {
        let pair: (open: String, close: String)
        switch char {
        case "(", ")": pair = ("(", ")")
        case "[", "]": pair = ("[", "]")
        case "{", "}": pair = ("{", "}")
        case "<", ">": pair = ("<", ">")
        default: return nil
        }
        var searchCursor = cursor
        var found: (open: Int, close: Int)?
        for _ in 0..<max(count, 1) {
            guard let enclosing = enclosingPair(doc: doc, cursor: searchCursor, pair: pair) else { return nil }
            found = enclosing
            if enclosing.open == 0 { break }
            searchCursor = doc.prevBoundary(before: enclosing.open)
        }
        guard let f = found else { return nil }
        if around {
            return VimTextObjectRange(
                range: NSRange(location: f.open, length: f.close - f.open + 1),
                linewise: false
            )
        }
        return VimTextObjectRange(
            range: NSRange(location: f.open + 1, length: max(f.close - f.open - 1, 0)),
            linewise: false
        )
    }

    static func enclosingPair(
        doc: VimDocument,
        cursor: Int,
        pair: (open: String, close: String)
    ) -> (open: Int, close: Int)? {
        var depth = 0
        var openFound: Int?
        var p = min(cursor, doc.length)
        if p >= doc.length, doc.length > 0 { p = doc.prevBoundary(before: doc.length) }
        while p >= 0 {
            if let g = doc.grapheme(at: p) {
                if g == pair.close { depth += 1 }
                if g == pair.open {
                    if depth == 0 { openFound = p; break }
                    depth -= 1
                }
            }
            if p == 0 { break }
            p = doc.prevBoundary(before: p)
        }
        if let open = openFound {
            if let close = VimMotion.scanForwardForMatch(doc: doc, from: open, pair: pair) {
                return (open, close)
            }
            return nil
        }
        var q = cursor
        while q < doc.length {
            if doc.grapheme(at: q) == pair.open {
                if let close = VimMotion.scanForwardForMatch(doc: doc, from: q, pair: pair) {
                    return (q, close)
                }
                return nil
            }
            q = doc.nextBoundary(after: q)
        }
        return nil
    }

    // MARK: - Sentences and paragraphs

    static func sentenceObject(doc: VimDocument, cursor: Int, around: Bool) -> VimTextObjectRange? {
        var boundaries: [(start: Int, end: Int)] = []
        var sentenceStart = 0
        var p = 0
        while p < doc.length {
            guard let g = doc.grapheme(at: p) else { break }
            if g == "." || g == "!" || g == "?" {
                var end = doc.nextBoundary(after: p)
                while end < doc.length, let h = doc.grapheme(at: end),
                      h == "\"" || h == "'" || h == ")" || h == "]" || h == "}" {
                    end = doc.nextBoundary(after: end)
                }
                let nextClass = doc.classAt(end)
                if end >= doc.length || nextClass == .blank || nextClass == .newline {
                    boundaries.append((sentenceStart, end))
                    sentenceStart = end
                }
                p = end
            } else {
                p = doc.nextBoundary(after: p)
            }
        }
        if sentenceStart < doc.length {
            boundaries.append((sentenceStart, doc.length))
        }
        for b in boundaries where cursor < b.end {
            return sentenceRange(doc: doc, b: b, around: around)
        }
        if let last = boundaries.last {
            return sentenceRange(doc: doc, b: last, around: around)
        }
        return VimTextObjectRange(range: NSRange(location: 0, length: doc.length), linewise: false)
    }

    static func sentenceRange(doc: VimDocument, b: (start: Int, end: Int), around: Bool) -> VimTextObjectRange {
        var start = b.start
        while start < b.end, let c = doc.classAt(start), c == .blank || c == .newline {
            start = doc.nextBoundary(after: start)
        }
        var end = b.end
        if around {
            while end < doc.length, let c = doc.classAt(end), c == .blank {
                end = doc.nextBoundary(after: end)
            }
        }
        return VimTextObjectRange(range: NSRange(location: start, length: max(end - start, 0)), linewise: false)
    }

    static func paragraphObject(doc: VimDocument, cursor: Int, around: Bool) -> VimTextObjectRange? {
        let cursorLine = doc.lineInfo(at: min(cursor, doc.length))
        let cursorBlank = cursorLine.isEmpty
        var start = cursorLine.start
        while start > 0 {
            guard let prevStart = doc.previousLineStart(before: start) else { break }
            let prev = doc.lineInfo(at: prevStart)
            guard prev.isEmpty == cursorBlank else { break }
            start = prevStart
        }
        var end = cursorLine.endIncludingNewline
        while end < doc.length {
            let next = doc.lineInfo(at: end)
            guard next.isEmpty == cursorBlank else { break }
            end = next.endIncludingNewline
        }
        var resultEnd = end
        if around, !cursorBlank {
            while resultEnd < doc.length {
                let next = doc.lineInfo(at: resultEnd)
                guard next.isEmpty else { break }
                resultEnd = next.endIncludingNewline
            }
        }
        return VimTextObjectRange(
            range: NSRange(location: start, length: resultEnd - start),
            linewise: true
        )
    }

    // MARK: - Tags

    struct TagToken {
        var start: Int
        var end: Int // one past '>'
        var name: String
        var isClose: Bool
        var isSelfClosing: Bool
    }

    static func tagTokens(doc: VimDocument) -> [TagToken] {
        var tokens: [TagToken] = []
        var p = 0
        while p < doc.length {
            if doc.grapheme(at: p) == "<" {
                var q = doc.nextBoundary(after: p)
                var isClose = false
                if doc.grapheme(at: q) == "/" {
                    isClose = true
                    q = doc.nextBoundary(after: q)
                }
                var name = ""
                while q < doc.length {
                    guard let g = doc.grapheme(at: q) else { break }
                    if g.first?.isLetter == true || (!name.isEmpty && (g.first?.isNumber == true || g == "-")) {
                        name += g
                        q = doc.nextBoundary(after: q)
                    } else { break }
                }
                if !name.isEmpty {
                    var r = q
                    var foundEnd: Int?
                    var selfClosing = false
                    while r < doc.length {
                        guard let g = doc.grapheme(at: r) else { break }
                        if g == ">" { foundEnd = doc.nextBoundary(after: r); break }
                        if g == "/" {
                            let next = doc.nextBoundary(after: r)
                            if doc.grapheme(at: next) == ">" { selfClosing = true }
                        }
                        if g == "\n" { break }
                        r = doc.nextBoundary(after: r)
                    }
                    if let end = foundEnd {
                        tokens.append(TagToken(start: p, end: end, name: name.lowercased(), isClose: isClose, isSelfClosing: selfClosing))
                        p = end
                        continue
                    }
                }
            }
            p = doc.nextBoundary(after: p)
        }
        return tokens
    }

    static func tagObject(doc: VimDocument, cursor: Int, around: Bool) -> VimTextObjectRange? {
        let tokens = tagTokens(doc: doc)
        // Match opens with closes using a stack.
        var pairs: [(open: TagToken, close: TagToken)] = []
        var stack: [TagToken] = []
        for token in tokens {
            if token.isSelfClosing { continue }
            if token.isClose {
                if let idx = stack.lastIndex(where: { $0.name == token.name }) {
                    let open = stack[idx]
                    pairs.append((open, token))
                    stack.removeSubrange(idx...)
                }
            } else {
                stack.append(token)
            }
        }
        // Innermost pair containing the cursor, else the next pair.
        let containing = pairs.filter { cursor >= $0.open.end && cursor < $0.close.start }
            .min(by: { ($0.close.start - $0.open.end) < ($1.close.start - $1.open.end) })
        let chosen = containing ?? pairs.filter { $0.open.start > cursor }.min(by: { $0.open.start < $1.open.start })
        guard let pair = chosen else { return nil }
        if around {
            return VimTextObjectRange(
                range: NSRange(location: pair.open.start, length: pair.close.end - pair.open.start),
                linewise: false
            )
        }
        return VimTextObjectRange(
            range: NSRange(location: pair.open.end, length: max(pair.close.start - pair.open.end, 0)),
            linewise: false
        )
    }

    // MARK: - Markdown list items (il / al)

    struct ListItem {
        var startLineStart: Int
        var contentStart: Int
        var indent: Int
        var endExcludingNewline: Int
    }

    static func listMarker(_ line: String) -> (indent: Int, markerEnd: Int)? {
        var indent = 0
        var rest = line[..<line.endIndex]
        let whole = line
        var idx = whole.startIndex
        while idx < whole.endIndex, whole[idx] == " " {
            indent += 1
            idx = whole.index(after: idx)
        }
        rest = whole[idx...]
        let first = rest.first
        if first == "-" || first == "*" || first == "+" {
            let after = rest.index(after: rest.startIndex)
            guard after == rest.endIndex || rest[after] == " " else { return nil }
            var end = after
            while end < rest.endIndex, rest[end] == " " { end = rest.index(after: end) }
            return (indent, indent + rest.distance(from: rest.startIndex, to: end))
        }
        // Numbered: digits then '.' or ')' then space.
        var j = rest.startIndex
        var digits = 0
        while j < rest.endIndex, rest[j].isNumber {
            digits += 1
            j = rest.index(after: j)
        }
        if digits > 0, j < rest.endIndex, rest[j] == "." || digits > 0 && j < rest.endIndex && rest[j] == ")" {
            var end = rest.index(after: j)
            guard end == rest.endIndex || rest[end] == " " else { return nil }
            while end < rest.endIndex, rest[end] == " " { end = rest.index(after: end) }
            return (indent, indent + rest.distance(from: rest.startIndex, to: end))
        }
        return nil
    }

    static func listItemObject(doc: VimDocument, cursor: Int, around: Bool) -> VimTextObjectRange? {
        // Find candidate item starts at or before the cursor line.
        var starts: [(lineStart: Int, indent: Int, contentStart: Int)] = []
        var p = 0
        var lineIdx = 0
        let cursorLineIdx = doc.lineIndex(of: cursor)
        while p <= doc.length {
            let info = doc.lineInfo(at: p)
            let text = doc.lineText(at: p)
            if let m = listMarker(text) {
                starts.append((info.start, m.indent, info.start + m.markerEnd))
            }
            lineIdx += 1
            if lineIdx > cursorLineIdx && p > cursor { break }
            if info.endIncludingNewline >= doc.length { break }
            p = info.endIncludingNewline
        }
        guard let item = starts.last(where: { $0.lineStart <= doc.lineStart(at: cursor) }) else { return nil }
        // Item ends before the next item at indent <= this indent, a
        // heading, or a nonblank line dedented below the content.
        var end = doc.length
        var q = doc.followingLineStart(after: item.lineStart) ?? doc.length
        var lastNonBlankEnd = doc.lineInfo(at: min(item.lineStart, doc.length)).endExcludingNewline
        while q < doc.length {
            let info = doc.lineInfo(at: q)
            let text = doc.lineText(at: q)
            let stripped = text.trimmingCharacters(in: .whitespaces)
            if stripped.hasPrefix("#"), headingLevel(text) != nil {
                end = info.start
                break
            }
            if let m = listMarker(text), m.indent <= item.indent {
                end = info.start
                break
            }
            if !info.isEmpty {
                let lineIndent = text.prefix(while: { $0 == " " }).count
                if lineIndent <= item.indent, stripped.first.map({ $0 != "-" && $0 != "*" && $0 != "+" }) ?? false,
                   listMarker(text) == nil {
                    end = info.start
                    break
                }
                lastNonBlankEnd = info.endExcludingNewline
            }
            if info.endIncludingNewline >= doc.length { end = doc.length; break }
            q = info.endIncludingNewline
        }
        if end == doc.length, q >= doc.length {
            // keep lastNonBlankEnd as the end
        }
        let itemEnd = min(lastNonBlankEnd, end == doc.length ? lastNonBlankEnd : end)
        if around {
            var endWithNewline = itemEnd
            if endWithNewline < doc.length, doc.grapheme(at: endWithNewline) == "\n" {
                endWithNewline += 1
            }
            return VimTextObjectRange(
                range: NSRange(location: item.lineStart, length: max(endWithNewline - item.lineStart, 0)),
                linewise: true
            )
        }
        return VimTextObjectRange(
            range: NSRange(location: item.contentStart, length: max(itemEnd - item.contentStart, 0)),
            linewise: false
        )
    }

    static func headingLevel(_ line: String) -> Int? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard level >= 1, level <= 6 else { return nil }
        let idx = line.index(line.startIndex, offsetBy: level, limitedBy: line.endIndex)
        guard let i = idx else { return nil }
        if i == line.endIndex { return level }
        return line[i] == " " ? level : nil
    }

    // MARK: - Markdown heading sections (ih / ah)

    static func headingObject(doc: VimDocument, cursor: Int, around: Bool) -> VimTextObjectRange? {
        let cursorLineStart = doc.lineStart(at: cursor)
        var headingStart: Int?
        var headingLevelValue = 0
        var headingEnd = 0
        var p = 0
        var sectionEnd = doc.length
        var foundHeading = false
        while p <= doc.length {
            let info = doc.lineInfo(at: p)
            if let level = headingLevel(doc.lineText(at: p)) {
                if !foundHeading, p <= cursorLineStart {
                    headingStart = p
                    headingLevelValue = level
                    headingEnd = info.endIncludingNewline
                    foundHeading = true
                } else if foundHeading, level <= headingLevelValue {
                    sectionEnd = p
                    break
                }
            }
            if info.endIncludingNewline >= doc.length { break }
            p = info.endIncludingNewline
        }
        guard let hStart = headingStart else { return nil }
        // Trim trailing blank lines from the section body.
        var bodyEnd = sectionEnd
        while bodyEnd > headingEnd {
            let prevInfo = doc.lineInfo(at: doc.prevBoundary(before: bodyEnd))
            // prevInfo is the line containing the char before bodyEnd;
            // walk back over blank lines (their newline included).
            if prevInfo.isEmpty, prevInfo.endIncludingNewline == bodyEnd {
                bodyEnd = prevInfo.start
            } else if prevInfo.isEmpty {
                bodyEnd = prevInfo.start
            } else {
                break
            }
            if bodyEnd <= headingEnd { break }
        }
        if around {
            let end = bodyEnd > headingEnd ? bodyEnd : headingEnd
            return VimTextObjectRange(
                range: NSRange(location: hStart, length: max(end - hStart, 0)),
                linewise: true
            )
        }
        let start = min(headingEnd, doc.length)
        let end = bodyEnd > headingEnd ? bodyEnd : start
        return VimTextObjectRange(
            range: NSRange(location: start, length: max(end - start, 0)),
            linewise: true
        )
    }

    static func trimTrailingNewline(doc: VimDocument, end: Int) -> Int {
        var e = end
        if e > 0, doc.grapheme(at: doc.prevBoundary(before: e)) == "\n" {
            e = doc.prevBoundary(before: e)
        }
        return e
    }
}
