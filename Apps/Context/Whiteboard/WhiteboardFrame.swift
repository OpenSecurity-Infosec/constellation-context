import AppKit
import InkCore

/// A board as the app shows it: the drawing, the small tool bar, and one line
/// that only appears when something was refused or the board is not saved.
@MainActor
public final class WhiteboardContainerView: NSView {
    public let boardView: WhiteboardView
    public let bar = WhiteboardBarView()
    public let statusLabel = NSTextField(labelWithString: "")
    public let document: WhiteboardDocument?

    /// Where Tab goes after the last tool. The window's own order when nil.
    public var viewAfterBoard: NSView? {
        didSet { bar.toolButtons.last?.button.nextKeyView = viewAfterBoard }
    }

    private var refusal: String?

    public init(editor: BoardEditor, pasteboard: NSPasteboard, document: WhiteboardDocument? = nil) {
        boardView = WhiteboardView(editor: editor, pasteboard: pasteboard)
        self.document = document
        super.init(frame: .zero)
        statusLabel.drawsBackground = true
        statusLabel.backgroundColor = .controlBackgroundColor
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.alignment = .center
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.isHidden = true
        [boardView, bar, statusLabel].forEach(addSubview)

        var previous: NSView = boardView
        for entry in bar.toolButtons {
            previous.nextKeyView = entry.button
            previous = entry.button
        }
        bar.onToolSelected = { [weak self] tool in
            guard let self else { return }
            // A text being typed is kept before the tool changes.
            boardView.commitTextField()
            boardView.send(.key(.tool(tool)))
        }
        boardView.onOutcome = { [weak self] outcome in self?.show(outcome) }
        boardView.onRefusal = { [weak self] sentence in
            self?.refusal = sentence
            self?.showStatus()
        }
        document?.onStateChange = { [weak self] _ in self?.showStatus() }
        document?.onJoin = { [weak self] outcome in self?.boardView.boardChanged(outcome) }
        updateBar()
    }

    public convenience init(document: WhiteboardDocument, pasteboard: NSPasteboard) {
        self.init(editor: document.editor, pasteboard: pasteboard, document: document)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func show(_ outcome: EditOutcome) {
        document?.markChanged()
        if !outcome.changedIDs.isEmpty, outcome.refusal == nil, refusal != nil {
            refusal = nil
            showStatus()
        }
        updateBar()
    }

    private func updateBar() {
        bar.update(tool: boardView.editor.tool, interacting: boardView.editor.isInteracting)
    }

    private func showStatus() {
        let sentence = refusal ?? (document?.state == .failed ? WhiteboardDocument.saveFailureSentence : nil)
        // A new try does not take the sentence away before it has worked.
        if sentence == nil, document?.state == .saving, !statusLabel.isHidden,
           statusLabel.stringValue == WhiteboardDocument.saveFailureSentence { return }
        statusLabel.isHidden = sentence == nil
        guard let sentence, statusLabel.stringValue != sentence || refusal != nil else { return }
        statusLabel.stringValue = sentence
        needsLayout = true
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: sentence, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Keeps what is being typed or dragged, and waits for the last save. When
    /// it answers false the board is not on disk: keep this view, or at least
    /// tell the user before letting go of it.
    public func close() async -> Bool {
        boardView.finishEditing()
        return await document?.close() ?? true
    }

    public override func layout() {
        super.layout()
        boardView.frame = bounds
        let size = bar.intrinsicContentSize
        // The window's own origin is at the bottom.
        bar.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: 18, width: size.width, height: size.height)
        let limit = max(bounds.width - 32, 1)
        let words = statusLabel.sizeThatFits(NSSize(width: limit, height: 60))
        let width = min(words.width + 20, limit)
        statusLabel.frame = NSRect(x: (bounds.width - width) / 2, y: bar.frame.maxY + 8, width: width, height: words.height + 8)
    }
}
