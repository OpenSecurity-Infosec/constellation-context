import ContextStore
import ContextVault
import Foundation

/// Takes up what the index's watcher reports. Asking `OpenNotes` to check the
/// files reads a whole pad's folder on the main thread, so it is asked only
/// when an open note's own file is another one than Context knows. Finding
/// that out happens away from the main thread, from the open notes' files
/// alone.
@MainActor
final class FileNotices {
    /// What an open note's file should hold.
    struct Page: Sendable {
        var id: LibraryItemID
        var url: URL
        var identity: FileIdentity?
        /// Nil when nobody knows: then the file always counts as another.
        var text: String?
        var wasLocked = false
        /// The file as it was when `OpenNotes` last looked at it for this.
        var looked: Looked?
    }

    enum Looked: Equatable, Sendable {
        case missing(URL)
        case data(Data)
    }

    struct Answer: Sendable {
        var news: [LibraryItemID: Looked] = [:]
        var locked: Set<LibraryItemID> = []
        var projects: [String] = []
    }

    /// The open notes with their files, and their text if all of it is saved.
    var pages: () -> [(page: Page, isSaved: Bool)] = { [] }
    var workspace: () -> Workspace?
    var checkOpenNotes: () -> Void = {}
    var projectsChanged: ([String]) -> Void = { _ in }

    /// Empty: anything may have changed.
    private var waiting: Set<String>?
    private var isBusy = false
    /// The text each open note's file had when it and the page last agreed.
    private var agreed: [LibraryItemID: String] = [:]
    private var looked: [LibraryItemID: Looked] = [:]
    private var locked: Set<LibraryItemID> = []
    private let queue = DispatchQueue(label: "context.notices", qos: .utility)

    init(workspace: @escaping () -> Workspace?) { self.workspace = workspace }

    /// The vault is another one.
    func forget() {
        waiting = nil
        (agreed, looked, locked) = ([:], [:], [])
    }

    /// No paths: anything may have changed. Takes them up now, and then once
    /// a second at most.
    func hear(_ paths: [String]) {
        if paths.isEmpty { waiting = [] } else if waiting != [] { waiting = (waiting ?? []).union(paths) }
        guard !isBusy else { return }
        isBusy = true
        Task { [weak self] in
            while let self, let paths = waiting {
                waiting = nil
                await takeUp(paths)
                try? await Task.sleep(for: .seconds(1))
            }
            self?.isBusy = false
        }
    }

    /// After a save: what is saved is what the file has.
    func remember() { _ = expected() }

    func takeUp(_ paths: Set<String>) async {
        guard let workspace = workspace() else { return }
        let pages = expected()
        let answer = await withCheckedContinuation { done in
            queue.async { done.resume(returning: Self.look(paths, pages, workspace)) }
        }
        guard self.workspace() === workspace else { return }
        locked = answer.locked
        if !answer.projects.isEmpty { projectsChanged(answer.projects) }
        guard !answer.news.isEmpty else { return }
        // Context may have saved meanwhile; then this was only its own text.
        let now = Dictionary(expected().map { ($0.id, $0.text) }, uniquingKeysWith: { $1 })
        let before = Dictionary(pages.map { ($0.id, $0.text) }, uniquingKeysWith: { $1 })
        guard answer.news.keys.allSatisfy({ now[$0] == before[$0] }) else { return hear(Array(paths)) }
        looked.merge(answer.news) { $1 }
        checkOpenNotes()
    }

    private func expected() -> [Page] {
        let open = pages()
        let ids = Set(open.map(\.page.id))
        agreed = agreed.filter { ids.contains($0.key) }
        looked = looked.filter { ids.contains($0.key) }
        return open.map { page, isSaved in
            var page = page
            if isSaved { agreed[page.id] = page.text } else { page.text = agreed[page.id] }
            page.wasLocked = locked.contains(page.id)
            page.looked = looked[page.id]
            return page
        }
    }

    // MARK: - Away from the main thread

    private nonisolated static func look(_ paths: Set<String>, _ pages: [Page], _ workspace: Workspace) -> Answer {
        var answer = Answer()
        let folder = workspace.vault.projects.lastPathComponent.lowercased()
        var names: Set<String> = [], isAny = paths.isEmpty, isNote = paths.isEmpty
        for path in paths {
            let parts = path.split(separator: "/")
            guard !parts.contains(where: { $0.hasPrefix(".") }) else { continue }
            isNote = true
            guard parts.first?.lowercased() == folder else { continue }
            if parts.count > 1 { names.insert(String(parts[1])) } else { isAny = true }
        }
        if isAny || !names.isEmpty { answer.projects = workspace.projects.filter { isAny || names.contains($0) } }
        for page in pages {
            let isLocked = FileManager.default.fileExists(atPath: page.url.path) && !FileManager.default.isWritableFile(atPath: page.url.path)
            if isLocked { answer.locked.insert(page.id) }
            guard isNote else { continue }
            guard let data = try? Data(contentsOf: page.url) else {
                let isBack = page.identity?.location(in: workspace.vault) != nil
                if page.looked != .missing(page.url) || isBack { answer.news[page.id] = .missing(page.url) }
                continue
            }
            let isAsKnown = page.text.map { text in
                data.elementsEqual(text.utf8) || String(validating: data, as: UTF8.self).map(OpenNotes.shown) == OpenNotes.shown(text)
            } ?? false
            if page.wasLocked && !isLocked || !isAsKnown && page.looked != .data(data) { answer.news[page.id] = .data(data) }
        }
        return answer
    }
}
