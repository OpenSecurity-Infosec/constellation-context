import AppKit
import ContextDomain
import ContextStore
import ContextVault

/// Knows every open editor, so that the text a person has open always
/// follows the note's file and no key puts old text back.
///
/// Every key goes straight into the note's record (the pad's `NoteStore`, or
/// a `Page` here for the Library's other notes), so a change from elsewhere
/// always meets everything typed. The disk is looked at when Context or a
/// window comes forward, when a watcher reports a change, around an AI's
/// change, and on each save; never for a key.
///
/// Call `beforeChange()` ahead of anything that changes notes behind the
/// editors (an AI's edit kept or undone) and `afterChange()` when it is done.
///
/// A note deleted outside stays on the page. Typing on brings it back, whole;
/// leaving it lets it go. One renamed in its folder is followed.
///
/// Notes in linked vaults are different: their connector may be slow or
/// offline, so nothing waits for them. `beforeChange()` starts the save and
/// returns. What is typed stays on the page and in memory until a save gets
/// through. No AI edit reaches these vaults.
@MainActor
final class OpenNotes: NSObject {
    /// A note that is in no pad: a project document, another file in the base
    /// vault, or a linked note.
    private struct Page {
        var text: String
        /// The file's text as last read or written.
        var saved: String
        var isDirty: Bool { !TextEdit.same(text, saved) }
    }

    private struct Weak { weak var editor: OpenEditor? }

    private let workspace: () -> Workspace
    private var registered: [Weak] = []
    private var pages: [LibraryItemID: Page] = [:]
    /// Names of open notes, for putting one back under its own.
    private var stems: [LibraryItemID: String] = [:]
    /// Notes and documents seen at the last look, to tell a renamed one.
    private var known: [Pad: Set<LibraryItemID>] = [:]
    private var pendingSave: DispatchWorkItem?

    /// After typing was written.
    var onSaved: (() -> Void)?
    /// Starts saving a linked note through its connector.
    var saveLinked: ((LibraryItemID) -> Void)?
    /// Starts reading a linked note again through its connector.
    var readLinked: ((LibraryItemID) -> Void)?

    init(workspace: @escaping () -> Workspace) {
        self.workspace = workspace
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(cameForward), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(cameForward), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(quitting), name: NSApplication.willTerminateNotification, object: nil)
    }

    private var editors: [OpenEditor] { registered.compactMap(\.editor) }

    func register(_ editor: OpenEditor) {
        registered.removeAll { $0.editor == nil }
        registered.append(Weak(editor: editor))
    }

    // MARK: - Around a change

    /// Everything typed is in the store and on disk when this returns, along
    /// with what other apps wrote. Text still being composed is not typed yet;
    /// it is left alone and joins in when it is done.
    func beforeChange() {
        save()
        checkFiles()
    }

    /// Every open editor shows what the store has now. Whatever changed since
    /// `beforeChange()` is one undo step of its own.
    func afterChange() {
        for id in openIDs { readFile(id) }
        followAll(asStep: true)
    }

    // MARK: - Changes from outside

    /// For a file watcher. Paths are full, or relative to the base vault; none
    /// at all means anything may have changed.
    func noteFilesChanged(paths: [String]) {
        let vault = workspace().vault
        let real = BaseVault(root: vault.root.resolvingSymlinksInPath())
        let changed = paths.compactMap { path -> String? in
            guard path.hasPrefix("/") else { return path }
            let url = URL(fileURLWithPath: path)
            return vault.relativePath(of: url) ?? real.relativePath(of: url.resolvingSymlinksInPath())
        }.map { ($0 as NSString).deletingLastPathComponent }
        // By folder, because a renamed note arrives under a name not known here.
        let folders = Set(openIDs.compactMap(url(of:)).compactMap(vault.relativePath(of:)).map { ($0 as NSString).deletingLastPathComponent })
        if paths.isEmpty || !folders.isDisjoint(with: changed) { checkFiles() }
    }

    @objc private func cameForward(_ notification: Notification) {
        if let window = notification.object as? NSWindow, !editors.contains(where: { $0.window === window }) { return }
        checkFiles()
    }

    @objc private func quitting(_ notification: Notification) {
        editors.forEach { $0.commitComposition() }
        save()
    }

    /// Reads what other apps did to the open notes.
    func checkFiles() {
        for pad in openPads { workspace().store(for: pad).reloadFromDisk() }
        for editor in editors {
            guard let id = editor.note else { continue }
            guard Self.isLocal(id) else {
                readLinked?(id)
                continue
            }
            readFile(id)
            if text(of: id) == nil || (pages[id] != nil && isMissing(id)), let new = renamed(id, text: editor.text) {
                if let page = pages.removeValue(forKey: id) { pages[new] = page }
                editor.moved(to: new)
            }
        }
        followAll(asStep: false)
        remember()
    }

    /// The note that was `id`: the only one in its folder that wasn't there at
    /// the last look and has the same text.
    private func renamed(_ id: LibraryItemID, text: String) -> LibraryItemID? {
        guard !text.isEmpty else { return nil }
        let candidates: [LibraryItemID]
        switch id {
        case .note(let pad, _):
            let before = known[pad] ?? []
            candidates = workspace().store(for: pad).liveNotes
                .filter { TextEdit.same($0.text, text) }.map { .note(pad, $0.id) }.filter { !before.contains($0) }
        case .doc(let project, _):
            let before = known[.project(project)] ?? [], saved = pages[id]?.saved
            candidates = documents(project).filter { !before.contains($0) && read($0) == saved }
        case .linked:
            return nil
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private func remember() {
        var stems: [LibraryItemID: String] = [:]
        for id in openIDs { stems[id] = url(of: id)?.deletingPathExtension().lastPathComponent ?? self.stems[id] }
        self.stems = stems
        known = [:]
        for id in openIDs {
            switch id {
            case .note(let pad, _):
                known[pad, default: []].formUnion(workspace().store(for: pad).allNotes.map { .note(pad, $0.id) })
            case .doc(let project, _):
                known[.project(project), default: []].formUnion(documents(project))
            case .linked: break
            }
        }
    }

    private func documents(_ project: String) -> [LibraryItemID] {
        workspace().project(project).documents().map { .doc(project: project, fileName: $0.lastPathComponent) }
    }

    // MARK: - Records

    /// The note's text in memory. Nil when it is gone.
    func text(of id: LibraryItemID) -> String? {
        if case .note(let pad, let note) = id {
            guard let found = workspace().store(for: pad).note(id: note), !found.isTrashed else { return nil }
            return found.text
        }
        return pages[id]?.text
    }

    /// A key's text. Memory only; the save follows when typing pauses.
    func accept(_ text: String, for id: LibraryItemID) {
        if case .note(let pad, let note) = id {
            _ = try? workspace().apply(.stageText(pad, id: note, text: text))
        } else {
            pages[id]?.text = text
        }
        scheduleSave()
    }

    func followAll(asStep: Bool) { editors.forEach { $0.follow(asStep: asStep) } }

    func follow(except typing: OpenEditor) {
        for editor in editors where editor !== typing { editor.follow() }
    }

    private var openIDs: [LibraryItemID] { editors.compactMap(\.note) }

    private var openPads: Set<Pad> {
        Set(openIDs.compactMap { if case .note(let pad, _) = $0 { pad } else { nil } })
    }

    /// Reads a note before an editor shows it. A pad's note is in the store
    /// already, and a linked one comes from its connector.
    func open(_ id: LibraryItemID) {
        if case .note = id {} else if pages[id] == nil, let text = read(id) { pages[id] = Page(text: text, saved: text) }
        readFile(id)
        stems[id] = url(of: id)?.deletingPathExtension().lastPathComponent
        switch id {
        case .note(let pad, _): known[pad] = Set(workspace().store(for: pad).allNotes.map { .note(pad, $0.id) })
        case .doc(let project, _): known[.project(project)] = Set(documents(project))
        case .linked: break
        }
    }

    /// The vault was switched: nothing here belongs to the new one.
    func forgetAll() {
        pendingSave?.cancel()
        pages = [:]
        stems = [:]
        known = [:]
    }

    // MARK: - Saving

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Writes what is typed, now. A note that can't be written stays unsaved
    /// and is tried again with the next save.
    func save() {
        pendingSave?.cancel()
        pendingSave = nil
        workspace().flushAll()
        for editor in editors {
            guard case .note(let pad, let id)? = editor.note else { continue }
            let store = workspace().store(for: pad)
            let change = store.takeOutsideChange(id: id)
            if case .keptBoth = change { editor.onKeptOther?() }
            // The file may have another app's lines as well now, also after a
            // `keptBoth`, which hides a later `merged`.
            if change != nil, change != .readOnly { store.reloadFromDisk() }
        }
        for id in Array(pages.keys) {
            if Self.isLocal(id) { saveFile(id) } else if pages[id]?.isDirty == true { saveLinked?(id) }
        }
        let open = Set(openIDs)
        pages = pages.filter { open.contains($0.key) || $0.value.isDirty }
        followAll(asStep: false)
        onSaved?()
    }

    // MARK: - Files outside the pads

    private static func isLocal(_ id: LibraryItemID) -> Bool {
        if case .linked(let ref) = id { ref.vaultID == Workspace.baseSourceID } else { true }
    }

    private func url(of id: LibraryItemID) -> URL? {
        switch id {
        case .note(let pad, let note): workspace().store(for: pad).fileURL(id: note)
        case .doc(let project, let file): workspace().project(project).docs.appendingPathComponent(file)
        case .linked(let ref): Self.isLocal(id) ? workspace().vault.url(forRelativePath: ref.noteID) : nil
        }
    }

    private func isMissing(_ id: LibraryItemID) -> Bool {
        guard Self.isLocal(id), let url = url(of: id) else { return false }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    private func read(_ id: LibraryItemID) -> String? {
        url(of: id).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Takes the file's text into its page, together with unsaved typing.
    private func readFile(_ id: LibraryItemID) {
        guard Self.isLocal(id), pages[id] != nil, let theirs = read(id) else { return }
        join(theirs, into: id)
    }

    private func join(_ theirs: String, into id: LibraryItemID) {
        guard let page = pages[id], !TextEdit.same(theirs, page.saved) else { return }
        let merged = Self.merge(base: page.saved, mine: page.text, theirs: theirs)
        if merged.clash {
            keepAside(theirs, from: id, mine: page.text)
            editors.first { $0.note == id }?.onKeptOther?()
        }
        pages[id] = Page(text: merged.text, saved: theirs)
    }

    private func saveFile(_ id: LibraryItemID) {
        guard pages[id]?.isDirty == true else { return }
        if isMissing(id) { return putBack(id) }
        guard let url = url(of: id), read(id) != nil else { return }
        readFile(id)
        guard let text = pages[id]?.text else { return }
        switch id {
        case .note: return
        case .doc(let project, let file):
            guard (try? workspace().apply(.writeDocument(project: project, fileName: file, text: text))) != nil else { return }
        case .linked(let ref):
            let date = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            guard writeBaseFile(VaultNote(ref: ref, document: MarkdownDocument(parsing: text), modified: date)) else { return }
        }
        pages[id]?.saved = text
    }

    /// The command is async for the sake of slow vaults, but the base vault is
    /// a local folder and `beforeChange()` has to know the text is in it. The
    /// work runs off the main thread and needs nothing from it.
    private func writeBaseFile(_ note: VaultNote) -> Bool {
        final class Answer: @unchecked Sendable { var done = false }
        let answer = Answer(), finished = DispatchSemaphore(value: 0), workspace = workspace()
        Task.detached {
            answer.done = (try? await workspace.apply(BaseVaultCommand.write(note))) != nil
            finished.signal()
        }
        finished.wait()
        return answer.done
    }

    // MARK: - Linked notes

    /// The connector's text for a linked note, first or later.
    func linkedRead(_ text: String, for id: LibraryItemID) {
        if pages[id] == nil { pages[id] = Page(text: text, saved: text) } else { join(text, into: id) }
        followAll(asStep: false)
    }

    func linkedSaved(_ text: String, for id: LibraryItemID) { pages[id]?.saved = text }

    func unsavedText(of id: LibraryItemID) -> String? {
        pages[id].flatMap { $0.isDirty ? $0.text : nil }
    }

    // MARK: - Nothing typed is lost

    /// Both changes to `base`. On the same words `mine` wins and `clash` is set.
    nonisolated static func merge(base: String, mine: String, theirs: String) -> (text: String, clash: Bool) {
        let outside = TextEdit.between(base, theirs, wholeWords: true)
        let fitted = TextEdit.fit(weak: outside, strong: TextEdit.between(base, mine, wholeWords: true))
        return (fitted.weak.applied(to: mine), fitted.clash)
    }

    /// The person types on in a note that was deleted: it exists again, with
    /// what the page said.
    func bringBack(_ id: LibraryItemID, text: String, in editor: OpenEditor) {
        guard case .note(let pad, let note) = id else { return }
        if workspace().store(for: pad).note(id: note) != nil {
            _ = try? workspace().apply(.restore(pad, id: note))
        } else if let new = create(pad, text: text, name: stems[id]) {
            stems[new] = stems[id]
            editor.moved(to: new)
        }
    }

    /// A document deleted while it had unsaved typing goes back where it was;
    /// another file goes to Scratch, where Context can make notes.
    private func putBack(_ id: LibraryItemID) {
        guard let page = pages[id] else { return }
        var new: LibraryItemID?
        switch id {
        case .note: return
        case .doc(let project, let file):
            new = addDocument(project, text: page.text, name: (file as NSString).deletingPathExtension)
        case .linked:
            new = create(.scratch, text: page.text, name: stems[id])
        }
        guard let new else { return }
        pages[id] = nil
        if case .note = new {} else { pages[new] = Page(text: page.text, saved: page.text) }
        for editor in editors where editor.note == id { editor.moved(to: new) }
    }

    /// Keeps a version the person's typing is about to replace, as the store
    /// does on a save: beside the note, named "(conflict)". For a file in no
    /// pad and for a linked note, whose vault Context never adds to, it goes
    /// to Scratch.
    func keepAside(_ other: String, from id: LibraryItemID, mine: String) {
        guard !other.isEmpty else { return }
        var other = other
        // A version from before the note was marked private is as private.
        if NotePrivacy.isPrivate(text: mine), !NotePrivacy.isPrivate(text: other) {
            other = "---\nprivate: true\n---\n" + other
        }
        let name = (url(of: id)?.deletingPathExtension().lastPathComponent ?? stems[id] ?? "Note") + " (conflict)"
        switch id {
        case .note(.project(let project), _), .doc(let project, _): _ = addDocument(project, text: other, name: name)
        case .note(let pad, _): _ = create(pad, text: other, name: name)
        case .linked: _ = create(.scratch, text: other, name: name)
        }
    }

    private func create(_ pad: Pad, text: String, name: String?) -> LibraryItemID? {
        let workspace = workspace()
        // A project has one context note; another one there now is not ours to
        // write over, and the typing joins it.
        if pad.isProject, let other = workspace.store(for: pad).liveNotes.first { return .note(pad, other.id) }
        guard case .note(let id)? = try? workspace.apply(.createNote(pad, text: "")) else { return nil }
        // Set, not created with: that way a clipboard entry doesn't expire.
        if !text.isEmpty { _ = try? workspace.apply(.setText(pad, id: id, text: text)) }
        if let name, !pad.isProject {
            for n in 1...50 {
                if (try? workspace.apply(.renameNote(pad, id: id, name: n == 1 ? name : "\(name) \(n)"))) != nil { break }
            }
        }
        return .note(pad, id)
    }

    /// The command copies a file in, so the text passes through one.
    private func addDocument(_ project: String, text: String, name: String) -> LibraryItemID? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("context-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name + ".md")
        let before = Set(documents(project))
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? Data(text.utf8).write(to: file)) != nil,
              (try? workspace().apply(.addDocument(project: project, file: file))) != nil
        else { return nil }
        return documents(project).first { !before.contains($0) }
    }
}
