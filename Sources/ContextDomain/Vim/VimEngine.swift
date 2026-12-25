import Foundation

/// Vim for a text view: one key in, what to do out. It has no screen code,
/// never touches the clipboard or a file, and holds no copy of the note.
///
/// A key goes through three steps. `VimParser` collects keys into one
/// `VimCommand` value (count, register, operator, motion or object).
/// `VimMachine` runs that value against `VimText`, a view of the note that
/// collects edits. The dot command keeps the value and what was typed, never
/// the keys, and runs it again.
///
/// # Connecting an editor
///
/// Call ``handle(_:in:selection:visible:isComposing:)`` from `keyDown` for
/// every key, and do what the ``VimEffect`` says, in this order:
///
/// 1. `undo?.begins`: open an undo group and keep `undo.before` with it.
/// 2. `edit`: replace that range. This is the whole change, also for a macro.
///    If the text view refuses, close the group if this effect opened it,
///    call ``didRefuseEdit(in:)``, select what it returns, and stop here.
/// 3. `undo?.ends`: close the group, and drop it if nothing changed.
/// 4. `selection`: select it, and keep `cursor` in view if `scroll` asks.
/// 5. `clipboard`: put it on the Mac clipboard. Only `"+` and `"*` do this.
/// 6. `action`: `.passThrough` gives the key to the text view. `.undo(3)`
///    undoes three groups. `.escapeInNormalMode` is the only Esc that may
///    close the overlay or reject a proposal.
/// 7. `message`: show it for a moment, where the mode is shown.
///
/// **The text.** Pass `textStorage.mutableString`. `textView.string` copies
/// the whole note on every key. Any `NSString` works; it is only read.
///
/// **Undo** belongs to the text view's undo manager. One command is one
/// step, a macro or a dot too, and so is one stay in insert mode, from the
/// key that entered it to Esc. In between, everything that changes the text
/// belongs to the open step. After an undo or redo, by `u` or by ⌘Z, call
/// ``didUndo(_:before:isRedo:in:)`` once per step and select what it returns.
///
/// **Text that changes any other way** must be reported with
/// ``textDidChange(in:replacement:text:)``: typing, Backspace, an input
/// method, autocorrect, paste, list continuation, an AI edit. That is how
/// marks stay in place and how `.` learns what was typed. Don't report the
/// engine's own `edit`, and don't report an undo twice.
///
/// **When a report is forgotten,** or an edit refused in silence, the next
/// key finds a text of another length than expected. The engine then drops
/// the unfinished command or selection, and that key with it, rather than
/// change the wrong text. In plain normal or insert mode the key works as
/// always. Either way the effect says `isOutOfStep`: assert that it is false.
/// A forgotten change that keeps the length goes unnoticed.
///
/// **The mouse.** Call ``didSelect(_:in:)`` when the selection changes for a
/// reason of its own. A click drops half-typed commands and the remembered
/// column; a drag starts visual mode. Should a call be missed, the next key
/// notices that the selection moved and does the same. When it only went
/// along with text that came in elsewhere, call ``didFollow(_:in:)``, which
/// keeps a half-typed command.
///
/// **Input methods.** While `hasMarkedText()` is true, pass `isComposing`:
/// every key then passes through, Esc too. Report the text changes as usual,
/// and 日本 repeats with `.` like anything else. In replace mode, composed
/// text is inserted and doesn't overwrite.
///
/// **The clipboard** is a value. When ``mayReadClipboard(_:)`` says so and the
/// pasteboard's change count shows that someone else wrote to it, hand it over
/// with ``setClipboard(_:)`` before the key. (Handing back what
/// `effect.clipboard` gave is harmless: it stays whole lines if it was.)
///
/// **The bottom line** can show ``mode``, ``pendingKeys``, ``prompt``
/// and ``recordingRegister``.
///
/// ⌘ shortcuts always pass through, in every mode.
///
/// # Lines
///
/// The lines are the ones the text view shows. A note that ends in a newline
/// has an empty last line, which can be clicked and typed on, so `G` and `j`
/// go there. (Vim opens such a *file* without that line. Everything here
/// matches Vim with the shown lines in its buffer.) `\r\n` is one break, and
/// new lines in such a note get `\r\n` too. A `\r` alone is no break.
///
/// # Different from Vim on purpose
///
/// - A character is what the text view calls one: a family emoji, a flag or
///   a skin tone is one step, and is never split. Vim sees several.
/// - `i”` and `i’` work on curly quotes. `il`, `al`, `ih` and `ah` are the
///   Markdown list item and heading section.
/// - A search is plain text, not a pattern, and `/` can be searched for.
/// - One stay in insert mode is one undo step, even with arrow keys in it.
/// - Marks follow edits from outside. Vim counts their columns in bytes, so
///   there they drift after accents and emoji.
/// - A command that would add more than ``sizeLimit`` is refused, and a macro
///   stops after a fixed amount of work. An `u` inside a macro takes back
///   what that macro did; when it did nothing yet, the macro ends there.
/// - `>` uses spaces, `indentWidth` per level. `%` doesn't know `/* */` or
///   `#if`.
/// - `.` repeats what typing did to the text, not its keys. That shows only
///   when Backspace, Del, Ctrl-w or Ctrl-u met something else the first time.
/// - `gu`, `gU` and `g~` over nothing (`gu0` in the first column) do nothing.
///   In Vim they change a character. `r` and Return over a selection puts
///   line breaks, not carriage returns.
/// - `H`, `M` and `L` in a macro mean the lines on screen before it began.
/// - There is no `:`, `!`, `=`, `gq`, `z`, `U`, `Ctrl-v` or `Ctrl-o`. They
///   are read as whole commands and do nothing.
public struct VimEngine: Sendable {
    /// Most text one command may add, in UTF-16 units.
    public static let sizeLimit = VimMachine.sizeLimit

    private var state: VimState
    /// How long the text is, as far as the engine was told.
    private var length: Int?
    /// A report came that doesn't fit the ones before it.
    private var missedReport = false
    /// From before the last edit, should the text view refuse it.
    private var beforeEdit: (state: VimState, cursor: Int)?

    /// - Parameters:
    ///   - startingMode: `.insert` for a note someone is about to type in.
    ///   - indentWidth: spaces per level for `>` and `<`; the app nests list
    ///     items by two.
    public init(startingMode: VimMode = .normal, indentWidth: Int = 2) {
        state = VimState(mode: startingMode.isVisual ? .normal : startingMode, indentWidth: min(max(indentWidth, 1), 16))
    }

    // MARK: What the bottom line shows

    public var mode: VimMode { state.mode }
    /// Keys of a command that isn't complete, such as `2d`.
    public var pendingKeys: String {
        if state.typing?.awaitsRegister == true { return "^R" }
        return state.parser.prompt == nil ? state.parser.keys : ""
    }
    /// The `/` or `?` line, while its pattern is being typed. There are no
    /// `:` commands, but the line is there too, so that `:w` and Return, a
    /// habit of years, doesn't move the cursor or change text.
    public var prompt: VimPrompt? { state.parser.prompt }
    /// The register a macro is being recorded into.
    public var recordingRegister: Character? { state.recording?.register }

    /// Where the next command starts: in visual mode the end that moves.
    public var cursor: Int { state.cursor }

    // MARK: Keys

    /// One key press.
    /// - Parameters:
    ///   - text: the note, as it is before the key.
    ///   - selection: the text view's selection.
    ///   - visible: the characters on screen, for `H`, `M`, `L` and Ctrl-d.
    ///   - isComposing: an input method has marked text.
    public mutating func handle(
        _ key: VimKeyEvent, in text: NSString, selection: NSRange, visible: NSRange? = nil, isComposing: Bool = false
    ) -> VimEffect {
        let passed = VimEffect(action: .passThrough, cursor: selection.location)
        if key.command || isComposing { return passed }
        let key = key.normalized
        if key.option, key.isMovement || state.mode == .insert { return passed }

        expect(text.length)
        let isOutOfStep = missedReport
        missedReport = false
        let text = VimText(text)
        if isOutOfStep, let effect = catchUp(in: text, selection: selection) { return effect }
        let stateBefore = state
        if !state.mode.isTyping, selection != state.selection { select(selection, in: text) }
        let shown = visible.map { Self.clamp($0, to: text.length) } ?? 0..<text.length
        let cursor = text.snap(state.mode.isVisual ? state.cursor : Self.clamp(selection, to: text.length).lowerBound)
        state.undoneFrom = nil
        var machine = VimMachine(text: text, state: state, cursor: cursor, visible: shown)

        if state.mode.isTyping {
            machine.prepareTyping()
            if passes(key) {
                // Arrow keys leave no other trace, so a macro needs the key.
                if key.isMovement { machine.record(key.macroText) }
                state = machine.state
                let begins = !state.stepIsOpen
                state.stepIsOpen = true
                var effect = VimEffect(action: .passThrough, cursor: cursor,
                                       undo: begins ? VimUndoStep(begins: true, ends: false, before: machine.moment) : nil)
                effect.isOutOfStep = isOutOfStep
                return effect
            }
        } else {
            if state.mode == .normal { machine.cursor = machine.settled(cursor) }
            machine.state.recording?.text += key.macroText
        }
        if let macro = machine.press(key) { machine.play(macro) }
        var effect = finish(machine)
        effect.isOutOfStep = isOutOfStep
        length = machine.text.length
        beforeEdit = effect.edit == nil ? nil : (stateBefore, cursor)
        return effect
    }

    // MARK: Staying in step

    /// Notes how long the text is, and whether that is news.
    private mutating func expect(_ length: Int, after change: Int = 0) {
        if let known = self.length, known + change != length { missedReport = true }
        self.length = length
    }

    /// The text changed behind the engine's back. Returns what to answer when
    /// the key is dropped too, because it belonged to something unfinished.
    private mutating func catchUp(in text: VimText, selection: NSRange) -> VimEffect? {
        let isUnfinished = state.mode.isVisual || !state.parser.isEmpty || state.parser.prompt != nil
        state.parser.reset()
        state.column = nil
        state.selection = nil
        state.hasNoLines = false
        state.typing = nil
        if state.mode.isTyping {
            // What was typed so far is unknown, and the undo step perhaps gone.
            state.stepIsOpen = false
            return nil
        }
        guard isUnfinished else { return nil }
        let cursor = NSRange(location: min(max(selection.location, 0), text.length), length: 0)
        var effect = VimEffect(action: .rejected, selection: select(cursor, showing: text), cursor: state.cursor)
        effect.isOutOfStep = true
        return effect
    }

    /// The text view didn't make the last effect's `edit`. The engine goes
    /// back to how it was before that key, without the unfinished command.
    /// - Returns: the selection to show.
    @discardableResult
    public mutating func didRefuseEdit(in text: NSString) -> NSRange {
        let cursor = beforeEdit?.cursor ?? state.cursor
        if let beforeEdit { state = beforeEdit.state }
        beforeEdit = nil
        length = text.length
        missedReport = false
        state.parser.reset()
        let shown = NSRange(location: min(cursor, text.length), length: 0)
        if state.mode.isTyping {
            // `3i`: Esc must work the second time.
            state.typing?.repeats = 0
            return shown
        }
        return select(shown, showing: VimText(text))
    }

    /// Whether the text view does this one itself, in insert or replace mode.
    private func passes(_ key: VimKeyEvent) -> Bool {
        if state.typing?.awaitsRegister == true || key.key == .escape { return false }
        if key.isMovement { return true }
        if key.control { return !["r", "w", "u"].contains(key.character) }
        return state.mode == .insert
    }

    /// Turns what the machine did into an effect.
    private mutating func finish(_ machine: VimMachine) -> VimEffect {
        let text = machine.text, typing = machine.state.mode.isTyping
        // An edit can join what is on either side of the cursor.
        var cursor = text.snap(machine.cursor)
        if cursor != machine.cursor, typing, !text.isLineEnd(cursor) { cursor = text.next(cursor) }
        let edit = text.takeEdit()
        state = machine.state
        state.cursor = cursor
        state.typing?.cursor = cursor
        state.anchor = text.snap(state.anchor)
        state.selection = selection(in: text)

        var effect = VimEffect(action: machine.action, edit: edit, selection: state.selection, cursor: cursor,
                               clipboard: machine.clipboard, scroll: machine.scroll)
        effect.message = machine.message
        if machine.failed {
            effect.action = .rejected
        } else if effect.action == .handled, !pendingKeys.isEmpty || prompt != nil {
            effect.action = .pending
        }
        if (typing && !state.stepIsOpen) || (!typing && (state.stepIsOpen || machine.before != nil)) {
            var before = machine.before ?? machine.moment
            if let start = edit?.range.location, before.cursor.line > start {
                before.linesDown = text.originalBreaks(in: start..<before.cursor.line)
            }
            before.leavesNoLines = state.hasNoLines
            effect.undo = VimUndoStep(begins: !state.stepIsOpen, ends: !typing, before: before)
        }
        state.stepIsOpen = typing
        return effect
    }

    // MARK: The selection

    private static func clamp(_ range: NSRange, to length: Int) -> Range<Int> {
        let start = min(max(range.location, 0), length)
        return start..<(start + min(max(range.length, 0), length - start))
    }

    /// The selection that shows the current state.
    private func selection(in text: VimText) -> NSRange {
        guard state.mode.isVisual else { return NSRange(location: state.cursor, length: 0) }
        var first = min(state.anchor, state.cursor), last = max(state.anchor, state.cursor)
        if state.mode == .visualLine {
            first = text.lineStart(first)
            last = text.lineEnd(last)
        }
        let end = text.isLineEnd(last) ? last + text.breakLength(last) : text.next(last)
        return NSRange(first..<end)
    }

    /// Takes over a selection the engine didn't make.
    private mutating func select(_ selection: NSRange, in text: VimText) {
        let range = Self.clamp(selection, to: text.length)
        state.parser.reset()
        state.column = nil
        if !state.mode.isTyping {
            state.mode = range.isEmpty ? .normal : .visual
            state.anchor = text.snap(range.lowerBound)
            state.cursor = state.anchor
            if !range.isEmpty, range.upperBound > state.anchor {
                var last = range.upperBound
                _ = text.backward(&last)
                state.cursor = max(last, state.anchor)
            }
        }
        state.selection = selection
    }

    /// The mouse, or anything else but a key, changed the selection.
    /// Returns the selection to show instead: a click after the last
    /// character of a line puts a block cursor on that character.
    ///
    /// In insert mode a selection is the text view's own business: the next
    /// character replaces it.
    @discardableResult
    public mutating func didSelect(_ selection: NSRange, in text: NSString) -> NSRange {
        expect(text.length)
        return select(selection, showing: VimText(text))
    }

    private mutating func select(_ selection: NSRange, showing text: VimText) -> NSRange {
        select(selection, in: text)
        guard state.mode == .normal else { return selection }
        let machine = VimMachine(text: text, state: state, cursor: state.cursor, visible: 0..<0)
        state.cursor = machine.settled(state.cursor)
        let shown = NSRange(location: state.cursor, length: 0)
        state.selection = shown
        return shown
    }

    /// The caret went along with a change that ``textDidChange(in:replacement:text:)``
    /// was told of, one that nobody made here. What is half typed stays.
    /// Returns the selection to show instead.
    @discardableResult
    public mutating func didFollow(_ selection: NSRange, in text: NSString) -> NSRange {
        expect(text.length)
        let text = VimText(text)
        guard !missedReport, state.mode.isTyping || selection.length == 0 && !state.mode.isVisual else { return select(selection, showing: text) }
        state.selection = selection
        guard !state.mode.isTyping else { return selection }
        state.cursor = Self.clamp(selection, to: text.length).lowerBound
        state.cursor = VimMachine(text: text, state: state, cursor: state.cursor, visible: 0..<0).settled(text.snap(state.cursor))
        let shown = NSRange(location: state.cursor, length: 0)
        state.selection = shown
        return shown
    }

    /// Forgets everything half done: a pending command, a selection, a
    /// recording, the insert in progress. Close the undo group if one is
    /// open: the next change begins a new one. What registers hold, and what `.`,
    /// `;` and `n` repeat, stays. Marks belong to one note, so pass
    /// `keepingMarks: false` for another one.
    public mutating func reset(to mode: VimMode = .normal, keepingMarks: Bool = true) {
        state.parser.reset()
        state.mode = mode.isVisual ? .normal : mode
        state.column = nil
        state.selection = nil
        state.typing = nil
        state.recording = nil
        state.stepIsOpen = false
        state.hasNoLines = false
        length = nil
        missedReport = false
        beforeEdit = nil
        if !keepingMarks {
            state.marks = VimState.noMarks
            state.lastSelection = nil
        }
    }

    // MARK: Changes the engine didn't make

    /// The text changed by something other than an effect's `edit` or an undo.
    /// - Parameters:
    ///   - range: what was replaced, in the text as it was.
    ///   - replacement: what is there now.
    ///   - text: the note as it is now.
    /// - Returns: in visual mode the selection to show, which moved with its
    ///   words. Otherwise nil: the text view knows where its caret went.
    @discardableResult
    public mutating func textDidChange(in range: NSRange, replacement: String, text: NSString) -> NSRange? {
        let text = VimText(text)
        let count = replacement.utf16.count
        expect(text.length, after: count - max(range.length, 0))
        let old = Self.clamp(range, to: max(text.length - count + max(range.length, 0), 0))
        state.hasNoLines = false
        if state.mode == .normal, old.contains(state.cursor), !state.parser.isEmpty || state.parser.prompt != nil {
            // What the command was to start from is gone. A macro that is
            // being recorded drops it there too.
            state.parser.reset()
            state.recording?.text += VimKeyEvent(key: .escape).macroText
        }
        follow(old, count: count, typing: state.mode.isTyping, in: text)
        if state.mode.isTyping {
            if state.typing == nil {
                let machine = VimMachine(text: text, state: state, cursor: old.lowerBound, visible: 0..<0)
                state.typing = machine.freshTyping()
                state.typing?.note(old.lowerBound..<old.lowerBound, count: count)
            } else {
                state.typing?.note(old, count: count)
            }
        } else {
            state.column = nil
            state.selection = state.mode.isVisual ? selection(in: text) : nil
        }
        return state.mode.isVisual ? state.selection : nil
    }

    /// An undo or redo of one step was applied. Call it for each step.
    /// - Parameters:
    ///   - change: what the undo did, its range in the text before the undo.
    ///   - before: what came with the step when it began, or nil for a step
    ///     that wasn't the engine's, such as an AI edit.
    ///   - text: the note as it is now.
    /// - Returns: the selection to show, where Vim would put the cursor.
    @discardableResult
    public mutating func didUndo(_ change: VimEdit, before: VimMoment?, isRedo: Bool = false, in text: NSString) -> NSRange {
        let text = VimText(text)
        let count = change.replacement.utf16.count
        expect(text.length, after: count - max(change.range.length, 0))
        let old = Self.clamp(change.range, to: max(text.length - count + max(change.range.length, 0), 0))
        var machine = VimMachine(text: text, state: state, cursor: 0, visible: 0..<0)
        let before = before ?? VimMoment(cursor: machine.mark(text.snap(old.lowerBound)), marks: [:])
        if let from = state.undoneFrom {
            state.marks["`"] = state.marks["'"]
            state.marks["'"] = from
            state.undoneFrom = nil
        }
        // Whole lines that come back push the line there down.
        let isLines = old.isEmpty && change.replacement.hasSuffix("\n") && text.lineStart(old.lowerBound) == old.lowerBound
        if !old.isEmpty {
            // Marks on lines that go, such as the jump mark, go too.
            state.marks = state.marks.filter { $0.value.line <= old.lowerBound || $0.value.line > old.upperBound }
        }
        follow(old, count: count, typing: !isLines, in: text)
        state.typing = nil
        state.stepIsOpen = false
        state.hasNoLines = isRedo ? before.leavesNoLines : before.hadNoLines
        state.parser.reset()
        state.column = nil
        if state.mode.isVisual { state.mode = .normal }

        if !isRedo {
            // Marks that went with their line are back, and `gv` too.
            for (name, mark) in before.marks where name.isLetter { state.marks[name] = mark }
            state.lastSelection = before.selection ?? state.lastSelection
        }

        // Back to where the cursor was, unless that is far from the change.
        machine.state = state
        let first = text.lineStart(old.lowerBound), last = text.lineEnd(old.lowerBound + count)
        let nearFirst = text.previousLine(first) ?? first, nearLast = text.nextLine(last).map(text.lineEnd) ?? last
        var cursor = before.cursor
        if isRedo, before.linesDown > 0 {
            let below = text.line(before.linesDown, after: old.lowerBound)
            cursor = VimMark(line: below.start, column: cursor.column)
            // Its line is gone: the last one, from its start.
            if below.moved < before.linesDown { cursor.column = text.firstNonBlank(below.start) - below.start }
        }
        let line = min(cursor.line, text.length)
        let isNear = (nearFirst...nearLast).contains(line) && text.lineStart(line) == line
        state.cursor = isNear ? machine.position(of: cursor) : text.firstNonBlank(first)
        if state.mode == .normal { state.cursor = machine.settled(state.cursor) }
        finishJump(in: text)
        let shown = NSRange(location: state.cursor, length: 0)
        state.selection = shown
        return shown
    }

    private mutating func finishJump(in text: VimText) {
        var machine = VimMachine(text: text, state: state, cursor: state.cursor, visible: 0..<0)
        machine.finishJump()
        state.marks = machine.state.marks
    }

    /// Moves marks and the selection over a change that already happened.
    /// While typing, a mark further along the same line stays in its column,
    /// as in Vim; otherwise it stays with its character.
    private mutating func follow(_ range: Range<Int>, count: Int, typing: Bool, in text: VimText) {
        func moved(_ offset: Int) -> Int {
            offset >= range.upperBound ? offset + count - range.count : min(offset, range.lowerBound)
        }
        func moved(_ mark: VimMark) -> VimMark {
            if typing, mark.line <= range.lowerBound { return mark }
            if range.upperBound <= mark.line {
                // The column may lie behind the line's end, and stays there.
                let start = min(max(moved(mark.line), 0), text.length), line = text.lineStart(start)
                return VimMark(line: line, column: start - line + mark.column)
            }
            let at = min(max(moved(mark.line + mark.column), 0), text.length)
            let line = text.lineStart(at)
            return VimMark(line: line, column: at - line)
        }
        state.marks = state.marks.mapValues(moved)
        if var last = state.lastSelection {
            last.anchor = moved(last.anchor)
            last.cursor = moved(last.cursor)
            state.lastSelection = last
        }
        state.anchor = text.snap(moved(state.anchor))
        state.cursor = text.snap(moved(state.cursor))
    }

    // MARK: Registers

    /// Whether this key may read `"+`. Only then does an editor need to look
    /// at the Mac clipboard, which macOS may ask the user about.
    public func mayReadClipboard(_ key: VimKeyEvent) -> Bool {
        guard let name = key.character, !key.command else { return false }
        func isClipboard(_ name: Character?) -> Bool { name == "+" || name == "*" }
        if isClipboard(name) {
            return state.typing?.awaitsRegister == true || state.parser.keys.hasSuffix("\"") || state.parser.keys.hasSuffix("@")
        }
        if name == "." { return isClipboard(state.lastChange?.command.register) }
        return state.parser.keys.hasSuffix("@") && state.registers.values.contains { $0.text.contains(where: isClipboard) }
    }

    /// The Mac clipboard now holds `text`, copied by another app or by ⌘C.
    /// As in Vim, text that ends in a line break counts as whole lines.
    public mutating func setClipboard(_ text: String) {
        guard state.registers["+"]?.text != text else { return }
        state.registers["+"] = text.isEmpty ? nil : VimRegister(text: text, linewise: text.hasSuffix("\n") || text.hasSuffix("\r\n"))
    }

    /// What a register holds: `"a` to `"z`, `"0` to `"9`, `"-`, `"+`, and `""`.
    public func register(_ name: Character) -> VimRegister? {
        VimMachine(text: VimText(""), state: state, cursor: 0, visible: 0..<0).register(name)
    }

    /// Where a mark is now, in the note as it is now.
    public func mark(_ name: Character, in text: NSString) -> Int? {
        VimMachine(text: VimText(text), state: state, cursor: 0, visible: 0..<0).position(ofMark: name)
    }
}
