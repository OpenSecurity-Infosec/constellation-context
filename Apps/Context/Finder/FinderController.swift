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
    /// Fills the panel: the dimmed page, with `view` on it.
    let scrim: FinderScrim
    private weak var page: NSWindow?
    private weak var index: AppIndex?
    private var opening = 0

    private let linked: LinkedSources?

    init(index: AppIndex, actions: FinderActions, linked: LinkedSources? = nil) {
        self.linked = linked
        model = FinderModel(
            search: { [weak index] in
                guard let index else { throw CancellationError() }
                return try await index.find($0, inProject: $1, forMyAIs: $2)
            },
            load: { [weak index] item, terms in
                if let source = item.source, let linked {
                    let registry = index?.registry ?? .standard
                    return await linked.read(source.id) { await FinderPreview.load(item, from: $0, source, registry: registry, terms: terms) }
                }
                guard let index, let root = index.vaultRoot else {
                    return FinderPreview(path: item.path, title: item.name, detail: item.spokenDay, body: .facts(""))
                }
                return await FinderPreview.load(item, vaultRoot: root, registry: index.registry, terms: terms)
            },
            apps: { [weak index] skills in
                guard let root = index?.vaultRoot, let shelf = SkillShelves.shelf(for: root) else { return [:] }
                return await shelf.apps(with: skills)
            },
            linked: linked?.forFinder)
        view = FinderView(model: model, actions: actions)
        scrim = FinderScrim(card: view)
        let panel = FinderPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.panel = panel
        super.init()
        self.index = index
        panel.title = "Find"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The scrim draws the shadow of the panel it holds.
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = scrim
        scrim.onClose = { [weak self] in self?.close() }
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
        // A linked vault can be on a slow drive. The Library says it if a note
        // is gone there.
        view.isThere = { [weak index] in $0.source != nil || index?.isThere($0.path) == true }
        panel.onInput = { [weak model] in model?.dropPress() }
        panel.onDelete = { [weak view] in view?.commandDelete(isRepeat: $0) }
        view.onClose = { [weak self] in self?.close() }
        view.onOpen = { [weak self, weak index] item, beside in
            guard let self else { return }
            let place = view.place
            close()
            if item.source == nil { index?.markOpened(item.path) }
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
        linked?.opened()
        model.begin(text: text, project: project)
        view.reset()
        panel.appearance = page.appearance
        // Below the title bar, which stays the page's: its buttons are never covered.
        let content = page.convertToScreen(page.contentLayoutRect)
        let frame = Self.frame(over: content, on: page.screen?.visibleFrame ?? content)
        panel.setFrame(frame, display: false)
        scrim.titleBar = max(0, page.frame.maxY - frame.maxY)
        scrim.needsLayout = true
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
        linked?.closed()
        if hadKeyboard { page?.makeKey() }
    }

    /// The part of the page it dims: the page's own area, kept on the screen.
    static func frame(over page: NSRect, on screen: NSRect) -> NSRect {
        let frame = page.intersection(screen)
        if !frame.isNull, frame.width > 0, frame.height > 0 { return frame }
        // A page that is not on the screen at all: its size, on the screen.
        let size = NSSize(width: min(page.width, screen.width), height: min(page.height, screen.height))
        return NSRect(
            x: min(max(page.minX, screen.minX), screen.maxX - size.width),
            y: min(max(page.minY, screen.minY), screen.maxY - size.height), width: size.width, height: size.height)
    }

    /// Where the panel sits in a window `width` wide and `height` tall (the
    /// title bar counts), `titleBar` of it above the dimmed area: 110 from
    /// the left and 76 from the top of a 1180 by 760 window, 960 by 610. A
    /// window too small for that gives the whole area to it.
    static func card(in area: NSSize, titleBar: CGFloat) -> NSRect {
        let size = FinderView.size
        let (minWidth, minHeight) = (size.width + 40, size.height + 76 + 24)
        guard area.width >= minWidth, area.height + titleBar >= minHeight else { return NSRect(origin: .zero, size: area) }
        return NSRect(x: ((area.width - size.width) / 2).rounded(), y: max(0, 76 - titleBar), width: size.width, height: size.height)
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

/// The page behind the finder, dimmed, and the panel on it. A click on the
/// page closes the finder.
@MainActor
final class FinderScrim: NSView {
    let card: FinderView
    /// How much of the window is above this view.
    var titleBar: CGFloat = 0
    var onClose: () -> Void = {}

    init(card: FinderView) {
        self.card = card
        super.init(frame: .zero)
        addSubview(card)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    /// Where the panel is, in this view.
    var cardFrame: NSRect { FinderController.card(in: bounds.size, titleBar: titleBar) }

    override func layout() {
        super.layout()
        card.frame = cardFrame
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = cardFrame
        guard frame.size != bounds.size else { return }
        // The page, but only a fraction of itself shows through.
        ContextTheme.editorBackground.withAlphaComponent(0.72).setFill()
        bounds.fill()
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 60
        shadow.shadowOffset = NSSize(width: 0, height: -24)
        shadow.set()
        FinderView.card.setFill()
        NSBezierPath(roundedRect: frame, xRadius: 14, yRadius: 14).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        if !cardFrame.contains(convert(event.locationInWindow, from: nil)) { onClose() }
    }
}
