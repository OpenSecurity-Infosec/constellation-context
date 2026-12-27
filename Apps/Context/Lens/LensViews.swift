import AppKit
import ContextAI
import ContextDomain
import SwiftUI

/// Lies over the page while a lens is held: the lens and, at the foot, the row
/// to choose one. Every other click goes on to the page.
@MainActor
final class LensOverlay: NSView {
    let glass = LensGlass()
    let bar: NSHostingView<LensBar>
    private let model: LensBarModel
    var onResize: (() -> Void)?

    init(frame: NSRect, model: LensBarModel) {
        self.model = model
        bar = NSHostingView(rootView: LensBar(model: model))
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        bar.sizingOptions = [.intrinsicContentSize]
        // The row stays in reach wherever the lens is held.
        addSubview(glass)
        addSubview(bar)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === self { return nil }
        // The words over the row, and its shadow, take no clicks.
        if let hit, hit === bar || hit.isDescendant(of: bar), let superview {
            let place = convert(point, from: superview), foot = bar.frame.maxY - LensBar.bleed
            guard place.y > foot - CtxMetrics.pillHeight, place.y < foot else { return glass.hitTest(place) }
        }
        return hit
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
        onResize?()
    }

    /// Room under the row, for what the page has at its foot.
    var foot: CGFloat = 0 { didSet { if foot != oldValue { needsLayout = true } } }

    /// 36 points from the window's lower edge, as on the board.
    override func layout() {
        super.layout()
        let room = max(120, min(600, bounds.width - 32))
        if model.room != room { model.room = room }
        let size = bar.fittingSize, width = min(size.width, bounds.width)
        let frame = NSRect(
            x: ((bounds.width - width) / 2).rounded(), y: (bounds.height - size.height + LensBar.bleed - 36 - foot).rounded(), width: width, height: size.height)
        if bar.frame != frame { bar.frame = frame }
    }
}

/// The lens: a frame that shows what lies under it another way. It is dragged
/// with the mouse and moved with the arrow keys, and it has the keyboard while
/// it is held.
@MainActor
final class LensGlass: NSView {
    static let radius: CGFloat = 16

    var onDrag: ((CGSize) -> Void)?
    /// Lines down, and steps to the right.
    var onArrow: ((_ x: Int, _ y: Int, _ isFar: Bool) -> Void)?
    var onNextLens: ((Int) -> Void)?
    var onAskAgain: (() -> Void)?
    var onClose: (() -> Void)?
    var spoken: () -> String = { "" }
    var name = ""

    private let pane = LensPane()
    private var grabbed: NSPoint?

    var drawing: ((NSRect) -> Void)? {
        get { pane.drawing }
        set { pane.drawing = newValue }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.5
        layer?.shadowRadius = 30
        layer?.shadowOffset = CGSize(width: 0, height: -24)
        pane.autoresizingMask = [.width, .height]
        addSubview(pane)
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    func redraw() { pane.needsDisplay = true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        pane.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        grabbed = event.locationInWindow
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = grabbed else { return }
        let now = event.locationInWindow
        grabbed = now
        NSCursor.closedHand.set()
        // The window counts up, the page down.
        onDrag?(CGSize(width: now.x - from.x, height: from.y - now.y))
    }

    override func mouseUp(with event: NSEvent) {
        grabbed = nil
        NSCursor.openHand.set()
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.isEmpty || flags == .shift else { return super.keyDown(with: event) }
        let isFar = flags == .shift
        switch event.keyCode {
        case 53: onClose?()
        case 123: onArrow?(-1, 0, isFar)
        case 124: onArrow?(1, 0, isFar)
        case 125: onArrow?(0, 1, isFar)
        case 126: onArrow?(0, -1, isFar)
        case 48: onNextLens?(isFar ? -1 : 1)
        case 36, 76: onAskAgain?()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityRoleDescription() -> String? { "lens" }
    override func accessibilityLabel() -> String? { "Lens, \(name)" }
    override func accessibilityValue() -> Any? { spoken() }
    override func accessibilityHelp() -> String? { "The arrow keys move it over the page, Tab chooses another lens, Escape puts it away. The page never changes." }
    override func accessibilityIdentifier() -> String { "lens.glass" }
    override func accessibilityChildren() -> [Any]? { [] }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: "Move down") { [weak self] in self?.onArrow?(0, 1, true); return true },
            NSAccessibilityCustomAction(name: "Move up") { [weak self] in self?.onArrow?(0, -1, true); return true },
            NSAccessibilityCustomAction(name: "Next lens") { [weak self] in self?.onNextLens?(1); return true },
            NSAccessibilityCustomAction(name: "Put the lens away") { [weak self] in self?.onClose?(); return true },
        ]
    }
}

/// What the lens is made of: it covers the page and draws the other way of it.
@MainActor
private final class LensPane: NSView {
    var drawing: ((NSRect) -> Void)?

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = LensGlass.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        drawing?(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
        ContextTheme.color(.accent).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: LensGlass.radius - 1, yRadius: LensGlass.radius - 1)
        edge.lineWidth = 2
        edge.stroke()
    }
}

/// What the row at the foot shows.
@MainActor @Observable
final class LensBarModel {
    var lenses: [Lens] = Lens.all
    var chosen: Lens = .client
    /// One line above the row: what the lens found, or why it shows nothing.
    var said = ""
    /// It went wrong, or something is missing.
    var isWarning = false
    /// How wide that line may be before it goes on in the next.
    var room: CGFloat = 600
    var choose: (Lens) -> Void = { _ in }
}

/// The lenses side by side, the one that is held lit. In a narrow window the
/// row gets smaller, and in a very narrow one it is one button that goes on
/// to the next lens.
struct LensBar: View {
    @Bindable var model: LensBarModel
    /// Room for the shadow, which the view would cut.
    static let bleed: CGFloat = 24

    var body: some View {
        VStack(spacing: 10) {
            if !model.said.isEmpty {
                Text(model.said)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(model.isWarning ? .text : .accent))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ctx(.window)))
                    .frame(width: model.room)
                    .accessibilityIdentifier("lens.said")
            }
            ViewThatFits(in: .horizontal) {
                pill(padding: nil)
                pill(padding: 8)
                next
            }
        }
        .padding(Self.bleed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lenses")
    }

    /// The widths of the board, or as wide as the words need.
    private static func width(_ lens: Lens) -> CGFloat? { ["client": 120, "source": 130, "changed": 130, "risky": 80][lens.id] }

    private func pill(padding: CGFloat?) -> some View {
        HStack(spacing: padding == nil ? 8 : 4) {
            ForEach(model.lenses) { lens in
                Button(lens.name) { model.choose(lens) }
                    .buttonStyle(LensChipStyle(isChosen: lens == model.chosen, width: padding == nil ? Self.width(lens) : nil, padding: padding ?? 14))
                    .help(lens.instruction)
                    .accessibilityLabel(lens.name)
                    .accessibilityHint(lens.instruction)
                    .accessibilityAddTraits(lens == model.chosen ? [.isSelected] : [])
                    .accessibilityIdentifier("lens.\(lens.id)")
            }
        }
        .fixedSize()
        .padding(.horizontal, padding == nil ? 16 : 12)
        .frame(height: CtxMetrics.pillHeight)
        .ctxPanel(radius: CtxMetrics.pillHeight / 2)
    }

    private var next: some View {
        Button(model.chosen.name) {
            guard let at = model.lenses.firstIndex(of: model.chosen) else { return }
            model.choose(model.lenses[(at + 1) % model.lenses.count])
        }
        .buttonStyle(LensChipStyle(isChosen: true, width: nil, padding: 14))
        .accessibilityHint("Goes on to the next lens")
        .padding(.horizontal, 12)
        .frame(height: CtxMetrics.pillHeight)
        .ctxPanel(radius: CtxMetrics.pillHeight / 2)
    }
}

/// As the board draws it: the held one light, the others with a line round them.
private struct LensChipStyle: ButtonStyle {
    var isChosen: Bool
    var width: CGFloat?
    var padding: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14))
            .lineLimit(1)
            .padding(.horizontal, width == nil ? padding : 0)
            .frame(width: width, height: CtxMetrics.button.height)
            .foregroundStyle(Color.ctx(isChosen ? .deep : .text))
            .background(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous).fill(isChosen ? Color.ctx(.text) : .clear))
            .overlay(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous).strokeBorder(Color.ctx(isChosen ? .text : .faint), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
            .ctxFocusRing(radius: CtxMetrics.buttonRadius)
    }
}
