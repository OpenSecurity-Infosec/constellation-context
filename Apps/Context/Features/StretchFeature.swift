import AppKit

/// Pull a paragraph longer or shorter (board 26). The work is in
/// `Apps/Context/Stretch`; the grip shows itself under the pointer. The menu
/// item is the same for someone who doesn't use a pointer.
enum StretchFeature: Feature {
    static let id = "stretch"
    static let menuID = "stretch.open"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in StretchExtension() }
        host.addEditMenuItem(FeatureMenuItem(id: menuID, title: "Stretch Paragraph") { controller in open(in: controller) })
    }

    /// In the window that has the keyboard: the Library's page or the overlay's.
    private static func open(in controller: ContextWindowController) {
        let own = controller.editor.view, view = NSApp.keyWindow?.firstResponder as? ContextTextView ?? own
        guard let part = view?.extensions.lazy.compactMap({ $0 as? StretchExtension }).first else { return NSSound.beep() }
        guard let why = part.openAtCaret() else { return }
        guard view === own else { return NSSound.beep() }
        controller.aiState = .failed(why)
        controller.render(preservingFocus: true)
    }
}
