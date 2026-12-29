import AppKit
import ContextDomain
import SwiftUI

/// The prompt box's one text field: one line that grows to five. Return sends,
/// Shift-Return makes a new line, Esc and ⌘. stop or close, ↑ in an empty box
/// brings back an earlier question, ⇥ asks to switch model.
@MainActor
final class PromptTextView: NSTextView {
    nonisolated static let maxLines = 5
    static let font = NSFont.systemFont(ofSize: 17)
    nonisolated static let lineHeight: CGFloat = 26

    var onSend: (() -> Void)?
    var onEscape: (() -> Void)?
    var onEarlier: (() -> Void)?
    var onLater: (() -> Void)?
    /// Returns whether it took the Tab (a model was switched).
    var onTab: (() -> Bool)?
    var onInsert: (() -> Bool)?
    var onCopy: (() -> Bool)?
    var onFocus: ((Bool) -> Void)?
    var onHeight: ((CGFloat) -> Void)?
    var placeholder = "" { didSet { needsDisplay = true } }

    /// Typing has steps of its own. In the window's they would lie on top of
    /// the ones for the page, and outlive the words they are about.
    private let typing = UndoManager()

    override var undoManager: UndoManager? { typing }

    /// Set from outside, when a question is sent or an earlier one comes back.
    /// The steps are about words that aren't there any more.
    override var string: String { didSet { typing.removeAllActions() } }

    override var acceptsFirstResponder: Bool { isEditable }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocus?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36, 76: // Return, Enter
            if hasMarkedText() { return super.keyDown(with: event) }
            if flags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil) } else { onSend?() }
        case 53: // Esc
            if hasMarkedText() { return super.keyDown(with: event) }
            onEscape?()
        case 48: // Tab
            // With nothing to switch, Tab goes on to the next control, so the
            // answer's buttons can be reached from the keyboard.
            if onTab?() != true { window?.selectNextKeyView(self) }
        case 126 where string.isEmpty && flags.isDisjoint(with: [.command, .option, .control, .shift]):
            onEarlier?()
        case 125 where string.isEmpty && flags.isDisjoint(with: [.command, .option, .control, .shift]):
            onLater?()
        case 47 where flags.contains(.command): // ⌘.
            onEscape?()
        default:
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘. does not reach keyDown: the menu or the window sees it first.
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "." {
            onEscape?()
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘↩ puts a finished answer in the note; ⇧⌘C copies it.
        if flags == .command, event.keyCode == 36 || event.keyCode == 76, onInsert?() == true { return true }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c", onCopy?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    // MARK: - Undo

    /// With no typing left to take back, ⌘Z is about the window's last step.
    private func steps(_ has: KeyPath<UndoManager, Bool>) -> UndoManager? {
        [isEditable ? typing : nil, window?.undoManager].compactMap(\.self).first { $0[keyPath: has] }
    }

    @objc func undo(_ sender: Any?) { steps(\.canUndo)?.undo() }
    @objc func redo(_ sender: Any?) { steps(\.canRedo)?.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let isUndo = item.action == #selector(undo(_:))
        guard isUndo || item.action == #selector(redo(_:)) else { return super.validateUserInterfaceItem(item) }
        let steps = steps(isUndo ? \.canUndo : \.canRedo)
        (item as? NSMenuItem)?.title = (isUndo ? steps?.undoMenuItemTitle : steps?.redoMenuItemTitle) ?? (isUndo ? "Undo" : "Redo")
        return steps != nil
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool { validateUserInterfaceItem(item) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let inset = textContainerInset
        let padding = textContainer?.lineFragmentPadding ?? 0
        // On the line the first word will be on.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? Self.font, .foregroundColor: ContextTheme.color(.tertiary), .paragraphStyle: defaultParagraphStyle ?? NSParagraphStyle.default,
        ]
        (placeholder as NSString).draw(at: NSPoint(x: inset.width + padding, y: inset.height), withAttributes: attributes)
    }

    /// As high as the words, which stand at the foot of their line, and two
    /// points wide.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        super.drawInsertionPoint(in: Self.caret(in: rect), color: color, turnedOn: flag)
    }

    static func caret(in line: NSRect) -> NSRect {
        let height = min(line.height, 20)
        return NSRect(x: line.minX, y: line.maxY - height, width: CanvasTypography.caretWidth, height: height)
    }

    /// AppKit asks for the caret's place as one point wide when it blinks or
    /// moves. Only so much of it would be drawn then, and the rest of an old
    /// one would stay.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(Self.withCaret(rect), avoidAdditionalLayout: flag)
    }

    static func withCaret(_ rect: NSRect) -> NSRect {
        guard rect.width > 0, rect.width < CanvasTypography.caretWidth else { return rect }
        return NSRect(x: rect.minX, y: rect.minY, width: CanvasTypography.caretWidth, height: rect.height)
    }

    /// Lines the words take at the current width, at least one.
    func measure() {
        guard let layout = layoutManager, let container = textContainer else { return }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        let lines = max(1, min(Self.maxLines, Int((used / Self.lineHeight).rounded(.up))))
        onHeight?(CGFloat(lines) * Self.lineHeight)
    }

    override func didChangeText() {
        super.didChangeText()
        measure()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        measure()
    }
}

/// Puts the box's own text view into SwiftUI. The view is made once, with the
/// box, so it can take the keyboard the moment ⌘J is pressed.
struct PromptFieldView: NSViewRepresentable {
    let box: PromptBox

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.documentView = box.field
        box.field.autoresizingMask = [.width]
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let field = box.field
        if field.string != box.words, !field.hasMarkedText() {
            field.string = box.words
            field.measure()
        }
        field.isEditable = !box.isWorking
        field.placeholder = box.placeholder
    }
}
