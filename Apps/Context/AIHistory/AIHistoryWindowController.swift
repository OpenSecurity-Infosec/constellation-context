import ContextStore
import ContextVault
import Foundation
import SwiftUI

/// The app's wiring for the history window, kept in a box so `shared`
/// can exist before `configure` runs and follow a vault switch after.
@MainActor
final class AIHistoryConfigBox {
    /// Before `configure` runs, the provider must not touch the real
    /// vault: it vends a Workspace over a scratch folder in the temp
    /// directory, which is empty and nobody's notes.
    var workspaceProvider: @MainActor () -> Workspace = {
        Workspace(vault: BaseVault(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("ContextAIHistoryUnconfigured", isDirectory: true)))
    }
    var openNote: (String) -> Bool = { _ in false }
    var beforeChange: () -> Void = {}
    var afterChange: () -> Void = {}

    func update(
        workspace: @escaping @MainActor () -> Workspace,
        openNote: @escaping (String) -> Bool,
        beforeChange: @escaping () -> Void,
        afterChange: @escaping () -> Void
    ) {
        workspaceProvider = workspace
        self.openNote = openNote
        self.beforeChange = beforeChange
        self.afterChange = afterChange
    }
}

/// "What the AIs changed": one window per app run, kept alive by
/// `WindowKeeper` while open. The pilot wires the app in once with
/// `configure(workspace:openNote:beforeChange:afterChange:)` —
///
/// - `workspace` is a closure, so switching vault is followed;
/// - `openNote` is the same path `context://show` takes
///   (`ContextWindowController.showNote(path:)`);
/// - `beforeChange` runs right before every command and `afterChange`
///   right after it, also when it fails, so the open editor and the
///   Library can reload instead of silently reverting the next keystroke.
///
/// Then any menu line calls `AIHistoryWindowController.shared.show(turn:)`.
@MainActor
final class AIHistoryWindowController {
    private static var stored: AIHistoryWindowController?

    /// The one entry point. Safe to touch before `configure`: the
    /// defaults are inert until the pilot wires the real app in.
    static var shared: AIHistoryWindowController {
        if let stored { return stored }
        let controller = AIHistoryWindowController(configBox: AIHistoryConfigBox())
        stored = controller
        return controller
    }

    @discardableResult
    static func configure(
        workspace: @escaping @MainActor () -> Workspace,
        openNote: @escaping (String) -> Bool,
        beforeChange: @escaping () -> Void,
        afterChange: @escaping () -> Void
    ) -> AIHistoryWindowController {
        let controller = shared
        controller.configBox.update(
            workspace: workspace, openNote: openNote,
            beforeChange: beforeChange, afterChange: afterChange
        )
        return controller
    }

    let window: NSWindow
    let model: AIHistoryModel
    let configBox: AIHistoryConfigBox
    @ObservationIgnored nonisolated(unsafe) private let becomeKeyObserver: NSObjectProtocol
    @ObservationIgnored nonisolated(unsafe) private let willCloseObserver: NSObjectProtocol

    init(configBox: AIHistoryConfigBox) {
        self.configBox = configBox
        model = AIHistoryModel(
            workspaceProvider: { configBox.workspaceProvider() },
            openNote: { configBox.openNote($0) },
            beforeChange: { configBox.beforeChange() },
            afterChange: { configBox.afterChange() }
        )
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "What the AIs changed"
        window.center()
        // `WindowKeeper` owns the window's delegate while it is open, so
        // becoming key and closing are observed here instead. Refreshing
        // on key is how an entry from another process appears; there is
        // no timer. Closing lets go of whole notes and conflicts.
        let model = model
        becomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { _ in
            Task { @MainActor in await model.refresh() }
        }
        willCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            Task { @MainActor in model.clearTransientState() }
        }
        window.contentView = NSHostingView(rootView: AIHistoryView(model: model, onClose: { [weak self] in
            self?.window.close()
        }))
        model.announceTarget = { [weak self] in self?.window }
    }

    convenience init(
        workspace: Workspace,
        openNote: @escaping (String) -> Bool = { _ in false },
        beforeChange: @escaping () -> Void = {},
        afterChange: @escaping () -> Void = {}
    ) {
        let box = AIHistoryConfigBox()
        box.update(workspace: { workspace }, openNote: openNote,
                   beforeChange: beforeChange, afterChange: afterChange)
        self.init(configBox: box)
    }

    deinit {
        NotificationCenter.default.removeObserver(becomeKeyObserver)
        NotificationCenter.default.removeObserver(willCloseObserver)
    }

    /// Shows the window, on `turn` when the caller names one. Refreshes
    /// now and again whenever the window becomes key. A selection the
    /// person makes while the refresh runs is never pulled away.
    func show(turn: String? = nil) {
        if let turn {
            model.select(turn)
        }
        NSApp.activate(ignoringOtherApps: true)
        WindowKeeper.keep(self, whileOpen: window)
        window.makeKeyAndOrderFront(nil)
        Task { await model.refresh() }
    }
}
