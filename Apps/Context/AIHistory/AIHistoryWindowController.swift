import AppKit
import ContextStore
import SwiftUI

/// "What the AIs changed": one window, kept while it is open. The app calls
/// `configure` once at launch and `shared?.show(turn:)` from a menu item:
///
/// - `workspace` is asked before every read and press, so a vault switch is
///   followed;
/// - `openNote` is the way `context://show` takes, and false when it fails;
/// - `beforeChange` and `afterChange` run around every command, also one that
///   fails, so an open editor can save its typing first and read again after.
@MainActor
final class AIHistoryWindowController {
    private(set) static var shared: AIHistoryWindowController?

    static func configure(
        workspace: @escaping @MainActor () -> Workspace,
        openNote: @escaping (String) -> Bool,
        beforeChange: @escaping () -> Void,
        afterChange: @escaping () -> Void
    ) {
        shared = AIHistoryWindowController(model: AIHistoryModel(
            workspace: workspace, openNote: openNote, beforeChange: beforeChange, afterChange: afterChange
        ))
    }

    let window: NSWindow
    let model: AIHistoryModel
    private var observers: [NSObjectProtocol] = []

    init(model: AIHistoryModel) {
        self.model = model
        let window = AIHistoryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        self.window = window
        window.model = model
        window.isReleasedWhenClosed = false
        window.title = "What the AIs changed"
        // The canvas look: no visible title bar, the traffic lights stay.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        TrafficLights.attach(to: window)
        window.backgroundColor = ContextTheme.editorBackground
        window.contentView = NSHostingView(rootView: AIHistoryView(model: model) { [weak window] in window?.close() })
        window.center()
        model.window = window
        // `WindowKeeper` is the window's delegate while it is open. Coming
        // back to the window is when work by another process shows up, and
        // when a note may have become private.
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak model] _ in
                Task { @MainActor in await model?.refresh(hiding: true) }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.close() }
            },
        ]
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Shows the window, on `turn` when the caller names one.
    func show(turn: String? = nil) {
        if let turn { model.select(turn) }
        NSApp.activate(ignoringOtherApps: true)
        WindowKeeper.keep(self, whileOpen: window)
        window.makeKeyAndOrderFront(nil)
        Task { await model.refresh(hiding: true) }
    }
}

/// Answers Edit ▸ Undo, which takes ⌘Z before any view sees the key.
final class AIHistoryWindow: NSWindow {
    weak var model: AIHistoryModel?

    @objc(undo:) func undo(_ sender: Any?) {
        model?.undoSelected()
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(undo(_:)) || super.validateMenuItem(item)
    }
}
