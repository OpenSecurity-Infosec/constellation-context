import AppKit
import ContextStore

/// One window's open note: ties the text on its page to the note's record in
/// `OpenNotes`. The overlay and the Library each have one.
@MainActor
final class OpenEditor {
    let notes: OpenNotes
    private(set) var note: LibraryItemID?
    /// What the page and the record last agreed on. Unlike the page it never
    /// holds text an input method is still composing.
    private(set) var text = ""
    /// Nil while the note is only read, not edited.
    private(set) weak var view: ContextTextView?
    /// What the AIs would change on this page.
    private(set) lazy var held = HeldPage(self)
    /// The window this is in. When it gets the keyboard the files are checked.
    weak var window: NSWindow?
    /// The card of an AI action is at the foot of the page.
    var hasCard = false { didSet { if hasCard != oldValue { NotificationCenter.default.post(name: PageFoot.changed, object: nil) } } }

    /// The page's text changed, whoever changed it.
    var onText: ((String) -> Void)?
    /// The person changed the text; it is in the store already.
    var onTyped: (() -> Void)?
    /// Includes dictation and other input that has no physical key event.
    private(set) var lastInput: ContinuousClock.Instant?
    /// The note goes by another id now: renamed outside, or put back.
    var onMoved: ((LibraryItemID) -> Void)?
    /// Another version was put in a note of its own.
    var onKeptOther: (() -> Void)?
    /// The file is locked, so what is typed stays in memory; or no longer is.
    var onLocked: ((Bool) -> Void)?

    /// A change is waiting for the input method or the mouse, and is an undo step.
    private var waitingIsStep = false
    private var provisional: ProvisionalPlanEdit?

    init(notes: OpenNotes) {
        self.notes = notes
        notes.register(self)
    }

    /// Text from elsewhere has to wait: an input method is composing, or the
    /// mouse is selecting or dragging text on the page.
    private var isBusy: Bool { view.map { $0.hasMarkedText() || $0.isMouseBusy } ?? false }

    func attach(_ view: ContextTextView) {
        if let old = self.view, old !== view { detach(old) }
        if self.view !== view { provisional = nil }
        self.view = view
        view.load(text)
        view.willEdit = { [weak self] in self?.follow() }
        view.onChange = { [weak self] in self?.typed($0) }
        view.onProvisionalEdit = { [weak self, weak view] pending in
            guard let self, self.view === view else { return }
            if !pending { provisional = nil }
            else if provisional == nil, case .note(_, let id) = note { provisional = notes.workspace().provisionalEdit(of: id) }
        }
        view.onMouseUp = { [weak self] in
            guard let self else { return }
            follow(asStep: waitingIsStep)
            if !isBusy { waitingIsStep = false }
        }
        held.attached(view)
    }

    func detach(_ view: ContextTextView) {
        guard self.view === view else { return }
        commitComposition()
        view.releaseMouse()
        provisional = nil
        self.view = nil
    }

    /// Text an input method is still composing becomes typing. Only for
    /// leaving the note; nothing else may interrupt it.
    func commitComposition() {
        if let view, view.hasMarkedText() { view.unmarkText() }
        view?.handOnWaitingEdit()
    }

    /// Opens a note, or with the one already open brings it up to date.
    func show(_ next: LibraryItemID?) {
        guard next != note else { return follow() }
        commitComposition()
        view?.releaseMouse()
        notes.saveWhatWaits()
        provisional = nil
        note = next
        notes.holdOpen()
        // One whose file turns out to be gone shows what it last said.
        let last = next.flatMap(notes.text(of:))
        next.map(notes.open)
        text = next.flatMap(notes.text(of:)) ?? last ?? ""
        waitingIsStep = false
        view?.load(text)
        onText?(text)
        held.noteChanged()
    }

    func moved(to id: LibraryItemID) {
        note = id
        held.noteChanged()
        notes.holdOpen()
        onMoved?(id)
    }

    /// Takes the record's text onto the page, in memory only. A note that is
    /// gone leaves the page as it is: typing on brings the note back.
    func follow(asStep: Bool = false) {
        guard let note, let record = notes.text(of: note), !TextEdit.same(record, text) else { return }
        if isBusy {
            waitingIsStep = waitingIsStep || asStep
            return
        }
        text = record
        view?.show(record, asStep: asStep)
        onText?(record)
        held.textChanged()
    }

    /// The person made the page say `new`. If the record moved on since the
    /// page last agreed with it, both changes go in; on the same words the
    /// person's stay and the other version gets a note of its own.
    func typed(_ new: String) {
        guard let was = note else { return }
        let new = LineEndings.plain(new)
        if notes.text(of: was) == nil {
            notes.bringBack(was, text: text, in: self)
            notes.linkedTyped(in: was)
        }
        guard let note, let record = notes.text(of: note) else { return }
        var result = new
        if !TextEdit.same(record, text) {
            let joined = NoteMerge.join(base: text, mine: new, theirs: record, hidden: notes.hiddenTags, body: OpenNotes.merge)
            result = joined.text
            if notes.keepAside(record, lost: joined.lost, from: note, mine: result) { onKeptOther?() }
        }
        let isStep = waitingIsStep
        waitingIsStep = false
        let changed = !TextEdit.same(result, text)
        text = result
        notes.accept(result, for: note)
        view?.show(result, asStep: isStep)
        guard changed else { return }
        lastInput = .now
        held.textChanged(byHand: true)
        onText?(result)
        onTyped?()
        notes.followSoon(except: self)
    }
}
