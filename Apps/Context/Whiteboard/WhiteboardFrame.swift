import AppKit
import InkCore

/// A board as the app shows it: the drawing, the small tool bar, and one line
/// that only appears when something was refused or the board is not saved.
@MainActor
public final class WhiteboardContainerView: NSView {
    public let boardView: WhiteboardView
    public let bar = WhiteboardBarView()
    /// A clear layer over the board and under the bar, the same size and the
    /// same way up as the board, for what is drawn above the shapes: a lasso,
    /// other people's cursors. Nothing is in it yet and it never takes a click.
    public let overlay = WhiteboardOverlayView()
    public let statusLabel = NSTextField(labelWithString: "")
    /// Only there while the board cannot be saved in its own file.
    public let copyButton = NSButton(title: "Save a Copy", target: nil, action: nil)
    public let document: WhiteboardDocument?

    /// Where Tab goes after the last tool. The window's own order when nil.
    public var viewAfterBoard: NSView? {
        didSet { copyButton.nextKeyView = viewAfterBoard }
    }

    /// Said all the time on a board that can't be changed.
    private var onlyToLook: String?
    private var refusal: String?
    private var trouble: String?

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
        copyButton.isHidden = true
        copyButton.bezelStyle = .push
        copyButton.target = self
        copyButton.action = #selector(saveCopy)
        [boardView, overlay, bar, statusLabel, copyButton].forEach(addSubview)

        var previous: NSView = boardView
        for entry in bar.toolButtons {
            previous.nextKeyView = entry.button
            previous = entry.button
        }
        previous.nextKeyView = copyButton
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
        document?.beforeJoin = { [weak self] in await self?.boardView.painter.prepare($0) }
        document?.onJoin = { [weak self] outcome in self?.boardView.boardChanged(outcome) }
        updateBar()
    }

    public convenience init(document: WhiteboardDocument, pasteboard: NSPasteboard) {
        self.init(editor: document.editor, pasteboard: pasteboard, document: document)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The board can be looked at, moved and copied from, but not changed.
    public func showOnly(because sentence: String) {
        boardView.isReadOnly = true
        bar.isHidden = true
        onlyToLook = sentence
        showStatus()
    }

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

    @objc private func saveCopy() {
        boardView.finishEditing()
        Task { await document?.saveCopy() }
    }

    private func showStatus() {
        // A new try does not take the sentence away before it has worked.
        switch document?.state {
        case .failed: trouble = WhiteboardDocument.saveFailureSentence
        case .stuck: trouble = WhiteboardDocument.stuckSentence
        case .saved, nil: trouble = nil
        case .unsaved, .saving: break
        }
        copyButton.isHidden = trouble != WhiteboardDocument.stuckSentence
        let sentence = refusal ?? trouble ?? onlyToLook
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

    /// What the bar, or what is said there, takes of the board's foot.
    var footHeight: CGFloat { [bar, statusLabel, copyButton].filter { !$0.isHidden }.map(\.frame.maxY).max() ?? 0 }

    public override func layout() {
        super.layout()
        boardView.frame = bounds
        overlay.frame = bounds
        let size = bar.intrinsicContentSize
        // The window's own origin is at the bottom. 24 clear of the foot.
        bar.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: 24, width: size.width, height: size.height)
        let limit = max(bounds.width - 32, 1)
        let words = statusLabel.sizeThatFits(NSSize(width: limit, height: 60))
        let width = min(words.width + 20, limit)
        statusLabel.frame = NSRect(x: (bounds.width - width) / 2, y: bar.isHidden ? 24 : bar.frame.maxY + 8, width: width, height: words.height + 8)
        copyButton.sizeToFit()
        copyButton.setFrameOrigin(NSPoint(x: ((bounds.width - copyButton.frame.width) / 2).rounded(), y: statusLabel.frame.maxY + 6))
    }
}

/// The clear layer over a board. It has the board's own coordinates (the top
/// left is 0, 0, in points of the view), so a later card can put a layer or a
/// view in it and place it with `WhiteboardView.viewRect(_:)`.
@MainActor
public final class WhiteboardOverlayView: NSView {
    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { false }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func isAccessibilityElement() -> Bool { false }
}
