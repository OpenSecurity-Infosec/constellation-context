import ContextDomain
import ContextVault
import Foundation

/// What the person decides about which parts of a file AIs may read. `file` is
/// relative to the vault. `basedOn` is the companion they were looking at; if
/// it is another by now, nothing happens and it throws `CompanionError.conflict`.
public enum CompanionCommand: Equatable, Sendable {
    case save(CompanionStore.Change, file: String, basedOn: Companion?)
    /// "Yes": marks left behind by another name belong to this file.
    case reattach(Companion, file: String, fileHash: String)
    /// "No", for a companion that has this file's name already.
    case startOver(Companion, file: String, fileHash: String)
    /// Undo, and redo with `step.reversed`.
    case putBack(CompanionStep)
}

public struct CompanionSaved: Equatable, Sendable {
    /// Nil when there is still nothing worth a note, and after `putBack`.
    public let companion: Companion?
    /// `putBack(step)` takes this one change back.
    public let step: CompanionStep
}

extension Workspace {
    /// Call it off the main thread.
    func applyCompanion(_ command: CompanionCommand) throws -> CompanionSaved {
        var store = CompanionStore(base: vault, linkedFolders: linkedFolders)
        store.swap = swap
        switch command {
        case .save(let change, let path, let old):
            let new = try store.save(change, for: visible(path), basedOn: old)
            return CompanionSaved(companion: new, step: CompanionStep(from: old, to: new))
        case .reattach(let old, let path, let hash):
            let file = try visible(path), new = try store.reattach(old, to: file, fileHash: hash)
            return CompanionSaved(companion: new, step: CompanionStep(from: old, to: new, takenOverBy: file))
        case .startOver(let old, let path, let hash):
            let new = try store.startOver(old, for: visible(path), fileHash: hash)
            return CompanionSaved(companion: new, step: CompanionStep(from: old, to: new))
        case .putBack(let step):
            try store.putBack(step)
            return CompanionSaved(companion: nil, step: step.reversed)
        }
    }

    /// Only places a person sees, and only in the vault.
    private func visible(_ path: String) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let url = vault.url(forRelativePath: path)
        guard !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }), Self.isInsideVault(url, root: vault.root) else {
            throw CompanionError.notAllowed
        }
        return url
    }

    // MARK: - Files that move take their companion along

    /// `move` gives the place where the file is now.
    func taking(companionOf file: URL, to new: URL, _ move: () throws -> Void) throws {
        let companion = try CompanionMove(of: file, to: new, in: CompanionStore(base: vault, linkedFolders: []))
        try companion.begin()
        do { try move() } catch {
            companion.cancel()
            throw error
        }
        companion.finish()
    }

    /// The file is in the trash already. Nothing there reaches an AI, and a
    /// companion that can't follow keeps its place, where a restored file
    /// finds it.
    func trashCompanion(of file: URL, now trashed: URL) {
        guard let companion = try? CompanionMove(of: file, toTrash: trashed, in: CompanionStore(base: vault, linkedFolders: [])),
              (try? companion.begin()) != nil else { return }
        companion.finish()
    }

    /// The marks are in place before the file is. `move` gets the place they
    /// were put for, and says where the file went.
    func bringingBack(_ trashed: URL, to folder: URL, _ move: (URL) throws -> URL?) throws {
        let store = CompanionStore(base: vault, linkedFolders: [])
        let file = NoteFileName.available(stem: trashed.deletingPathExtension().lastPathComponent, ext: trashed.pathExtension, in: folder)
        let companion = try CompanionMove(of: trashed, fromTrashTo: file, in: store)
        try companion.begin()
        let place: URL?
        do { place = try move(file) } catch {
            companion.cancel()
            throw error
        }
        guard let place else { return companion.cancel() }
        companion.finish()
        // Another program took the name in that moment.
        guard place.lastPathComponent != file.lastPathComponent, let last = try? CompanionMove(of: file, to: place, in: store),
              (try? last.begin()) != nil else { return }
        last.finish()
    }

    func trashNote(_ store: NoteStore, _ id: UUID) {
        let old = store.fileURL(id: id)
        store.trash(id: id)
        if let old, let now = store.fileURL(id: id), now != old { trashCompanion(of: old, now: now) }
    }

    /// Throws when it can't have its marks back, and then it stays in the
    /// trash. Without `now` an expired note comes back too.
    func restoreNote(_ store: NoteStore, _ id: UUID, now: Date?) throws -> NoteStore.BulkRestoreResult {
        func restore() -> NoteStore.BulkRestoreResult {
            if let now { return store.restoreMany(ids: [id], now: now) }
            store.restore(id: id)
            return NoteStore.BulkRestoreResult(restored: 1, skippedExpired: 0)
        }
        guard store.note(id: id)?.isTrashed == true, let old = store.fileURL(id: id) else { return restore() }
        var result = NoteStore.BulkRestoreResult(restored: 0, skippedExpired: 0)
        try bringingBack(old, to: store.folder) { _ in
            result = restore()
            let place = store.fileURL(id: id)
            return place == old ? nil : place
        }
        return result
    }

    func destroyNote(_ store: NoteStore, _ id: UUID) {
        let file = store.note(id: id)?.isTrashed == true ? store.fileURL(id: id) : nil
        store.destroy(id: id)
        if let file { CompanionMove.forget(file, in: vault) }
    }

    /// The name a note or document gets. It always keeps the file's ending:
    /// a script isn't a note because somebody forgot to type it.
    static func renamed(_ file: URL, _ name: String) -> URL {
        let ending = file.pathExtension
        let isWhole = ending.isEmpty || name.lowercased().hasSuffix("." + ending.lowercased())
        return file.deletingLastPathComponent().appendingPathComponent(isWhole ? name : name + "." + ending)
    }
}
