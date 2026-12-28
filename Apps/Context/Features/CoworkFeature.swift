/// An AI writing in the page (board 16). Its changes, Keep, Undo and Stop are
/// part of every page (`Apps/Context/HeldEdits`); this adds the cards with its
/// reasons in the margin. It has no menu item or setting.
enum CoworkFeature: Feature {
    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: "cowork.margin") { _ in MarginNotes() }
    }
}
