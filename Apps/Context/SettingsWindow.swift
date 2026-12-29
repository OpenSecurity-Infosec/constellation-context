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
                SettingsWindowController.turns.map(\.agent)
            }
        ),
        live: true
    )
    private static var baseVault: BaseVault {
        BaseVault(root: ContextSettings.shared.baseVaultPath.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? BaseVault.defaultRoot)
    }

    /// Asked on the main thread, so it hardly waits for another program.
    private static var turns: [AgentTurn] { Workspace(vault: baseVault).agentTurns(patience: .milliseconds(200)).turns }

    let window: NSWindow
    let model: SettingsPanelModel
    private let delegate: SettingsWindowDelegate

    init(model: SettingsPanelModel, live: Bool = false) {
        self.model = model
        delegate = SettingsWindowDelegate(model: model)
        if live {
            // "Last here" and "This week" come from the turns on record.
            model.writing = .live { SettingsWindowController.baseVault }
            model.refresh = .live
            model.linkedVaults = .live(undo: model.undoManager) { SettingsWindowController.baseVault }
            model.turnsProvider = { SettingsWindowController.turns }
        }
        let window = SettingsNSWindow(
            contentRect: NSRect(origin: .zero, size: WindowPlacement.fittedSize(in: WindowPlacement.primaryVisible)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        self.window = window
        window.onFind = { [weak model] seed in model?.beginFind(seed: seed) }
        window.findChord = { [weak model] in model?.chord(.findOrDo) }
        window.minSize = NSSize(width: 860, height: 520)
        // Closed windows are reopened by `show()`, so closing must not
        // release this one.
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        // The page reaches the top edge; the traffic lights always show.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.center()
        window.delegate = delegate
        window.contentView = NSHostingView(rootView: SettingsPanelView(model: model))
        ContextTheme.applyLook(to: window)
    }

    func show() {
        show(settingID: nil)
    }

    /// Opens the panel, going to `settingID`'s tab and marking its row when
    /// it is shown.
    func show(settingID: String?) {
        // Values may have been saved elsewhere since the panel last showed.
        model.refreshFromStore()
        HiddenListRelayer.panel = model
        VaultRelayer.panel = model
        // The tab stays as it was in a closed window, and doesn't look again.
        if !window.isVisible, model.selectedTab == .knowledge { model.linkedVaults.opened() }
        if let settingID {
            model.reveal(settingID)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

/// The settings window. The find key (⌘K, or what it was changed to) and ⌘F
/// open the find field here, before the menu's (which find notes), and typing
/// with nothing focused starts it too.
final class SettingsNSWindow: NSWindow {
    var onFind: ((String) -> Void)?
    var findChord: () -> KeyChord? = { nil }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isFind = flags == .command && event.charactersIgnoringModifiers?.lowercased() == "f"
        if isFind || KeyChord(event: event).map({ $0 == findChord() }) == true, let onFind {
            onFind("")
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.isDisjoint(with: [.command, .control, .option]), let onFind,
           let text = event.characters, text.count == 1,
           let scalar = text.unicodeScalars.first, CharacterSet.alphanumerics.contains(scalar)
        {
            onFind(text)
            return
        }
        super.keyDown(with: event)
    }
}

/// Gives the panel window the model's one undo manager, so the Edit menu's
/// Undo/Redo (⌘Z/⇧⌘Z) apply to setting changes. A text field being edited
/// keeps its own typing undo. Closing the window and quitting the app, which
/// closes no window, both save what is typed and not saved yet.
@MainActor
final class SettingsWindowDelegate: NSObject, NSWindowDelegate {
    private let model: SettingsPanelModel
    private var returningTextUndo = false

    init(model: SettingsPanelModel, center: NotificationCenter = .default) {
        self.model = model
        super.init()
        center.addObserver(self, selector: #selector(quitting), name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc private func quitting(_ notification: Notification) { model.commitAIFields() }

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

    func windowDidResignKey(_ notification: Notification) {
        model.cancelRecording()
    }

    func windowWillClose(_ notification: Notification) {
        model.cancelRecording()
        model.commitAIFields()
        if model.selectedTab == .knowledge { model.linkedVaults.closed() }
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
    static weak var panel: SettingsPanelModel?
    nonisolated(unsafe) static var baseVaultChanged: (URL) -> Void = { _ in }
}
