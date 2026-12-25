import ContextDomain
import SwiftUI

/// Settings: one panel driven by `SettingsRegistry`, filtered to the
/// settings whose features work today (`SettingsShown`).
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController(
        model: SettingsPanelModel(
            settings: ContextSettings.shared,
            save: { newSettings in
                ContextSettings.shared = newSettings
                newSettings.save()
            }
        )
    )
    let window: NSWindow
    let model: SettingsPanelModel

    init(model: SettingsPanelModel) {
        self.model = model
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        // Closed windows are reopened by `show()`, so closing must not
        // release this one (pilot, on master).
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        // Shared and shown again later, so closing must not free it.
        window.isReleasedWhenClosed = false
        window.center()
        // The traffic lights are always visible (titled, closable, never hidden).
        window.contentView = NSHostingView(rootView: SettingsPanelView(model: model))
    }

    func show() {
        show(settingID: nil)
    }

    /// Opens the panel, going to `settingID`'s tab and marking its row when
    /// it is shown. The ⌘K finder (a later card) opens settings through here.
    func show(settingID: String?) {
        if let settingID {
            model.reveal(settingID)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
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
