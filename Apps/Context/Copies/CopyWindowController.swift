import AppKit
import SwiftUI

/// The window of one note and its copies (Note → Try on a Copy…).
@MainActor
final class CopyWindowController {
    let window: NSWindow
    let model: CopyModel
    let root: CopyRootView
    private var observers: [NSObjectProtocol] = []

    init(model: CopyModel, index: AppIndex? = nil) {
        self.model = model
        root = CopyRootView(model: model)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "\(model.title) on a Copy"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = ContextTheme.color(.window)
        window.contentMinSize = NSSize(width: 900, height: 480)
        TrafficLights.attach(to: window)
        window.contentView = root
        window.initialFirstResponder = root
        window.center()
        WindowKeeper.keep(self, whileOpen: window)
        model.window = window
        model.onKeysBack = { [weak root] in root?.window?.makeFirstResponder(root) }
        let center = NotificationCenter.default
        observers = [
            // The note may have been typed in, or changed by another program.
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.refreshSoon() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.stopAsking() }
            },
        ]
        if let index {
            observers.append(center.addObserver(forName: AppIndex.changed, object: index, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.refreshSoon() }
            })
        }
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}

/// Holds the page and has its keys: ↑ ↓ choose a piece, Return takes it, Space
/// shows its words, ← → go from copy to copy, Esc puts back what is held.
final class CopyRootView: NSView, NSMenuItemValidation {
    let model: CopyModel

    init(model: CopyModel) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 1180, height: 760))
        let page = NSHostingView(rootView: CopyPage(model: model))
        page.safeAreaRegions = []
        page.sizingOptions = []
        page.frame = bounds
        page.autoresizingMask = [.width, .height]
        addSubview(page)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 126: model.moveFocus(-1)
        case 125: model.moveFocus(1)
        case 123: model.turn(-1)
        case 124: model.turn(1)
        case 36, 76: model.takeFocused()
        case 49: if let focus = model.focus { model.toggle(focus) }
        case 53: if !model.escape() { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    // The Edit menu's. The field for one's own words has its own before this.
    @objc func undo(_ sender: Any?) { model.undoLast() }
    @objc func redo(_ sender: Any?) { model.redoLast() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = model.undo.undoMenuItemTitle
            return model.undo.canUndo
        case #selector(redo(_:)):
            item.title = model.undo.redoMenuItemTitle
            return model.undo.canRedo
        default: return true
        }
    }
}
