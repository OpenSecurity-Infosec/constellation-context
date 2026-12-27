import ContextDomain
import ContextStore
import SwiftUI

/// Skills (boards 42 and 43): a skill's own page in the Library, and the list
/// that says what a tag brings along while it is typed.
enum SkillFeature: Feature {
    private static var isInstalled = false

    static func install(_ host: FeatureHost) {
        EditorExtensionRegistry.register(id: "skills.tag") { _ in TagSkillsExtension() }
        guard !isInstalled else { return }
        isInstalled = true
        addPage()
    }

    static func addPage() {
        let others = LibraryKindViews.kindOf
        LibraryKindViews.kindOf = { id, text in path(of: id) != nil ? .skill : others(id, text) }
        LibraryKindViews.titles[.skill] = "Skills"
        LibraryKindViews.editInPlace.insert(.skill)
        LibraryKindViews.table[.skill] = { note in
            guard let path = path(of: note.id) else { return AnyView(EmptyView()) }
            return AnyView(SkillPage(path: path, library: note.model).id(path))
        }
    }

    /// The path of a skill's file, when that is what is open.
    static func path(of id: LibraryItemID) -> String? {
        guard case .linked(let ref) = id, ref.vaultID == Workspace.baseSourceID, folder(of: ref.noteID) != nil else { return nil }
        return ref.noteID
    }

    /// `Skills/<folder>/SKILL.md`, and nothing else, is a skill.
    nonisolated static func folder(of path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "Skills" && parts[2] == "SKILL.md" && !parts[1].isEmpty ? String(parts[1]) : nil
    }
}
