import AppKit

/// A lens held over the page: for the client, where it's from, what changed,
/// risky (board 25). The work is in `Apps/Context/Lens`. The same menu item
/// puts it away.
enum LensFeature: Feature {
    static let id = "lens"
    static let menuID = "lens.open"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in LensExtension() }
        host.addWindowMenuItem(FeatureMenuItem(id: menuID, title: "Lens", key: "l", modifiers: [.command, .option]) { controller in toggle(in: controller) })
    }

    /// In the window that has the keyboard: the Library's page or the overlay's.
    private static func toggle(in controller: ContextWindowController) {
        let own = controller.editor.view
        // The lens has the keyboard itself while it is held.
        let responder = NSApp.keyWindow?.firstResponder as? NSView
        let view = responder as? ContextTextView ?? responder.flatMap { page(under: $0) } ?? own
        guard let lens = view?.extensions.lazy.compactMap({ $0 as? LensExtension }).first else { return NSSound.beep() }
        guard let why = lens.toggle() else { return }
        guard view === own else { return NSSound.beep() }
        controller.aiState = .failed(why)
        controller.render(preservingFocus: true)
    }

    /// The page a view lies over.
    static func page(under view: NSView) -> ContextTextView? {
        var next: NSView? = view
        while let now = next {
            if let scroll = now as? NSScrollView, let page = scroll.documentView as? ContextTextView { return page }
            next = now.superview
        }
        return nil
    }
}
