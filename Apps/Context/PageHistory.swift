import Foundation

/// The undo manager of one page. AppKit's keeps closures in groups made by
/// the run loop; a page's steps move when text comes in from elsewhere, and
/// some disappear, so the list is the text view's own and this only shows it
/// to the menu and to anyone who asks for an undo manager.
///
/// Every step stands alone, also when several come in one turn of the run
/// loop. What others register here is never run.
final class PageHistory: UndoManager {
    private weak var view: ContextTextView?
    private var direction: Bool?

    init(_ view: ContextTextView) {
        self.view = view
        super.init()
    }

    override var canUndo: Bool { view?.nextStep(undo: true) != nil }
    override var canRedo: Bool { view?.nextStep(undo: false) != nil }
    override var isUndoing: Bool { direction == true }
    override var isRedoing: Bool { direction == false }
    override var undoActionName: String { view?.nextStep(undo: true) ?? "" }
    override var redoActionName: String { view?.nextStep(undo: false) ?? "" }
    override var undoMenuItemTitle: String { undoMenuTitle(forUndoActionName: undoActionName) }
    override var redoMenuItemTitle: String { redoMenuTitle(forUndoActionName: redoActionName) }

    override func setActionName(_ name: String) { view?.nameLastStep(name) }
    override func undo() { step(true) }
    override func undoNestedGroup() { step(true) }
    override func redo() { step(false) }

    private func step(_ undo: Bool) {
        guard direction == nil else { return }
        direction = undo
        defer { direction = nil }
        view?.stepThroughHistory(undo: undo)
    }
}
