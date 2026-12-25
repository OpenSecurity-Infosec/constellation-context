import ContextVault
import Foundation

/// Saves a person's text to a file that is in no pad: a project document, or
/// another note in the base vault. It goes the way a pad's notes go: joined
/// with what another program wrote, put in place by `Rewrite`, and words that
/// would get lost are kept in a copy beside the file.
struct FileSave {
    enum Failure: Error { case missing, locked, notSaved }

    let vault: BaseVault
    let url: URL
    var swap: @Sendable (URL, URL) -> Int32 = VaultFile.swap

    /// `base` is the file's text that `text` was made from. Without it nothing
    /// is known about what the file has now, so words of it that aren't in
    /// `text` are kept.
    func save(_ text: String, base: String?) throws {
        let hidden = vault.hiddenList.tags()
        guard let target = Self.target(of: url, in: vault) else { throw Failure.locked }
        takeUpDrafts(of: target, beside: text)
        for _ in 0..<4 {
            if FileManager.default.isReadOnlyFile(at: target) { throw Failure.locked }
            let data: Data
            do { data = try Data(contentsOf: target) } catch CocoaError.fileReadNoSuchFile { throw Failure.missing }
            let mine = text.withoutMark, theirs = NoteStore.decode(data)
            var put = mine
            if let theirs, !theirs.isSame(as: mine) {
                let joined: NoteMerge
                if let base = base?.withoutMark {
                    joined = NoteMerge.join(base: base, mine: mine, theirs: theirs, hidden: hidden, body: LineMerge.join)
                } else {
                    let lines = Set(NoteMerge.split(LineEndings.plain(mine)))
                    joined = NoteMerge(text: mine, lost: NoteMerge.split(LineEndings.plain(theirs)).filter { !lines.contains($0) })
                }
                guard joined.lost.isEmpty || keep(data, joined.lost, beside: mine) else { throw Failure.notSaved }
                put = joined.text
            } else if theirs == nil, !keep(data, nil, beside: mine) {
                throw Failure.notSaved
            }
            if theirs?.isSame(as: put) == true { return }
            let rewrite = Rewrite(url: target, old: data, base: theirs ?? "", hidden: hidden, swap: swap) { keep($0, $1, beside: mine) }
            switch rewrite.put(put) {
            case .done: return
            case .missing: continue
            case .failed: throw Failure.notSaved
            }
        }
        throw Failure.notSaved
    }

    /// The same for every document in a folder, when the vault opens.
    static func takeUpDrafts(in folder: URL, of vault: BaseVault) {
        let drafts = VaultFile.leftDrafts(in: folder)
        guard !drafts.isEmpty else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for stem in Set(drafts.map(\.stem)) {
            let name = names.first { !$0.hasPrefix(".") && ($0 as NSString).deletingPathExtension == stem } ?? stem + ".md"
            let url = folder.appendingPathComponent(name), text = (try? Data(contentsOf: url)).flatMap(NoteStore.decode)
            FileSave(vault: vault, url: url).takeUpDrafts(of: url, beside: text ?? "")
        }
    }

    /// What a program that crashed while saving this file left: a version that
    /// had been replaced goes, any other becomes a copy.
    private func takeUpDrafts(of target: URL, beside mine: String) {
        for draft in VaultFile.leftDrafts(in: target.deletingLastPathComponent()) where draft.stem == target.deletingPathExtension().lastPathComponent {
            guard let data = try? Data(contentsOf: draft.url) else { continue }
            if draft.version == NoteStore.version(data) || data == (try? Data(contentsOf: target)) || keep(data, nil, beside: mine) {
                unlink(draft.url.path)
            }
        }
    }

    /// Puts `new` in the place of `old`. True only if the file holds `new`
    /// afterwards. A version another program saved, before or right after the
    /// swap, stays where it is, or its words are in a copy.
    static func replace(_ old: Data, with new: Data, at url: URL, hidden: HiddenFromAIs, swap: (URL, URL) -> Int32) -> Bool {
        guard let draft = try? VaultFile.draft(
            new, for: url.deletingPathExtension().lastPathComponent, in: url.deletingLastPathComponent(),
            like: url, version: NoteStore.version(old)
        ) else { return false }
        func isThere() -> Bool { (try? Data(contentsOf: url)) == new }
        let error = swap(draft, url)
        if error == ENOTSUP || error == EINVAL, (try? Data(contentsOf: url)) == old, rename(draft.path, url.path) == 0 { return isThere() }
        guard error == 0 else {
            unlink(draft.path)
            return false
        }
        // Unreadable: it stays where it is, for the next start.
        guard let found = try? Data(contentsOf: draft) else { return false }
        if found == old {
            unlink(draft.path)
            return isThere()
        }
        Rewrite.putBack(draft, found, over: new, at: url, swap: swap) { keep($0, $1, beside: (try? Data(contentsOf: url)).flatMap(NoteStore.decode) ?? "", of: url, hidden: hidden) }
        return false
    }

    /// The file to write to: `url`, or what it is a link to. Nil when that is
    /// gone, out of the vault or in a hidden folder, where nothing is written.
    static func target(of url: URL, in vault: BaseVault) -> URL? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else { return url }
        func real(_ path: String) -> String? {
            guard let found = realpath(path, nil) else { return nil }
            defer { free(found) }
            return String(cString: found)
        }
        guard let file = real(url.path), let root = real(vault.root.path), file.hasPrefix(root + "/"),
              !file.dropFirst(root.count + 1).split(separator: "/").contains(where: { $0.hasPrefix(".") })
        else { return nil }
        return URL(fileURLWithPath: file)
    }

    private func keep(_ other: Data, _ lost: [String]?, beside mine: String) -> Bool { Self.keep(other, lost, beside: mine, of: url, hidden: vault.hiddenList.tags()) }

    /// Keeps a version beside the file, unless a copy has the words already.
    private static func keep(_ other: Data, _ lost: [String]?, beside mine: String, of url: URL, hidden: HiddenFromAIs) -> Bool {
        var stem = url.deletingPathExtension().lastPathComponent, ending = url.pathExtension
        // Obsidian's boards have two endings, and are no boards without both.
        let board = ".excalidraw"
        if ending.lowercased() == "md", stem.lowercased().hasSuffix(board), stem.count > board.count {
            ending = stem.suffix(board.count - 1) + "." + ending
            stem.removeLast(board.count)
        }
        stem += " (conflict)"
        let folder = url.deletingLastPathComponent()
        let text = NoteStore.decode(other).map { NoteMerge.copy(of: $0, beside: mine, hidden: hidden) }
        let data = text.map { Data($0.utf8) } ?? other, isPrivate = text.map(hidden.hides(text:)) ?? false
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let isKept = files.contains { file in
            guard file.lastPathComponent.hasPrefix(stem), let copy = try? Data(contentsOf: file) else { return false }
            guard let lost, let text = NoteStore.decode(copy) else { return copy == data }
            return NoteMerge.holds(text, lost) && (!isPrivate || hidden.hides(text: text))
        }
        return isKept || (try? VaultFile.create(data, stem: stem, ext: ending, in: folder)) != nil
    }
}
