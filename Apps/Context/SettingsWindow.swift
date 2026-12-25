import ContextDomain
import ContextStore
import ContextVault
import SwiftUI

/// Settings: one panel driven by `SettingsRegistry`, filtered to the
/// settings whose features work today (`SettingsShown`).
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController(
        // The AIs tab lists every AI that has made a turn in this vault,
        // by the name it calls itself. Asked fresh on each showing, so a
        // vault switch is followed.
        model: SettingsPanelModel(
            store: SharedSettingsStore(),
            hiddenPlace: .init(
                vault: { SettingsWindowController.baseVault },
                saved: { try? HiddenList.standard.entries() }
            ),
            turnAgentNamesProvider: {
                Workspace(vault: SettingsWindowController.baseVault).agentTurns().turns.map(\.agent)
            }
        )
    )
    private static var baseVault: BaseVault {
        BaseVault(root: ContextSettings.shared.baseVaultPath.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? BaseVault.defaultRoot)
    }

    let window: NSWindow
    let model: SettingsPanelModel
    private let delegate: SettingsWindowDelegate

    init(model: SettingsPanelModel) {
        self.model = model
        delegate = SettingsWindowDelegate(model: model)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        // Closed windows are reopened by `show()`, so closing must not
        // release this one.
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        window.center()
        window.delegate = delegate
        // The traffic lights are always visible (titled, closable, never hidden).
        window.contentView = NSHostingView(rootView: SettingsPanelView(model: model))
    }

    func show() {
        show(settingID: nil)
    }

    /// Opens the panel, going to `settingID`'s tab and marking its row when
    /// it is shown. The ⌘K finder (a later card) opens settings through here.
    func show(settingID: String?) {
        // Values may have been saved elsewhere since the panel last showed.
        model.refreshFromStore()
        HiddenListRelayer.panel = model
        if let settingID {
            model.reveal(settingID)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

/// Gives the panel window the model's one undo manager, so the Edit menu's
/// Undo/Redo (⌘Z/⇧⌘Z) apply to setting changes. A text field being edited
/// keeps its own typing undo. Closing commits any typed AI fields.
@MainActor
final class SettingsWindowDelegate: NSObject, NSWindowDelegate {
    private let model: SettingsPanelModel
    private var returningTextUndo = false

    init(model: SettingsPanelModel) {
        self.model = model
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        // While a field editor is first responder, typing undo is its own.
        if !returningTextUndo, let textView = window.firstResponder as? NSTextView {
            returningTextUndo = true
            defer { returningTextUndo = false }
            if let manager = textView.undoManager, manager !== model.undoManager {
                return manager
            }
        }
        return model.undoManager
    }

    func windowWillClose(_ notification: Notification) {
        model.commitAIFields()
    }
}

/// Relays Settings placement changes to the live app without a restart.
/// Wired by the app delegate at launch; no-ops in tests.
@MainActor
enum PlacementRelayer {
    nonisolated(unsafe) static var dockChanged: () -> Void = {}
    nonisolated(unsafe) static var menuBarChanged: () -> Void = {}
}

/// Relays pin changes to the live overlay window. No restart needed.
@MainActor
enum PinRelayer {
    nonisolated(unsafe) static var pinOnTop: Bool = false {
        didSet { onChange?(pinOnTop) }
    }
    nonisolated(unsafe) static var onChange: ((Bool) -> Void)?
}

/// Relays color-theme / translucency changes to the live overlay.
@MainActor
enum ThemeRelayer {
    nonisolated(unsafe) static var lookChanged: () -> Void = {}
}

@MainActor
enum ClipboardRelayer {
    nonisolated(unsafe) static var changed: () -> Void = {}
}

/// Relays a base-vault change to the live store.
@MainActor
enum VaultRelayer {
    nonisolated(unsafe) static var baseVaultChanged: (URL) -> Void = { _ in }
}
