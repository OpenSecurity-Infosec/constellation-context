import ContextDomain
import ContextVault
import Foundation

// MARK: - Commands

extension Workspace {
    /// Call through `apply(.agent(…))`, on the thread that stages typing.
    func applyAgent(_ command: AgentCommand, patience: Duration, requireExactBase: Bool = false) throws -> AgentReply {
        let files = TurnFiles(vault: vault, patience: patience)
        switch command {
        case .edit(let request, let saving):
            try request.checkShape()
            return try files.locked { try edit(request, saving: saving, files, requireExactBase: requireExactBase) }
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

    private func edit(_ request: AgentEditRequest, saving: AgentEditSaving, _ files: TurnFiles, requireExactBase: Bool) throws -> AgentReply {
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
        // A review also depends on the steps above its insertion point.
        if requireExactBase, note.version != request.base {
            throw AgentEditError.stale(change: 0, passage: nil, version: note.version)
        }
        if requireExactBase, !planIsCurrent(note) { throw HandedLineError.editing }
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
        let known = turn.placed(at: note.path, in: note.bytes), waiting = turn.placeWaiting(at: note.path, in: note.bytes, known, joined: false)
        turn.rememberLines(known, as: key)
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
                state: .waiting, spot: TextSpot(text: key, start: ranges[i].lowerBound, length: ranges[i].count),
                exactBase: requireExactBase ? key : nil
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
            // For an exact edit, use the same bytes through the final
            // compare-and-replace. A second read could rebase onto a new step.
            let result = keep(Set(added), at: note.path, of: &turn, files, exact: requireExactBase ? note : nil)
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
        var plans: [(note: TurnNote, save: TurnSave, bytes: [UInt8], places: [ByteEdit], known: AgentTurn.Placed)] = [], report = TurnReport(turn: id)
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
            let known = before.placed(at: path, in: bytes), again = Set(before.placeWaiting(at: path, in: bytes, known, only: ids, joined: false).filter { !$0.conflicts }.flatMap(\.changes))
            guard !plan.contains(where: \.conflicts), Set(places.flatMap(\.changes)) == ids, places.allSatisfy({ place in
                place.changes.count == 1 && turn.changes.contains {
                    $0.id == place.changes[0] && (bytes[place.range].elementsEqual($0.find.utf8) || again.contains($0.id) && $0.addsBelow && bytes[place.range].starts(with: $0.find.utf8))
                }
            }) else { throw AgentEditError.somethingNew }
            plans.append((note, save, bytes, places, known))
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
            turn.rememberLines(plan.known, as: key)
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
        _ ids: Set<Int>, at path: String, of turn: inout AgentTurn, _ files: TurnFiles, force: TurnConflict? = nil, exact: TurnNote? = nil
    ) -> TurnOutcome {
        guard let note = exact ?? turnNote(path) else { return .missing }
        if note.isReadOnly { return .readOnly }
        let known = turn.placed(at: path, in: note.bytes)
        let all = turn.placeWaiting(at: path, in: note.bytes, known)
        let plan = turn.placeWaiting(at: path, in: note.bytes, known, only: ids)
        let (after, inverse) = TextMerge.apply(plan, to: note.bytes)
        let done = Set(inverse.flatMap(\.changes))
        let bases = turn.changes.compactMap { ids.contains($0.id) ? $0.exactBase : nil }
        if !bases.isEmpty, !planIsCurrent(note) { return .notSaved }
        let changedPlan = !bases.isEmpty && Set(bases) != [NoteVersion.fullHash(note.bytes)]
        if changedPlan || plan.contains(where: \.conflicts) || done != ids {
            let conflict = self.conflict(of: turn, .keep(ids), note, other: after)
            guard conflict == force else { return .conflict(conflict) }
        }

        let before = turn
        let key = turn.remember(after)
        turn.rememberLines(known, as: key, plan)
        turn.saves.append(TurnSave(
            path: path, changes: done.sorted(),
            before: NoteVersion.fullHash(note.bytes), beforeSize: note.bytes.count,
            inverse: inverse.map {
                .init(
                    spot: TextSpot(text: key, start: $0.range.lowerBound, length: $0.range.count),
                    original: Data($0.replacement), changes: $0.changes
                )
            }, written: Date().timeIntervalSince1970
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
                let change = turn.changes.first { $0.id == placed.changes[0] }
                // The page may have other line ends than the words were named with.
                let words = Array((change?.find ?? "").utf8), length = bytes[placed.range].starts(with: words) ? words.count : LineEndings.split(words).plain.count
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
    /// Where the waiting changes to a note belong in its current text. The page
    /// (`joined: false`) gets every change by itself, even when two met the same
    /// edit. Keep of some of them (`ids`) puts each where the page shows it, or
    /// else at least one of them clashes.
    ///
    /// Where a change goes doesn't depend on which others still wait or are
    /// asked about: what was filled in beside it is placed along with it, also
    /// when it was kept or dropped, so its line stays its own.
    /// `known` is what `placed` says of the same, for who asks more than once.
    func placeWaiting(at path: String, in bytes: [UInt8], _ known: Placed? = nil, only ids: Set<Int>? = nil, joined: Bool = true) -> [ByteEdit] {
        // `hasPlace`: a record from before may lack the text one was made for.
        let all = waiting.filter { $0.path == path && hasPlace($0) }, chosen = all.filter { ids?.contains($0.id) != false }
        guard !chosen.isEmpty else { return [] }
        let texts = Dictionary(grouping: all, by: \.spot.text).mapValues { Set($0.map(\.id)) }, places = known ?? placed(at: path, in: bytes)
        var shown = texts.keys.sorted().flatMap { key in (places[key] ?? []).filter { texts[key]?.isSuperset(of: $0.changes) == true } }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        if texts.count > 1 {
            // Below one line from two texts: nobody knows which goes first.
            let filled = Set(all.filter(\.isFilledIn).map(\.id)), sure = shown.filter { !$0.conflicts && filled.isSuperset(of: $0.changes) }
            let met = Set(zip(sure, sure.dropFirst()).filter { meets($0.range, $1.range) }.flatMap { $0.changes + $1.changes })
            for i in shown.indices where !met.isDisjoint(with: shown[i].changes) { shown[i].conflicts = true }
        }
        let wanted = Set(chosen.map(\.id))
        shown.removeAll { !wanted.isSuperset(of: $0.changes) }
        let plain = shown.filter { !$0.conflicts }
        if !joined || plain.count == chosen.count && !zip(plain, plain.dropFirst()).contains(where: { meets($0.range, $1.range) }) { return shown }

        // The person is asked, with those that met the same edit in one piece.
        var out: [ByteEdit] = []
        for (key, group) in Dictionary(grouping: chosen, by: \.spot.text).sorted(by: { $0.key < $1.key }) {
            for var edit in place(group.map(edit), filled: Set(group.filter(\.isFilledIn).map(\.id)), from: text(key), to: bytes, joined: true) where !out.contains(where: { meets($0.range, edit.range) }) {
                // Nothing is written where the page doesn't show it.
                if !edit.conflicts, edit.made == nil, !plain.contains(edit) { edit.conflicts = true }
                out.append(edit)
            }
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// By the text they wait on.
    typealias Placed = [String: [ByteEdit]]

    fileprivate func placed(at path: String, in note: [UInt8]) -> Placed {
        let keys = Set(waiting.filter { $0.path == path && hasPlace($0) }.map(\.spot.text))
        return Dictionary(uniqueKeysWithValues: keys.map { ($0, placed(on: $0, at: path, in: note)) })
    }

    /// Every change that waits on one of the turn's texts, where it is in the
    /// note, and the line of each other one that was filled in there.
    private func placed(on key: String, at path: String, in note: [UInt8]) -> [ByteEdit] {
        let here = changes.filter { $0.path == path }, base = text(key)
        let group = here.filter { $0.state == .waiting && $0.spot.text == key && hasPlace($0) }
        var edits = group.map(edit)
        for change in here where change.isFilledIn && !(change.state == .waiting && change.spot.text == key) {
            // Only its line counts, not what it adds.
            guard let line = ([change.spot] + (change.lines ?? [])).first(where: { $0.text == key }), fits(line), !edits.contains(where: { $0.range.overlaps(line.range) }) else { continue }
            edits.append(ByteEdit(range: line.range, replacement: base[line.range] + Array("\n-".utf8), changes: [change.id]))
        }
        // What was kept is left out of both texts, except where a line of the
        // person's says the same.
        var added = here.filter { $0.state == .kept && $0.isFilledIn }.map { Array(ComparedText.lines(of: Array($0.replace.utf8.dropFirst($0.find.utf8.count))[...]).dropFirst()) }
        let same = ComparedText.places(of: added, in: base).filter { place in edits.contains { $0.range.overlaps(place.range) } }
        for i in Set(same.map(\.added)).sorted(by: >) { added.remove(at: i) }
        // An outside AI may change a line end, so there each counts as it is.
        let isPlain = group.allSatisfy(\.isFilledIn), ends = isPlain ? [] : base
        let old = ComparedText(base, like: ends, without: added), new = ComparedText(note, like: ends, without: added, since: base)
        var adds: [[Int]: ArraySlice<UInt8>] = [:]
        for i in edits.indices {
            adds[edits[i].changes] = TextMerge.linesBelow(edits[i], in: base)
            edits[i].range = old.range(edits[i].range)
            if isPlain { edits[i].replacement = LineEndings.split(edits[i].replacement).plain }
        }
        return place(edits, filled: Set(here.filter(\.isFilledIn).map(\.id)), from: old.bytes, to: new.bytes, joined: false).map { new.inNote($0, adds: adds[$0.changes]) }
    }

    /// Changes made for `base` in `bytes`. Of two that can't go in beside each
    /// other both may be given.
    private func place(_ edits: [ByteEdit], filled: Set<Int>, from base: [UInt8], to bytes: [UInt8], joined: Bool) -> [ByteEdit] {
        let all = edits.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var edits = all, moved: [ByteEdit] = []
        guard base != bytes else { return edits }
        // A line that is filled in goes along with the line it is for when
        // that was moved, also when it was written on in there.
        func isBelowAnother(_ there: ByteEdit) -> Bool {
            !there.conflicts && !filled.isDisjoint(with: there.changes)
                && all.contains { there.changes == $0.changes && TextMerge.isBelowAnother($0, at: there, from: base, to: bytes) }
        }
        if !filled.isEmpty {
            let lost = Set(TextMerge.rebase(edits, from: base, to: bytes, joined: false).filter { $0.conflicts || isBelowAnother($0) }.flatMap(\.changes)).intersection(filled)
            moved = edits.filter { lost.isSuperset(of: $0.changes) }.compactMap { TextMerge.atMovedLine($0, from: base, to: bytes) }
            // It goes to the end of the line there. Where that meets another
            // edit, two lines were made one, and it clashes.
            if !moved.isEmpty, edits.count > 1 {
                let found = moved, moving = Set(found.flatMap(\.changes))
                let others = found + TextMerge.rebase(edits.filter { moving.isDisjoint(with: $0.changes) }, from: base, to: bytes, joined: false).filter { !$0.conflicts && !isBelowAnother($0) }
                moved.removeAll { one in others.contains { $0.changes != one.changes && meets($0.range, one.range) } }
            }
            let found = Set(moved.flatMap(\.changes))
            edits.removeAll { found.isSuperset(of: $0.changes) }
        }
        return (TextMerge.rebase(edits, from: base, to: bytes, joined: joined) + moved).map { edit in
            var edit = edit
            if isBelowAnother(edit) { edit.conflicts = true }
            return edit
        }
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

    /// Writes down where the line of everything that was filled in is in `text`,
    /// which `plan` makes of the note they were placed in, so that it stays its
    /// own there.
    fileprivate mutating func rememberLines(_ places: Placed, as text: String, _ plan: [ByteEdit] = []) {
        var found: [Int: Range<Int>] = [:], unsure: Set<Int> = []
        for line in places.values.joined() where !line.conflicts {
            if let other = found[line.changes[0]], other != line.range { unsure.insert(line.changes[0]) }
            found[line.changes[0]] = line.range
        }
        for i in changes.indices where changes[i].isFilledIn && !unsure.contains(changes[i].id) {
            guard let line = found[changes[i].id] else { continue }
            let shift = plan.filter { $0.range.upperBound <= line.lowerBound }.reduce(0) { $0 + $1.replacement.count - $1.range.count }
            changes[i].lines = (changes[i].lines ?? []).filter { $0.text != text } + [TextSpot(text: text, start: line.lowerBound + shift, length: line.count)]
        }
    }

    /// A change that adds lines below a line someone went on writing covers
    /// more than its own words now. It goes on waiting where it was, because
    /// a change always waits on the words it named.
    fileprivate mutating func move(_ placed: ByteEdit, to key: String, in bytes: [UInt8]) {
        for i in changes.indices where placed.changes.contains(changes[i].id) && bytes[placed.range].elementsEqual(changes[i].find.utf8) {
            // Its line in the text it waited on is still its own.
            if changes[i].isFilledIn { changes[i].lines = (changes[i].lines ?? []).filter { $0.text != key } + [changes[i].spot] }
            changes[i].spot = TextSpot(text: key, start: placed.range.lowerBound, length: placed.range.count)
        }
    }
}
