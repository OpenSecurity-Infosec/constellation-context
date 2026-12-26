import AppKit
import SwiftUI

/// Zen canvas metrics. The canvas is text only; chrome lives in thin
/// hover bands at the top and bottom edges and never overlaps the text.
enum ZenMetrics {
    /// Space around the text, inside the page. The page itself starts below
    /// the header (`belowHeader`), so text never runs under its controls.
    static let textInset = NSSize(width: 32, height: 16)
    /// More space after the last line, so it clears the note-position dots.
    static let textBottomExtra: CGFloat = 28
    /// Lines scrolling out at the top dissolve over this distance. No more
    /// than the top inset, so a page at rest is never dimmed.
    static let headerFade: CGFloat = 16
    /// Height of the header row: the tiles (34 high) start 18 from the top.
    /// The page starts below it.
    static let headerHeight: CGFloat = 52
    /// Pointer within this distance of the top edge reveals the header.
    static let headerBand: CGFloat = 44
    /// Once revealed, the header stays until the pointer is this far from
    /// the top edge. The gap between the bands stops flicker at the edge.
    static let headerExitBand: CGFloat = 56
    /// Pointer within this distance of the bottom edge reveals the footer.
    static let footerBand: CGFloat = 40
    /// Once revealed, the footer stays until the pointer retreats this far.
    static let footerExitBand: CGFloat = 52
    /// How long the note-position dots stay after switching notes.
    static let positionFlash: Duration = .milliseconds(1200)
}

/// What chrome is visible right now. One rule for every group: nothing
/// but the text at rest; the pointer near the top edge or the bottom
/// edge reveals the matching group; it stays while the pointer is on it
/// (with hysteresis past the band edge, so it cannot flicker) and goes
/// when the pointer leaves or typing starts. The header also stays
/// while a keyboard user has focus on one of its controls
/// (`setKeyboardPinned`), so Full Keyboard Access can reach controls
/// that are not drawn. The traffic lights are window buttons, not
/// chrome: they always show.
@MainActor
final class ZenChrome: ObservableObject {
    @Published private(set) var header = false
    @Published private(set) var footer = false
    @Published private(set) var positionFlash = false
    private var flashTask: Task<Void, Never>?
    private var pointerHeader = false
    private var keyboardPinned = false
    /// What "What the AI gets" shows; non-nil while its popover is open.
    @Published var aiGets: AIGets?
    /// Whether the small panel under the more tile is open. It keeps the header drawn.
    @Published var morePanel = false { didSet { refreshHeader() } }
    /// The Share tile's view, so the share picker can anchor to it.
    let shareAnchor = ViewBox()

    /// `point` is measured from the top-left of the canvas; nil means the
    /// pointer left the window.
    func pointer(_ point: CGPoint?, height: CGFloat) {
        guard let point else {
            pointerHeader = false
            if footer { footer = false }
            refreshHeader()
            return
        }
        pointerHeader = pointerHeader
            ? point.y <= ZenMetrics.headerExitBand
            : point.y <= ZenMetrics.headerBand
        let nearBottom = footer
            ? point.y >= height - ZenMetrics.footerExitBand
            : point.y >= height - ZenMetrics.footerBand
        if footer != nearBottom { footer = nearBottom }
        refreshHeader()
    }

    /// Typing hides the pointer-revealed chrome until the pointer moves
    /// again. A header pinned by keyboard focus stays: hiding it would
    /// strand the focus on an invisible control.
    func typing() {
        pointerHeader = false
        if footer { footer = false }
        refreshHeader()
    }

    /// Pins or unpins the header for a keyboard user (VoiceOver / Full
    /// Keyboard Access) while focus is on one of its controls.
    func setKeyboardPinned(_ pinned: Bool) {
        keyboardPinned = pinned
        refreshHeader()
    }

    private func refreshHeader() {
        let visible = pointerHeader || keyboardPinned || morePanel
        guard header != visible else { return }
        header = visible
    }

    /// Briefly shows where this note sits among the pad's notes.
    func flashPosition() {
        positionFlash = true
        flashTask?.cancel()
        flashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: ZenMetrics.positionFlash)
            guard !Task.isCancelled else { return }
            self?.positionFlash = false
        }
    }

}

/// Window content view that reports the pointer to `ZenChrome`. The
/// tracking area's owner gets moves even while the text view is under the
/// pointer, so the bands work over the full-bleed editor.
@MainActor
final class ZenContainerView: NSView {
    var onPointer: ((CGPoint?, CGFloat) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { report(event) }
    override func mouseEntered(with event: NSEvent) { report(event) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil, bounds.height) }

    private func report(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Measure from the top so callers don't care about flipping.
        let fromTop = isFlipped ? p.y : bounds.height - p.y
        onPointer?(CGPoint(x: p.x, y: fromTop), bounds.height)
    }
}

/// A menu item that runs a closure. Lets one builder produce the same menu
/// for the menu bar, the canvas's context menu, and the header's ⋯ button.
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(
        _ title: String,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
        isOn: Bool = false,
        identifier: String? = nil,
        _ handler: @escaping @MainActor () -> Void
    ) {
        self.handler = handler
        super.init(title: title, action: #selector(fire(_:)), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
        state = isOn ? .on : .off
        if let identifier { setAccessibilityIdentifier(identifier) }
    }

    required init(coder: NSCoder) {
        fatalError("ActionMenuItem is built in code only")
    }

    @objc private func fire(_ sender: Any?) { handler() }

    /// A titled item holding a submenu.
    static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }
}

extension View {
    /// Keeps a scrolling page out of the header row, where the traffic lights
    /// always show, and fades its lines out at that edge instead of slicing them.
    func belowHeader() -> some View {
        overlay(alignment: .top) {
            LinearGradient(colors: [.ctxEditorBackground, .ctxEditorBackground.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: ZenMetrics.headerFade)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .clipped()
        .padding(.top, ZenMetrics.headerHeight)
    }
}
