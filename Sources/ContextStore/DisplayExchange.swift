import ContextDomain
import ContextVault
import CryptoKit
import Darwin
import Foundation

/// Short-lived IPC in the user's temporary directory, outside the synced
/// vault. Only the same local account and vault share a mailbox. Its contents
/// are untrusted, including those placed there by another local process.
public struct DisplayExchange: Sendable {
    private let folder: URL
    private static let limit = 6 * 1_048_576
    public enum Failure: Error { case unavailable }

    public init(_ vault: BaseVault) {
        let key = SHA256.hash(data: Data(vault.root.resolvingSymlinksInPath().path.utf8)).map { String(format: "%02x", $0) }.joined()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("context-display-" + key, isDirectory: true)
    }

    private func file(_ id: UUID, reply: Bool) -> URL {
        folder.appendingPathComponent(id.uuidString + (reply ? ".answer" : ".request"))
    }

    private func validFolder() -> Bool {
        var info = stat()
        return lstat(folder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    /// The OS releases this lock even when a caller kills its helper.
    public func waitForAnswer(_ id: UUID) throws -> FileHandle {
        guard mkdir(folder.path, 0o700) == 0 || errno == EEXIST, validFolder() else { throw Failure.unavailable }
        let path = folder.appendingPathComponent(id.uuidString + ".wait").path
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    public func isWaiting(_ id: UUID) -> Bool {
        guard validFolder() else { return false }
        let path = folder.appendingPathComponent(id.uuidString + ".wait").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_SHLOCK | O_NONBLOCK)
        if fd < 0 { return errno == EWOULDBLOCK }
        close(fd)
        return false
    }

    /// One local writer. Speech events travel through the kernel buffer only.
    public func pointingChannel(_ id: UUID) throws -> FileHandle {
        let path = folder.appendingPathComponent(id.uuidString + ".fifo").path
        guard validFolder(), mkfifo(path, 0o600) == 0 else { throw Failure.unavailable }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            if fd >= 0 { close(fd) }
            unlink(path)
            throw Failure.unavailable
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    public func retireChannel(_ id: UUID) {
        guard validFolder() else { return }
        unlink(folder.appendingPathComponent(id.uuidString + ".fifo").path)
    }

    public func send(_ message: DisplayEnvelope, reply: Bool = false) throws {
        let data = try JSONEncoder().encode(message)
        guard data.count <= Self.limit, mkdir(folder.path, 0o700) == 0 || errno == EEXIST, validFolder() else { throw Failure.unavailable }
        let temporary = folder.appendingPathComponent(UUID().uuidString + ".tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd); unlink(temporary.path) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
        guard link(temporary.path, file(message.id, reply: reply).path) == 0 else { throw Failure.unavailable }
        if !reply { prune() }
    }

    /// At most one consumer. Even a second delivery of the same URL has no effect.
    public func take(_ id: UUID, reply: Bool = false, now: Date = Date()) -> DisplayEnvelope? {
        guard validFolder() else { return nil }
        let url = file(id, reply: reply)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_size <= Self.limit, unlink(url.path) == 0,
              let bytes = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: Self.limit),
              let item = try? JSONDecoder().decode(DisplayEnvelope.self, from: bytes), item.id == id,
              AgentName.clean(item.agent) == item.agent, (-5...120).contains(now.timeIntervalSince(item.created)) else { return nil }
        return item
    }

    public func discard(_ id: UUID) {
        guard validFolder() else { return }
        unlink(folder.appendingPathComponent(id.uuidString + ".wait").path)
        for reply in [false, true] { unlink(file(id, reply: reply).path) }
    }

    private func prune() {
        let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        for url in files ?? [] where ["request", "answer", "tmp", "wait", "fifo"].contains(url.pathExtension) {
            if UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
               let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               changed.timeIntervalSinceNow < -120 { unlink(url.path) }
        }
    }
}
