import AppKit
import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import SwiftUI

/// Lays a walkthrough over the overlay's page and takes it away again. The
/// editor stays where it is underneath, so its selection, its scrolling and
/// its undo steps are never touched; only the keyboard is handed over and back.
@MainActor
final class WalkthroughPresenter {
    let model: WalkthroughModel
    private(set) var receipt: UUID?
    private var listening: Task<Void, Never>?
    private var speechReader: FileHandle?
    private(set) var view: WalkthroughOverlay?
    private weak var window: NSWindow?

    /// How it was before, and stays for a walkthrough that replaces another.
    struct Before {
        weak var responder: NSResponder?
        var wasVisible: Bool
    }

    private let before: Before
    private var monitor: Any?
    private var lostFocus: NSObjectProtocol?
    private weak var hosting: NSHostingView<WalkthroughView>?
    private var covered: [NSView] = []
    /// The keyboard goes back to the page when nothing else had it.
    var focusPage: () -> Void = {}
    var onEnd: () -> Void = {}

    init(_ walkthrough: Walkthrough, agent: String, over window: NSWindow, vault: BaseVault, helper: ReaderHelper = ReaderHelper(), before: Before? = nil, receipt: UUID? = nil,
         canShow: @escaping @MainActor @Sendable (URL) -> Bool = { _ in true }) {
        self.receipt = receipt
        self.window = window
        self.before = before ?? Before(responder: window.firstResponder, wasVisible: window.isVisible)
        model = WalkthroughModel(
            walkthrough, agent: agent, loader: WalkthroughLoader(gate: ShownFileGate(vault: vault, agent: agent), helper: helper, canShow: canShow))
    }

    /// False when the window has nothing to lay it over.
    func start() -> Bool {
        guard let window, let page = window.contentView else { return false }
        let view = WalkthroughOverlay(frame: page.bounds)
        view.autoresizingMask = [.width, .height]
        let hosting = NSHostingView(rootView: WalkthroughView(model: model))
        self.hosting = hosting
        // It takes the window's size and never asks for another.
        hosting.sizingOptions = []
        hosting.frame = view.bounds
        hosting.autoresizingMask = [.width, .height]
        view.addSubview(hosting)
        covered = page.subviews.filter { !$0.isAccessibilityHidden() }
        covered.forEach { $0.setAccessibilityHidden(true) }
        page.addSubview(view)
        self.view = view
        model.onEnd = { [weak self] in self?.end() }
        model.cancelSpeech = { [weak self] in self?.cancelSpeech() }
        model.onStep = { [weak self] step in self?.announce(step.caption) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
        }
        lostFocus = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.clearReferences() }
        }
        window.makeFirstResponder(view)
        model.start()
        return true
    }

    /// The window coming forward can have given it to the page.
    func takeKeyboard() {
        if let view, let window, window.firstResponder !== view { window.makeFirstResponder(view) }
    }

    /// Called only by the owner of the active, consented speech session.
    /// A late request must never sample the pointer, even on the same step.
    func samplePointing(during id: UUID) {
        guard model.isPointing(during: id) else { return }
        guard let window, let hosting, hosting.window === window, window.isVisible, window.isKeyWindow,
              NSApp.isActive, window.attachedSheet == nil, NSApp.modalWindow == nil else { return model.clearReferences() }
        let point = window.mouseLocationOutsideOfEventStream
        let screen = window.convertPoint(toScreen: point)
        let visible = NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == window.windowNumber
        let local = hosting.convert(point, from: nil)
        let time = Int(ProcessInfo.processInfo.systemUptime * 1000)
        model.observe(target: visible ? target(at: local) : nil, at: time, during: id)
    }

    /// Coordinates in the hosting view. The board owns its actual camera,
    /// including zoom. Table rows also need to be inside their scroll view.
    func target(at point: NSPoint) -> WalkthroughTarget? {
        guard let hosting, !model.layout.controls.offsetBy(dx: 0, dy: -44).contains(point),
              let pane = model.layout.pane(at: point, in: hosting.bounds), model.contents.indices.contains(pane),
              let content = model.contents[pane] else { return nil }
        switch content {
        case .sentence: return nil
        case .table: return model.layout.row(at: point, pane: pane)
        case .board:
            func shape(in view: NSView) -> String? {
                guard !view.isHidden else { return nil }
                if let board = view as? BoardStillView, board.pane == pane {
                    let local = board.convert(point, from: hosting)
                    return board.visibleRect.contains(local) ? board.shape(at: local) : nil
                }
                for child in view.subviews {
                    if let id = shape(in: child) { return id }
                }
                return nil
            }
            return shape(in: hosting).map { WalkthroughTarget(pane, .shape($0)) }
        default: return WalkthroughTarget(pane)
        }
    }

    var canPreview: Bool {
        guard let window else { return false }
        return model.isReady && model.isCurrent() && view?.window === window && window.isVisible && window.isKeyWindow &&
            NSApp.isActive && window.attachedSheet == nil && NSApp.modalWindow == nil && !model.layout.controls.isEmpty
    }

    private func cancelSpeech() {
        // Revocation must precede any synchronous work on leaving the page.
        // The task may not resume to run its defer until much later.
        try? speechReader?.close()
        speechReader = nil
        listening?.cancel()
        listening = nil
    }

    func consent(to id: UUID, exchange: DisplayExchange) -> UUID? {
        guard receipt == id, canPreview, listening == nil else { return nil }
        receipt = nil
        let channel = UUID()
        guard let reader = try? exchange.pointingChannel(channel) else { return nil }
        model.clearReferences()
        speechReader = reader
        model.speechStatus = "Starting microphone…"
        let start = ContinuousClock.now
        listening = Task { [weak self] in
            defer {
                try? reader.close()
                if self?.speechReader === reader { self?.speechReader = nil }
                exchange.retireChannel(channel)
            }
            let stream = WalkthroughSpeech(start: start)
            let deadline = start + .seconds(25)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard let self, canPreview else { break }
                let now = Int(ProcessInfo.processInfo.systemUptime * 1000)
                guard stream.update(reader.fileDescriptor, model: model, at: now) else { break }
                if stream.done { listening = nil; return }
                if let session = stream.sampling { samplePointing(during: session) }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            if !Task.isCancelled { self?.model.clearReferences() }
        }
        return channel
    }

    private func announce(_ caption: String) {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: "Step \(model.progress). \(caption)", .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // MARK: - Keys

    /// Every key in this window is for the walkthrough: typing or a shortcut
    /// would change a page the person can't see. Quitting, hiding and moving
    /// between the pill's buttons still work.
    func takes(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "q", "h", "m": return false
            case "w": end()
            default: break
            }
            return true
        }
        guard flags.isEmpty else { return true }
        switch event.keyCode {
        case 53: end()
        case 123, 126, 116: model.previous()
        case 124, 125, 121: model.next()
        case 48: return false // Tab
        // On a button of the pill these press it.
        case 36, 49, 76: return window.firstResponder === view
        default: break
        }
        return true
    }

    // MARK: - The end

    func end() { finish(handingBack: true) }

    /// Another walkthrough takes its place.
    func replace() -> Before {
        finish(handingBack: false)
        return before
    }

    private func finish(handingBack: Bool) {
        guard let view else { return }
        self.view = nil
        model.stop()
        if let lostFocus { NotificationCenter.default.removeObserver(lostFocus) }
        lostFocus = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        covered.forEach { $0.setAccessibilityHidden(false) }
        covered = []
        view.removeFromSuperview()
        if handingBack, let window {
            let old = before.responder
            if let old = old as? NSView, old.window === window { window.makeFirstResponder(old) } else { focusPage() }
            // It came up for this alone.
            if !before.wasVisible { window.orderOut(nil) }
        }
        onEnd()
    }
}

/// Covers the page. What is clicked or scrolled here never reaches it: a swipe
/// that did would turn to another note underneath.
@MainActor
final class WalkthroughOverlay: NSView {
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) ?? (frame.contains(point) ? self : nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.color(.window).setFill()
        dirtyRect.fill()
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func swipe(with event: NSEvent) {}
    override func touchesEnded(with event: NSEvent) {}
    override func touchesCancelled(with event: NSEvent) {}
    override func keyDown(with event: NSEvent) {}
}

extension ContextWindowController {
    private static let walkthroughKey = "walkthrough"

    /// The one on the screen, if there is one.
    var walkthrough: WalkthroughPresenter? { features.store[Self.walkthroughKey] as? WalkthroughPresenter }

    /// Takes away the walkthrough before the window goes to another note or
    /// vault, which it would hide.
    func endWalkthrough() { walkthrough?.end() }

    /// Shows what an AI sent with `show`. The caller has made sure the person
    /// isn't in the middle of something. False when there is nothing in the
    /// envelope that can be shown; every file is checked again before it is.
    @discardableResult
    func presentWalkthrough(_ envelope: DisplayEnvelope) -> Bool {
        guard envelope.kind == ShowRequest.kind, let request = ShowRequest(payload: envelope.payload) else { return false }
        pageRequests.invalidateOriginal()
        let agent = AgentName.clean(envelope.agent) ?? "An AI"
        switch request {
        case .original(let path):
            openOriginal(path, agent: agent)
            return true
        case .walkthrough(let steps):
            return present(steps, agent: agent, receipt: envelope.id)
        }
    }

    private func present(_ steps: Walkthrough, agent: String, receipt: UUID) -> Bool {
        // What an input method is still composing is kept, as when leaving a note.
        if walkthrough == nil { commitMarkedText() }
        flushNow()
        let before = walkthrough?.replace()
        let vault = workspace.vault
        let presenter = WalkthroughPresenter(steps, agent: agent, over: window, vault: vault, before: before, receipt: receipt) { [weak self] url in
            guard let self, workspace.vault == vault else { return false }
            return !pageRequests.hasPendingEdits(at: url, on: self)
        }
        presenter.model.isCurrent = { [weak self] in self?.workspace.vault == vault }
        presenter.focusPage = { [weak self] in self?.focusTextView() }
        presenter.onEnd = { [weak self, weak presenter] in
            guard let self, walkthrough === presenter else { return }
            features.store[Self.walkthroughKey] = nil
        }
        guard presenter.start() else { return false }
        features.store[Self.walkthroughKey] = presenter
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        presenter.takeKeyboard()
        return true
    }

    /// A note opens as notes do, everything else in the Library.
    private func openOriginal(_ path: String, agent: String) {
        let vault = workspace.vault
        let token = pageRequests.generation, started = Date()
        let selection = library.model?.selectionGeneration
        Task {
            // Asking reads the file, which may be large.
            let allowed = await Task.detached(priority: .userInitiated) { ShownFileGate(vault: vault, agent: agent).open(path) }.value
            // The person went to another vault meanwhile.
            guard workspace.vault == vault, pageRequests.generation == token, pageRequests.panel == nil,
                  library.model?.selectionGeneration == selection else { return }
            if pageRequests.busy(self) || Date().timeIntervalSince(started) > 10 {
                pageRequests.offer(self, from: agent) { [weak self] in
                    guard let self, pageRequests.generation == token, library.model?.selectionGeneration == selection,
                          pageRequests.canNavigate(self) else { return }
                    if prompt.phase == .solid { prompt.close() }
                    openOriginal(path, agent: agent)
                }
                return
            }
            guard let allowed, !pageRequests.hasPendingEdits(at: allowed.url, on: self) else {
                let message = "That file isn’t in Context anymore."
                if let missingNoteAlert { missingNoteAlert(message) } else { alert(message) }
                return
            }
            endWalkthrough()
            flushNow()
            guard allowed.file?.kind == .note, allowed.path.lowercased().hasSuffix(".md") else {
                return library.show(selecting: .file(allowed.path))
            }
            if workspace.locate(relativePath: allowed.path) != nil {
                showNote(path: allowed.path, openedBy: agent)
            } else {
                library.show(selecting: .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: allowed.path)))
            }
        }
    }
}
