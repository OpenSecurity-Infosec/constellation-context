import ContextDocuments
import ContextDomain
import ContextIndex
import Foundation

/// The search index of the base vault while the app runs: one writer, one
/// watcher and one reader. All work is off the main thread; every call here
/// returns at once.
@MainActor
final class AppIndex {
    /// Files or folders that something changed, relative to the base vault.
    /// An empty list means anything may have changed.
    var onFilesChanged: ([String]) -> Void = { _ in }
    /// A search may answer differently now.
    var onIndexChanged: () -> Void = {}
    /// What was found before is of another vault.
    var onVaultChanged: () -> Void = {}

    let registry: DocumentRegistry
    private let databaseURL: URL

    private struct Open: Sendable {
        let vaultRoot: URL
        let store: IndexStore
        let reader: IndexReader
        let watcher: IndexWatcher
        /// Searches the notes themselves when the index can't.
        var files: NoteFiles
    }

    private var open: Open?
    /// Answers of an earlier vault are recognised by their number.
    private var number = 0
    private var hasScanned = false
    /// Why the watcher can't write the index.
    private var failure: IndexError?
    private var hasUsedFiles = false
    private var repair: Task<Void, Never>?
    private var nextRepair = ContinuousClock.now
    /// The earlier vault being let go of. The next one waits for it, because
    /// both use the same index file.
    private var ending: Task<Void, Never>?

    /// No default for the place, so that no test gets the person's index.
    init(databaseURL: URL, registry: DocumentRegistry = .context) {
        self.databaseURL = databaseURL
        self.registry = registry
    }

    var vaultRoot: URL? { open?.vaultRoot }

    /// For what is drawn on the person's own page and nowhere else, such as a
    /// table of notes. Nil until the index is started.
    var reader: IndexReader? { open?.reader }

    /// Posted with this object when a search may answer differently now, for
    /// any number of open pages. `onIndexChanged` is the finder's.
    nonisolated static let changed = Notification.Name("ContextIndexChanged")

    // MARK: - Starting and stopping

    /// Call it once the first window is on screen, and again when the base
    /// vault is another folder.
    func start(vaultRoot: URL) {
        guard open?.vaultRoot != vaultRoot else { return }
        stop()
        number += 1
        let current = number
        let store = IndexStore(databaseURL: databaseURL, vaultRoot: vaultRoot, registry: registry)
        let watcher = IndexWatcher(store: store, vaultRoot: vaultRoot) { [weak self] event in
            Task { @MainActor in
                guard let self, self.number == current else { return }
                self.handle(event)
            }
        } onPaths: { [weak self] paths in
            Task { @MainActor in
                guard let self, self.number == current else { return }
                self.onFilesChanged(paths)
            }
        }
        open = Open(
            vaultRoot: vaultRoot, store: store,
            reader: IndexReader(databaseURL: databaseURL, vaultRoot: vaultRoot, registry: registry),
            watcher: watcher, files: NoteFiles(vaultRoot: vaultRoot, databaseURL: databaseURL))
        Task.detached(priority: .utility) { [ending] in
            await ending?.value
            watcher.start()
        }
    }

    func stop() {
        guard let old = open else { return }
        open = nil
        number += 1
        (hasScanned, hasUsedFiles, failure, nextRepair) = (false, false, nil, .now)
        repair?.cancel()
        repair = nil
        ending = Task.detached { [ending] in
            await ending?.value
            await old.watcher.stop()
            await old.store.close()
            await old.reader.close()
        }
        onVaultChanged()
    }

    /// For `applicationWillTerminate`. A scan that can't stop in time is no
    /// loss: what is stored is whole, and the next launch goes on from there.
    func closeForQuit(waitingAtMost limit: DispatchTimeInterval = .milliseconds(500)) {
        stop()
        guard let ending else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await ending.value
            done.signal()
        }
        _ = done.wait(timeout: .now() + limit)
    }

    private func handle(_ event: IndexWatcher.Event) {
        switch event {
        case .scanned(let stats):
            // What changed before the watcher listened went unseen.
            if !hasScanned { onFilesChanged([]) }
            (hasScanned, failure) = (true, nil)
            if stats.indexed + stats.removed > 0 || hasUsedFiles { indexChanged() }
        case .updated(let stats):
            failure = nil
            if stats.indexed + stats.removed > 0 { indexChanged() }
        case .failed(let error): failure = error // The next search says so.
        }
    }

    private func indexChanged() {
        dropFiles()
        onIndexChanged()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Lets go of the notes that were read without an index.
    private func dropFiles() {
        guard hasUsedFiles, let old = open else { return }
        open?.files = NoteFiles(vaultRoot: old.vaultRoot, databaseURL: databaseURL)
        hasUsedFiles = false
    }

    func finderClosed() { dropFiles() }

    /// For tests: who holds the notes' text while there is no index.
    var files: NoteFiles? { open?.files }

    /// How the Context vault stands, for Settings.
    enum Standing: Equatable {
        /// Not everything was read yet.
        case reading
        case ready
        case trouble(String)
    }

    var standing: Standing { failure.map { .trouble($0.message) } ?? (hasScanned ? .ready : .reading) }

    // MARK: - Using it

    /// For the finder only. `notice` says why only notes were searched.
    func find(_ text: String, inProject project: String?, forMyAIs: Bool = false) async throws -> (answer: PersonAnswer, notice: String?) {
        guard let open else { throw IndexError.notBuilt }
        do {
            return (try await open.reader.find(text, inProject: project, aiKinds: forMyAIs ? AIFileKind.all : nil), nil)
        } catch let error as CancellationError {
            throw error
        } catch {
            let error = error as? IndexError ?? .busy
            repairIfNeeded(error)
            hasUsedFiles = true
            // "Not finished yet" is not the whole truth if it can't finish.
            let reason = [.noIndex, .notBuilt].contains(error) ? failure ?? error : error
            return (try await open.files.find(text, inProject: project, aiKinds: forMyAIs ? AIFileKind.all : nil), reason.message + " Only notes are searched.")
        }
    }

    /// One question to the disk, for a single file, before something is done to it.
    func isThere(_ path: String) -> Bool {
        guard let root = open?.vaultRoot else { return false }
        return (try? root.appendingPathComponent(path).checkResourceIsReachable()) == true
    }

    /// The person opened this file.
    func markOpened(_ path: String) {
        guard let store = open?.store else { return }
        Task.detached(priority: .utility) { try? await store.markOpened(path: path) }
    }

    /// The watcher notices a lost index only at the next change in the vault.
    private func repairIfNeeded(_ error: IndexError) {
        guard error == .noIndex || error == .damaged, hasScanned, repair == nil, nextRepair <= .now, let store = open?.store else { return }
        let current = number
        repair = Task(priority: .utility) { [weak self] in
            let isDone = (try? await store.rebuild(lookingForDamage: error == .damaged)) != nil
            guard let self, self.number == current else { return }
            self.repair = nil
            self.nextRepair = .now + .seconds(5)
            if isDone { self.indexChanged() }
        }
    }
}
