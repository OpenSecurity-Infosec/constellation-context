import AppKit
import ContextDomain
import SwiftUI

/// Whether Vim mode is on, for every editor in the app. `ContextSettings`
/// keeps it; this tells the open pages.
@MainActor
enum VimSwitch {
    nonisolated static let changed = Notification.Name("ContextVimSwitchChanged")

    static var isOn = ContextSettings.shared.general.vimMode {
        didSet { if isOn != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }
}

/// Connects one page to `VimEngine`: keys go in, and what the engine answers
/// is done the way a person would do it. Edits go through `shouldChangeText`
/// and `didChangeText`, so saving, styling and following the file know no
/// difference, and undo steps are the page's own (`EditStep`).
///
/// A key is offered to an input method that is composing, then to the `::`
/// list, then to Vim, then to the rest of the app. ⌘ is never Vim's.
///
/// Esc leaves insert and visual mode, and drops a half-typed command. With
/// nothing left to leave it does what Esc does without Vim: reject a proposal,
/// close the inspector or hide the overlay.
///
/// A page that is loaded, or hidden, goes to insert mode, so that the overlay
/// opens ready to type.
@MainActor
final class EditorVim: NSObject {
    private unowned let view: ContextTextView
    private let status: VimStatus
    private(set) var engine = VimEngine(startingMode: .insert)
    /// Tests use one of their own.
    var pasteboard = NSPasteboard.general
    private var pasteboardCount: Int?
    /// How long the text is as far as the engine knows. Another length means
    /// that an edit is under way.
    private var length = 0
    /// The selection last agreed on.
    private var shown = NSRange(location: 0, length: 0)
    private var isActing = false
    private let cursor = VimCursorView()
    private let plainSelection: [NSAttributedString.Key: Any]
    private var hasKeyboard = false

    init(_ view: ContextTextView, status: VimStatus) {
        self.view = view
        self.status = status
        plainSelection = view.selectedTextAttributes
        super.init()
        hasKeyboard = view.window?.isKeyWindow == true
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved(_:)), name: name, object: nil)
        }
        cursor.isHidden = true
        view.addSubview(cursor)
    }

    private var text: NSString { view.textStorage?.mutableString ?? NSMutableString() }

    /// A page to type on: another note, or the same one opened again.
    func begin(keepingMarks: Bool = false) {
        engine.reset(to: .insert, keepingMarks: keepingMarks)
        length = text.length
        shown = view.selectedRange()
        status.message = nil
        refresh()
    }

    /// Vim mode was switched off.
    func end() {
        cursor.removeFromSuperview()
        view.insertionPointColor = ContextTheme.accent
        view.selectedTextAttributes = plainSelection
        status.show(nil)
    }

    // MARK: - Keys

    /// A command is half typed, or a line for one is open.
    var isMidCommand: Bool { !engine.pendingKeys.isEmpty || engine.prompt != nil }

    /// Whether Vim took the key. If not, it goes where it goes without Vim.
    func takes(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command) else { return false }
        guard let key = VimKeyEvent(event) else {
            // A key that waits for the next one, such as ´. Vim's modes have
            // no use for it, and the text view would begin to compose.
            return !engine.mode.isTyping && event.characters?.isEmpty != false
        }
        if view.hasMarkedText() {
            guard isPredicting, engine.mode == .replace || key.key == .escape || key.control else { return false }
            // A suggestion by macOS and nobody's text: one Esc is enough.
            view.discardComposition()
        }
        if engine.mayReadClipboard(key), pasteboard.changeCount != pasteboardCount {
            pasteboardCount = pasteboard.changeCount
            engine.setClipboard(PlainText.normalizePaste(pasteboard.string(forType: .string) ?? ""))
        }
        status.message = nil
        // What is on screen matters to few keys and takes a while to find out.
        let visible = engine.mode.isTyping ? nil : view.shownRange, mayPass = !engine.mode.isTyping && !isMidCommand && engine.recordingRegister == nil && Self.upAndDown.contains(key)
        var effect = engine.handle(key, in: text, selection: view.selectedRange(), visible: visible)
        // A table's line of dashes isn't there to be seen, and a j by itself
        // goes past it, as the arrows do without Vim. A count can reach it.
        if mayPass, let selection = effect.selection, view.quiet.tables.isRule(at: engine.cursor) {
            let next = engine.handle(key, in: text, selection: selection, visible: visible)
            if next.selection != nil { effect = next }
        }
        assert(!effect.isOutOfStep, "an edit wasn't reported to Vim")
        let isTaken = perform(effect)
        refresh()
        return isTaken
    }

    private static let upAndDown = [VimKeyEvent(character: "j"), VimKeyEvent(character: "k"), VimKeyEvent(key: .downArrow), VimKeyEvent(key: .upArrow)]

    /// macOS shows what it expects you to write as marked text after the caret.
    /// An input method has the caret behind or inside its text.
    private var isPredicting: Bool {
        view.selectedRange() == NSRange(location: view.markedRange().location, length: 0)
    }

    private func perform(_ effect: VimEffect) -> Bool {
        isActing = true
        defer { isActing = false }
        if let undo = effect.undo, undo.begins { view.beginVimStep(undo.before) }
        if let edit = effect.edit {
            // The selection goes in with the edit: when that is saved, text
            // from elsewhere can come in and move it.
            guard view.make(edit, selecting: effect.selection ?? view.selectedRange()) else {
                if effect.undo?.begins == true { view.endVimStep() }
                show(engine.didRefuseEdit(in: text))
                return true
            }
        } else if let selection = effect.selection {
            show(selection)
        }
        if effect.undo?.ends == true { view.endVimStep() }
        if case .lines(let lines) = effect.scroll { view.scroll(lines: lines) }
        if let clipboard = effect.clipboard {
            pasteboard.clearContents()
            pasteboard.setString(clipboard.text, forType: .string)
            pasteboardCount = pasteboard.changeCount
        }
        status.message = effect.message
        switch effect.action {
        case .passThrough, .escapeInNormalMode:
            return false
        case .undo(let count):
            step(count, isUndo: true)
        case .redo(let count):
            step(count, isUndo: false)
        case .handled where effect.edit != nil || effect.selection != nil:
            view.scrollRangeToVisible(NSRange(location: min(engine.cursor, text.length), length: 0))
        default:
            break
        }
        return true
    }

    /// The same steps, in the same order, as ⌘Z and ⇧⌘Z.
    private func step(_ count: Int, isUndo: Bool) {
        for _ in 0..<count where view.nextStep(undo: isUndo) != nil {
            view.stepThroughHistory(undo: isUndo)
        }
    }

    private func show(_ selection: NSRange) {
        shown = selection
        if view.selectedRange() != selection { view.setSelectedRange(selection) }
    }

    // MARK: - What others do

    /// Vim's own edit is in the text.
    func madeEdit() {
        length = text.length
        shown = view.selectedRange()
    }

    /// Typed, pasted, or made by a command on this page.
    func changedByHand(_ edit: TextEdit) {
        report(edit)
        if view.selectedRange() != shown || !engine.mode.isTyping { show(engine.didSelect(view.selectedRange(), in: text)) }
    }

    /// Text came in from elsewhere, and `selection` is on the same words as
    /// before. Returns what to select.
    func changed(_ edit: TextEdit, selection: NSRange) -> NSRange {
        shown = report(edit, isTyping: engine.mode.isTyping) ?? engine.didFollow(selection, in: text)
        return shown
    }

    /// The text view moves its caret about while text comes in. That is not
    /// a click.
    func whileFollowing(_ change: () -> Void) {
        let was = isActing
        isActing = true
        change()
        isActing = was
    }

    /// - Parameter isTyping: someone is in the middle of typing, and this isn't it.
    @discardableResult
    private func report(_ edit: TextEdit, isTyping: Bool = false) -> NSRange? {
        let text = text
        length = text.length
        guard isTyping || edit.changes.count > 1, edit.changes.count <= 100 else {
            guard let whole = edit.whole(in: text) else { return nil }
            return engine.textDidChange(in: whole.range, replacement: whole.replacement, text: text)
        }
        // Another program changed the top and the bottom. What is typed in
        // between isn't part of that, so each change is told on its own.
        let page = NSMutableString(string: edit.inverse.applied(to: text as String))
        var selection: NSRange?
        for var change in edit.changes.reversed() {
            // A line that came in below reads as "\nline" right at the caret, or
            // as "line\n" further on, where it doesn't look typed.
            if isTyping, change.old.isEmpty {
                while let first = change.new.first, change.at < page.length, page.character(at: change.at) == first, change.new.contains(where: { $0 != first }) {
                    change.new.append(change.new.removeFirst())
                    change.at += 1
                }
            }
            let range = NSRange(location: change.at, length: change.old.count), new = String(decoding: change.new, as: UTF16.self)
            page.replaceCharacters(in: range, with: new)
            selection = engine.textDidChange(in: range, replacement: new, text: page)
        }
        return selection
    }

    /// A step was undone or redone, by `u` or by ⌘Z. Returns what to select,
    /// or nil to select what was selected then.
    func steppedThrough(_ edit: TextEdit, _ step: EditStep, isUndo: Bool) -> NSRange? {
        let text = text
        length = text.length
        guard let whole = edit.whole(in: text) else { return nil }
        let change = VimEdit(range: whole.range, replacement: whole.replacement)
        shown = engine.didUndo(change, before: step.vim, isRedo: !isUndo, in: text)
        return engine.mode.isTyping ? nil : shown
    }

    /// The mouse, a ⌘ key or a command selected something.
    func selectionChanged() {
        guard !isActing, !view.hasMarkedText(), text.length == length else { return }
        if view.selectedRange() != shown {
            isActing = true
            show(engine.didSelect(view.selectedRange(), in: text))
            isActing = false
        }
        refresh()
    }

    // MARK: - What it looks like

    @objc private func keyboardMoved(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === view.window else { return }
        hasKeyboard = note.name == NSWindow.didBecomeKeyNotification
        placeCursor()
    }

    func refresh() {
        status.show(engine)
        let caret = engine.mode.isTyping ? ContextTheme.accent : .clear
        if view.insertionPointColor != caret { view.insertionPointColor = caret }
        let isVisual = engine.mode.isVisual
        if isVisual != isShowingVisual {
            isShowingVisual = isVisual
            view.selectedTextAttributes = isVisual ? [.backgroundColor: ContextTheme.color(.strategy).withAlphaComponent(0.28)] : plainSelection
        }
        placeCursor()
    }

    private var isShowingVisual = false

    /// The character its commands start from while words are selected.
    var visualCursor: Int? { engine.mode.isVisual ? engine.cursor : nil }

    /// Puts the block on the character the next command starts from.
    func placeCursor() {
        let isShown = !engine.mode.isTyping && hasKeyboard && view.window?.firstResponder === view && !view.hasMarkedText()
        if isShown, text.length == length, let block = view.block(at: min(engine.cursor, length)) {
            cursor.show(block)
        }
        if cursor.isHidden == isShown { cursor.isHidden = !isShown }
    }
}

extension VimKeyEvent {
    /// Nil for a key without a character Vim could use.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags, control = flags.contains(.control)
        // ⌥ writes letters too: [ is ⌥5 on a German keyboard.
        guard var character = (control ? event.charactersIgnoringModifiers?.lowercased() : event.characters)?.first else { return nil }
        if character == "\u{3}" { character = "\r" } // Enter on the number pad
        // F5 and the like, but not the arrows and their neighbours.
        if let scalar = character.unicodeScalars.first, (0xF704...0xF726).contains(scalar.value) || (0xF72E...0xF8FF).contains(scalar.value) { return nil }
        self = VimKeyEvent(character: character, control: control, option: flags.contains(.option)).normalized
    }
}

// MARK: - The block cursor

/// The character under Vim's cursor, or the space where one would be.
struct VimBlock: Equatable {
    var frame: NSRect
    /// Down from the frame's top.
    var baseline: CGFloat
    var letter: NSAttributedString?
}

extension ContextTextView {
    func block(at index: Int) -> VimBlock? {
        guard let layout = textLayoutManager, let storage = textStorage,
              let start = layout.location(layout.documentRange.location, offsetBy: index) else { return nil }
        let text = storage.mutableString
        let unit = index < text.length ? text.character(at: index) : 10
        let isBlank = [9, 10, 13].contains(unit)
        let character = isBlank ? NSRange(location: index, length: 0) : text.rangeOfComposedCharacterSequence(at: index)
        guard let end = layout.location(start, offsetBy: character.length), let range = NSTextRange(location: start, end: end) else { return nil }

        var place: (frame: NSRect, baseline: CGFloat)?
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, baseline, _ in
            place = (frame, baseline)
            return false
        }
        guard let place else { return nil }
        let font: NSFont
        if index < text.length {
            font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont ?? ContextTheme.bodyFont
        } else {
            font = text.length == 0 ? typingAttributes[.font] as? NSFont ?? ContextTheme.bodyFont : ContextTheme.bodyFont
        }
        let ascent = font.ascender.rounded(.up), descent = (-font.descender).rounded(.up)
        // On an empty line the frame has the space between lines at its top,
        // and the baseline leaves that out.
        let baseline = isBlank ? place.frame.maxY + font.descender.rounded() : place.frame.minY + place.baseline
        var letter: NSAttributedString?
        if !isBlank {
            letter = NSAttributedString(string: text.substring(with: character), attributes: [.font: font, .foregroundColor: ContextTheme.color(.deep)])
        }
        // Before some letters a wide one gets less room than it takes.
        // A character with an AI's words in front of it takes their room too.
        let spot = letter.flatMap { held?.letterFrame(at: index, in: place.frame, width: $0.size().width) } ?? place.frame
        let width = letter.map { max(spot.width, $0.size().width) } ?? ("0" as NSString).size(withAttributes: [.font: font]).width
        let frame = NSRect(x: spot.minX + textContainerOrigin.x, y: textContainerOrigin.y + baseline - ascent,
                           width: width, height: ascent + descent)
        return VimBlock(frame: frame, baseline: ascent, letter: letter)
    }
}

/// Ink with the letter in the colour of the deepest well. It lies over the text and
/// draws the letter again, so the text's own attributes stay as they are.
final class VimCursorView: NSView {
    private var block = VimBlock(frame: .zero, baseline: 0)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ next: VimBlock) {
        guard next != block else { return }
        block = next
        frame = next.frame
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.ink.setFill()
        bounds.fill()
        guard let letter = block.letter, let context = NSGraphicsContext.current?.cgContext else { return }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: 0, y: block.baseline)
        CTLineDraw(CTLineCreateWithAttributedString(letter), context)
    }
}

// MARK: - The line below the page

/// What Vim has to say about one page. `mode` is nil while Vim mode is off.
@MainActor @Observable
final class VimStatus {
    private(set) var mode: VimMode?
    /// `2d`, or the `/` line.
    private(set) var pending = ""
    private(set) var recording: Character?
    var message: String?
    /// How wide the page's column is; see `PageLook`.
    var columnRatio = CanvasTypography.columnWidthRatio

    func show(_ engine: VimEngine?) {
        let pending = engine.map { engine in engine.prompt.map { "\($0.mark)\($0.text)" } ?? engine.pendingKeys } ?? ""
        // Only news draws the line again.
        if mode != engine?.mode { mode = engine?.mode }
        if self.pending != pending { self.pending = pending }
        if recording != engine?.recordingRegister { recording = engine?.recordingRegister }
        if engine == nil, message != nil { message = nil }
    }

    var word: String {
        switch mode {
        case .normal: "NORMAL"
        case .insert: "INSERT"
        case .visual: "VISUAL"
        case .visualLine: "VISUAL LINE"
        case .replace: "REPLACE"
        case nil: ""
        }
    }
}

/// The mode as one quiet word at the bottom edge, and the keys typed so far.
/// The page ends above it, so it never lies on the text.
struct VimLine: View {
    /// The line itself is 32; the design lifts it 38 off the bottom edge.
    static let height: CGFloat = 70
    let status: VimStatus

    var body: some View {
        if status.mode != nil {
            GeometryReader { proxy in
                line(sideInset: CanvasTypography.page(width: proxy.size.width, height: 0, textSize: ContextSettings.shared.fontSize, columnRatio: status.columnRatio).sideInset)
            }
            .frame(height: Self.height)
        }
    }

    private func line(sideInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(status.word)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.ctxAccent)
                    .padding(.trailing, 20)
                    .frame(minWidth: 84, alignment: .leading)
                    .accessibilityLabel("Vim mode, \(status.word.lowercased())")
                    .accessibilityIdentifier("vim.mode")
                if let message = status.message {
                    Text(message).font(.system(size: 12)).foregroundStyle(Color.ctx(.secondary))
                        .accessibilityIdentifier("vim.message")
                } else {
                    Text(status.pending)
                        .font(.system(size: 15, design: .monospaced))
                        .foregroundStyle(Color(nsColor: ContextTheme.ink))
                        .accessibilityIdentifier("vim.pending")
                }
                Spacer(minLength: 12)
                if let register = status.recording {
                    Text("recording @\(String(register))")
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.ctx(.secondary))
                        .accessibilityIdentifier("vim.recording")
                }
            }
            .lineLimit(1)
            // In line with the column of text above.
            .padding(.horizontal, sideInset)
            .frame(height: 32)
            Spacer(minLength: 0).frame(height: Self.height - 32)
        }
    }
}
