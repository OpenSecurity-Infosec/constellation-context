import AppKit

/// Change two things the same way, and the page offers to do the rest
/// (board 28). The work is in `Apps/Context/Twice`; it has no menu item,
/// because it only ever comes up by itself.
enum TwiceFeature: Feature {
    static let id = "twice"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in TwiceExtension() }
    }
}
