import ContextDomain
import ContextVault
import Foundation

extension Workspace {
    /// Call through `apply(.handedLine(…))`, on the thread that stages typing.
    func applyHandedLine(_ command: HandedLineCommand, patience: Duration) throws -> HandedLineReply {
        let files = HandedLineFiles(vault: vault, patience: patience)
        switch command {
        case .pauseUnsavedPlans:
            let dirty = Set(unsavedPadNotes().map(\.id))
            guard !dirty.isEmpty else { return .paused }
            return try files.locked {
                var failed = false
                let records = files.readAll()
                for var line in records.lines where line.plan == true && line.closed == nil && line.paused != true {
                    guard line.note.map(dirty.contains) == true || hasUnsavedPadEdits(at: vault.url(forRelativePath: line.path)) else { continue }
                    if let key = line.claim?.key { line.retiredKeys = (line.retiredKeys ?? []) + [key] }
                    line.claim = nil
                    line.paused = true
                    do { try files.save(line) } catch { failed = true }
                }
                if failed || records.unreadable { throw HandedLineError.couldNotSave }
                return .paused
            }
        case .hand(let pad, let note, let line, let text, let agent, let now, let plan, let drafts):
            guard !drafts || plan else { throw HandedLineError.notCheckbox }
            return try files.locked { try hand(pad, note, line, text, to: agent, plan: plan, drafts: drafts, at: now, files) }
        case .recall(let pad, let note, let line, let text, let agent, let now):
            return try files.locked { try recall(pad, note, line, text, from: agent, at: now, files) }
        case .take(let id, let agent, let key, let now, let plan, let drafts):
            guard !drafts || plan else { throw HandedLineError.noSuchLine }
            return .taken(try files.locked { try take(id, agent, NoteVersion.fullHash(key.utf8), plan: plan, drafts: drafts, at: now, files) })
        case .report(let report, let saving, let now):
            return .reported(try files.locked { try self.report(report, saving, at: now, files) })
        }
    }

    /// A retry must never move on to a different task, even if its original
    /// note disappeared or became private.
    /// Look at each note before asking for its line; `take` decides.
    public func handedLines(for agent: String, key: String, at now: Date) -> [HandedLinePlace] {
        let key = NoteVersion.fullHash(key.utf8)
        let records = HandedLineFiles(vault: vault).all().filter { $0.agent == agent }
        guard !records.contains(where: { $0.retiredKeys?.contains(key) == true }) else { return [] }
        let free = records.filter { $0.isFree(for: key, at: now) }
        if let mine = free.first(where: { $0.claim?.key == key }) { return [mine].compactMap(place) }
        return free.compactMap(place)
    }

    /// The line behind what `take` gave this AI, whatever became of it.
    public func handedLine(claim: String, of agent: String) -> HandedLinePlace? {
        HandedLineFiles(vault: vault).all().first { $0.claim?.id == claim && $0.agent == agent }.flatMap(place)
    }

    private func place(_ line: HandedLine) -> HandedLinePlace? {
        path(of: line).map { HandedLinePlace(id: line.id, path: $0) }
    }

    // MARK: - Commands

    /// Revocation is local. The person can still take a line back when the
    /// note has become private. Never change their note or any earlier answer.
    private func recall(
        _ pad: Pad, _ id: UUID, _ index: Int, _ text: String, from agent: String, at now: Date, _ files: HandedLineFiles
    ) throws -> HandedLineReply {
        guard let path = turnPath(of: store(for: pad).fileURL(id: id)), let note = turnNote(path) else { throw HandedLineError.changed }
        let lines = NoteLines(note.bytes)
        guard lines.lines.indices.contains(index), let seen = NoteLines(text).lines.first,
              seen.box != .none, seen.words == lines.lines[index].words else { throw HandedLineError.changed }
        let anchors = Self.anchors(lines)
        let matches = files.all().filter {
            $0.agent == agent && $0.closed == nil && $0.note == id && $0.pad == pad && anchors.place(of: $0.line, from: NoteLines(Array($0.base))) == index
        }
        guard matches.count == 1, var line = matches.first else { throw HandedLineError.noSuchLine }
        if let key = line.claim?.key { line.retiredKeys = (line.retiredKeys ?? []) + [key] }
        line.closed = now
        line.claim = nil
        line.base = Data()
        line.given = ""
        try files.save(line)
        return .recalled
    }

    private func hand(
        _ pad: Pad, _ id: UUID, _ index: Int, _ text: String, to agent: String, plan: Bool, drafts: Bool, at now: Date, _ files: HandedLineFiles
    ) throws -> HandedLineReply {
        guard let seen = NoteLines(text).lines.first, seen.box != .none, !seen.words.isEmpty else { throw HandedLineError.notCheckbox }
        guard seen.box == .open else { throw HandedLineError.ticked }
        guard !plan || HandedPlan.isTitle(seen.words) else { throw HandedLineError.notCheckbox }
        guard let path = turnPath(of: store(for: pad).fileURL(id: id)), let note = sharedNote(path, with: agent) else {
            throw HandedLineError.notShared
        }
        if plan, !planIsCurrent(note, handedAs: id) { throw HandedLineError.changed }
        let lines = NoteLines(note.bytes)
        guard lines.lines.indices.contains(index), case let line = lines.lines[index], line.box == seen.box, line.words == seen.words else {
            throw HandedLineError.changed
        }
        files.tidy(at: now)
        let anchors = Self.anchors(lines)
        guard anchors.lines[index].box == .open, Self.distinct(anchors, index) else { throw HandedLineError.notShared }
        for var known in files.all() where known.agent == agent && known.closed == nil && self.path(of: known) == note.path {
            guard anchors.place(of: known.line, from: NoteLines(Array(known.base))) == index else { continue }
            guard plan, known.plan == true, (known.drafts == true) == drafts,
                  known.claim != nil || known.paused == true else { return .handed(isNew: false) }
            // Only the person's menu action can release a live plan for a
            // new turn. Preserve its progress and refuse the old session.
            try recoverReview(&known, files)
            guard known.closed == nil else { throw HandedLineError.finished }
            _ = try nextStep(in: anchors, at: index, for: known)
            if let key = known.claim?.key { known.retiredKeys = (known.retiredKeys ?? []) + [key] }
            known.paused = nil
            known.claim = nil
            known.given = ""
            (known.path, known.base, known.line) = (note.path, Data(anchors.bytes), index)
            try files.save(known)
            return .resumed
        }
        let record = HandedLine(
            id: Self.freshID("h"), agent: agent, path: note.path, pad: pad, note: id, base: Data(anchors.bytes), line: index, handed: now,
            plan: plan, drafts: drafts
        )
        if plan, try nextStep(in: anchors, at: index, for: record) == nil { throw HandedLineError.notCheckbox }
        try files.save(record)
        return .handed(isNew: true)
    }

    private func take(_ id: String, _ agent: String, _ key: String, plan: Bool, drafts: Bool, at now: Date, _ files: HandedLineFiles) throws -> TakenLine {
        let records = files.all().filter { $0.agent == agent }
        guard !records.contains(where: { $0.retiredKeys?.contains(key) == true || ($0.claim?.key == key && $0.id != id) }),
               var line = records.first(where: { $0.id == id }), (line.plan == true) == plan, (line.drafts == true) == drafts,
               line.isFree(for: key, at: now),
               let path = path(of: line), let note = sharedNote(path, with: agent) else { throw HandedLineError.noSuchLine }
        try recoverReview(&line, files)
        guard line.isFree(for: key, at: now) else { throw HandedLineError.noSuchLine }
        if let claim = line.claim, line.closed != nil {
            return TakenLine(claim: claim.id, path: note.path, text: "", isFinished: true)
        }
        let lines = Self.anchors(NoteLines(note.bytes))
        let isMine = line.claim?.key == key
        // The person has done it, or took the line away.
        guard let index = lines.place(of: line.line, from: NoteLines(Array(line.base))),
              lines.lines[index].box != .none, Self.distinct(lines, index),
              isMine || lines.lines[index].box != .ticked else { throw HandedLineError.noSuchLine }
        if plan, !planIsCurrent(note, handedAs: line.note) { throw HandedLineError.editing }
        let step = plan ? try nextStep(in: lines, at: index, for: line) : nil
        let claim = isMine ? line.claim : nil
        if !isMine, let old = line.claim { line.retiredKeys = (line.retiredKeys ?? []) + [old.key] }
        let taken = claim ?? HandedLine.Claim(id: Self.freshID("w"), key: key, at: now)
        line.claim = taken
        line.given = lines.lines[index].words
        (line.path, line.base, line.line) = (note.path, Data(lines.bytes), index)
        try files.save(line)
        if plan, !planIsCurrent(note, handedAs: line.note) { throw HandedLineError.editing }
        return TakenLine(claim: taken.id, path: note.path, text: line.given, isFinished: false, step: step?.id, stepText: step?.text)
    }

    private func report(_ report: HandedLineReport, _ saving: AgentEditSaving, at now: Date, _ files: HandedLineFiles) throws -> ReportedLine {
        guard !report.text.allSatisfy(\.isWhitespace), report.text.unicodeScalars.count <= HandedLineReport.maxCharacters,
              !BlackOut.holdsMark(report.text),
              !report.text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && !["\n", "\r", "\t"].contains($0) })
        else { throw HandedLineError.badText }
        guard var line = files.all().first(where: { $0.claim?.id == report.claim && $0.agent == report.agent }),
               let path = path(of: line), let note = sharedNote(path, with: report.agent) else { throw HandedLineError.noSuchLine }
        guard line.paused != true else { throw HandedLineError.noSuchLine }
        try recoverReview(&line, files)
        let key = NoteVersion.fullHash(report.key.utf8), content = NoteVersion.fullHash((report.progress.rawValue + "\n" + report.text).utf8)
        let n: Int
        if let known = line.reports.firstIndex(where: { $0.key == key }) {
            guard line.reports[known].content == content, line.reports[known].step == report.step else { throw HandedLineError.keyUsed }
            n = known
        } else {
            guard line.closed == nil else { throw HandedLineError.finished }
            guard line.plan == true || report.step == nil else { throw HandedLineError.badText }
            line.reports.append(.init(key: key, content: content, turn: Self.freshID("t"), held: saving == .hold, at: now, step: report.step))
            n = line.reports.count - 1
        }

        var reworded: String?
        if !line.reports[n].placed {
            if line.plan == true, !planIsCurrent(note, handedAs: line.note) { throw HandedLineError.editing }
            try settle(n, of: &line)
            if !line.reports[n].placed {
                line.reports[n].held = saving == .hold
                try files.save(line)
                do { reworded = try insert(report, line.reports[n], of: &line, saving) } catch {
                    // Told that nothing changed, the AI may send it under
                    // another key. Then this one must not come back.
                    line.reports.remove(at: n)
                    try? files.save(line)
                    throw error
                }
                line.reports[n].placed = true
            }
            if report.progress != .working {
                line.closed = now
                line.base = Data()
                line.given = ""
            }
            // If this fails, a retry sees in the turn that it is done.
            try? files.save(line)
        }
        // Progress that nobody has kept yet is old news now.
        for old in line.reports[..<n] where line.plan != true && old.held && state(of: old) == .waiting {
            _ = try? applyAgent(.withdraw(turn: old.turn, agent: line.agent), patience: files.patience)
        }
        return ReportedLine(path: line.path, state: state(of: line.reports[n]), reworded: reworded, isFinished: line.closed != nil)
    }

    // MARK: - Putting an answer in the note

    /// The turn can reach disk just before the writer exits. Reconcile it
    /// even if the next caller has a new answer and a different retry key.
    private func recoverReview(_ line: inout HandedLine, _ files: HandedLineFiles) throws {
        guard line.plan == true, line.closed == nil else { return }
        for index in line.reports.indices where !line.reports[index].placed {
            try settle(index, of: &line)
            if line.reports[index].placed, line.reports[index].step == nil {
                line.closed = line.reports[index].at
                line.base = Data()
                line.given = ""
            }
            try files.save(line)
        }
    }

    /// A suggestion must be accepted before another step. Undo or rejection
    /// also stops review, including from a new process after a lost reply.
    private func nextStep(in lines: NoteLines, at index: Int, for line: HandedLine) throws -> HandedPlan.Step? {
        for entry in line.reports where entry.placed && entry.step != nil {
            guard (try agentTurn(entry.turn))?.changes.first?.state == .kept else { throw HandedLineError.changed }
        }
        let step = try HandedPlan.next(in: lines, at: index, for: line)
        if line.drafts == true, let step, !step.isDraft { throw HandedLineError.permission }
        return step
    }

    /// After a crash: whether the report got into its turn, and all the way.
    private func settle(_ n: Int, of line: inout HandedLine) throws {
        let turn: AgentTurn?
        do { turn = try agentTurn(line.reports[n].turn) } catch {
            // It is there, though damaged. Never answer twice.
            line.reports[n].placed = true
            return
        }
        guard let change = turn?.changes.first else { return }
        if change.state == .waiting, !line.reports[n].held {
            // The record was made and the note never written.
            _ = try applyAgent(.withdraw(turn: line.reports[n].turn, agent: line.agent), patience: .seconds(5))
            line.reports[n].turn = Self.freshID("t")
        } else {
            line.reports[n].placed = true
        }
    }

    /// Returns the line as it reads now when that isn't what the AI was given.
    private func insert(
        _ report: HandedLineReport, _ entry: HandedLine.Report, of line: inout HandedLine, _ saving: AgentEditSaving
    ) throws -> String? {
        let base = NoteLines(Array(line.base)), index = line.line
        for _ in 0..<4 {
            guard let path = path(of: line), let note = sharedNote(path, with: line.agent) else { throw HandedLineError.noSuchLine }
            let lines = NoteLines(note.bytes)
            let anchors = Self.anchors(lines)
            guard let here = anchors.place(of: index, from: base), anchors.lines[here].box != .none,
                  lines.lines[here].box != .none, Self.distinct(anchors, here) else { throw HandedLineError.lineGone }
            if line.plan == true {
                let step = try nextStep(in: anchors, at: here, for: line)
                // A decision may have been added after take. Even a stopped
                // report would close the review and lose the person's turn.
                guard step?.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("!") != true else {
                    throw HandedLineError.lineGone
                }
                switch report.progress {
                case .working:
                    guard let step, step.id == report.step else { throw HandedLineError.lineGone }
                case .done:
                    guard step == nil, report.step == nil else { throw HandedLineError.lineGone }
                case .stopped:
                    guard report.step == nil else { throw HandedLineError.lineGone }
                }
            }
            let answer = lines.answer(report.text, by: Self.heading(report, drafts: line.drafts == true), below: here)
            guard let change = HandedLineChange.make(adding: answer, at: lines.end(ofItem: here), in: note.bytes) else { throw HandedLineError.besideSecret }
            let words = anchors.lines[here].words
            let request = AgentEditRequest(
                path: note.path, base: note.version, changes: [change], turn: entry.turn, agent: line.agent,
                did: "Answer to “\(CleanText.line(words, limit: 80))”"
            )
            do {
                _ = try applyAgent(.edit(request, saving: saving), patience: .seconds(5), requireExactBase: line.plan == true)
            } catch let error as AgentEditError {
                switch error {
                // The person typed just there, just now. Look again.
                case .stale, .notFound, .foundSeveral: continue
                case .noSuchNote: throw HandedLineError.noSuchLine
                default: throw error
                }
            }
            // From the note as it is now, so the next report starts closer.
            (line.path, line.base, line.line) = (note.path, Data(anchors.bytes), here)
            if let after = sharedNote(note.path, with: line.agent), case let new = Self.anchors(NoteLines(after.bytes)),
               let now = new.place(of: here, from: anchors), new.lines[now].box != .none, Self.distinct(new, now) {
                (line.base, line.line) = (Data(new.bytes), now)
            }
            return words == line.given ? nil : words
        }
        throw AgentEditError.busy
    }

    private static func heading(_ report: HandedLineReport, drafts: Bool) -> String {
        // It goes into Markdown, and an AI picks its own name.
        let plain = report.label.filter { !"[]()<>*_`#|\\!~$:".contains($0) }
        let name = CleanText.line(plain, limit: 40)
        let who = name.isEmpty ? "AI" : name
        return switch report.progress {
        case .working: who + (drafts ? " (draft)" : " (working)")
        case .done: who
        case .stopped: who + " (stopped)"
        }
    }

    // MARK: - Looking

    private func state(of report: HandedLine.Report) -> ReportedLine.State {
        guard let change = (try? agentTurn(report.turn))?.changes.first else { return .saved }
        return switch change.state {
        case .kept: .saved
        case .waiting where report.held: .waiting
        case .waiting, .dropped, .undone: .withdrawn
        }
    }

    /// Where the line's note is now. Nil for one in the trash.
    private func path(of line: HandedLine) -> String? {
        guard let pad = line.pad, let id = line.note else { return resolve(line.path)?.path }
        if case .project(let name) = pad, !projects.contains(name) { return nil }
        let store = store(for: pad)
        store.reloadFromDisk()
        // An id is lost with the pad's index. The line itself is looked for later.
        guard let note = store.note(id: id) else { return resolve(line.path)?.path }
        return note.isTrashed ? nil : turnPath(of: store.fileURL(id: id))
    }

    /// The note, if this AI may know of it at this moment. Tools ask
    /// `FileGate` before, which also looks for companions that moved.
    private func sharedNote(_ path: String, with agent: String) -> TurnNote? {
        guard let hidden = try? vault.hiddenFromAIs(), let note = turnNote(path),
              !hidden.hides(at: vault.url(forRelativePath: path)), !hidden.hides(note.url, Data(note.bytes)),
              case let text = note.text, !Companion.isCompanion(text),
              CompanionRule(vault: vault).verdict(for: note.url, bytes: Data(note.bytes)) == .whole
        else { return nil }
        if let pack = PackManifest(parsing: text), pack.clientData, !pack.lists(agent) { return nil }
        return note
    }

    /// Redaction can make two different tasks identical even when their
    /// contents swap. Never rely on position to decide between them.
    private static func distinct(_ anchors: NoteLines, _ index: Int) -> Bool {
        let words = anchors.lines[index].words
        return !words.contains(BlackOut.mark) || !anchors.lines.indices.contains {
            $0 != index && anchors.lines[$0].words == words
        }
    }

    /// Scan the whole note before recording a relocation snapshot. Keep the
    /// line numbers even for a multiline secret. Only the original note's
    /// byte offsets are used to insert an answer.
    private static func anchors(_ lines: NoteLines) -> NoteLines {
        let spots = BlackOut.cover(String(decoding: lines.bytes, as: UTF8.self)).spots
        guard !spots.isEmpty else { return lines }
        var out: [UInt8] = [], at = 0
        for spot in spots.map(\.source) {
            out += lines.bytes[at..<spot.lowerBound]
            out += Array(BlackOut.mark.utf8)
            for byte in lines.bytes[spot] where byte == 0x0A { out.append(byte) }
            at = spot.upperBound
        }
        out += lines.bytes[at...]
        return NoteLines(out)
    }

    private static func freshID(_ kind: String) -> String {
        kind + "-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    }
}
