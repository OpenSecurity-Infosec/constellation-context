/// Tables of notes inside a note (board 3), its front matter as one quiet
/// line under the title, and the notes that link to it below the text. See
/// `NoteTables/NoteTableExtension.swift`. It adds no menu item or setting: a
/// table is there because the note says so (`![[Findings.base]]`).
enum NotesTableFeature: Feature {
    static let id = "note.tables"

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: id) { _ in NoteTableExtension() }
    }
}
