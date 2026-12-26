import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import SwiftUI

/// Packs: a note with `type: pack` opens as a list of what goes along with an
/// AI and what each thing costs, and not as its header.
enum PackFeature: Feature {
    static let menuID = "pack.new"

    static func install(_ host: FeatureHost) {
        register()
        host.addNoteMenuItem(FeatureMenuItem(id: menuID, title: "New Pack", places: [.menuBar, .more]) { $0.newPack() })
    }

    /// Once for the app. Every window made installs its features, and a test
    /// may have emptied the table.
    static func register() {
        guard LibraryKindViews.table[.pack] == nil else { return }
        LibraryKindViews.table[.pack] = { AnyView(PackView(note: $0)) }
        let before = LibraryKindViews.kindOf
        LibraryKindViews.kindOf = { id, text in isPack(id, text) ? .pack : before(id, text) }
    }

    /// Only in Context's own vault: the engine opens no pack of a linked one.
    static func isPack(_ id: LibraryItemID, _ text: String) -> Bool {
        guard id.filePath == nil else { return false }
        if case .linked(let ref) = id, ref.vaultID != Workspace.baseSourceID { return false }
        return PackManifest(parsing: text) != nil
    }
}

extension ContextWindowController {
    /// An empty pack in Scratch, open in the Library.
    func newPack() {
        do {
            // The file goes by the heading, so that naming the pack names both.
            var name = "New pack", number = 1
            while FileManager.default.fileExists(atPath: workspace.vault.scratch.appendingPathComponent(name + ".md").path) {
                number += 1
                name = "New pack \(number)"
            }
            guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: PackManifest().writing(into: "# \(name)\n"))) else { return }
            try workspace.apply(.renameNote(.scratch, id: id, name: name))
            library.show(selecting: .note(.scratch, id))
        } catch { NSSound.beep() }
    }
}
