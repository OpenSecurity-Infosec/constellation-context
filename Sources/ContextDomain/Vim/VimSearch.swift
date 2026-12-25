import Foundation

/// What `/`, `?`, `*` or `#` last looked for.
struct VimSearch: Equatable, Sendable {
    var pattern: [UInt16]
    /// `*` and `#` on a word find only the whole word.
    var wholeWord = false
    var forward: Bool
}

extension VimMachine {
    mutating func search(_ command: VimCommand, times: Int) -> Bool {
        var forward: Bool
        switch command.name {
        case "/", "?":
            forward = command.name == "/"
            if let typed = command.argument, !typed.isEmpty {
                state.lastSearch = VimSearch(pattern: Array(typed.utf16), forward: forward)
            } else {
                state.lastSearch?.forward = forward
            }
        case "*", "#":
            forward = command.name == "*"
            guard let word = wordUnderCursor() else { return false }
            markJump()
            // Start from the word's first letter, so it isn't found again.
            cursor = word.range.lowerBound
            state.lastSearch = VimSearch(pattern: text.units(word.range), wholeWord: word.isWord, forward: forward)
        default:
            forward = state.lastSearch?.forward ?? true
            if command.name == "N" { forward.toggle() }
        }
        guard let search = state.lastSearch else { return false }
        guard let found = find(search, forward: forward, from: cursor, times: times) else { return false }
        if command.name != "*", command.name != "#" { markJump() }
        cursor = found
        return true
    }

    /// The word under the cursor, or the next one on the line. Without any,
    /// the punctuation there.
    private func wordUnderCursor() -> (range: Range<Int>, isWord: Bool)? {
        let start = text.lineStart(cursor)
        for onlyWords in [true, false] {
            var at = cursor
            while !text.isLineEnd(at) {
                let kind = text.kind(at)
                if kind != 0, !onlyWords || kind != 1 { break }
                at = text.next(at)
            }
            if text.isLineEnd(at) { continue }
            let kind = text.kind(at)
            while at > start, text.kind(text.previous(at)) == kind { at = text.previous(at) }
            var end = at
            while !text.isLineEnd(end), onlyWords ? text.kind(end) == kind : text.kind(end) != 0 { end = text.next(end) }
            return (at..<end, kind == 2)
        }
        return nil
    }

    /// The `times`th match from `start`, wrapping around the text once it
    /// runs out. Patterns are plain text and don't span lines.
    private func find(_ search: VimSearch, forward: Bool, from start: Int, times: Int) -> Int? {
        var at = start, remaining = times
        var first: (offset: Int, remaining: Int)?
        while remaining > 0 {
            guard let match = forward ? nextMatch(search, after: at) : lastMatch(search, before: at) else { return nil }
            at = match
            remaining -= 1
            // All the way round: skip the full circles of a huge count.
            if let seen = first {
                if seen.offset == at { remaining %= seen.remaining - remaining }
            } else {
                first = (at, remaining)
            }
        }
        return at
    }

    private func nextMatch(_ search: VimSearch, after start: Int) -> Int? {
        // Matches are counted from the start of the line, without overlaps.
        let line = text.lineStart(start)
        if let match = match(search, in: line..<text.length, where: { $0 > start }) { return match }
        return match(search, in: 0..<text.lineEnd(start), where: { _ in true })
    }

    private func lastMatch(_ search: VimSearch, before start: Int) -> Int? {
        lastMatch(search, endingAt: text.lineEnd(start), downTo: 0, before: start)
            ?? lastMatch(search, endingAt: text.length, downTo: text.lineStart(start), before: .max)
    }

    /// Line by line upwards, so a match nearby is found at once.
    private func lastMatch(_ search: VimSearch, endingAt end: Int, downTo limit: Int, before start: Int) -> Int? {
        var line = text.lineStart(end)
        while true {
            var found: Int?
            _ = match(search, in: line..<text.lineEnd(line), where: { offset in
                if offset < start { found = offset }
                return offset >= start
            })
            if let found { return found }
            guard line > limit, let previous = text.previousLine(line) else { return nil }
            line = previous
        }
    }

    private func match(_ search: VimSearch, in range: Range<Int>, where accept: (Int) -> Bool) -> Int? {
        let pattern = search.pattern
        guard let first = pattern.first else { return nil }
        var at = range.lowerBound
        let last = range.upperBound - pattern.count
        scan: while at <= last {
            guard text.unit(at) == first else {
                at += 1
                continue
            }
            for index in 1..<max(pattern.count, 1) where text.unit(at + index) != pattern[index] {
                at += 1
                continue scan
            }
            let end = at + pattern.count
            guard text.snap(at) == at, text.snap(end) == end, !search.wholeWord || isWholeWord(at..<end) else {
                at += 1
                continue
            }
            if accept(at) { return at }
            at = end
        }
        return nil
    }

    private func isWholeWord(_ range: Range<Int>) -> Bool {
        let before = text.unit(range.lowerBound - 1)
        if before != 0, before != 10, text.kind(text.previous(range.lowerBound)) == text.kind(range.lowerBound) { return false }
        return text.isLineEnd(range.upperBound) || text.kind(range.upperBound) != text.kind(text.previous(range.upperBound))
    }
}
