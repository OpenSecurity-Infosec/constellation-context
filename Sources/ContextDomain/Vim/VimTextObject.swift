import Foundation

/// Text objects: what `iw`, `a"` or `ip` cover. Without a selection, the
/// result runs from `start` to the cursor, like a motion. In visual mode the
/// selection itself changes, and grows when the object is asked for again.
extension VimMachine {
    mutating func object(_ command: VimCommand) -> VimReach? {
        state.column = nil
        let around = command.name.first == "a"
        let times = command.times
        switch command.name.last {
        case "w": return wordObject(times, around: around, big: false)
        case "W": return wordObject(times, around: around, big: true)
        case "s": return sentenceObject(times, around: around)
        case "p": return paragraphObject(times, around: around)
        case "b", "(", ")": return blockObject(times, around: around, open: 0x28, close: 0x29)
        case "B", "{", "}": return blockObject(times, around: around, open: 0x7B, close: 0x7D)
        case "[", "]": return blockObject(times, around: around, open: 0x5B, close: 0x5D)
        case "<", ">": return blockObject(times, around: around, open: 0x3C, close: 0x3E)
        case "t": return tagObject(times, around: around)
        case "\"": return quoteObject(times, around: around, quote: 0x22)
        case "'": return quoteObject(times, around: around, quote: 0x27)
        case "`": return quoteObject(times, around: around, quote: 0x60)
        case "“", "”": return curlyQuoteObject(around: around, open: 0x201C, close: 0x201D)
        case "‘", "’": return curlyQuoteObject(around: around, open: 0x2018, close: 0x2019)
        case "l": return listItemObject(around: around)
        case "h": return sectionObject(around: around)
        default: return nil
        }
    }

    private var selecting: Bool { state.mode.isVisual }
    private var hasSelection: Bool { selecting && state.anchor != cursor }

    /// A finished object that isn't a visual extension.
    private mutating func choose(_ start: Int, linewise: Bool = false, inclusive: Bool) -> VimReach {
        if selecting {
            state.anchor = start
            state.mode = linewise ? .visualLine : .visual
        }
        return VimReach(start: start, linewise: linewise, inclusive: inclusive)
    }

    // MARK: Words

    private mutating func wordObject(_ times: Int, around: Bool, big: Bool) -> VimReach? {
        var remaining = times
        var start = cursor
        var inclusive = true
        var wantsBlanks = false

        if !hasSelection {
            backInLine(big: big)
            start = cursor
            if (text.kind(cursor, big: big) == 0) == around {
                guard wordEnd(1, big: big, stop: true, stopsAtEmptyLine: true) else { return nil }
            } else {
                _ = wordForward(1, big: big, operating: true)
                if cursor == text.lineStart(cursor) {
                    _ = text.backwardSkippingEnd(&cursor)
                } else {
                    cursor = text.previous(cursor)
                }
                wantsBlanks = around
            }
            if selecting { state.anchor = start }
            remaining -= 1
        }

        while remaining > 0 {
            inclusive = true
            if selecting, cursor < state.anchor {
                if text.backwardSkippingEnd(&cursor) == .blocked { return nil }
                if around != (text.kind(cursor, big: big) != 0) {
                    guard wordBackward(1, big: big, stop: true) else { return nil }
                } else {
                    guard wordEndBackward(1, big: big, staysInLine: true) else { return nil }
                    _ = text.forwardSkippingEnd(&cursor)
                }
            } else {
                if text.forwardSkippingEnd(&cursor) == .blocked { return nil }
                if around != (text.kind(cursor, big: big) == 0) {
                    if !wordForward(1, big: big, operating: true), remaining > 1 { return nil }
                    if cursor > text.lineStart(cursor) {
                        cursor = text.previous(cursor)
                    } else {
                        inclusive = false
                    }
                } else {
                    guard wordEnd(1, big: big, stop: true, stopsAtEmptyLine: true) else { return nil }
                }
            }
            remaining -= 1
        }

        // No blanks after the word: take the ones before it instead, but
        // not the line's indentation.
        if wantsBlanks, text.kind(cursor, big: big) != 0 || (cursor == text.lineStart(cursor) && !inclusive) {
            let end = cursor
            cursor = start
            if cursor > text.lineStart(cursor) {
                cursor = text.previous(cursor)
                backInLine(big: big)
                if text.kind(cursor, big: big) == 0, cursor > text.lineStart(cursor) {
                    start = cursor
                    if selecting { state.anchor = start }
                }
            }
            cursor = end
        }
        if selecting { state.mode = .visual }
        return VimReach(start: start, inclusive: inclusive)
    }

    /// To the start of the word or run of blanks under the cursor.
    private mutating func backInLine(big: Bool) {
        let kind = text.kind(cursor, big: big)
        let start = text.lineStart(cursor)
        while cursor > start {
            let before = text.previous(cursor)
            if text.kind(before, big: big) != kind { break }
            cursor = before
        }
    }

    // MARK: Sentences

    private func firstBlank(before offset: Int) -> Int {
        var at = offset
        while text.backwardSkippingEnd(&at) != .blocked {
            if !text.isBlank(at) {
                _ = text.forwardSkippingEnd(&at)
                break
            }
        }
        return at
    }

    private mutating func toSentence(forward: Bool) {
        guard let target = sentence(from: cursor, forward: forward, times: 1) else { return }
        markJump()
        cursor = target
    }

    private mutating func overSentences(_ count: Int, startsAtSentence: Bool) {
        var atSentence = startsAtSentence
        var remaining = count
        var recent = [-1, -1]
        while remaining > 0 {
            remaining -= 1
            toSentence(forward: true)
            if atSentence { cursor = firstBlank(before: cursor) }
            if remaining == 0 || atSentence { _ = text.backwardSkippingEnd(&cursor) }
            atSentence.toggle()
            // Going round in circles at the end: a huge count changes nothing.
            if cursor == recent[0], remaining > 2 { remaining = 2 - remaining % 2 }
            recent = [recent[1], cursor]
        }
    }

    private mutating func sentenceObject(_ times: Int, around: Bool) -> VimReach? {
        let origin = cursor
        if hasSelection {
            extendSentences(times, around: around, from: origin)
            return VimReach(start: state.anchor, inclusive: true)
        }

        var start = origin
        var at = origin
        toSentence(forward: true)
        while text.isBlank(at) {
            if text.forwardSkippingEnd(&at) == .blocked { break }
        }
        let startsOnBlank = at == cursor
        if startsOnBlank {
            start = firstBlank(before: start)
        } else {
            toSentence(forward: false)
            start = cursor
        }
        let count = around ? min(times, VimParser.countLimit) * 2 : times - (startsOnBlank ? 1 : 0)
        if count > 0 {
            overSentences(count, startsAtSentence: true)
        } else {
            _ = text.backwardSkippingEnd(&cursor)
        }
        if around {
            if startsOnBlank {
                cursor = firstBlank(before: cursor)
                if text.isBlank(cursor) { _ = text.backwardSkippingEnd(&cursor) }
            } else if !text.isBlank(cursor) {
                start = firstBlank(before: start)
            }
        }
        if selecting {
            // A single blank before a sentence: as good as nothing.
            if start == cursor {
                extendForward(around ? times * 2 : times, from: at, back: start)
                return VimReach(start: state.anchor, linewise: state.mode == .visualLine, inclusive: true)
            }
            return choose(start, inclusive: true)
        }
        // Include the line break after the sentence, if there is one.
        let inclusive = text.forwardSkippingEnd(&cursor) == .blocked
        if inclusive { cursor = settled(cursor) }
        return VimReach(start: start, inclusive: inclusive)
    }

    private mutating func extendSentences(_ times: Int, around: Bool, from origin: Int) {
        var count = around ? times * 2 : times
        var at = origin
        cursor = origin
        toSentence(forward: true)
        if origin < state.anchor {
            var atStart = true
            _ = text.backwardSkippingEnd(&at)
            while at < cursor {
                if !text.isBlank(at) {
                    atStart = false
                    break
                }
                _ = text.forwardSkippingEnd(&at)
            }
            if !atStart {
                toSentence(forward: false)
                if cursor == origin { atStart = true } else { toSentence(forward: true) }
            }
            var recent = [-1, -1]
            while count > 0 {
                if atStart { cursor = firstBlank(before: cursor) }
                if !atStart || (!around && !text.isBlank(cursor)) { toSentence(forward: false) }
                atStart.toggle()
                count -= 1
                if cursor == recent[0], count > 2 { count = 2 - count % 2 }
                recent = [recent[1], cursor]
            }
        } else {
            extendForward(count, from: at, back: origin)
        }
    }

    /// The cursor is on the next sentence; `at` is where the selection ends.
    private mutating func extendForward(_ count: Int, from at: Int, back origin: Int) {
        var at = at
        _ = text.forwardSkippingEnd(&at)
        var atStart = true
        if at != cursor {
            atStart = false
            while at < cursor {
                if !text.isBlank(at) {
                    atStart = true
                    break
                }
                _ = text.forwardSkippingEnd(&at)
            }
            if atStart { toSentence(forward: false) } else { cursor = origin }
        }
        overSentences(count, startsAtSentence: atStart)
    }

    // MARK: Paragraphs

    private mutating func paragraphObject(_ times: Int, around: Bool) -> VimReach? {
        var line = text.lineStart(cursor)
        if selecting, line != text.lineStart(state.anchor) {
            return extendParagraphs(times, around: around, from: line)
        }
        let blankInFront = text.isBlankLine(line)
        while let previous = text.previousLine(line), text.isBlankLine(previous) == blankInFront { line = previous }

        // `last` is the last line taken so far; nil before the first line.
        var last: Int?
        var next: Int? = line
        while let candidate = next, text.isBlankLine(candidate) {
            last = candidate
            next = text.nextLine(candidate)
        }
        func take(blank: Bool, _ last: inout Int?, _ next: inout Int?) {
            while let candidate = next, text.isBlankLine(candidate) == blank {
                last = candidate
                next = text.nextLine(candidate)
            }
        }
        var remaining = times - (!around && blankInFront ? 1 : 0)
        while remaining > 0 {
            remaining -= 1
            guard let candidate = next else { return nil }
            let blank = !around && text.isBlankLine(candidate)
            if around || !blank { take(blank: false, &last, &next) }
            if remaining == 0, blankInFront, around { break }
            if around || blank { take(blank: true, &last, &next) }
        }
        guard let last else { return nil }
        if around, !blankInFront, !text.isBlankLine(last) {
            while let previous = text.previousLine(line), text.isBlankLine(previous) { line = previous }
        }
        if selecting, state.mode == .visualLine, line == text.lineStart(cursor),
           text.nextLine(line).map({ text.isBlankLine($0) != blankInFront }) ?? true {
            // `V` has this one line already, so the object is what comes next.
            return extendParagraphs(times, around: around, from: line)
        }
        cursor = last
        // On its own line, the selection's start keeps its column.
        let keeps = selecting && text.lineStart(state.anchor) == line
        return choose(keeps ? state.anchor : line, linewise: true, inclusive: false)
    }

    private mutating func extendParagraphs(_ times: Int, around: Bool, from start: Int) -> VimReach? {
        let backward = start < text.lineStart(state.anchor)
        var line = start
        var complete = true
        func neighbor(_ line: Int) -> Int? { backward ? text.previousLine(line) : text.nextLine(line) }
        for _ in 0..<times {
            guard neighbor(line) != nil else {
                complete = false
                break
            }
            var previousBlank: Bool?
            for _ in 0..<(around ? 2 : 1) {
                guard let next = neighbor(line) else { break }
                let blank = text.isBlankLine(next)
                if previousBlank == blank { break }
                line = next
                while let further = neighbor(line), text.isBlankLine(further) == blank { line = further }
                previousBlank = blank
            }
        }
        cursor = line
        return complete ? VimReach(start: state.anchor, linewise: true) : nil
    }

    // MARK: Brackets

    private mutating func blockObject(_ times: Int, around: Bool, open: UInt16, close: UInt16) -> VimReach? {
        let origin = cursor
        var oldStart = cursor, oldEnd = cursor
        let isBrace = open == 0x7B
        func findOpen(from at: Int) -> Int? { partner(from: at, same: close, other: open, forward: false) }
        func findClose(from at: Int) -> Int? { partner(from: at, same: open, other: close, forward: true) }

        if !hasSelection {
            markJump()
            if isBrace {
                while cursor < text.firstNonBlank(cursor) { cursor += 1 }
            }
            if text.unit(cursor) == open { cursor += 1 }
        } else if state.anchor < cursor {
            oldStart = state.anchor
            cursor = state.anchor
        } else {
            oldEnd = state.anchor
        }

        // Outside any block, the next one is meant.
        let ahead = findOpen(from: cursor) == nil
        var found: Int?
        for _ in 0..<times {
            guard let match = ahead ? partner(from: cursor, same: close, other: open, forward: true) : findOpen(from: cursor) else {
                found = nil
                break
            }
            found = match
            cursor = match
        }
        guard var start = found, let end = findClose(from: start) else {
            cursor = origin
            return nil
        }
        cursor = end

        var ownLine = false
        while !around {
            _ = text.forwardSkippingEnd(&start)
            ownLine = cursor == text.lineStart(cursor)
            _ = text.backwardSkippingEnd(&cursor)
            // A closing bracket on a line of its own keeps its indentation.
            while text.firstNonBlank(cursor) > cursor {
                ownLine = true
                if text.backwardSkippingEnd(&cursor) != .sameLine { break }
            }
            if selecting, cursor < start {
                // Nothing between the brackets.
                cursor = origin
                return nil
            }
            // Already selected: go one block further out.
            guard selecting, start >= oldStart, cursor <= oldEnd, start != cursor else { break }
            cursor = oldStart
            _ = text.backwardSkippingEnd(&cursor)
            guard let outer = findOpen(from: cursor), let outerEnd = findClose(from: outer) else {
                cursor = origin
                return nil
            }
            start = outer
            cursor = outerEnd
        }

        if selecting {
            if ownLine, !text.isLineEnd(cursor) { _ = text.forward(&cursor) }
            return choose(start, inclusive: true)
        }
        if ownLine {
            _ = text.forwardSkippingEnd(&cursor)
            return VimReach(start: start)
        }
        if start <= cursor { return VimReach(start: start, inclusive: true) }
        cursor = start
        return VimReach(start: start)
    }

    // MARK: Quotes

    private func nextQuote(_ offset: Int, end: Int, quote: UInt16, escapes: Bool) -> Int? {
        var at = offset
        while at < end {
            let unit = text.unit(at)
            if escapes, unit == 0x5C {
                at += 1
                if at >= end { return nil }
            } else if unit == quote {
                return at
            }
            at = text.next(at)
        }
        return nil
    }

    private func previousQuote(_ offset: Int, start: Int, quote: UInt16, escapes: Bool = true) -> Int? {
        var at = offset
        while at > start {
            at = text.previous(at)
            var slashes = at
            while escapes, slashes > start, text.unit(slashes - 1) == 0x5C { slashes -= 1 }
            if (at - slashes) % 2 == 1 {
                at = slashes
            } else if text.unit(at) == quote {
                return at
            }
        }
        return nil
    }

    private mutating func quoteObject(_ times: Int, around: Bool, quote: UInt16) -> VimReach? {
        let lineStart = text.lineStart(cursor), lineEnd = text.lineEnd(cursor)
        let empty = !hasSelection
        let backward = selecting && state.anchor > cursor
        var insideQuotes = false, holdsQuote = false
        if !empty {
            guard text.lineStart(state.anchor) == lineStart else { return nil }
            let first = min(state.anchor, cursor), last = max(state.anchor, cursor)
            insideQuotes = first > lineStart && text.unit(first - 1) == quote && last + 1 < lineEnd && text.unit(last + 1) == quote
            holdsQuote = (first...last).contains { $0 < lineEnd && text.unit($0) == quote }
        }

        var open: Int, close: Int
        if !empty, cursor < lineEnd, text.unit(cursor) == quote {
            // On the last quote of what is selected: on to the next string.
            if backward {
                // From the first column on, Vim stays where it is.
                let first = text.unit(lineStart) == quote ? lineStart : nil
                guard let next = previousQuote(cursor, start: lineStart, quote: quote, escapes: false) ?? first else { return nil }
                if let start = previousQuote(next, start: lineStart, quote: quote) ?? first {
                    (open, close) = (start, next)
                } else {
                    (open, close) = (next, cursor)
                }
            } else {
                guard let next = nextQuote(cursor + 1, end: lineEnd, quote: quote, escapes: false) else { return nil }
                if let end = nextQuote(next + 1, end: lineEnd, quote: quote, escapes: true) {
                    (open, close) = (next, end)
                } else {
                    (open, close) = (cursor, next)
                }
            }
        } else if !empty || (cursor < lineEnd && text.unit(cursor) == quote) {
            // Opening or closing? Only pairing from the line's start tells.
            let near = empty ? cursor : backward
                ? previousQuote(cursor, start: lineStart, quote: quote, escapes: false)
                : nextQuote(cursor, end: lineEnd, quote: quote, escapes: false)
            guard let first = near else { return nil }
            var from = lineStart
            while true {
                guard let start = nextQuote(from, end: lineEnd, quote: quote, escapes: false), start <= first,
                      let end = nextQuote(start + 1, end: lineEnd, quote: quote, escapes: true) else { return nil }
                (open, close) = (start, end)
                if first <= end { break }
                from = end + 1
            }
        } else {
            guard let start = previousQuote(cursor, start: lineStart, quote: quote)
                ?? nextQuote(lineStart, end: lineEnd, quote: quote, escapes: false),
                let end = nextQuote(start + 1, end: lineEnd, quote: quote, escapes: true) else { return nil }
            (open, close) = (start, end)
        }

        if around {
            if text.isBlank(close + 1) {
                while text.isBlank(close + 1) { close += 1 }
            } else {
                while open > lineStart, text.isBlank(open - 1) { open -= 1 }
            }
        }
        if !around, times < 2, empty || !insideQuotes { open += 1 }

        var start = open
        if backward {
            // The cursor is the start here, and the anchor may move.
            let anchor = state.anchor
            let anchorOutside = text.unit(anchor) != quote && (anchor >= lineEnd || text.unit(anchor + 1) != quote)
            if insideQuotes || (!holdsQuote && anchorOutside) {
                state.anchor = close
                if around || times > 1 || insideQuotes { _ = text.forward(&state.anchor) }
                _ = text.backward(&state.anchor)
            }
            cursor = open
            state.mode = .visual
            return VimReach(start: state.anchor, inclusive: true)
        }
        if selecting {
            let anchor = state.anchor
            let anchorOutside = text.unit(anchor) != quote && (anchor == lineStart || text.unit(anchor - 1) != quote)
            if empty || (!holdsQuote && (insideQuotes || anchorOutside)) { state.anchor = open } else { start = anchor }
        }
        cursor = close
        var inclusive = false
        if around || times > 1 || (!empty && insideQuotes) { inclusive = text.forward(&cursor) == .lineEnd }
        if selecting {
            _ = text.backward(&cursor)
            state.mode = .visual
        }
        return VimReach(start: start, inclusive: inclusive)
    }

    /// “…” and ‘…’ have an opening and a closing mark, so a pair is a pair;
    /// before it, the object jumps ahead to it. Vim doesn't know these.
    private mutating func curlyQuoteObject(around: Bool, open: UInt16, close: UInt16) -> VimReach? {
        let lineEnd = text.lineEnd(cursor)
        var at = text.lineStart(cursor)
        var opening: Int?
        while at < lineEnd {
            let unit = text.unit(at)
            if unit == open {
                opening = opening ?? at
            } else if unit == close, let start = opening {
                opening = nil
                if cursor <= at {
                    var from = around ? start : start + 1
                    var end = around ? at + 1 : at
                    if around {
                        if text.isBlank(end) {
                            end = text.skipBlanks(end)
                        } else {
                            while from > text.lineStart(from), text.isBlank(from - 1) { from -= 1 }
                        }
                    }
                    cursor = selecting && end > from ? text.previous(end) : end
                    return choose(from, inclusive: selecting)
                }
            }
            at += 1
        }
        return nil
    }

    // MARK: Tags

    /// How far a search for a tag's partner may read, in code units.
    private static let tagBudget = 8_000_000

    private enum Tag { case open, close }

    /// The tag that starts with the `<` at `offset`, if it is one.
    private func tag(at offset: Int) -> Tag? {
        guard text.unit(offset) == 0x3C else { return nil }
        if text.unit(offset + 1) == 0x2F {
            var at = offset + 2
            while !text.isLineEnd(at) {
                if text.unit(at) == 0x3E { return .close }
                at += 1
            }
            return nil
        }
        let end = nameEnd(offset + 1)
        guard end > offset + 1 else { return nil }
        if text.isLineEnd(end) || text.unit(end) == 0x3E { return .open }
        guard text.isBlank(end) else { return nil }
        if text.unit(end + 1) == 0x3E { return .open }
        var at = end + 1
        while at < text.length, text.unit(at) != 0x3E { at += 1 }
        guard at < text.length else { return nil }
        return text.unit(at - 1) == 0x2F || text.unit(at - 1) == 10 ? nil : .open
    }

    private func nameEnd(_ offset: Int) -> Int {
        var at = offset
        while !text.isLineEnd(at) {
            switch text.unit(at) {
            case 0x20, 0x09, 0x3E, 0x2F, 0x21: return at
            default: at += 1
            }
        }
        return at
    }

    private func openTag(before offset: Int, budget: inout Int) -> Int? {
        var at = offset, depth = 1
        while at > 0, budget > 0 {
            at -= 1
            budget -= 1
            guard text.unit(at) == 0x3C, let tag = tag(at: at) else { continue }
            depth += tag == .close ? 1 : -1
            if depth == 0 { return at }
        }
        return nil
    }

    private func closeTag(after offset: Int, name: [UInt16], budget: inout Int) -> Int? {
        var at = offset + 1, depth = 1
        func matches(_ from: Int) -> Int? {
            for (index, unit) in name.enumerated() {
                var own = text.unit(from + index)
                if own >= 0x41, own <= 0x5A { own += 32 }
                if own != unit { return nil }
            }
            return from + name.count
        }
        while at < text.length, budget > 0 {
            budget -= 1
            if text.unit(at) == 0x3C {
                if text.unit(at + 1) == 0x2F {
                    if let end = matches(at + 2), text.unit(end) == 0x3E {
                        depth -= 1
                        if depth == 0 { return at }
                    }
                } else if let end = matches(at + 1), tag(at: at) == .open, nameEnd(at + 1) == end {
                    depth += 1
                }
            }
            at += 1
        }
        return nil
    }

    /// Whether the cursor is between the `<` and `>` of a tag on this line.
    private func insideTag(closing: Bool) -> Bool {
        let start = text.lineStart(cursor)
        guard !text.isLineEnd(cursor) else { return false }
        var at = cursor
        while text.unit(at) != 0x3C {
            guard at > start else { return false }
            at = text.previous(at)
            if text.unit(at) == 0x3E { return false }
        }
        var end = cursor
        while text.unit(end) != 0x3E {
            end = text.next(end)
            if text.isLineEnd(end) || text.unit(end) == 0x3C { return false }
        }
        if closing { return text.unit(at + 1) == 0x2F }
        return text.unit(at + 1) != 0x2F && text.unit(end - 1) != 0x2F
    }

    private mutating func tagObject(_ times: Int, around: Bool) -> VimReach? {
        var budget = Self.tagBudget
        let asked = times, origin = cursor
        var around = around, times = times
        var oldStart = cursor, oldEnd = cursor
        if !selecting { _ = text.backwardSkippingEnd(&oldEnd) }

        if !hasSelection {
            markJump()
            while cursor < text.firstNonBlank(cursor) { cursor += 1 }
            if insideTag(closing: false) {
                while text.unit(cursor) != 0x3E, text.forward(&cursor) != .blocked {}
            } else if insideTag(closing: true) {
                while text.unit(cursor) != 0x3C, text.backward(&cursor) != .blocked {}
                _ = text.backward(&cursor)
                oldEnd = cursor
            }
        } else if state.anchor < cursor {
            oldStart = state.anchor
            cursor = state.anchor
        } else {
            oldEnd = state.anchor
        }

        while true {
            for _ in 0..<times {
                guard let open = openTag(before: cursor, budget: &budget) else {
                    cursor = origin
                    return nil
                }
                cursor = open
            }
            let open = cursor
            let name = text.units((open + 1)..<nameEnd(open + 1)).map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }
            guard let close = closeTag(after: open, name: name, budget: &budget), close >= oldEnd else {
                // A tag like `<br>` that never closes: look further out.
                times = 1
                continue
            }

            var start = open, end = close
            var inclusive = true
            if around {
                while text.unit(end) != 0x3E, end < text.length { end += 1 }
            } else {
                if close == text.lineStart(close), !selecting {
                    inclusive = false
                } else {
                    _ = text.backward(&end)
                }
                while text.unit(start) != 0x3E, start < text.length { start += 1 }
                _ = text.forward(&start)
                if selecting, start == oldStart, end == oldEnd {
                    around = true
                    times = asked
                    cursor = oldStart
                    continue
                }
            }
            if end < start {
                cursor = start
                return choose(start, inclusive: selecting)
            }
            cursor = end
            var reach = choose(start, inclusive: inclusive)
            reach.keepsEnd = true
            return reach
        }
    }

    // MARK: Markdown

    /// `al` is a list item with everything nested under it, as whole lines.
    /// `il` is the item's own words, without the marker or checkbox and
    /// without nested items.
    private mutating func listItemObject(around: Bool) -> VimReach? {
        let cursorLine = text.lineStart(cursor)
        var line = cursorLine
        var item = listMarker(line)
        // A wrapped line belongs to the item above it.
        while item == nil {
            guard !text.isBlankLine(line), let previous = text.previousLine(line) else { return nil }
            line = previous
            item = listMarker(line)
        }
        guard let item else { return nil }
        if line != cursorLine, text.column(text.firstNonBlank(cursorLine)).start <= item.indent { return nil }

        var last = line
        var own = line
        var ownEnds = false
        var next = text.nextLine(line)
        while let candidate = next {
            if !text.isBlankLine(candidate) {
                let indent = text.column(text.firstNonBlank(candidate)).start
                if indent <= item.indent { break }
                last = candidate
                if listMarker(candidate) != nil { ownEnds = true }
                if !ownEnds { own = candidate }
            } else {
                ownEnds = true
            }
            next = text.nextLine(candidate)
        }
        if around {
            cursor = last
            return choose(line, linewise: true, inclusive: false)
        }
        cursor = text.lineEnd(own)
        if selecting, cursor > item.content { cursor = text.previous(cursor) }
        return choose(item.content, inclusive: selecting)
    }

    private func listMarker(_ line: Int) -> (indent: Int, content: Int)? {
        let start = text.firstNonBlank(line)
        var at = start
        switch text.unit(at) {
        case 0x2D, 0x2A, 0x2B: at += 1
        case 0x30...0x39:
            while (0x30...0x39).contains(text.unit(at)), at - start < 10 { at += 1 }
            guard text.unit(at) == 0x2E || text.unit(at) == 0x29 else { return nil }
            at += 1
        default: return nil
        }
        guard text.isBlank(at) || text.isLineEnd(at) else { return nil }
        at = text.skipBlanks(at)
        if text.unit(at) == 0x5B, text.unit(at + 2) == 0x5D, text.isBlank(at + 3), [0x20, 0x78, 0x58].contains(text.unit(at + 1)) {
            at = text.skipBlanks(at + 3)
        }
        return (text.column(start).start, at)
    }

    /// `ah` is a heading and everything under it, up to the next heading of
    /// the same or a higher level. `ih` is the part under the heading,
    /// without blank lines around it.
    private mutating func sectionObject(around: Bool) -> VimReach? {
        let cursorLine = text.lineStart(cursor)
        var heading: (line: Int, level: Int)?
        var fenced = false
        var line: Int? = 0
        while let current = line, current <= cursorLine {
            if isFence(current) { fenced.toggle() }
            if !fenced, let level = headingLevel(current) { heading = (current, level) }
            line = text.nextLine(current)
        }
        guard let heading else { return nil }
        var last = cursorLine
        while let current = line {
            if isFence(current) { fenced.toggle() }
            if !fenced, let level = headingLevel(current), level <= heading.level { break }
            last = current
            line = text.nextLine(current)
        }
        if around {
            cursor = last
            return choose(heading.line, linewise: true, inclusive: false)
        }
        guard last > heading.line, var first = text.nextLine(heading.line) else { return nil }
        while text.isBlankLine(first) {
            guard first < last, let next = text.nextLine(first) else { return nil }
            first = next
        }
        while text.isBlankLine(last), let previous = text.previousLine(last) { last = previous }
        cursor = last
        return choose(first, linewise: true, inclusive: false)
    }

    private func isFence(_ line: Int) -> Bool {
        let at = text.firstNonBlank(line), unit = text.unit(at)
        return (unit == 0x60 || unit == 0x7E) && text.unit(at + 1) == unit && text.unit(at + 2) == unit
    }

    private func headingLevel(_ line: Int) -> Int? {
        var level = 0
        while text.unit(line + level) == 0x23 { level += 1 }
        guard (1...6).contains(level), text.isBlank(line + level) || text.isLineEnd(line + level) else { return nil }
        return level
    }
}
