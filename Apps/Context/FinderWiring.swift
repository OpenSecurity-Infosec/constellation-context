import AppKit
import ContextDomain
import ContextStore
import ContextVault

/// What the finder and the window of AI changes do in the app.
extension ContextWindowController {
    // MARK: - The index

    /// Once the first window is on screen, and again for another vault.
    func startIndex() {
        guard let index else { return }
        linkedSources.look()
        NoteTableSource.connect(self, index)
        index.onFilesChanged = { [weak self] in
            self?.notices.hear($0)
            self?.openNotes.held.hear($0)
            self?.library.model?.filesChanged($0)
            self?.onFilesChanged($0)
        }
        index.start(vaultRoot: workspace.vault.root)
        // A note may have been made private while Context wasn't running.
        refreshProjectFiles(workspace.projects)
    }

    func makeNotices() -> FileNotices {
        let notices = FileNotices(workspace: { [weak self] in self?.workspace })
        notices.pages = { [weak self] in self?.openPages() ?? [] }
        notices.checkOpenNotes = { [weak self] in self?.openNotes.noteFilesChanged(paths: []) }
        notices.projectsChanged = { [weak self] in
            self?.projectInfoCache = nil
            self?.refreshProjectFiles($0)
        }
        return notices
    }

    /// The notes on the overlay's page and in the Library, if they are files
    /// of the base vault.
    private func openPages() -> [(page: FileNotices.Page, isSaved: Bool)] {
        var ids = [LibraryItemID.note(pad, noteID)]
        if let other = library.model?.selection, other != ids[0] { ids.append(other) }
        return ids.compactMap { id in
            switch id {
            case .note(let pad, let note):
                let store = workspace.store(for: pad)
                guard let file = store.file(id: note) else { return nil }
                return (.init(id: id, url: file.url, identity: file.identity, text: store.note(id: note)?.text), !store.isUnsaved(id: note))
            case .doc(let project, let file):
                let url = workspace.project(project).docs.appendingPathComponent(file)
                return (.init(id: id, url: url, text: openNotes.text(of: id)), openNotes.unsavedText(of: id) == nil)
            case .linked(let ref):
                guard ref.vaultID == Workspace.baseSourceID else { return nil }
                let url = workspace.vault.url(forRelativePath: ref.noteID)
                return (.init(id: id, url: url, text: openNotes.text(of: id)), openNotes.unsavedText(of: id) == nil)
            }
        }
    }

    /// What the person keeps from AIs has changed.
    func hiddenListChanged() { refreshProjectFiles(workspace.projects) }

    private func refreshProjectFiles(_ names: [String]) {
        for name in names { projects.refreshSoon(workspace.project(name), workspace: workspace) }
    }

    // MARK: - The finder

    /// ⌘K, over the Library if the person is there.
    func toggleFinder(from key: NSWindow? = NSApp.keyWindow) {
        if finder?.isOpen == true { return hideFinder() }
        if let page = library.window, page === key {
            let project: String? = switch library.model?.selection {
            case .note(.project(let name), _), .doc(let name, _): name
            default: nil
            }
            openFinder(over: page, project: project)
        } else {
            if !window.isVisible { show() }
            openFinder(over: window, project: projectName)
        }
    }

    /// `context://search`
    func find(_ text: String) {
        show()
        openFinder(over: window, project: projectName, text: text)
    }

    func hideFinder() { finder?.close() }

    private func openFinder(over page: NSWindow, project: String?, text: String = "") {
        guard let index else { return }
        flushNow()
        let finder = finder ?? FinderController(index: index, actions: finderActions, linked: linkedSources)
        self.finder = finder
        finderPage = page
        finder.show(over: page, project: project, text: text)
    }

    private var finderActions: FinderActions {
        var actions = FinderActions(open: { [weak self] item, _ in self?.open(item) })
        actions.trash = { [weak self] in self?.trash($0) }
        actions.reveal = { [weak self] in self?.revealInFinder($0) }
        return actions
    }

    private func revealInFinder(_ item: FinderItem) {
        if let source = item.source { return linkedSources.folder(source.id).map { reveal($0.appendingPathComponent(item.path)) } ?? NSSound.beep() }
        reveal(workspace.vault.root.appendingPathComponent(item.path))
    }

    /// Notes open in the window the finder is over, everything else in the
    /// Library.
    private func open(_ item: FinderItem) {
        if let source = item.source {
            flushNow()
            return library.show(selecting: .linked(VaultNoteRef(vaultID: source.id, noteID: item.path)))
        }
        openInContext(path: item.path, isNote: item.kind == .note, inLibrary: finderPage != nil && finderPage === library.window)
    }

    /// `inLibrary`: the pads' notes too.
    func openInContext(path: String, isNote: Bool, inLibrary: Bool = false) {
        flushNow()
        guard isNote, (path as NSString).pathExtension.lowercased() == "md" else {
            return library.show(selecting: .file(path))
        }
        switch workspace.locate(relativePath: path) {
        case .note(let pad, let id) where inLibrary:
            library.show(selecting: .note(pad, id))
        case .note, .document:
            showNote(path: path)
        case nil:
            library.show(selecting: .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path)))
        }
    }

    /// Returns what brings the note back. Only a pad's note can come back, so
    /// nothing else goes.
    private func trash(_ item: FinderItem) -> (() -> Void)? {
        flushNow()
        guard case .note(let pad, let id)? = workspace.locate(relativePath: item.path) else {
            finder?.model.warn("Context can't bring this file back from the trash yet, so it was left where it is.")
            return nil
        }
        let workspace = workspace, wasOpen = pad == self.pad && id == noteID
        let listed = LibraryItemID.note(pad, id), wasInLibrary = library.model?.selection == listed
        trash(pad, id: id)
        let next = noteID
        let undo: () -> Void = { [weak self] in
            // Not after a switch to another vault.
            guard let self, self.workspace === workspace else { return }
            restore(pad, id: id, reopening: wasOpen && noteID == next)
            library.model?.loadItems()
            if wasInLibrary, library.model?.selection == nil { library.model?.selection = listed }
        }
        guard index?.isThere(item.path) != true else {
            undo()
            finder?.model.warn("That note couldn't be moved to the trash.")
            return nil
        }
        if wasInLibrary { library.model?.selection = nil }
        library.model?.loadItems()
        return undo
    }

    // MARK: - What the AIs changed

    func showAIHistory(turn: String? = nil) {
        if !hasAIHistory {
            hasAIHistory = true
            AIHistoryWindowController.configure(
                workspace: { [currentWorkspace] in currentWorkspace() },
                openNote: { [weak self] in self?.openNote(path: $0) ?? false },
                beforeChange: { [weak self] in self?.openNotes.beforeChange() },
                afterChange: { [weak self] in self?.openNotes.afterChange() })
        }
        AIHistoryWindowController.shared?.show(turn: turn)
    }
}
