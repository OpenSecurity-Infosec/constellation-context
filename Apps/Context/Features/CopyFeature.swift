import AppKit
import ContextAI
import ContextStore

/// Try it on a copy (board 31): an AI changes a copy of a note as much as it
/// likes, and the person drags over the pieces they want. The work is in
/// `Apps/Context/Copies`; this puts the item in the Note menu.
enum CopyFeature: Feature {
    static let id = "copy"
    static let menuID = "copy.open"

    static func install(_ host: FeatureHost) {
        host.addNoteMenuItem(FeatureMenuItem(id: menuID, title: "Try on a Copy…") { $0.tryOnACopy() })
    }
}

extension ContextWindowController {
    /// For the note in the window that has the keyboard: the Library's page or
    /// the overlay's.
    @discardableResult
    func tryOnACopy(_ environment: CopyEnvironment = .live) -> NSWindow? {
        let own = editor.view, view = NSApp.keyWindow?.firstResponder as? ContextTextView ?? own
        guard let note = view?.heldPage?.openEditor.note ?? editor.note else { NSSound.beep(); return nil }
        openNotes.beforeChange()
        // Not a clipping, and nothing in a linked vault.
        guard let path = openNotes.url(of: note).flatMap(workspace.vault.relativePath(of:)), workspace.textForCopy(of: path) != nil else {
            aiState = .failed("Only notes in Context’s own vault can be tried on a copy.")
            render(preservingFocus: true)
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
        return features.windows.show(id: "\(CopyFeature.menuID).\(note)") {
            let model = CopyModel(note: note, notes: openNotes, environment: environment)
            model.onChanged = { [weak self] path in
                // A project's page goes to the file its AIs read.
                let parts = path.split(separator: "/")
                guard let self, parts.count > 2, parts[0] == "Projects" else { return }
                projects.refreshSoon(workspace.project(String(parts[1])), workspace: workspace)
            }
            return CopyWindowController(model: model, index: index).window
        }
    }
}
