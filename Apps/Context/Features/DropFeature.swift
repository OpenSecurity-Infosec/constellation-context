/// Drop one thing on another and it becomes what fits (board 27). What there
/// is stands in one table, `DropRule.all`: a photo on a table of notes makes
/// rows, and an error message on a code file shows the fix. See
/// `Drop/DropExtension.swift` and `Drop/FixDrop.swift`. Everything else is
/// dropped as it always was, and so is everything with ⌥ held.
enum DropFeature: Feature {
    static let id = "drop"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in DropExtension() }
        CodePageParts.register(id: id) { FixDrop($0) }
    }
}
