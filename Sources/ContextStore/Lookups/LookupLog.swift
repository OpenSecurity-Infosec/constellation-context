import ContextVault
import Darwin
import Foundation

/// The lookup log: `.context/lookups/lookups.jsonl`, one JSON line per hop.
///
/// Several processes write (`contextctl`, the app) and one reads (the map).
/// Writers take a file lock, append one line, and when the file has grown
/// past its size, or its oldest line past its age, rewrite it smaller in one
/// step. The reader takes no lock: a rewrite replaces the file whole.
///
/// A private note leaves no trace. The writer leaves it out, and the reader
/// asks again for every path, so a note made private later disappears from
/// what is shown, though its old line may still lie in the file until the
/// file is next shortened. Derived state (ADR-0001): safe to delete.
public struct LookupLog: Sendable {
    public struct Limits: Sendable {
        public var maxBytes = 256 * 1_024
        public var maxAge: TimeInterval = 14 * 24 * 3600
        public var maxLines = 2_000
        /// How long a writer waits for the lock before giving the line up.
        public var lockSeconds = 3.0
        public init() {}
    }

    public let vault: BaseVault
    public let limits: Limits

    public init(vault: BaseVault, limits: Limits = Limits()) {
        self.vault = vault
        self.limits = limits
    }

    var folder: URL { vault.state.appendingPathComponent("lookups", isDirectory: true) }
    public var file: URL { folder.appendingPathComponent("lookups.jsonl") }
    private var lockFile: URL { folder.appendingPathComponent("lookups.lock") }

    // MARK: - Writing

    /// Adds one hop. Private paths are dropped first; with nothing left to
    /// name, no line is written and this answers false.
    @discardableResult
    public func append(_ record: LookupRecord, now: Date = Date()) -> Bool {
        guard var paths = LookupPath(vault: vault) else { return false }
        var record = record
        record.to = paths.visible(record.to)
        record.from = paths.visible(record.from)
        guard !record.to.isEmpty, var line = try? JSONEncoder.lookups.encode(record) else { return false }
        line.append(0x0A)
        guard line.count <= 16 * 1_024 else { return false }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return false }
        guard let lock = Lock(url: lockFile, seconds: limits.lockSeconds) else { return false }
        defer { withExtendedLifetime(lock) {} }
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return false }
        let written = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        var info = stat()
        let size = fstat(fd, &info) == 0 ? Int(info.st_size) : 0
        close(fd)
        guard written == line.count else { return false }
        if size > limits.maxBytes || oldestIsTooOld(now: now) { shorten(now: now) }
        return true
    }

    private func oldestIsTooOld(now: Date) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file), let head = try? handle.read(upToCount: 2_048) else { return false }
        try? handle.close()
        guard let first = head.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: true).first,
              let record = try? JSONDecoder.lookups.decode(LookupRecord.self, from: Data(first)) else { return false }
        return now.timeIntervalSince(record.at) > limits.maxAge
    }

    /// Called with the lock held.
    private func shorten(now: Date) {
        guard let data = try? Data(contentsOf: file) else { return }
        var kept: [(line: Data, at: Date)] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let record = try? JSONDecoder.lookups.decode(LookupRecord.self, from: Data(line)),
                  now.timeIntervalSince(record.at) <= limits.maxAge else { continue }
            kept.append((Data(line), record.at))
        }
        if kept.count > limits.maxLines { kept.removeFirst(kept.count - limits.maxLines) }
        // Down to three quarters, so the next line does not shorten it again.
        let target = limits.maxBytes * 3 / 4
        var size = kept.reduce(0) { $0 + $1.line.count + 1 }
        while size > target, kept.count > 1 { size -= kept.removeFirst().line.count + 1 }
        var out = Data()
        for item in kept { out.append(item.line); out.append(0x0A) }
        try? out.write(to: file, options: .atomic)
    }

    // MARK: - Reading

    /// The hops, oldest first, as they may be shown now. Each path is checked
    /// again; a hop with nothing left to show is gone, and so is a path of a
    /// note that is private now, or gone.
    public func records(now: Date = Date()) -> [LookupRecord] {
        guard var paths = LookupPath(vault: vault), let data = readTail() else { return [] }
        var out: [LookupRecord] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard var record = try? JSONDecoder.lookups.decode(LookupRecord.self, from: Data(line)),
                  now.timeIntervalSince(record.at) <= limits.maxAge else { continue }
            record.to = paths.visible(record.to)
            record.from = paths.visible(record.from)
            if !record.to.isEmpty { out.append(record) }
        }
        return Array(out.suffix(limits.maxLines))
    }

    /// The last part, so that a file another process let grow cannot fill memory.
    private func readTail() -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let most = UInt64(limits.maxBytes * 2)
        let start = size > most ? size - most : 0
        guard (try? handle.seek(toOffset: start)) != nil, var data = try? handle.readToEnd() else { return nil }
        // A cut first line is not a record.
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data = data.suffix(from: data.index(after: newline)) }
        return data
    }

    // MARK: - Lock

    /// An exclusive lock on a file, released when this is let go. Polls, so a
    /// process that hangs while holding it cannot hang the others.
    private final class Lock {
        private let fd: Int32

        init?(url: URL, seconds: Double) {
            fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
            guard fd >= 0 else { return nil }
            let deadline = Date().addingTimeInterval(seconds)
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard Date() < deadline else { return nil }
                usleep(10_000)
            }
        }

        deinit {
            guard fd >= 0 else { return }
            flock(fd, LOCK_UN)
            close(fd)
        }
    }
}
