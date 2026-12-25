import ContextVault
import Foundation

/// Turn records on disk: `.context/turns/<id>.json` in the base vault. The
/// app and `contextctl` both use them, so changes hold a lock on the folder.
struct TurnFiles {
    let folder: URL

    init(vault: BaseVault) {
        folder = vault.state.appendingPathComponent("turns", isDirectory: true)
    }

    /// Ids come from outside and name a file, so nothing that could mean
    /// something in a path gets through.
    static func isValid(id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
        }
    }

    /// Nil when there is no such turn.
    func load(_ id: String) throws(AgentEditError) -> AgentTurn? {
        guard Self.isValid(id: id) else { throw .badTurnID }
        let file = url(id)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let data = try? Data(contentsOf: file),
              let turn = try? JSONDecoder.iso.decode(AgentTurn.self, from: data)
        else { throw .turnUnreadable }
        // The disk may ignore case, so `T-1` can find the file of `t-1`.
        guard turn.id == id else { throw .turnTaken }
        guard turn.isSound else { throw .turnUnreadable }
        return turn
    }

    func save(_ turn: AgentTurn) throws(AgentEditError) {
        var turn = turn
        turn.dropUnusedTexts()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder.iso.encode(turn).write(to: url(turn.id), options: .atomic)
        } catch {
            throw .couldNotSave
        }
    }

    /// Every readable turn, newest first.
    func all() -> [AgentTurn] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { $0.pathExtension == "json" }
            .compactMap { try? load($0.deletingPathExtension().lastPathComponent) }
            .sorted { ($0.started, $0.id) > ($1.started, $1.id) }
    }

    /// Runs `body` while no other thread or process can change a turn. Not
    /// reentrant.
    func locked<T>(_ body: () throws -> T) throws -> T {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw AgentEditError.couldNotSave
        }
        let descriptor = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw AgentEditError.couldNotSave }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw AgentEditError.couldNotSave }
        }
        return try body()
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }
}

extension AgentTurn {
    mutating func remember(_ bytes: [UInt8]) -> String {
        let key = NoteVersion.fullHash(bytes)
        texts[key] = Data(bytes)
        return key
    }

    func text(_ key: String) -> [UInt8] { texts[key].map(Array.init) ?? [] }

    func edit(_ change: AgentChange) -> ByteEdit {
        ByteEdit(range: change.spot.range, replacement: Array(change.replace.utf8), changes: [change.id])
    }

    fileprivate mutating func dropUnusedTexts() {
        let used = Set(changes.filter { $0.state == .waiting }.map(\.spot.text))
            .union(saves.flatMap { $0.inverse.map(\.spot.text) })
        texts = texts.filter { used.contains($0.key) }
    }

    /// The file can be edited by anything that can reach the vault. Every
    /// offset is checked here so the rest can trust them.
    fileprivate var isSound: Bool {
        func fits(_ spot: TextSpot) -> Bool {
            guard let text = texts[spot.text], spot.start >= 0, spot.length >= 0 else { return false }
            return spot.start <= text.count && spot.length <= text.count - spot.start
        }
        func inOrder(_ ranges: [Range<Int>]) -> Bool {
            zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }
        }
        guard texts.allSatisfy({ NoteVersion.fullHash($0.value) == $0.key && String(validating: $0.value, as: UTF8.self) != nil }),
              Set(changes.map(\.id)).count == changes.count
        else { return false }
        let ids = Set(changes.map(\.id))
        for change in changes where change.state == .waiting {
            guard fits(change.spot), change.spot.length > 0, change.spot.length == change.find.utf8.count,
                  text(change.spot.text)[change.spot.range].elementsEqual(change.find.utf8)
            else { return false }
        }
        for group in Dictionary(grouping: waiting, by: { [$0.path, $0.spot.text] }).values {
            guard inOrder(group.map(\.spot.range).sorted { $0.lowerBound < $1.lowerBound }) else { return false }
        }
        return saves.allSatisfy { save in
            save.inverse.allSatisfy { fits($0.spot) && $0.spot.text == save.inverse[0].spot.text }
                && inOrder(save.inverse.map(\.spot.range))
                && !save.inverse.isEmpty
                && ids.isSuperset(of: save.changes)
        }
    }
}
