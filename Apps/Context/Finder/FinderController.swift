import AppKit
import ContextDomain

/// What the finder can do with an item. The window connects these to
/// `Workspace`; the finder itself changes no file. Leave one out and its key,
/// hint and menu entry are gone.
@MainActor
struct FinderActions {
    enum Kind { case openBeside, trash, rename, move }

    /// `place` is the passage the words were found in, such as page 3.
    var open: (_ item: FinderItem, _ place: FinderPreview.Place?) -> Void
    var openBeside: ((_ item: FinderItem, _ place: FinderPreview.Place?) -> Void)?
    /// Returns what ⌘Z does, or nil if the item could not be moved.
    var trash: ((_ item: FinderItem) -> (() -> Void)?)?
    var rename: ((_ item: FinderItem) -> Void)?
    var move: ((_ item: FinderItem) -> Void)?
    var reveal: ((_ item: FinderItem) -> Void)?
    /// Gets what was typed.
    var newNote: ((_ text: String) -> Void)?
    /// Tab: the text as a question (C7).
    var ask: ((_ text: String) -> Void)?
    /// Whether something can be done to this item.
    var allows: (_ kind: Kind, _ item: FinderItem) -> Bool = { _, _ in true }
}

/// Opens the finder over a window, and closes it again.
@MainActor
final class FinderController: NSObject, NSWindowDelegate {
    let panel: NSPanel
    let model: FinderModel
    let view: FinderView
    private weak var page: NSWindow?
    private weak var index: AppIndex?
    private var opening = 0

    init(index: AppIndex, actions: FinderActions) {
        model = FinderModel(
            search: { [weak index] in
                guard let index else { throw CancellationError() }
                return try await index.find($0, inProject: $1, forMyAIs: $2)
            },
            load: { [weak index] item, terms in
                guard let index, let root = index.vaultRoot else {
                    return FinderPreview(path: item.path, title: item.name, detail: item.spokenDay, body: .facts(""))
                }
                return await FinderPreview.load(item, vaultRoot: root, registry: index.registry, terms: terms)
            })
        view = FinderView(model: model, actions: actions)
        let panel = FinderPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.panel = panel
        super.init()
        self.index = index
        panel.title = "Find"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = view
        panel.initialFirstResponder = view.field
        panel.delegate = self
        panel.onClose = { [weak self] in self?.close() }
        panel.onToggleForMyAIs = { [weak model] in model?.setForMyAIs(!(model?.forMyAIs ?? false)) }
        panel.isComposing = { [weak self] in
            (self?.view.field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        }
        panel.onUndo = { [weak model] in
            guard let model, model.canUndoTrash else { return false }
            model.undoLastTrash()
            return true
        }
        index.onIndexChanged = { [weak self] in
            if self?.isOpen == true { self?.model.refresh() }
        }
        index.onVaultChanged = { [weak self] in
            self?.close()
            self?.model.forget()
        }
        view.isThere = { [weak index] in index?.isThere($0.path) == true }
        panel.onInput = { [weak model] in model?.dropPress() }
        panel.onDelete = { [weak view] in view?.commandDelete(isRepeat: $0) }
        view.onClose = { [weak self] in self?.close() }
        view.onOpen = { [weak self, weak index] item, beside in
            guard let self else { return }
            let place = view.place
            close()
            index?.markOpened(item.path)
            if beside { actions.openBeside?(item, place) } else { actions.open(item, place) }
        }
        view.onAsk = { [weak self] text in
            self?.close()
            actions.ask?(text)
        }
        view.onNewNote = { [weak self] text in
            self?.close()
            actions.newNote?(text)
        }
    }

    var isOpen: Bool { panel.isVisible }

    /// ⌘K. Save what is being typed first, so it can be found.
    /// - Parameter project: the project on the page, if any. It is searched
    ///   first.
    func toggle(over page: NSWindow, project: String? = nil) {
        if isOpen { close() } else { show(over: page, project: project) }
    }

    /// Also for `context://search`, with its words.
    func show(over page: NSWindow, project: String? = nil, text: String = "") {
        self.page = page
        opening += 1
        model.begin(text: text, project: project)
        view.reset()
        panel.appearance = page.appearance
        panel.setFrame(Self.frame(over: page.frame, on: page.screen?.visibleFrame ?? page.frame), display: false)
        if panel.parent !== page { page.addChildWindow(panel, ordered: .above) }
        panel.level = page.level
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view.field)
        view.field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    /// The cursor goes back to where it was: the page never lost it, only the
    /// keyboard.
    func close() {
        guard isOpen else { return }
        let hadKeyboard = panel.isKeyWindow
        page?.removeChildWindow(panel)
        panel.orderOut(nil)
        model.end()
        index?.finderClosed()
        if hadKeyboard { page?.makeKey() }
    }

    /// Over the upper part of the page, whole on the screen.
    static func frame(over page: NSRect, on screen: NSRect) -> NSRect {
        let size = NSSize(width: min(960, screen.width - 32), height: min(610, screen.height - 32))
        let x = min(max(page.midX - size.width / 2, screen.minX + 16), screen.maxX - 16 - size.width)
        let y = min(max(page.maxY - 46 - size.height, screen.minY + 16), screen.maxY - 16 - size.height)
        return NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    /// A click elsewhere closes it, but not a question it asked itself, such
    /// as a new name.
    func windowDidResignKey(_ notification: Notification) {
        let current = opening
        Task { @MainActor in
            // It may have been closed and opened again since.
            guard current == opening, NSApp.modalWindow == nil, !panel.isKeyWindow, panel.attachedSheet == nil else { return }
            close()
        }
    }
}

private final class FinderPanel: NSPanel {
    var onClose: () -> Void = {}
    var onToggleForMyAIs: () -> Void = {}
    /// An input method is composing in the field: its keys are its own.
    var isComposing: () -> Bool = { false }
    var onUndo: () -> Bool = { false }
    /// Before any key or click does what it does.
    var onInput: () -> Void = {}
    var onDelete: (_ isRepeat: Bool) -> Void = { _ in }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { onInput() }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌥⌘A: only files that are for the person's AIs. The cursor stays
        // in the field, so nothing here takes the first responder. While an
        // input method composes, the key stays the input method's.
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .option],
           // Caps Lock makes it "A"; the key is still A on every layout.
           event.charactersIgnoringModifiers?.lowercased() == "a" {
            guard !isComposing() else { return false }
            onInput()
            // Holding the keys down must not flicker the filter on and off.
            if !event.isARepeat { onToggleForMyAIs() }
            return true
        }
        if event.modifierFlags.contains(.command) { onInput() }
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
            switch event.charactersIgnoringModifiers {
            // Never on to the menu: there it is for the note on the page.
            case "\u{7F}", "\u{8}":
                onDelete(event.isARepeat)
                return true
            case "k":
                onClose()
                return true
            case "z" where onUndo(): return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Esc, wherever the cursor is.
    override func cancelOperation(_ sender: Any?) { onClose() }
}
