import AppKit
import ContextDomain

/// Below the last line of a note that was made from other files: a thin line,
/// "Made from", and a link to each. It lies on the page and scrolls with it,
/// and is never in the text.
@MainActor
final class MadeFromRow: NSView {
    /// From the last line of text to the thin line.
    static let gap: CGFloat = 32
    private static let itemHeight: CGFloat = 22, lineStep: CGFloat = 30, firstTop: CGFloat = 12, between: CGFloat = 22

    private let label = NSTextField(labelWithString: "Made from")
    private(set) var buttons: [SourceButton] = []

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Made from")
        setAccessibilityIdentifier("overlay.madeFrom")
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ links: [SourceLink], open: @escaping (SourceLink) -> Void) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = links.map { SourceButton($0, open: open) }
        buttons.forEach(addSubview)
        label.font = .systemFont(ofSize: 13)
        label.textColor = ContextTheme.color(.secondary)
        label.setAccessibilityElement(false)
        needsDisplay = true
    }

    /// Puts the links side by side, on as many lines as they need, and says
    /// how tall that is.
    func arrange(width: CGFloat) -> CGFloat {
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: -2, y: Self.firstTop + (Self.itemHeight - label.frame.height) / 2))
        var x = label.frame.maxX + 18, y = Self.firstTop
        var isFirst = true
        for button in buttons {
            let wanted = ceil(button.fittingSize.width)
            if x + wanted > width, !isFirst || x + 80 > width {
                x = 0
                y += Self.lineStep
            }
            button.frame = NSRect(x: x, y: y, width: max(0, min(wanted, width - x)), height: Self.itemHeight)
            x = button.frame.maxX + Self.between
            isFirst = false
        }
        return y + Self.itemHeight
    }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.color(.line).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func accessibilityChildren() -> [Any]? { buttons }
}

/// A link to one source. A file that is gone keeps its name but is no link.
@MainActor
final class SourceButton: NSButton {
    let link: SourceLink
    private let open: (SourceLink) -> Void

    override var mouseDownCanMoveWindow: Bool { false }

    init(_ link: SourceLink, open: @escaping (SourceLink) -> Void) {
        self.link = link
        self.open = open
        super.init(frame: .zero)
        isBordered = false
        isEnabled = link.path != nil
        target = self
        action = #selector(press)
        let sign = link.kind == .note ? "doc.text" : VaultFileItem.sign(link.kind)
        image = NSImage(systemSymbolName: sign, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        imagePosition = .imageLeading
        imageHugsTitle = true
        contentTintColor = ContextTheme.color(.secondary)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        attributedTitle = NSAttributedString(string: " " + link.name, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .paragraphStyle: style,
            .foregroundColor: ContextTheme.color(isEnabled ? .accent : .secondary),
        ])
        cell?.lineBreakMode = .byTruncatingMiddle
        toolTip = isEnabled ? "Open \(link.name)" : "This file isn't in Context anymore"
        setAccessibilityLabel(isEnabled ? link.name : "\(link.name), not in Context anymore")
        setAccessibilityRole(.link)
        setAccessibilityIdentifier("overlay.source")
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func press() { open(link) }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}
