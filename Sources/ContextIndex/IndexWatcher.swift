import CoreServices
import Foundation

/// FSEvents watcher over a vault. Changed files are reindexed
/// through the store after a short debounce; when FSEvents reports
/// dropped events (`MustScanSubDirs`) it falls back to a full
/// rescan. Latency is 0.2s and debounce 0.25s, so a changed file is
/// normally searchable well within 2 seconds.
///
/// `@unchecked Sendable` with reason: every piece of mutable state
/// (`stream`, `pendingTask`, `stopped`) is touched only under
/// `lock`. The C callback touches no state itself; it forwards to
/// `handle(paths:mustScan:)`, which takes the lock. The stream
/// retains the watcher through the context's retain callback for
/// exactly as long as the stream exists.
public final class IndexWatcher: @unchecked Sendable {
    private let store: ContextIndexStore
    private let vaultRoot: URL
    private let debounce: TimeInterval
    private let lock = NSLock()
    /// Retained for the stream's lifetime; a temporary queue passed
    /// to FSEventStreamSetDispatchQueue would not stay alive.
    private let queue = DispatchQueue(label: "ContextIndexWatcher")
    private var stream: FSEventStreamRef?
    private var pendingTask: Task<Void, Never>?
    private var stopped = false

    public init(store: ContextIndexStore, vaultRoot: URL, debounce: TimeInterval = 0.25) {
        self.store = store
        self.vaultRoot = vaultRoot
        self.debounce = debounce
    }

    deinit { stopStream() }

    public func start() {
        lock.lock()
        guard stream == nil, !stopped else { lock.unlock(); return }
        lock.unlock()

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                let watcher = Unmanaged<IndexWatcher>.fromOpaque(info).takeUnretainedValue()
                return UnsafeRawPointer(Unmanaged.passRetained(watcher).toOpaque())
            },
            release: { info in
                guard let info else { return }
                Unmanaged<IndexWatcher>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info else { return }
            let watcher = Unmanaged<IndexWatcher>.fromOpaque(info).takeUnretainedValue()
            var mustScan = false
            for i in 0..<Int(numEvents) where eventFlags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                mustScan = true
            }
            var paths: [String] = []
            let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            for i in 0..<Int(numEvents) {
                if let p = CFArrayGetValueAtIndex(cfArray, i) {
                    let s = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue()
                    paths.append(s as String)
                }
            }
            watcher.handle(paths: paths, mustScan: mustScan)
        }
        let rootPath = vaultRoot.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, [rootPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
            // UseCFTypes makes eventPaths a CFArray of CFString; without
            // it the callback receives char* paths and must not be
            // interpreted as a CFArray.
            UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }
        // A dispatch queue (not the main run loop) so events arrive
        // even when no run loop is spinning, e.g. in hosted tests.
        FSEventStreamSetDispatchQueue(newStream, queue)
        FSEventStreamStart(newStream)
        lock.lock()
        if stopped {
            lock.unlock()
            FSEventStreamStop(newStream)
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
            return
        }
        stream = newStream
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        stopped = true
        let task = pendingTask
        pendingTask = nil
        lock.unlock()
        task?.cancel()
        stopStream()
    }

    private func stopStream() {
        lock.lock()
        let s = stream
        stream = nil
        lock.unlock()
        guard let s else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }

    func handle(paths: [String], mustScan: Bool) {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        pendingTask?.cancel()
        let store = self.store
        let root = self.vaultRoot
        let debounce = self.debounce
        pendingTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if mustScan {
                _ = try? await store.rebuild(vaultRoot: root)
                return
            }
            for path in paths {
                let url = URL(fileURLWithPath: path)
                // FSEvents also reports directories; indexFile
                // no-ops (other than stale-row cleanup) for them,
                // and a deleted file's row is removed there too.
                _ = try? await store.indexFile(url: url, vaultRoot: root)
            }
        }
        lock.unlock()
    }
}
