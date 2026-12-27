import AppKit
import ContextAI
import InkCore

/// The layer a loop is drawn on, over a board or a page and under the ask card. While
/// the loop is being drawn it takes the pointer; once it is closed it only
/// draws it, and a click anywhere else lets go of it. The loop is kept in the
/// surface's own units, so it stays on what it circles when that is moved.
///
/// Without a pointer: Return circles what is selected on the board, or all
/// that can be seen, and VoiceOver's press does the same.
@MainActor
final class LassoOverlay: NSView {
    private weak var surface: (any LassoSurface)?
    private(set) var points: [Point2D] = []
    private(set) var isFinished = false
    /// A closed loop, in the surface's units.
    var onCircled: ((Lasso) -> Void)?
    /// Esc, or a click away from a finished loop.
    var onCancel: (() -> Void)?
    /// Return with no loop drawn.
    var onCircleSeen: (() -> Void)?

    init(surface: any LassoSurface, frame: NSRect) {
        self.surface = surface
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(surface.lassoName)
        setAccessibilityHelp(surface.lassoHelp)
        setAccessibilityIdentifier("ask.lasso")
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { !isFinished }

    override func resetCursorRects() {
        if !isFinished { addCursorRect(bounds, cursor: .crosshair) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard !isFinished else { return false }
        onCircleSeen?()
        return true
    }

    /// Draws a loop that was made some other way, such as round a selection.
    func show(_ lasso: Lasso) {
        points = lasso.points.map { Point2D(x: $0.x, y: $0.y) }
        isFinished = true
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if isFinished {
            onCancel?()
            return
        }
        guard let start = surface?.lassoPoint(event, isFirst: true) else { return }
        points = [start]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isFinished, let surface, let next = surface.lassoPoint(event, isFirst: false) else { return }
        // A point per few screen points is plenty for a loop.
        if let last = points.last, hypot(next.x - last.x, next.y - last.y) * surface.lassoZoom < 3 { return }
        points.append(next)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !isFinished else { return }
        if let last = surface?.lassoPoint(event, isFirst: false), points.last != last { points.append(last) }
        guard let lasso = Lasso(points: points.map { LassoPoint(x: $0.x, y: $0.y) }) else {
            // A click or a line is not a loop: nothing happens, and it can be tried again.
            points = []
            needsDisplay = true
            return
        }
        isFinished = true
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        onCircled?(lasso)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel?()
        case 36, 76:
            if !isFinished, points.isEmpty { onCircleSeen?() } else { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    // What is under it still moves: wheel and pinch go on to it, and the loop follows.
    override func scrollWheel(with event: NSEvent) {
        surface?.lassoScroll(event)
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        surface?.lassoMagnify(event)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let surface, points.count > 1 else { return }
        let path = NSBezierPath()
        for (index, point) in points.enumerated() {
            let place = surface.lassoPlace(point)
            if index == 0 { path.move(to: place) } else { path.line(to: place) }
        }
        let accent = ContextTheme.color(.accent)
        if isFinished {
            path.close()
            accent.withAlphaComponent(0.09).setFill()
            path.fill()
        }
        accent.setStroke()
        path.lineWidth = 2
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.setLineDash([7, 6], count: 2, phase: 0)
        path.stroke()
    }
}
