import ContextVault
import Foundation

/// Handed lines on disk. Each vault has its own, and the app and `contextctl`
/// both use them, so changes hold a lock on the folder. That lock is always
/// taken before the one on the turns.
struct HandedLineFiles {
    let folder: URL
    var patience: Duration

    init(vault: BaseVault, patience: Duration = .seconds(5)) {
        self.patience = patience
        folder = vault.state.appendingPathComponent("handed", isDirectory: true)
    }

    /// Oldest first. A damaged one is left out and left alone.
    func all() -> [HandedLine] { readAll().lines }

    /// A final pause must distinguish an empty list from a read failure.
    func readAll() -> (lines: [HandedLine], unreadable: Bool) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return ([], true)
        }
        var unreadable = false
        let lines = items.filter { $0.pathExtension == "json" }.compactMap { url -> HandedLine? in
            guard let data = try? Data(contentsOf: url) else { unreadable = true; return nil }
            guard let line = try? JSONDecoder.iso.decode(HandedLine.self, from: data),
                  line.isWellFormed, url.lastPathComponent == line.id + ".json" else { return nil }
            return line
        }.sorted { ($0.handed, $0.id) < ($1.handed, $1.id) }
        return (lines, unreadable)
    }

    func save(_ line: HandedLine) throws(HandedLineError) {
        do { try JSONEncoder.iso.encode(line).write(to: url(line.id), options: .atomic) } catch { throw .couldNotSave }
    }

    /// Finished ones nobody will ask about again.
    func tidy(at now: Date) {
        for line in all() {
            guard let closed = line.closed, now.timeIntervalSince(closed) > HandedLine.lifetime else { continue }
            try? FileManager.default.removeItem(at: url(line.id))
        }
    }

    /// Runs `body` while no other thread or process can change one. Not
    /// reentrant.
    func locked<T>(_ body: () throws -> T) throws -> T {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw HandedLineError.couldNotSave }
        let descriptor = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw HandedLineError.couldNotSave }
        defer { close(descriptor) }
        let deadline = ContinuousClock.now + patience
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw HandedLineError.couldNotSave }
            guard ContinuousClock.now < deadline else { throw AgentEditError.busy }
            usleep(5000)
        }
        return try body()
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }
}
