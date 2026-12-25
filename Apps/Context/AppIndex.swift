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
    private var hasUsedFiles = false
    private var repair: Task<Void, Never>?
    private var nextRepair = ContinuousClock.now
    /// The earlier vault being let go of. The next one waits for it, because
    /// both use the same index file.
    private var ending: Task<Void, Never>?

    init(databaseURL: URL = IndexStore.defaultDatabaseURL(), registry: DocumentRegistry = .context) {
        self.databaseURL = databaseURL
        self.registry = registry
    }

    var vaultRoot: URL? { open?.vaultRoot }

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
        (hasScanned, hasUsedFiles, nextRepair) = (false, false, .now)
        repair?.cancel()
        repair = nil
        ending = Task.detached { [ending] in
            await ending?.value
            await old.watcher.stop()
            await old.store.close()
            await old.reader.close()
        }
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
            hasScanned = true
            if stats.indexed + stats.removed > 0 || hasUsedFiles { indexChanged() }
        case .updated(let stats):
            if stats.indexed + stats.removed > 0 { indexChanged() }
        case .failed: break // The next search says so.
        }
    }

    private func indexChanged() {
        if hasUsedFiles, let old = open {
            // Lets go of the notes it holds.
            open?.files = NoteFiles(vaultRoot: old.vaultRoot, databaseURL: databaseURL)
            hasUsedFiles = false
        }
        onIndexChanged()
    }

    // MARK: - Using it

    /// For the finder only. `notice` says why only notes were searched.
    func find(_ text: String, inProject project: String?) async throws -> (answer: PersonAnswer, notice: String?) {
        guard let open else { throw IndexError.notBuilt }
        do {
            return (try await open.reader.find(text, inProject: project), nil)
        } catch let error as CancellationError {
            throw error
        } catch {
            let error = error as? IndexError ?? .busy
            repairIfNeeded(error)
            hasUsedFiles = true
            return (try await open.files.find(text, inProject: project), error.message + " Only notes are searched.")
        }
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
