import ContextDomain
import ContextVault
import Foundation

// MARK: - Commands

extension Workspace {
    /// Call through `apply(.agent(…))`, on the thread that stages typing.
    func applyAgent(_ command: AgentCommand, patience: Duration) throws -> AgentReply {
        let files = TurnFiles(vault: vault, patience: patience)
        switch command {
        case .edit(let request, let saving):
            try request.checkShape()
            return try files.locked { try edit(request, saving: saving, files) }
        case .undo(let id, let agent):
            return try files.locked {
                var turn = try own(id, of: agent, files)
                if turn.quietAt != nil {
                    turn.progress?.ending = .finished
                    try files.save(turn)
                }
                let report = undo(turn, by: .agent, files)
                return AgentReply(turn: id, notes: report.notes.map { .init(path: $0.path, outcome: .init($0.outcome)) })
            }
        case .withdraw(let id, let agent):
            return try files.locked {
                var turn = try own(id, of: agent, files)
                let waiting = Set(turn.waiting.map(\.id)), dropped = turn.paths(of: waiting)
                let saved = Set(turn.changes.filter { $0.state == .kept }.map(\.path))
                if !waiting.isEmpty || turn.quietAt != nil {
                    turn.set(.dropped, waiting)
                    if turn.quietAt != nil { turn.progress?.ending = .finished }
                    try files.save(turn)
                }
                return AgentReply(turn: id, notes: turn.paths.compactMap { path in
                    if saved.contains(path) { return .init(path: path, outcome: .staysSaved) }
                    return dropped.contains(path) ? .init(path: path, outcome: .unchanged) : nil
                })
            }
        }
    }

    private func own(_ id: String, of agent: String, _ files: TurnFiles) throws -> AgentTurn {
        guard TurnFiles.isValid(id: id) else { throw AgentEditError.badTurnID }
        // Why it can't be had is none of the AI's business.
        guard let turn = try? existing(id, files), turn.agent == agent else { throw AgentEditError.noSuchTurn }
        return turn
    }

    /// Call through `apply(.turn(…))`, on the thread that stages typing.
    func applyTurn(_ command: TurnCommand, seen: [Int: AgentChange.State]?, patience: Duration) throws -> TurnReport {
        let files = TurnFiles(vault: vault, patience: patience)
        return try files.locked {
            if let seen { try check(command, against: seen, files) }
            switch command {
            case .keep(let id, let changes):
                return try keep(id, changes, files)
            case .unkeep(let id, let changes):
                return try unkeep(id, changes, files)
            case .drop(let id, let changes):
                return try drop(id, changes, files)
            case .undo(let id, let paths):
                let turn = try existing(id, files)
                if let paths {
                    guard !paths.isEmpty else { throw AgentEditError.nothingChosen }
                    guard paths.isSubset(of: Set(turn.paths)) else { throw AgentEditError.noSuchPath }
                }
                return undo(turn, by: .person, files, only: paths)
            case .redo(let id, let paths):
                let turn = try existing(id, files)
                if let paths {
                    guard !paths.isEmpty else { throw AgentEditError.nothingChosen }
                    guard paths.isSubset(of: Set(turn.paths)) else { throw AgentEditError.noSuchPath }
                }
                return redo(turn, files, only: paths)
            case .settle(let conflict, let choice):
                return try settle(conflict, choice, files)
            case .stop(let id):
                var turn = try existing(id, files)
                if !turn.isStopped {
                    turn.progress = TurnProgress(lastEdit: turn.progress?.lastEdit ?? turn.started, ending: .stopped)
                    try files.save(turn)
                }
                return TurnReport(turn: id)
            }
        }
    }

    /// Every change the turn has in the notes this command touches must be one
    /// the person saw, in the state they saw it in.
    private func check(_ command: TurnCommand, against seen: [Int: AgentChange.State], _ files: TurnFiles) throws {
        let turn: AgentTurn, paths: Set<String>
        func touched(by ids: Set<Int>?) -> Set<String> {
            Set(turn.changes.filter { ids?.contains($0.id) ?? true }.map(\.path))
        }
        switch command {
        case .keep(let id, let changes), .drop(let id, let changes):
            turn = try existing(id, files)
            paths = touched(by: changes)
        case .unkeep(let id, let changes):
            turn = try existing(id, files)
            paths = touched(by: changes)
        case .undo(let id, let some), .redo(let id, let some):
            turn = try existing(id, files)
            paths = some ?? touched(by: nil)
        case .settle(let conflict, _):
            turn = try existing(conflict.turn, files)
            paths = [conflict.path]
        // Whatever came in since, it is to stop.
        case .stop: return
        }
        guard turn.changes.allSatisfy({ !paths.contains($0.path) || seen[$0.id] == $0.state }) else {
            throw AgentEditError.somethingNew
        }
    }

    private enum Asker { case person, agent }

    /// The note as this asker may know it: for an AI a hidden one is missing.
    private func turnNote(_ path: String, for asker: Asker) -> TurnNote? {
        guard let note = turnNote(path) else { return nil }
        // A companion says which parts of its file no AI may see.
        if asker == .agent {
            // The way that was asked for counts too, and `note.url` is the real place.
            guard let hidden = try? vault.hiddenFromAIs(), !hidden.hides(at: vault.url(forRelativePath: path)),
                  !hidden.hides(note.url, Data(note.bytes)), !Companion.isCompanion(note.text) else { return nil }
        }
        return note
    }

    private func edit(_ request: AgentEditRequest, saving: AgentEditSaving, _ files: TurnFiles) throws -> AgentReply {
        // To the second, which is what the file keeps.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        var turn: AgentTurn
        do {
            turn = try existing(request.turn, files)
        } catch AgentEditError.noSuchTurn {
            turn = AgentTurn(id: request.turn, agent: request.agent, asked: request.asked, started: now)
        } catch {
            // Damaged. To an AI that is the same as someone else's.
            throw AgentEditError.turnTaken
        }
        guard turn.agent == request.agent else { throw AgentEditError.turnTaken }
        guard !turn.isStopped else { throw AgentEditError.stopped }
        turn.asked = turn.asked ?? request.asked
        if turn.did == nil, let did = request.did.map({ CleanText.line($0, limit: 120) }), !did.isEmpty { turn.did = did }

        guard let note = turnNote(request.path, for: .agent) else { throw AgentEditError.noSuchNote }
        let ranges = try request.place(in: note.bytes)
        let edits = zip(ranges, request.changes).map { ByteEdit(range: $0, replacement: Array($1.replace.utf8), changes: []) }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard BlackOut.staysHidden(from: note.bytes, by: edits, to: TextMerge.apply(edits, to: note.bytes).text) else {
            throw AgentEditError.wouldShowSecret
        }
        let key = turn.remember(note.bytes)

        // Move what already waits here onto the same text, so the new
        // changes can be checked against it and kept together with it. Every
        // one of them counts, also one that another lies on: it may already be
        // on this text, and a record with two on the same words is none.
        let waiting = turn.placeWaiting(at: note.path, in: note.bytes, joined: false)
        for (n, placed) in waiting.enumerated() {
            if let i = ranges.firstIndex(where: { $0.overlaps(placed.range) }) {
                throw AgentEditError.alreadyWaiting(change: i, waiting: placed.changes[0])
            }
            let isAlone = !waiting.enumerated().contains { $0.offset != n && $0.element.range.overlaps(placed.range) }
            if !placed.conflicts, isAlone { turn.move(placed, to: key, in: note.bytes) }
        }
        let first = (turn.changes.map(\.id).max() ?? -1) + 1
        for (i, change) in request.changes.enumerated() {
            turn.changes.append(AgentChange(
                id: first + i, path: note.path, find: change.find, replace: change.replace, why: change.why, from: change.from,
                state: .waiting, spot: TextSpot(text: key, start: ranges[i].lowerBound, length: ranges[i].count)
            ))
        }
        let added = Array(first..<(first + ranges.count)), progress = turn.progress
        turn.progress = TurnProgress(lastEdit: now, ending: request.more == true ? nil : .finished)
        let outcome: AgentReply.Outcome
        switch saving {
        case .hold:
            try files.save(turn)
            outcome = .waiting(version: note.version)
        case .rightAway:
            let result = keep(Set(added), at: note.path, of: &turn, files)
            outcome = .init(result)
            if result == .readOnly { throw AgentEditError.readOnly }
            // It was to be saved or refused, never left waiting.
            guard case .saved = result else {
                turn.changes.removeAll { added.contains($0.id) }
                turn.progress = progress
                try files.save(turn)
                throw AgentEditError.couldNotSave
            }
        }
        return AgentReply(turn: turn.id, added: added, notes: [.init(path: note.path, outcome: outcome)])
    }

    private func keep(_ id: String, _ changes: Set<Int>?, _ files: TurnFiles) throws -> TurnReport {
        var turn = try existing(id, files)
        let chosen = try turn.waiting(changes)
        var report = TurnReport(turn: id)
        for path in turn.paths(of: chosen) {
            let outcome = keep(chosen.intersection(turn.waiting(at: path)), at: path, of: &turn, files)
            report.notes.append(.init(path: path, outcome: outcome, stillWaiting: turn.waiting(at: path)))
        }
        return report
    }

    private func unkeep(_ id: String, _ changes: Set<Int>, _ files: TurnFiles) throws -> TurnReport {
        var turn = try existing(id, files)
        guard !changes.isEmpty else { throw AgentEditError.nothingChosen }
        var plans: [(note: TurnNote, save: TurnSave, bytes: [UInt8], places: [ByteEdit])] = [], report = TurnReport(turn: id)
        for path in turn.paths(of: changes) {
            let ids = Set(turn.changes.filter { $0.path == path && changes.contains($0.id) }.map(\.id))
            // The note has its old text already, as after ⌘Z on its own page, and
            // `recovered` saw that. Only the record has to say so.
            if ids.isSubset(of: turn.waiting(at: path)) {
                report.notes.append(.init(path: path, outcome: .unchanged, stillWaiting: turn.waiting(at: path)))
                continue
            }
            guard let note = turnNote(path), !note.isReadOnly, let save = turn.saves.last(where: { $0.path == path && Set($0.changes) == ids }), let key = save.after else {
                throw AgentEditError.somethingNew
            }
            let edits = save.inverse.map { ByteEdit(range: $0.spot.range, replacement: Array($0.original), changes: $0.changes) }
            let plan = TextMerge.rebase(edits, from: turn.text(key), to: note.bytes)
            let (bytes, places) = TextMerge.apply(plan, to: note.bytes)
            // Each has to find its old words again, to wait on them. A line that
            // went on before the keep has more behind them: that change waits on
            // the text it was made for, as it did before.
            var before = turn
            before.set(.waiting, ids)
            let again = Set(before.placeWaiting(at: path, in: bytes, only: ids).filter { !$0.conflicts }.flatMap(\.changes))
            guard !plan.contains(where: \.conflicts), Set(places.flatMap(\.changes)) == ids, places.allSatisfy({ place in
                place.changes.count == 1 && turn.changes.contains {
                    $0.id == place.changes[0] && (bytes[place.range].elementsEqual($0.find.utf8) || again.contains($0.id) && $0.addsBelow && bytes[place.range].starts(with: $0.find.utf8))
                }
            }) else { throw AgentEditError.somethingNew }
            plans.append((note, save, bytes, places))
        }
        if !report.notes.isEmpty { try files.save(turn) }
        for plan in plans {
            // The note first, as `undo` does. Without the record the changes
            // still count as kept, and can be undone.
            let before = turn, path = plan.save.path
            guard plan.bytes == plan.note.bytes || write(plan.bytes, to: plan.note) else {
                report.notes.append(.init(path: path, outcome: .notSaved, stillWaiting: turn.waiting(at: path)))
                continue
            }
            turn.saves.removeAll { $0 == plan.save }
            turn.set(.waiting, Set(plan.save.changes))
            let key = turn.remember(plan.bytes)
            for place in plan.places { turn.move(place, to: key, in: plan.bytes) }
            if (try? files.save(turn)) == nil { turn = before }
            report.notes.append(.init(path: path, outcome: .saved(version: NoteVersion.of(plan.bytes)), stillWaiting: turn.waiting(at: path)))
        }
        return report
    }

    private func drop(_ id: String, _ changes: Set<Int>?, _ files: TurnFiles) throws -> TurnReport {
        var turn = try existing(id, files)
        let chosen = try turn.waiting(changes)
        let before = turn
        turn.set(.dropped, chosen)
        try files.save(turn)
        return TurnReport(turn: id, notes: turn.paths(of: chosen).map {
            note($0, .unchanged, from: before, to: turn)
        })
    }

    private func undo(_ turn: AgentTurn, by asker: Asker, _ files: TurnFiles, only paths: Set<String>? = nil) -> TurnReport {
        var turn = turn
        var report = TurnReport(turn: turn.id)
        for path in turn.paths where (paths?.contains(path) ?? true)
            && (turn.saves.contains(where: { $0.path == path }) || !turn.waiting(at: path).isEmpty) {
            let before = turn
            let outcome = undo(at: path, of: &turn, by: asker, files)
            report.notes.append(note(path, outcome, from: before, to: turn))
        }
        return report
    }

    private func redo(_ turn: AgentTurn, _ files: TurnFiles, only paths: Set<String>?) -> TurnReport {
        var turn = turn
        var report = TurnReport(turn: turn.id)
        for path in turn.paths where paths?.contains(path) ?? true {
            guard let entry = turn.undone?.last(where: { $0.path == path }) else {
                if paths != nil { report.notes.append(.init(path: path, outcome: .unchanged)) }
                continue
            }
            let before = turn
            let outcome = redo(entry, of: &turn, files)
            report.notes.append(note(path, outcome, from: before, to: turn))
        }
        return report
    }

    private func redo(_ entry: TurnUndo, of turn: inout AgentTurn, _ files: TurnFiles) -> TurnOutcome {
        guard let note = turnNote(entry.path, for: .person) else { return .missing }
        guard note.bytes.count == entry.wroteSize, NoteVersion.fullHash(note.bytes) == entry.wrote else { return .unchanged }
        if note.isReadOnly { return .readOnly }
        let bytes = turn.text(entry.from)
        guard NoteVersion.fullHash(bytes) == entry.from else { return .notSaved }
        // The record first, as `keep` does: a crash in between leaves saves
        // that `recovered` sees through.
        let before = turn
        turn.saves += entry.saves
        turn.set(.kept, Set(entry.changes))
        turn.undone?.removeAll { $0 == entry }
        guard (try? files.save(turn)) != nil else {
            turn = before
            return .notSaved
        }
        guard write(bytes, to: note) else {
            turn = before
            try? files.save(turn)
            return .notSaved
        }
        return .saved(version: NoteVersion.of(bytes))
    }

    private func settle(_ conflict: TurnConflict, _ choice: TurnChoice, _ files: TurnFiles) throws -> TurnReport {
        var turn = try existing(conflict.turn, files)
        let before = turn
        let path = conflict.path
        if case .keep(let ids) = conflict.action {
            // The value comes back from outside; its changes must be this note's.
            if let stranger = try turn.waiting(ids).subtracting(turn.waiting(at: path)).min() {
                throw AgentEditError.noSuchChange(stranger)
            }
        }
        let outcome: TurnOutcome
        switch (conflict.action, choice) {
        case (.keep(let ids), .current):
            turn.set(.dropped, ids)
            try files.save(turn)
            outcome = .unchanged
        case (.undo, .current):
            // Settled: the note stays, and nothing more of the turn is wanted.
            turn.set(.dropped, Set(turn.waiting(at: path)))
            try files.save(turn)
            outcome = .unchanged
        case (.keep(let ids), .other):
            outcome = keep(ids, at: path, of: &turn, files, force: conflict)
        case (.undo, .other):
            outcome = undo(at: path, of: &turn, by: .person, files, force: conflict)
        }
        return TurnReport(turn: turn.id, notes: [note(path, outcome, from: before, to: turn)])
    }

    private func note(_ path: String, _ outcome: TurnOutcome, from before: AgentTurn, to after: AgentTurn) -> TurnReport.Note {
        let dropped = Set(after.changes.filter { $0.state == .dropped }.map(\.id))
        return .init(
            path: path, outcome: outcome,
            dropped: before.waiting(at: path).filter(dropped.contains), stillWaiting: after.waiting(at: path)
        )
    }

    private func existing(_ id: String, _ files: TurnFiles) throws -> AgentTurn {
        guard let turn = try files.load(id) else { throw AgentEditError.noSuchTurn }
        return recovered(turn)
    }

    /// `keep` records a save before it writes the note. If the note still has
    /// the bytes from before, the write never happened (a crash) or was taken
    /// back by hand; either way the changes are waiting.
    private func recovered(_ turn: AgentTurn) -> AgentTurn {
        var turn = turn
        for save in turn.lastSaves where noteFile(save.path, has: save.before, size: save.beforeSize) {
            turn.forget(save)
        }
        return turn
    }

    // MARK: One note

    /// `force` is the conflict the person has seen and answered. It counts
    /// only while the two versions are still the ones they were shown.
    private func keep(
        _ ids: Set<Int>, at path: String, of turn: inout AgentTurn, _ files: TurnFiles, force: TurnConflict? = nil
    ) -> TurnOutcome {
        guard let note = turnNote(path) else { return .missing }
        if note.isReadOnly { return .readOnly }
        let all = turn.placeWaiting(at: path, in: note.bytes)
        let plan = turn.placeWaiting(at: path, in: note.bytes, only: ids)
        let (after, inverse) = TextMerge.apply(plan, to: note.bytes)
        let done = Set(inverse.flatMap(\.changes))
        if plan.contains(where: \.conflicts) || done != ids {
            let conflict = self.conflict(of: turn, .keep(ids), note, other: after)
            guard conflict == force else { return .conflict(conflict) }
        }

        let before = turn
        let key = turn.remember(after)
        turn.saves.append(TurnSave(
            path: path, changes: done.sorted(),
            before: NoteVersion.fullHash(note.bytes), beforeSize: note.bytes.count,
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
            turn.move(rest, to: key, in: after)
        }
        // The record goes first: a crash in between then leaves a save that
        // `recovered` sees through, never a change that can't be taken back.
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
        at path: String, of turn: inout AgentTurn, by asker: Asker, _ files: TurnFiles, force: TurnConflict? = nil
    ) -> TurnOutcome {
        let before = turn
        let saves = turn.saves.filter { $0.path == path }
        guard let note = turnNote(path, for: asker) else { return .missing }
        var bytes = note.bytes
        var clashes = false
        for save in saves.reversed() {
            let edits = save.inverse.map {
                ByteEdit(range: $0.spot.range, replacement: Array($0.original), changes: $0.changes)
            }
            let plan = TextMerge.rebase(edits, from: turn.text(save.inverse[0].spot.text), to: bytes)
            let (next, places) = TextMerge.apply(plan, to: bytes)
            clashes = clashes || plan.contains(where: \.conflicts) || places.count < plan.count
            if asker == .agent { clashes = clashes || !BlackOut.staysHidden(from: bytes, by: plan, to: next) }
            bytes = next
        }
        if clashes, bytes != note.bytes {
            let conflict = self.conflict(of: turn, .undo, note, other: bytes)
            guard conflict == force else { return .conflict(conflict) }
        }
        let same = bytes == note.bytes
        if !same, note.isReadOnly { return .readOnly }
        // The note goes first here. If the record can't follow, the turn can
        // still be undone, and doing that again finds nothing left to do.
        if !same, !write(bytes, to: note) { return .notSaved }
        turn.saves.removeAll { $0.path == path }
        if !same, !saves.isEmpty {
            // Enough to put it back while the note is as this undo left it.
            let key = turn.remember(note.bytes)
            turn.undone = (turn.undone ?? []).filter { $0.path != path } + [TurnUndo(
                path: path, saves: saves, changes: Set(saves.flatMap(\.changes)).sorted(),
                wrote: NoteVersion.fullHash(bytes), wroteSize: bytes.count, from: key
            )]
        }
        turn.set(.undone, Set(saves.flatMap(\.changes)))
        turn.set(.dropped, Set(turn.waiting(at: path)))
        if (try? files.save(turn)) == nil {
            turn = before
            if same { return .notSaved }
        }
        return same ? .unchanged : .saved(version: NoteVersion.of(bytes))
    }

    /// The conflict carries the turn's own path for the note, not the
    /// disk's spelling of it: after a case-only rename `note.path` differs
    /// in case from every path the turn knows, and settling by the disk's
    /// spelling would find none of the turn's waiting changes.
    private func conflict(of turn: AgentTurn, _ action: TurnConflict.Action, _ note: TurnNote, other: [UInt8]) -> TurnConflict {
        let path = turn.paths.first { $0.lowercased() == note.path.lowercased() } ?? note.path
        return TurnConflict(
            turn: turn.id, path: path, action: action, version: note.version,
            current: note.text, other: String(decoding: other, as: UTF8.self)
        )
    }
}

private extension AgentReply.Outcome {
    init(_ outcome: TurnOutcome) {
        self = switch outcome {
        case .saved(let version): .saved(version: version)
        case .unchanged: .unchanged
        case .conflict: .needsPerson
        case .missing: .missing
        case .readOnly: .readOnly
        case .notSaved: .notSaved
        }
    }
}

// MARK: - For the editor

extension Workspace {
    /// One turn, for the person.
    public func agentTurn(_ id: String) throws -> AgentTurn? {
        try TurnFiles(vault: vault).load(id).map(recovered)
    }

    /// Every turn on record. For the person's own screens: it
    /// shows all AIs' work, so never answer an AI with it. `patience` is how
    /// long it waits at most for another program that is saving.
    public func agentTurns(patience: Duration = .seconds(5)) -> AgentTurnList {
        let files = TurnFiles(vault: vault, patience: patience)
        var list = files.all(), unsure: [Int] = []
        for (i, turn) in list.turns.enumerated() {
            list.turns[i] = recovered(turn)
            if list.turns[i].saves.count < turn.saves.count { unsure.append(i) }
        }
        guard !unsure.isEmpty else { return list }
        // Cut short, or another program is saving right now and the note
        // comes right after the record. Once nobody saves, it is certain.
        let sure = try? files.locked { unsure.map { i in (try? files.load(list.turns[i].id)).map(recovered) } }
        for (i, turn) in zip(unsure, sure ?? []) { if let turn { list.turns[i] = turn } }
        return list
    }

    /// Whether a screen may show what an AI changed in this note: not its name
    /// and not its words when it is hidden from AIs, or gone and so can't be judged.
    /// Reads the whole file, so call it off the main thread.
    public func noteSight(_ path: String) -> NoteSight {
        guard let url = resolve(path)?.url, let data = try? Data(contentsOf: url) else { return .gone }
        guard let hidden = try? vault.hiddenFromAIs() else { return .hidden }
        return hidden.hides(url, data) ? .hidden : .open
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
                let change = turn.changes.first { $0.id == placed.changes[0] }, length = change?.find.utf8.count ?? placed.range.count
                let isWider = !placed.conflicts && placed.range.count > length
                return AgentMark(
                    turn: turn.id, agent: turn.agent, change: placed.changes[0],
                    why: change?.why ?? "", from: change?.from ?? [],
                    range: utf16Range(placed.range, in: text),
                    named: utf16Range(isWider ? placed.range.lowerBound..<(placed.range.lowerBound + length) : placed.range, in: text),
                    replacement: String(decoding: placed.replacement, as: UTF8.self),
                    isConflicted: placed.conflicts
                )
            }
        }.sorted { $0.range.location < $1.range.location }
    }

    /// Whether `line` still is the one that said `words`, for a change that adds
    /// lines below it.
    public static func goesOn(_ words: String, in line: String) -> Bool { !TextMerge.places(of: words, in: line).isEmpty }

    /// Where those words are in it, in UTF-16. The page asks at every key, and
    /// `agentMarks` and Keep ask the same (`TextMerge.places`).
    public static func places(of words: String, in line: String) -> [Int] {
        TextMerge.places(of: words, in: line).map { line.utf16.distance(from: line.startIndex, to: line.utf8.index(line.startIndex, offsetBy: $0)) }
    }
}

public enum NoteSight: Sendable {
    case open
    /// Hidden from AIs.
    case hidden
    /// Moved, removed or unreadable.
    case gone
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
            var edits = group.map(edit).sorted { $0.range.lowerBound < $1.range.lowerBound }
            let base = text(key), isSame = base == bytes
            // A line that is filled in goes along with the line it is for when
            // that was moved, also when it was written on in there.
            let filled = Set(group.filter { $0.from?.isEmpty == false }.map(\.id))
            var moved: [ByteEdit] = []
            func isBelowAnother(_ there: ByteEdit) -> Bool {
                !there.conflicts && !filled.isDisjoint(with: there.changes)
                    && group.contains { there.changes == [$0.id] && TextMerge.isBelowAnother(edit($0), at: there, from: base, to: bytes) }
            }
            if !filled.isEmpty, !isSame {
                let lost = Set(TextMerge.rebase(edits, from: base, to: bytes, joined: false).filter { $0.conflicts || isBelowAnother($0) }.flatMap(\.changes)).intersection(filled)
                moved = edits.filter { lost.isSuperset(of: $0.changes) }.compactMap { TextMerge.atMovedLine($0, from: base, to: bytes) }
                // It goes to the end of the line there. Where that meets another
                // edit, two lines were made one, and it clashes.
                if !moved.isEmpty, edits.count > 1 {
                    let all = moved, moving = Set(all.flatMap(\.changes))
                    let others = all + TextMerge.rebase(edits.filter { moving.isDisjoint(with: $0.changes) }, from: base, to: bytes, joined: false).filter { !$0.conflicts && !isBelowAnother($0) }
                    moved.removeAll { one in others.contains { $0.changes != one.changes && meets($0.range, one.range) } }
                }
                let found = Set(moved.flatMap(\.changes))
                edits.removeAll { found.isSuperset(of: $0.changes) }
            }
            for var edit in TextMerge.rebase(edits, from: base, to: bytes, joined: joined) + moved where !joined || !out.contains(where: { meets($0.range, edit.range) }) {
                if !isSame, isBelowAnother(edit) { edit.conflicts = true }
                out.append(edit)
            }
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
        guard !ids.isEmpty else { throw .nothingChosen }
        if let stranger = ids.subtracting(open).min() { throw .noSuchChange(stranger) }
        return ids
    }

    fileprivate func waiting(at path: String) -> [Int] {
        waiting.filter { $0.path == path }.map(\.id)
    }

    fileprivate func paths(of ids: Set<Int>) -> [String] {
        paths.filter { path in changes.contains { $0.path == path && ids.contains($0.id) } }
    }

    fileprivate mutating func set(_ state: AgentChange.State, _ ids: Set<Int>) {
        for i in changes.indices where ids.contains(changes[i].id) { changes[i].state = state }
    }

    /// A change that adds lines below a line someone went on writing covers
    /// more than its own words now. It goes on waiting where it was, because
    /// a change always waits on the words it named.
    fileprivate mutating func move(_ placed: ByteEdit, to key: String, in bytes: [UInt8]) {
        for i in changes.indices where placed.changes.contains(changes[i].id) && bytes[placed.range].elementsEqual(changes[i].find.utf8) {
            changes[i].spot = TextSpot(text: key, start: placed.range.lowerBound, length: placed.range.count)
        }
    }
}
