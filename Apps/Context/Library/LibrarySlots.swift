import ContextDocuments
import ContextDomain
import ContextIndex
import SwiftUI

// Three places where a later feature plugs into the Library without editing it.
// Each table is empty or has one entry today; adding a line is the whole change.

// MARK: - Files

/// Makes the pane for one kind of file, or nil to leave it to `FilePane.make`.
typealias FilePaneMaker = @MainActor (FoundFile, FileHost) -> FilePane?

/// A maker per kind of file, asked first. Code, notes tables and the like
/// register here.
@MainActor
enum FilePaneMakers {
    static var table: [DocumentKind: FilePaneMaker] = [:]

    static func pane(for file: FoundFile, host: FileHost) -> FilePane? {
        table[file.format.kind]?(file, host)
    }
}

// MARK: - Notes of a kind

/// What a kind-specific view is given about the open note.
struct LibraryNoteContext {
    let id: LibraryItemID
    let text: String
    let kind: AIFileKind
    unowned let model: LibraryModel
}

/// A view in place of the plain page for a note that is a pack, a skill, a
/// voice and so on. `kindOf` says which kind a note is; nothing registers one
/// until a feature needs it.
@MainActor
enum LibraryKindViews {
    static var table: [AIFileKind: (LibraryNoteContext) -> AnyView] = [:]
    static var kindOf: (_ id: LibraryItemID, _ text: String) -> AIFileKind? = { _, _ in nil }
    /// The small words in the middle of the header over such a page, where they
    /// are not simply the kind's name: "Skills".
    static var titles: [AIFileKind: String] = [:]

    /// Kinds whose page has the editor in it: ⌘E turns the page itself to its
    /// text, as in a plain note.
    static var editInPlace: Set<AIFileKind> = []

    static func view(for id: LibraryItemID, text: String, model: LibraryModel) -> AnyView? {
        guard let kind = kindOf(id, text), let make = table[kind] else { return nil }
        return make(LibraryNoteContext(id: id, text: text, kind: kind, model: model))
    }

    /// Whether the note has a screen of its own.
    static func has(_ id: LibraryItemID?, text: String) -> Bool {
        guard let id, let kind = kindOf(id, text) else { return false }
        return table[kind] != nil
    }

    /// Whether that screen takes the place of the page: ⌘E changes from it to
    /// the plain editor.
    static func replacesPage(_ id: LibraryItemID?, text: String) -> Bool {
        guard has(id, text: text), let id, let kind = kindOf(id, text) else { return false }
        return !editInPlace.contains(kind)
    }

    /// The word in the middle of the title row: "Pack", "Skills".
    static func title(for id: LibraryItemID?, text: String) -> String? {
        guard has(id, text: text), let id else { return nil }
        return kindOf(id, text).map { titles[$0] ?? $0.rawValue.capitalized }
    }
}

// MARK: - Side panels

/// A panel beside the canvas, with the header tile that opens it.
@MainActor
struct LibraryAccessory: Identifiable {
    let id: String
    var icon: CtxIcon
    var label: String
    var help: String
    /// The key the tooltip names after `help`, as it is set now.
    var key: KeySlot?
    var identifier: String
    var isOpen: @MainActor (LibraryModel) -> Bool
    var toggle: @MainActor (LibraryModel) -> Void
    var width: (_ window: CGFloat) -> CGFloat
    var view: @MainActor (LibraryModel) -> AnyView

    var tooltip: String { key.map { "\(help) (\(KeyHints.shared.text($0)))" } ?? help }

    /// What the AI reads: the first one, and its tile is the eye.
    static let aiReading = LibraryAccessory(
        id: "ai.reading", icon: .eye, label: "What the AI reads", help: "What the AI reads", key: .whatTheAIGets,
        identifier: "library.ai.button",
        isOpen: { $0.ai.isOpen }, toggle: { $0.toggleAIReading() },
        width: { AIReadingPanel.width(in: $0) },
        view: { AnyView(AIReadingPanel(model: $0.ai)) })
}

@MainActor
enum LibraryAccessories {
    static var all: [LibraryAccessory] = [.aiReading]
    static var open: (LibraryModel) -> LibraryAccessory? = { model in all.first { $0.isOpen(model) } }
}

// MARK: - Above a pane

/// Views drawn over whatever the canvas shows: a lasso, a pointer.
@MainActor
enum LibraryOverlays {
    static var all: [(LibraryModel) -> AnyView?] = []
}
