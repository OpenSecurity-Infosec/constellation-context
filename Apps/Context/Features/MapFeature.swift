import AppKit
import ContextStore
import ContextVault

/// The live map (board 14): the notes as a network, and the way of each AI
/// through it as it reads. The work is in `Apps/Context/Map`; this puts the
/// item in the Window menu.
enum MapFeature: Feature {
    static let menuID = "map.live"

    static func install(_ host: FeatureHost) {
        host.addWindowMenuItem(FeatureMenuItem(id: menuID, title: "Live Map") { $0.showLiveMap() })
    }
}

extension ContextWindowController {
    @discardableResult
    func showLiveMap() -> NSWindow {
        NSApp.activate(ignoringOtherApps: true)
        return features.windows.show(id: MapFeature.menuID) {
            let memory = features.store[MapFeature.menuID] as? MapMemory ?? MapMemory()
            features.store[MapFeature.menuID] = memory
            let model = MapModel(source: { [weak self] in
                guard let self, let reader = self.index?.reader else { return nil }
                return MapSource(reader: reader, vault: self.workspace.vault)
            }, memory: memory)
            return MapWindowController(model: model, index: index) { [weak self] in self?.openFromMap($0) ?? false }.window
        }
    }

    /// Notes open where notes open, every other file in the Library.
    private func openFromMap(_ path: String) -> Bool {
        if openNote(path: path) { return true }
        guard index?.isThere(path) == true else { return false }
        let isNote = (path as NSString).pathExtension.lowercased() == "md"
        library.show(selecting: isNote ? .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path)) : .file(path))
        return true
    }
}
