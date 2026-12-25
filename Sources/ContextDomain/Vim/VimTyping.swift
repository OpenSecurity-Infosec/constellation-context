import Foundation

/// What was typed, as a change around the cursor: characters removed before
/// it, text put in, characters removed after it. That holds for the keyboard,
/// an input method, autocorrect and paste alike, so `.` repeats any of them.
struct VimTyped: Equatable, Sendable {
    var before = 0
    var text = ""
    var after = 0

    var isEmpty: Bool { before == 0 && text.isEmpty && after == 0 }
}

/// Follows what typing does to the text around one spot.
struct VimTypedSpan: Sendable {
    /// The typed text, as it stands in the note.
    private(set) var range: Range<Int>
    private(set) var before = 0
    private(set) var after = 0
    /// What was around the spot, to count the characters removed there.
    private var leading: [UInt16]
    private var trailing: [UInt16]
    private static let context = 1024

    init(at offset: Int, in text: VimText) {
        range = offset..<offset
        leading = text.units(max(offset - Self.context, 0)..<offset)
        trailing = text.units(offset..<min(offset + Self.context, text.length))
    }

    mutating func note(_ change: Range<Int>, count: Int) {
        if change.upperBound < range.lowerBound {
            let shift = count - change.count
            range = (range.lowerBound + shift)..<(range.upperBound + shift)
            return
        }
        guard change.lowerBound <= range.upperBound else { return }
        let missingBefore = range.lowerBound - change.lowerBound
        if missingBefore > 0 {
            before += Self.characters(leading.suffix(missingBefore), missingBefore)
            leading.removeLast(min(missingBefore, leading.count))
        }
        let missingAfter = change.upperBound - range.upperBound
        if missingAfter > 0 {
            after += Self.characters(trailing.prefix(missingAfter), missingAfter)
            trailing.removeFirst(min(missingAfter, trailing.count))
        }
        let start = min(range.lowerBound, change.lowerBound)
        range = start..<(max(range.upperBound, change.upperBound) + count - change.count)
    }

    /// Whether `change` takes a line break in front of the typed text.
    func removesBreak(_ change: Range<Int>) -> Bool {
        change.upperBound >= range.lowerBound && leading.suffix(max(range.lowerBound - change.lowerBound, 0)).contains(10)
    }

    private static func characters(_ units: ArraySlice<UInt16>, _ length: Int) -> Int {
        String(decoding: units, as: UTF16.self).count + length - units.count
    }

    func typed(in text: VimText) -> VimTyped {
        VimTyped(before: before, text: text.string(range), after: after)
    }
}

/// One stay in insert or replace mode.
struct VimTyping: Sendable {
    /// What `.` will repeat, without the typed part.
    var change: VimChange
    /// How many more times Esc puts the text in (`3i`).
    var repeats: Int
    var span: VimTypedSpan
    /// Where it began, and Ctrl-u stops. Erasing before it doesn't move it,
    /// but joining its line to the one above does.
    var origin: Int
    /// The same since the macro being recorded was last brought up to date.
    var unrecorded: VimTypedSpan
    /// Where the cursor is if only typing moved it.
    var cursor: Int
    /// `R`: what each typed character replaced, for Backspace.
    var replaced: [[UInt16]] = []
    var awaitsRegister = false
    /// The cursor was moved since it began.
    var moved = false
}

extension VimMachine {
    // MARK: Into insert mode

    mutating func insert(_ command: VimCommand) {
        state.column = nil
        switch command.name {
        case "a": if !text.isLineEnd(cursor) { cursor = text.next(cursor) }
        case "I": cursor = text.firstNonBlank(cursor)
        case "A": cursor = text.lineEnd(cursor)
        case "gI": cursor = text.lineStart(cursor)
        case "gi": if let last = state.marks["^"] { cursor = position(of: last) }
        case "o": openLine(below: true)
        case "O": openLine(below: false)
        default: break
        }
        // `gi` found the place; `.` types where the cursor is.
        var repeated = command
        if command.name == "gi" { repeated.name = "i" }
        beginTyping(VimChange(command: repeated), repeats: command.times - 1, replacing: command.name == "R")
    }

    private mutating func openLine(below: Bool) {
        let lineBreak = adapted("\n")
        let at = below ? text.lineEnd(cursor) : text.lineStart(cursor)
        replace(at..<at, with: lineBreak, marks: below ? .usual : .linesAbove)
        cursor = below ? at + lineBreak.count : at
    }

    mutating func beginTyping(_ change: VimChange, repeats: Int, replacing: Bool = false) {
        state.mode = replacing ? .replace : .insert
        state.column = nil
        let span = VimTypedSpan(at: cursor, in: text)
        state.typing = VimTyping(change: change, repeats: repeats, span: span, origin: cursor, unrecorded: span, cursor: cursor)
        guard let replay else { return }
        self.replay = nil
        apply(replay)
        endTyping()
    }

    /// Types something again at the cursor.
    private mutating func apply(_ typed: VimTyped) {
        var start = cursor, end = cursor
        for _ in 0..<typed.before where start > 0 {
            if text.unit(start - 1) == 10 { _ = text.backward(&start) } else { start = text.previous(start) }
        }
        if state.mode == .replace {
            cursor = start
            for character in typed.text { overtype(character) }
            return
        }
        for _ in 0..<typed.after where end < text.length {
            end = text.isLineEnd(end) ? end + text.breakLength(end) : text.next(end)
        }
        type(over: start..<end, adapted(typed.text))
    }

    // MARK: Typing

    /// Text the engine types itself: a repeat, a macro, a register.
    private mutating func type(over range: Range<Int>, _ units: [UInt16]) {
        guard !range.isEmpty || !units.isEmpty else { return }
        replace(range, with: units)
        cursor = range.lowerBound + units.count
        state.typing?.note(range, count: units.count)
    }

    /// One character in replace mode. A line break doesn't replace anything.
    private mutating func overtype(_ character: Character) {
        let breaks = character == "\n" || character == "\r\n"
        let units = breaks ? adapted("\n") : Array(String(character).utf16)
        let end = breaks || text.isLineEnd(cursor) ? cursor : text.next(cursor)
        state.typing?.replaced.append(text.units(cursor..<end))
        let start = cursor
        replace(start..<end, with: units)
        cursor = start + units.count
        // What was overwritten isn't a deletion: `R` overwrites again.
        state.typing?.note(start..<start, count: units.count)
    }

    mutating func type(_ key: VimKeyEvent) {
        failed = false
        if state.typing?.awaitsRegister == true {
            state.typing?.awaitsRegister = false
            record(key.macroText)
            guard let name = key.character, !key.control, let value = register(name) else {
                // Not a reason for a macro to stop.
                failed = !isPlaying
                return
            }
            if state.mode == .replace {
                for character in value.text { overtype(character) }
            } else {
                type(over: cursor..<cursor, adapted(value.text))
            }
            state.typing?.recorded(at: cursor, in: text)
            return
        }
        switch key.key {
        case .escape:
            record(key.macroText)
            endTyping()
        case .character(let character) where key.control:
            switch character {
            case "r":
                record(key.macroText)
                state.typing?.awaitsRegister = true
            case "w": erase(to: wordStart())
            case "u":
                let start = eraseLimit
                erase(to: start < cursor ? start : wordStart())
            default: failed = !isPlaying
            }
        case .character(let character): enter(String(character))
        case .enter: enter("\n")
        case .tab: enter("\t")
        case .backspace: backspace()
        case .deleteForward:
            guard cursor < text.length else { return }
            let end = text.isLineEnd(cursor) ? cursor + text.breakLength(cursor) : text.next(cursor)
            type(over: cursor..<end, [])
        case .leftArrow: cursor = cursor > text.lineStart(cursor) ? text.previous(cursor) : cursor
        case .rightArrow: cursor = text.isLineEnd(cursor) ? cursor : text.next(cursor)
        case .upArrow, .downArrow:
            let column = text.column(cursor).start
            let target = key.key == .upArrow ? text.line(1, before: cursor) : text.line(1, after: cursor)
            if target.moved > 0 { cursor = text.offset(column: column, inLine: target.start) }
        case .home: cursor = text.lineStart(cursor)
        case .end: cursor = text.lineEnd(cursor)
        case .pageUp, .pageDown: break
        }
    }

    private mutating func enter(_ string: String) {
        if state.mode == .replace {
            for character in string { overtype(character) }
        } else {
            type(over: cursor..<cursor, adapted(string))
        }
    }

    private mutating func backspace() {
        guard cursor > 0 else { return }
        if state.mode == .replace {
            guard let span = state.typing?.span, cursor > span.range.lowerBound, let old = state.typing?.replaced.popLast() else {
                // Before the start there is nothing to put back.
                _ = text.backward(&cursor)
                state.typing?.stepBack(to: cursor)
                return
            }
            var start = cursor
            _ = text.backward(&start)
            replace(start..<cursor, with: old)
            cursor = start
            state.typing?.shorten(to: start)
            return
        }
        var start = cursor
        _ = text.backward(&start)
        type(over: start..<cursor, [])
    }

    private mutating func erase(to start: Int) {
        if state.mode == .replace {
            while cursor > start { backspace() }
        } else {
            type(over: start..<cursor, [])
        }
    }

    /// How far Ctrl-w and Ctrl-u go. What was typed goes first; what was
    /// there before needs another press.
    private var eraseLimit: Int {
        let line = text.lineStart(cursor)
        guard let origin = state.typing?.origin, origin >= line, origin < cursor else { return line }
        return text.snap(origin)
    }

    /// Ctrl-w: to the start of the word before the cursor.
    private func wordStart() -> Int {
        let line = text.lineStart(cursor)
        guard cursor > line else {
            var at = cursor
            _ = text.backward(&at)
            return at
        }
        var at = cursor
        let limit = eraseLimit
        while at > limit, text.kind(text.previous(at)) == 0 { at = text.previous(at) }
        guard at > limit else { return at }
        let kind = text.kind(text.previous(at))
        while at > limit, text.kind(text.previous(at)) == kind { at = text.previous(at) }
        return at
    }

    /// Brings the macro being recorded up to date, then adds `keys`.
    mutating func record(_ keys: String) {
        if !isPlaying, state.recording != nil, let typed = state.typing?.unrecorded.typed(in: text) {
            state.recording?.text += String(repeating: VimKeyEvent.backspace.macroText, count: typed.before)
                + typed.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
                + String(repeating: VimKeyEvent(key: .deleteForward).macroText, count: typed.after)
        }
        state.typing?.recorded(at: cursor, in: text)
        if !isPlaying { state.recording?.text += keys }
    }

    // MARK: Moving and leaving

    /// Before a key in insert mode: notices a cursor that was moved.
    mutating func prepareTyping() {
        if state.typing == nil {
            state.typing = freshTyping()
        } else if state.typing?.cursor != cursor {
            record("")
            continueTyping(at: cursor)
        }
    }

    /// Insert mode that no command began. Nothing typed, nothing to repeat.
    func freshTyping() -> VimTyping {
        let span = VimTypedSpan(at: cursor, in: text)
        let change = VimChange(command: VimCommand(name: state.mode == .replace ? "R" : "i"))
        return VimTyping(change: change, repeats: 0, span: span, origin: cursor, unrecorded: span, cursor: cursor, moved: true)
    }

    /// The cursor was moved in the middle of typing. As in Vim, `.` repeats
    /// only what is typed from here on.
    mutating func continueTyping(at offset: Int) {
        guard var typing = state.typing else { return }
        let line = text.lineStart(offset), hasTyped = !typing.span.typed(in: text).isEmpty
        if hasTyped { keepChange(typing) }
        // Further right, Ctrl-u still stops where the first typing began.
        if !hasTyped || !(line...offset).contains(typing.origin) { typing.origin = offset }
        typing.change = VimChange(command: VimCommand(name: state.mode == .replace ? "R" : "i"))
        typing.span = VimTypedSpan(at: offset, in: text)
        typing.unrecorded = typing.span
        typing.cursor = offset
        typing.repeats = 0
        typing.replaced = []
        typing.moved = true
        state.typing = typing
    }

    private mutating func keepChange(_ typing: VimTyping) {
        var change = typing.change
        change.typed = typing.span.typed(in: text)
        state.lastChange = change
    }

    mutating func endTyping() {
        guard let typing = state.typing else {
            state.mode = .normal
            return
        }
        let typed = typing.span.typed(in: text)
        if !typing.moved || !typed.isEmpty { keepChange(typing) }
        if typing.repeats > 0 { typeAgain(typed, times: typing.repeats, opening: typing.change.command.name.lowercased() == "o") }
        state.marks["^"] = mark(cursor)
        state.typing = nil
        state.mode = .normal
        state.column = nil
        if cursor > text.lineStart(cursor) { cursor = text.previous(cursor) }
        finishJump()
    }

    private mutating func typeAgain(_ typed: VimTyped, times: Int, opening: Bool) {
        let units = (opening ? adapted("\n") : []) + adapted(typed.text)
        guard units.count * times <= Self.sizeLimit else {
            failed = true
            return
        }
        if state.mode == .insert, typed.before == 0, typed.after == 0 {
            type(over: cursor..<cursor, Array(repeatElement(units, count: times).joined()))
            return
        }
        for _ in 0..<min(times, Self.sizeLimit / (units.count + 1)) {
            let before = (text.length, cursor)
            if opening { type(over: cursor..<cursor, adapted("\n")) }
            apply(typed)
            if before == (text.length, cursor), typed.text.isEmpty { break }
        }
    }
}

extension VimTyping {
    mutating func note(_ change: Range<Int>, count: Int) {
        if change.upperBound < min(origin, span.range.lowerBound) {
            origin += count - change.count
        } else if change.lowerBound < origin, span.removesBreak(change) {
            origin = change.lowerBound
        }
        span.note(change, count: count)
        unrecorded.note(change, count: count)
        if change.upperBound <= cursor {
            cursor += count - change.count
        } else if change.lowerBound < cursor {
            cursor = change.lowerBound + count
        }
    }

    mutating func recorded(at offset: Int, in text: VimText) {
        unrecorded = VimTypedSpan(at: offset, in: text)
    }

    /// Backspace in replace mode, before the start: moves and changes nothing.
    mutating func stepBack(to offset: Int) {
        span.stepBack(to: offset)
        unrecorded.stepBack(to: offset)
        cursor = offset
    }

    /// Backspace in replace mode puts the old text back.
    mutating func shorten(to end: Int) {
        span.shorten(to: end)
        unrecorded.shorten(to: end)
        cursor = end
    }
}

extension VimTypedSpan {
    mutating func stepBack(to offset: Int) {
        before += 1
        range = offset..<offset
    }

    mutating func shorten(to end: Int) {
        range = min(range.lowerBound, end)..<end
    }
}
