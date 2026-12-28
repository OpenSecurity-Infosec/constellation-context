/// The paragraphs around the one being written step back, on pages of finished
/// writing (boards 37 to 39). The work is in `Editor/WritingFocus.swift`. No
/// switch: which pages these are is said in Settings → Writing.
enum WritingFocusFeature: Feature {
    static let id = "writingFocus"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in WritingFocus() }
    }
}
