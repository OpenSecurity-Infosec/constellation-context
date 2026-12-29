import ContextDomain
import ContextVault
import Foundation

/// A note's file, found by its path in the base vault.
struct TurnNote {
    /// The path as the disk spells it, so one note has one name here.
    let path: String
    let url: URL
    var bytes: [UInt8]
    var padID: UUID?

    /// A write replaces the file and needs only the folder's
    /// permission, so a locked note has to be asked about.
    var isReadOnly: Bool { FileManager.default.isReadOnlyFile(at: url) }
    var version: String { NoteVersion.of(bytes) }
    var text: String { String(decoding: bytes, as: UTF8.self) }
}

extension Workspace {
    /// The note with the person's latest typing in it, or nil. Refuses paths
    /// that leave the vault, also through a link, and hidden folders, the
    /// trash and the clipboard, which no AI may reach.
    func turnNote(_ path: String) -> TurnNote? {
        guard let (found, url) = resolve(path) else { return nil }
        let store = turnStore(for: found)
        if let store {
            // Reload first: if another app wrote the file while there is
            // unsaved typing, the store then keeps both.
            store.reloadFromDisk()
            store.flush()
        }
        guard let data = try? Data(contentsOf: url), String(validating: data, as: UTF8.self) != nil else { return nil }
        return TurnNote(path: found, url: url, bytes: Array(data), padID: store?.loadedID(at: url))
    }

    /// Check after reading as well: autosave can finish between reading the
    /// file and checking the lock. The bytes then have to match the new file.
    func planIsCurrent(_ note: TurnNote, handedAs original: UUID? = nil) -> Bool {
        guard let id = note.padID else { return false }
        let edits = PlanEdits(vault)
        if let original, original != id, !edits.isClear(original) { return false }
        return edits.isClear(id) && (try? Data(contentsOf: note.url)) == Data(note.bytes) && edits.isClear(id)
    }

    /// Replaces the note's bytes. False when the disk refused or typing came
    /// in at the same moment; the person's text is then what is in the file.
    /// Check `isReadOnly` first.
    func write(_ bytes: [UInt8], to note: TurnNote) -> Bool {
        let data = Data(bytes)
        guard FileSave.replace(Data(note.bytes), with: data, at: note.url, hidden: vault.hiddenList.tags(), swap: swap) else { return false }
        turnStore(for: note.path)?.reloadFromDisk()
        return (try? Data(contentsOf: note.url)) == data
    }

    /// Whether the file at `path` is, byte for byte, one with this hash. Costs
    /// one look at the file's size when it isn't. Saves no typing.
    func noteFile(_ path: String, has hash: String, size: Int) -> Bool {
        guard let url = resolve(path)?.url,
              (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == size,
              let data = try? Data(contentsOf: url)
        else { return false }
        return NoteVersion.fullHash(data) == hash
    }

    func resolve(_ path: String) -> (path: String, url: URL)? {
        func allowed(_ path: String) -> Bool {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            return parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
                && path.lowercased().hasSuffix(".md")
                && !path.utf8.contains(0)
                && parts.first?.lowercased() != vault.clipboard.lastPathComponent.lowercased()
        }
        func canonical(_ url: URL) -> String? {
            (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
        }
        guard allowed(path),
              let root = canonical(vault.root),
              let real = canonical(vault.url(forRelativePath: path)),
              real.hasPrefix(root + "/")
        else { return nil }
        let found = String(real.dropFirst(root.count + 1))
        let url = vault.url(forRelativePath: found)
        guard allowed(found), (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return (found, url)
    }

    /// The pad that holds this file in memory, if one does.
    private func turnStore(for path: String) -> NoteStore? {
        let parts = path.split(separator: "/").map(String.init)
        if parts.count == 2, parts[0] == vault.scratch.lastPathComponent { return store(for: .scratch) }
        if parts.count == 3, parts[0] == vault.projects.lastPathComponent { return store(for: .project(parts[1])) }
        return nil
    }
}
