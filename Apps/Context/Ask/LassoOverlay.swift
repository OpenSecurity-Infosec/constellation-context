import AppKit
import ContextAI
import InkCore

/// The layer a loop is drawn on, over a board and under the ask card. While
/// the loop is being drawn it takes the pointer; once it is closed it only
/// draws it, and a click anywhere else lets go of it. The loop is kept in the
/// board's own units, so it stays on what it circles when the board is moved.
///
/// Without a pointer: Return circles what is selected on the board, or all
/// that can be seen, and VoiceOver's press does the same.
@MainActor
final class LassoOverlay: NSView {
    private weak var board: WhiteboardView?
    private(set) var points: [Point2D] = []
    private(set) var isFinished = false
    /// A closed loop, in board units.
    var onCircled: ((Lasso) -> Void)?
    /// Esc, or a click away from a finished loop.
    var onCancel: (() -> Void)?
    /// Return with no loop drawn.
    var onCircleSeen: (() -> Void)?

    init(board: WhiteboardView) {
        self.board = board
        super.init(frame: board.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Circle part of the board")
        setAccessibilityHelp("Drag to draw round it, or press Return to circle what is selected, or all that you can see. Escape lets go.")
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

    private func boardPoint(_ event: NSEvent) -> Point2D? {
        guard let board else { return nil }
        let place = board.convert(event.locationInWindow, from: nil)
        return board.boardPoint(from: place)
    }

    override func mouseDown(with event: NSEvent) {
        if isFinished {
            onCancel?()
            return
        }
        guard let start = boardPoint(event) else { return }
        points = [start]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isFinished, let next = boardPoint(event), let board else { return }
        // A point per few screen points is plenty for a loop.
        if let last = points.last, hypot((next.x - last.x) * board.editor.camera.zoom, (next.y - last.y) * board.editor.camera.zoom) < 3 { return }
        points.append(next)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !isFinished else { return }
        if let last = boardPoint(event), points.last != last { points.append(last) }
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

    // The board keeps its camera: wheel and pinch go on to it, and the loop follows.
    override func scrollWheel(with event: NSEvent) {
        board?.scrollWheel(with: event)
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        board?.magnify(with: event)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let board, points.count > 1 else { return }
        let path = NSBezierPath()
        for (index, point) in points.enumerated() {
            let place = board.viewRect(Rect2D(x: point.x, y: point.y, width: 0, height: 0)).origin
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
