import AppKit
import ContextDocuments
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Observation
import SwiftUI

/// The full app, opened on purpose: sources on the left, notes in the
/// middle, the canvas on the right (Vision § Library). Base-vault edits
/// go through the shared Workspace; linked notes through their connector.
enum LibrarySource: Hashable {
    case pad(Pad)
    case linked(String)
    case linkedFolder(String, String)
}

enum LibraryItemID: Hashable {
    case note(Pad, UUID)
    case doc(project: String, fileName: String)
    case linked(VaultNoteRef)
}

/// A file that is not a note. It goes by the linked case with a vault of its
/// own, so everything that handles notes leaves it alone.
extension LibraryItemID {
    private static let filesID = "context.files"

    /// `path` is relative to the base vault.
    static func file(_ path: String) -> LibraryItemID { .linked(VaultNoteRef(vaultID: filesID, noteID: path)) }

    var filePath: String? {
        if case .linked(let ref) = self, ref.vaultID == Self.filesID { ref.noteID } else { nil }
    }
}

struct LibraryItem: Identifiable, Hashable {
    var id: LibraryItemID
    var title: String
    var snippet: String
    var modified: Date?
    var source: String
    /// Nil for a note.
    var kind: DocumentKind?

    /// What VoiceOver reads for a file.
    var spokenFile: String? {
        kind.map { [title, VaultFileItem.kindName($0), modified.map { VaultFileItem.day($0) }].compactMap(\.self).joined(separator: ", ") }
    }
}

@MainActor
@Observable
final class LibraryModel {
    let workspace: () -> Workspace
    var linked: [LinkedVault] = []
    private var connectors: [String: any VaultConnector] = [:]
    var projects: [String] = []
    var folders: [String: [String]] = [:]

    var source: LibrarySource? = .pad(.scratch) { didSet { if oldValue != source { query = ""; loadItems() } } }
    var items: [LibraryItem] = []
    var query = "" { didSet { if oldValue != query { scheduleSearch() } } }
    /// A slow request to open an original yields even to a trip away and back.
    @ObservationIgnored private(set) var selectionGeneration = UUID()
    var selection: LibraryItemID? {
        didSet {
            guard oldValue != selection else { return }
            selectionGeneration = UUID()
            // The open board itself has another path, or stays after all.
            if isStaying { return }
            showsKindAsText = false
            // The open note itself got another id.
            if selection == editor.note, oldValue?.filePath == nil { return loadItems() }
            editor.commitComposition()
            notes.save()
            if selection != nil { reveal.openedNote() } else { reveal.showAll() }
            guard file.boardMustSettle else { return openSelection() }
            leaveBoard(oldValue)
        }
    }

    // MARK: - Leaving a board

    /// What to do with a board that can't be saved. Tests answer themselves.
    @ObservationIgnored lazy var askAboutBoard: (_ name: String) async -> BoardAnswer = { [weak self] name in
        await self?.askInSheet(name) ?? .keepOpen
    }
    /// A save that takes too long: true to go without it.
    @ObservationIgnored lazy var askAboutWaiting: (_ name: String) async -> Bool = { [weak self] name in
        await self?.askToWait(name) ?? false
    }
    @ObservationIgnored private var isQuitting = false
    @ObservationIgnored private var isStaying = false
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Bool, Never>?
    /// An outside request must never become a selection that opens later,
    /// when the board finishes saving and its access check is stale.
    var delaysDelivery: Bool {
        if leaving != nil || settling != nil || file.mustSettle || ai.pdf.hasQuestion { return true }
        // A non-key Open click can arrive after focus has left the question.
        guard let pack = kindStates[AIFileKind.pack.rawValue] as? PackModel else { return false }
        return pack.isAsking && !pack.question.isEmpty
    }
    /// The file on the canvas, by the id it was selected with.
    @ObservationIgnored private var shownFile: LibraryItemID?

    /// The open board is in its file, or the person said that it may go. Wait
    /// for this before the window closes, the vault changes or Context quits.
    /// Whoever comes second waits for the same save and the same question.
    func settleBoard(toQuit: Bool = false) async -> Bool {
        if toQuit { isQuitting = true }
        defer { if toQuit { isQuitting = false } }
        await ai.settle()
        if let settling { return await settling.value }
        guard file.boardMustSettle else { return true }
        let task = Task { await file.settle(BoardQuestions(notSaved: askAboutBoard, stillSaving: askAboutWaiting)) }
        settling = task
        defer { settling = nil }
        return await task.value
    }

    /// The board stays on the canvas until it is saved, which takes a moment.
    /// Then what is selected by that time opens.
    private func leaveBoard(_ id: LibraryItemID?) {
        guard leaving == nil else { return }
        editor.show(nil)
        status = nil
        shownFile = shownFile ?? id
        leaving = Task {
            let isSaved = await settleBoard()
            leaving = nil
            if isSaved { return openSelection() }
            stay(on: shownFile)
            reveal.openedNote()
        }
    }

    private func openSelection() {
        file.close()
        open(selection)
    }

    private func stay(on id: LibraryItemID?) {
        isStaying = true
        selection = id
        shownFile = id
        isStaying = false
        ai.look()
    }

    private func askToWait(_ name: String) async -> Bool {
        guard let window = editor.window, !Task.isCancelled else { return false }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = "Context is still saving “\(TableNames.shown(name))”."
        alert.addButton(withTitle: "Keep Waiting")
        alert.addButton(withTitle: isQuitting ? "Quit Without Saving" : "Leave Without Saving").hasDestructiveAction = true
        return await withTaskCancellationHandler {
            await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
        } onCancel: {
            Task { @MainActor in
                if alert.window.sheetParent === window { window.endSheet(alert.window, returnCode: .cancel) }
            }
        }
    }

    private func askInSheet(_ name: String) async -> BoardAnswer {
        guard let window = editor.window else { return .keepOpen }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = "“\(TableNames.shown(name))” is not saved"
        alert.informativeText = "Context can’t save this board in its file. You can save a copy beside it, or keep it open and try again."
        alert.addButton(withTitle: "Save a Copy")
        alert.addButton(withTitle: "Keep It Open").keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return .saveCopy
        case .alertThirdButtonReturn: return .discard
        default: return .keepOpen
        }
    }
    /// The open note's text, for reading. `editor` keeps it current.
    private(set) var text = ""
    var editing = false { didSet { if !editing { editor.commitComposition() } } }
    /// A pack or another note with a screen of its own is shown as its text.
    private(set) var showsKindAsText = false
    /// The open note shows its own screen, and not the page.
    var showsKind: Bool { !showsKindAsText && LibraryKindViews.replacesPage(selection, text: text) }
    /// Called when such a screen comes or goes, for what lies over the page.
    @ObservationIgnored var onKindShown: () -> Void = {}
    /// What the screens of such notes keep for this window, by kind.
    @ObservationIgnored var kindStates: [String: AnyObject] = [:]

    /// ⌘E: reading and editing, or a note's own screen and its text.
    func toggleEditing() {
        guard LibraryKindViews.replacesPage(selection, text: text) else { return editing.toggle() }
        showsKindAsText.toggle()
        editing = showsKindAsText
    }

    /// Which side panels show. Starts as the note alone.
    var reveal = LibraryReveal()

    /// Pointer position from the window's top-left; nil when it left.
    func pointer(_ point: CGPoint?) {
        var next = reveal
        next.pointer(point, hasNote: selection != nil)
        if next != reveal { reveal = next }
    }
    var status: String?
    /// Shows the open file when it is not a note.
    let file: FileHost
    /// The side panel "What the AI reads".
    var ai: AIReadingModel { file.marks }
    private(set) var listing = VaultListing()
    @ObservationIgnored private let lister: VaultFileLister
    @ObservationIgnored private var listingTask: Task<Void, Never>?
    @ObservationIgnored private var needsListing = false
    @ObservationIgnored private var listingNumber = 0
    /// The notes of the list; `items` has the files among them.
    @ObservationIgnored private var noteItems: [LibraryItem] = [] { didSet { arrange() } }
    /// Folders with notes in them, by vault.
    @ObservationIgnored private var noteFolders: [String: [String]] = [:]
    @ObservationIgnored let notes: OpenNotes
    @ObservationIgnored let editor: OpenEditor
    /// Linked notes as their connector last gave them.
    private var loadedLinked: [VaultNoteRef: VaultNote] = [:]
    @ObservationIgnored private var linkedPlaces: [VaultNoteRef: LinkedPlace] = [:]
    /// Work with a connector runs one after another, so each save sees the
    /// previous write. Other vaults don't wait for one that hangs.
    @ObservationIgnored private var linkedWork: [String: (number: Int, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var lastLinkedWork = 0
    /// What the last work with a connector had to say, to take it back.
    @ObservationIgnored private var linkedTrouble: String?
    /// Also of vaults that aren't linked any more.
    @ObservationIgnored private var linkedNames: [String: String] = [:]
    /// How long quitting waits for linked vaults.
    @ObservationIgnored var linkedPatience: TimeInterval = 4
    /// Makes the connector of a linked vault. Tests make their own.
    @ObservationIgnored var connect: (LinkedVault) -> (any VaultConnector)? = { Connectors.make($0, secrets: KeychainSecretStore()) }
    private var loadTask: Task<Void, Never>?

    private let registry: LinkedVaultRegistry?

    /// Tests pass a temp registry so they never read the real one.
    init(
        workspace: @escaping () -> Workspace, registry: LinkedVaultRegistry? = .standard, notes: OpenNotes? = nil,
        own: OwnDatabases = .standard
    ) {
        let notes = notes ?? OpenNotes(workspace: workspace)
        file = FileHost(own: own)
        lister = VaultFileLister(own: own)
        self.workspace = workspace
        self.registry = registry
        self.notes = notes
        editor = OpenEditor(notes: notes)
        editor.onText = { [weak self] in self?.text = $0 }
        editor.onMoved = { [weak self] in self?.selection = $0 }
        editor.onKeptOther = { [weak self] in self?.status = "This note also changed elsewhere. That version is in a note marked “conflict”." }
        editor.onLocked = { [weak self] locked in
            guard let self else { return }
            if locked { status = OpenNotes.lockedMessage } else if status == OpenNotes.lockedMessage { status = nil }
        }
        notes.vaultName = { [weak self] in self?.linkedNames[$0] }
        notes.saveLinked = { [weak self] in self?.saveLinked($0) }
        notes.readLinked = { [weak self] in self?.readLinked($0) }
        notes.linkedPlace = { [weak self] in self?.linkedPlaces[$0]?.place ?? .unknown }
        notes.linkedIsHidden = { [weak self] in self?.linkedPlaces[$0]?.isHidden(by: $1) ?? true }
        file.onChanged = { [weak self] in
            self?.listSoon()
            self?.ai.look()
        }
        file.onShown = { [weak self] in self?.ai.look() }
        ai.workspace = workspace
        ai.undoManager = { [weak self] in self?.editor.window?.undoManager }
        ai.target = { [weak self] in self?.aiTarget ?? .nothing }
        ai.retryPane = { [weak self] in self?.file.retry() }
        ai.onSaved = { [weak self] in self?.listSoon() }
        file.onFollowed = { [weak self] in self?.boardFollowed(.file($0)) }
        file.onMoved = { [weak self] path in
            guard let self else { return }
            // Given a note's name, it is a note from now on.
            selection = path.lowercased().hasSuffix(".md") && !path.lowercased().hasSuffix(".excalidraw.md")
                ? itemID(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path)) : .file(path)
        }
        reloadSources()
    }

    // MARK: - Files that aren't notes

    /// For a file watcher. Paths are relative to the base vault; none at all
    /// means anything may have changed.
    func filesChanged(_ paths: [String]) {
        guard isShown else { return } // Everything is looked at when it is.
        heard = Heard(number: heard.number + 1, paths: paths)
        if ai.isOpen { ai.look() }
        let seen = paths.filter { !$0.split(separator: "/").contains { $0.hasPrefix(".") } }
        guard paths.isEmpty || !seen.isEmpty else { return }
        // Any change may be the open file's: a rename can be reported by its
        // new place only, or as a change to a parent folder. Looking is one stat.
        file.check()
        listSoon()
    }

    /// The last changes on disk, for a screen that shows more than its own note.
    struct Heard: Equatable {
        var number = 0
        /// Relative to the base vault. None at all: anything may have changed.
        var paths: [String] = []
    }
    private(set) var heard = Heard()

    /// The window has the keyboard again.
    func cameForward() { filesChanged([]) }

    /// A pad was looked through away from the main thread and changed
    /// there: if that pad's list is the one showing, it is made again.
    /// (The file watcher's `filesChanged` alone leaves `noteItems` stale,
    /// because it only re-lists files, not the pad's notes.)
    func padChanged(_ pad: Pad) {
        guard isShown, case .pad(pad)? = source else { return }
        loadItems()
    }

    @ObservationIgnored private var isShown = true

    /// Nothing stays open behind a closed window.
    func windowClosed() {
        isShown = false
        ai.keepTyped()
        file.close()
    }

    func windowShown() {
        isShown = true
        // Whatever happened while it was closed went unheard.
        listSoon()
        if let selection, !file.isOpen, selection == shownFile { open(selection) }
    }

    private func boardFollowed(_ id: LibraryItemID) {
        // On the way to something else already.
        if leaving != nil { shownFile = id } else { stay(on: id) }
    }

    @ObservationIgnored private var isListingSoon = false

    /// One change is reported more than once: by the file's own watch, by the
    /// vault's, and for every step of a save.
    private func listSoon() {
        guard !isListingSoon else { return }
        isListingSoon = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            isListingSoon = false
            if isShown { listFiles() }
        }
    }

    /// Lists them again, off the main thread. The list on screen stays until
    /// the new one is there.
    private func listFiles() {
        guard listingTask == nil else { return needsListing = true }
        needsListing = false
        let current = listingNumber
        let root = workspace().vault.root
        listingTask = Task { [weak self, lister] in
            let found = try? await lister.list(root)
            guard let self, current == self.listingNumber else { return }
            self.listingTask = nil
            if let found, found != self.listing { self.listed(found) }
            if self.needsListing { self.listFiles() }
        }
    }

    private func listed(_ found: VaultListing) {
        listing = found
        if noteFolders[Workspace.baseSourceID] != nil { showFolders(Workspace.baseSourceID) }
        arrange()
        // What is open may turn out to be a file, or a document after all.
        if let selection, let right = fileID(for: selection), right != selection { self.selection = right }
    }

    /// Text and code in a project's documents open as notes do, as before.
    /// Very long ones don't: the note editor reads them on the main thread.
    private func itemID(_ file: VaultFileItem) -> LibraryItemID {
        guard [.text, .code, .note].contains(file.kind), file.size <= 1_048_576 else { return .file(file.path) }
        let parts = file.path.split(separator: "/").map(String.init)
        guard parts.count == 4, parts[0] == "Projects", parts[2] == "docs" else { return .file(file.path) }
        return .doc(project: parts[1], fileName: parts[3])
    }

    /// The id under which something opens, when it is a file and not a note.
    func fileID(for id: LibraryItemID) -> LibraryItemID? {
        guard let path = basePath(of: id) else { return nil }
        if listing.notNotes.contains(path) || id.filePath != nil { return listing.file(path).map(itemID) }
        guard case .doc = id, !Self.isNoteName(path) else { return nil }
        return listing.file(path).map(itemID) ?? .file(path)
    }

    /// The open file as the list has it.
    var listedFile: VaultFileItem? { selection.flatMap(basePath).flatMap(listing.file) }

    private static func isNoteName(_ path: String) -> Bool { path.lowercased().hasSuffix(".md") }

    private static func folder(of pad: Pad) -> String {
        switch pad {
        case .scratch: "Scratch"
        case .clipboard: "Clipboard"
        case .project(let name): "Projects/" + name
        }
    }

    /// Where it is in the base vault. Nil for a note of a linked vault.
    func basePath(of id: LibraryItemID) -> String? {
        switch id {
        case .note(let pad, let note):
            workspace().store(for: pad).fileURL(id: note).map { Self.folder(of: pad) + "/" + $0.lastPathComponent }
        case .doc(let project, let file): "Projects/\(project)/docs/\(file)"
        case .linked(let ref): id.filePath ?? (ref.vaultID == Workspace.baseSourceID ? ref.noteID : nil)
        }
    }

    /// Puts the files among the notes, newest first. The notes keep the order
    /// they came in.
    private func arrange() {
        let text = query.trimmingCharacters(in: .whitespaces)
        let folder: String? = switch source {
        case .pad(let pad)?: Self.folder(of: pad)
        case .linked(Workspace.baseSourceID)?: ""
        case .linkedFolder(Workspace.baseSourceID, let folder)?: folder
        default: nil
        }
        let files = listing.files.filter { file in
            guard text.isEmpty else { return file.name.localizedCaseInsensitiveContains(text) }
            return folder.map { $0.isEmpty || file.path.hasPrefix($0 + "/") } ?? false
        }
        var rest = files.map { file in
            LibraryItem(
                id: itemID(file), title: file.shownName, snippet: "", modified: file.modified,
                source: file.folder.isEmpty ? "Base Vault" : file.folder, kind: file.kind)
        }[...]
        let notes = listing.notNotes.isEmpty ? noteItems : noteItems.filter {
            guard let path = basePath(of: $0.id) else { return true }
            return !listing.notNotes.contains(path)
        }
        guard !rest.isEmpty else { return items = notes }
        var all: [LibraryItem] = []
        all.reserveCapacity(notes.count + rest.count)
        for note in notes {
            while let file = rest.first, (file.modified ?? .distantPast) > (note.modified ?? .distantPast) {
                all.append(file)
                rest.removeFirst()
            }
            all.append(note)
        }
        items = all + rest
    }

    private func showFolders(_ id: String) {
        var paths = noteFolders[id] ?? []
        if id == Workspace.baseSourceID {
            let files = Set(listing.files.map(\.folder)).filter { !$0.isEmpty }
            let summaries = files.map { VaultNoteSummary(ref: VaultNoteRef(vaultID: id, noteID: $0 + "/file"), title: "", snippet: "", modified: nil) }
            paths = Set(paths).union(VaultFolders.paths(in: summaries)).sorted()
        }
        folders[id] = paths
    }

    /// The open note belongs to the vault Context just left.
    func vaultSwitched() {
        // What isn't saved goes on being saved in the vault it is from.
        (kindStates.removeValue(forKey: AIFileKind.pack.rawValue) as? PackModel)?.stopAsking()
        file.close()
        file.forget()
        selection = nil
        (listing, listingTask) = (VaultListing(), nil)
        listingNumber += 1
        reloadSources()
    }

    func reloadSources() {
        // With the connectors it was typed for, also of a vault that goes now.
        let unsaved = connectors.isEmpty ? [] : notes.unsavedLinked
        if !unsaved.isEmpty { notes.save() }
        linked = registry?.load() ?? []
        for vault in linked { linkedNames[vault.id] = vault.name }
        workspace().linkedFolders = linked.compactMap { $0.path.map { URL(fileURLWithPath: $0, isDirectory: true) } }
        connectors = Dictionary(uniqueKeysWithValues: linked.compactMap { v in connect(v).map { (v.id, $0) } })
        connectors[Workspace.baseSourceID] = workspace().baseConnector
        if unsaved.contains(where: { !hasVault($0) }) { Task { await settleLinked() } }
        folders = [:]
        noteFolders = [:]
        listFiles()
        for (id, connector) in connectors where connector.kind == .obsidian {
            Task {
                guard let notes = try? await connector.list() else { return }
                noteFolders[id] = VaultFolders.paths(in: notes)
                showFolders(id)
            }
        }
        projects = workspace().projects
        loadItems()
    }

    var canRename: Bool {
        if case .doc? = selection { return true }
        guard case .note(let pad, _)? = selection else { return false }
        if case .project = pad { return false }
        return true
    }

    var canDelete: Bool {
        guard let selection else { return false }
        if case .linked = selection { return false }
        return true
    }

    func createNote() {
        saveNow()
        do {
            if case .note(let id) = try workspace().apply(.createNote(.scratch, text: "# Untitled\n")) {
                source = .pad(.scratch)
                query = ""
                loadItems()
                selection = .note(.scratch, id)
                editing = true
            }
        } catch { status = "Couldn't create the note." }
    }

    func renameNote() {
        guard canRename, let selected = selection else { return }
        saveNow()
        let alert = NSAlert()
        alert.messageText = "Rename Note"
        let field = NSTextField(string: selectedFile?.deletingPathExtension().lastPathComponent ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        rename(selected, to: field.stringValue)
    }

    /// Its marks for AIs go with it, and one ⌘Z takes both back.
    func rename(_ id: LibraryItemID, to name: String) {
        afterMarks { [self] in
            do {
                switch id {
                case .note(let pad, let note):
                    let file = workspace().store(for: pad).fileURL(id: note), old = file?.deletingPathExtension().lastPathComponent
                    try workspace().apply(.renameNote(pad, id: note, name: name))
                    let now = workspace().store(for: pad).fileURL(id: note)
                    if let old, old != now?.deletingPathExtension().lastPathComponent { undo("Rename") { $0.rename(id, to: old) } }
                    if let file, let now { WriterChoices.renamed(file, to: now) }
                case .doc(let project, let file):
                    let result = try workspace().apply(.renameDocument(project: project, fileName: file, name: name))
                    guard case .document(_, let new) = result, new != file else { return }
                    let docs = workspace().project(project).docs
                    WriterChoices.renamed(docs.appendingPathComponent(file), to: docs.appendingPathComponent(new))
                    let now = LibraryItemID.doc(project: project, fileName: new)
                    if selection == id { selection = now }
                    undo("Rename") { $0.rename(now, to: file) }
                case .linked: return
                }
                loadItems()
                ai.look()
            } catch { status = "Couldn't rename the note. Check the name or an existing file." }
        }
    }

    /// Marks that are being saved are saved for the file as it is called now.
    private func afterMarks(_ work: @escaping @MainActor () -> Void) {
        guard ai.mustSettle else { return work() }
        Task {
            await ai.settle()
            work()
        }
    }

    /// Changes the open note from a screen that is not the page: saved at once,
    /// with one undo. False when nothing changed.
    @discardableResult
    func change(_ name: String, _ edit: (String) -> String) -> Bool {
        saveNow()
        guard let id = selection, editor.note == id else { return false }
        let before = editor.text, after = edit(before)
        guard after != before else { return false }
        editor.typed(after)
        saveNow()
        canTakeBack(name, in: id, from: after, to: before)
        return true
    }

    /// One undo for a change that was typed bit by bit, once it is done.
    func canTakeBack(_ name: String, in id: LibraryItemID, from after: String, to before: String) {
        undo(name) { $0.takeBack(name, in: id, from: after, to: before) }
    }

    /// Takes one change back and leaves what was written since. On the same
    /// words nothing happens.
    private func takeBack(_ name: String, in id: LibraryItemID, from after: String, to before: String) {
        if selection != id { selection = id }
        saveNow()
        guard selection == id, editor.note == id, notes.text(of: id) != nil else { return status = "That note is gone, so there was nothing to take back." }
        let now = editor.text, merged = OpenNotes.merge(base: after, mine: now, theirs: before)
        guard !merged.clash else { return status = "The note was changed in the same place since, so nothing was taken back." }
        editor.typed(merged.text)
        saveNow()
        undo(name) { $0.takeBack(name, in: id, from: merged.text, to: now) }
    }

    private func undo(_ name: String, _ work: @escaping @MainActor (LibraryModel) -> Void) {
        guard let manager = editor.window?.undoManager else { return }
        manager.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { work(model) } }
        manager.setActionName(name)
    }

    func deleteNote() {
        guard let id = selection else { return }
        saveNow()
        delete(id)
    }

    private func delete(_ id: LibraryItemID) {
        afterMarks { [self] in
            do {
                switch id {
                case .note(let pad, let note):
                    try workspace().apply(.trash(pad, id: note))
                    undo("Move to The Void") { $0.bringBack(id) { .restore(pad, id: note) } }
                case .doc(let project, let file):
                    if case .document(_, let trashed) = try workspace().apply(.removeDocument(project: project, fileName: file)) {
                        undo("Move to The Void") { $0.bringBack(id) { .restoreDocument(project: project, trashed: trashed) } }
                    }
                case .linked: return
                }
                if selection == id { selection = nil }
                loadItems()
            } catch { status = "Couldn't move the note to The Void." }
        }
    }

    private func bringBack(_ id: LibraryItemID, _ command: () -> ContextCommand) {
        do {
            var back = id
            if case .document(let project, let file) = try workspace().apply(command()) { back = .doc(project: project, fileName: file) }
            undo("Move to The Void") { $0.delete(back) }
            loadItems()
            selection = back
        } catch { status = "Couldn't bring the note back. It is still in The Void." }
    }

    func followLink(_ target: String) {
        let name = target.components(separatedBy: "|")[0].components(separatedBy: "#")[0]
        guard !name.isEmpty else { return }
        Task {
            var matches: [LibraryItemID] = []
            let ws = workspace()
            for pad in ws.pads {
                for item in padItems(pad) {
                    let file: String
                    switch item.id {
                    case .note(let p, let id): file = ws.store(for: p).fileURL(id: id)?.deletingPathExtension().lastPathComponent ?? ""
                    case .doc(_, let f): file = (f as NSString).deletingPathExtension
                    case .linked: continue
                    }
                    let path: String
                    switch item.id {
                    case .note(let p, let id):
                        path = ws.store(for: p).fileURL(id: id).flatMap { ws.vault.relativePath(of: $0) }.map { ($0 as NSString).deletingPathExtension } ?? ""
                    case .doc(let project, let f): path = "Projects/\(project)/docs/" + (f as NSString).deletingPathExtension
                    case .linked: path = ""
                    }
                    if listing.notNotes.contains(path + ".md") { continue }
                    if file == name || path == name || item.title == name { matches.append(item.id) }
                }
            }
            for key in connectors.keys.sorted() {
                guard let connector = connectors[key] else { continue }
                do {
                    for item in try await connector.list() {
                        if key == Workspace.baseSourceID, listing.notNotes.contains(item.ref.noteID) { continue }
                        let path = (item.ref.noteID as NSString).deletingPathExtension
                        if path == name || (path as NSString).lastPathComponent == name || item.title == name {
                            matches.append(itemID(item.ref))
                        }
                    }
                } catch { status = "Couldn't search every linked vault."; return }
            }
            matches = Array(Set(matches))
            guard matches.count == 1, let match = matches.first else {
                status = matches.isEmpty ? "Link target not found." : "More than one note matches this link."
                return
            }
            selection = match
        }
    }

    // MARK: - Listing

    private func scheduleSearch() {
        loadTask?.cancel()
        loadTask = Task {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !Task.isCancelled else { return }
            loadItems()
        }
    }

    func loadItems() {
        loadTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            search(q)
            return
        }
        switch source {
        case .pad(let pad)?:
            noteItems = padItems(pad)
        case .linked(let id)?, .linkedFolder(let id, _)?:
            noteItems = []
            guard let connector = connectors[id] else { return }
            loadTask = Task {
                do {
                    let list = try await connector.list()
                    guard !Task.isCancelled else { return }
                    let visible = list.filter { note in
                        if case .linkedFolder(_, let folder)? = source {
                            return VaultFolders.contains(note.ref.noteID, in: folder)
                        }
                        return true
                    }
                    let ids = id == Workspace.baseSourceID ? baseIDs() : [:]
                    noteItems = visible.map { LibraryItem(id: ids[$0.ref.noteID] ?? .linked($0.ref), title: $0.title, snippet: $0.snippet, modified: $0.modified, source: connector.displayName) }
                    if status == linkedTrouble { status = nil }
                } catch let error as VaultError {
                    linkedFailed(error.message)
                } catch {
                    linkedFailed("Couldn't list this vault.")
                }
            }
        case nil:
            noteItems = []
        }
    }

    private func itemID(_ ref: VaultNoteRef) -> LibraryItemID {
        guard ref.vaultID == Workspace.baseSourceID else { return .linked(ref) }
        return baseIDs()[ref.noteID] ?? .linked(ref)
    }

    /// What opens for a path of the base vault. Nil when there is nothing.
    func itemID(at path: String) -> LibraryItemID? {
        if listing.file(path) != nil, let id = fileID(for: .file(path)) { return id }
        guard FileManager.default.fileExists(atPath: workspace().vault.url(forRelativePath: path).path) else { return nil }
        guard Self.isNoteName(path) else { return .file(path) }
        return itemID(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path))
    }

    /// Every note of the pads and projects by its path, made once for a whole
    /// list.
    private func baseIDs() -> [String: LibraryItemID] {
        var ids: [String: LibraryItemID] = [:]
        let ws = workspace()
        for pad in ws.pads {
            let store = ws.store(for: pad)
            for note in store.liveNotes {
                if let file = store.fileURL(id: note.id) {
                    ids[Self.folder(of: pad) + "/" + file.lastPathComponent] = .note(pad, note.id)
                }
            }
            if case .project(let name) = pad {
                for file in ws.project(name).documents() {
                    ids["Projects/\(name)/docs/\(file.lastPathComponent)"] = .doc(project: name, fileName: file.lastPathComponent)
                }
            }
        }
        return ids
    }

    private func padItems(_ pad: Pad) -> [LibraryItem] {
        let ws = workspace()
        var out = ws.store(for: pad).liveNotes.filter { !$0.text.isEmpty }.map { note in
            LibraryItem(id: .note(pad, note.id), title: Self.title(note.text), snippet: Self.snippet(note.text), modified: note.updatedAt, source: pad.title)
        }
        if case .project(let name) = pad {
            // The others come with the files, which are looked at elsewhere.
            for url in ws.project(name).documents() where Self.isNoteName(url.lastPathComponent) {
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                out.append(LibraryItem(
                    id: .doc(project: name, fileName: url.lastPathComponent),
                    title: url.deletingPathExtension().lastPathComponent, snippet: Self.snippet(text),
                    modified: try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                    source: "\(name) · docs"
                ))
            }
        }
        return out
    }

    /// Searches every pad, project doc, and linked vault.
    private func search(_ q: String) {
        let ws = workspace()
        let lower = q.lowercased()
        var local: [LibraryItem] = []
        for pad in ws.pads {
            local += padItems(pad).filter { item in
                item.title.lowercased().contains(lower) || {
                    switch item.id {
                    case .note(let p, let id): ws.store(for: p).note(id: id)?.text.lowercased().contains(lower) ?? false
                    case .doc(let project, let file):
                        ((try? String(contentsOf: ws.project(project).docs.appendingPathComponent(file), encoding: .utf8)) ?? "")
                            .lowercased().contains(lower)
                    case .linked: false
                    }
                }()
            }
        }
        noteItems = local
        let connectors = self.connectors
        loadTask = Task {
            for (key, connector) in connectors {
                guard let hits = try? await connector.search(q), !Task.isCancelled else { continue }
                let ids = key == Workspace.baseSourceID ? baseIDs() : [:]
                noteItems += hits.map { LibraryItem(id: ids[$0.ref.noteID] ?? .linked($0.ref), title: $0.title, snippet: $0.snippet, modified: $0.modified, source: connector.displayName) }
            }
        }
    }

    // MARK: - Opening and saving

    /// What is on the canvas, for "What the AI reads".
    private var aiTarget: AIReadingModel.Target {
        guard let id = shownFile ?? selection else { return .nothing }
        if case .linked(let ref) = id, id.filePath == nil, ref.vaultID != Workspace.baseSourceID { return .linked }
        guard let path = basePath(of: id) else { return .nothing }
        return .file(path, id.filePath == nil ? .read(nil) : file.reading)
    }

    /// Shows the system's share list. Tests give it a fake.
    @ObservationIgnored var sharePresenter: ([Any], NSView, NSRect) -> Void = { items, view, rect in
        NSSharingServicePicker(items: items).show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    /// What Share hands on: the file itself, or a note as plain text. Nothing
    /// to hand on beeps instead of opening an empty list.
    var shareItems: [Any] {
        if selection?.filePath != nil { return selectedFile.map { [$0] } ?? [] }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [text]
    }

    func share(from view: NSView, in rect: NSRect) {
        saveNow()
        let items = shareItems
        guard !items.isEmpty else { return NSSound.beep() }
        sharePresenter(items, view, rect)
    }

    func toggleAIReading() {
        // An AI gets what is in the file, so what was typed goes there first.
        saveNow()
        ai.toggle()
    }

    private func open(_ id: LibraryItemID?) {
        defer { ai.look() }
        status = nil
        shownFile = nil
        guard let id else { return editor.show(nil) }
        if let path = id.filePath {
            editor.show(nil)
            shownFile = id
            return file.open(path, in: workspace())
        }
        editor.show(id)
        guard case .linked(let ref) = id, ref.vaultID != Workspace.baseSourceID else {
            if notes.text(of: id) == nil { status = "Couldn't open this note." }
            return
        }
        guard connectors[ref.vaultID] != nil else { status = "This vault isn't linked anymore."; return }
        // Without a page, what was read before says nothing about the file.
        if notes.text(of: id) == nil { loadedLinked[ref] = nil }
        readLinked(id)
    }

    /// The person's edit; saved after a short pause.
    func textChanged(_ newText: String) {
        editor.typed(newText)
    }

    /// Everything typed is in the store and on disk when this returns. For a
    /// linked note the save has only started.
    func saveNow() {
        notes.save()
    }

    private func hasVault(_ id: LibraryItemID) -> Bool {
        if case .linked(let ref) = id { connectors[ref.vaultID] != nil } else { true }
    }

    private func linked(_ id: LibraryItemID, _ work: @escaping (VaultNoteRef, any VaultConnector) async throws -> Void) {
        guard case .linked(let ref) = id, let connector = connectors[ref.vaultID] else { return }
        let previous = linkedWork[ref.vaultID]?.task
        lastLinkedWork += 1
        let number = lastLinkedWork
        let task = Task {
            await previous?.value
            do {
                try await work(ref, connector)
                // Not what else is said there, such as that both sides changed it.
                if selection == id, status == linkedTrouble { status = nil }
            } catch let error as VaultError {
                if selection == id || notes.unsavedText(of: id) != nil { linkedFailed(error.message) }
            } catch {
                linkedFailed("Couldn't reach \(connector.displayName).")
            }
            if linkedWork[ref.vaultID]?.number == number { linkedWork[ref.vaultID] = nil }
        }
        linkedWork[ref.vaultID] = (number, task)
    }

    private func linkedFailed(_ message: String) {
        linkedTrouble = message
        status = message
    }

    /// Typing in linked notes isn't in their vaults yet.
    var linkedMustSettle: Bool { !notes.unsavedLinked.isEmpty }

    /// Everything typed in linked notes is in their vaults when this returns.
    /// Or in Scratch, when a vault refuses it or doesn't answer in time. Wait
    /// for this before the vault changes or Context quits.
    func settleLinked() async {
        let end = notes.timing.now().addingTimeInterval(linkedPatience)
        // Twice, for what was typed during the first save.
        for _ in 0..<2 {
            notes.save()
            guard linkedMustSettle else { return }
            guard await linkedWorkEnds(by: end) else { break }
        }
        let left = notes.unsavedLinked
        guard !left.isEmpty else { return }
        notes.keepLinked(left)
        status = Self.keptInScratch
    }

    private static let keptInScratch = "The linked vault didn’t take your text, so it is in a note in Scratch."

    /// False when it takes too long. The work goes on.
    private func linkedWorkEnds(by date: Date) async -> Bool {
        let vaults = Set(notes.unsavedLinked.compactMap { if case .linked(let ref) = $0 { ref.vaultID } else { nil } })
        let work = vaults.compactMap { linkedWork[$0]?.task }, (answers, end) = AsyncStream.makeStream(of: Bool.self)
        // Never longer than that, should the clock be set back meanwhile.
        let patience = min(linkedPatience, max(0, date.timeIntervalSince(notes.timing.now())))
        let stop = notes.timing.after(patience) { end.yield(false) }
        let watch = Task {
            for one in work { await one.value }
            end.yield(true)
        }
        defer {
            stop()
            watch.cancel()
        }
        for await isDone in answers { return isDone }
        return false
    }

    private func readLinked(_ id: LibraryItemID) {
        linked(id) { [self] ref, connector in
            let note = try await connector.read(ref)
            // Before its words are on the page.
            await look(at: ref, in: connector)
            if keepsTypingOffBoard(id, note, connector) { return }
            guard selection == id || notes.unsavedText(of: id) != nil else { return }
            if selection == id, notes.unsavedText(of: id) == nil, let url = Self.boardURL(note, connector) {
                editor.show(nil)
                shownFile = id
                return file.openLinked(url)
            }
            loadedLinked[ref] = note
            notes.linkedRead(note.document.text, for: id)
        }
    }

    /// Where a linked note is, and whether no AI sees what is there.
    private struct LinkedPlace {
        let place: OpenNotes.Place
        /// The list that was asked. Nil when it couldn't be read.
        let list: HiddenFromAIs?
        let isListed: Bool

        /// True as well when the list is another one by now.
        func isHidden(by list: HiddenFromAIs) -> Bool {
            switch place {
            case .nowhere: false
            case .unknown: true
            case .file: isListed || self.list != list
            }
        }
    }

    /// Finds out where the note is now: its vault may be a link that leads to
    /// another folder since, or the folder has another name.
    private func look(at ref: VaultNoteRef, in connector: any VaultConnector) async {
        let vault = workspace().vault
        linkedPlaces[ref] = await Self.look(at: ref, in: connector, vault)
    }

    private nonisolated static func look(at ref: VaultNoteRef, in connector: any VaultConnector, _ vault: BaseVault) async -> LinkedPlace {
        let place = await place(of: ref, in: connector), list = try? vault.hiddenFromAIs()
        return LinkedPlace(place: place, list: list, isListed: place.file.flatMap { file in
            // By the folder, because the file may be gone; and by the file, which may be a link.
            list.map { $0.hides(at: file.deletingLastPathComponent()) || (FileManager.default.fileExists(atPath: file.path) && $0.hides(at: file)) }
        } ?? true)
    }

    /// Away from the main thread, because it asks the disk.
    nonisolated static func place(of ref: VaultNoteRef, in connector: any VaultConnector) async -> OpenNotes.Place {
        connector.file(of: ref).map(OpenNotes.Place.file) ?? (connector.folder == nil ? .nowhere : .unknown)
    }

    /// A board in a linked Obsidian vault, by the recognizer's rule. As text
    /// it would be Obsidian's own JSON, which nobody should type in.
    private static func boardURL(_ note: VaultNote, _ connector: any VaultConnector) -> URL? {
        guard let vault = connector as? ObsidianConnector else { return nil }
        let keys = note.document.keys
        let isNamed = note.ref.noteID.lowercased().hasSuffix(".excalidraw.md") && !keys.contains("source_hash")
        return keys.contains("excalidraw-plugin") || isNamed ? try? vault.fileURL(for: note.ref.noteID) : nil
    }

    /// Typed before it was there to read, and then it is a board: the words go
    /// to Scratch, and not into the board.
    private func keepsTypingOffBoard(_ id: LibraryItemID, _ note: VaultNote, _ connector: any VaultConnector) -> Bool {
        guard loadedLinked[note.ref] == nil, notes.unsavedText(of: id) != nil, Self.boardURL(note, connector) != nil else { return false }
        notes.keepLinked([id])
        status = Self.keptInScratch
        return true
    }

    /// What isn't saved stays with `notes` and is tried again. When another
    /// app changed the note, both changes are joined first. The page's place is
    /// looked up before each step, so that what lies in a folder no AI sees is
    /// at no moment open to one.
    private func saveLinked(_ id: LibraryItemID) {
        guard hasVault(id) else {
            // Unlinked. What was on its way when that happened is waited for.
            guard case .linked(let ref) = id, linkedWork[ref.vaultID] == nil else { return }
            notes.keepLinked([id])
            return status = Self.keptInScratch
        }
        linked(id) { [self] ref, connector in
            let most = 4
            for attempt in 1...most {
                guard notes.unsavedText(of: id) != nil else { return }
                await look(at: ref, in: connector)
                guard let text = notes.unsavedText(of: id) else { return }
                do {
                    // Typed before it was there to read.
                    guard var note = loadedLinked[ref] else { throw VaultError.conflict }
                    note.document = MarkdownDocument(parsing: text)
                    notes.linkedLeaves(id, true)
                    defer { notes.linkedLeaves(id, false) }
                    let written = try await connector.write(note)
                    await look(at: ref, in: connector)
                    loadedLinked[ref] = written
                    return notes.linkedSaved(text, for: id)
                } catch VaultError.conflict where attempt < most {
                    var latest = try await connector.read(ref)
                    if latest.document.text.allSatisfy(\.isWhitespace) {
                        // Some programs empty a file and then fill it.
                        try? await Task.sleep(for: .milliseconds(200))
                        latest = try await connector.read(ref)
                    }
                    await look(at: ref, in: connector)
                    if keepsTypingOffBoard(id, latest, connector) { return }
                    loadedLinked[ref] = latest
                    notes.linkedRead(latest.document.text, for: id)
                }
            }
        }
    }

    // MARK: - Projects and files

    /// Linked notes attach by reference; base-vault notes are copied into
    /// the project's docs.
    func addToProject(_ project: String) {
        guard let id = selection, id.filePath == nil else { return }
        saveNow()
        let ws = workspace()
        do {
            switch id {
            case .linked(let ref) where ref.vaultID == Workspace.baseSourceID:
                guard let connector = connectors[ref.vaultID] as? ObsidianConnector else { return }
                try ws.apply(.addDocument(project: project, file: connector.fileURL(for: ref.noteID)))
            case .linked(let ref):
                let title = items.first { $0.id == id }?.title ?? ref.noteID
                try ws.apply(.attachReference(project: project, ProjectReference(ref: ref, title: title)))
            case .note(let pad, let noteID):
                guard let url = ws.store(for: pad).fileURL(id: noteID) else { return }
                try ws.apply(.addDocument(project: project, file: url))
            case .doc(let from, let file):
                try ws.apply(.addDocument(project: project, file: ws.project(from).docs.appendingPathComponent(file)))
            }
            status = "Added to \(project)."
        } catch WorkspaceError.leftOutForAI {
            status = "Not added to \(project): parts of it, or all of it, are kept from AIs."
        } catch {
            status = "Couldn't add it to \(project)."
        }
    }

    /// Local file behind the selection, for Reveal and image lookup.
    var selectedFile: URL? {
        let ws = workspace()
        switch selection {
        case .note(let pad, let id)?: return ws.store(for: pad).fileURL(id: id)
        case .doc(let project, let file)?: return ws.project(project).docs.appendingPathComponent(file)
        case .linked(let ref)?:
            if let path = selection?.filePath { return ws.vault.url(forRelativePath: path) }
            guard let c = connectors[ref.vaultID] as? ObsidianConnector else { return nil }
            return try? c.fileURL(for: ref.noteID)
        case nil: return nil
        }
    }

    func imageURL(_ target: String) -> URL? {
        if case .linked(let ref)? = selection, let c = connectors[ref.vaultID] as? ObsidianConnector {
            return c.attachmentURL(target, in: ref)
        }
        guard let file = selectedFile else { return nil }
        return MarkdownBlocks.resolve(target, noteFolder: file.deletingLastPathComponent(), vaultRoot: workspace().vault.root)
    }

    static func title(_ text: String) -> String {
        let t = MarkdownDocument(parsing: text).title
        return t.isEmpty ? "Untitled" : String(t.prefix(80))
    }

    static func snippet(_ text: String) -> String {
        let body = MarkdownDocument(parsing: text).body
        let lines = body.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return String(lines.dropFirst().joined(separator: " ").prefix(120))
    }
}

struct CanvasReader: View {
    var text: String
    var imageURL: (String) -> URL?
    var followLink: (String) -> Void = { _ in }

    var body: some View {
        let doc = MarkdownDocument(parsing: text)
        VStack(alignment: .leading, spacing: ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing) {
            if !doc.keys.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(doc.keys, id: \.self) { key in
                        Text("\(key): \(doc.value(for: key) ?? "")").font(.caption).foregroundStyle(Color.ctx(.secondary))
                    }
                }
            }
            // Below properties the title can come after an empty line.
            let body = doc.keys.isEmpty ? doc.body : String(doc.body.drop(while: \.isNewline))
            let title = CanvasTypography.titleRange(in: body) != nil
            ForEach(Array(MarkdownBlocks.parse(body).enumerated()), id: \.offset) { blockIndex, block in
                switch block {
                case .text(let s):
                    VStack(alignment: .leading, spacing: ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing) {
                        let lines = s.components(separatedBy: "\n"), code = Self.fenced(lines)
                        ForEach(Array(lines.enumerated()), id: \.offset) { lineIndex, line in
                            if title, blockIndex == 0, lineIndex == 0 {
                                Self.title(line)
                            } else if title, blockIndex == 0, lineIndex == 1, line.isEmpty {
                                // As in `ContextTheme.emptyLineUnderTitle`.
                                Self.row("", font: ContextTheme.bodyFont, height: 0)
                                    .padding(.bottom, -ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing)
                            } else if code.contains(lineIndex) {
                                Self.row(AttributedString(line), font: ContextTheme.monoFont, height: CanvasTypography.bodyLineHeight, color: .secondary)
                            } else {
                                Self.line(line)
                                    .environment(\.openURL, OpenURLAction { url in
                                        guard url.scheme == "context-wiki", let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "target" })?.value else { return .systemAction }
                                        followLink(target)
                                        return .handled
                                    })
                            }
                        }
                    }
                case .image(let target, let alt):
                    image(target: target, alt: alt)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func image(target: String, alt: String) -> some View {
        if PageParts.embed("![[\(target)]]") != nil {
            // The table itself is on the page that is written on.
            Text("The table “\(NoteTableSource.name(target))” is shown while you edit (⌘E).").font(.caption).foregroundStyle(Color.ctx(.secondary))
        } else if let url = imageURL(target) {
            if url.isFileURL, let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 420)
                    .accessibilityLabel(alt)
            } else if !url.isFileURL {
                AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                    .frame(maxHeight: 420)
            } else {
                Text("Image not found: \(target)").font(.caption).foregroundStyle(Color.ctx(.secondary))
            }
        } else {
            Text("Image not found: \(target)").font(.caption).foregroundStyle(Color.ctx(.secondary))
        }
    }

    /// A prose note's first line, set like the editor's title.
    static func title(_ line: String) -> some View {
        row(styled(heading(line)?.words ?? line), font: ContextTheme.titleFont, height: CanvasTypography.titleLineHeight)
            .padding(.bottom, ContextSettings.shared.fontSize * (CanvasTypography.titleSpacing - CanvasTypography.paragraphSpacing))
    }

    /// One line of the note, whose rows are each `height` tall, as a share of
    /// the text size. The font's own height is part of that, and the rest is
    /// above and below the letters.
    static func row(_ words: AttributedString, font: NSFont, height: CGFloat, color: ThemeToken = .text) -> some View {
        let room = max(0, ContextSettings.shared.fontSize * height - ContextTheme.naturalLine(font))
        return Text(words)
            .font(Font(font))
            .foregroundStyle(Color.ctx(color))
            .lineSpacing(room)
            // An empty line is as tall as one with words.
            .frame(minHeight: ContextTheme.naturalLine(font))
            .padding(.vertical, room / 2)
    }

    /// The lines of code blocks, with the fences around them.
    static func fenced(_ lines: [String]) -> Set<Int> {
        var found: Set<Int> = [], open: String?
        for (index, line) in lines.enumerated() {
            let words = line.trimmingCharacters(in: .whitespaces)
            if let fence = open {
                found.insert(index)
                if words.hasPrefix(fence), words.allSatisfy({ $0 == fence.first }) { open = nil }
            } else if let mark = words.first, mark == "`" || mark == "~" {
                let fence = String(words.prefix { $0 == mark })
                guard fence.count > 2, mark == "~" || !words.dropFirst(fence.count).contains("`") else { continue }
                found.insert(index)
                open = fence
            }
        }
        return found
    }

    /// The level and the words of a line like `## Findings`.
    static func heading(_ line: String) -> (level: Int, words: String)? {
        let level = line.prefix(while: { $0 == "#" }).count, rest = line.dropFirst(level)
        guard (1...6).contains(level), let space = rest.first, space == " " || space == "\t" else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func styled(_ text: String) -> AttributedString {
        guard var words = try? AttributedString(
            markdown: linkedMarkdown(text), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return AttributedString(text) }
        for run in words.runs {
            if run.link != nil {
                words[run.range].foregroundColor = Color.ctx(.accent)
                words[run.range].underlineStyle = .single
            } else if run.inlinePresentationIntent?.contains(.code) == true {
                words[run.range].foregroundColor = Color.ctx(.secondary)
            }
        }
        return words
    }

    static func wikiTargets(_ line: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?<!!)\[\[([^\]]+)\]\]"#) else { return [] }
        let string = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: string.length))
            .map { string.substring(with: $0.range(at: 1)) }
    }

    static func linkedMarkdown(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(?<!!)\[\[([^\]]+)\]\]"#) else { return text }
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).reversed() {
            let target = (text as NSString).substring(with: match.range(at: 1))
            let parts = target.components(separatedBy: "|")
            let label = parts.last ?? target
            let encoded = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            result.replaceCharacters(in: match.range, with: "[\(label)](context-wiki://open?target=\(encoded))")
        }
        return result as String
    }

    /// Headings below the title, list marks and quotes, as in the editor.
    static func line(_ line: String) -> some View {
        let heading = heading(line), size = ContextSettings.shared.fontSize
        let mark = heading == nil ? line.prefixMatch(of: /[ \t]*(?:[-+*]|[0-9]+[.)])[ \t]+(?:\[[ xX]\])?/)?.output ?? "" : ""
        var first = AttributedString(mark)
        first.foregroundColor = Color.ctx(.secondary)
        return row(
            first + styled(heading?.words ?? String(line.dropFirst(mark.count))),
            font: heading.map { ContextTheme.headingFont($0.level) } ?? ContextTheme.bodyFont,
            height: heading.map { CanvasTypography.headingLineHeight($0.level) } ?? CanvasTypography.bodyLineHeight,
            color: line.prefixMatch(of: /[ ]{0,3}>/) == nil ? .text : .secondary
        )
        .padding(.top, heading == nil ? 0 : size * CanvasTypography.headingAbove)
        .padding(.bottom, heading == nil ? 0 : size * (CanvasTypography.headingBelow - CanvasTypography.paragraphSpacing))
    }
}

@MainActor
final class LibraryWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var model: LibraryModel?
    let prompt = PromptBox()
    /// What the app adds to the box of this window.
    var fitPrompt: (inout PromptEnvironment) -> Void = { _ in }
    private let workspace: () -> Workspace
    private let registry: LinkedVaultRegistry?
    private let notes: OpenNotes?

    init(workspace: @escaping () -> Workspace, registry: LinkedVaultRegistry? = .standard, notes: OpenNotes? = nil) {
        self.workspace = workspace
        self.registry = registry
        self.notes = notes
        super.init()
    }

    func show() {
        present(selecting: nil)
    }

    /// Shows the Library on one item, selected before the window fronts
    /// so the previously open note never flashes.
    func show(selecting id: LibraryItemID) {
        present(selecting: id)
    }

    private func present(selecting target: LibraryItemID?) {
        if let window, let model {
            model.reloadSources()
            if let target { select(target, in: model) }
            model.windowShown()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = LibraryModel(workspace: workspace, registry: registry, notes: notes)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: WindowPlacement.fittedSize(in: WindowPlacement.primaryVisible)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Library"
        // Zen: no visible title bar; the traffic lights always show.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = ContextTheme.editorBackground
        window.isReleasedWhenClosed = false
        WindowPlacement.place(window, autosaveName: "ContextLibrary2")
        window.delegate = self
        // Open on a note, so the Library starts as the note alone.
        if let target {
            select(target, in: model)
        } else {
            model.selection = model.items.first?.id
            if model.selection == nil { model.reveal.showAll() }
        }
        let hosting = NSHostingView(rootView: LibraryView(model: model))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let container = ZenContainerView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.onPointer = { [weak model] point, _ in model?.pointer(point) }
        window.contentView = container
        var environment = PromptEnvironment.library(model, workspace)
        fitPrompt(&environment)
        prompt.install(in: container, environment: environment)
        model.onKindShown = { [weak self] in self?.prompt.pageChanged() }
        model.editor.window = window
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(cameForward), name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
        window.center()
        self.window = window
        self.model = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Points the model at `id`; a document first switches the source to
    /// its project so the item sits in the list being shown.
    private func select(_ id: LibraryItemID, in model: LibraryModel) {
        if case .doc(let project, _) = id { model.source = .pad(.project(project)) }
        model.selection = model.fileID(for: id) ?? id
    }

    /// A board is saved first; then the window closes by itself.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let model, model.file.mustSettle else { return true }
        Task { if await model.settleBoard() { sender.close() } }
        return false
    }

    @objc private func cameForward() { model?.cameForward() }
    @objc private func closed() { model?.windowClosed() }
}
