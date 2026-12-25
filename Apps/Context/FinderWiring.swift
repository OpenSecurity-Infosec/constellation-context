import AppKit
import ContextDomain
import ContextStore
import ContextVault

/// What the watcher said that wasn't looked at yet.
struct FileNotices {
    /// Empty: anything may have changed.
    var waiting: Set<String>?
    var isBusy = false
    /// The note on the overlay's page as its last save left it.
    var saved: (path: String, text: String)?
}

/// What the finder and the window of AI changes do in the app.
extension ContextWindowController {
    // MARK: - The index

    /// Once the first window is on screen, and again for another vault.
    func startIndex() {
        guard let index else { return }
        index.onFilesChanged = { [weak self] in self?.filesChanged($0) }
        index.start(vaultRoot: workspace.vault.root)
        // A note may have been made private while Context wasn't running.
        refreshProjectFiles(workspace.projects)
    }

    /// Something in the vault changed, whoever did it. No paths: anything may
    /// have. Looked at now, and then once a second at most: it reads a whole
    /// folder's names, and a sync program can report changes all the time.
    private func filesChanged(_ paths: [String]) {
        if !paths.isEmpty {
            let news = paths.filter { !$0.split(separator: "/").contains { $0.hasPrefix(".") } && !isOwnSave($0) }
            guard !news.isEmpty else { return }
            if notices.waiting != [] { notices.waiting = (notices.waiting ?? []).union(news) }
        } else {
            notices.waiting = []
        }
        guard !notices.isBusy else { return }
        notices.isBusy = true
        Task { [weak self] in
            while let self, let waiting = notices.waiting {
                notices.waiting = nil
                lookAt(Array(waiting))
                try? await Task.sleep(for: .seconds(1))
            }
            self?.notices.isBusy = false
        }
    }

    func rememberSaved() {
        notices.saved = nil
        let store = store, id = noteID
        guard index != nil, !store.isUnsaved(id: id), let url = store.fileURL(id: id),
              let path = workspace.vault.relativePath(of: url), let text = store.note(id: id)?.text else { return }
        notices.saved = (path, text)
    }

    /// The watcher reports Context's own saves too, a moment after each pause
    /// in typing. Then the file has just what was saved.
    private func isOwnSave(_ path: String) -> Bool {
        guard let saved = notices.saved, saved.path == path, store.isUnsaved(id: noteID) || store.note(id: noteID)?.text == saved.text,
              let data = try? Data(contentsOf: workspace.vault.root.appendingPathComponent(path)) else { return false }
        return data.elementsEqual(saved.text.utf8)
    }

    func lookAt(_ paths: [String]) {
        openNotes.noteFilesChanged(paths: paths)
        let folder = workspace.vault.projects.lastPathComponent.lowercased()
        var names: Set<String> = []
        var isAny = paths.isEmpty
        for path in paths {
            let parts = path.split(separator: "/", maxSplits: 2)
            guard parts.first?.lowercased() == folder else { continue }
            if parts.count > 1 { names.insert(String(parts[1])) } else { isAny = true }
        }
        guard isAny || !names.isEmpty else { return }
        projectInfoCache = nil
        refreshProjectFiles(workspace.projects.filter { isAny || names.contains($0) })
    }

    private func refreshProjectFiles(_ names: [String]) {
        for name in names { projects.refreshSoon(workspace.project(name), workspace: workspace) }
    }

    // MARK: - The finder

    /// ⌘K, over the Library if the person is there.
    func toggleFinder() {
        if finder?.isOpen == true { return hideFinder() }
        if let page = library.window, page.isKeyWindow {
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
        let finder = finder ?? FinderController(index: index, actions: finderActions)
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
        reveal(workspace.vault.root.appendingPathComponent(item.path))
    }

    /// Notes open in the window the finder is over, other Markdown in the
    /// Library. What Context can't show yet is shown in the Mac's Finder.
    private func open(_ item: FinderItem) {
        flushNow()
        guard item.kind == .note, (item.path as NSString).pathExtension.lowercased() == "md" else { return revealInFinder(item) }
        switch workspace.locate(relativePath: item.path) {
        case .note(let pad, let id) where finderPage != nil && finderPage === library.window:
            library.show(selecting: .note(pad, id))
        case .note, .document:
            showNote(path: item.path)
        case nil:
            library.show(selecting: .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: item.path)))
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

    func showAIHistory() {
        if !hasAIHistory {
            hasAIHistory = true
            AIHistoryWindowController.configure(
                workspace: { [weak self, workspace] in self?.workspace ?? workspace },
                openNote: { [weak self] in self?.openNote(path: $0) ?? false },
                beforeChange: { [weak self] in self?.openNotes.beforeChange() },
                afterChange: { [weak self] in self?.openNotes.afterChange() })
        }
        AIHistoryWindowController.shared?.show()
    }
}
