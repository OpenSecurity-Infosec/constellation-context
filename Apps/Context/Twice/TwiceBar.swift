import AppKit
import ContextDomain
import SwiftUI

@MainActor @Observable
final class TwiceBarModel {
    var question = ""
    var rest = ""
    var button = ""
    /// As it is drawn on the button, and as it is said.
    var key = ""
    var spokenKey = ""
    var take: () -> Void = {}
    var refuse: () -> Void = {}
}

/// The one line at the foot of the page: what was seen, no, and yes with its
/// key. In a narrow window it says less.
struct TwiceBar: View {
    @Bindable var model: TwiceBarModel
    /// Room for the shadow, which the view would cut.
    static let bleed: CGFloat = 24

    var body: some View {
        ViewThatFits(in: .horizontal) {
            pill(hasQuestion: true, hasRest: true)
            pill(hasQuestion: true, hasRest: false)
            pill(hasQuestion: false, hasRest: false)
        }
        .padding(Self.bleed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.question)
    }

    private func pill(hasQuestion: Bool, hasRest: Bool) -> some View {
        HStack(spacing: 8) {
            if hasQuestion {
                Text(model.question).font(.system(size: 15)).foregroundStyle(Color.ctx(.text))
                    .padding(.trailing, hasRest && !model.rest.isEmpty ? 4 : 14)
                    .accessibilityIdentifier("twice.question")
            }
            if hasRest, !model.rest.isEmpty {
                Text(model.rest).font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary))
                    .padding(.trailing, 14)
                    .accessibilityIdentifier("twice.rest")
            }
            Button("Not now") { model.refuse() }
                .buttonStyle(.ctxOutline)
                .help("Leave the rest as it is (Esc)")
                .accessibilityIdentifier("twice.refuse")
            Button { model.take() } label: { Text(model.button + (model.key.isEmpty ? "" : " \(model.key)")) }
                .buttonStyle(.ctxPrimary)
                .help("Undo takes all of it back at once")
                .accessibilityLabel(model.button)
                .accessibilityHint(model.spokenKey)
                .accessibilityIdentifier("twice.take")
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, hasQuestion ? 24 : 10).padding(.trailing, 10)
        .frame(height: CtxMetrics.pillHeight)
        .ctxPanel(radius: CtxMetrics.pillHeight / 2)
    }
}

/// Lies over the page while an offer waits, for its bar. Every click beside
/// the bar goes on to the page.
@MainActor
final class TwiceOverlay: NSView {
    let bar: NSHostingView<TwiceBar>

    init(frame: NSRect, model: TwiceBarModel) {
        bar = NSHostingView(rootView: TwiceBar(model: model))
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        bar.sizingOptions = [.intrinsicContentSize]
        addSubview(bar)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    override var isFlipped: Bool { true }

    /// The room for the shadow takes no clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, pill.contains(convert(point, from: superview)) else { return nil }
        let hit = super.hitTest(point)
        return hit === self ? bar : hit
    }

    /// The bar without the room around it.
    var pill: NSRect { bar.frame.insetBy(dx: TwiceBar.bleed, dy: TwiceBar.bleed) }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    /// How far the bar stands above the lower edge.
    var lift: CGFloat = 36 { didSet { if lift != oldValue { needsLayout = true } } }

    override func layout() {
        super.layout()
        let size = bar.fittingSize, width = min(size.width, bounds.width)
        let frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: (bounds.height - size.height + TwiceBar.bleed - lift).rounded(), width: width, height: size.height)
        if bar.frame != frame { bar.frame = frame }
    }
}
