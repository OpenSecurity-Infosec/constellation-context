import AppKit
import ContextAI
import ContextStore
import ContextVault
import InkCore

/// What a loop can be drawn on. Points are kept in its own units, so that a
/// loop stays on what it circles when the thing is moved or zoomed.
@MainActor
protocol LassoSurface: AnyObject {
    /// What VoiceOver calls the layer, and how to use it.
    var lassoName: String { get }
    var lassoHelp: String { get }
    /// Screen points for one unit.
    var lassoZoom: Double { get }
    /// `isFirst` for the point a loop begins at.
    func lassoPoint(_ event: NSEvent, isFirst: Bool) -> Point2D?
    /// In the overlay, whose origin is its top left.
    func lassoPlace(_ point: Point2D) -> CGPoint
    func lassoScroll(_ event: NSEvent)
    func lassoMagnify(_ event: NSEvent)
}

/// A thing part of which can be circled and asked about.
@MainActor
protocol AskGround: AnyObject {
    /// The loop and the card go in it. Its size is the surface's.
    var container: NSView { get }
    var surface: any LassoSurface { get }
    /// Said when the loop can be drawn, for VoiceOver.
    var invitation: String { get }
    /// Over which view of the container the loop is drawn, if any.
    var under: NSView? { get }
    func begin()
    /// Round what is selected, if something is.
    var selected: Lasso? { get }
    /// Round all that can be seen.
    var seen: Lasso? { get }
    /// Makes the part ready and hands it over, at once or later. `line` says in
    /// a few words what goes besides the picture.
    func prepare(_ lasso: Lasso, _ done: @escaping @MainActor (_ part: AskPart, _ line: String) -> Void)
    /// The card says what asking costs.
    var saysTokens: Bool { get }
    /// The part as it is when it is sent.
    func partToSend(_ lasso: Lasso) async throws -> AskPart
    var canDraw: Bool { get }
    /// Puts the answer on it. Nil when that worked, else why not.
    func draw(_ text: String) -> String?
    /// Where the loop is now, in the container, from its top left.
    func frame(of lasso: Lasso) -> NSRect
    /// Where the things in the loop are, and the others, for a card that keeps
    /// off them.
    func things(round lasso: Lasso) -> (circled: [NSRect], others: [NSRect])
    /// What the window's header and a bar at the foot take of the container.
    var head: CGFloat { get }
    var foot: CGFloat { get }
    var keyboardOwner: NSView? { get }
    func close()
}

extension WhiteboardView: LassoSurface {
    var lassoName: String { "Circle part of the board" }
    var lassoHelp: String { "Drag to draw round it, or press Return to circle what is selected, or all that you can see. Escape lets go." }
    var lassoZoom: Double { editor.camera.zoom }
    func lassoPoint(_ event: NSEvent, isFirst: Bool) -> Point2D? { boardPoint(from: convert(event.locationInWindow, from: nil)) }
    func lassoPlace(_ point: Point2D) -> CGPoint { viewRect(Rect2D(x: point.x, y: point.y, width: 0, height: 0)).origin }
    func lassoScroll(_ event: NSEvent) { scrollWheel(with: event) }
    func lassoMagnify(_ event: NSEvent) { magnify(with: event) }
}

/// A board: its part goes as a picture and as shapes, and the answer can be
/// drawn back on it.
@MainActor
final class BoardGround: AskGround {
    let saysTokens = false
    private weak var open: OpenBoard?
    private let board: WhiteboardContainerView
    private let workspace: () -> Workspace
    private(set) var region: AskRegion?

    init(_ board: OpenBoard, workspace: @escaping () -> Workspace) {
        (open, self.board, self.workspace) = (board, board.container, workspace)
    }

    private var view: WhiteboardView { board.boardView }
    var container: NSView { board }
    var surface: any LassoSurface { view }
    var under: NSView? { board.overlay }
    var keyboardOwner: NSView? { view }
    let invitation = "Draw round part of the board, or press Return to circle all that you can see. Escape lets go."

    func begin() { view.commitTextField() }

    var selected: Lasso? {
        guard !view.editor.selection.isEmpty, let bounds = view.editor.selectionBounds else { return nil }
        return AskCircle.loop(round: bounds, room: 2)
    }

    var seen: Lasso? {
        let editor = view.editor, rect = editor.camera.visibleWorldRect(screenSize: editor.viewportSize)
        return AskCircle.loop(round: rect, room: -2) ?? AskCircle.loop(round: rect, room: 0)
    }

    func prepare(_ lasso: Lasso, _ done: @escaping @MainActor (AskPart, String) -> Void) {
        let made = AskRegion.make(lasso: lasso, in: view)
        region = made
        let count = made.things
        done(part(made), count == 0 ? "No shapes in it" : "Plus the \(count) shape\(count == 1 ? "" : "s") in it" + (canDraw ? ", so it can draw back" : ""))
    }

    func partToSend(_ lasso: Lasso) async throws -> AskPart {
        guard open?.place != nil else { throw AskStop(sentence: AskCircle.unknownBoard) }
        guard let region else { throw AskStop(sentence: AskCircle.nothingThere) }
        return part(region)
    }

    private func part(_ region: AskRegion) -> AskPart {
        let path = open?.place?.path, workspace = workspace()
        return AskPart(
            picture: region.picture, shapes: region.shapes, inCircle: region.inCircle, unsent: region.unsent, notes: region.notes, told: region.told,
            refusal: { await AskCircle.isPrivate(path: path, in: workspace) ? .privateNote : nil },
            sentence: { $0 == .privateNote ? AskCircle.privateBoard : $0.message })
    }

    /// The answer can be written on this board.
    var canDraw: Bool { !view.isReadOnly && !view.editor.isObsidian }

    /// Beside the circled part, as one step that Undo takes back.
    func draw(_ text: String) -> String? {
        let editor = view.editor
        guard let region, !view.isEditingText, !editor.isInteracting, !view.isReadOnly else { return AskCircle.cannotDraw }
        let begun = editor.beginNewText(at: Point2D(x: region.rect.minX, y: region.rect.maxY + 30), containerID: nil)
        guard let id = begun.editingTextID else {
            editor.cancelText()
            return begun.refusal ?? AskCircle.cannotDraw
        }
        let outcome = editor.commitText(id: id, text: AnswerText.text(text))
        guard !outcome.changedIDs.isEmpty else {
            editor.cancelText()
            return AskCircle.cannotDraw
        }
        view.applyOutcome(outcome)
        return nil
    }

    func frame(of lasso: Lasso) -> NSRect {
        view.viewRect(Rect2D(x: lasso.box.minX, y: lasso.box.minY, width: lasso.box.width, height: lasso.box.height))
    }

    /// Without the arrows, whose boxes are mostly empty.
    func things(round lasso: Lasso) -> (circled: [NSRect], others: [NSRect]) {
        let editor = view.editor, seen = editor.camera.visibleWorldRect(screenSize: editor.viewportSize)
        func box(_ element: CanvasElement) -> LassoBox { AskRegion.box(of: element, in: editor) }
        var found: (circled: [NSRect], others: [NSRect]) = ([], [])
        for element in BoardThings.standing(editor.shapes(in: seen), box: box) {
            let box = box(element), place = view.viewRect(Rect2D(x: box.minX, y: box.minY, width: box.width, height: box.height))
            if lasso.touches(box) { found.circled.append(place) } else { found.others.append(place) }
        }
        return found
    }

    let head = ZenMetrics.headerHeight
    var foot: CGFloat { board.footHeight }

    func close() {}
}
