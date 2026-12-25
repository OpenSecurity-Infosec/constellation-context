import AppKit
import InkCore

/// The one small bar at the bottom of the board: the seven tools of the
/// screen. Diamond and Line have keys only, and there is no zoom readout,
/// colour panel or Share button here. The bar steps aside while a shape
/// is being drawn or dragged.
@MainActor
public final class WhiteboardBarView: NSView {
    public struct ToolButton {
        public let tool: BoardTool
        public let title: String
        public let symbol: String
        public let button: NSButton
    }

    public private(set) var toolButtons: [ToolButton] = []
    /// Called when a tool button is pressed.
    public var onToolSelected: ((BoardTool) -> Void)?

    private static let tools: [(BoardTool, String, String)] = [
        (.select, "Select", "cursorarrow"),
        (.rectangle, "Rectangle", "rectangle"),
        (.ellipse, "Ellipse", "circle"),
        (.arrow, "Arrow", "arrow.up.right"),
        (.draw, "Draw", "scribble"),
        (.text, "Text", "textformat"),
        (.image, "Image", "photo"),
    ]

    public init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        buildButtons()
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func buildButtons() {
        for (tool, title, symbol) in Self.tools {
            let button = NSButton()
            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 8
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.contentTintColor = .labelColor
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setAccessibilityIdentifier("whiteboard.tool.\(tool.rawValue)")
            button.tag = toolButtons.count
            button.target = self
            button.action = #selector(pressTool(_:))
            addSubview(button)
            toolButtons.append(ToolButton(tool: tool, title: title, symbol: symbol, button: button))
        }
    }

    @objc private func pressTool(_ sender: NSButton) {
        guard toolButtons.indices.contains(sender.tag) else { return }
        onToolSelected?(toolButtons[sender.tag].tool)
    }

    private func updateAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (dark
            ? NSColor(srgbRed: 0.13, green: 0.14, blue: 0.21, alpha: 0.96)
            : NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.96)).cgColor
        layer?.borderColor = (dark
            ? NSColor(srgbRed: 0.29, green: 0.31, blue: 0.42, alpha: 1)
            : NSColor.secondaryLabelColor.withAlphaComponent(0.25)).cgColor
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    /// Shows the current tool as selected and steps aside while drawing.
    public func update(tool: BoardTool, interacting: Bool, reduceMotion: Bool) {
        for entry in toolButtons {
            let selected = entry.tool == tool
            entry.button.layer?.backgroundColor = selected
                ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
            entry.button.contentTintColor = selected ? .white : .labelColor
            entry.button.setAccessibilityValue(selected ? "selected" : nil)
        }
        let targetAlpha: CGFloat = interacting ? 0 : 1
        if reduceMotion || alphaValue == targetAlpha {
            alphaValue = targetAlpha
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                animator().alphaValue = targetAlpha
            }
        }
        isHidden = targetAlpha == 0 && reduceMotion
    }

    public override func layout() {
        super.layout()
        let buttonSize: CGFloat = 34
        let spacing: CGFloat = 6
        let totalWidth = CGFloat(toolButtons.count) * buttonSize
            + CGFloat(max(toolButtons.count - 1, 0)) * spacing
        var x = (bounds.width - totalWidth) / 2
        for entry in toolButtons {
            entry.button.frame = NSRect(x: x, y: (bounds.height - buttonSize) / 2,
                                        width: buttonSize, height: buttonSize)
            x += buttonSize + spacing
        }
    }

    public override var intrinsicContentSize: NSSize {
        let count = CGFloat(toolButtons.count)
        return NSSize(width: count * 34 + max(count - 1, 0) * 6 + 20, height: 46)
    }

    /// The button for a tool, for tests and the pilot.
    public func button(for tool: BoardTool) -> NSButton? {
        toolButtons.first { $0.tool == tool }?.button
    }
}
