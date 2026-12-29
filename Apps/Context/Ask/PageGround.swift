import AppKit
import ContextAI
import InkCore
import SwiftUI

/// The pages of a PDF, to circle a part of one. A clear layer over the pane;
/// the loop is kept in points of the page it was begun on.
@MainActor
final class PageGround: AskGround, LassoSurface {
    private let layer = LassoLayer()
    private let place: PagePlace
    private let sizes: [CGSize]
    /// Makes the part ready. Nil outside the vault, where nothing is asked.
    private let maker: (() -> PageForAI)?
    /// What the person decided is on the disk before it is read. It stops when
    /// a note to the AI is typed but could not be saved.
    private let settle: () async throws -> Void
    private var page: Int
    private var making: Task<Void, Never>?
    weak var ask: AskCircle?

    init(_ place: PagePlace, sizes: [CGSize], settle: @escaping () async throws -> Void = {}, maker: (() -> PageForAI)?) {
        (self.place, self.sizes, self.settle, self.maker) = (place, sizes, settle, maker)
        page = place.number
        layer.onWindow = { [weak self] in self?.ask?.takeKeyboard() }
    }

    /// The PDF on the Library's canvas. Nil when something else is open.
    convenience init?(_ file: FileHost) {
        guard let pdf = file.pane?.pdf else { return nil }
        let marks = file.marks
        self.init(marks.pdf.place, sizes: pdf.sizes, settle: { try await marks.pdf.settle() }, maker: file.pages.map { pages in { pages } })
    }

    var container: NSView { layer }
    var surface: any LassoSurface { self }
    var under: NSView? { nil }
    var keyboardOwner: NSView? { nil }
    let saysTokens = true
    let invitation = "Draw round part of the page, or press Return to circle all of the page that you can see. Escape lets go."
    let lassoName = "Circle part of the page"
    let lassoHelp = "Drag to draw round it, or press Return to circle all of the page that you can see. Escape lets go."

    func begin() { place.ground = self }

    func close() {
        making?.cancel()
        if place.ground === self { place.ground = nil }
    }

    /// The file under it went.
    func onGone() { ask?.close() }

    /// The pages moved, and the loop with them.
    func moved() {
        for view in layer.subviews where view is LassoOverlay { view.needsDisplay = true }
        ask?.reposition()
    }

    // MARK: - Where

    private var size: CGSize { sizes.indices.contains(page - 1) ? sizes[page - 1] : .zero }

    var lassoZoom: Double { place.scale }

    func lassoPoint(_ event: NSEvent, isFirst: Bool) -> Point2D? {
        let point = layer.convert(event.locationInWindow, from: nil)
        if isFirst { page = place.page(at: point.y) }
        guard let frame = place.frame(ofPage: page), place.scale > 0 else { return nil }
        return Point2D(x: (point.x - frame.minX) / place.scale, y: (point.y - frame.minY) / place.scale)
    }

    func lassoPlace(_ point: Point2D) -> CGPoint {
        let frame = place.frame(ofPage: page) ?? .zero
        return CGPoint(x: frame.minX + point.x * place.scale, y: frame.minY + point.y * place.scale)
    }

    func frame(of lasso: Lasso) -> NSRect {
        let from = lassoPlace(Point2D(x: lasso.box.minX, y: lasso.box.minY)), to = lassoPlace(Point2D(x: lasso.box.maxX, y: lasso.box.maxY))
        return NSRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y)
    }

    func things(round lasso: Lasso) -> (circled: [NSRect], others: [NSRect]) { ([], []) }
    /// The pane begins a little above the feet of the header's tiles, and the
    /// page's number stands at its foot.
    let head: CGFloat = 12
    let foot: CGFloat = 54

    /// Scrolling and zooming go on to the pages.
    func lassoScroll(_ event: NSEvent) { layer.scrollViewBelow()?.scrollWheel(with: event) }
    func lassoMagnify(_ event: NSEvent) {}

    var selected: Lasso? { nil }

    var seen: Lasso? {
        page = place.number
        guard let frame = place.frame(ofPage: page), place.scale > 0 else { return nil }
        let rect = frame.intersection(layer.bounds)
        guard !rect.isNull else { return nil }
        return AskCircle.loop(round: Rect2D(
            x: (rect.minX - frame.minX) / place.scale, y: (rect.minY - frame.minY) / place.scale,
            width: rect.width / place.scale, height: rect.height / place.scale), room: 0)
    }

    // MARK: - What goes

    func prepare(_ lasso: Lasso, _ done: @escaping @MainActor (AskPart, String) -> Void) {
        making?.cancel()
        making = Task { [weak self] in
            guard let self else { return }
            var part = AskPart(what: "PDF")
            do { part = try await partToSend(lasso) } catch let stop as AskStop { part.told = stop.sentence } catch {
                part.told = "Context can’t make this part ready. Try again."
            }
            guard !Task.isCancelled else { return }
            done(part, part.isEmpty ? "" : part.words == nil ? "No words in it." : "Plus its words.")
        }
    }

    func partToSend(_ lasso: Lasso) async throws -> AskPart {
        guard let maker else { throw AskStop(PagePermit.Refusal.elsewhere) }
        let page = page, size = size
        try await settle()
        return try await maker().circled(lasso, onPage: page, of: size)
    }

    /// A PDF is only read.
    var canDraw: Bool { false }
    func draw(_ text: String) -> String? { nil }
}

/// Takes the pointer only through what is put on it.
final class LassoLayer: NSView {
    var onWindow: () -> Void = {}

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // The pane takes the keyboard when it is made or changes, so after that.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onWindow() } }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        for view in subviews where view is LassoOverlay { view.frame = bounds }
    }

    /// The pages' own scroll view, which is somewhere under this layer.
    func scrollViewBelow() -> NSScrollView? {
        guard let window, let all = window.contentView else { return nil }
        let middle = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        func find(_ view: NSView) -> NSScrollView? {
            guard view !== self, view.convert(view.bounds, to: nil).contains(middle) else { return nil }
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return find(all)
    }
}

/// Puts the layer over the pane.
struct LassoLayerView: NSViewRepresentable {
    let ground: PageGround

    func makeNSView(context: Context) -> NSView { ground.container }
    func updateNSView(_ view: NSView, context: Context) {}
}
