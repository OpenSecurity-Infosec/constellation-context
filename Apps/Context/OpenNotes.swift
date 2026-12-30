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
/// change, and on each save; never for a key. A file that is suddenly empty
/// or unreadable gets one more look a moment later, and counts only then.
///
/// Call `beforeChange()` ahead of anything that changes notes behind the
/// editors (an AI's edit kept or undone) and `afterChange()` when it is done.
///
/// A file is known by its number on its volume (`FileIdentity`). While its
/// path exists it is the note; after that it is looked up by number, and a
/// file renamed or moved in the vault is followed with what was typed. A note
/// deleted outside stays on the page. Typing on brings it back, whole; leaving
/// it lets it go.
///
/// Editors hold LF only. The record has the file's own line endings.
///
/// Notes in linked vaults are different: their connector may be slow or
/// offline, so nothing waits for them. `beforeChange()` starts the save and
/// returns. What is typed stays on the page and in memory until a save gets
/// through. When it can't, because Context quits or the vault isn't linked any
/// more, it becomes a note in Scratch. No AI edit reaches these vaults.
@MainActor
final class OpenNotes: NSObject {
    /// A note that is in no pad: a project document, another file in the base
    /// vault, or a linked note.
    private struct Page {
        /// What the editors say, with LF.
        var text: String
        /// The file as last read or written, and how that reads in an editor.
        private(set) var saved: String
        private var shown: String
        var identity: FileIdentity?
        /// A linked note that is typed in and isn't there to read yet.
        var isEarly = false
        /// A save of it is on its way to its vault, with other words maybe.
        var isOnItsWay = false
        /// See `NoteStore.Doubt`.
        var doubt: (data: Data, written: Date?, since: Date, isSettled: Bool)?

        init(file: String) {
            saved = file
            shown = OpenNotes.shown(file)
            text = shown
        }

        mutating func settle(_ file: String) {
            saved = file
            shown = OpenNotes.shown(file)
        }

        var isDirty: Bool { !TextEdit.same(text, shown) }
        var isEmpty: Bool { shown.isEmpty }

        /// The text for the file: with its line endings and its mark.
        var output: String {
            guard isDirty else { return saved }
            let text = LineEndings.restored(text, like: saved)
            return saved.unicodeScalars.first == "\u{FEFF}" ? "\u{FEFF}" + text : text
        }
    }

    private struct Weak { weak var editor: OpenEditor? }

    /// What the AIs have waiting, for the pages to show.
    private(set) lazy var held = HeldTurns(notes: self, workspace: workspace)

    let workspace: () -> Workspace
    private var registered: [Weak] = []
    private var pages: [LibraryItemID: Page] = [:]
    private var typedInto: Set<Pad> = []
    /// Open notes that can't be saved because their file is locked.
    private var locked: Set<LibraryItemID> = []
    /// The copies of open documents that can't be saved, and what they say.
    private var asides: [LibraryItemID: (copy: LibraryItemID, text: String)] = [:]
    private var cancelSave: (() -> Void)?
    private var cancelFollow: (() -> Void)?
    private var cancelLook: (() -> Void)?
    /// The pads whose stores know which notes are open.
    private var holding: Set<Pad> = []
    /// The pads being looked through, and whether to do it once more.
    private var scans: [Pad: Bool] = [:]
    /// The write that ran out of time and is still going.
    private var lateWrite: UUID?
    /// The last conversion of a record with CRLF, asked for on each key.
    private var lastShown: (file: String, text: String)?

    var timing = Timing.real
    /// Writes a base-vault file that is in no pad.
    var write: @Sendable (Workspace, VaultNote, _ base: String) async -> Bool = { workspace, note, base in
        (try? await workspace.apply(BaseVaultCommand.write(note, base: base))) != nil
    }
    /// The longest a save may hold up the main thread for such a file.
    var patience: TimeInterval = 2

    /// After typing was written.
    var onSaved: (() -> Void)?
    /// Revoke any live preview before a synchronous save can delay it.
    var beforeLeaving: ((NSWindow?) -> Void)?
    /// Other programs changed, added or removed notes of a pad: what lists
    /// them is to be made again.
    var onPadChanged: ((Pad) -> Void)?
    /// Starts saving a linked note through its connector.
    var saveLinked: ((LibraryItemID) -> Void)?
    /// Starts reading a linked note again through its connector.
    var readLinked: ((LibraryItemID) -> Void)?
    /// Where a linked note's file is.
    var linkedPlace: ((VaultNoteRef) -> Place)?
    /// Whether that is a place no AI sees, by this list. Asks no disk.
    var linkedIsHidden: ((VaultNoteRef, HiddenFromAIs) -> Bool)?
    /// What a linked vault is called.
    var vaultName: ((String) -> String?)?

    static let lockedMessage = "This note’s file is locked, or is a link to a place outside your notes. Your typing stays here and is saved when it can be."

    init(workspace: @escaping () -> Workspace) {
        self.workspace = workspace
        super.init()
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification] {
            center.addObserver(self, selector: #selector(cameForward), name: name, object: nil)
        }
        for name in [
            NSApplication.didResignActiveNotification, NSApplication.didHideNotification,
            NSWindow.didResignKeyNotification, NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification,
        ] {
            center.addObserver(self, selector: #selector(left), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(quitting), name: NSApplication.willTerminateNotification, object: nil)
    }

    var editors: [OpenEditor] { registered.compactMap(\.editor) }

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
    /// Not so when an AI's save is taken back: that was never a step.
    func afterChange(asStep: Bool = true) {
        for id in openIDs { readFile(id) }
        followAll(asStep: asStep)
        lookAgainIfInDoubt()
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
        if paths.isEmpty || !folders.isDisjoint(with: changed) { checkOpenFiles() }
    }

    private func concerns(_ notification: Notification) -> Bool {
        guard let window = notification.object as? NSWindow else { return true }
        return editors.contains { $0.window === window }
    }

    /// Not private so that a test can hand one desk the news of the whole app,
    /// and not every open note of every other test.
    @objc func cameForward(_ notification: Notification) {
        guard concerns(notification) else { return }
        checkFiles()
        held.refresh()
    }

    /// Nothing typed waits while its window is out of sight.
    @objc func left(_ notification: Notification) {
        guard concerns(notification) else { return }
        beforeLeaving?(notification.object as? NSWindow)
        if notification.name == NSWindow.willCloseNotification {
            for editor in editors where editor.window === notification.object as? NSWindow { editor.commitComposition() }
        }
        saveWhatWaits()
    }

    @objc func quitting(_ notification: Notification) {
        beforeLeaving?(nil)
        _ = finishEditingVault()
        // Whatever became of the rest, nobody waits for a linked vault any more.
        keepLinked()
    }

    /// The Library and the overlay must finish composing while their records
    /// and any conflict copies still belong to this workspace.
    func finishEditingVault() -> Bool {
        editors.forEach { $0.commitComposition() }
        save(certain: true)
        let paused = try? workspace().apply(.handedLine(.pauseUnsavedPlans), patience: .milliseconds(500))
        // A failed save can outlive the editor that made it.
        let pending = workspace().unsavedPadNotes().map { LibraryItemID.note($0.pad, $0.id) }
        var recovered = true
        for id in Set(pending).union(pages.keys) where Self.isLocal(id) && isUnsaved(id) {
            if let text = text(of: id) {
                if !recover(text, from: id) { recovered = false }
            } else if case .note(let pad, let note) = id {
                do { try workspace().apply(.recoverTrashedNote(pad, id: note)) }
                catch { recovered = false }
            } else { recovered = false }
        }
        // While the vault stays open after all, so do its linked notes.
        guard paused != nil && recovered else { return false }
        return leaveLinked()
    }

    /// What linked vaults didn't take leaves with this vault's notes, in
    /// Scratch. False when it can't be written there: then it stays on its page.
    private func leaveLinked() -> Bool {
        guard !unsavedLinked.isEmpty else { return true }
        let scratch = workspace().store(for: .scratch)
        guard FileManager.default.isWritableFile(atPath: scratch.folder.path) else { return false }
        keepLinked()
        return unsavedLinked.isEmpty && !workspace().unsavedPadNotes().contains { $0.pad == .scratch }
    }

    /// The last copy must also preserve order and repeated lines. A note
    /// created only in memory after a write failure is not a recovery copy.
    private func recover(_ text: String, from id: LibraryItemID) -> Bool {
        guard !text.isEmpty else { return true }
        let copy: String
        if case .linked = id { copy = outOfHiding(id, saying(whence: id, text)) }
        else { copy = text }
        func saved() -> Bool {
            copies(beside: id).contains { TextEdit.same(Self.shown($0), copy) }
        }
        if saved() { return true }
        let name = name(of: id) + " (conflict)"
        switch id {
        case .note(.project(let project), _), .doc(let project, _):
            _ = addDocument(project, text: copy, name: name)
        case .note, .linked:
            let pad: Pad
            if case .note(let original, _) = id { pad = original } else { pad = .scratch }
            guard FileManager.default.isWritableFile(atPath: workspace().store(for: pad).folder.path) else { return false }
            _ = create(pad, text: copy, name: name)
        }
        return saved()
    }

    /// Reads what other apps did to the open notes, and soon after to the rest
    /// of their pads.
    func checkFiles() {
        checkOpenFiles()
        openPads.forEach(scan)
    }

    /// Reads the open notes' files and no others, so it costs the same in a
    /// pad with ten notes and with ten thousand.
    private func checkOpenFiles() {
        holdOpen()
        if !locked.isEmpty { save() }
        followMoves()
        for id in Set(openIDs) {
            if case .note(let pad, let note) = id { workspace().store(for: pad).reload(id: note) }
            if Self.isLocal(id) { readFile(id) } else { readLinked?(id) }
        }
        followAll(asStep: false)
        lookAgainIfInDoubt()
    }

    /// The open notes change only here, on the main thread.
    func holdOpen() {
        var held: [Pad: Set<UUID>] = [:]
        for case .note(let pad, let note) in openIDs { held[pad, default: []].insert(note) }
        for pad in Set(held.keys).union(holding) { workspace().store(for: pad).hold(held[pad] ?? []) }
        holding = Set(held.keys)
    }

    /// Looks through a pad's whole folder away from the main thread. Asked
    /// again meanwhile, it does so once more after.
    private func scan(_ pad: Pad) {
        guard scans[pad] == nil else { return scans[pad] = true }
        scans[pad] = false
        let workspace = workspace(), store = workspace.store(for: pad)
        Task { [weak self] in
            let changed = await store.reloadInBackground()
            guard let self, self.workspace() === workspace else { return }
            let again = scans.removeValue(forKey: pad) == true
            if changed {
                followAll(asStep: false)
                lookAgainIfInDoubt()
                onPadChanged?(pad)
            }
            if again { scan(pad) }
        }
    }

    private func lookAgainIfInDoubt() {
        guard cancelLook == nil,
              openPads.contains(where: { workspace().store(for: $0).isInDoubt }) || pages.values.contains(where: { $0.doubt.map { !$0.isSettled } ?? false }) else { return }
        cancelLook = timing.after(NoteStore.moment) { [weak self] in
            self?.cancelLook = nil
            self?.beforeChange()
        }
    }

    // MARK: - Files that go by another name

    /// Notes whose path is gone but whose file is still in the vault. In its
    /// own folder the pad's store follows a file by itself.
    private func followMoves() {
        for id in Set(openIDs).union(pages.keys) where Self.isLocal(id) && isMissing(id) {
            guard let place = identity(of: id)?.location(in: workspace().vault), let new = item(at: place), new != id else { continue }
            carry(id, to: new)
        }
    }

    private func identity(of id: LibraryItemID) -> FileIdentity? {
        if case .note(let pad, let note) = id { return workspace().store(for: pad).file(id: note)?.identity }
        return pages[id]?.identity
    }

    /// The note a file in the base vault is. Nil in the trash and other hidden
    /// folders.
    private func item(at url: URL) -> LibraryItemID? {
        let workspace = workspace()
        guard let path = workspace.vault.relativePath(of: url) else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { return nil }
        let pad: Pad? = switch (parts.count, parts.first) {
        case (2, workspace.vault.scratch.lastPathComponent): .scratch
        case (2, workspace.vault.clipboard.lastPathComponent): .clipboard
        case (3, workspace.vault.projects.lastPathComponent): .project(parts[1])
        default: nil
        }
        if let pad {
            let store = workspace.store(for: pad)
            return store.reload(at: workspace.vault.url(forRelativePath: path)).map { .note(pad, $0) }
        }
        if parts.count == 4, parts[0] == "Projects", parts[2] == "docs" { return .doc(project: parts[1], fileName: parts[3]) }
        return .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path))
    }

    /// The open note goes by another id now, and what was typed goes along.
    private func carry(_ id: LibraryItemID, to new: LibraryItemID) {
        var unsaved: (text: String, base: String)?
        if case .note(let pad, let note) = id {
            unsaved = workspace().store(for: pad).release(id: note)
        } else if let page = pages.removeValue(forKey: id), page.isDirty {
            unsaved = (page.text, page.saved)
        }
        locked.remove(id)
        open(new)
        if let unsaved, let theirs = text(of: new) {
            let joined = NoteMerge.join(base: unsaved.base, mine: unsaved.text, theirs: theirs, hidden: hiddenTags, body: Self.merge)
            keepAside(theirs, lost: joined.lost, from: new, mine: joined.text)
            accept(joined.text, for: new)
        }
        for editor in editors where editor.note == id { editor.moved(to: new) }
    }

    // MARK: - Records

    /// The note's text in memory, with LF. Nil when it is gone.
    func text(of id: LibraryItemID) -> String? {
        if case .note(let pad, let note) = id {
            guard let found = workspace().store(for: pad).note(id: note), !found.isTrashed else { return nil }
            if let lastShown, TextEdit.same(lastShown.file, found.text) { return lastShown.text }
            let text = LineEndings.plain(found.text)
            lastShown = (found.text, text)
            return text
        }
        return pages[id]?.text
    }

    /// A key's text. Memory only; the save follows when typing pauses.
    func accept(_ text: String, for id: LibraryItemID) {
        if case .note(let pad, let note) = id {
            let record = workspace().store(for: pad).note(id: note)?.text ?? ""
            let file = LineEndings.restored(text, like: record)
            _ = try? workspace().apply(.stageText(pad, id: note, text: file))
            lastShown = (file, text)
            typedInto.insert(pad)
        } else {
            pages[id]?.text = text
        }
        scheduleSave()
    }

    private func isUnsaved(_ id: LibraryItemID) -> Bool {
        if case .note(let pad, let note) = id { return workspace().store(for: pad).isUnsaved(id: note) }
        return pages[id]?.isDirty ?? false
    }

    /// Check before locating the note: a disk refresh can itself merge and
    /// save typing. Include a Library page even if its last save failed.
    func hasPendingEdits(at file: URL, including fields: Set<LibraryItemID> = []) -> Bool {
        let workspace = workspace()
        guard let companions = CompanionRule(vault: workspace.vault).places(for: file) else { return true }
        let drafts = (NoteTableSource.of(self)?.draftPaths ?? []).map { workspace.vault.url(forRelativePath: $0) }
        var pending = fields.union(pages.compactMap { $0.value.isDirty || $0.value.isOnItsWay ? $0.key : nil })
        for editor in editors {
            guard let id = editor.note else { continue }
            if editor.view?.hasMarkedText() == true || editor.view?.isMouseBusy == true {
                pending.insert(id)
            }
        }
        return ([file] + companions).contains { candidate in
            if workspace.hasUnsavedPadEdits(at: candidate) { return true }
            let target = FileIdentity(of: candidate)
            if drafts.contains(where: { draft in
                draft.standardizedFileURL.path == candidate.standardizedFileURL.path ||
                    (target != nil && target == FileIdentity(of: draft))
            }) { return true }
            return pending.contains { id in
                // A linked vault can lie inside this one.
                guard let url = place(of: id).file else { return false }
                return url.standardizedFileURL.path == candidate.standardizedFileURL.path ||
                    (target != nil && (target == identity(of: id) || target == FileIdentity(of: url)))
            }
        }
    }

    func followAll(asStep: Bool) {
        cancelFollow?()
        cancelFollow = nil
        editors.forEach { $0.follow(asStep: asStep) }
    }

    /// Other editors on the note follow when typing pauses, so that a key
    /// costs nothing there. One the person turns to catches up by itself.
    func followSoon(except typing: OpenEditor) {
        guard editors.contains(where: { $0 !== typing && $0.note == typing.note }) else { return }
        cancelFollow?()
        cancelFollow = timing.after(0.1) { [weak self] in self?.followAll(asStep: false) }
    }

    private var openIDs: [LibraryItemID] { editors.compactMap(\.note) }

    private var openPads: Set<Pad> {
        Set(openIDs.compactMap { if case .note(let pad, _) = $0 { pad } else { nil } })
    }

    /// Reads a note's file before an editor shows it: another program may have
    /// changed it since its pad was last looked through. A linked one comes
    /// from its connector.
    func open(_ id: LibraryItemID) {
        if case .note(let pad, let note) = id {
            workspace().store(for: pad).reload(id: note)
            return lookAgainIfInDoubt()
        }
        if pages[id] == nil, Self.isLocal(id), let url = url(of: id), let data = try? Data(contentsOf: url),
           let text = String(validating: data, as: UTF8.self) {
            pages[id] = Page(file: text)
            pages[id]?.identity = FileIdentity(of: url)
        }
        readFile(id)
    }

    /// The vault was switched: nothing here belongs to the new one.
    func forgetAll() {
        for cancel in [cancelSave, cancelFollow, cancelLook] { cancel?() }
        (cancelSave, cancelFollow, cancelLook) = (nil, nil, nil)
        pages = [:]
        typedInto = []
        locked = []
        asides = [:]
        scans = [:]
        holding = []
        lateWrite = nil
        held.forget()
    }

    // MARK: - What the AIs have waiting

    func heldChanged(fresh: [HeldTurns.Fresh]) {
        editors.forEach { $0.held.turnsChanged(fresh: fresh) }
    }

    // MARK: - Saving

    private func scheduleSave() {
        cancelSave?()
        cancelSave = timing.after(0.6) { [weak self] in self?.save() }
    }

    /// Writes now what would be written soon.
    func saveWhatWaits() {
        if cancelSave != nil { save() }
    }

    /// Writes what is typed, now. A note that can't be written stays unsaved
    /// and is tried again with the next save. `certain` is for the last
    /// chance: it waits for no second look at a file.
    func save(certain: Bool = false) {
        cancelSave?()
        cancelSave = nil
        followMoves()
        if certain { for pad in typedInto { workspace().store(for: pad).flush(certain: true) } }
        workspace().flushAll()
        var locked = Set<LibraryItemID>()
        for id in Set(openIDs) {
            guard case .note(let pad, let note) = id else { continue }
            let store = workspace().store(for: pad)
            let change = store.takeOutsideChange(id: note)
            if case .keptBoth = change { keptOther(of: id) }
            if change == .readOnly { locked.insert(id) } else if change != nil { store.reload(id: note) }
        }
        for id in Array(pages.keys) {
            if Self.isLocal(id) {
                if !saveFile(id, certain: certain) { locked.insert(id) }
            } else if pages[id]?.isDirty == true {
                saveLinked?(id)
            }
        }
        let open = Set(openIDs)
        pages = pages.filter { open.contains($0.key) || $0.value.isDirty || $0.value.isOnItsWay }
        for editor in editors {
            guard let id = editor.note, locked.contains(id) != self.locked.contains(id) else { continue }
            editor.onLocked?(locked.contains(id))
        }
        self.locked = locked
        followAll(asStep: false)
        lookAgainIfInDoubt()
        onSaved?()
    }

    private func keptOther(of id: LibraryItemID) {
        for editor in editors where editor.note == id { editor.onKeptOther?() }
    }

    // MARK: - Files outside the pads

    private static func isLocal(_ id: LibraryItemID) -> Bool {
        if case .linked(let ref) = id { ref.vaultID == Workspace.baseSourceID } else { true }
    }

    /// Where a note is, for the question whether an AI may have it.
    enum Place: Equatable {
        case file(URL)
        /// Its vault has no files, or it has none yet.
        case nowhere
        /// Nobody can say, so no AI gets it.
        case unknown

        var file: URL? { if case .file(let url) = self { url } else { nil } }
    }

    /// Of a linked note too, which may be in a folder no AI sees.
    func place(of id: LibraryItemID) -> Place {
        if case .linked(let ref) = id, !Self.isLocal(id) { return linkedPlace?(ref) ?? .unknown }
        return url(of: id).map(Place.file) ?? .nowhere
    }

    /// Nil for a linked note: `place` knows.
    func url(of id: LibraryItemID) -> URL? {
        switch id {
        case .note(let pad, let note): workspace().store(for: pad).file(id: note)?.url
        case .doc(let project, let file): workspace().project(project).docs.appendingPathComponent(file)
        case .linked(let ref): Self.isLocal(id) ? workspace().vault.url(forRelativePath: ref.noteID) : nil
        }
    }

    private func isMissing(_ id: LibraryItemID) -> Bool {
        guard Self.isLocal(id), let url = url(of: id) else { return false }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    /// The date now; a URL remembers its first answer.
    private static func date(of url: URL) -> Date? {
        try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// The text of a page's file. Nil when there is nothing to go by: it is
    /// gone, isn't text, or needs a second look first.
    private func look(at id: LibraryItemID, certain: Bool = false) -> String? {
        guard let url = url(of: id), let data = try? Data(contentsOf: url) else { return nil }
        let text = String(validating: data, as: UTF8.self)
        guard text?.isEmpty != false, pages[id]?.isEmpty == false else {
            pages[id]?.doubt = nil
            return text
        }
        let now = timing.now(), written = Self.date(of: url)
        if let doubt = pages[id]?.doubt, doubt.data == data, doubt.written == written {
            if now.timeIntervalSince(doubt.since) >= NoteStore.moment { pages[id]?.doubt?.isSettled = true }
        } else {
            pages[id]?.doubt = (data, written, now, false)
        }
        return certain || pages[id]?.doubt?.isSettled == true ? text : nil
    }

    /// Takes the file's text into its page, together with unsaved typing.
    private func readFile(_ id: LibraryItemID) {
        guard Self.isLocal(id), pages[id] != nil, let theirs = look(at: id) else { return }
        pages[id]?.identity = url(of: id).flatMap(FileIdentity.init(of:))
        join(theirs, into: id)
    }

    private func join(_ theirs: String, into id: LibraryItemID) {
        guard var page = pages[id], !TextEdit.same(theirs, page.saved) else { return }
        let joined = NoteMerge.join(base: page.saved, mine: page.text, theirs: theirs, hidden: hiddenTags, body: Self.merge)
        page.settle(theirs)
        page.text = Self.shown(joined.text)
        pages[id] = page
        if keepAside(theirs, lost: joined.lost, from: id, mine: page.text) { keptOther(of: id) }
    }

    /// False when the file is locked.
    private func saveFile(_ id: LibraryItemID, certain: Bool) -> Bool {
        guard pages[id]?.isDirty == true, let url = url(of: id) else { return true }
        if isMissing(id) {
            putBack(id)
            return true
        }
        // An atomic write would replace a locked file; it needs only the folder.
        guard FileManager.default.isWritableFile(atPath: url.path) else { return false }
        guard let theirs = look(at: id, certain: certain) else { return true }
        join(theirs, into: id)
        guard let page = pages[id], page.isDirty else { return true }
        let output = page.output
        switch id {
        case .note: return true
        case .doc(let project, let file):
            do { try workspace().apply(.writeDocument(project: project, fileName: file, text: output, base: page.saved)) } catch WorkspaceError.notWritable {
                keepBeside(id, output)
                return false
            } catch { return true }
        case .linked(let ref):
            guard writeBaseFile(VaultNote(ref: ref, document: MarkdownDocument(parsing: output), modified: Self.date(of: url)), output, base: page.saved, for: id) else { return true }
        }
        written(output, to: id)
        return true
    }

    /// A document that is a link out of the vault can't be saved. One copy
    /// beside it keeps up with the page, as long as nobody else changes it.
    private func keepBeside(_ id: LibraryItemID, _ output: String) {
        guard case .doc(let project, let file) = id, asides[id].map({ TextEdit.same($0.text, output) }) != true else { return }
        if case .doc(_, let copy)? = asides[id]?.copy, let last = asides[id]?.text,
           (try? String(contentsOf: workspace().project(project).docs.appendingPathComponent(copy), encoding: .utf8)) == last,
           (try? workspace().apply(.writeDocument(project: project, fileName: copy, text: output, base: last))) != nil {
            asides[id]?.text = output
        } else if let copy = addDocument(project, text: output, name: (file as NSString).deletingPathExtension + " (conflict)") {
            asides[id] = (copy, output)
        }
    }

    private func written(_ file: String, to id: LibraryItemID) {
        pages[id]?.settle(file)
        // Another program's words may have been joined in on the way.
        readFile(id)
    }

    /// The command is async for the sake of slow vaults, but the base vault is
    /// a local folder and `beforeChange()` has to know the text is in it. The
    /// work runs off the main thread and needs nothing from it. The main
    /// thread waits for `patience` at most, and not at all while an earlier
    /// write hasn't come back; the text then stays unsaved until a write has.
    private func writeBaseFile(_ note: VaultNote, _ file: String, base: String, for id: LibraryItemID) -> Bool {
        guard lateWrite == nil else { return false }
        final class Answer: @unchecked Sendable { var done = false }
        let answer = Answer(), finished = DispatchSemaphore(value: 0), workspace = workspace(), write = write, ticket = UUID()
        Task.detached { [weak self] in
            answer.done = await write(workspace, note, base)
            finished.signal()
            await self?.cameLate(ticket, answer.done ? file : nil, for: id)
        }
        if finished.wait(timeout: .now() + patience) == .success { return answer.done }
        lateWrite = ticket
        return false
    }

    private func cameLate(_ ticket: UUID, _ file: String?, for id: LibraryItemID) {
        guard lateWrite == ticket else { return }
        lateWrite = nil
        if let file { written(file, to: id) }
        if pages[id]?.isDirty == true { scheduleSave() }
    }

    // MARK: - Linked notes

    /// The connector's text for a linked note, first or later.
    func linkedRead(_ text: String, for id: LibraryItemID) {
        if let early = pages[id], early.isEarly {
            var page = Page(file: text)
            if early.isDirty {
                // They began on an empty page, so theirs is the top of it.
                var document = MarkdownDocument(parsing: page.text)
                document.body = early.text + (document.body.isEmpty || early.text.hasSuffix("\n") ? "" : "\n") + document.body
                page.text = document.text
            }
            pages[id] = page
        } else if pages[id] == nil { pages[id] = Page(file: text) } else { join(text, into: id) }
        followAll(asStep: false)
    }

    /// The person types in a linked note that isn't there to read yet. Its text
    /// joins what they type when it comes.
    func linkedTyped(in id: LibraryItemID) {
        guard !Self.isLocal(id), pages[id] == nil else { return }
        pages[id] = Page(file: "")
        pages[id]?.isEarly = true
    }

    func linkedLeaves(_ id: LibraryItemID, _ isOnItsWay: Bool) { pages[id]?.isOnItsWay = isOnItsWay }

    func linkedSaved(_ text: String, for id: LibraryItemID) {
        pages[id]?.settle(text)
        if pages[id]?.isDirty == true { scheduleSave() }
    }

    func unsavedText(of id: LibraryItemID) -> String? {
        pages[id].flatMap { $0.isDirty ? $0.output : nil }
    }

    /// The linked notes with typing that isn't in their vault.
    var unsavedLinked: [LibraryItemID] { pages.compactMap { !Self.isLocal($0.key) && ($0.value.isDirty || $0.value.isOnItsWay) ? $0.key : nil } }

    /// What is typed in linked notes and can't wait for their vaults: each
    /// becomes a note in Scratch that says where it is from, and a page that
    /// shows it goes on there.
    func keepLinked(_ ids: [LibraryItemID]? = nil) { (ids ?? unsavedLinked).forEach(putBack) }

    // MARK: - Nothing typed is lost

    /// A file's text as an editor has it.
    nonisolated static func shown(_ file: String) -> String {
        LineEndings.plain(file.unicodeScalars.first == "\u{FEFF}" ? String(file.unicodeScalars.dropFirst()) : file)
    }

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
        } else if let new = create(pad, text: text, name: url(of: id)?.deletingPathExtension().lastPathComponent) {
            editor.moved(to: new)
        }
    }

    /// A document deleted while it had unsaved typing goes back where it was;
    /// another file, or a linked note, goes to Scratch, where Context can make
    /// notes.
    private func putBack(_ id: LibraryItemID) {
        guard let page = pages[id] else { return }
        let new: LibraryItemID?
        switch id {
        case .note: return
        case .doc(let project, let file):
            new = addDocument(project, text: page.output, name: (file as NSString).deletingPathExtension)
        case .linked:
            new = create(.scratch, text: page.isEarly ? NoteMerge.outOfHiddenFolder(saying(whence: id, page.text)) : outOfHiding(id, saying(whence: id, page.text)), name: name(of: id))
        }
        guard let new else { return }
        pages[id] = nil
        open(new)
        for editor in editors where editor.note == id { editor.moved(to: new) }
    }

    /// Keeps a version the person's typing is about to replace, as the store
    /// does on a save: beside the note, named "(conflict)". For a file in no
    /// pad and for a linked note, whose vault Context never adds to, it goes
    /// to Scratch and says where it is from. Only for words that would get
    /// lost, and not when a copy has them already; false then.
    @discardableResult
    func keepAside(_ other: String, lost: [String], from id: LibraryItemID, mine: String) -> Bool {
        let lost = lost.filter { !$0.isEmpty }
        guard !lost.isEmpty else { return false }
        let hidden = hiddenTags
        var other = NoteMerge.copy(of: other, beside: mine, hidden: hidden)
        if case .linked = id { other = outOfHiding(id, saying(whence: id, other)) }
        let isPrivate = hidden.hides(text: other)
        if copies(beside: id).contains(where: { NoteMerge.holds($0, lost) && (!isPrivate || hidden.hides(text: $0)) }) { return false }
        let name = name(of: id) + " (conflict)"
        switch id {
        case .note(.project(let project), _), .doc(let project, _): return addDocument(project, text: other, name: name) != nil
        case .note(let pad, _): return create(pad, text: other, name: name) != nil
        case .linked: return create(.scratch, text: other, name: name) != nil
        }
    }

    /// The person's tags that hide a note from AIs. No join may lose one.
    var hiddenTags: HiddenFromAIs { workspace().vault.hiddenList.tags() }

    /// `text`, for Scratch. If the note's own folder is kept from AIs, or
    /// nobody can tell, it is marked private.
    private func outOfHiding(_ id: LibraryItemID, _ text: String) -> String {
        if case .linked(let ref) = id, !Self.isLocal(id) {
            guard let hidden = try? workspace().vault.hiddenFromAIs(), linkedIsHidden?(ref, hidden) == false else { return NoteMerge.outOfHiddenFolder(text) }
            return text
        }
        guard let folder = url(of: id)?.deletingLastPathComponent() else { return text }
        guard let hidden = try? workspace().vault.hiddenFromAIs(), !hidden.hides(at: folder) else { return NoteMerge.outOfHiddenFolder(text) }
        return text
    }

    private func copies(beside id: LibraryItemID) -> [String] {
        let folder: URL = switch id {
        case .note(.project(let project), _), .doc(let project, _): workspace().project(project).docs
        case .note(let pad, _): workspace().store(for: pad).folder
        case .linked: workspace().vault.scratch
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(name(of: id) + " (conflict)") }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private func name(of id: LibraryItemID) -> String {
        if case .linked(let ref) = id { return ((ref.noteID as NSString).lastPathComponent as NSString).deletingPathExtension }
        return url(of: id)?.deletingPathExtension().lastPathComponent ?? "Note"
    }

    /// `text` with a first line, below any front matter, that says which note
    /// it belongs to.
    private func saying(whence id: LibraryItemID, _ text: String) -> String {
        guard case .linked(let ref) = id else { return text }
        let vault = ref.vaultID == Workspace.baseSourceID ? "Context’s vault" : vaultName?(ref.vaultID) ?? "a linked vault"
        var document = MarkdownDocument(parsing: Self.shown(text))
        document.body = "Kept from “\(ref.noteID.hasSuffix(".md") ? String(ref.noteID.dropLast(3)) : name(of: id))” in \(vault)\n\n" + document.body
        return document.text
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
        func documents() -> [String] { workspace().project(project).documents().map(\.lastPathComponent) }
        let before = Set(documents())
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? Data(text.utf8).write(to: file)) != nil,
              (try? workspace().apply(.addDocument(project: project, file: file))) != nil
        else { return nil }
        return documents().first { !before.contains($0) }.map { .doc(project: project, fileName: $0) }
    }
}
