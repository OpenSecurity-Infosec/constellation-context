import Foundation

/// Pure Vim engine: one key in, a ``VimEffect`` out. It never touches
/// a pasteboard, the network, or files. Clipboard access goes through
/// the injected ``VimClipboardIO`` value (or, equivalently, the
/// `clipboardWrite` effect plus `setClipboard(_:)`), so the app backs
/// it with the real pasteboard and tests back it with a fake. The
/// caller applies edits and feeds the text back on the next key.
///
/// Positions are UTF-16 offsets. In normal/visual modes the selection
/// is the cursor grapheme; in insert/replace it is the insertion point.
///
/// Departures from real Vim, each deliberate:
/// - Curly quotes (“…”, ‘…’) are quote families for `i`/`a` objects so
///   smart-quoted prose works; real Vim only pairs identical glyphs.
/// - `il`/`al` (list item) and `ih`/`ah` (heading section) are Markdown
///   extensions with no Vim equivalent.
/// - Search patterns are literal text, not Vim regex; `*`/`#` are
///   whole-word. `%` matches only `()[]{}` (not `<…>`).
/// - `:` passes through for the caller (no ex commands); `=` indent is
///   rejected. Counts multiply Vim-style (`2d3w` = 6).
/// - Macro playback stops at depth 20 / 10,000 steps so a self-calling
///   macro terminates with a rejected effect instead of hanging.
/// - Sentence objects end at `.`/`!`/`?` plus closing punctuation
///   followed by whitespace; abbreviations are not special-cased.
public struct VimEngine: Sendable {
    public private(set) var mode: VimMode

    /// Spaces inserted by `>` (and removed by `<`), per level.
    public var indentWidth: Int

    private enum PendingOperator: Equatable {
        case delete, change, yank
        case indentRight, indentLeft
        case lower, upper, toggleCase
    }

    private enum Awaiting: Equatable {
        case none
        case register
        case find(VimFindKind)
        case textObjectPrefix(PendingOperator?) // after i/a (operator nil in visual)
        case textObjectChar(prefix: Character, pendingOperator: PendingOperator?)
        case replaceChar(count: Int)
        case markSet
        case markJump(linewise: Bool)
        case macroRecord
        case macroPlay
    }

    private var awaiting: Awaiting = .none
    private var pendingG = false
    private var pendingOperator: PendingOperator?
    private var countBefore: Int?
    private var countAfter: Int?
    private var pendingRegister: Character?
    private var visualAnchor: Int?
    private var goalColumn: Int?
    private var lastFind: (kind: VimFindKind, char: Character)?
    private var lastSearch: (pattern: String, direction: VimSearchDirection)?
    private var searchPromptState: VimSearchPrompt?
    private var registers: [Character: VimRegister] = [:]
    private var macroRegisters: [Character: [VimKeyEvent]] = [:]
    private var marks: [Character: Int] = [:]
    private var clipboardRegister = VimRegister(text: "", linewise: false)
    private var lastChangeKeys: [VimKeyEvent] = []
    private var unitKeys: [VimKeyEvent] = []
    private var insertSessionChanged = false
    private var replaceRestoreStack: [(offset: Int, original: String)] = []
    private var recordingRegister: Character?
    private var recordingKeys: [VimKeyEvent] = []
    private var lastPlayedMacro: Character?

    public static let maxMacroDepth = 20
    public static let maxMacroSteps = 10_000

    /// - Parameter startingMode: a freshly opened note starts in
    ///   insert mode; pass `.insert` there. Defaults to normal.
    public init(startingMode: VimMode = .normal, indentWidth: Int = 4) {
        mode = startingMode
        self.indentWidth = max(indentWidth, 1)
    }

    // MARK: - Register and mark access for the caller

    public func register(_ name: Character) -> VimRegister? {
        if name == "+" { return clipboardRegister.text.isEmpty ? nil : clipboardRegister }
        if name == "\"" { return registers["\""] }
        return registers[name]
    }

    public func mark(_ name: Character) -> Int? {
        marks[name]
    }

    /// Sync an external clipboard change into the `"+` register, e.g.
    /// after the system pasteboard changed outside the engine.
    public mutating func setClipboard(_ text: String, linewise: Bool = false) {
        clipboardRegister = VimRegister(text: text, linewise: linewise)
    }

    /// Pull the injected clipboard's current text into the `"+`
    /// register. Returns `true` when the clipboard held text. A `nil`
    /// read leaves the register unchanged.
    @discardableResult
    public mutating func pullClipboard(from clipboard: VimClipboardIO, linewise: Bool = false) -> Bool {
        guard let text = clipboard.read() else { return false }
        setClipboard(text, linewise: linewise)
        return true
    }

    /// Push an effect's clipboard write, if any, into the injected
    /// clipboard. Effects without a write change nothing.
    public func pushClipboard(_ effect: VimEffect, to clipboard: VimClipboardIO) {
        if let text = effect.clipboardWrite {
            clipboard.write(text)
        }
    }

    /// Handle one key with clipboard access supplied as a value:
    /// pulls external clipboard text in first (so `\"+p` sees copies
    /// made outside the engine), runs the key, then pushes any `\"+`
    /// write out. This is the entry point the editor connector uses;
    /// the core `handle` stays pasteboard-free for pure planning.
    public mutating func handle(
        _ key: VimKeyEvent,
        text: String,
        selection: NSRange,
        visibleRange: NSRange? = nil,
        isComposing: Bool = false,
        clipboard: VimClipboardIO
    ) -> VimEffect {
        pullClipboard(from: clipboard)
        let effect = handle(
            key, text: text, selection: selection,
            visibleRange: visibleRange, isComposing: isComposing)
        pushClipboard(effect, to: clipboard)
        return effect
    }

    /// Tell the engine about text the text view inserted for a
    /// pass-through key (insert mode typing). Marks after the
    /// insertion point shift, and the session counts as a change for
    /// dot repeat. The recorded key stream already drives dot repeat;
    /// this keeps marks honest.
    public mutating func noteInsertedText(_ inserted: String, at location: Int) {
        if !inserted.isEmpty {
            insertSessionChanged = true
            shiftMarksAfterEdit(range: NSRange(location: location, length: 0), replacementLength: (inserted as NSString).length)
        }
    }

    /// Reset pending state (e.g. when the note changes underfoot).
    public mutating func reset(startingMode: VimMode? = nil) {
        awaiting = .none
        pendingG = false
        pendingOperator = nil
        countBefore = nil
        countAfter = nil
        pendingRegister = nil
        visualAnchor = nil
        goalColumn = nil
        searchPromptState = nil
        unitKeys = []
        insertSessionChanged = false
        replaceRestoreStack = []
        if let startingMode { mode = startingMode }
    }

    // MARK: - Execution context

    struct ExecContext {
        var text: String
        var selection: NSRange
        var visibleRange: NSRange?
        var edits: [VimEdit] = []
        var clipboardWrite: String?
        var scroll: VimScrollRequest?
        var replaying = false
        var depth = 0
        var steps = 0
        var aborted = false
        var selectionChanged = false
        var touchedInsertSession = false

        var doc: VimDocument { VimDocument(text) }
        var cursor: Int { selection.location }
    }

    private mutating func shiftMarksAfterEdit(range: NSRange, replacementLength: Int) {
        let delta = replacementLength - range.length
        for (name, offset) in marks {
            if offset > range.location {
                marks[name] = max(range.location, offset + delta)
            } else if offset == range.location, range.length > 0 {
                marks[name] = range.location
            }
        }
    }

    private mutating func applyEdit(_ ctx: inout ExecContext, range: NSRange, replacement: String) {
        ctx.edits.append(VimEdit(range: range, replacement: replacement))
        let ns = ctx.text as NSString
        let safeLocation = min(max(range.location, 0), ns.length)
        let safeRange = NSRange(location: safeLocation, length: min(max(range.length, 0), ns.length - safeLocation))
        let updated = ns.replacingCharacters(in: safeRange, with: replacement) as String
        ctx.text = updated
        shiftMarksAfterEdit(range: safeRange, replacementLength: (replacement as NSString).length)
    }

    private func setSelection(_ ctx: inout ExecContext, _ range: NSRange) {
        ctx.selection = range
        ctx.selectionChanged = true
    }

    private func setCursor(_ ctx: inout ExecContext, _ offset: Int) {
        setSelection(&ctx, NSRange(location: offset, length: 0))
    }

    // MARK: - Entry point

    public mutating func handle(
        _ key: VimKeyEvent,
        text: String,
        selection: NSRange,
        visibleRange: NSRange? = nil,
        isComposing: Bool = false
    ) -> VimEffect {
        // Command shortcuts always pass through, in every mode, and
        // while an input method composes, keys belong to it.
        if key.command || isComposing {
            return .passThrough
        }
        // Macro recording stop: a bare `q` in normal mode.
        if recordingRegister != nil, shouldStopRecording(key) {
            finishRecording()
            return VimEffect(disposition: .handled, clipboardWrite: nil)
        }
        if recordingRegister != nil {
            recordingKeys.append(key)
        }
        unitKeys.append(key)

        var ctx = ExecContext(text: text, selection: selection, visibleRange: visibleRange)
        let disposition = processKey(key, ctx: &ctx)

        var undoGroup: VimUndoGroup = .none
        if disposition == .passThrough {
            undoGroup = (mode == .insert || mode == .replace) ? .insertSession : .none
        } else if !ctx.edits.isEmpty || ctx.touchedInsertSession {
            undoGroup = ctx.touchedInsertSession && !ctx.replaying ? .insertSession : .singleCommand
        }
        if ctx.aborted {
            return VimEffect(
                disposition: .rejected,
                edits: ctx.edits,
                selection: ctx.selectionChanged ? ctx.selection : nil,
                clipboardWrite: ctx.clipboardWrite,
                searchPrompt: searchPromptState,
                scroll: ctx.scroll,
                undoGroup: undoGroup
            )
        }
        return VimEffect(
            disposition: disposition,
            edits: ctx.edits,
            selection: ctx.selectionChanged ? ctx.selection : nil,
            clipboardWrite: ctx.clipboardWrite,
            searchPrompt: searchPromptState,
            scroll: ctx.scroll,
            undoGroup: undoGroup
        )
    }

    private func shouldStopRecording(_ key: VimKeyEvent) -> Bool {
        mode == .normal
            && awaiting == .none
            && !pendingG
            && pendingOperator == nil
            && searchPromptState == nil
            && !key.control
            && key.character == "q"
    }

    private mutating func finishRecording() {
        guard let reg = recordingRegister else { return }
        macroRegisters[reg] = recordingKeys
        recordingRegister = nil
        recordingKeys = []
    }

    private mutating func replay(keys: [VimKeyEvent], ctx: inout ExecContext) {
        guard ctx.depth < Self.maxMacroDepth else {
            ctx.aborted = true
            return
        }
        ctx.depth += 1
        let wasReplaying = ctx.replaying
        ctx.replaying = true
        for key in keys {
            if ctx.aborted { break }
            _ = processKey(key, ctx: &ctx)
        }
        ctx.replaying = wasReplaying
        ctx.depth -= 1
    }

    // MARK: - Pending state helpers

    private var anyCount: Bool { countBefore != nil || countAfter != nil }
    private var combinedCount: Int { (countBefore ?? 1) * (countAfter ?? 1) }

    private mutating func clearPending() {
        awaiting = .none
        pendingG = false
        pendingOperator = nil
        countBefore = nil
        countAfter = nil
        pendingRegister = nil
    }

    private mutating func finishUnit(isChange: Bool, ctx: ExecContext) {
        guard !ctx.replaying else { return }
        if isChange, !unitKeys.isEmpty {
            lastChangeKeys = unitKeys
        }
        unitKeys = []
        insertSessionChanged = false
    }

    private mutating func cancelUnit(ctx: ExecContext) {
        finishUnit(isChange: false, ctx: ctx)
    }

    // MARK: - Key dispatch

    private mutating func processKey(_ key: VimKeyEvent, ctx: inout ExecContext) -> VimEffect.Disposition {
        if ctx.aborted { return .rejected }
        ctx.steps += 1
        if ctx.steps > Self.maxMacroSteps {
            ctx.aborted = true
            return .rejected
        }
        if searchPromptState != nil {
            return processSearchPromptKey(key, ctx: &ctx)
        }
        switch awaiting {
        case .register:
            awaiting = .none
            guard let c = key.character, !key.control else {
                cancelUnit(ctx: ctx)
                return .rejected
            }
            if isRegisterName(c) {
                pendingRegister = c
                return .pending
            }
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        case .find(let kind):
            let op = pendingOperator
            awaiting = .none
            guard let c = key.character, !key.control else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            lastFind = (kind, c)
            return executeFindMotion(kind: kind, char: c, count: combinedCount, ctx: &ctx, operatorOnEntry: op)
        case .textObjectPrefix(let op):
            guard let c = key.character, !key.control, c == "i" || c == "a" else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            awaiting = .textObjectChar(prefix: c, pendingOperator: op)
            return .pending
        case .textObjectChar(let prefix, let op):
            awaiting = .none
            guard let c = key.character, !key.control else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            return executeTextObject(prefix: prefix, char: c, op: op, ctx: &ctx)
        case .replaceChar(let count):
            awaiting = .none
            return executeReplaceChar(key, count: count, ctx: &ctx)
        case .markSet:
            awaiting = .none
            guard let c = key.character, !key.control else {
                cancelUnit(ctx: ctx)
                return .rejected
            }
            let cursor = visualCursorOffset(ctx: ctx) ?? ctx.doc.clampNormalCursor(ctx.cursor)
            if c.isLetter {
                marks[c] = ctx.doc.snapToGraphemeStart(cursor)
            }
            let n = combinedCount
            _ = n
            clearPending()
            finishUnit(isChange: false, ctx: ctx)
            return .handled
        case .markJump(let linewise):
            awaiting = .none
            guard let c = key.character, !key.control else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            return executeMarkJump(name: c, linewise: linewise, ctx: &ctx)
        case .macroRecord:
            awaiting = .none
            guard let c = key.character, !key.control, c.isLetter else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            let lower = Character(c.lowercased())
            recordingRegister = lower
            recordingKeys = c.isUppercase ? (macroRegisters[lower] ?? []) : []
            clearPending()
            finishUnit(isChange: false, ctx: ctx)
            return .pending
        case .macroPlay:
            awaiting = .none
            guard let c = key.character, !key.control else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            return executeMacroPlay(name: c, ctx: &ctx)
        case .none:
            break
        }

        if pendingG {
            return processGKey(key, ctx: &ctx)
        }

        switch mode {
        case .insert:
            return processInsertKey(key, ctx: &ctx)
        case .replace:
            return processReplaceKey(key, ctx: &ctx)
        case .visual, .visualLine:
            return processVisualKey(key, ctx: &ctx)
        case .normal:
            return processNormalKey(key, ctx: &ctx)
        }
    }

    private func isRegisterName(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "+" || c == "_" || c == "\"" || c == "*"
    }

    private func visualCursorOffset(ctx: ExecContext) -> Int? {
        guard mode == .visual || mode == .visualLine, let anchor = visualAnchor else { return nil }
        let doc = ctx.doc
        let sel = ctx.selection
        if sel.location == doc.snapToGraphemeStart(anchor) {
            if sel.length == 0 { return sel.location }
            let last = doc.prevBoundary(before: NSMaxRange(sel))
            if mode == .visualLine, doc.grapheme(at: last) == "\n" {
                if last == doc.lineStart(at: last) { return last }
                return doc.prevBoundary(before: last)
            }
            return last
        }
        return sel.location
    }

    // MARK: - Search prompt

    private mutating func processSearchPromptKey(_ key: VimKeyEvent, ctx: inout ExecContext) -> VimEffect.Disposition {
        guard var prompt = searchPromptState else { return .handled }
        if key.isEscapeKey {
            searchPromptState = nil
            clearPending()
            cancelUnit(ctx: ctx)
            return .handled
        }
        if key.key == .enter {
            searchPromptState = nil
            let pattern = prompt.text.isEmpty ? (lastSearch?.pattern ?? "") : prompt.text
            prompt.text = pattern
            ctx.scroll = nil
            if pattern.isEmpty {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            return executeSearch(pattern: pattern, direction: prompt.direction, wholeWord: false, ctx: &ctx)
        }
        if key.key == .backspace {
            if !prompt.text.isEmpty {
                prompt.text.removeLast()
            }
            searchPromptState = prompt
            return .pending
        }
        if let c = key.character, !key.control {
            prompt.text.append(c)
            searchPromptState = prompt
            return .pending
        }
        return .pending
    }

    private mutating func executeSearch(
        pattern: String,
        direction: VimSearchDirection,
        wholeWord: Bool,
        ctx: inout ExecContext
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        let cursor = doc.clampNormalCursor(ctx.cursor)
        lastSearch = (pattern, direction)
        searchWholeWord = wholeWord
        guard let hit = findOccurrence(
            doc: doc, pattern: pattern, direction: direction,
            from: cursor, wholeWord: wholeWord
        ) else {
            // Not found: Vim beeps and stays. An operator is dropped.
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        if let op = pendingOperator {
            // Operator with a search motion: forward exclusive to the
            // match, backward inclusive of the cursor grapheme.
            let range: NSRange
            if direction == .forward {
                range = NSRange(location: cursor, length: max(hit - cursor, 0))
            } else {
                let end = doc.nextBoundary(after: cursor)
                range = NSRange(location: hit, length: max(end - hit, 0))
            }
            let n = combinedCount
            return executeOperator(op, range: range, linewise: false, count: n, ctx: &ctx, fromVisual: false)
        }
        setCursor(&ctx, doc.clampNormalCursor(hit))
        goalColumn = doc.graphemeColumn(of: hit, lineStart: doc.lineStart(at: hit))
        ctx.scroll = .reveal(NSRange(location: hit, length: (pattern as NSString).length))
        clearPending()
        finishUnit(isChange: false, ctx: ctx)
        return .handled
    }

    private var searchWholeWord = false

    private func findOccurrence(
        doc: VimDocument,
        pattern: String,
        direction: VimSearchDirection,
        from cursor: Int,
        wholeWord: Bool
    ) -> Int? {
        guard !pattern.isEmpty, doc.length > 0 else { return nil }
        let ns = doc.ns
        let full = NSRange(location: 0, length: doc.length)
        func isWholeWord(_ range: NSRange) -> Bool {
            guard wholeWord else { return true }
            func isWordChar(_ offset: Int) -> Bool {
                guard offset >= 0, offset < doc.length, let c = doc.classAt(offset) else { return false }
                return c == .word
            }
            let before = range.location > 0 ? isWordChar(doc.prevBoundary(before: range.location)) : false
            let afterOffset = NSMaxRange(range)
            let after = afterOffset < doc.length ? isWordChar(afterOffset) : false
            return !before && !after
        }
        if direction == .forward {
            var start = min(doc.nextBoundary(after: cursor), doc.length)
            while start <= doc.length {
                let searchRange = NSRange(location: start, length: doc.length - start)
                if searchRange.length == 0 { break }
                let found = ns.range(of: pattern, options: [], range: searchRange)
                if found.location == NSNotFound { break }
                if isWholeWord(found) { return found.location }
                start = doc.nextBoundary(after: found.location)
            }
            // Wrap: first matching occurrence in the whole text.
            var wrapStart = 0
            while wrapStart < doc.length {
                let range = NSRange(location: wrapStart, length: doc.length - wrapStart)
                let found = ns.range(of: pattern, options: [], range: range)
                if found.location == NSNotFound { break }
                if isWholeWord(found) { return found.location }
                wrapStart = doc.nextBoundary(after: found.location)
            }
            return nil
        } else {
            var end = cursor
            while end > 0 {
                let found = ns.range(of: pattern, options: [.backwards], range: NSRange(location: 0, length: end))
                if found.location == NSNotFound { break }
                if isWholeWord(found) { return found.location }
                end = found.location
            }
            var start = cursor
            while start < doc.length {
                let found = ns.range(of: pattern, options: [], range: NSRange(location: start, length: doc.length - start))
                if found.location == NSNotFound { break }
                if isWholeWord(found) { return found.location }
                start = doc.nextBoundary(after: found.location)
            }
            _ = full
            return nil
        }
    }

    // MARK: - Insert and replace modes

    private func insertionPoint(doc: VimDocument, cursor: Int) -> Int {
        doc.snapDownToBoundary(min(max(cursor, 0), doc.length))
    }

    private func insertionOffsetInLine(doc: VimDocument, lineStart: Int, lineEnd: Int, column: Int) -> Int {
        var p = lineStart
        var remaining = max(column, 0)
        while remaining > 0, p < lineEnd {
            p = doc.nextBoundary(after: p)
            remaining -= 1
        }
        return p
    }

    private mutating func endInsertSession(ctx: inout ExecContext, fromReplace: Bool) {
        let doc = ctx.doc
        let point = insertionPoint(doc: doc, cursor: ctx.cursor)
        let lineStart = doc.lineStart(at: min(point, doc.length))
        var dest = point
        if point > lineStart {
            dest = doc.prevBoundary(before: point)
        }
        mode = .normal
        replaceRestoreStack = []
        setCursor(&ctx, doc.clampNormalCursor(dest))
        goalColumn = nil
        if !ctx.replaying {
            if insertSessionChanged, !unitKeys.isEmpty {
                lastChangeKeys = unitKeys
            }
            unitKeys = []
            insertSessionChanged = false
        }
        _ = fromReplace
    }

    private mutating func processInsertKey(_ key: VimKeyEvent, ctx: inout ExecContext) -> VimEffect.Disposition {
        if key.control, key.character == "r", !ctx.replaying {
            return .redo
        }
        if key.isEscapeKey {
            endInsertSession(ctx: &ctx, fromReplace: false)
            return .handled
        }
        if !ctx.replaying {
            // The text view inserts/moves; we only remember the keys
            // for dot repeat and trust noteInsertedText for marks.
            switch key.key {
            case .character, .enter, .tab, .backspace, .deleteForward,
                 .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end:
                if case .character = key.key { insertSessionChanged = true }
                return .passThrough
            default:
                return .passThrough
            }
        }
        // Replay: apply the text view's editing ourselves.
        let doc = ctx.doc
        let point = insertionPoint(doc: doc, cursor: ctx.cursor)
        switch key.key {
        case .character(let c):
            let s = String(c)
            applyEdit(&ctx, range: NSRange(location: point, length: 0), replacement: s)
            setCursor(&ctx, point + (s as NSString).length)
            insertSessionChanged = true
            ctx.touchedInsertSession = true
        case .enter:
            applyEdit(&ctx, range: NSRange(location: point, length: 0), replacement: "\n")
            setCursor(&ctx, point + 1)
            insertSessionChanged = true
            ctx.touchedInsertSession = true
        case .tab:
            applyEdit(&ctx, range: NSRange(location: point, length: 0), replacement: "\t")
            setCursor(&ctx, point + 1)
            insertSessionChanged = true
            ctx.touchedInsertSession = true
        case .backspace:
            if point > 0 {
                let prev = doc.prevBoundary(before: point)
                applyEdit(&ctx, range: NSRange(location: prev, length: point - prev), replacement: "")
                setCursor(&ctx, prev)
                insertSessionChanged = true
            }
        case .deleteForward:
            if point < doc.length {
                let next = doc.nextBoundary(after: point)
                applyEdit(&ctx, range: NSRange(location: point, length: next - point), replacement: "")
                setCursor(&ctx, point)
                insertSessionChanged = true
            }
        case .leftArrow:
            if point > 0 { setCursor(&ctx, doc.prevBoundary(before: point)) }
        case .rightArrow:
            if point < doc.length { setCursor(&ctx, doc.nextBoundary(after: point)) }
        case .home:
            setCursor(&ctx, doc.lineStart(at: point))
        case .end:
            setCursor(&ctx, doc.line(at: point).endExcludingNewline)
        case .upArrow, .downArrow:
            let info = doc.lineInfo(at: point)
            let column = doc.graphemeColumn(of: point, lineStart: info.start)
            let targetStart = key.key == .upArrow
                ? doc.previousLineStart(before: point)
                : doc.followingLineStart(after: point)
            if let targetStart {
                let targetInfo = doc.lineInfo(at: targetStart)
                setCursor(&ctx, insertionOffsetInLine(doc: doc, lineStart: targetInfo.start, lineEnd: targetInfo.endExcludingNewline, column: column))
            }
        default:
            break
        }
        return .handled
    }

    private mutating func processReplaceKey(_ key: VimKeyEvent, ctx: inout ExecContext) -> VimEffect.Disposition {
        if key.isEscapeKey {
            endInsertSession(ctx: &ctx, fromReplace: true)
            return .handled
        }
        let doc = ctx.doc
        let point = insertionPoint(doc: doc, cursor: ctx.cursor)
        switch key.key {
        case .character(let c):
            let s = String(c)
            let lineEnd = doc.line(at: point).endExcludingNewline
            if point < lineEnd {
                let next = doc.nextBoundary(after: point)
                let original = doc.substring(NSRange(location: point, length: next - point))
                replaceRestoreStack.append((offset: point, original: original))
                applyEdit(&ctx, range: NSRange(location: point, length: next - point), replacement: s)
                setCursor(&ctx, point + (s as NSString).length)
            } else {
                replaceRestoreStack.append((offset: point, original: ""))
                applyEdit(&ctx, range: NSRange(location: point, length: 0), replacement: s)
                setCursor(&ctx, point + (s as NSString).length)
            }
            insertSessionChanged = true
            ctx.touchedInsertSession = true
            return .handled
        case .enter:
            applyEdit(&ctx, range: NSRange(location: point, length: 0), replacement: "\n")
            setCursor(&ctx, point + 1)
            insertSessionChanged = true
            ctx.touchedInsertSession = true
            return .handled
        case .backspace:
            guard let last = replaceRestoreStack.popLast() else { return .rejected }
            let currentLength = max(point - last.offset, 0)
            // The replaced grapheme sits at last.offset; its current
            // length is whatever is there now from that offset to the
            // insertion point recorded at the time (point is after it).
            let rangeLength = currentLength > 0 ? currentLength : 0
            if last.original.isEmpty {
                applyEdit(&ctx, range: NSRange(location: last.offset, length: rangeLength), replacement: "")
            } else {
                applyEdit(&ctx, range: NSRange(location: last.offset, length: rangeLength), replacement: last.original)
            }
            setCursor(&ctx, last.offset)
            return .handled
        case .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end:
            if ctx.replaying {
                return processInsertKey(key, ctx: &ctx)
            }
            return .passThrough
        default:
            return ctx.replaying ? .handled : .passThrough
        }
    }

    // MARK: - Registers

    private enum RegisterWriteKind {
        case yank, deleteBig, deleteSmall, changeBig, changeSmall
    }

    private mutating func writeRegister(
        text: String,
        linewise: Bool,
        kind: RegisterWriteKind,
        target: Character?,
        ctx: inout ExecContext
    ) {
        if target == "_" { return }
        let reg = VimRegister(text: text, linewise: linewise)
        func set(_ name: Character) { registers[name] = reg }
        func appendTo(_ name: Character) {
            if let old = registers[name] {
                var joined: String
                if old.linewise || linewise {
                    joined = old.text
                    if !joined.isEmpty, !joined.hasSuffix("\n") { joined += "\n" }
                    joined += text
                    if linewise, !joined.hasSuffix("\n") { joined += "\n" }
                    registers[name] = VimRegister(text: joined, linewise: true)
                } else {
                    registers[name] = VimRegister(text: old.text + text, linewise: false)
                }
            } else {
                registers[name] = reg
            }
        }
        switch target {
        case "+":
            clipboardRegister = reg
            registers["\""] = reg
            ctx.clipboardWrite = text
            if kind == .yank { set("0") }
        case "*":
            clipboardRegister = reg
            registers["\""] = reg
            ctx.clipboardWrite = text
            if kind == .yank { set("0") }
        case "_":
            return
        case "\"":
            set("\"")
            if kind == .yank { set("0") }
            if kind == .deleteBig || kind == .changeBig { rotateNumbered(reg) }
        case "0" where kind == .yank:
            set("0")
            set("\"")
        case let c? where c.isLetter && c.isUppercase:
            appendTo(Character(c.lowercased()))
            set("\"")
        case let c? where c.isLetter:
            set(c)
            set("\"")
            if kind == .yank { set("0") }
            if kind == .deleteBig || kind == .changeBig { rotateNumbered(reg) }
        case let c? where c.isNumber:
            set(c)
            set("\"")
        case nil:
            set("\"")
            switch kind {
            case .yank:
                set("0")
            case .deleteBig, .changeBig:
                rotateNumbered(reg)
            case .deleteSmall, .changeSmall:
                break
            }
        default:
            set("\"")
        }
    }

    private mutating func rotateNumbered(_ reg: VimRegister) {
        for n in stride(from: 8, through: 1, by: -1) {
            let from = Character(String(n))
            let to = Character(String(n + 1))
            if let value = registers[from] {
                registers[to] = value
            } else {
                registers.removeValue(forKey: to)
            }
        }
        registers["1"] = reg
    }

    private func resolveRegisterForPaste() -> VimRegister? {
        switch pendingRegister {
        case nil, "\"":
            return registers["\""]
        case "+":
            return clipboardRegister.text.isEmpty ? nil : clipboardRegister
        case "*":
            return clipboardRegister.text.isEmpty ? nil : clipboardRegister
        case "_":
            return nil
        case let c? where c.isLetter && c.isUppercase:
            return registers[Character(c.lowercased())]
        case let c?:
            return registers[c]
        }
    }

    // MARK: - Operator ranges

    private struct OperatorRange {
        var range: NSRange
        var linewise: Bool
    }

    private func lineRangeCovering(doc: VimDocument, from a: Int, to b: Int) -> NSRange {
        let start = doc.lineStart(at: min(a, b))
        let endLine = doc.lineInfo(at: max(a, b))
        return NSRange(location: start, length: endLine.endIncludingNewline - start)
    }

    private func operatorRange(
        for result: VimMotionResult,
        cursor: Int,
        doc: VimDocument,
        op: PendingOperator,
        effectiveCount: Int
    ) -> OperatorRange? {
        let target = result.target
        switch result.kind {
        case .wordForward:
            if op == .change {
                // cw acts like ce (through count words, inclusive).
                if effectiveCount <= 1, let cls = doc.classAt(cursor), cls != .blank, cls != .newline {
                    let next = doc.nextBoundary(after: cursor)
                    if next >= doc.length || doc.classAt(next) != cls {
                        let end = doc.nextBoundary(after: cursor)
                        return OperatorRange(range: NSRange(location: cursor, length: max(end - cursor, 0)), linewise: false)
                    }
                }
                let endTarget = VimMotion.wordEnd(doc: doc, from: cursor, big: false, count: max(effectiveCount, 1))
                let end = doc.nextBoundary(after: endTarget)
                return OperatorRange(range: NSRange(location: cursor, length: max(end - cursor, 0)), linewise: false)
            }
            if target == cursor { return nil }
            let targetLineStart = doc.lineStart(at: min(target, doc.length))
            if doc.lineStart(at: cursor) != targetLineStart, effectiveCount <= 1 {
                // dw on the last word of a line does not join lines.
                let lineEnd = doc.line(at: cursor).endExcludingNewline
                return OperatorRange(range: NSRange(location: cursor, length: max(lineEnd - cursor, 0)), linewise: false)
            }
            return OperatorRange(range: NSRange(location: cursor, length: max(target - cursor, 0)), linewise: false)
        case .inclusive:
            let lo = min(cursor, target)
            let hi = doc.nextBoundary(after: max(cursor, target))
            let end = min(hi, doc.length)
            return OperatorRange(range: NSRange(location: lo, length: max(end - lo, 0)), linewise: false)
        case .exclusive:
            if target > cursor {
                var end = target
                // Exclusive motion ending at column 0 becomes
                // inclusive (Vim's exclusive-linewise rule).
                if target == doc.lineStart(at: target), target < doc.length {
                    end = doc.nextBoundary(after: target)
                }
                return OperatorRange(range: NSRange(location: cursor, length: max(end - cursor, 0)), linewise: false)
            }
            return OperatorRange(range: NSRange(location: target, length: max(cursor - target, 0)), linewise: false)
        case .linewise:
            return OperatorRange(range: lineRangeCovering(doc: doc, from: cursor, to: target), linewise: true)
        case .linewiseExclusive:
            if target > cursor {
                // Lines from the cursor line up to (not including) the
                // target line.
                let start = doc.lineStart(at: cursor)
                let end = doc.lineStart(at: target)
                guard end > start else { return nil }
                return OperatorRange(range: NSRange(location: start, length: end - start), linewise: true)
            }
            let start = doc.lineStart(at: target)
            let end = doc.lineStart(at: cursor)
            guard end > start else { return nil }
            return OperatorRange(range: NSRange(location: start, length: end - start), linewise: true)
        }
    }

    private func transformedCase(_ text: String, op: PendingOperator, doc: VimDocument) -> String {
        switch op {
        case .lower:
            return text.lowercased()
        case .upper:
            return text.uppercased()
        case .toggleCase:
            var result = ""
            var p = 0
            let d = VimDocument(text)
            while p < d.length {
                guard let g = d.grapheme(at: p) else { break }
                if g == g.lowercased(), g.uppercased() != g {
                    result += g.uppercased()
                } else {
                    result += g.lowercased()
                }
                p = d.nextBoundary(after: p)
            }
            _ = doc
            return result
        default:
            return text
        }
    }

    private mutating func executeOperator(
        _ op: PendingOperator,
        range: NSRange,
        linewise: Bool,
        count: Int,
        ctx: inout ExecContext,
        fromVisual: Bool
    ) -> VimEffect.Disposition {
        let registerTarget = pendingRegister
        clearPending()
        let doc = ctx.doc
        let cursorBefore = doc.snapToGraphemeStart(ctx.cursor)
        let text = doc.substring(range)
        let isBigDelete = linewise || text.contains("\n")

        func finishChange(_ isChange: Bool) {
            if fromVisual {
                mode = .normal
                visualAnchor = nil
            }
            finishUnit(isChange: isChange, ctx: ctx)
        }

        switch op {
        case .yank:
            var regText = text
            if linewise, !regText.hasSuffix("\n") { regText += "\n" }
            writeRegister(text: regText, linewise: linewise, kind: .yank, target: registerTarget, ctx: &ctx)
            let dest: Int
            if fromVisual || range.location < cursorBefore {
                dest = doc.clampNormalCursor(range.location)
            } else {
                dest = doc.clampNormalCursor(cursorBefore)
            }
            setCursor(&ctx, dest)
            goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
            finishChange(false)
            return .handled

        case .delete, .change:
            var regText = text
            if linewise, !regText.hasSuffix("\n") { regText += "\n" }
            let kind: RegisterWriteKind = op == .delete
                ? (isBigDelete ? .deleteBig : .deleteSmall)
                : (isBigDelete ? .changeBig : .changeSmall)
            writeRegister(text: regText, linewise: linewise, kind: kind, target: registerTarget, ctx: &ctx)
            if op == .delete {
                if range.length == 0 {
                    finishChange(false)
                    return .rejected
                }
                let deleteReplacement = (linewise && range.location == 0
                    && NSMaxRange(range) >= doc.length && doc.lastIsNewline) ? "\n" : ""
                applyEdit(&ctx, range: range, replacement: deleteReplacement)
                let newDoc = ctx.doc
                var dest = newDoc.clampNormalCursor(range.location)
                if dest >= newDoc.length, newDoc.length > 0 {
                    dest = newDoc.firstNonBlankOfLine(
                        at: newDoc.prevBoundary(before: newDoc.length))
                }
                setCursor(&ctx, dest)
                goalColumn = nil
                finishChange(true)
                return .handled
            }
            // change
            let replacement: String
            if linewise {
                if NSMaxRange(range) >= doc.length, !doc.lastIsNewline {
                    replacement = ""
                } else {
                    replacement = "\n"
                }
            } else {
                replacement = ""
            }
            applyEdit(&ctx, range: range, replacement: replacement)
            mode = .insert
            visualAnchor = nil
            insertSessionChanged = true
            ctx.touchedInsertSession = true
            if ctx.replaying { ctx.touchedInsertSession = true }
            setCursor(&ctx, range.location)
            goalColumn = nil
            // Unit completes when the insert session ends (Esc).
            if ctx.replaying {
                // unitKeys are not recorded during replay.
            }
            return .handled

        case .indentRight, .indentLeft:
            return executeIndent(op, range: range, linewise: linewise, count: count, ctx: &ctx, cursorBefore: cursorBefore, fromVisual: fromVisual)

        case .lower, .upper, .toggleCase:
            let newText = transformedCase(text, op: op, doc: doc)
            if newText != text {
                applyEdit(&ctx, range: range, replacement: newText)
            }
            let dest: Int
            if fromVisual || range.location < cursorBefore {
                dest = ctx.doc.clampNormalCursor(range.location)
            } else {
                dest = ctx.doc.clampNormalCursor(cursorBefore)
            }
            setCursor(&ctx, dest)
            goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
            finishChange(true)
            return .handled
        }
    }

    private mutating func executeIndent(
        _ op: PendingOperator,
        range: NSRange,
        linewise: Bool,
        count: Int,
        ctx: inout ExecContext,
        cursorBefore: Int,
        fromVisual: Bool
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        // Lines touched: from the first line to the line holding the
        // last affected grapheme. A range ending at column 0 does not
        // touch that line (exclusive-linewise).
        let firstLineStart = doc.lineStart(at: range.location)
        var lastOffset = max(NSMaxRange(range) - 1, range.location)
        if NSMaxRange(range) > range.location, NSMaxRange(range) == doc.lineStart(at: NSMaxRange(range)) {
            lastOffset = doc.prevBoundary(before: NSMaxRange(range))
            _ = linewise
        }
        let lastLineStart = doc.lineStart(at: min(lastOffset, doc.length))
        _ = cursorBefore

        var lineStarts: [Int] = []
        var p = firstLineStart
        while p <= lastLineStart {
            lineStarts.append(p)
            guard let next = doc.followingLineStart(after: p) else { break }
            p = next
        }

        let indentString = String(repeating: " ", count: indentWidth * max(count, 1))
        var madeEdit = false
        // Apply bottom-up so earlier line offsets stay valid.
        for start in lineStarts.reversed() {
            let info = doc.lineInfo(at: start)
            if info.isEmpty { continue }
            if op == .indentRight {
                applyEdit(&ctx, range: NSRange(location: start, length: 0), replacement: indentString)
                madeEdit = true
            } else {
                var removeLength = 0
                var width = 0
                let target = indentWidth * max(count, 1)
                var q = start
                while q < info.endExcludingNewline, width < target {
                    guard let g = doc.grapheme(at: q) else { break }
                    if g == " " {
                        width += 1
                        removeLength += 1
                        q = doc.nextBoundary(after: q)
                    } else if g == "\t" {
                        width += indentWidth
                        removeLength += 1
                        q = doc.nextBoundary(after: q)
                    } else { break }
                }
                if removeLength > 0 {
                    applyEdit(&ctx, range: NSRange(location: start, length: removeLength), replacement: "")
                    madeEdit = true
                }
            }
        }
        if fromVisual {
            mode = .normal
            visualAnchor = nil
        }
        if madeEdit {
            let newDoc = ctx.doc
            let dest = newDoc.firstNonBlankOfLine(at: min(firstLineStart, newDoc.length))
            setCursor(&ctx, newDoc.clampNormalCursor(dest))
            goalColumn = nil
        }
        finishUnit(isChange: madeEdit, ctx: ctx)
        return madeEdit ? .handled : .rejected
    }

    private func combinedCountIfAny(_ ctx: ExecContext) -> Int {
        _ = ctx
        return combinedCount
    }

    // MARK: - Motions as movement or operator input

    /// Runs a resolved motion. Returns nil when `char` is not a motion.
    private mutating func handleMotionChar(
        _ char: Character,
        ctx: inout ExecContext,
        inVisual: Bool
    ) -> VimEffect.Disposition? {
        let doc = ctx.doc
        let cursor = inVisual ? (visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)) : doc.clampNormalCursor(ctx.cursor)
        let count = combinedCount
        let hasOperator = pendingOperator != nil || inVisual

        // Screen motions need the visible range / line arithmetic.
        if char == "H" || char == "M" || char == "L" {
            return handleScreenMotion(char, ctx: &ctx, inVisual: inVisual)
        }

        var result: VimMotionResult?
        switch char {
        case "g":
            return nil // handled by pendingG
        case "G":
            result = VimMotion.motion("G", doc: doc, cursor: cursor, count: anyCount ? count : 0, goalColumn: goalColumn)
        case "{":
            var t = cursor
            var moved = false
            for _ in 0..<max(count, 1) {
                let nt = VimMotion.prevParagraphLine(doc: doc, from: t)
                if nt == t { break }
                moved = true
                t = nt
            }
            result = VimMotionResult(target: t, kind: .linewiseExclusive, moved: moved)
        case "}":
            var t = cursor
            var moved = false
            for _ in 0..<max(count, 1) {
                let nt = VimMotion.nextParagraphLine(doc: doc, from: t)
                if nt == t { break }
                moved = true
                t = nt
            }
            result = VimMotionResult(target: t, kind: .linewiseExclusive, moved: moved)
        case "%":
            var t = cursor
            var moved = false
            for _ in 0..<max(count, 1) {
                guard let nt = VimMotion.matchBracket(doc: doc, from: t) else { break }
                if nt != t { moved = true }
                t = nt
            }
            result = VimMotionResult(target: t, kind: .inclusive, moved: moved)
        case "f":
            awaiting = .find(.forwardChar)
            return .pending
        case "F":
            awaiting = .find(.backwardChar)
            return .pending
        case "t":
            awaiting = .find(.forwardTill)
            return .pending
        case "T":
            awaiting = .find(.backwardTill)
            return .pending
        case ";":
            guard let last = lastFind else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            return executeFindMotion(kind: last.kind, char: last.char, count: count, ctx: &ctx, operatorOnEntry: pendingOperator)
        case ",":
            guard let last = lastFind else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            let opposite: VimFindKind
            switch last.kind {
            case .forwardChar: opposite = .backwardChar
            case .backwardChar: opposite = .forwardChar
            case .forwardTill: opposite = .backwardTill
            case .backwardTill: opposite = .forwardTill
            }
            return executeFindMotion(kind: opposite, char: last.char, count: count, ctx: &ctx, operatorOnEntry: pendingOperator)
        default:
            result = VimMotion.motion(char, doc: doc, cursor: cursor, count: count, goalColumn: goalColumn)
        }
        guard let motion = result else { return nil }
        return applyMotion(motion, ctx: &ctx, inVisual: inVisual, cursor: cursor, hasOperator: hasOperator, count: count)
    }

    private mutating func applyMotion(
        _ motion: VimMotionResult,
        ctx: inout ExecContext,
        inVisual: Bool,
        cursor: Int,
        hasOperator: Bool,
        count: Int
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        if inVisual && pendingOperator == nil {
            // Extend the selection; operator-pending visual motions
            // fall through to the operator path below via visual range.
            let dest = doc.clampNormalCursor(motion.target)
            updateVisualSelection(ctx: &ctx, cursor: dest)
            if motion.kind != .linewise && motion.kind != .linewiseExclusive {
                goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
            }
            clearPending()
            return motion.moved || dest != cursor ? .handled : .handled
        }
        if let op = pendingOperator {
            guard motion.moved, let opRange = operatorRange(for: motion, cursor: cursor, doc: doc, op: op, effectiveCount: max(count, 1)) else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            let n = count
            let regOp = op
            if inVisual {
                return executeVisualOperator(regOp, ctx: &ctx, count: n)
            }
            return executeOperator(regOp, range: opRange.range, linewise: opRange.linewise, count: n, ctx: &ctx, fromVisual: false)
        }
        // Plain movement.
        let dest = doc.clampNormalCursor(motion.target)
        setCursor(&ctx, dest)
        if motion.kind != .linewise && motion.kind != .linewiseExclusive {
            goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
        }
        clearPending()
        finishUnit(isChange: false, ctx: ctx)
        return .handled
    }

    private mutating func executeFindMotion(
        kind: VimFindKind,
        char: Character,
        count: Int,
        ctx: inout ExecContext,
        operatorOnEntry: PendingOperator?
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        let inVisual = mode == .visual || mode == .visualLine
        let cursor = inVisual ? (visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)) : doc.clampNormalCursor(ctx.cursor)
        guard let motion = VimMotion.findChar(doc: doc, from: cursor, char: char, kind: kind, count: max(count, 1)) else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        if inVisual, pendingOperator == nil {
            let dest = doc.clampNormalCursor(motion.target)
            updateVisualSelection(ctx: &ctx, cursor: dest)
            goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
            let kept = pendingRegister
            clearPending()
            pendingRegister = kept
            return .handled
        }
        // pendingOperator is preserved across the find await.
        if operatorOnEntry != nil, pendingOperator == nil {
            pendingOperator = operatorOnEntry
        }
        let hasOp = pendingOperator != nil
        return applyMotion(motion, ctx: &ctx, inVisual: inVisual, cursor: cursor, hasOperator: hasOp, count: count)
    }

    private mutating func updateVisualSelection(ctx: inout ExecContext, cursor: Int) {
        let doc = ctx.doc
        guard let anchor = visualAnchor else {
            visualAnchor = cursor
            setCursor(&ctx, cursor)
            return
        }
        setSelection(&ctx, visualSelectionRange(doc: doc, anchor: anchor, cursor: cursor))
    }

    private func visualSelectionRange(doc: VimDocument, anchor: Int, cursor: Int) -> NSRange {
        if mode == .visualLine {
            return lineRangeCovering(doc: doc, from: anchor, to: cursor)
        }
        let lo = min(anchor, cursor)
        let hi = doc.nextBoundary(after: cursor)
        let end = min(max(hi, lo), doc.length)
        return NSRange(location: lo, length: max(end - lo, 0))
    }

    private mutating func handleScreenMotion(
        _ char: Character,
        ctx: inout ExecContext,
        inVisual: Bool
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        let visible = ctx.visibleRange ?? NSRange(location: 0, length: doc.length)
        let firstLineStart = doc.lineStart(at: min(visible.location, doc.length))
        let lastOffset = doc.length == 0 ? 0 : min(NSMaxRange(visible) - 1, doc.length - 1)
        let lastLineStart = doc.lineStart(at: max(lastOffset, firstLineStart))
        let count = combinedCount
        var targetLineStart = firstLineStart
        switch char {
        case "H":
            targetLineStart = firstLineStart
            if anyCount {
                for _ in 1..<max(count, 1) {
                    guard let next = doc.followingLineStart(after: targetLineStart) else { break }
                    targetLineStart = next
                }
            }
        case "M":
            var lines: [Int] = []
            var p = firstLineStart
            while p <= lastLineStart {
                lines.append(p)
                guard let next = doc.followingLineStart(after: p) else { break }
                p = next
            }
            targetLineStart = lines.isEmpty ? firstLineStart : lines[lines.count / 2]
        case "L":
            targetLineStart = lastLineStart
            if anyCount {
                for _ in 1..<max(count, 1) {
                    guard let prev = doc.previousLineStart(before: targetLineStart) else { break }
                    targetLineStart = prev
                }
            }
        default:
            break
        }
        let dest = doc.firstNonBlankOfLine(at: targetLineStart)
        ctx.scroll = .reveal(NSRange(location: targetLineStart, length: 0))
        if inVisual, pendingOperator == nil {
            updateVisualSelection(ctx: &ctx, cursor: doc.clampNormalCursor(dest))
            clearPending()
            return .handled
        }
        if let op = pendingOperator {
            // Screen motions as operator input act linewise.
            let cursor = doc.clampNormalCursor(ctx.cursor)
            let motion = VimMotionResult(target: dest, kind: .linewise, moved: true)
            let n = count
            if inVisual {
                return executeVisualOperator(op, ctx: &ctx, count: n)
            }
            if let r = operatorRange(for: motion, cursor: cursor, doc: doc, op: op, effectiveCount: n) {
                return executeOperator(op, range: r.range, linewise: true, count: n, ctx: &ctx, fromVisual: false)
            }
            cancelUnit(ctx: ctx)
            return .rejected
        }
        setCursor(&ctx, doc.clampNormalCursor(dest))
        goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
        clearPending()
        finishUnit(isChange: false, ctx: ctx)
        return .handled
    }

    // MARK: - g prefix

    private mutating func processGKey(_ key: VimKeyEvent, ctx: inout ExecContext) -> VimEffect.Disposition {
        pendingG = false
        guard let c = key.character, !key.control else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        let inVisual = mode == .visual || mode == .visualLine
        switch c {
        case "g":
            let doc = ctx.doc
            let cursor = inVisual ? (visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)) : doc.clampNormalCursor(ctx.cursor)
            let target = VimMotion.ggTarget(doc: doc, count: anyCount ? combinedCount : nil)
            let motion = VimMotionResult(target: target, kind: .linewise, moved: true)
            return applyMotion(motion, ctx: &ctx, inVisual: inVisual, cursor: cursor, hasOperator: pendingOperator != nil || inVisual, count: combinedCount)
        case "e":
            let doc = ctx.doc
            let cursor = inVisual ? (visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)) : doc.clampNormalCursor(ctx.cursor)
            let t = VimMotion.prevWordEnd(doc: doc, from: cursor, big: false, count: max(combinedCount, 1))
            return applyMotion(VimMotionResult(target: t, kind: .inclusive, moved: t != cursor), ctx: &ctx, inVisual: inVisual, cursor: cursor, hasOperator: pendingOperator != nil || inVisual, count: combinedCount)
        case "E":
            let doc = ctx.doc
            let cursor = inVisual ? (visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)) : doc.clampNormalCursor(ctx.cursor)
            let t = VimMotion.prevWordEnd(doc: doc, from: cursor, big: true, count: max(combinedCount, 1))
            return applyMotion(VimMotionResult(target: t, kind: .inclusive, moved: t != cursor), ctx: &ctx, inVisual: inVisual, cursor: cursor, hasOperator: pendingOperator != nil || inVisual, count: combinedCount)
        case "u":
            return setCaseOperator(.lower, doubledKey: "u", ctx: &ctx)
        case "U":
            return setCaseOperator(.upper, doubledKey: "U", ctx: &ctx)
        case "~":
            return setCaseOperator(.toggleCase, doubledKey: "~", ctx: &ctx)
        default:
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
    }

    private mutating func setCaseOperator(_ op: PendingOperator, doubledKey: Character, ctx: inout ExecContext) -> VimEffect.Disposition {
        let inVisual = mode == .visual || mode == .visualLine
        if inVisual, pendingOperator == nil {
            // Visual gu/gU/g~ act on the selection now.
            return executeVisualOperator(op, ctx: &ctx, count: combinedCount)
        }
        _ = doubledKey
        if let existing = pendingOperator, existing == op {
            // Doubled case operator (guu): handled in motion path when
            // the second key arrives; here pendingOperator is a
            // different operator so this is a fresh case operator.
        }
        pendingOperator = op
        return .pending
    }

    // MARK: - Text objects

    private mutating func executeTextObject(
        prefix: Character,
        char: Character,
        op: PendingOperator?,
        ctx: inout ExecContext
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        let inVisual = mode == .visual || mode == .visualLine
        let cursor = inVisual ? (visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)) : doc.clampNormalCursor(ctx.cursor)
        guard let object = VimTextObject.object(prefix: prefix, char: char, doc: doc, cursor: cursor, count: max(combinedCount, 1)) else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        let n = combinedCount
        if let op = op ?? pendingOperator {
            if inVisual {
                return executeOperatorOnObject(op, object: object, count: n, ctx: &ctx, fromVisual: true)
            }
            return executeOperatorOnObject(op, object: object, count: n, ctx: &ctx, fromVisual: false)
        }
        if inVisual {
            // Extend/contract the selection to the object.
            visualAnchor = object.range.location
            mode = object.linewise ? .visualLine : .visual
            let dest = object.range.length == 0
                ? object.range.location
                : doc.prevBoundary(before: NSMaxRange(object.range))
            setSelection(&ctx, object.range)
            goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
            clearPending()
            return .handled
        }
        clearPending()
        cancelUnit(ctx: ctx)
        return .rejected
    }

    private mutating func executeOperatorOnObject(
        _ op: PendingOperator,
        object: VimTextObjectRange,
        count: Int,
        ctx: inout ExecContext,
        fromVisual: Bool
    ) -> VimEffect.Disposition {
        return executeOperator(op, range: object.range, linewise: object.linewise, count: count, ctx: &ctx, fromVisual: fromVisual)
    }

    private mutating func executeVisualOperator(
        _ op: PendingOperator,
        ctx: inout ExecContext,
        count: Int
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        guard let anchor = visualAnchor else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        let cursor = visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)
        let range = visualSelectionRange(doc: doc, anchor: anchor, cursor: cursor)
        let linewise = mode == .visualLine
        let reg = pendingRegister
        _ = reg
        return executeOperator(op, range: range, linewise: linewise, count: count, ctx: &ctx, fromVisual: true)
    }

    // MARK: - Normal mode

    private mutating func processNormalKey(_ key: VimKeyEvent, ctx: inout ExecContext) -> VimEffect.Disposition {
        let doc = ctx.doc
        let cursor = doc.clampNormalCursor(ctx.cursor)

        if key.isEscapeKey {
            if awaiting != .none || pendingG || pendingOperator != nil || anyCount || pendingRegister != nil {
                clearPending()
                cancelUnit(ctx: ctx)
                return .handled
            }
            unitKeys = []
            return .escapeInNormalMode
        }

        if key.control {
            return processNormalControlKey(key, ctx: &ctx, cursor: cursor)
        }

        guard let c = key.character else {
            // Arrows/Home/End/Enter in normal mode pass through so the
            // text view can move the cursor; engine state resyncs from
            // the next selection.
            switch key.key {
            case .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown:
                clearPending()
                cancelUnit(ctx: ctx)
                return .passThrough
            default:
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
        }

        // Counts.
        if c.isNumber {
            if c == "0", !anyCount, awaiting == .none {
                // The `0` motion.
                if let d = handleMotionChar("0", ctx: &ctx, inVisual: false) { return d }
            }
            let digit = Int(String(c)) ?? 0
            if pendingOperator != nil {
                countAfter = (countAfter ?? 0) * 10 + digit
            } else {
                countBefore = (countBefore ?? 0) * 10 + digit
            }
            return .pending
        }

        // Doubled operators (dd, cc, yy, >>, <<, guu, gUU, g~~).
        if let op = pendingOperator, isDoubledKey(c, for: op) {
            let n = combinedCount
            let lineInfo = doc.lineInfo(at: cursor)
            var end = lineInfo.endIncludingNewline
            var linesLeft = max(n, 1) - 1
            while linesLeft > 0, let next = doc.followingLineStart(after: end - 1) {
                end = doc.lineInfo(at: next).endIncludingNewline
                linesLeft -= 1
                if linesLeft == 0 { break }
                _ = next
            }
            let range = NSRange(location: lineInfo.start, length: end - lineInfo.start)
            return executeOperator(op, range: range, linewise: true, count: n, ctx: &ctx, fromVisual: false)
        }

        // Text object prefix after an operator (diw, da", ...).
        if pendingOperator != nil, c == "i" || c == "a" {
            awaiting = .textObjectChar(prefix: c, pendingOperator: pendingOperator)
            return .pending
        }

        switch c {
        case "\"":
            awaiting = .register
            return .pending
        case "m":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            awaiting = .markSet
            return .pending
        case "'", "`":
            if pendingOperator != nil {
                // Operator to a mark: treated like a motion to the
                // mark's line (') or position (`). Supported simply:
                // jump first, then the operator is dropped. Real Vim
                // applies the operator to the range; we do the range
                // here via a synthetic linewise/char motion.
                awaiting = .markJump(linewise: c == "'")
                return .pending
            }
            awaiting = .markJump(linewise: c == "'")
            return .pending
        case "q":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            awaiting = .macroRecord
            return .pending
        case "@":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            awaiting = .macroPlay
            return .pending
        case ".":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeDot(ctx: &ctx)
        case "u":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            clearPending()
            finishUnit(isChange: false, ctx: ctx)
            return .undo
        case "g":
            pendingG = true
            return .pending
        case "d", "c", "y", ">", "<":
            return setSimpleOperator(c, ctx: &ctx)
        case "~":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeTildeMotionless(ctx: &ctx, cursor: cursor)
        case "v":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            enterVisual(ctx: &ctx, linewise: false, cursor: cursor)
            return .handled
        case "V":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            enterVisual(ctx: &ctx, linewise: true, cursor: cursor)
            return .handled
        case "x":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeDeleteChars(ctx: &ctx, cursor: cursor, forward: true)
        case "X":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeDeleteChars(ctx: &ctx, cursor: cursor, forward: false)
        case "s":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeSubstituteChar(ctx: &ctx, cursor: cursor)
        case "S":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeSubstituteLine(ctx: &ctx, cursor: cursor)
        case "C":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeToEndOfLine(.change, ctx: &ctx, cursor: cursor)
        case "D":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeToEndOfLine(.delete, ctx: &ctx, cursor: cursor)
        case "Y":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeToEndOfLine(.yank, ctx: &ctx, cursor: cursor)
        case "J":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeJoin(ctx: &ctx, cursor: cursor)
        case "p":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executePaste(after: true, ctx: &ctx, cursor: cursor)
        case "P":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executePaste(after: false, ctx: &ctx, cursor: cursor)
        case "r":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            awaiting = .replaceChar(count: max(combinedCount, 1))
            return .pending
        case "R":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            let n = combinedCount
            _ = n
            clearPending()
            mode = .replace
            replaceRestoreStack = []
            insertSessionChanged = false
            ctx.touchedInsertSession = true
            return .handled
        case "i":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return enterInsert(.before, ctx: &ctx, cursor: cursor)
        case "a":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return enterInsert(.after, ctx: &ctx, cursor: cursor)
        case "I":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return enterInsert(.firstNonBlank, ctx: &ctx, cursor: cursor)
        case "A":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return enterInsert(.endOfLine, ctx: &ctx, cursor: cursor)
        case "o":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return enterInsert(.openBelow, ctx: &ctx, cursor: cursor)
        case "O":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return enterInsert(.openAbove, ctx: &ctx, cursor: cursor)
        case "/", "?":
            if pendingOperator != nil {
                // Search as an operator motion happens after Enter.
            }
            searchPromptState = VimSearchPrompt(
                direction: c == "/" ? .forward : .backward,
                text: ""
            )
            return .pending
        case "n", "N":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeRepeatSearch(reverse: c == "N", ctx: &ctx)
        case "*", "#":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeWordSearch(backward: c == "#", ctx: &ctx, cursor: cursor)
        case ":":
            clearPending()
            cancelUnit(ctx: ctx)
            return .passThrough
        default:
            break
        }

        if let d = handleMotionChar(c, ctx: &ctx, inVisual: false) {
            return d
        }

        // Unknown normal-mode key: Vim beeps and drops any pending
        // operator. Never pass it through (the view would type it).
        clearPending()
        cancelUnit(ctx: ctx)
        return .rejected
    }

    private mutating func rejectPending(ctx: inout ExecContext) -> VimEffect.Disposition {
        clearPending()
        cancelUnit(ctx: ctx)
        return .rejected
    }

    private func isDoubledKey(_ c: Character, for op: PendingOperator) -> Bool {
        switch op {
        case .delete: return c == "d"
        case .change: return c == "c"
        case .yank: return c == "y"
        case .indentRight: return c == ">"
        case .indentLeft: return c == "<"
        case .lower: return c == "u"
        case .upper: return c == "U"
        case .toggleCase: return c == "~"
        }
    }

    private mutating func setSimpleOperator(_ c: Character, ctx: inout ExecContext) -> VimEffect.Disposition {
        let op: PendingOperator
        switch c {
        case "d": op = .delete
        case "c": op = .change
        case "y": op = .yank
        case ">": op = .indentRight
        case "<": op = .indentLeft
        default: return .rejected
        }
        if let existing = pendingOperator {
            if existing == op {
                // Doubled-handling happens earlier in the dispatch;
                // reaching here means a distinct path. Treat as linewise.
                let doc = ctx.doc
                let cursor = doc.clampNormalCursor(ctx.cursor)
                let info = doc.lineInfo(at: cursor)
                let n = combinedCount
                let range = NSRange(location: info.start, length: info.endIncludingNewline - info.start)
                return executeOperator(op, range: range, linewise: true, count: n, ctx: &ctx, fromVisual: false)
            }
            return rejectPending(ctx: &ctx)
        }
        pendingOperator = op
        return .pending
    }

    private mutating func processNormalControlKey(
        _ key: VimKeyEvent,
        ctx: inout ExecContext,
        cursor: Int
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        switch key.character {
        case "r":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            clearPending()
            finishUnit(isChange: false, ctx: ctx)
            return .redo
        case "d", "u", "f", "b":
            let lines: Int
            let visible = ctx.visibleRange ?? NSRange(location: 0, length: doc.length)
            let lineCount = max(doc.lineIndex(of: min(NSMaxRange(visible), doc.length)) - doc.lineIndex(of: visible.location) + 1, 1)
            let page = max(lineCount - 1, 1)
            switch key.character {
            case "d": lines = max(page / 2, 1)
            case "u": lines = -max(page / 2, 1)
            case "f": lines = page
            default: lines = -page
            }
            if let op = pendingOperator {
                var target = cursor
                var remaining = abs(lines)
                let down = lines > 0
                var moved = false
                while remaining > 0 {
                    guard let next = down ? doc.followingLineStart(after: target) : doc.previousLineStart(before: target) else { break }
                    target = next
                    moved = true
                    remaining -= 1
                }
                guard moved else {
                    clearPending()
                    cancelUnit(ctx: ctx)
                    return .rejected
                }
                let destInfo = doc.lineInfo(at: target)
                let dest = doc.offsetInLine(lineStart: destInfo.start, lineEnd: destInfo.endExcludingNewline, graphemeColumn: goalColumn ?? doc.graphemeColumn(of: cursor, lineStart: doc.lineStart(at: cursor)))
                let motion = VimMotionResult(target: dest, kind: .linewise, moved: true)
                let n = combinedCount
                let opCopy = op
                if let r = operatorRange(for: motion, cursor: cursor, doc: doc, op: opCopy, effectiveCount: n) {
                    ctx.scroll = .scrollLines(lines)
                    return executeOperator(opCopy, range: r.range, linewise: true, count: n, ctx: &ctx, fromVisual: false)
                }
                cancelUnit(ctx: ctx)
                return .rejected
            }
            var target = cursor
            var remaining = abs(lines)
            let down = lines > 0
            while remaining > 0 {
                guard let next = down ? doc.followingLineStart(after: target) : doc.previousLineStart(before: target) else { break }
                target = next
                remaining -= 1
            }
            let info = doc.lineInfo(at: target)
            let goal = goalColumn ?? doc.graphemeColumn(of: cursor, lineStart: doc.lineStart(at: cursor))
            let dest = doc.offsetInLine(lineStart: info.start, lineEnd: info.endExcludingNewline, graphemeColumn: goal)
            setCursor(&ctx, doc.clampNormalCursor(dest))
            ctx.scroll = .scrollLines(lines)
            clearPending()
            finishUnit(isChange: false, ctx: ctx)
            return .handled
        default:
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
    }

    // MARK: - Visual mode entry

    private mutating func enterVisual(ctx: inout ExecContext, linewise: Bool, cursor: Int) {
        mode = linewise ? .visualLine : .visual
        visualAnchor = cursor
        let doc = ctx.doc
        setSelection(&ctx, visualSelectionRange(doc: doc, anchor: cursor, cursor: cursor))
        goalColumn = doc.graphemeColumn(of: cursor, lineStart: doc.lineStart(at: cursor))
        clearPending()
    }

    private mutating func exitVisual(ctx: inout ExecContext) {
        let doc = ctx.doc
        let dest: Int
        if mode == .visualLine, let anchor = visualAnchor, ctx.selection.length > 0 {
            // Linewise visual has no grapheme cursor in the selection:
            // on exit the cursor sits at the goal column on the active
            // end line (bottom end when the anchor line is on top).
            let sel = ctx.selection
            let anchorLineStart = doc.lineStart(at: anchor)
            let activeLineStart: Int
            if sel.location == anchorLineStart {
                let lastStart = doc.prevBoundary(before: NSMaxRange(sel))
                activeLineStart = doc.lineStart(at: max(lastStart, sel.location))
            } else {
                activeLineStart = sel.location
            }
            let column = goalColumn
                ?? doc.graphemeColumn(of: anchor, lineStart: anchorLineStart)
            let info = doc.lineInfo(at: activeLineStart)
            dest = doc.offsetInLine(
                lineStart: info.start,
                lineEnd: info.endExcludingNewline,
                graphemeColumn: column)
        } else {
            dest = visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)
        }
        mode = .normal
        visualAnchor = nil
        setCursor(&ctx, doc.clampNormalCursor(dest))
        clearPending()
        finishUnit(isChange: false, ctx: ctx)
    }

    // MARK: - Insert entries

    private enum InsertEntry {
        case before, after, firstNonBlank, endOfLine, openBelow, openAbove
    }

    private mutating func enterInsert(_ entry: InsertEntry, ctx: inout ExecContext, cursor: Int) -> VimEffect.Disposition {
        let doc = ctx.doc
        clearPending()
        mode = .insert
        insertSessionChanged = false
        ctx.touchedInsertSession = true
        switch entry {
        case .before:
            setCursor(&ctx, cursor)
        case .after:
            let lineEnd = doc.line(at: cursor).endExcludingNewline
            let dest = cursor < lineEnd ? doc.nextBoundary(after: cursor) : lineEnd
            setCursor(&ctx, dest)
        case .firstNonBlank:
            setCursor(&ctx, doc.firstNonBlankOfLine(at: cursor))
        case .endOfLine:
            setCursor(&ctx, doc.line(at: cursor).endExcludingNewline)
        case .openBelow:
            let lineEnd = doc.line(at: cursor).endExcludingNewline
            applyEdit(&ctx, range: NSRange(location: lineEnd, length: 0), replacement: "\n")
            setCursor(&ctx, lineEnd + 1)
            insertSessionChanged = true
        case .openAbove:
            let lineStart = doc.lineStart(at: cursor)
            applyEdit(&ctx, range: NSRange(location: lineStart, length: 0), replacement: "\n")
            setCursor(&ctx, lineStart)
            insertSessionChanged = true
        }
        return .handled
    }

    // MARK: - Single-purpose edits

    private mutating func executeDeleteChars(
        ctx: inout ExecContext,
        cursor: Int,
        forward: Bool
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        let n = max(combinedCount, 1)
        let registerTarget = pendingRegister
        let lineEnd = doc.line(at: cursor).endExcludingNewline
        let range: NSRange
        if forward {
            guard cursor < lineEnd else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            var end = cursor
            for _ in 0..<n where end < lineEnd { end = doc.nextBoundary(after: end) }
            range = NSRange(location: cursor, length: end - cursor)
        } else {
            let lineStart = doc.lineStart(at: cursor)
            guard cursor > lineStart else {
                clearPending()
                cancelUnit(ctx: ctx)
                return .rejected
            }
            var start = cursor
            for _ in 0..<n where start > lineStart { start = doc.prevBoundary(before: start) }
            range = NSRange(location: start, length: cursor - start)
        }
        let text = doc.substring(range)
        clearPending()
        pendingRegister = registerTarget
        let result = executeOperator(.delete, range: range, linewise: false, count: n, ctx: &ctx, fromVisual: false)
        // x/X are small deletes even though executeOperator infers
        // size from newlines: within one line it already is small.
        _ = text
        return result
    }

    private mutating func executeSubstituteChar(ctx: inout ExecContext, cursor: Int) -> VimEffect.Disposition {
        let doc = ctx.doc
        let n = max(combinedCount, 1)
        let lineEnd = doc.line(at: cursor).endExcludingNewline
        let registerTarget = pendingRegister
        if cursor >= lineEnd {
            // s on an empty line just enters insert mode.
            clearPending()
            mode = .insert
            insertSessionChanged = false
            ctx.touchedInsertSession = true
            setCursor(&ctx, cursor)
            return .handled
        }
        var end = cursor
        for _ in 0..<n where end < lineEnd { end = doc.nextBoundary(after: end) }
        let range = NSRange(location: cursor, length: end - cursor)
        clearPending()
        pendingRegister = registerTarget
        return executeOperator(.change, range: range, linewise: false, count: n, ctx: &ctx, fromVisual: false)
    }

    private mutating func executeSubstituteLine(ctx: inout ExecContext, cursor: Int) -> VimEffect.Disposition {
        let doc = ctx.doc
        let n = max(combinedCount, 1)
        let registerTarget = pendingRegister
        let start = doc.lineStart(at: cursor)
        var end = doc.lineInfo(at: cursor).endIncludingNewline
        var left = n - 1
        while left > 0, let next = doc.followingLineStart(after: end - 1) {
            end = doc.lineInfo(at: next).endIncludingNewline
            left -= 1
        }
        let range = NSRange(location: start, length: end - start)
        clearPending()
        pendingRegister = registerTarget
        return executeOperator(.change, range: range, linewise: true, count: n, ctx: &ctx, fromVisual: false)
    }

    private mutating func executeToEndOfLine(
        _ op: PendingOperator,
        ctx: inout ExecContext,
        cursor: Int
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        let n = max(combinedCount, 1)
        let registerTarget = pendingRegister
        var targetLine = cursor
        if n > 1 {
            for _ in 1..<n {
                if let next = doc.followingLineStart(after: targetLine) { targetLine = next } else { break }
            }
        }
        if op == .yank {
            let info = doc.lineInfo(at: cursor)
            var end = info.endIncludingNewline
            var left = n - 1
            while left > 0, let next = doc.followingLineStart(after: end - 1) {
                end = doc.lineInfo(at: next).endIncludingNewline
                left -= 1
            }
            let range = NSRange(location: info.start, length: end - info.start)
            clearPending()
            pendingRegister = registerTarget
            return executeOperator(op, range: range, linewise: true, count: n, ctx: &ctx, fromVisual: false)
        }
        let endTarget = doc.lastGraphemeStartOfLine(at: targetLine)
        let end = doc.nextBoundary(after: endTarget)
        let range = NSRange(location: cursor, length: max(end - cursor, 0))
        clearPending()
        pendingRegister = registerTarget
        return executeOperator(op, range: range, linewise: false, count: n, ctx: &ctx, fromVisual: false)
    }

    private mutating func executeTildeMotionless(ctx: inout ExecContext, cursor: Int) -> VimEffect.Disposition {
        let doc = ctx.doc
        let n = max(combinedCount, 1)
        let lineEnd = doc.line(at: cursor).endExcludingNewline
        guard cursor < lineEnd else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        var end = cursor
        for _ in 0..<n where end < lineEnd { end = doc.nextBoundary(after: end) }
        let range = NSRange(location: cursor, length: end - cursor)
        let nCopy = n
        clearPending()
        let text = doc.substring(range)
        let newText = transformedCase(text, op: .toggleCase, doc: doc)
        if newText != text {
            applyEdit(&ctx, range: range, replacement: newText)
        }
        let newDoc = ctx.doc
        let dest = end < lineEnd ? end : newDoc.lastGraphemeStartOfLine(at: cursor)
        setCursor(&ctx, newDoc.clampNormalCursor(dest))
        _ = nCopy
        finishUnit(isChange: true, ctx: ctx)
        return .handled
    }

    private mutating func executeJoin(ctx: inout ExecContext, cursor: Int) -> VimEffect.Disposition {
        let joins = anyCount ? max(combinedCount - 1, 0) : 1
        clearPending()
        var made = false
        var lineCursor = cursor
        var firstDest: Int?
        for _ in 0..<joins {
            let doc = ctx.doc
            let info = doc.lineInfo(at: lineCursor)
            guard let nextStart = doc.followingLineStart(after: lineCursor) else { break }
            let nextInfo = doc.lineInfo(at: nextStart)
            let firstEnd = info.endExcludingNewline
            let dest: Int
            if nextInfo.isEmpty {
                // Joining an empty line just removes the newline.
                applyEdit(&ctx, range: NSRange(location: firstEnd, length: 1), replacement: "")
                dest = firstEnd > info.start ? doc.prevBoundary(before: firstEnd) : firstEnd
            } else {
                let nextContent = doc.firstNonBlank(atOrAfter: nextInfo.start, lineEnd: nextInfo.endExcludingNewline)
                let separator: String
                if firstEnd > info.start {
                    let lastStart = doc.prevBoundary(before: firstEnd)
                    separator = doc.grapheme(at: lastStart) == " " || doc.grapheme(at: lastStart) == "\t" ? "" : " "
                } else {
                    separator = ""
                }
                applyEdit(&ctx, range: NSRange(location: firstEnd, length: nextContent - firstEnd), replacement: separator)
                dest = firstEnd
            }
            if firstDest == nil { firstDest = dest }
            made = true
            lineCursor = info.start
        }
        guard made, let dest = firstDest else {
            cancelUnit(ctx: ctx)
            return .rejected
        }
        setCursor(&ctx, ctx.doc.clampNormalCursor(min(dest, ctx.doc.length)))
        goalColumn = nil
        finishUnit(isChange: true, ctx: ctx)
        return .handled
    }

    // MARK: - Paste

    private mutating func executePaste(
        after: Bool,
        ctx: inout ExecContext,
        cursor: Int
    ) -> VimEffect.Disposition {
        let n = max(combinedCount, 1)
        guard let reg = resolveRegisterForPaste(), !reg.text.isEmpty else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        clearPending()
        let doc = ctx.doc
        let repeated = String(repeating: reg.text, count: n)
        if reg.linewise {
            let block = repeated.hasSuffix("\n") ? repeated : repeated + "\n"
            if after {
                let info = doc.lineInfo(at: cursor)
                let pos = info.endIncludingNewline
                let insertText: String
                if pos >= doc.length, doc.length > 0, !doc.lastIsNewline {
                    insertText = "\n" + String(block.dropLast())
                } else {
                    insertText = block
                }
                applyEdit(&ctx, range: NSRange(location: pos, length: 0), replacement: insertText)
                let newDoc = ctx.doc
                let pasteLineStart = insertText.hasPrefix("\n") ? pos + 1 : pos
                setCursor(&ctx, newDoc.clampNormalCursor(newDoc.firstNonBlankOfLine(at: min(pasteLineStart, newDoc.length))))
            } else {
                let pos = doc.lineStart(at: cursor)
                applyEdit(&ctx, range: NSRange(location: pos, length: 0), replacement: block)
                let newDoc = ctx.doc
                setCursor(&ctx, newDoc.clampNormalCursor(newDoc.firstNonBlankOfLine(at: pos)))
            }
        } else {
            let lineEnd = doc.line(at: cursor).endExcludingNewline
            let insertPos: Int
            if after {
                insertPos = cursor < lineEnd ? doc.nextBoundary(after: cursor) : lineEnd
            } else {
                insertPos = cursor
            }
            applyEdit(&ctx, range: NSRange(location: insertPos, length: 0), replacement: repeated)
            let newDoc = ctx.doc
            let endPos = insertPos + (repeated as NSString).length
            let dest = endPos > insertPos ? newDoc.prevBoundary(before: endPos) : insertPos
            setCursor(&ctx, newDoc.clampNormalCursor(dest))
        }
        goalColumn = nil
        finishUnit(isChange: true, ctx: ctx)
        return .handled
    }

    // MARK: - r{char}

    private mutating func executeReplaceChar(
        _ key: VimKeyEvent,
        count: Int,
        ctx: inout ExecContext
    ) -> VimEffect.Disposition {
        if key.isEscapeKey {
            clearPending()
            cancelUnit(ctx: ctx)
            return .handled
        }
        let replacementChar: Character
        if key.key == .enter {
            replacementChar = "\n"
        } else if let c = key.character, !key.control {
            replacementChar = c
        } else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        let doc = ctx.doc
        let cursor = doc.clampNormalCursor(ctx.cursor)
        let lineEnd = doc.line(at: cursor).endExcludingNewline
        guard cursor < lineEnd else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        var end = cursor
        for _ in 0..<count where end < lineEnd { end = doc.nextBoundary(after: end) }
        let replacedCount = doc.graphemeColumn(of: end, lineStart: doc.lineStart(at: cursor)) - doc.graphemeColumn(of: cursor, lineStart: doc.lineStart(at: cursor))
        let replacement = String(repeating: String(replacementChar), count: max(replacedCount, 1))
        let registerTarget = pendingRegister
        _ = registerTarget
        clearPending()
        applyEdit(&ctx, range: NSRange(location: cursor, length: end - cursor), replacement: replacement)
        let newDoc = ctx.doc
        let dest = cursor + (replacement as NSString).length
        setCursor(&ctx, newDoc.clampNormalCursor(newDoc.prevBoundary(before: min(dest, newDoc.length))))
        goalColumn = nil
        finishUnit(isChange: true, ctx: ctx)
        return .handled
    }

    // MARK: - Dot repeat and macros

    private mutating func executeDot(ctx: inout ExecContext) -> VimEffect.Disposition {
        let keys = lastChangeKeys
        let repeats = anyCount ? max(combinedCount, 1) : 1
        clearPending()
        guard !keys.isEmpty else {
            cancelUnit(ctx: ctx)
            return .rejected
        }
        for _ in 0..<repeats {
            replay(keys: keys, ctx: &ctx)
            if ctx.aborted { break }
        }
        return ctx.aborted ? .rejected : .handled
    }

    private mutating func executeMacroPlay(name: Character, ctx: inout ExecContext) -> VimEffect.Disposition {
        let repeats = max(combinedCount, 1)
        let registerTarget = pendingRegister
        _ = registerTarget
        clearPending()
        let resolvedName: Character
        if name == "@" {
            guard let last = lastPlayedMacro else { return .rejected }
            resolvedName = last
        } else {
            resolvedName = Character(name.lowercased())
        }
        var keys = macroRegisters[resolvedName] ?? []
        if keys.isEmpty, let reg = registers[resolvedName] {
            keys = reg.text.map { VimKeyEvent(character: $0) }
        }
        guard !keys.isEmpty else {
            cancelUnit(ctx: ctx)
            return .rejected
        }
        lastPlayedMacro = resolvedName
        for _ in 0..<repeats {
            replay(keys: keys, ctx: &ctx)
            if ctx.aborted { break }
        }
        finishUnit(isChange: false, ctx: ctx)
        return ctx.aborted ? .rejected : .handled
    }

    // MARK: - Marks and word search

    private mutating func executeMarkJump(
        name: Character,
        linewise: Bool,
        ctx: inout ExecContext
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        let cursor = doc.clampNormalCursor(ctx.cursor)
        guard let markOffset = marks[name] else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        let clampedMark = min(max(markOffset, 0), doc.length)
        // Operator-to-mark: apply the operator to the range.
        if let op = pendingOperator {
            let target = linewise
                ? doc.firstNonBlankOfLine(at: clampedMark)
                : doc.snapToGraphemeStart(clampedMark)
            let n = combinedCount
            if linewise {
                let motion = VimMotionResult(target: target, kind: .linewise, moved: true)
                if let r = operatorRange(for: motion, cursor: cursor, doc: doc, op: op, effectiveCount: n) {
                    return executeOperator(op, range: r.range, linewise: true, count: n, ctx: &ctx, fromVisual: false)
                }
            } else {
                let kind: VimMotionKind = clampedMark < cursor ? .exclusive : .inclusive
                let motion = VimMotionResult(target: target, kind: kind, moved: target != cursor)
                if let r = operatorRange(for: motion, cursor: cursor, doc: doc, op: op, effectiveCount: n) {
                    return executeOperator(op, range: r.range, linewise: false, count: n, ctx: &ctx, fromVisual: false)
                }
            }
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        clearPending()
        let dest = linewise
            ? doc.firstNonBlankOfLine(at: clampedMark)
            : doc.snapToGraphemeStart(clampedMark)
        setCursor(&ctx, doc.clampNormalCursor(dest))
        goalColumn = doc.graphemeColumn(of: dest, lineStart: doc.lineStart(at: dest))
        ctx.scroll = .reveal(NSRange(location: dest, length: 0))
        finishUnit(isChange: false, ctx: ctx)
        return .handled
    }

    private mutating func executeWordSearch(
        backward: Bool,
        ctx: inout ExecContext,
        cursor: Int
    ) -> VimEffect.Disposition {
        let doc = ctx.doc
        guard cursor < doc.length, let cls = doc.classAt(cursor), cls == .word else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        let line = doc.line(at: cursor)
        var start = cursor
        while start > line.start {
            let prev = doc.prevBoundary(before: start)
            guard doc.classAt(prev) == .word else { break }
            start = prev
        }
        var end = cursor
        while end < line.endExcludingNewline, doc.classAt(end) == .word {
            end = doc.nextBoundary(after: end)
        }
        let word = doc.substring(NSRange(location: start, length: end - start))
        return executeSearch(
            pattern: word,
            direction: backward ? .backward : .forward,
            wholeWord: true,
            ctx: &ctx
        )
    }

    // MARK: - Visual mode

    private mutating func processVisualKey(_ key: VimKeyEvent, ctx: inout ExecContext) -> VimEffect.Disposition {
        let doc = ctx.doc
        let cursor = visualCursorOffset(ctx: ctx) ?? doc.clampNormalCursor(ctx.cursor)

        if key.isEscapeKey {
            if awaiting != .none || pendingG || pendingOperator != nil || anyCount || pendingRegister != nil {
                clearPending()
                cancelUnit(ctx: ctx)
                return .handled
            }
            exitVisual(ctx: &ctx)
            return .handled
        }

        if key.control {
            // Ctrl-d/Ctrl-u in visual extend the selection.
            let wasOperator = pendingOperator
            _ = wasOperator
            let disposition = processNormalControlKey(key, ctx: &ctx, cursor: cursor)
            if disposition == .handled, mode == .visual || mode == .visualLine {
                // processNormalControlKey set a plain cursor; turn it
                // back into an extended selection.
                let dest = ctx.selection.location
                updateVisualSelection(ctx: &ctx, cursor: dest)
            }
            return disposition
        }

        guard let c = key.character else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }

        if c.isNumber {
            if c == "0", !anyCount, awaiting == .none {
                if let d = handleMotionChar("0", ctx: &ctx, inVisual: true) { return d }
            }
            let digit = Int(String(c)) ?? 0
            if pendingOperator != nil {
                countAfter = (countAfter ?? 0) * 10 + digit
            } else {
                countBefore = (countBefore ?? 0) * 10 + digit
            }
            return .pending
        }

        switch c {
        case "\"":
            awaiting = .register
            return .pending
        case "v":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            if mode == .visual {
                exitVisual(ctx: &ctx)
            } else {
                mode = .visual
                updateVisualSelection(ctx: &ctx, cursor: cursor)
            }
            return .handled
        case "V":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            if mode == .visualLine {
                exitVisual(ctx: &ctx)
            } else {
                mode = .visualLine
                updateVisualSelection(ctx: &ctx, cursor: cursor)
            }
            return .handled
        case "o":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            let anchor = visualAnchor ?? cursor
            visualAnchor = cursor
            updateVisualSelection(ctx: &ctx, cursor: anchor)
            return .handled
        case "i", "a":
            awaiting = .textObjectChar(prefix: c, pendingOperator: pendingOperator)
            return .pending
        case "d":
            let n = combinedCount
            _ = n
            return executeVisualOperator(.delete, ctx: &ctx, count: max(combinedCount, 1))
        case "c":
            return executeVisualOperator(.change, ctx: &ctx, count: max(combinedCount, 1))
        case "y":
            return executeVisualOperator(.yank, ctx: &ctx, count: max(combinedCount, 1))
        case ">":
            return executeVisualOperator(.indentRight, ctx: &ctx, count: max(combinedCount, 1))
        case "<":
            return executeVisualOperator(.indentLeft, ctx: &ctx, count: max(combinedCount, 1))
        case "u":
            return executeVisualOperator(.lower, ctx: &ctx, count: max(combinedCount, 1))
        case "U":
            return executeVisualOperator(.upper, ctx: &ctx, count: max(combinedCount, 1))
        case "~":
            return executeVisualOperator(.toggleCase, ctx: &ctx, count: max(combinedCount, 1))
        case "g":
            pendingG = true
            return .pending
        case "x":
            return executeVisualOperator(.delete, ctx: &ctx, count: max(combinedCount, 1))
        case "n", "N":
            if pendingOperator != nil { return rejectPending(ctx: &ctx) }
            return executeRepeatSearch(reverse: c == "N", ctx: &ctx)
        case "*":
            return rejectPending(ctx: &ctx)
        default:
            break
        }

        if let d = handleMotionChar(c, ctx: &ctx, inVisual: true) {
            return d
        }

        clearPending()
        cancelUnit(ctx: ctx)
        return .rejected
    }

    private mutating func executeRepeatSearch(reverse: Bool, ctx: inout ExecContext) -> VimEffect.Disposition {
        guard let last = lastSearch else {
            clearPending()
            cancelUnit(ctx: ctx)
            return .rejected
        }
        let direction: VimSearchDirection
        if reverse {
            direction = last.direction == .forward ? .backward : .forward
        } else {
            direction = last.direction
        }
        return executeSearch(pattern: last.pattern, direction: direction, wholeWord: searchWholeWord, ctx: &ctx)
    }
}

