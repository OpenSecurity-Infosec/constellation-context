import AppKit
import ContextAI
import ContextAutomation
import ContextDocuments
import ContextIndex
import ContextStore
import Foundation

/// What the pack screen reaches outside itself. Tests put fakes here; the app
/// sets the index when it starts.
@MainActor
struct PackEnvironment {
    static var current = PackEnvironment()

    var assembler = PackAssembler()
    /// Where tags are looked up. Until the app says, a place with nothing.
    var indexURL = FileManager.default.temporaryDirectory.appendingPathComponent("context-no-index.sqlite")
    var client: () -> ModelClient = { AIConfig.client(for: .ask) }
    var pasteboard: () -> NSPasteboard = { .general }
    var now: @Sendable () -> Date = { Date() }
    var openSettings: () -> Void = { SettingsWindowController.shared.show(settingID: "aiModel") }

    /// A copy leaves Context for good, so Client data is asked about first.
    var mayCopy: (_ name: String, NSWindow?) async -> Bool = { name, window in
        guard let window else { return false }
        let alert = NSAlert()
        alert.messageText = "“\(name)” is marked Client data"
        alert.informativeText = "A copy can go to any AI you paste it into, not only to the ones listed here. Passwords and keys are blacked out, and pictures stay behind."
        alert.addButton(withTitle: "Copy")
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    /// Which pages of a PDF, as the person writes them. Nil: never mind.
    var askPages: (_ name: String, _ now: String, NSWindow?) async -> String? = { name, now, window in
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = "Which pages of “\(name)” go along?"
        alert.informativeText = "Such as 3, 4 or 1-5. Leave it empty for all of them."
        let field = NSTextField(string: now)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Use These Pages")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func context(_ workspace: Workspace, app: ClientApp = .unknown, agent: String? = nil) -> ToolContext {
        ToolContext(workspace: workspace, now: now, app: app, indexURL: indexURL, registry: .context, agent: agent)
    }
}
