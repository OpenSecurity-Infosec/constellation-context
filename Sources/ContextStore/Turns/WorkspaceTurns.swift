import ContextVault
import Foundation

// MARK: - Commands

extension Workspace {
    /// Call through `apply(.agentTurn(…))`, on the thread that stages typing.
    func applyTurn(_ command: AgentTurnCommand) throws -> AgentTurnReport {
        if case .edit(let request, _) = command { try request.checkShape() }
        let files = TurnFiles(vault: vault)
        return try files.locked {
            switch command {
            case .edit(let request, let saving):
                return try edit(request, saving: saving, files)
            case .keep(let id, let changes):
                return try keep(id, changes, files)
            case .drop(let id, let changes):
                return try drop(id, changes, files)
            case .undo(let id):
                return try undo(id, files)
            case .settle(let conflict, let choice):
                return try settle(conflict, choice, files)
            }
        }
    }

    private func edit(_ request: AgentEditRequest, saving: AgentEditSaving, _ files: TurnFiles) throws -> AgentTurnReport {
        // To the second, which is what the file keeps.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        var turn = try files.load(request.turn)
            ?? AgentTurn(id: request.turn, agent: request.agent, asked: request.asked, started: now)
        guard turn.agent == request.agent else { throw AgentEditError.turnTaken }
        turn.asked = turn.asked ?? request.asked

        guard let note = turnNote(request.path), !noteIsPrivate(note.text) else { throw AgentEditError.noSuchNote }
        let ranges = try request.place(in: note.bytes)
        let key = turn.remember(note.bytes)

        // Move what already waits here onto the same text, so the new
        // changes can be checked against it and kept together with it.
        for placed in turn.placeWaiting(at: note.path, in: note.bytes) {
            if let i = ranges.firstIndex(where: { $0.overlaps(placed.range) }) {
                throw AgentEditError.alreadyWaiting(change: i, waiting: placed.changes[0])
            }
            if !placed.conflicts { turn.move(placed, to: key) }
        }
        let first = (turn.changes.map(\.id).max() ?? -1) + 1
        for (i, change) in request.changes.enumerated() {
            turn.changes.append(AgentChange(
                id: first + i, path: note.path, find: change.find, replace: change.replace, why: change.why,
                state: .waiting, spot: TextSpot(text: key, start: ranges[i].lowerBound, length: ranges[i].count)
            ))
        }
        let added = Array(first..<(first + ranges.count))
        let outcome: TurnOutcome
        switch saving {
        case .hold:
            try files.save(turn)
            outcome = .waiting(version: note.version)
        case .rightAway:
            outcome = keep(Set(added), at: note.path, of: &turn, files)
            // It was to be saved or refused, never left waiting.
            guard case .saved = outcome else {
                turn.changes.removeAll { added.contains($0.id) }
                try files.save(turn)
                throw AgentEditError.couldNotSave
            }
        }
        return AgentTurnReport(turn: turn.id, added: added, notes: [.init(path: note.path, outcome: outcome)])
    }

    private func keep(_ id: String, _ changes: Set<Int>?, _ files: TurnFiles) throws -> AgentTurnReport {
        var turn = try existing(id, files)
        let chosen = try turn.waiting(changes)
        var report = AgentTurnReport(turn: id)
        for path in turn.paths(of: chosen) {
            let here = Set(turn.changes.filter { $0.path == path && chosen.contains($0.id) }.map(\.id))
            report.notes.append(.init(path: path, outcome: keep(here, at: path, of: &turn, files)))
        }
        return report
    }

    private func drop(_ id: String, _ changes: Set<Int>?, _ files: TurnFiles) throws -> AgentTurnReport {
        var turn = try existing(id, files)
        let chosen = try turn.waiting(changes)
        turn.set(.dropped, chosen)
        try files.save(turn)
        return AgentTurnReport(turn: id, notes: turn.paths(of: chosen).map { .init(path: $0, outcome: .unchanged) })
    }

    private func undo(_ id: String, _ files: TurnFiles) throws -> AgentTurnReport {
        var turn = try existing(id, files)
        turn.set(.dropped, Set(turn.waiting.map(\.id)))
        try files.save(turn)
        var report = AgentTurnReport(turn: id)
        for path in turn.paths {
            report.notes.append(.init(path: path, outcome: undo(at: path, of: &turn, files)))
        }
        return report
    }

    private func settle(_ conflict: TurnConflict, _ choice: TurnChoice, _ files: TurnFiles) throws -> AgentTurnReport {
        var turn = try existing(conflict.turn, files)
        let outcome: TurnOutcome
        switch (conflict.action, choice) {
        case (.keep(let ids), .current):
            turn.set(.dropped, try turn.waiting(ids))
            try files.save(turn)
            outcome = .unchanged
        case (.undo, .current):
            outcome = .unchanged
        case (.keep(let ids), .other):
            outcome = keep(try turn.waiting(ids), at: conflict.path, of: &turn, files, force: conflict)
        case (.undo, .other):
            outcome = undo(at: conflict.path, of: &turn, files, force: conflict)
        }
        return AgentTurnReport(turn: turn.id, notes: [.init(path: conflict.path, outcome: outcome)])
    }

    private func existing(_ id: String, _ files: TurnFiles) throws -> AgentTurn {
        guard let turn = try files.load(id) else { throw AgentEditError.noSuchTurn }
        return turn
    }

    // MARK: One note

    /// `force` is the conflict the person has seen and answered. It counts
    /// only while the two versions are still the ones they were shown.
    private func keep(
        _ ids: Set<Int>, at path: String, of turn: inout AgentTurn, _ files: TurnFiles, force: TurnConflict? = nil
    ) -> TurnOutcome {
        guard let note = turnNote(path) else { return .missing }
        let all = turn.placeWaiting(at: path, in: note.bytes)
        let plan = turn.placeWaiting(at: path, in: note.bytes, only: ids)
        let (after, inverse) = TextMerge.apply(plan, to: note.bytes)
        let done = Set(plan.flatMap(\.changes))
        if plan.contains(where: \.conflicts) || done != ids {
            let conflict = self.conflict(turn.id, .keep(ids), note, other: after)
            guard conflict == force else { return .conflict(conflict) }
        }

        let before = turn
        let key = turn.remember(after)
        turn.saves.append(TurnSave(
            path: path, changes: done.sorted(),
            inverse: inverse.map {
                .init(
                    spot: TextSpot(text: key, start: $0.range.lowerBound, length: $0.range.count),
                    original: Data($0.replacement), changes: $0.changes
                )
            }
        ))
        turn.set(.kept, done)
        // What still waits here now waits in the new text.
        for var rest in all where !rest.conflicts && done.isDisjoint(with: rest.changes) {
            guard !plan.contains(where: { $0.range.overlaps(rest.range) }) else { continue }
            let shift = plan.filter { $0.range.upperBound <= rest.range.lowerBound }
                .reduce(0) { $0 + $1.replacement.count - $1.range.count }
            rest.range = (rest.range.lowerBound + shift)..<(rest.range.upperBound + shift)
            turn.move(rest, to: key)
        }
        // The record goes first: a crash in between can then leave a change
        // that was not made, but never one that can't be taken back.
        guard (try? files.save(turn)) != nil else {
            turn = before
            return .notSaved
        }
        if after == note.bytes { return .unchanged }
        guard write(after, to: note) else {
            turn = before
            try? files.save(turn)
            return .notSaved
        }
        return .saved(version: NoteVersion.of(after))
    }

    private func undo(
        at path: String, of turn: inout AgentTurn, _ files: TurnFiles, force: TurnConflict? = nil
    ) -> TurnOutcome {
        let saves = turn.saves.filter { $0.path == path }
        guard !saves.isEmpty else { return .unchanged }
        guard let note = turnNote(path) else { return .missing }
        var bytes = note.bytes
        var clashes = false
        for save in saves.reversed() {
            let edits = save.inverse.map {
                ByteEdit(range: $0.spot.range, replacement: Array($0.original), changes: $0.changes)
            }
            let plan = TextMerge.rebase(edits, from: turn.text(save.inverse[0].spot.text), to: bytes)
            clashes = clashes || plan.contains(where: \.conflicts)
            bytes = TextMerge.apply(plan, to: bytes).text
        }
        if clashes, bytes != note.bytes {
            let conflict = self.conflict(turn.id, .undo, note, other: bytes)
            guard conflict == force else { return .conflict(conflict) }
        }
        let same = bytes == note.bytes
        // The note goes first, for the same reason as in `keep`. If the
        // record can't follow, undoing again finds nothing left to do.
        if !same, !write(bytes, to: note) { return .notSaved }
        turn.saves.removeAll { $0.path == path }
        turn.set(.undone, Set(saves.flatMap(\.changes)))
        try? files.save(turn)
        return same ? .unchanged : .saved(version: NoteVersion.of(bytes))
    }

    private func conflict(_ turn: String, _ action: TurnConflict.Action, _ note: TurnNote, other: [UInt8]) -> TurnConflict {
        TurnConflict(
            turn: turn, path: note.path, action: action, version: note.version,
            current: note.text, other: String(decoding: other, as: UTF8.self)
        )
    }
}

// MARK: - For the editor

extension Workspace {
    public func agentTurn(_ id: String) throws -> AgentTurn? {
        try TurnFiles(vault: vault).load(id)
    }

    /// Every turn on record, newest first. For the person's own screens: it
    /// shows all AIs' work, so never answer an AI with it.
    public func agentTurns() -> [AgentTurn] {
        TurnFiles(vault: vault).all()
    }

    /// The vault path of an open note, as turns name it. Nil until the note
    /// has a file.
    public func turnPath(of url: URL?) -> String? {
        guard let path = url.flatMap(vault.relativePath(of:)) else { return nil }
        return resolve(path)?.path
    }

    /// Waiting changes for one note, placed in `text`, which is what the
    /// editor shows and may be ahead of the file. Reads no disk, so it can
    /// follow typing. In the order they appear.
    public static func agentMarks(for path: String, in text: String, turns: [AgentTurn]) -> [AgentMark] {
        var text = text
        text.makeContiguousUTF8()
        let bytes = Array(text.utf8)
        return turns.flatMap { turn in
            turn.placeWaiting(at: path, in: bytes, joined: false).map { placed in
                AgentMark(
                    turn: turn.id, agent: turn.agent, change: placed.changes[0],
                    why: turn.changes.first { $0.id == placed.changes[0] }?.why ?? "",
                    range: utf16Range(placed.range, in: text),
                    replacement: String(decoding: placed.replacement, as: UTF8.self),
                    isConflicted: placed.conflicts
                )
            }
        }.sorted { $0.range.location < $1.range.location }
    }
}

// MARK: - Turn bookkeeping

extension AgentTurn {
    /// Where the waiting changes to a note belong in its current text. Any
    /// that can't go in beside the others are left out. `joined: false` gives
    /// every change by itself, even when two met the same edit.
    func placeWaiting(at path: String, in bytes: [UInt8], only ids: Set<Int>? = nil, joined: Bool = true) -> [ByteEdit] {
        let here = waiting.filter { $0.path == path && ids?.contains($0.id) != false }
        var out: [ByteEdit] = []
        for (key, group) in Dictionary(grouping: here, by: \.spot.text).sorted(by: { $0.key < $1.key }) {
            let edits = group.map(edit).sorted { $0.range.lowerBound < $1.range.lowerBound }
            let base = text(key)
            for edit in TextMerge.rebase(edits, from: base, to: bytes, joined: joined) where !joined || !out.contains(where: { meets($0.range, edit.range) }) { out.append(edit) }
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func meets(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
        a.lowerBound == b.lowerBound || a.overlaps(b)
            || a.isEmpty && b.contains(a.lowerBound) || b.isEmpty && a.contains(b.lowerBound)
    }

    /// The given changes, or all; each must be waiting.
    fileprivate func waiting(_ ids: Set<Int>?) throws(AgentEditError) -> Set<Int> {
        let open = Set(waiting.map(\.id))
        guard let ids else { return open }
        if let stranger = ids.subtracting(open).min() { throw .noSuchChange(stranger) }
        return ids
    }

    fileprivate func paths(of ids: Set<Int>) -> [String] {
        paths.filter { path in changes.contains { $0.path == path && ids.contains($0.id) } }
    }

    fileprivate mutating func set(_ state: AgentChange.State, _ ids: Set<Int>) {
        for i in changes.indices where ids.contains(changes[i].id) { changes[i].state = state }
    }

    fileprivate mutating func move(_ placed: ByteEdit, to key: String) {
        for i in changes.indices where placed.changes.contains(changes[i].id) {
            changes[i].spot = TextSpot(text: key, start: placed.range.lowerBound, length: placed.range.count)
        }
    }
}
