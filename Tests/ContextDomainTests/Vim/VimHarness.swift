#if !VIM_FUZZ
import ContextDomain
#endif
import Foundation

extension VimKeyEvent {
    var letter: Character? {
        if case .character(let character) = key { return character }
        return nil
    }

    var isArrow: Bool { [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key) }
}

/// Stands in for the text view: it does what `VimEngine`'s documentation asks
/// of an editor, and nothing else. Shared by the tests and `VimFuzz.swift`.
struct VimEditor {
    /// One undo group: what was there, and how far it reaches now.
    private struct Step {
        /// Nil when the engine had no part in it.
        var before: VimMoment?
        var original: NSString
        var old: Range<Int>?
        var new: Range<Int> = 0..<0

        mutating func add(_ range: Range<Int>, count: Int) {
            guard let old else {
                self.old = range
                new = range.lowerBound..<(range.lowerBound + count)
                return
            }
            var oldStart = old.lowerBound, oldEnd = old.upperBound, end = new.upperBound
            oldStart = min(oldStart, range.lowerBound)
            if range.upperBound > end {
                oldEnd += range.upperBound - end
                end = range.upperBound
            }
            self.old = oldStart..<oldEnd
            new = oldStart..<(end + count - range.count)
        }
    }

    var engine: VimEngine
    let text: NSMutableString
    var selection: NSRange
    var visible: NSRange?
    private(set) var effect = VimEffect(action: .handled)
    private(set) var effects: [VimEffect] = []
    /// Set when an effect asked for something no editor could do.
    private(set) var problem: String?
    private var open: Step?
    private var undone: [Step] = []
    private var done: [Step] = []
    var keepsEffects = true
    /// Vim keeps an undo step for a command that changed nothing. An editor
    /// shouldn't; only the comparison with Vim does.
    var keepsEmptySteps = false
    /// A text view that takes no edits, such as a locked one.
    var refusesEdits = false
    /// For tests of an editor that forgets to report something.
    var mayMissReports = false
    private(set) var scrolledLines = false
    /// The last undo or redo was of a step that changed nothing.
    private(set) var undidNothing = false

    init(_ marked: String, mode: VimMode = .normal, indentWidth: Int = 2) {
        let parts = marked.components(separatedBy: "|")
        self.init(text: parts.joined(), cursor: parts[0].utf16.count, mode: mode, indentWidth: indentWidth)
    }

    init(text: String, cursor: Int, mode: VimMode = .normal, indentWidth: Int = 2) {
        self.text = NSMutableString(string: text)
        selection = NSRange(location: cursor, length: 0)
        engine = VimEngine(startingMode: mode, indentWidth: indentWidth)
    }

    /// As the comparison with Vim starts each case: one `x` was done before.
    static func fresh(_ text: String, cursor: Int) -> VimEditor {
        var editor = VimEditor(text: "zz", cursor: 0)
        editor.press("x")
        editor.engine.reset(keepingMarks: false)
        var next = VimEditor(text: text, cursor: cursor)
        next.engine = editor.engine
        next.keepsEffects = false
        next.keepsEmptySteps = true
        return next
    }

    /// The text with `|` where the cursor is.
    var marked: String {
        let copy = NSMutableString(string: text)
        copy.insert("|", at: min(cursor, copy.length))
        return copy as String
    }

    var cursor: Int { engine.mode.isVisual ? effect.cursor : selection.location }
    var undoCount: Int { done.count + (open.map(isChange) == true ? 1 : 0) }

    // MARK: Keys

    @discardableResult
    mutating func press(_ keys: String) -> VimEditor {
        for key in Self.keys(keys) { press(key) }
        return self
    }

    mutating func press(_ key: VimKeyEvent, isComposing: Bool = false) {
        let wasReplacing = engine.mode == .replace
        let changes = engine.pendingKeys.contains(where: \.isLetter) || !["i", "a", "I", "A", "R"].contains(key.letter)
        effect = engine.handle(key, in: text, selection: selection, visible: visible, isComposing: isComposing)
        if keepsEffects { effects.append(effect) }
        if effect.isOutOfStep, !mayMissReports { problem = "out of step" }
        if refusesEdits, effect.edit != nil {
            selection = engine.didRefuseEdit(in: text)
            return
        }
        if let undo = effect.undo, undo.begins {
            if effect.isOutOfStep { closeStep() }
            if open != nil { problem = "a step began inside a step" }
            open = Step(before: undo.before, original: text.copy() as? NSString ?? "")
        }
        if let edit = effect.edit { apply(edit) }
        if case .lines = effect.scroll { scrolledLines = true }
        if keepsEmptySteps, effect.edit == nil, effect.undo?.begins == true, changes {
            open?.add(selection.location..<selection.location, count: 0)
        }
        // `R` can put the same character back.
        if keepsEmptySteps, wasReplacing, effect.edit == nil, key.letter != nil {
            open?.add(selection.location..<selection.location, count: 0)
        }
        if effect.undo?.ends == true { closeStep() }
        if let selection = effect.selection { select(selection) }
        switch effect.action {
        case .passThrough where engine.mode.isTyping && !key.command && !isComposing: type(key)
        case .undo(let count): for _ in 0..<min(count, done.count) { undo() }
        case .redo(let count): for _ in 0..<min(count, undone.count) { redo() }
        default: break
        }
    }

    private mutating func apply(_ edit: VimEdit) {
        guard edit.range.location >= 0, NSMaxRange(edit.range) <= text.length else {
            problem = "edit \(edit.range) outside the text"
            return
        }
        for end in [edit.range.location, NSMaxRange(edit.range)] where Self.splitsCharacter(text, end) {
            problem = "edit \(edit.range) splits a character"
        }
        change(Range(edit.range) ?? 0..<0, edit.replacement)
        if edit.replacement.unicodeScalars.contains("\u{FFFD}") { problem = "half a character" }
        for end in [edit.range.location, edit.range.location + edit.replacement.utf16.count] where Self.splitsCharacter(text, end) {
            problem = "edit \(edit.range) joined a character"
        }
    }

    private mutating func change(_ range: Range<Int>, _ replacement: String) {
        guard range.upperBound <= text.length else {
            problem = "change \(range) outside the text"
            return
        }
        if open == nil { problem = "a change outside any undo step" }
        open?.add(range, count: replacement.utf16.count)
        text.replaceCharacters(in: NSRange(range), with: replacement)
    }

    private mutating func select(_ range: NSRange) {
        guard range.location >= 0, NSMaxRange(range) <= text.length else {
            problem = "selection \(range) outside the text"
            return
        }
        for end in [range.location, NSMaxRange(range)] where Self.splitsCharacter(text, end) {
            problem = "selection \(range) splits a character"
        }
        selection = range
    }

    static func splitsCharacter(_ text: NSString, _ offset: Int) -> Bool {
        guard offset > 0, offset < text.length else { return false }
        if text.character(at: offset) == 10, text.character(at: offset - 1) == 13 { return true }
        // Foundation lets a stray joiner stick to a line break. No editor does.
        if text.character(at: offset - 1) == 10 { return false }
        return text.rangeOfComposedCharacterSequence(at: offset).location != offset
    }

    // MARK: What a text view does by itself

    /// Replaces text without the engine, as typing or an AI edit does.
    mutating func replace(_ range: NSRange, with replacement: String, cursor: Int? = nil) {
        let isOwnStep = open == nil
        if isOwnStep { open = Step(before: nil, original: text.copy() as? NSString ?? "") }
        change(Range(range) ?? 0..<0, replacement)
        if isOwnStep { closeStep() }
        engine.textDidChange(in: range, replacement: replacement, text: text)
        selection = NSRange(location: cursor ?? range.location + replacement.utf16.count, length: 0)
    }

    mutating func click(_ offset: Int, length: Int = 0) {
        selection = engine.didSelect(NSRange(location: offset, length: length), in: text)
    }

    mutating func reset(to mode: VimMode = .normal, keepingMarks: Bool = true) {
        closeStep()
        engine.reset(to: mode, keepingMarks: keepingMarks)
    }

    private mutating func type(_ key: VimKeyEvent) {
        if selection.length > 0 {
            if [.backspace, .deleteForward].contains(key.key) { return replace(selection, with: "") }
            if key.isArrow {
                selection = NSRange(location: key.key == .rightArrow ? NSMaxRange(selection) : selection.location, length: 0)
                return
            }
        }
        let at = selection.location, line = text.lineRange(for: NSRange(location: at, length: 0))
        switch key.key {
        case .character(let character) where !key.control: replace(selection, with: String(character))
        case .enter: replace(selection, with: "\n")
        case .tab: replace(selection, with: "\t")
        case .backspace:
            guard at > 0 else { return }
            replace(Self.character(text, at - 1), with: "")
        case .deleteForward:
            guard at < text.length else { return }
            replace(Self.character(text, at), with: "")
        case .leftArrow where at > line.location:
            selection.location = Self.character(text, at - 1).location
        case .rightArrow where at < text.length && text.character(at: at) != 10:
            selection.location = NSMaxRange(Self.character(text, at))
        default: break
        }
    }

    private static func character(_ text: NSString, _ offset: Int) -> NSRange {
        if text.character(at: offset) == 10, offset > 0, text.character(at: offset - 1) == 13 {
            return NSRange(location: offset - 1, length: 2)
        }
        return text.rangeOfComposedCharacterSequence(at: offset)
    }

    // MARK: Undo

    /// Changed and changed back is no step.
    private func isChange(_ step: Step) -> Bool {
        guard let old = step.old else { return false }
        let before = step.original.substring(with: NSRange(old)) as NSString
        return !before.isEqual(to: text.substring(with: NSRange(step.new)))
    }

    private mutating func closeStep() {
        if let step = open, step.old != nil {
            if isChange(step) || keepsEmptySteps { done.append(step) }
            undone = []
        }
        open = nil
    }

    mutating func undo() {
        closeStep()
        guard var step = done.popLast(), let old = step.old else { return }
        let current = text.copy() as? NSString ?? ""
        let new = step.new
        undidNothing = old.isEmpty && new.isEmpty
        text.replaceCharacters(in: NSRange(new), with: step.original.substring(with: NSRange(old)))
        let edit = VimEdit(range: NSRange(new), replacement: step.original.substring(with: NSRange(old)))
        selection = engine.didUndo(edit, before: step.before, in: text)
        step.original = current
        step.old = new
        step.new = old
        undone.append(step)
    }

    mutating func redo() {
        guard var step = undone.popLast(), let old = step.old else { return }
        let current = text.copy() as? NSString ?? ""
        let new = step.new
        undidNothing = old.isEmpty && new.isEmpty
        let edit = VimEdit(range: NSRange(new), replacement: step.original.substring(with: NSRange(old)))
        text.replaceCharacters(in: edit.range, with: edit.replacement)
        selection = engine.didUndo(edit, before: step.before, isRedo: true, in: text)
        step.original = current
        step.old = new
        step.new = old
        done.append(step)
    }

    // MARK: Key names

    private static let names: [String: VimKeyEvent.Key] = [
        "Esc": .escape, "CR": .enter, "BS": .backspace, "Del": .deleteForward, "Tab": .tab,
        "Left": .leftArrow, "Right": .rightArrow, "Up": .upArrow, "Down": .downArrow, "Home": .home, "End": .end,
    ]

    /// `<Esc>`, `<CR>`, `<C-d>`, `<D-c>` for ⌘C, `<lt>`; the rest is itself.
    static func keys(_ source: String) -> [VimKeyEvent] {
        var keys: [VimKeyEvent] = []
        var rest = source[...]
        while let first = rest.first {
            if first == "<", let close = rest.firstIndex(of: ">") {
                let name = String(rest[rest.index(after: rest.startIndex)..<close])
                var key: VimKeyEvent?
                if name == "lt" { key = VimKeyEvent(character: "<") }
                if let named = names[name] { key = VimKeyEvent(key: named) }
                if name.count == 3, name.hasPrefix("C-"), let last = name.last { key = VimKeyEvent(character: last, control: true) }
                if name.count == 3, name.hasPrefix("D-"), let last = name.last { key = VimKeyEvent(character: last, command: true) }
                if let key {
                    keys.append(key)
                    rest = rest[rest.index(after: close)...]
                    continue
                }
            }
            keys.append(VimKeyEvent(character: first))
            rest = rest.dropFirst()
        }
        return keys
    }
}
