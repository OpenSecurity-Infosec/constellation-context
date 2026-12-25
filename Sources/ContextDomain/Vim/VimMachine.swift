import Foundation

/// A place that follows its line, as Vim's marks do: typing in front of it
/// on the same line doesn't move it, lines coming and going do.
struct VimMark: Equatable, Sendable {
    /// Offset of the line's start.
    var line: Int
    var column: Int
}

/// The size of a selection, so `.` can repeat a visual command elsewhere.
struct VimExtent: Equatable, Sendable {
    var linewise: Bool
    var lines: Int
    /// Width on one line, else the column on the last; `.max` after `$`.
    var column: Int
}

/// The last change, for `.`: the command as data, and what was typed.
struct VimChange: Equatable, Sendable {
    var command: VimCommand
    var extent: VimExtent?
    var typed: VimTyped?
}

struct VimSelection: Equatable, Sendable {
    var linewise: Bool
    var anchor: VimMark
    var cursor: VimMark
    var column: Int?
}

/// Everything the engine remembers between keys. Offsets refer to the text
/// as it is now.
struct VimState: Sendable {
    var mode: VimMode
    var parser = VimParser()
    /// Fixed end of the selection in visual mode.
    var anchor = 0
    /// Column `j` and `k` aim for; `.max` after `$`, nil when to be measured.
    var column: Int?
    /// The cursor as of the last key; in visual mode the moving end.
    var cursor = 0
    /// The selection last handed to the editor.
    var selection: NSRange?

    var registers: [Character: VimRegister] = [:]
    /// The register `""` stands for: the last one written.
    var unnamed: Character = "0"
    var marks = VimState.noMarks
    /// `''` starts out at the top.
    static let noMarks: [Character: VimMark] = ["'": VimMark(line: 0, column: 0)]
    /// Where `u` was pressed.
    var undoneFrom: VimMark?
    var lastSelection: VimSelection?
    var lastFind: VimFind?
    var lastSearch: VimSearch?
    var lastChange: VimChange?
    /// How much the last visual command covered, for `3v`.
    var lastExtent: VimExtent?
    /// Lines Ctrl-d and Ctrl-u move, once a count was given.
    var scrollLines: Int?

    var recording: (register: Character, text: String)?
    var lastMacro: Character?
    var typing: VimTyping?
    /// `dd` took the only line. Deleting nothing then leaves the registers
    /// alone, so a second `dd` doesn't cost you the first.
    var hasNoLines = false
    var stepIsOpen = false
    var indentWidth: Int
}

/// Runs one key's worth of commands against the text. It lives only while
/// ``VimEngine/handle(_:in:selection:visible:isComposing:)`` runs.
struct VimMachine {
    /// Most text one command may add, in UTF-16 units. Vim would try to fill
    /// the memory for `99999999p`.
    static let sizeLimit = 2_000_000
    /// Where a macro is stopped, about a tenth of a second on a Mac of 2024.
    /// It counts text read and moved, and something for each key, not time:
    /// the same macro stops at the same place on every Mac.
    static let macroWork = 100_000_000
    static let keyWork = 1_000

    let text: VimText
    var state: VimState
    var cursor: Int
    var visible: Range<Int>

    /// The current command wasn't possible.
    var failed = false
    var action: VimEffect.Action = .handled
    var clipboard: VimRegister?
    var scroll: VimScrollRequest?
    var message: String?
    /// How things were when the first change was made. Set without a change
    /// too where Vim makes an undo step of nothing.
    var before: VimMoment?
    /// What `.` types instead of the user.
    var replay: VimTyped?
    /// Which mode `gv` brings back, where that isn't the current one.
    var reselectsLines: Bool?
    /// A macro is typing, not the user.
    var isPlaying = false

    init(text: VimText, state: VimState, cursor: Int, visible: Range<Int>) {
        self.text = text
        self.state = state
        self.cursor = cursor
        self.visible = visible
    }

    // MARK: Running commands

    mutating func run(_ command: VimCommand) {
        failed = false
        if state.mode.isVisual { runVisual(command) } else { runNormal(command) }
        if state.mode == .normal { cursor = settled(cursor) }
        if !state.mode.isTyping, command.name != "u", command.name != "<c-r>" { finishJump() }
    }

    /// Shorthands, as `:help x`, `:help s` and so on define them.
    private static let shorthands: [String: (VimOperator, String)] = [
        "x": (.delete, "l"), "X": (.delete, "h"), "D": (.delete, "$"), "C": (.change, "$"),
        "s": (.change, "l"), "S": (.change, "lines"), "Y": (.yank, "lines"),
    ]

    private mutating func runNormal(_ typed: VimCommand) {
        var command = typed
        if let (operation, name) = Self.shorthands[command.name], command.operation == nil {
            command.operation = operation
            command.name = name
        }
        if command.operation != nil { return operate(command) }

        switch command.name {
        case "i", "a", "I", "A", "gI", "gi", "o", "O", "R": insert(command)
        case "r": replaceCharacters(command)
        case "~": swapCase(command)
        case "J", "gJ":
            let lines = max(command.count, 2)
            let below = text.line(lines - 1, after: cursor).moved
            guard below > 0 || lines > 2 else {
                failed = true
                return
            }
            command.count = below + 1
            state.lastChange = VimChange(command: command)
            guard below > 0 else {
                // Nothing to join, yet Vim counts it as a change.
                touch()
                state.hasNoLines = false
                state.column = nil
                cursor = text.lineStart(cursor)
                return
            }
            join(below + 1, spaced: command.name == "J")
        case "p", "P", "gp", "gP":
            state.lastChange = VimChange(command: command)
            put(command)
        case ".": repeatChange(count: command.count)
        case "u", "<c-r>":
            // An undo is a jump too, once `didUndo` says that there was one.
            state.column = nil
            state.undoneFrom = mark(cursor)
            action = command.name == "u" ? .undo(command.times) : .redo(command.times)
        case "v", "V":
            startSelection(linewise: command.name == "V")
            if command.count > 0 { selectAgain(command.count) }
        case "gv": reselect()
        default: runShared(command)
        }
    }

    /// Commands that are the same with and without a selection.
    private mutating func runShared(_ command: VimCommand) {
        switch command.name {
        case "m":
            guard let name = command.argument?.first, name.isASCII, name.isLetter || name == "'" || name == "`" else {
                failed = true
                return
            }
            state.marks[name == "`" ? "'" : name] = mark(cursor)
        case "q":
            guard let name = command.argument?.first, name == "\"" || (VimParser.isRegister(name) && !"+*-_".contains(name)) else {
                failed = true
                return
            }
            if !isPlaying { state.recording = (name, "") }
        case "stop recording": if !isPlaying { stopRecording() }
        case "<c-d>", "<c-u>", "<c-f>", "<c-b>": scrollPage(command)
        default:
            if move(command) == nil { failed = true }
        }
    }

    private mutating func scrollPage(_ command: VimCommand) {
        let shown = text.breaks(in: text.lineStart(visible.lowerBound)..<visible.upperBound) + 1
        let lines: Int
        if command.name == "<c-d>" || command.name == "<c-u>" {
            if command.count > 0 { state.scrollLines = min(command.count, shown) }
            lines = state.scrollLines ?? max(shown / 2, 1)
        } else {
            lines = min(max(shown - 2, 1) * command.times, VimParser.countLimit)
        }
        let down = command.name == "<c-d>" || command.name == "<c-f>"
        let target = down ? text.line(lines, after: cursor) : text.line(lines, before: cursor)
        state.column = nil
        guard target.moved > 0 else {
            failed = true
            return
        }
        cursor = firstCharacter(target.start)
        scroll = .lines(down ? lines : -lines)
    }

    // MARK: Selecting

    mutating func startSelection(linewise: Bool) {
        state.anchor = cursor
        state.mode = linewise ? .visualLine : .visual
    }

    mutating func endSelection() {
        // `gv` means what the user selected, not what `.` did.
        if replay == nil {
            state.lastSelection = VimSelection(
                linewise: reselectsLines ?? (state.mode == .visualLine), anchor: mark(state.anchor), cursor: mark(cursor), column: state.column)
        }
        state.mode = .normal
    }

    /// `3v` selects three times as much as the last visual command did, or
    /// three characters when there was none.
    private mutating func selectAgain(_ times: Int) {
        guard let extent = state.lastExtent else {
            if times > 1 { _ = move(VimCommand(count: times - 1, name: state.mode == .visualLine ? "j" : "l")) }
            return
        }
        let wide = extent.linewise || extent.lines > 1
        let column = wantedColumn(), offset = cursor - text.lineStart(cursor)
        state.mode = extent.linewise ? .visualLine : .visual
        if wide {
            cursor = text.line(min(extent.lines * times, VimParser.countLimit) - 1, after: cursor).start
            cursor = text.snap(min(cursor + offset, text.lineEnd(cursor)))
            state.column = nil
        }
        if !extent.linewise {
            let wanted = extent.lines > 1 ? extent.column : column + min(extent.column, VimParser.countLimit) * times - 1
            cursor = place(column: extent.column == .max ? .max : wanted, inLine: cursor)
            state.column = extent.column == .max ? .max : extent.lines > 1 ? wanted : nil
        }
    }

    private mutating func reselect() {
        guard let last = state.lastSelection else {
            failed = true
            return
        }
        if state.mode.isVisual { endSelection() }
        state.anchor = position(of: last.anchor)
        cursor = position(of: last.cursor)
        state.mode = last.linewise ? .visualLine : .visual
        state.column = last.column
    }

    private static let visualOperators: [String: VimOperator] = [
        "x": .delete, "<bs>": .delete, "X": .delete, "D": .delete,
        "s": .change, "S": .change, "R": .change, "C": .change, "Y": .yank, "~": .swapCase, "u": .lowercase, "U": .uppercase, "J": .join, "gJ": .joinPlain, "r": .replace,
        "I": .insertBefore, "A": .insertAfter,
    ]

    private mutating func runVisual(_ typed: VimCommand) {
        var command = typed
        if let operation = Self.visualOperators[command.name], command.operation == nil {
            command.operation = operation
            // Vim on the Mac maps it to `"-d`.
            if command.name == "<bs>" { command.register = "-" }
            let isUppercase = ["X", "D", "S", "R", "C", "Y", "I", "A"].contains(command.name)
            command.name = "selection"
            if isUppercase {
                // Whole lines for this command, but `gv` brings back what
                // was selected.
                reselectsLines = state.mode == .visualLine
                state.mode = .visualLine
                operate(command)
                reselectsLines = nil
                return
            }
        }
        if command.operation != nil { return operate(command) }

        switch command.name {
        case "v", "V":
            let mode: VimMode = command.name == "v" ? .visual : .visualLine
            if state.mode == mode { endSelection() } else { state.mode = mode }
        case "o", "O":
            if cursor != state.anchor { state.column = nil }
            swap(&cursor, &state.anchor)
        case "gv": reselect()
        case "p", "P", "gp", "gP": putOverSelection(command)
        default:
            if command.name.count == 2, "ia".contains(command.name.prefix(1)) {
                if object(command) == nil { failed = true }
            } else {
                runShared(command)
            }
        }
    }

    // MARK: Repeating

    private mutating func repeatChange(count: Int) {
        guard var change = state.lastChange else {
            failed = true
            return
        }
        // A repeated visual command keeps its own count.
        if count > 0, change.extent == nil { change.command.count = count }
        // `"1p...` walks through the numbered registers.
        if let digit = change.command.register?.wholeNumberValue, (1...8).contains(digit) {
            change.command.register = Character(String(digit + 1))
        }
        replay = change.typed ?? VimTyped()
        defer { replay = nil }
        if let extent = change.extent {
            startSelection(linewise: extent.linewise)
            // On a tab, Vim measures from where the block sits: its end.
            let place = text.column(cursor), start = place.start + (text.unit(cursor) == 9 ? place.width - 1 : 0)
            let offset = cursor - text.lineStart(cursor)
            cursor = text.line(extent.lines - 1, after: cursor).start
            if extent.column == .max {
                cursor = extent.linewise ? text.lastCharacter(cursor) : text.lineEnd(cursor)
                state.column = .max
            } else if extent.linewise {
                cursor = text.snap(min(cursor + offset, text.lineEnd(cursor)))
            } else {
                cursor = text.offset(column: extent.lines == 1 ? start + extent.column - 1 : extent.column, inLine: cursor)
            }
            runVisual(change.command)
        } else {
            runNormal(change.command)
        }
    }

    // MARK: Macros

    private mutating func stopRecording() {
        guard let recording = state.recording else { return }
        state.recording = nil
        // Without the `q` that ended it.
        let text = String(recording.text.dropLast())
        let name = Character(recording.register.lowercased())
        let appends = name != recording.register
        let before = appends ? state.registers[name]?.text ?? "" : ""
        if name != "\"" { state.registers[name] = VimRegister(text: before + text) }
    }

    /// Types a register. It stops at the first command that fails.
    mutating func play(_ command: VimCommand) {
        var name = command.argument?.first.map { Character($0.lowercased()) }
        if name == "@" { name = state.lastMacro }
        guard let name, name != "_", let value = register(name), !value.text.isEmpty else {
            failed = true
            return
        }
        state.lastMacro = name

        // A macro that ends by calling itself is a loop, so finished frames
        // go before new ones are added.
        var frames = [(keys: Array(value.text), next: 0, times: command.times)]
        var played = 0
        let begun = text.work
        let wasPlaying = isPlaying
        isPlaying = true
        defer { isPlaying = wasPlaying }
        while var frame = frames.popLast() {
            if frame.next == frame.keys.count {
                frame.times -= 1
                frame.next = 0
                if frame.times > 0 { frames.append(frame) }
                continue
            }
            let key = VimKeyEvent(macroCharacter: frame.keys[frame.next])
            frame.next += 1
            if frame.next < frame.keys.count || frame.times > 1 { frames.append(frame) }
            played += 1
            guard text.work - begun + played * Self.keyWork <= Self.macroWork else { return stopMacro() }
            if let inner = press(key) {
                var name = inner.argument?.first.map { Character($0.lowercased()) }
                if name == "@" { name = state.lastMacro }
                guard let name, name != "_", let value = register(name), !value.text.isEmpty, frames.count < 1000 else {
                    failed = true
                    return
                }
                state.lastMacro = name
                frames.append((Array(value.text), 0, inner.times))
            }
            // Undo inside a macro takes back what the macro did so far.
            if case .undo = action, text.isEdited {
                action = .handled
                text.revert()
                if let before {
                    cursor = position(of: before.cursor)
                    state.marks = before.marks
                    state.lastSelection = before.selection
                }
                before = nil
            }
            if case .handled = action {} else { return }
            if failed {
                state.parser.reset()
                return
            }
        }
    }

    /// Ends a macro that ran too long between two keys. What it did so far
    /// stays, as one step to undo; what it was in the middle of doesn't.
    private mutating func stopMacro() {
        state.parser.reset()
        if state.mode.isTyping {
            state.typing?.repeats = 0
            endTyping()
        } else if state.mode.isVisual {
            endSelection()
        }
        cursor = settled(cursor)
        failed = true
        message = "The macro took too long and was stopped"
    }

    /// One key, from the keyboard or a macro. Returns a macro to play.
    mutating func press(_ key: VimKeyEvent) -> VimCommand? {
        failed = false
        if state.mode.isTyping {
            prepareTyping()
            type(key)
            return nil
        }
        if key.key == .escape {
            let idle = state.parser.isEmpty && state.parser.prompt == nil
            let selects = state.mode.isVisual && !state.parser.awaitsMore
            state.parser.reset()
            if selects {
                endSelection()
                cursor = settled(cursor)
            } else if idle, !isPlaying {
                action = .escapeInNormalMode
            }
            return nil
        }
        switch state.parser.take(key, visual: state.mode.isVisual, recording: state.recording != nil) {
        case .pending: return nil
        case .invalid:
            failed = true
            return nil
        case .command(let command):
            if command.name == "@" { return command }
            run(command)
            return nil
        }
    }

    // MARK: Marks

    func mark(_ offset: Int) -> VimMark {
        let line = text.lineStart(offset)
        return VimMark(line: line, column: offset - line)
    }

    func position(of mark: VimMark) -> Int {
        let line = min(mark.line, text.length)
        return text.snap(min(line + mark.column, text.lineEnd(line)))
    }

    func position(ofMark name: Character) -> Int? {
        switch name {
        case "'", "`": return state.marks["'"].map { position(of: $0) }
        case "<", ">":
            guard let last = state.lastSelection else { return nil }
            let ends = [position(of: last.anchor), position(of: last.cursor)].sorted()
            if last.linewise { return name == "<" ? text.lineStart(ends[0]) : text.lineEnd(ends[1]) }
            return name == "<" ? ends[0] : ends[1]
        default: return state.marks[name].map { position(of: $0) }
        }
    }

    /// Remembers where a jump came from, for `''`.
    mutating func markJump() {
        // The one before is kept as a mark too, so it moves along. Nobody
        // can ask for it: the key ` stands for the mark '.
        state.marks["`"] = state.marks["'"]
        state.marks["'"] = mark(cursor)
    }

    /// A jump that went nowhere, or whose start is gone, leaves the jump
    /// mark as it was. For ``c` `` that is known when the typing is over.
    mutating func finishJump() {
        guard let old = state.marks.removeValue(forKey: "`") else { return }
        if state.marks["'"] ?? mark(cursor) == mark(cursor) { state.marks["'"] = old }
    }

    /// Marks on whole lines that go. A selection's end moves on to `line`,
    /// the one that comes in their place, for `gv`.
    mutating func forgetMarks(from first: Int, through last: Int, line: Int, changing: Bool = false) {
        state.marks = state.marks.filter { $0.value.line < first || $0.value.line > last }
        guard var selection = state.lastSelection else { return }
        let lines = first...last
        if text.nextLine(last) != nil || first == 0 {
            if lines.contains(selection.anchor.line) { selection.anchor.line = line }
            if lines.contains(selection.cursor.line) { selection.cursor.line = line }
        } else if lines.contains(selection.anchor.line) {
            // Nothing comes after them.
            state.lastSelection = nil
            return
        } else if lines.contains(selection.cursor.line) {
            let above = text.previousLine(first) ?? 0
            selection.cursor = VimMark(line: above, column: changing ? 0 : text.lineEnd(above) - above)
        }
        state.lastSelection = selection
    }

    /// How a change moves the marks on the lines it touches.
    enum MarkRule {
        case usual
        /// Whole new lines above the one at the range's start.
        case linesAbove
        /// The rest of the last line joins the first. Vim forgets to take
        /// the deleted part off the column.
        case deletion
    }

    /// Follows every mark over a change. Line -1 stands for the line that
    /// what follows the change ends up in, and columns count from there.
    private func movedMarks(_ range: Range<Int>, _ units: [UInt16], _ rule: MarkRule) -> [(Character, VimMark?)] {
        let change = units.count - range.count
        let firstLine = text.lineStart(range.lowerBound)

        func moved(_ mark: VimMark, keeps: Bool) -> VimMark? {
            let shifted = VimMark(line: mark.line + change, column: mark.column)
            if rule == .linesAbove { return mark.line >= range.lowerBound ? shifted : mark }
            if mark.line <= range.lowerBound { return mark }
            if mark.line > range.upperBound || (mark.line == range.upperBound && units.last == 10) { return shifted }
            if text.lineEnd(mark.line) < range.upperBound { return keeps ? VimMark(line: firstLine, column: mark.column) : nil }
            // The change ends in this mark's line.
            let rest = rule == .deletion ? mark.column : max(mark.line + mark.column - range.upperBound, 0)
            return VimMark(line: -1, column: rest)
        }
        var result: [(Character, VimMark?)] = state.marks.map { ($0.key, moved($0.value, keeps: false)) }
        if let last = state.lastSelection {
            result.append(("<", moved(last.anchor, keeps: true)))
            result.append((">", moved(last.cursor, keeps: true)))
        }
        return result
    }

    // MARK: Changing the text

    /// An undo step begins here, if it didn't yet.
    mutating func touch() {
        if before == nil { before = moment }
    }

    var moment: VimMoment { VimMoment(cursor: mark(cursor), marks: state.marks, selection: state.lastSelection, hadNoLines: state.hasNoLines) }

    /// The one way the engine changes text.
    mutating func replace(_ range: Range<Int>, with units: [UInt16], marks rule: MarkRule = .usual) {
        touch()
        guard !range.isEmpty || !units.isEmpty else { return }
        if !units.isEmpty { state.hasNoLines = false }
        let marks = movedMarks(range, units, rule)
        text.replace(range, with: units)
        for (name, moved) in marks {
            var moved = moved
            if let found = moved, found.line < 0 {
                moved = mark(range.lowerBound + units.count)
                moved?.column += found.column
            }
            switch name {
            case "<": if let moved { state.lastSelection?.anchor = moved }
            case ">": if let moved { state.lastSelection?.cursor = moved }
            default: state.marks[name] = moved
            }
        }
    }

    /// Rewrites a stretch without adding or removing lines: marks stay on
    /// their line and column.
    mutating func rewrite(_ range: Range<Int>, with units: [UInt16]) {
        touch()
        guard !range.isEmpty || !units.isEmpty else { return }
        func index(_ mark: VimMark) -> Int? {
            guard mark.line > range.lowerBound else { return nil }
            return mark.line < range.upperBound ? text.breaks(in: range.lowerBound..<mark.line) : -1
        }
        let change = units.count - range.count
        let marks = state.marks.mapValues(index)
        let ends = state.lastSelection.map { (index($0.anchor), index($0.cursor)) }
        text.replace(range, with: units)
        func place(_ mark: inout VimMark, _ index: Int?) {
            guard let index else { return }
            mark.line = index < 0 ? mark.line + change : text.line(index, after: range.lowerBound).start
        }
        for (name, index) in marks where index != nil {
            if var mark = state.marks[name] {
                place(&mark, index)
                state.marks[name] = mark
            }
        }
        if var last = state.lastSelection, let ends {
            place(&last.anchor, ends.0)
            place(&last.cursor, ends.1)
            state.lastSelection = last
        }
    }

    /// Text from outside or a register, with this note's own line breaks.
    func adapted(_ string: String) -> [UInt16] {
        var units = Array(string.utf16)
        if units.contains(13) {
            units = Array(string.replacingOccurrences(of: "\r\n", with: "\n").utf16)
        }
        let end = text.lineEnd(cursor)
        let sample = end < text.length ? end : text.lineStart(cursor) > 0 ? text.lineEnd(text.lineStart(cursor) - 1) : end
        guard text.unit(sample) == 13, units.contains(10) else { return units }
        return units.flatMap { $0 == 10 ? [13, 10] : [$0] }
    }

    // MARK: Registers

    func register(_ name: Character?) -> VimRegister? {
        var name = name ?? "\""
        if name == "\"" { name = state.unnamed }
        if name == "*" { name = "+" }
        if name == "_" { return VimRegister(text: "") }
        return state.registers[Character(name.lowercased())]
    }

    mutating func write(_ value: VimRegister, to name: Character) {
        let key = name == "*" ? "+" : Character(name.lowercased())
        var value = value
        if key != name, name != "*", var old = state.registers[key] {
            // Uppercase appends; whole lines on either side make it lines.
            if value.linewise, !old.linewise { old.text += "\n" }
            if old.linewise, !value.linewise { value.text += "\n" }
            value = VimRegister(text: old.text + value.text, linewise: old.linewise || value.linewise)
        }
        state.registers[key] = value
        state.unnamed = key
        if key == "+" { clipboard = value }
    }

    /// `:help registers`: big deletes move through 1 to 9, small ones go to
    /// "-. In fact Vim also numbers what goes to a named register, and `""`
    /// is then only the last piece, also after `"Ax`.
    mutating func saveDeleted(_ value: VimRegister, big: Bool, multiline: Bool, to name: Character?) {
        guard name != "_" else { return }
        // `""` is "0 to Vim, as it is for `y`.
        let name = name == "\"" ? "0" : name
        if let name { write(value, to: name) }
        if multiline || big || name != nil {
            for digit in stride(from: 9, to: 1, by: -1) {
                state.registers[Character(String(digit))] = state.registers[Character(String(digit - 1))]
            }
            state.registers["1"] = value
            state.unnamed = "1"
        }
        if name == nil, !multiline {
            state.registers["-"] = value
            state.unnamed = "-"
        }
    }
}
