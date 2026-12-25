import ContextStore
import Foundation
import SwiftUI

/// "What the AIs changed": one window per app run, kept alive by
/// `WindowKeeper` while open. The pilot wires the app's workspace in
/// with `configure(workspace:openNote:)` (its `openNote` is the same
/// path `context://show` takes — `ContextWindowController.showNote`);
/// then any menu line calls `shared.show(turn:)`.
@MainActor
final class AIHistoryWindowController {
    private static var configured: AIHistoryWindowController?

    /// The one entry point. Configure it once at launch (or lazily from
    /// the menu action that shows it) with the app's `Workspace`.
    static var shared: AIHistoryWindowController {
        guard let configured else {
            fatalError("AIHistoryWindowController.configure(workspace:openNote:) must be called before .shared")
        }
        return configured
    }

    @discardableResult
    static func configure(workspace: Workspace, openNote: @escaping (String) -> Bool) -> AIHistoryWindowController {
        let controller = AIHistoryWindowController(workspace: workspace, openNote: openNote)
        configured = controller
        return controller
    }

    let window: NSWindow
    let model: AIHistoryModel
    @ObservationIgnored nonisolated(unsafe) private let becomeKeyObserver: NSObjectProtocol

    init(workspace: Workspace, openNote: @escaping (String) -> Bool = { _ in false }) {
        model = AIHistoryModel(workspace: workspace, openNote: openNote)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "What the AIs changed"
        window.center()
        // `WindowKeeper` owns the window's delegate while it is open, so
        // becoming key is observed here instead. Refreshing on key is
        // how a turn from another process appears; there is no timer.
        let model = model
        becomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { _ in
            Task { @MainActor in await model.refresh() }
        }
        window.contentView = NSHostingView(rootView: AIHistoryView(model: model, onClose: { [weak self] in
            self?.window.close()
        }))
    }

    deinit {
        NotificationCenter.default.removeObserver(becomeKeyObserver)
    }

    /// Shows the window, on `turn` when the caller names one. Refreshes
    /// now and again whenever the window becomes key.
    func show(turn: String? = nil) {
        if let turn {
            model.select(turn)
        }
        NSApp.activate(ignoringOtherApps: true)
        WindowKeeper.keep(self, whileOpen: window)
        window.makeKeyAndOrderFront(nil)
        Task {
            await model.refresh()
            if let turn {
                model.select(turn)
            }
        }
    }
}
