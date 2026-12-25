import Foundation

/// The text an operator works on, after Vim's rules about what a motion
/// covers have been applied.
private struct VimTarget {
    /// For whole lines: from the first line's start to the last one's end,
    /// without its break.
    var range: Range<Int>
    var linewise: Bool
    var inclusive = false
    var multiline: Bool
    var selected: Bool
    var numbered: Bool
}

extension VimMachine {
    mutating func operate(_ command: VimCommand) {
        guard let operation = command.operation, operation.isSupported else {
            failed = true
            return
        }
        let selected = state.mode.isVisual
        let origin = cursor
        var reach: VimReach
        if selected {
            // Whole lines count from the start of the anchor's line, but
            // not when repeated.
            let whole = state.mode == .visualLine
            reach = VimReach(start: whole && replay == nil ? text.lineStart(state.anchor) : state.anchor, linewise: whole, inclusive: true)
        } else if command.name == "lines" {
            let last = text.line(command.times - 1, after: cursor)
            guard command.times == 1 || last.moved > 0 else {
                failed = true
                return
            }
            reach = VimReach(start: cursor, linewise: true)
            if operation == .yank {
                // Only `yv_` shows it: the column is kept here.
                if last.moved > 0 { cursor = settled(text.offset(column: wantedColumn(), inLine: last.start)) }
            } else {
                cursor = text.firstNonBlank(last.start)
            }
        } else {
            let isObject = command.name.count == 2 && "ia".contains(command.name.prefix(1))
            guard let found = isObject ? object(command) : move(command) else {
                failed = true
                return
            }
            reach = found
        }

        // `:help o_v`
        if command.force == "v" {
            reach.inclusive = reach.linewise ? false : !reach.inclusive
            reach.linewise = false
        } else if command.force == "V" {
            reach.linewise = true
        }

        // A repeat near the end may cover less, and isn't the new measure.
        let extent = !selected ? nil : replay == nil ? self.extent() : state.lastChange?.extent
        if selected {
            if replay == nil { state.lastExtent = extent }
            endSelection()
        }
        let first = min(reach.start, cursor), last = max(reach.start, cursor)
        cursor = first
        let target = target(from: first, to: last, reach: reach, operation: operation, selected: selected, forced: command.force != nil)

        if operation != .yank {
            state.lastChange = VimChange(command: command, extent: extent)
        }
        switch operation {
        case .delete: delete(target, to: command.register)
        case .change: change(target, command, extent)
        case .yank: yank(target, to: command.register)
        case .indent, .outdent:
            indent(target, by: (operation == .indent ? 1 : -1) * (selected ? command.times : 1))
        case .lowercase, .uppercase, .swapCase:
            rewriteCase(target.range, operation)
        case .join, .joinPlain:
            let lines = max(text.breaks(in: target.range) + 1, 2)
            guard text.line(lines - 1, after: first).moved == lines - 1 else {
                failed = true
                return
            }
            join(lines, spaced: operation == .join)
        case .replace: overwrite(target, with: command.argument ?? "")
        case .insertBefore, .insertAfter: insertAround(last, command, extent)
        case .format, .formatInPlace, .reindent, .rot13: break
        }
        if operation != .yank || origin != cursor { state.column = nil }
    }

    /// How big the selection is, for `.`.
    private func extent() -> VimExtent {
        let first = min(state.anchor, cursor), last = max(state.anchor, cursor)
        let lines = text.breaks(in: first..<last) + 1
        guard state.column != .max else { return VimExtent(linewise: state.mode == .visualLine, lines: lines, column: .max) }
        let end = text.column(last)
        var column = end.start + end.width - 1
        if lines == 1 { column += 1 - text.column(first).start }
        return VimExtent(linewise: state.mode == .visualLine, lines: lines, column: column)
    }

    private func target(from first: Int, to last: Int, reach: VimReach, operation: VimOperator, selected: Bool, forced: Bool) -> VimTarget {
        func lines(_ last: Int) -> VimTarget {
            let range = text.lineStart(first)..<text.lineEnd(last)
            return VimTarget(range: range, linewise: true, multiline: true, selected: selected, numbered: reach.numbered)
        }
        if reach.linewise { return lines(last) }

        var end = last
        var inclusive = reach.inclusive
        if selected, text.isLineEnd(end) {
            // The selection reaches past the line: the break is part of it.
            inclusive = false
            end += text.breakLength(end)
        } else if !inclusive, !reach.keepsEnd, end > first, end == text.lineStart(end), text.lineStart(first) != end {
            // `:help exclusive-linewise`: a motion that ends at the start of
            // a line stops at the end of the line before, and takes whole
            // lines when it also began at or before the first character.
            end = text.lineEnd(text.lineStart(end) - 1)
            if first <= text.firstNonBlank(first) { return lines(end) }
        }
        if operation.isLinewise { return lines(min(end, last)) }
        if inclusive, !text.isLineEnd(end) { end = text.next(end) }

        let multiline = text.lineEnd(first) < end
        // `:help d-special`: nothing but blanks left over means whole lines.
        if operation == .delete, multiline, !selected, !forced,
           text.isLineEnd(text.skipBlanks(end)), first <= text.firstNonBlank(first) {
            return lines(end)
        }
        return VimTarget(range: first..<max(end, first), linewise: false, inclusive: inclusive, multiline: multiline, selected: selected, numbered: reach.numbered)
    }

    private func contents(_ target: VimTarget) -> VimRegister {
        let units = text.units(target.range)
        var string = String(decoding: units, as: UTF16.self)
        if units.contains(13) { string = string.replacingOccurrences(of: "\r\n", with: "\n") }
        // From the start of one line to the start of another is whole lines
        // too, even where the motion itself isn't adjusted.
        let isLines = !target.selected && !target.inclusive && !target.range.isEmpty
            && text.lineStart(target.range.lowerBound) == target.range.lowerBound
            && text.lineStart(target.range.upperBound) == target.range.upperBound
        return VimRegister(text: target.linewise ? string + "\n" : string, linewise: target.linewise || isLines)
    }

    // MARK: Delete, change, yank

    private mutating func delete(_ target: VimTarget, to register: Character?) {
        guard !state.hasNoLines else { return }
        if !target.inclusive || !target.range.isEmpty { touch() }
        guard target.linewise || !target.range.isEmpty else { return }
        saveDeleted(contents(target), big: target.numbered, multiline: target.multiline, to: register)
        if target.linewise {
            deleteLines(target.range)
        } else {
            replace(target.range, with: [], marks: .deletion)
            cursor = target.range.lowerBound
        }
    }

    private mutating func deleteLines(_ range: Range<Int>) {
        var start = range.lowerBound
        var end = range.upperBound
        if end < text.length {
            end += text.breakLength(end)
        } else if start > 0 {
            // The last line takes the break in front of it along.
            _ = text.backward(&start)
        }
        let isAll = range == 0..<text.length
        forgetMarks(from: range.lowerBound, through: text.lineStart(range.upperBound), line: range.lowerBound)
        replace(start..<end, with: [])
        state.hasNoLines = isAll
        cursor = firstCharacter(min(range.lowerBound, text.length))
    }

    private mutating func change(_ target: VimTarget, _ command: VimCommand, _ extent: VimExtent?) {
        let firstEnd = text.lineEnd(target.range.lowerBound)
        if target.linewise, target.range.upperBound > firstEnd {
            // Vim deletes the other lines first, and undo shows that.
            let second = firstEnd + text.breakLength(firstEnd)
            if before == nil {
                before = moment
                before?.cursor.line = second
            }
            let last = text.lineStart(target.range.upperBound)
            forgetMarks(from: second, through: last, line: text.nextLine(last) ?? last, changing: true)
        }
        if target.linewise || target.inclusive || !target.range.isEmpty, !state.hasNoLines {
            saveDeleted(contents(target), big: target.numbered, multiline: target.multiline, to: command.register)
        }
        replace(target.range, with: [], marks: .deletion)
        cursor = target.range.lowerBound
        beginTyping(VimChange(command: command, extent: extent), repeats: 0)
    }

    private mutating func yank(_ target: VimTarget, to register: Character?) {
        let value = contents(target)
        let name = register == "\"" ? nil : register
        if name != "_" { write(value, to: name ?? "0") }
    }

    // MARK: Lines

    private mutating func indent(_ target: VimTarget, by levels: Int) {
        let step = levels * state.indentWidth
        let lineCount = text.breaks(in: target.range) + 1
        guard step < 0 || lineCount * step <= Self.sizeLimit else {
            failed = true
            return
        }
        var units: [UInt16] = []
        var line = target.range.lowerBound
        while true {
            let content = text.firstNonBlank(line), end = text.lineEnd(line)
            if content < end || content > line {
                units += [UInt16](repeating: 32, count: max(text.column(content).start + step, 0))
            }
            units += text.units(content..<end)
            guard end < target.range.upperBound else { break }
            let next = end + text.breakLength(end)
            units += text.units(end..<next)
            line = next
        }
        rewrite(target.range, with: units)
        cursor = firstCharacter(target.range.lowerBound)
    }

    mutating func join(_ lines: Int, spaced: Bool) {
        let first = text.lineStart(cursor)
        var end = text.lineEnd(cursor)
        // The last two characters of the piece just joined.
        var last = end > first ? text.unit(end - 1) : 0
        var place = end
        for _ in 1..<lines {
            guard end < text.length else { break }
            let next = end + text.breakLength(end)
            let content = spaced ? text.skipBlanks(next) : next
            let isEmpty = text.isLineEnd(content)
            let wantsSpace = spaced && !isEmpty && text.unit(content) != 0x29 && end > first && last != 9 && last != 32
            place = end
            replace(end..<content, with: wantsSpace ? [32] : [])
            let start = end + (wantsSpace ? 1 : 0)
            end = text.lineEnd(start)
            last = isEmpty ? 0 : text.unit(end - 1)
        }
        cursor = place
        state.column = nil
    }

    // MARK: Characters

    private mutating func rewriteCase(_ range: Range<Int>, _ operation: VimOperator) {
        rewrite(range, with: Self.recased(text.units(range), operation))
    }

    static func recased(_ units: [UInt16], _ operation: VimOperator) -> [UInt16] {
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var known: [UInt32: [UInt16]] = [:]
        var at = 0
        while at < units.count {
            let unit = units[at]
            at += 1
            if unit < 128 {
                let changes = (65...90).contains(unit) && operation != .uppercase || (97...122).contains(unit) && operation != .lowercase
                result.append(changes ? unit ^ 32 : unit)
                continue
            }
            var value = UInt32(unit)
            if unit & 0xFC00 == 0xD800, at < units.count, units[at] & 0xFC00 == 0xDC00 {
                value = 0x10000 + (value - 0xD800) << 10 + (UInt32(units[at]) - 0xDC00)
                at += 1
            }
            let mapped = known[value] ?? recased(UnicodeScalar(value) ?? "\u{FFFD}", operation)
            known[value] = mapped
            result += mapped
        }
        return result
    }

    private static func recased(_ scalar: UnicodeScalar, _ operation: VimOperator) -> [UInt16] {
        let mapped: String
        switch operation {
        case .uppercase: mapped = scalar.properties.uppercaseMapping
        case .lowercase: mapped = scalar.properties.lowercaseMapping
        default: mapped = scalar.properties.isLowercase ? scalar.properties.uppercaseMapping : scalar.properties.lowercaseMapping
        }
        // One letter for one, as Vim: `ß` stays as it is.
        return Array((mapped.unicodeScalars.count == 1 ? mapped : String(scalar)).utf16)
    }

    mutating func swapCase(_ command: VimCommand) {
        state.column = nil
        guard !text.isLineEnd(cursor) else {
            failed = true
            return
        }
        state.lastChange = VimChange(command: command)
        var end = cursor
        for _ in 0..<command.times {
            if text.isLineEnd(end) { break }
            end = text.next(end)
        }
        let start = cursor
        let units = Self.recased(text.units(start..<end), .swapCase)
        rewrite(start..<end, with: units)
        cursor = start + units.count
    }

    mutating func replaceCharacters(_ command: VimCommand) {
        state.column = nil
        guard let argument = command.argument else { return }
        var end = cursor
        for _ in 0..<command.times {
            guard !text.isLineEnd(end) else {
                failed = true
                return
            }
            end = text.next(end)
        }
        state.lastChange = VimChange(command: command)
        let start = cursor
        if argument == "\n" {
            // Any number of characters become one line break.
            let units = adapted("\n")
            replace(start..<end, with: units)
            cursor = start + units.count
            // To Vim that was typing.
            state.marks["^"] = mark(cursor)
        } else {
            let one = Array(argument.utf16)
            rewrite(start..<end, with: Array(repeatElement(one, count: command.times).joined()))
            cursor = start + one.count * (command.times - 1)
        }
    }

    /// `r` over a selection: every character but the line breaks.
    private mutating func overwrite(_ target: VimTarget, with argument: String) {
        let one = adapted(argument)
        var units: [UInt16] = []
        var at = target.range.lowerBound
        while at < target.range.upperBound {
            if text.isLineEnd(at) {
                units += text.units(at..<(at + text.breakLength(at)))
                at += text.breakLength(at)
            } else {
                units += one
                at = text.next(at)
            }
        }
        if argument == "\n" { replace(target.range, with: units) } else { rewrite(target.range, with: units) }
        cursor = target.range.lowerBound
    }

    // MARK: Putting

    private enum PutShape { case asIs, lines, splitting }

    mutating func put(_ command: VimCommand) {
        guard let value = register(command.register) else {
            touch()
            failed = true
            return
        }
        put(value, after: command.name.last == "p", times: command.times, cursorBehind: command.name.count == 2, shape: .asIs)
    }

    /// Returns where the text is now.
    @discardableResult
    private mutating func put(_ value: VimRegister, after: Bool, times: Int, cursorBehind: Bool, shape: PutShape) -> Range<Int>? {
        state.column = nil
        var one = adapted(value.text)
        let linewise = value.linewise || shape == .lines
        let lineBreak = adapted("\n")
        if linewise, !value.linewise || one.last != 10 { one += lineBreak }
        guard one.count * times <= Self.sizeLimit else {
            failed = true
            return nil
        }
        guard !one.isEmpty else {
            touch()
            return nil
        }
        var units = Array(repeatElement(one, count: times).joined())

        if linewise, shape == .splitting {
            // Whole lines over part of a line split it.
            let at = after && !text.isLineEnd(cursor) ? text.next(cursor) : cursor
            units = lineBreak + units
            replace(at..<at, with: units)
            let first = at + lineBreak.count
            cursor = cursorBehind ? at + units.count : firstCharacter(first)
            return first..<(at + units.count)
        } else if linewise {
            let start: Int
            if !after {
                start = text.lineStart(cursor)
                replace(start..<start, with: units, marks: .linesAbove)
            } else if let next = text.nextLine(cursor) {
                start = next
                replace(start..<start, with: units, marks: .linesAbove)
            } else {
                let end = text.length
                units = lineBreak + units.dropLast(lineBreak.count)
                replace(end..<end, with: units)
                start = end + lineBreak.count
            }
            if cursorBehind {
                cursor = min(start + one.count * times, text.length)
                cursor = text.lineStart(cursor)
            } else {
                cursor = firstCharacter(start)
            }
            return start..<min(start + one.count * times, text.length)
        } else {
            let at = after && !text.isLineEnd(cursor) ? text.next(cursor) : cursor
            replace(at..<at, with: units)
            let end = at + units.count
            if cursorBehind {
                cursor = end
            } else {
                cursor = units.contains(10) ? at : text.previous(end)
            }
            return at..<end
        }
    }

    /// `p` in visual mode: the register takes the selection's place, and
    /// with `p` the replaced text lands in the register.
    mutating func putOverSelection(_ command: VimCommand) {
        let value = register(command.register)
        var removal = VimCommand(operation: .delete, name: "selection")
        // `gP` does overwrite it.
        if command.name == "P" { removal.register = "_" }
        let linewise = state.mode == .visualLine
        let first = min(state.anchor, cursor)
        let start = linewise ? text.lineStart(first) : first
        let isAll = linewise && start == 0 && text.lineEnd(max(state.anchor, cursor)) == text.length
        operate(removal)
        // `gv` selects what is put; of nothing, the place.
        reselect(from: min(start, text.length), to: min(start, text.length))
        guard let value else {
            failed = true
            return
        }
        cursor = settled(cursor)
        if isAll {
            // Nothing is left: the new lines are the whole note.
            let lines = value.text.hasSuffix("\n") && value.linewise ? String(value.text.dropLast()) : value.text
            let units = adapted(lines)
            guard units.count * command.times <= Self.sizeLimit else { return }
            replace(0..<0, with: Array([[UInt16]](repeating: units, count: command.times).joined(separator: [10])))
            cursor = command.name.count == 2 ? text.length : firstCharacter(0)
            state.hasNoLines = false
            reselect(from: 0, to: text.length)
            return
        }
        let wasEmptied = state.hasNoLines
        let range = put(value, after: (linewise ? text.lineStart(cursor) : cursor) < start, times: command.times,
            cursorBehind: command.name.count == 2, shape: linewise ? .lines : .splitting)
        if wasEmptied, text.length > 0, text.unit(text.length - 1) == 10 {
            // The line that stood in for no line at all.
            var end = text.length
            _ = text.backward(&end)
            replace(end..<text.length, with: [])
            cursor = min(cursor, text.length)
        }
        if let range {
            var last = min(range.upperBound, text.length)
            if last > range.lowerBound { _ = text.backward(&last) }
            reselect(from: range.lowerBound, to: last)
        }
    }

    /// After a put over a selection, `gv` selects what was put.
    private mutating func reselect(from first: Int, to last: Int) {
        let ends = (mark(first), mark(settled(last)))
        state.lastSelection = VimSelection(
            linewise: state.lastSelection?.linewise ?? true, anchor: ends.0, cursor: ends.1, column: state.lastSelection?.column)
    }

    /// Visual `I` and `A`. Vim treats the selection as whole lines, but `A`
    /// still goes behind its last character.
    private mutating func insertAround(_ last: Int, _ command: VimCommand, _ extent: VimExtent?) {
        if command.operation == .insertAfter {
            cursor = settled(last)
            // Not after `$` though, nor when repeated, nor in column one.
            let column = text.column(cursor)
            if column.start + column.width > 1, replay == nil, extent?.column != .max { cursor = text.next(cursor) }
        }
        beginTyping(VimChange(command: command, extent: extent), repeats: command.times - 1)
    }
}
