/// The writer (boards 37 and 38): faded suggestions on every page, see
/// `Writer/WriterExtension.swift`. It adds no menu item, tile or setting of
/// its own; Settings → Writing and Settings → Keys are the switches.
enum WriterFeature: Feature {
    static let id = "writer"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in WriterExtension() }
    }
}
