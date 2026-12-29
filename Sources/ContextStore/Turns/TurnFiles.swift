import ContextVault
import Foundation

/// Turn records on disk: `.context/turns/<id>.json` in the base vault. The
/// app and `contextctl` both use them, so changes hold a lock on the folder.
struct TurnFiles {
    let folder: URL
    /// How long to wait for the lock.
    var patience: Duration

    init(vault: BaseVault, patience: Duration = .seconds(5)) {
        self.patience = patience
        folder = vault.state.appendingPathComponent("turns", isDirectory: true)
    }

    /// Ids come from outside and name a file, so nothing that could mean
    /// something in a path gets through.
    static func isValid(id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
        }
    }

    /// Nil when there is no such turn. What it returns is proven: undoing it
    /// writes only texts the notes really had.
    func load(_ id: String) throws(AgentEditError) -> AgentTurn? {
        guard Self.isValid(id: id) else { throw .badTurnID }
        guard FileManager.default.fileExists(atPath: url(id).path) else { return nil }
        guard let turn = read(id) else { throw .turnUnreadable }
        // The disk may ignore case, so `T-1` can find the file of `t-1`.
        guard turn.id == id else { throw .turnTaken }
        guard turn.isProven else { throw .turnUnreadable }
        return turn
    }

    /// Safe to show, but not proven. Nil when damaged.
    private func read(_ id: String) -> AgentTurn? {
        guard let data = try? Data(contentsOf: url(id)),
              let turn = try? JSONDecoder.iso.decode(AgentTurn.self, from: data), turn.isWellFormed
        else { return nil }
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

    /// Every turn. Hashes nothing; that waits until a turn is acted on.
    func all() -> AgentTurnList {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var list = AgentTurnList()
        for id in items.filter({ $0.pathExtension == "json" }).map({ $0.deletingPathExtension().lastPathComponent }) {
            if Self.isValid(id: id), let turn = read(id), turn.id == id {
                list.turns.append(turn)
            } else {
                list.damaged.append(id)
            }
        }
        list.turns.sort { ($0.started, $0.id) > ($1.started, $1.id) }
        list.damaged.sort()
        return list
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
        let deadline = ContinuousClock.now + patience
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw AgentEditError.couldNotSave }
            guard ContinuousClock.now < deadline else { throw AgentEditError.busy }
            usleep(5000)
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
        // Of every save, not only the last: when that one is taken back, the one
        // before it can be next.
        let saved = Set(saves.flatMap(\.changes))
        var used = Set<String>()
        for change in changes where change.state == .waiting || saved.contains(change.id) { used.insert(change.spot.text) }
        for save in saves { used.formUnion(save.inverse.map(\.spot.text)) }
        for entry in undone ?? [] {
            // What `redo` needs: the note as it was, the saves, and where each change sat.
            used.insert(entry.from)
            for save in entry.saves { used.formUnion(save.inverse.map(\.spot.text)) }
            for change in changes where entry.changes.contains(change.id) { used.insert(change.spot.text) }
        }
        texts = texts.filter { used.contains($0.key) }
        for i in changes.indices where changes[i].lines != nil {
            changes[i].lines?.removeAll { !used.contains($0.text) }
            if changes[i].lines?.isEmpty == true { changes[i].lines = nil }
        }
    }

    /// The last save to each note: the one a crash can have cut short.
    var lastSaves: [TurnSave] {
        paths.compactMap { path in saves.last { $0.path == path } }.filter { $0.before != $0.after }
    }

    /// Takes a save that is not in the note off the record. Its changes wait
    /// again where they did, or count as undone where that isn't known: older
    /// records left the text out.
    mutating func forget(_ save: TurnSave) {
        saves.removeAll { $0 == save }
        for i in changes.indices where save.changes.contains(changes[i].id) {
            let change = changes[i]
            let isTaken = waiting.contains { (other: AgentChange) -> Bool in
                guard other.path == change.path, other.spot.text == change.spot.text else { return false }
                return other.spot.range.overlaps(change.spot.range)
            }
            changes[i].state = hasPlace(change) && !isTaken ? .waiting : .undone
        }
    }

    func fits(_ spot: TextSpot) -> Bool {
        guard let text = texts[spot.text], spot.start >= 0, spot.length >= 0 else { return false }
        return spot.start <= text.count && spot.length <= text.count - spot.start
    }

    /// The words it is about are where it says.
    func hasPlace(_ change: AgentChange) -> Bool {
        let words = Array(change.find.utf8)
        guard !words.isEmpty, change.spot.length == words.count, fits(change.spot) else { return false }
        return Array(text(change.spot.text)[change.spot.range]) == words
    }

    /// Hashes prove each text, and that taking back each save gives exactly
    /// the bytes that were there before it.
    fileprivate var isProven: Bool {
        texts.allSatisfy { NoteVersion.fullHash($0.value) == $0.key } && (saves + (undone ?? []).flatMap(\.saves)).allSatisfy { save in
            guard let after = save.after else { return false }
            let edits = save.inverse.map { ByteEdit(range: $0.spot.range, replacement: Array($0.original), changes: []) }
            let before = TextMerge.apply(edits, to: text(after)).text
            return before.count == save.beforeSize && NoteVersion.fullHash(before) == save.before
                && String(validating: before, as: UTF8.self) != nil
        }
    }

    /// The file can be edited by anything that can reach the vault. Every
    /// offset is checked here so the rest can trust them; those of kept changes
    /// only when they are to wait again (`forget`).
    fileprivate var isWellFormed: Bool {
        func inOrder(_ ranges: [Range<Int>]) -> Bool {
            zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }
        }
        guard texts.values.allSatisfy({ String(validating: $0, as: UTF8.self) != nil }),
              Set(changes.map(\.id)).count == changes.count
        else { return false }
        let ids = Set(changes.map(\.id))
        guard waiting.allSatisfy(hasPlace) else { return false }
        for group in Dictionary(grouping: waiting, by: { [$0.path, $0.spot.text] }).values {
            guard inOrder(group.map(\.spot.range).sorted { $0.lowerBound < $1.lowerBound }) else { return false }
        }
        guard (undone ?? []).allSatisfy({ texts[$0.from] != nil && ids.isSuperset(of: $0.changes) }) else { return false }
        return (saves + (undone ?? []).flatMap(\.saves)).allSatisfy { save in
            save.inverse.allSatisfy { fits($0.spot) && $0.spot.text == save.after }
                && inOrder(save.inverse.map(\.spot.range))
                && !save.inverse.isEmpty
                && ids.isSuperset(of: save.changes)
        }
    }
}
