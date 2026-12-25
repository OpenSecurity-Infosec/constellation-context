import Foundation

/// Where a motion or text object leads, for an operator. The other end is
/// the machine's cursor.
struct VimReach {
    var start: Int
    var linewise = false
    /// The character under the far end is part of it.
    var inclusive = false
    /// A delete over this motion goes to register 1 even when it is small,
    /// as Vim does for `%`, `(`, `)`, `` ` ``, `/`, `?`, `n`, `N`, `{` and `}`.
    var numbered = false
    /// `:help exclusive-linewise` doesn't apply (`d<BS>` over a line break).
    var keepsEnd = false
}

extension VimMachine {
    /// Moves the cursor. Nil means the motion isn't possible; the cursor may
    /// then be anywhere, and the caller puts it back.
    mutating func move(_ command: VimCommand) -> VimReach? {
        let count = command.count, times = command.times
        let operation = command.operation == nil || state.mode.isVisual ? nil : command.operation
        var reach = VimReach(start: cursor)
        var keepsColumn = false
        defer { if !keepsColumn { state.column = nil } }

        switch command.name {
        case "h", "<bs>":
            for step in 0..<times {
                if cursor > text.lineStart(cursor) {
                    cursor = text.previous(cursor)
                } else if command.name == "<bs>", cursor > 0 {
                    _ = text.backward(&cursor)
                    // `d<BS>` at the start of a line takes the break; the
                    // cursor stays at the end of the line before.
                    if operation == .delete || operation == .change {
                        reach.keepsEnd = cursor > text.lineStart(cursor)
                    } else if !state.mode.isVisual {
                        cursor = text.lastCharacter(cursor)
                    }
                } else {
                    if operation == nil, step == 0 {
                        keepsColumn = true
                        return nil
                    }
                    break
                }
            }

        case "l", "<space>":
            let mayRest = state.mode.isVisual
            for step in 0..<times {
                let blocked = text.isLineEnd(cursor) || (!mayRest && text.isLineEnd(text.next(cursor)))
                if !blocked {
                    cursor = text.next(cursor)
                } else if command.name == "<space>", let next = text.nextLine(cursor) {
                    if operation != nil, !reach.inclusive, !text.isLineEnd(cursor) {
                        reach.inclusive = true
                    } else {
                        cursor = next
                        reach.inclusive = false
                    }
                } else {
                    if operation == nil {
                        if step == 0 {
                            keepsColumn = true
                            return nil
                        }
                    } else if !text.isEmptyLine(cursor) {
                        reach.inclusive = true
                    }
                    break
                }
            }

        case "j", "k", "gj", "gk":
            keepsColumn = true
            reach.linewise = true
            let column = wantedColumn()
            let down = command.name.last == "j"
            let target = down ? text.line(times, after: cursor) : text.line(times, before: cursor)
            guard target.moved > 0 else { return nil }
            state.column = column
            cursor = place(column: column, inLine: target.start)

        case "+", "<cr>", "-":
            reach.linewise = true
            let target = command.name == "-" ? text.line(times, before: cursor) : text.line(times, after: cursor)
            guard target.moved > 0 else {
                keepsColumn = true
                return nil
            }
            cursor = firstCharacter(target.start)

        case "_" where operation == nil:
            let target = text.line(times - 1, after: cursor)
            guard times == 1 || target.moved > 0 else {
                keepsColumn = true
                return nil
            }
            cursor = firstCharacter(target.start)

        case "w", "W":
            // `:help cw`: on a word, `cw` works like `ce`, except that it
            // stays inside a one-letter word.
            let big = command.name == "W"
            if operation == .change, !text.isLineEnd(cursor), !text.isBlank(cursor) {
                reach.inclusive = true
                _ = wordEnd(times, big: big, stop: true)
                avoidLineEnd(&reach, from: reach.start)
                break
            }
            let reached = wordForward(times, big: big, operating: operation != nil)
            avoidLineEnd(&reach, from: reach.start)
            if !reached, operation == nil { return nil }

        case "e", "E":
            reach.inclusive = true
            let reached = wordEnd(times, big: command.name == "E")
            avoidLineEnd(&reach, from: reach.start)
            if !reached, operation == nil { return nil }

        case "b", "B":
            guard wordBackward(times, big: command.name == "B") else { return nil }

        case "ge", "gE":
            reach.inclusive = true
            guard wordEndBackward(times, big: command.name == "gE") else { return nil }

        case "0": cursor = text.lineStart(cursor)
        case "^": cursor = firstCharacter(cursor)

        case "$":
            reach.inclusive = true
            let target = text.line(times - 1, after: cursor)
            keepsColumn = true
            state.column = .max
            guard times == 1 || target.moved > 0 else { return nil }
            cursor = place(column: .max, inLine: target.start)

        case "g_":
            reach.inclusive = true
            let target = text.line(times - 1, after: cursor)
            guard times == 1 || target.moved > 0 else {
                keepsColumn = true
                state.column = .max
                return nil
            }
            var at = text.lineEnd(target.start)
            while at > target.start, text.isBlank(at - 1) { at -= 1 }
            cursor = at > target.start ? text.previous(at) : at

        case "|":
            cursor = place(column: times - 1, inLine: cursor)
            keepsColumn = true
            state.column = times - 1

        case "gg", "G":
            reach.linewise = true
            markJump()
            let line = count > 0 ? text.line(count - 1, after: 0).start : command.name == "G" ? text.lineStart(text.length) : 0
            cursor = firstCharacter(line)
            scroll = .revealCursor

        case "H", "M", "L":
            reach.linewise = true
            markJump()
            let top = text.lineStart(visible.lowerBound)
            let shown = text.breaks(in: top..<visible.upperBound) + 1
            // Only an operator may reach outside the window.
            let staysInside = command.operation == nil
            let line: Int
            switch command.name {
            case "H": line = (staysInside ? min(times, shown) : times) - 1
            case "M": line = (shown + 1) / 2 - 1
            default: line = staysInside ? max(shown - times, 0) : shown - times
            }
            cursor = firstCharacter((line < 0 ? text.line(-line, before: top) : text.line(line, after: top)).start)

        case "f", "F", "t", "T":
            keepsColumn = true
            guard let target = command.argument else { return nil }
            let find = VimFind(target: Array(target.utf16), forward: command.name == "f" || command.name == "t",
                               till: command.name == "t" || command.name == "T")
            state.lastFind = find
            reach.inclusive = find.forward
            guard self.find(find, times: times) else { return nil }
            keepsColumn = false

        case ";", ",":
            keepsColumn = true
            guard var find = state.lastFind else { return nil }
            if command.name == "," { find.forward.toggle() }
            reach.inclusive = find.forward
            // Repeating `t` right in front of its character must move on.
            guard self.find(find, times: times, skipsAdjacent: find.till && times == 1) else { return nil }
            keepsColumn = false

        case "%":
            if count > 0 {
                guard count <= 100 else { return nil }
                reach.linewise = true
                markJump()
                let lines = text.breaks(in: 0..<text.length) + 1
                cursor = firstCharacter(text.line((lines * count + 99) / 100 - 1, after: 0).start)
            } else {
                reach.inclusive = true
                reach.numbered = true
                guard let match = matchingBracket() else {
                    keepsColumn = true
                    return nil
                }
                markJump()
                cursor = match
            }

        case "(", ")":
            reach.numbered = true
            guard let target = sentence(from: cursor, forward: command.name == ")", times: times) else { return nil }
            markJump()
            cursor = target
            avoidLineEnd(&reach)

        case "{", "}":
            reach.numbered = true
            guard paragraph(forward: command.name == "}", times: times, reach: &reach) else { return nil }

        case "/", "?", "n", "N", "*", "#":
            reach.numbered = true
            guard search(command, times: times) else {
                keepsColumn = "*#".contains(command.name) && wordUnderCursor() == nil
                return nil
            }
            scroll = .revealCursor

        case "'", "`":
            guard let name = command.argument?.first, let mark = position(ofMark: name) else { return nil }
            markJump()
            if command.name == "'" {
                reach.linewise = true
                cursor = firstCharacter(mark)
            } else {
                reach.numbered = true
                cursor = command.operation == nil ? mark : settled(mark)
            }
            scroll = .revealCursor

        default: return nil
        }
        return reach
    }

    // MARK: Columns

    /// The column `j` and `k` aim for.
    func wantedColumn() -> Int {
        if let column = state.column { return column }
        let column = text.column(cursor)
        // On a tab the block sits at its end, except at the front of a selection.
        let atEnd = text.unit(cursor) == 9 && !(state.mode.isVisual && cursor < state.anchor)
        return atEnd ? column.start + column.width - 1 : column.start
    }

    func place(column: Int, inLine offset: Int) -> Int {
        let at = text.offset(column: column, inLine: offset)
        return state.mode.isVisual || state.mode.isTyping ? at : settled(at)
    }

    /// `offset`, or the last character when it is the end of a line with text.
    func settled(_ offset: Int) -> Int {
        guard text.isLineEnd(offset) else { return offset }
        return offset > text.lineStart(offset) ? text.previous(offset) : offset
    }

    /// First character of the line that isn't blank, or its last blank.
    func firstCharacter(_ offset: Int) -> Int { settled(text.firstNonBlank(offset)) }

    /// A motion that stopped on a line's end steps back onto its last
    /// character, and then includes it.
    private mutating func avoidLineEnd(_ reach: inout VimReach, from start: Int = -1) {
        guard cursor > start, !state.mode.isVisual, text.isLineEnd(cursor), cursor > text.lineStart(cursor) else { return }
        cursor = text.previous(cursor)
        reach.inclusive = true
    }

    // MARK: Words

    mutating func wordForward(_ times: Int, big: Bool, operating: Bool) -> Bool {
        for remaining in stride(from: times - 1, through: 0, by: -1) {
            let kind = text.kind(cursor, big: big)
            let lastLine = text.isLastLine(cursor)
            // An operator doesn't cross the line end for its last word.
            let staysInLine = operating && remaining == 0
            var step = text.forward(&cursor)
            if step == .blocked || (step != .sameLine && lastLine) { return false }
            if step != .sameLine, staysInLine { return true }
            if kind != 0 {
                while text.kind(cursor, big: big) == kind {
                    step = text.forward(&cursor)
                    if step == .blocked || (step != .sameLine && staysInLine) { return true }
                }
            }
            while text.kind(cursor, big: big) == 0 {
                if text.isLineEnd(cursor), cursor == text.lineStart(cursor) { break }
                step = text.forward(&cursor)
                if step == .blocked || (step != .sameLine && (lastLine || staysInLine)) { return true }
            }
        }
        return true
    }

    mutating func wordEnd(_ times: Int, big: Bool, stop: Bool = false, stopsAtEmptyLine: Bool = false) -> Bool {
        var stop = stop
        for _ in 0..<times {
            let kind = text.kind(cursor, big: big)
            if text.forward(&cursor) == .blocked { return false }
            if kind != 0, text.kind(cursor, big: big) == kind {
                guard skip(kind, big: big, forward: true) else { return false }
            } else if !stop || kind == 0 {
                var foundEmptyLine = false
                while text.kind(cursor, big: big) == 0 {
                    if stopsAtEmptyLine, text.isLineEnd(cursor), cursor == text.lineStart(cursor) {
                        foundEmptyLine = true
                        break
                    }
                    if text.forward(&cursor) == .blocked { return false }
                }
                if foundEmptyLine {
                    stop = false
                    continue
                }
                guard skip(text.kind(cursor, big: big), big: big, forward: true) else { return false }
            }
            _ = text.backward(&cursor)
            stop = false
        }
        return true
    }

    mutating func wordBackward(_ times: Int, big: Bool, stop: Bool = false) -> Bool {
        var stop = stop
        for _ in 0..<times {
            let kind = text.kind(cursor, big: big)
            if text.backward(&cursor) == .blocked { return false }
            if !stop || kind == 0 || kind == text.kind(cursor, big: big) {
                var foundEmptyLine = false
                while text.kind(cursor, big: big) == 0 {
                    if text.isLineEnd(cursor), cursor == text.lineStart(cursor) {
                        foundEmptyLine = true
                        break
                    }
                    if text.backward(&cursor) == .blocked { return true }
                }
                if foundEmptyLine {
                    stop = false
                    continue
                }
                guard skip(text.kind(cursor, big: big), big: big, forward: false) else { return true }
            }
            _ = text.forward(&cursor)
            stop = false
        }
        return true
    }

    mutating func wordEndBackward(_ times: Int, big: Bool, staysInLine: Bool = false) -> Bool {
        for _ in 0..<times {
            let kind = text.kind(cursor, big: big)
            var step = text.backward(&cursor)
            if step == .blocked { return false }
            if staysInLine, step == .newLine { return true }
            if kind != 0 {
                while text.kind(cursor, big: big) == kind {
                    step = text.backward(&cursor)
                    if step == .blocked || (staysInLine && step == .newLine) { return true }
                }
            }
            while text.kind(cursor, big: big) == 0 {
                if text.isLineEnd(cursor), cursor == text.lineStart(cursor) { break }
                step = text.backward(&cursor)
                if step == .blocked || (staysInLine && step == .newLine) { return true }
            }
        }
        return true
    }

    /// Past every character of one kind. False when the text ran out.
    private mutating func skip(_ kind: Int, big: Bool, forward: Bool) -> Bool {
        while text.kind(cursor, big: big) == kind {
            if (forward ? text.forward(&cursor) : text.backward(&cursor)) == .blocked { return false }
        }
        return true
    }

    // MARK: Finding a character

    private mutating func find(_ find: VimFind, times: Int, skipsAdjacent: Bool = false) -> Bool {
        guard let first = find.target.first else { return false }
        let start = text.lineStart(cursor)
        var at = cursor, skips = skipsAdjacent
        for _ in 0..<times {
            // Over the character itself, then straight through the units.
            for _ in 0..<(skips ? 2 : 1) {
                guard find.forward ? !text.isLineEnd(at) : at > start else { return false }
                at = find.forward ? text.next(at) : text.previous(at)
            }
            skips = false
            while text.unit(at) != first || text.snap(at) != at || !matches(find.target, at) {
                if find.forward {
                    guard at < text.length, text.unit(at) != 10 else { return false }
                    at += 1
                } else {
                    guard at > start else { return false }
                    at -= 1
                }
            }
        }
        if find.till { at = find.forward ? text.previous(at) : text.next(at) }
        cursor = at
        return true
    }

    private func matches(_ target: [UInt16], _ offset: Int) -> Bool {
        // `fe` finds an e with an accent added to it, as in Vim.
        target.indices.allSatisfy { text.unit(offset + $0) == target[$0] }
    }

    // MARK: Paragraphs and sentences

    private mutating func paragraph(forward: Bool, times: Int, reach: inout VimReach) -> Bool {
        var line = text.lineStart(cursor)
        for remaining in stride(from: times - 1, through: 0, by: -1) {
            var sawText = false, first = true
            while true {
                let empty = text.isLineEnd(line)
                if !empty { sawText = true }
                if !first, sawText, empty { break }
                guard let next = forward ? text.nextLine(line) : text.previousLine(line) else {
                    if remaining > 0 { return false }
                    break
                }
                line = next
                first = false
            }
        }
        markJump()
        cursor = line
        if forward, text.isLastLine(line), !text.isLineEnd(line) {
            cursor = text.lastCharacter(line)
            reach.inclusive = true
        }
        return true
    }

    /// Start of the sentence `times` further on, by the rules in
    /// `:help sentence`.
    func sentence(from start: Int, forward: Bool, times: Int) -> Int? {
        var at = start
        func step(_ at: inout Int) -> VimText.Step {
            forward ? text.forwardSkippingEnd(&at) : text.backwardSkippingEnd(&at)
        }

        var remaining = times
        while remaining > 0 {
            remaining -= 1
            let origin = at
            var ranOut = false
            search: do {
                if text.isLineEnd(at) {
                    repeat {
                        if step(&at) == .blocked { break }
                    } while text.isLineEnd(at)
                    if forward { break search }
                } else if !forward {
                    _ = text.backwardSkippingEnd(&at)
                }

                // Back over the blanks and punctuation that end a sentence.
                var sawStop = false
                while !text.isLineEnd(at), text.isBlank(at) || Self.isSentenceMark(text.unit(at)) {
                    var before = at
                    if text.backwardSkippingEnd(&before) == .blocked || (forward && text.isEmptyLine(before)) { break }
                    if sawStop { break }
                    let unit = text.unit(at)
                    if Self.isSentenceStop(unit) { sawStop = true }
                    if Self.isClosing(unit), !Self.isSentenceMark(text.unit(before)) || text.isLineEnd(before) { break }
                    _ = text.backwardSkippingEnd(&at)
                }

                let first = at
                while true {
                    if text.isLineEnd(at) {
                        if !forward, at < first, let next = text.nextLine(at) { at = next }
                        break
                    }
                    if Self.isSentenceStop(text.unit(at)) {
                        var after = at
                        var step = VimText.Step.sameLine
                        repeat { step = text.forward(&after) } while step != .blocked && !text.isLineEnd(after) && Self.isClosing(text.unit(after))
                        if step == .blocked || text.isLineEnd(after) || text.isBlank(after) {
                            at = after
                            if text.isLineEnd(at) { _ = text.forward(&at) }
                            break
                        }
                    }
                    if step(&at) == .blocked {
                        if remaining > 0 { return nil }
                        ranOut = true
                        break
                    }
                }
            }
            while !ranOut, text.isBlank(at) {
                if text.forwardSkippingEnd(&at) == .blocked { break }
            }
            // Didn't get anywhere: one step on and again, or give up.
            if at == origin {
                if step(&at) == .blocked { return remaining > 0 ? nil : at }
                remaining += 1
            }
        }
        return at
    }

    static func isSentenceStop(_ unit: UInt16) -> Bool { unit == 0x2E || unit == 0x21 || unit == 0x3F }
    static func isClosing(_ unit: UInt16) -> Bool { unit == 0x29 || unit == 0x5D || unit == 0x22 || unit == 0x27 }
    static func isSentenceMark(_ unit: UInt16) -> Bool { isSentenceStop(unit) || isClosing(unit) }

    // MARK: Brackets

    private static let brackets: [UInt16: (partner: UInt16, opens: Bool)] = [
        0x28: (0x29, true), 0x29: (0x28, false), 0x5B: (0x5D, true), 0x5D: (0x5B, false),
        0x7B: (0x7D, true), 0x7D: (0x7B, false),
    ]

    /// `%`: the partner of the bracket under or after the cursor.
    private func matchingBracket() -> Int? {
        var at = settled(cursor)
        while !text.isLineEnd(at), Self.brackets[text.unit(at)] == nil { at = text.next(at) }
        guard !text.isLineEnd(at), let bracket = Self.brackets[text.unit(at)] else { return nil }
        return partner(from: at, same: text.unit(at), other: bracket.partner, forward: bracket.opens,
                       escaped: isEscaped(at), minding: true)
    }

    private func isEscaped(_ offset: Int) -> Bool {
        var at = offset
        while at > 0, text.unit(at - 1) == 0x5C { at -= 1 }
        return (offset - at) % 2 == 1
    }

    /// The next `other` that isn't paired off by a `same` on the way.
    ///
    /// With `minding`, brackets inside double quotes don't count, provided
    /// the line has an even number of quotes, nor does one between single
    /// quotes. `%` works that way; the text objects don't.
    func partner(from start: Int, same: UInt16, other: UInt16, forward: Bool, escaped: Bool = false, minding: Bool = false) -> Int? {
        var at = start, depth = 0
        if !minding {
            while true {
                at += forward ? 1 : -1
                guard at >= 0, at < text.length else { return nil }
                let unit = text.unit(at)
                guard unit == same || unit == other, isEscaped(at) == escaped else { continue }
                if unit == same {
                    depth += 1
                } else if depth == 0 {
                    return at
                } else {
                    depth -= 1
                }
            }
        }
        // Whether quotes on this line pair up; nil until looked at.
        var pairs: Bool?
        var inQuotes = false
        var startedInQuotes: Bool?

        while true {
            if forward {
                if text.isLineEnd(at) {
                    guard at < text.length else { return nil }
                    at += text.breakLength(at)
                    pairs = nil
                } else {
                    at = minding ? text.next(at) : at + 1
                }
            } else {
                guard at > 0 else { return nil }
                if text.unit(at - 1) == 10 {
                    _ = text.backward(&at)
                    pairs = nil
                } else {
                    at = minding ? text.previous(at) : at - 1
                }
            }
            let ended = text.isLineEnd(at)

            if minding, pairs == nil {
                let quotes = countQuotes(at, forward: forward)
                pairs = quotes.even
                if !quotes.even {
                    inQuotes = false
                    if quotes.continues {
                        pairs = true
                        if startedInQuotes == nil {
                            inQuotes = true
                            startedInQuotes = true
                        } else if !forward {
                            inQuotes = true
                        }
                    }
                    if quotes.continued {
                        pairs = true
                        if startedInQuotes == nil {
                            inQuotes = quotes.oddBefore
                            if inQuotes { startedInQuotes = true }
                        } else if forward {
                            inQuotes = true
                        }
                    }
                }
            }
            if startedInQuotes == nil { startedInQuotes = false }

            if ended {
                if minding, at == text.lineStart(at) || text.unit(at - 1) != 0x5C {
                    inQuotes = false
                    startedInQuotes = false
                }
                continue
            }
            let unit = text.unit(at)
            if minding, unit == 0x22 {
                if pairs == true, !isEscaped(at) {
                    inQuotes.toggle()
                    startedInQuotes = false
                }
                continue
            }
            if minding, unit == 0x27, let jump = skipSingleQuoted(at, forward: forward) {
                at = jump
                continue
            }
            guard unit == same || unit == other, !inQuotes || startedInQuotes == true, isEscaped(at) == escaped else { continue }
            if unit == same {
                depth += 1
            } else if depth == 0 {
                return at
            } else {
                depth -= 1
            }
        }
    }

    /// Over a character in single quotes, as in `'('`.
    private func skipSingleQuoted(_ at: Int, forward: Bool) -> Int? {
        let start = text.lineStart(at)
        if forward {
            guard !text.isLineEnd(at + 1) else { return nil }
            if text.unit(at + 1) == 0x5C, !text.isLineEnd(at + 2), text.unit(at + 3) == 0x27 { return at + 3 }
            return text.unit(at + 2) == 0x27 && !text.isLineEnd(at + 1) ? at + 2 : nil
        }
        guard at - start > 1 else { return nil }
        if text.unit(at - 2) == 0x27 { return at - 2 }
        return at - start > 2 && text.unit(at - 2) == 0x5C && text.unit(at - 3) == 0x27 ? at - 3 : nil
    }

    private func countQuotes(_ at: Int, forward: Bool) -> (even: Bool, oddBefore: Bool, continues: Bool, continued: Bool) {
        let start = text.lineStart(at), end = text.lineEnd(at)
        var count = 0, before = 0
        var i = start
        while i < end {
            if i == at + (forward ? 0 : 1) { before = count }
            let unit = text.unit(i)
            if unit == 0x22, !(i > start && text.unit(i - 1) == 0x27 && text.unit(i + 1) == 0x27) { count += 1 }
            if unit == 0x5C, i + 1 < end { i += 1 }
            i += 1
        }
        var continued = false
        if start > 0 {
            let previousEnd = text.lineEnd(text.lineStart(start - 1))
            continued = previousEnd > text.lineStart(start - 1) && text.unit(previousEnd - 1) == 0x5C
        }
        return (count % 2 == 0, before % 2 == 1, end > start && text.unit(end - 1) == 0x5C, continued)
    }
}

/// What `f`, `F`, `t` and `T` looked for, for `;` and `,`.
struct VimFind: Equatable, Sendable {
    var target: [UInt16]
    var forward: Bool
    var till: Bool
}
