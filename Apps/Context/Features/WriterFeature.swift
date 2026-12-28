import AppKit

/// The writer (boards 37 to 39): faded suggestions on every page, see
/// `Writer/WriterExtension.swift`. Settings → Writing and Settings → Keys are
/// the switches. The menu item opens what holding ⌥ over the faded words
/// opens, for someone who doesn't use a pointer.
enum WriterFeature: Feature {
    static let id = "writer"
    static let menuID = "writer.from"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in WriterExtension() }
        host.addNoteMenuItem(FeatureMenuItem(id: menuID, title: "What It\u{2019}s Writing From", places: [.menuBar]) { controller in open(in: controller) })
    }

    /// In the window that has the keyboard: the Library's page or the overlay's.
    private static func open(in controller: ContextWindowController) {
        let own = controller.editor.view, view = NSApp.keyWindow?.firstResponder as? ContextTextView ?? own
        guard let writer = view?.extensions.lazy.compactMap({ $0 as? WriterExtension }).first else { return NSSound.beep() }
        guard let why = writer.openPanel() else { return }
        guard view === own else { return NSSound.beep() }
        controller.aiState = .failed(why)
        controller.render(preservingFocus: true)
    }
}
