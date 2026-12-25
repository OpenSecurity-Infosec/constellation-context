import CoreServices
import Foundation
import Synchronization

/// Keeps the index up to date while the app runs. It starts listening first
/// and then scans the vault, so nothing falls between the two.
///
/// A change that could not be stored is kept and tried again. When the system
/// reports that it dropped events, the whole vault is scanned.
public final class IndexWatcher: Sendable {
    public enum Event: Sendable {
        case scanned(IndexStats)
        case updated(IndexStats)
        /// It tries again by itself, except after `.newerVersion` and
        /// `.closed`: then search the files instead.
        case failed(IndexError)
    }

    /// What has changed and is not in the index yet.
    private struct Inbox {
        var paths: Set<String> = []
        /// At the start, and whenever only a full scan is certain.
        var needsScan = true
        /// The vault moved or its drive came or went, so listen anew.
        var needsStream = false
        var isStopped = false
    }

    /// Shared with the system's callback, which may outlive the watcher.
    private final class Shared: Sendable {
        let inbox = Mutex(Inbox())
        let wake: AsyncStream<Void>.Continuation
        let signals: AsyncStream<Void>
        let onPaths: @Sendable ([String]) -> Void

        init(_ onPaths: @escaping @Sendable ([String]) -> Void) {
            self.onPaths = onPaths
            (signals, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        func add(_ change: (inout Inbox) -> Void) {
            inbox.withLock {
                change(&$0)
                // Beyond this, a scan costs less than looking at each path.
                if $0.paths.count > IndexWatcher.mostPaths {
                    $0.paths = []
                    $0.needsScan = true
                }
            }
            wake.yield()
        }

        /// Takes everything, all at once.
        func take() -> Inbox {
            inbox.withLock { inbox in
                let taken = inbox
                inbox = Inbox(needsScan: false, isStopped: inbox.isStopped)
                return taken
            }
        }
    }

    static let mostPaths = 20_000

    private let store: IndexStore
    private let vaultRoot: URL
    private let onEvent: @Sendable (Event) -> Void
    private let shared: Shared
    private let task = Mutex<Task<Void, Never>?>(nil)

    /// - Parameter onPaths: what the system reports, as soon as it does and
    ///   whether or not the index can store it: vault-relative files and
    ///   folders. An empty list means anything may have changed.
    public init(
        store: IndexStore, vaultRoot: URL, onEvent: @escaping @Sendable (Event) -> Void = { _ in },
        onPaths: @escaping @Sendable ([String]) -> Void = { _ in }
    ) {
        shared = Shared(onPaths)
        self.store = store
        self.vaultRoot = vaultRoot
        self.onEvent = onEvent
    }

    deinit { task.withLock { $0?.cancel() } }

    /// Listens and scans. Does nothing if it already runs or was stopped.
    public func start() {
        task.withLock { task in
            guard task == nil, !shared.inbox.withLock({ $0.isStopped }) else { return }
            task = Task(priority: .utility) { [store, vaultRoot, onEvent, shared] in
                await Self.run(store, vaultRoot, shared, onEvent)
            }
        }
    }

    /// Returns when nothing runs any more. A stopped watcher can't start again.
    public func stop() async {
        shared.inbox.withLock { $0.isStopped = true }
        let task = task.withLock { $0 }
        task?.cancel()
        await task?.value
    }

    /// For tests: what the system would report.
    func receive(paths: [String], mustScan: Bool) {
        shared.add {
            $0.paths.formUnion(paths)
            if mustScan { $0.needsScan = true }
        }
    }

    // MARK: - The one loop that writes

    private static func run(
        _ store: IndexStore, _ vaultRoot: URL, _ shared: Shared, _ onEvent: @Sendable (Event) -> Void
    ) async {
        var stream = EventStream(vaultRoot, shared)
        shared.wake.yield()
        var wait = Duration.milliseconds(250)
        /// Asks again for files that could not be read.
        var retry: Task<Void, Never>?
        defer { retry?.cancel() }
        for await _ in shared.signals {
            // Changes come in bursts. Then, or after a failure, a longer wait.
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { break }
            var work = shared.take()
            if work.needsStream || stream == nil {
                stream = nil
                stream = EventStream(vaultRoot, shared)
                work.needsScan = true
            }
            do {
                let stats: IndexStats
                if work.needsScan {
                    stats = try await store.rebuild()
                    onEvent(.scanned(stats))
                } else if !work.paths.isEmpty {
                    stats = try await store.update(work.paths)
                    onEvent(.updated(stats))
                } else {
                    continue
                }
                wait = .milliseconds(250)
                retry?.cancel()
                if let time = stats.retryIn {
                    retry = Task {
                        guard (try? await Task.sleep(for: time)) != nil else { return }
                        shared.add { $0.paths.formUnion(stats.unread) }
                    }
                }
                if !stats.unsettled.isEmpty {
                    // Someone is still writing. Don't read it without a pause.
                    wait = .seconds(2)
                    shared.add { $0.paths.formUnion(stats.unsettled) }
                }
            } catch {
                guard !Task.isCancelled else { break }
                let error = error as? IndexError ?? .busy
                switch error {
                case .notBuilt, .otherVault:
                    // Damaged or deleted under us. A scan makes it again.
                    shared.add { $0.needsScan = true }
                    continue
                case .newerVersion, .closed:
                    onEvent(.failed(error))
                    return
                default:
                    onEvent(.failed(error))
                    // Nothing is lost: it goes back, with what came since.
                    if error == .vaultUnavailable { work.needsStream = true }
                    let work = work
                    shared.add {
                        $0.paths.formUnion(work.paths)
                        $0.needsScan = $0.needsScan || work.needsScan
                        $0.needsStream = $0.needsStream || work.needsStream
                    }
                    wait = min(max(wait * 2, .seconds(1)), .seconds(30))
                }
            }
        }
        withExtendedLifetime(stream) {}
    }

    // MARK: - The system's events

    private final class EventStream {
        private let stream: FSEventStreamRef

        /// Nil when the vault isn't there.
        init?(_ vaultRoot: URL, _ shared: Shared) {
            guard let root = VaultFolder.realPath(vaultRoot) else { return nil }
            let box = Box(root, shared)
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                retain: { info in info.map { UnsafeRawPointer(Unmanaged<Box>.fromOpaque($0).retain().toOpaque()) } },
                release: { info in if let info { Unmanaged<Box>.fromOpaque(info).release() } },
                copyDescription: nil)
            let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
            let created = withExtendedLifetime(box) {
                FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
                    guard let info else { return }
                    let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                    Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                        .receive(paths, Array(UnsafeBufferPointer(start: flags, count: count)))
                }, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, UInt32(flags))
            }
            guard let created else { return nil }
            stream = created
            FSEventStreamSetDispatchQueue(created, DispatchQueue(label: "context.index.events"))
            guard FSEventStreamStart(created) else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
                return nil
            }
        }

        deinit {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private final class Box: Sendable {
        let root: String
        let shared: Shared

        init(_ root: String, _ shared: Shared) {
            self.root = root
            self.shared = shared
        }

        func receive(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
            let dropped = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
            let moved = kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
            let all = flags.reduce(0, |)
            let inside = paths.compactMap { path -> String? in
                path == root ? "" : path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : nil
            }
            // Unreadable or unexpected paths count as dropped.
            let mustScan = all & UInt32(dropped) != 0 || inside.count != flags.count || inside.contains("")
            let hasMoved = all & UInt32(moved) != 0
            shared.add {
                $0.paths.formUnion(inside.filter { !$0.isEmpty })
                if mustScan { $0.needsScan = true }
                if hasMoved { $0.needsStream = true }
            }
            shared.onPaths(mustScan || hasMoved ? [] : inside)
        }
    }
}
