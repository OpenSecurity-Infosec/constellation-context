import AppKit
import InkCore

/// Typing on the board: a real text field over the shape, so input methods and
/// spelling work. It grows with its words and stays in place while the board is
/// panned or zoomed.
extension WhiteboardView: NSTextViewDelegate {
    func showTextEditor() {
        guard let id = editor.editingTextID, let text = editor.element(id: id)?.asText else { return }
        textEditorView?.removeFromSuperview()
        let field = WhiteboardTextView()
        field.isRichText = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.setAccessibilityLabel("Text on the board")
        field.string = editor.editingWords
        field.onEscape = { [weak self] in self?.cancelTextField() }
        painter.isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = painter.color(text.strokeColor).flatMap(NSColor.init(cgColor:)) ?? .labelColor
        field.textColor = color
        field.insertionPointColor = color
        field.alignment = text.textAlign == .center ? .center : text.textAlign == .right ? .right : .left
        field.delegate = self
        typingUndo.removeAllActions()
        addSubview(field)
        textEditorView = field
        layoutTextEditor()
        window?.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
    }

    /// The field as large as its words, where the text will be.
    func layoutTextEditor() {
        guard let field = textEditorView, let id = editor.editingTextID, let text = editor.element(id: id)?.asText else { return }
        let zoom = editor.camera.zoom
        let font = painter.font(for: text, scale: zoom)
        if field.font != font { field.font = font }
        let width = editor.editingWidth.map { $0 * zoom }
        let words = field.string.isEmpty || field.string.hasSuffix("\n") ? field.string + " " : field.string
        let size = (words as NSString).boundingRect(
            with: NSSize(width: width ?? 1e6, height: 1e6), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]).size
        // Room for the insertion point after the last letter.
        let full = NSSize(width: ceil(width ?? size.width + font.pointSize), height: ceil(size.height))
        let place = viewRect(CanvasElement.text(text).box)
        let x = switch text.textAlign {
        case .left: place.minX
        case .center: place.midX - full.width / 2
        case .right: place.maxX - full.width
        }
        let y = text.verticalAlign == .middle && text.containerId != nil ? place.midY - full.height / 2 : place.minY
        field.frame = NSRect(origin: NSPoint(x: x, y: y), size: full)
    }

    public func textDidChange(_ notification: Notification) { layoutTextEditor() }

    public func undoManager(for view: NSTextView) -> UndoManager? { typingUndo }

    public func textDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSView === textEditorView else { return }
        // The keyboard has gone somewhere else already; leave it there.
        commitTextField(takingFocus: false)
    }

    public func commitTextField() { commitTextField(takingFocus: true) }

    private func commitTextField(takingFocus: Bool) {
        guard let field = textEditorView, let id = editor.editingTextID else { return }
        let words = field.string
        remove(field, takingFocus: takingFocus)
        applyOutcome(editor.commitText(id: id, text: words))
    }

    public func cancelTextField() {
        guard let field = textEditorView else { return }
        remove(field, takingFocus: true)
        editor.cancelText()
        var outcome = EditOutcome()
        outcome.toolChanged = true
        applyOutcome(outcome)
    }

    private func remove(_ field: WhiteboardTextView, takingFocus: Bool) {
        textEditorView = nil
        field.delegate = nil
        if takingFocus, window?.firstResponder === field { window?.makeFirstResponder(self) }
        field.removeFromSuperview()
    }
}

/// The text field on the board. Escape gives up; losing focus keeps the words.
/// While it is up no key reaches the tools.
@MainActor
public final class WhiteboardTextView: NSTextView {
    var onEscape: (() -> Void)?

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, !hasMarkedText() { onEscape?() } else { super.keyDown(with: event) }
    }
}
