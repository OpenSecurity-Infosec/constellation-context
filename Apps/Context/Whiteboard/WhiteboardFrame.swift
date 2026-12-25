import AppKit
import InkCore

/// The frame around a board: the `WhiteboardView` full bleed, the small
/// tool bar at the bottom, and a one-sentence status line that only shows
/// when something was refused or a save failed. There is no other visible
/// control: no zoom percentage, no colour panel, no Share.
@MainActor
public final class WhiteboardContainerView: NSView {
    public let boardView: WhiteboardView
    public let bar = WhiteboardBarView()
    public let statusLabel: NSTextField

    public private(set) var document: WhiteboardDocument?

    public init(editor: BoardEditor, pasteboard: NSPasteboard = .general,
                document: WhiteboardDocument? = nil) {
        boardView = WhiteboardView(editor: editor, pasteboard: pasteboard)
        statusLabel = NSTextField(labelWithString: "")
        super.init(frame: .zero)
        configure(document: document)
    }

    public convenience init(document: WhiteboardDocument, pasteboard: NSPasteboard = .general) {
        self.init(editor: document.editor, pasteboard: pasteboard, document: document)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure(document: WhiteboardDocument?) {
        self.document = document
        addSubview(boardView)
        addSubview(bar)
        statusLabel.isEditable = false
        statusLabel.isSelectable = false
        statusLabel.isBordered = false
        statusLabel.drawsBackground = true
        statusLabel.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.92)
        statusLabel.textColor = .labelColor
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 2
        statusLabel.setAccessibilityLabel("Board status")
        statusLabel.isHidden = true
        addSubview(statusLabel)

        bar.onToolSelected = { [weak self] tool in
            guard let self else { return }
            self.boardView.send(.key(.tool(tool)))
        }
        boardView.onOutcome = { [weak self] outcome in
            guard let self else { return }
            if !outcome.changedIDs.isEmpty {
                self.document?.markChanged()
                if outcome.refusal == nil { self.hideStatus() }
            }
            self.bar.update(tool: self.boardView.editor.tool,
                            interacting: self.boardView.editor.isInteracting,
                            reduceMotion: self.boardView.reduceMotion)
        }
        boardView.onRefusal = { [weak self] sentence in
            self?.showStatus(sentence)
        }
        document?.onSaveError = { [weak self] sentence in
            guard let self, let sentence else {
                self?.hideStatus()
                return
            }
            self.showStatus(sentence)
        }
        bar.update(tool: boardView.editor.tool, interacting: false,
                   reduceMotion: boardView.reduceMotion)
    }

    public func showStatus(_ sentence: String) {
        statusLabel.stringValue = sentence
        statusLabel.isHidden = false
        setAccessibilityLabel(sentence)
        needsLayout = true
    }

    public func hideStatus() {
        statusLabel.isHidden = true
        setAccessibilityLabel(nil)
        needsLayout = true
    }

    /// Commits any text being typed and flushes the save.
    public func close() async {
        if boardView.isEditingText { boardView.commitTextField() }
        await document?.close()
    }

    public override func layout() {
        super.layout()
        boardView.frame = bounds
        let barSize = bar.intrinsicContentSize
        bar.frame = NSRect(
            x: (bounds.width - barSize.width) / 2,
            y: 12,
            width: barSize.width,
            height: barSize.height
        )
        if !statusLabel.isHidden {
            statusLabel.sizeToFit()
            let width = min(statusLabel.frame.width + 20, bounds.width - 32)
            statusLabel.frame = NSRect(
                x: (bounds.width - width) / 2,
                y: bar.frame.maxY + 8,
                width: width,
                height: min(statusLabel.frame.height, 44) + 8
            )
        }
    }
}
