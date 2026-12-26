import AppKit
import ContextDomain
import InkCore

/// The one small bar floating at the foot of the board: the seven tools of the
/// screen, drawn as the screen draws them. Diamond and Line have keys only, and
/// there is no zoom readout, colour panel or Share button here. The bar steps
/// aside while a shape is being drawn or dragged (the design guide: nothing
/// but the work while the pointer is down) and is back when it ends.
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

    static let size = NSSize(width: 330, height: 46)
    static let buttonSize: CGFloat = 34
    static let pitch: CGFloat = 44
    static let inset: CGFloat = 15

    private static let tools: [(BoardTool, String, WhiteboardToolIcon)] = [
        (.select, "Select", .select),
        (.rectangle, "Rectangle", .rectangle),
        (.ellipse, "Ellipse", .ellipse),
        (.arrow, "Arrow", .arrow),
        (.draw, "Draw", .draw),
        (.text, "Text", .text),
        (.image, "Image", .image),
    ]

    private var themeWatch: WhiteboardThemeWatch?

    public init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = CtxMetrics.panelRadius
        buildButtons()
        themeWatch = WhiteboardThemeWatch { [weak self] in self?.restyle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override var isFlipped: Bool { true }

    private func buildButtons() {
        for (tool, title, icon) in Self.tools {
            let button = WhiteboardToolButton(icon: icon)
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setAccessibilityIdentifier("whiteboard.tool.\(tool.rawValue)")
            button.tag = toolButtons.count
            button.target = self
            button.action = #selector(pressTool(_:))
            addSubview(button)
            toolButtons.append(ToolButton(tool: tool, title: title, symbol: icon.name, button: button))
        }
    }

    @objc private func pressTool(_ sender: NSButton) {
        guard toolButtons.indices.contains(sender.tag) else { return }
        onToolSelected?(toolButtons[sender.tag].tool)
    }

    private func restyle() {
        needsDisplay = true
        toolButtons.forEach { $0.button.needsDisplay = true }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// The panel with its 1 point line, in the theme in use.
    public override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: CtxMetrics.panelRadius, yRadius: CtxMetrics.panelRadius)
        ContextTheme.color(.panel).setFill()
        path.fill()
        ContextTheme.color(.faint).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    /// Shows the current tool as selected and steps aside while drawing.
    public func update(tool: BoardTool, interacting: Bool) {
        for entry in toolButtons {
            let selected = entry.tool == tool
            (entry.button as? WhiteboardToolButton)?.isChosen = selected
            entry.button.setAccessibilityValue(selected ? "selected" : nil)
        }
        let alpha: CGFloat = interacting ? 0 : 1
        guard alphaValue != alpha else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = alpha
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                animator().alphaValue = alpha
            }
        }
    }

    public override func layout() {
        super.layout()
        for (index, entry) in toolButtons.enumerated() {
            entry.button.frame = NSRect(
                x: Self.inset + CGFloat(index) * Self.pitch, y: (bounds.height - Self.buttonSize) / 2,
                width: Self.buttonSize, height: Self.buttonSize)
        }
    }

    public override var intrinsicContentSize: NSSize { Self.size }

    /// The button for a tool, for tests and the pilot.
    public func button(for tool: BoardTool) -> NSButton? {
        toolButtons.first { $0.tool == tool }?.button
    }
}

/// The tools' sketched icons on the screen's 16 by 16 grid, round caps, drawn
/// at 18 points.
enum WhiteboardToolIcon {
    case select, rectangle, ellipse, arrow, draw, text, image

    var name: String {
        switch self {
        case .select: "select"
        case .rectangle: "rectangle"
        case .ellipse: "ellipse"
        case .arrow: "arrow"
        case .draw: "draw"
        case .text: "text"
        case .image: "image"
        }
    }

    func path() -> NSBezierPath {
        let p = NSBezierPath()
        func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
        switch self {
        case .select:
            p.move(to: at(4, 2)); p.line(to: at(12, 9)); p.line(to: at(8, 9.5)); p.line(to: at(6, 13)); p.close()
        case .rectangle:
            p.move(to: at(3, 3.5)); p.line(to: at(13, 3.5)); p.line(to: at(13, 12.5)); p.line(to: at(3, 12.5)); p.close()
        case .ellipse:
            p.move(to: at(8, 3))
            p.curve(to: at(8, 13), controlPoint1: at(15, 3), controlPoint2: at(15, 13))
            p.curve(to: at(8, 3), controlPoint1: at(1, 13), controlPoint2: at(1, 3))
        case .arrow:
            p.move(to: at(2.5, 13)); p.line(to: at(13, 3))
            p.move(to: at(8, 3)); p.line(to: at(13, 3)); p.line(to: at(13, 8))
        case .draw:
            p.move(to: at(3, 13)); p.line(to: at(4, 9.5)); p.line(to: at(11, 2.5)); p.line(to: at(13.5, 5)); p.line(to: at(6.5, 12)); p.close()
        case .text:
            p.move(to: at(3, 4)); p.line(to: at(13, 4))
            p.move(to: at(8, 4)); p.line(to: at(8, 13))
        case .image:
            p.move(to: at(2.5, 3)); p.line(to: at(13.5, 3)); p.line(to: at(13.5, 13)); p.line(to: at(2.5, 13)); p.close()
            p.move(to: at(3, 11)); p.line(to: at(6, 8)); p.line(to: at(8.5, 10.5)); p.line(to: at(10.5, 8)); p.line(to: at(13, 11))
        }
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }
}

/// A square tool: nothing but the icon, and the accent fill with a dark icon
/// while it is the chosen tool. A real button, so the keyboard and VoiceOver
/// reach it.
@MainActor
final class WhiteboardToolButton: NSButton {
    let icon: WhiteboardToolIcon
    var isChosen = false { didSet { if isChosen != oldValue { needsDisplay = true } } }
    private var isOver = false { didSet { needsDisplay = true } }

    init(icon: WhiteboardToolIcon) {
        self.icon = icon
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryPushIn)
        focusRingType = .exterior
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    private var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds, xRadius: CtxMetrics.tileRadius, yRadius: CtxMetrics.tileRadius)
    }

    override func drawFocusRingMask() { shape.fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        if isChosen {
            ContextTheme.color(.accent).setFill()
            shape.fill()
        } else if isOver {
            ContextTheme.color(.panelRaised).setFill()
            shape.fill()
        }
        let side = CtxMetrics.tileIcon
        let scale = side / 16
        let path = icon.path()
        var move = AffineTransform(translationByX: (bounds.width - side) / 2, byY: (bounds.height - side) / 2)
        move.scale(scale)
        path.transform(using: move)
        path.lineWidth = 1.4 * scale
        (isChosen ? ContextTheme.color(.deep) : ContextTheme.color(.text)).setStroke()
        path.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isOver = true }
    override func mouseExited(with event: NSEvent) { isOver = false }
}
