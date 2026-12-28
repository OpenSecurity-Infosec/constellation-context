import ContextDomain
import ContextVault
import Foundation

extension Workspace {
    /// Every copy there is, the newest first.
    public func copies() -> [NoteCopy] { CopyFiles(vault: vault).all() }

    /// Another answer means that `copies()` has one too. Reads no copy.
    public func copiesVersion() -> [String] { CopyFiles(vault: vault).version() }

    /// The text a copy of this note is made from: with the person's latest
    /// typing, as `apply` would change it. Nil when it is no note of the base
    /// vault, or a clipping.
    public func textForCopy(of path: String) -> String? { try? openNote(path).text }

    /// The same for a note that is known. Looks at its file and no other, so it
    /// takes no longer in a pad with thousands of notes. `isNews` when another
    /// program had changed it: open pages must follow then.
    public func textForCopy(of id: UUID, in pad: Pad) -> (text: String?, isNews: Bool) {
        let store = store(for: pad), isNews = store.reload(id: id)
        guard let note = store.note(id: id), !note.isTrashed, let path = store.fileURL(id: id).flatMap(vault.relativePath(of:)), Self.isNotePath(path) else { return (nil, isNews) }
        return (note.text, isNews)
    }

    func applyCopy(_ command: CopyCommand) throws -> CommandResult {
        let files = CopyFiles(vault: vault)
        switch command {
        case .keep(let copy):
            try files.save(copy)
            return .none
        case .throwAway(let ids):
            for id in ids { try files.remove(id) }
            return .none
        case .take(let id, let path, let piece, let place, let cut):
            return .taken(try take(id, path, from: files, cut: cut) { $0.taking(piece, at: place) })
        case .takeAll(let id, let path):
            return .taken(try take(id, path, from: files) { $0.takingAll() })
        case .putBack(let taken):
            let note = try openNote(taken.path), now = LineEndings.plain(note.text)
            guard let text = now.isSame(as: taken.after) ? taken.before : LineMerge.merge(base: taken.after, mine: now, theirs: taken.before) else { throw WorkspaceError.changedSince }
            let whole = note.text.isSame(as: taken.fileAfter) ? taken.fileBefore : LineEndings.restored(text, like: note.text)
            try note.save(whole)
            return .taken(CopyTaken(path: taken.path, before: now, after: text, fileBefore: note.text, fileAfter: whole, keptYours: false, keptHidden: false))
        }
    }

    /// The copies of a note that got another name are still its copies.
    func copiesFollow(_ old: URL?, to new: URL?) {
        guard let old = old.flatMap(vault.relativePath(of:)), let new = new.flatMap(vault.relativePath(of:)), old != new else { return }
        let files = CopyFiles(vault: vault)
        for var copy in files.all() where copy.file(old) != nil {
            for index in copy.files.indices where copy.files[index].path == old { copy.files[index].path = new }
            try? files.save(copy)
        }
    }

    private func take(_ id: String, _ path: String, from files: CopyFiles, cut: Int? = nil, _ change: (CopyTaking) -> CopyTaking.Result?) throws -> CopyTaken {
        guard let copy = files.load(id), let file = copy.file(path) else { throw CopyError.noSuchCopy }
        let others = files.all().filter { $0.id != id }.compactMap { $0.file(path) }
        let note = try openNote(path), before = LineEndings.plain(note.text)
        guard let made = change(CopyTaking(note: before, file: file, others: others, cut: cut)) else { throw CopyError.nothingToTake }
        let whole = LineEndings.restored(made.text, like: note.text)
        try note.save(whole)
        return CopyTaken(path: path, before: before, after: made.text, fileBefore: note.text, fileAfter: whole, keptYours: made.keptYours, keptHidden: made.keptHidden)
    }

    /// A note's text now, and the way to save another. One that is open in a
    /// pad goes through its pad, so typing that isn't on the disk yet counts.
    private func openNote(_ path: String) throws -> (text: String, save: (String) throws -> Void) {
        guard Self.isNotePath(path) else { throw WorkspaceError.noSuchNote }
        if case .note(let pad, let id)? = locate(relativePath: path) {
            let store = store(for: pad)
            guard let text = store.note(id: id)?.text else { throw WorkspaceError.noSuchNote }
            return (text, { try store.update(id: id, text: $0, from: text) })
        }
        let url = vault.url(forRelativePath: path)
        guard Self.isInsideVault(url, root: vault.root), let data = try? Data(contentsOf: url) else { throw WorkspaceError.noSuchNote }
        guard let text = NoteStore.decode(data) else { throw WorkspaceError.notWritable }
        return (text, { [vault, swap] new in
            do { try FileSave(vault: vault, url: url, swap: swap).save(new, base: text) } catch FileSave.Failure.missing {
                throw WorkspaceError.noSuchNote
            } catch FileSave.Failure.locked {
                throw WorkspaceError.notWritable
            } catch FileSave.Failure.notSaved {
                throw WorkspaceError.changedSince
            }
        })
    }
}
