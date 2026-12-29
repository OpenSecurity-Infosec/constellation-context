import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// A made-up vault with one note, handled as the app and an AI would.
private final class HandBench {
    let vault = tempVault()
    var ws: Workspace
    let note: UUID
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    init(_ text: String) throws {
        ws = Workspace(vault: vault)
        guard case .note(let id) = try ws.apply(.createNote(.scratch, text: text)) else { throw WorkspaceError.noSuchNote }
        note = id
        ws.flushAll()
    }

    deinit { try? FileManager.default.removeItem(at: vault.root) }

    var url: URL { ws.store(for: .scratch).fileURL(id: note) ?? vault.scratch }
    func text() throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }
    /// Another program saves the note.
    func put(_ text: String) throws { try Data(text.utf8).write(to: url, options: .atomic) }

    @discardableResult
    func hand(_ line: Int, to agent: String = "helper") throws -> Bool {
        let text = try text().components(separatedBy: "\n")[line]
        guard case .handedLine(.handed(let isNew)) = try ws.apply(.handedLine(.hand(.scratch, note: note, line: line, text: text, to: agent, at: now))) else { return false }
        return isNew
    }

    func take(_ key: String = "k", as agent: String = "helper") throws -> TakenLine? {
        for place in ws.handedLines(for: agent, key: key, at: now) {
            if case .handedLine(.taken(let line))? = try? ws.apply(.handedLine(.take(id: place.id, agent: agent, key: key, at: now))) { return line }
        }
        return nil
    }

    @discardableResult
    func report(
        _ claim: String, _ text: String, _ progress: HandedLineReport.Progress = .done, key: String = "r", as agent: String = "helper",
        saving: AgentEditSaving = .rightAway
    ) throws -> ReportedLine {
        let report = HandedLineReport(claim: claim, agent: agent, label: "Helper", key: key, progress: progress, text: text)
        guard case .handedLine(.reported(let line)) = try ws.apply(.handedLine(.report(report, saving: saving, at: now))) else { throw HandedLineError.couldNotSave }
        return line
    }

    var records: [HandedLine] { HandedLineFiles(vault: vault).all() }
}

private let list = "# Trip\n- [ ] Find a venue\n- [ ] Call the bank\nplain words\n- [x] Pack\n"

@Suite struct HandedLineTests {
    @Test func collidingSlotsAndProvisionalEditsWaitForTheLastEditor() throws {
        let b = try HandBench("# Test")
        let reader = PlanEdits(b.vault)
        let first = try #require(UUID(uuidString: "24324391-0031-4130-8312-888888888888"))
        let second = try #require(UUID(uuidString: "24324391-0031-4130-8312-999999999999"))
        let edits = PlanEdits(b.vault)
        edits.setPending(true, for: first)
        edits.setPending(true, for: second)
        edits.setPending(false, for: first)
        #expect(!reader.isClear(first))
        edits.setPending(false, for: second)
        #expect(reader.isClear(first))
        let edit = b.ws.provisionalEdit(of: b.note)
        try b.ws.apply(.stageText(.scratch, id: b.note, text: "# Changed"))
        b.ws.flushAll()
        withExtendedLifetime(edit) { #expect(!reader.isClear(b.note)) }
    }

    @Test func anUnavailableVaultDoesNotLookReadyAndOpeningItIsRetried() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let writer = PlanEdits(vault), id = UUID()
        #expect(!writer.isClear(id))
        try vault.ensure()
        let reader = PlanEdits(vault)
        try #require(reader.isClear(id))
        writer.setPending(true, for: id)
        #expect(!reader.isClear(id))
        #expect(!reader.isClear(UUID()))
    }

    @Test func everyEditorMustFinishAndAStaleSnapshotCannotPassAfterSave() throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Capacity\n"
        let b = try HandBench(text)
        let reader = Workspace(vault: b.vault)
        let path = try #require(b.vault.relativePath(of: b.url))
        let snapshot = try #require(reader.turnNote(path))
        try #require(reader.planIsCurrent(snapshot))
        try b.ws.apply(.stageText(.scratch, id: b.note, text: text))
        var second: Workspace? = Workspace(vault: b.vault)
        try second?.apply(.stageText(.scratch, id: b.note, text: text))
        b.ws.flushAll()
        #expect(!reader.planIsCurrent(snapshot))
        second = nil
        #expect(reader.planIsCurrent(snapshot))
        try b.ws.apply(.stageText(.scratch, id: b.note, text: text.replacingOccurrences(of: "Capacity", with: "Access")))
        #expect(!reader.planIsCurrent(snapshot))
        b.ws.flushAll()
        #expect(!reader.planIsCurrent(snapshot))
        let current = try #require(reader.turnNote(path))
        #expect(reader.planIsCurrent(current))
    }

    @Test(arguments: [true, false]) func aHeldPlanReplyConflictsAfterStrikeoutAndCanUndoWhenKept(drafts: Bool) throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Draft: Capacity\n  - [ ] Draft: Cost\n"
        let b = try HandBench(text)
        try b.ws.apply(.handedLine(.hand(.scratch, note: b.note, line: 0, text: "- [ ] Plan: Venue", to: "helper", at: b.now, plan: true, drafts: drafts)))
        let id = try #require(b.records.first?.id)
        let take = HandedLineCommand.take(id: id, agent: "helper", key: "plan", at: b.now, plan: true, drafts: drafts)
        guard case .handedLine(.taken(let first)) = try b.ws.apply(.handedLine(take)) else { Issue.record("No plan"); return }
        var report = HandedLineReport(claim: first.claim, agent: "helper", label: "Helper", key: "a", progress: .working, text: "Room for 10")
        report.step = try #require(first.step)
        let reordered = "- [ ] Plan: Venue\n  - [ ] Draft: Cost\n  - [ ] Draft: Capacity\n"
        try b.put(reordered)
        #expect(throws: HandedLineError.lineGone) { try b.ws.apply(.handedLine(.report(report, saving: .hold, at: b.now))) }
        try b.put(text)
        try b.ws.apply(.handedLine(.report(report, saving: .hold, at: b.now)))
        let turn = try #require(b.records.first?.reports.first?.turn)
        let changed = text.replacingOccurrences(of: "Draft: Capacity", with: "~~Draft: Capacity~~")
        let editor = Workspace(vault: b.vault)
        try editor.apply(.stageText(.scratch, id: b.note, text: changed))
        guard case .turn(let pending) = try b.ws.apply(.turn(.keep(turn: turn))) else { Issue.record("No result"); return }
        #expect(pending.notes.first?.outcome == .notSaved)
        #expect(try b.text() == text)
        editor.flushAll()
        for edited in [changed, reordered] {
            try b.put(edited)
            b.ws = Workspace(vault: b.vault)
            guard case .turn(let refused) = try b.ws.apply(.turn(.keep(turn: turn))) else { Issue.record("No result"); return }
            #expect(refused.conflicts.count == 1)
            #expect(try b.text() == edited)
        }
        try b.put(text)
        try b.ws.apply(.turn(.keep(turn: turn)))
        #expect(try b.text().contains("Room for 10"))
        try b.ws.apply(.turn(.undo(turn: turn)))
        #expect(try b.text() == text)
        #expect(throws: HandedLineError.changed) { try b.ws.apply(.handedLine(take)) }
    }

    @Test func interruptedPlanReportIsRecoveredBeforeAnotherAnswer() throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Capacity\n  - [ ] Cost\n"
        let b = try HandBench(text)
        try b.ws.apply(.handedLine(.hand(.scratch, note: b.note, line: 0, text: "- [ ] Plan: Venue", to: "helper", at: b.now, plan: true)))
        let id = try #require(b.records.first?.id)
        let take = HandedLineCommand.take(id: id, agent: "helper", key: "review", at: b.now, plan: true)
        guard case .handedLine(.taken(let first)) = try b.ws.apply(.handedLine(take)) else { Issue.record("No plan"); return }
        var report = HandedLineReport(claim: first.claim, agent: "helper", label: "Helper", key: "a", progress: .working, text: "Room for 10")
        report.step = try #require(first.step)
        try b.ws.apply(.handedLine(.report(report, saving: .rightAway, at: b.now)))
        func interrupt() throws {
            var record = try #require(b.records.first)
            record.reports[0].placed = false
            try HandedLineFiles(vault: b.vault).save(record)
        }
        try interrupt()
        report.key = "b"
        report.text = "Seats 10"
        #expect(throws: HandedLineError.lineGone) { try b.ws.apply(.handedLine(.report(report, saving: .rightAway, at: b.now))) }
        try interrupt()
        guard case .handedLine(.taken(let next)) = try b.ws.apply(.handedLine(take)) else { Issue.record("No plan"); return }
        #expect(next.stepText == "Cost")
        #expect(try b.text() == text + "  - Helper (working): Room for 10\n")
    }

    @Test func exactBaseProtectsTheStepAboveAnUnchangedAnchor() throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Capacity\n  - [ ] Cost\n"
        let b = try HandBench(text)
        let path = try #require(b.vault.relativePath(of: b.url))
        let request = AgentEditRequest(path: path, base: NoteVersion.of(text.utf8), changes: [.init(find: "Cost", replace: "Cost\n  - Answer")], turn: "t-1", agent: "helper")
        let changed = text.replacingOccurrences(of: "Capacity", with: "! Capacity")
        try b.put(changed)
        #expect(throws: AgentEditError.stale(change: 0, passage: nil, version: NoteVersion.of(changed.utf8))) {
            try b.ws.applyAgent(.edit(request, saving: .rightAway), patience: .seconds(1), requireExactBase: true)
        }
        #expect(try b.text() == changed)
    }

    // MARK: Handing over

    @Test func onlyAnOpenCheckboxLineThatIsStillThere() throws {
        let b = try HandBench(list)
        #expect(throws: HandedLineError.notCheckbox) { try b.hand(0) }
        #expect(throws: HandedLineError.notCheckbox) { try b.hand(3) }
        #expect(throws: HandedLineError.ticked) { try b.hand(4) }
        #expect(throws: HandedLineError.changed) {
            try b.ws.apply(.handedLine(.hand(.scratch, note: b.note, line: 2, text: "- [ ] Find a venue", to: "helper", at: b.now)))
        }
        #expect(b.records.isEmpty)
        #expect(try b.hand(1))
        #expect(try !b.hand(1))
        #expect(try b.hand(1, to: "other"))
        #expect(b.records.count == 2)
        #expect(try b.text() == list)
    }

    @Test func aNoteNoAIMaySeeCannotBeHandedOver() throws {
        let b = try HandBench("#private\n- [ ] Secret plan\n")
        #expect(throws: HandedLineError.notShared) { try b.hand(1) }
        guard case .note(let clip) = try b.ws.apply(.captureClip(text: "- [ ] copied")) else { return }
        #expect(throws: HandedLineError.notShared) {
            try b.ws.apply(.handedLine(.hand(.clipboard, note: clip, line: 0, text: "- [ ] copied", to: "helper", at: b.now)))
        }
        #expect(b.records.isEmpty)
    }

    // MARK: Taking

    @Test func thePersonCanRevokeAClaimWithoutChangingTheNote() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let first = try #require(try b.take())
        try b.hand(2)
        let recall = HandedLineCommand.recall(.scratch, note: b.note, line: 1, text: "- [ ] Find a venue", from: "helper", at: b.now)
        try b.ws.apply(.handedLine(recall))
        #expect(throws: HandedLineError.noSuchLine) { try b.report(first.claim, "Late") }
        #expect(try b.take() == nil)
        #expect(try b.take("fresh")?.text == "Call the bank")
        #expect(try b.text() == list)
        #expect(b.records.first(where: { $0.closed != nil })?.base.isEmpty == true)
    }

    @Test func retryCannotMoveToAnotherCheckboxEvenWithAStaleList() throws {
        let b = try HandBench(list)
        try b.hand(1)
        b.now += 1
        try b.hand(2)
        let pending = b.ws.handedLines(for: "helper", key: "k", at: b.now)
        let second = try #require(pending.last)
        #expect(try b.take()?.text == "Find a venue")
        #expect(throws: HandedLineError.noSuchLine) {
            try b.ws.apply(.handedLine(.take(id: second.id, agent: "helper", key: "k", at: b.now)))
        }
        try b.put(list.replacingOccurrences(of: "- [ ] Find a venue\n", with: ""))
        #expect(try b.take() == nil)
        #expect(try b.take("other")?.text == "Call the bank")
    }

    @Test func omittedPassagesPreventHandoff() throws {
        let b = try HandBench(list)
        let hash = NoteVersion.fullHash(list.utf8)
        let companion = "---\nsource: \(b.url.lastPathComponent)\nsource_hash: \(hash)\nleave_out: [p1]\n---\n"
        try Data(companion.utf8).write(to: b.url.appendingPathExtension("md"))
        #expect(throws: HandedLineError.notShared) { try b.hand(1) }
        #expect(b.records.isEmpty)
    }

    @Test func eachAIGetsItsOwnLinesOldestFirstAndARetryTheSame() throws {
        let b = try HandBench(list)
        try b.hand(2)
        b.now += 1
        try b.hand(1)
        #expect(try b.take(as: "other") == nil)
        #expect(try b.take(as: "Helper") == nil)
        let first = try #require(try b.take("a"))
        #expect(first.text == "Call the bank")
        #expect(try b.take("a") == first)
        #expect(try b.take("b")?.text == "Find a venue")
        #expect(try b.take("c") == nil)
        // A new process knows the same.
        b.ws = Workspace(vault: b.vault)
        #expect(try b.take("a") == first)
    }

    @Test func eachVaultHasItsOwn() throws {
        let a = try HandBench(list), b = try HandBench(list)
        try a.hand(1)
        #expect(try b.take() == nil)
        #expect(try a.take() != nil)
    }

    @Test func aSilentSessionLosesTheLine() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let first = try #require(try b.take("a"))
        b.now += HandedLine.patience - 1
        #expect(try b.take("b") == nil)
        try b.report(first.claim, "Looking", .working)
        b.now += HandedLine.patience
        #expect(try b.take("b") == nil)
        b.now += 2
        let second = try #require(try b.take("b"))
        #expect(second.claim != first.claim)
        // The working report inserted a line before the next checkbox.
        let next = try #require(try b.text().components(separatedBy: "\n").firstIndex(of: "- [ ] Call the bank"))
        try b.hand(next)
        #expect(try b.take("a") == nil)
        #expect(throws: HandedLineError.noSuchLine) { try b.report(first.claim, "Late", key: "late") }
    }

    @Test func tickedOrRemovedLinesAreNotGivenOut() throws {
        let b = try HandBench(list)
        try b.hand(1)
        try b.put(list.replacingOccurrences(of: "[ ] Find", with: "[x] Find"))
        #expect(try b.take() == nil)
        try b.put(list.replacingOccurrences(of: "- [ ] Find", with: "Find"))
        #expect(try b.take() == nil)
        try b.put(list.replacingOccurrences(of: "- [ ] Find", with: "Find") + "\nElsewhere\n- [ ] Find a venue\n")
        #expect(try b.take() == nil)
        try b.put(list.replacingOccurrences(of: "- [ ] Find a venue\n", with: ""))
        #expect(try b.take() == nil)
        try b.put(list)
        #expect(try b.take() != nil)
    }

    @Test func aSecretIsBlackedOutAsInTheWholeNote() throws {
        let b = try HandBench("- [ ] Log in with password: hunter2horse9 and look\n")
        try b.hand(0)
        #expect(!String(decoding: b.records[0].base, as: UTF8.self).contains("hunter2horse9"))
        let taken = try #require(try b.take())
        #expect(!taken.text.contains("hunter2horse9"))
        #expect(taken.text.contains(BlackOut.mark))
        #expect(try b.report(taken.claim, "Looked").state == .saved)
        #expect(b.records[0].given.isEmpty && b.records[0].base.isEmpty)
        #expect(try b.take()?.text == "")
        #expect(try b.text() == "- [ ] Log in with password: hunter2horse9 and look\n  - Helper: Looked\n")
    }

    @Test func passwordsCannotBeUsedToDistinguishCheckboxes() throws {
        let first = "- [ ] Log in with password: hunter2horse9 and look\n"
        let second = "- [ ] Log in with password: hunter3horse8 and look\n"
        let b = try HandBench("# Home\n" + first + "# Work\n" + second)
        #expect(throws: HandedLineError.notShared) { try b.hand(1) }
        try b.put("# Home\n" + first)
        try b.hand(1)
        let taken = try #require(try b.take())
        let swapped = "# Home\n" + second + "# Work\n" + first
        try b.put(swapped)
        #expect(try b.take() == nil)
        #expect(throws: HandedLineError.lineGone) { try b.report(taken.claim, "Yes") }
        #expect(try b.text() == swapped)
    }

    @Test func progressDoesNotArchivePasswordsFromOtherLines() throws {
        let b = try HandBench("password: hunter2horse9\n- [ ] Call the bank\n")
        try b.hand(1)
        let taken = try #require(try b.take())
        #expect(taken.text == "Call the bank")
        try b.report(taken.claim, "Calling", .working, key: "progress")
        #expect(!String(decoding: b.records[0].base, as: UTF8.self).contains("hunter2horse9"))
        #expect(try b.report(taken.claim, "Done").state == .saved)
        #expect(try b.text() == "password: hunter2horse9\n- [ ] Call the bank\n  - Helper (working): Calling\n  - Helper: Done\n")
    }

    // MARK: Reporting

    @Test func progressAndAnswerGoBelowTheLineAndNothingElseChanges() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        #expect(try b.report(claim, "Looking", .working, key: "1") == ReportedLine(path: b.records[0].path, state: .saved, reworded: nil, isFinished: false))
        #expect(try b.report(claim, "The old mill\n\nIt has parking.", key: "2").isFinished)
        #expect(try b.text() == list.replacingOccurrences(of: "venue\n", with: """
        venue
          - Helper (working): Looking
          - Helper: The old mill

            It has parking.

        """))
        #expect(throws: HandedLineError.finished) { try b.report(claim, "More", key: "3") }
        #expect(try b.take()?.isFinished == true)
        #expect(try b.hand(1))
    }

    @Test func aRetryWritesOnce() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        let first = try b.report(claim, "Yes"), text = try b.text()
        b.ws = Workspace(vault: b.vault)
        #expect(try b.report(claim, "Yes") == first)
        #expect(try b.text() == text)
        #expect(throws: HandedLineError.keyUsed) { try b.report(claim, "No") }
        #expect(throws: HandedLineError.keyUsed) { try b.report(claim, "Yes", .stopped) }
    }

    /// The process dies after the note was written and before that was noted.
    @Test(arguments: [AgentEditSaving.rightAway, .hold])
    func aRetryAfterACrashWritesOnce(saving: AgentEditSaving) throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        try b.report(claim, "Yes", saving: saving)
        let text = try b.text()
        var line = b.records[0]
        line.reports[0].placed = false
        (line.closed, line.base, line.line) = (nil, Data(list.utf8), 1)
        try HandedLineFiles(vault: b.vault).save(line)
        #expect(try b.report(claim, "Yes", saving: saving).isFinished)
        #expect(try b.text() == text)
        #expect(b.ws.agentTurns().turns.count == 1)
    }

    /// It dies between the turn's record and the note.
    @Test func aRetryAfterACrashBeforeTheNoteWritesIt() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        try b.report(claim, "Yes")
        let text = try b.text()
        try b.put(list)
        var line = b.records[0]
        line.reports[0].placed = false
        (line.closed, line.base, line.line) = (nil, Data(list.utf8), 1)
        try HandedLineFiles(vault: b.vault).save(line)
        #expect(try b.report(claim, "Yes").state == .saved)
        #expect(try b.text() == text)
        #expect(b.ws.agentTurns().turns.flatMap(\.waiting).isEmpty)
    }

    @Test func suggestionsWaitAndAnAnswerReplacesProgress() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        #expect(try b.report(claim, "Looking", .working, key: "1", saving: .hold).state == .waiting)
        #expect(try b.report(claim, "The old mill", key: "2", saving: .hold).state == .waiting)
        #expect(try b.text() == list)
        let waiting = b.ws.agentTurns().turns.filter { !$0.waiting.isEmpty }
        #expect(waiting.count == 1)
        // The person goes on writing, ticks the line and keeps the answer.
        try b.put("Hello\n" + list.replacingOccurrences(of: "[ ] Find", with: "[x] Find"))
        guard case .turn(let report) = try b.ws.apply(.turn(.keep(turn: try #require(waiting.first).id))) else { return }
        #expect(report.conflicts.isEmpty)
        #expect(try b.text() == "Hello\n" + list.replacingOccurrences(of: "[ ] Find a venue\n", with: "[x] Find a venue\n  - Helper: The old mill\n"))
        #expect(try b.report(claim, "Looking", .working, key: "1", saving: .hold).state == .withdrawn)
    }

    @Test func whatThePersonDidMeanwhileStays() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        // Moved, indented, ticked, with a note of their own, and still unsaved typing.
        let theirs = "# Trip\n- [ ] Call the bank, now\nplain words, more\n  - [x] Find a venue\n    - near the sea\n- [x] Pack\n"
        try b.ws.apply(.stageText(.scratch, id: b.note, text: theirs))
        #expect(try b.report(claim, "The old mill").reworded == nil)
        #expect(try b.text() == theirs.replacingOccurrences(of: "near the sea\n", with: "near the sea\n    - Helper: The old mill\n"))
    }

    @Test func aRewordedLineIsAnsweredAndTheAIIsTold() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        try b.put(list.replacingOccurrences(of: "a venue", with: "a venue for twenty"))
        #expect(try b.report(claim, "Yes").reworded == "Find a venue for twenty")
    }

    @Test func swappingProseAndCheckboxCannotMoveTheClaim() throws {
        let home = "# Home\n- [ ] Call the bank\n# Work\nCall the bank\n"
        let work = "# Home\nCall the bank\n# Work\n- [ ] Call the bank\n"
        let b = try HandBench(home)
        try b.hand(1)
        try b.put(work)
        #expect(try b.take() == nil)
        try b.put(home)
        let claim = try #require(try b.take()).claim
        try b.put(work)
        #expect(try b.take() == nil)
        #expect(throws: HandedLineError.lineGone) { try b.report(claim, "Done") }
        #expect(try b.text() == work)
    }

    @Test func aLineThatIsGoneOrDoubledStopsTheAnswer() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        for now in ["# Trip\n- [ ] Call the bank\n", list.replacingOccurrences(of: "- [ ] Find", with: "Find"),
                    list.replacingOccurrences(of: "- [ ] Find", with: "Find") + "\nElsewhere\n- [ ] Find a venue\n",
                    list.replacingOccurrences(of: "- [ ] Find a venue\n", with: "- [ ] Find a venue\n- [ ] Find a venue\n")] {
            try b.put(now)
            #expect(throws: HandedLineError.lineGone) { try b.report(claim, "Yes") }
            #expect(try b.text() == now)
        }
        // Undone by the person: the same key works.
        try b.put(list)
        #expect(try b.report(claim, "Yes").state == .saved)
    }

    @Test func aRenamedNoteIsFollowedAndATrashedOneIsGone() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        try b.ws.apply(.renameNote(.scratch, id: b.note, name: "Other name"))
        #expect(try b.report(claim, "One", .working, key: "1").path == "Scratch/Other name.md")
        try b.ws.apply(.trash(.scratch, id: b.note))
        #expect(throws: HandedLineError.noSuchLine) { try b.report(claim, "Two", key: "2") }
        #expect(try b.take() == nil)
        try b.ws.apply(.restore(.scratch, id: b.note))
        #expect(try b.report(claim, "Two", key: "2").state == .saved)
    }

    @Test func aNoteThatTurnsPrivateIsAsIfItNeverWas() throws {
        let b = try HandBench(list)
        try b.hand(1)
        try b.hand(2)
        let claim = try #require(try b.take("a")).claim
        try b.put("#private\n" + list)
        #expect(throws: HandedLineError.noSuchLine) { try b.report(claim, "Yes") }
        #expect(throws: HandedLineError.noSuchLine) { try b.report("w-nothing", "Yes") }
        #expect(try b.take("a") == nil)
        #expect(try b.take("b") == nil)
        #expect(try b.text() == "#private\n" + list)
        try b.put(list)
        #expect(try b.report(claim, "Yes").state == .saved)
    }

    @Test func aLockedNoteIsLeftAlone() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: b.url.path)
        #expect(throws: AgentEditError.readOnly) { try b.report(claim, "Yes") }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: b.url.path)
        #expect(try b.report(claim, "Yes").state == .saved)
        #expect(try b.text() == list.replacingOccurrences(of: "venue\n", with: "venue\n  - Helper: Yes\n"))
    }

    @Test func thePersonCanTakeAnAnswerBackAndARetryLeavesItOut() throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        try b.report(claim, "Yes")
        try b.ws.apply(.turn(.undo(turn: try #require(b.ws.agentTurns().turns.first).id)))
        #expect(try b.text() == list)
        #expect(try b.report(claim, "Yes").state == .withdrawn)
        #expect(try b.text() == list)
    }

    @Test(arguments: ["", " \n", "a\u{0}b", "see [blacked out]", String(repeating: "a", count: HandedLineReport.maxCharacters + 1)])
    func textThatCannotGoInANoteIsRefused(text: String) throws {
        let b = try HandBench(list)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        #expect(throws: HandedLineError.badText) { try b.report(claim, text) }
        #expect(try b.text() == list)
    }

    @Test func aDamagedRecordIsLeftOut() throws {
        let b = try HandBench(list)
        try b.hand(1)
        try Data("{".utf8).write(to: b.vault.state.appendingPathComponent("handed/h-1.json"))
        #expect(try b.take() != nil)
    }

    @Test func finishedOnesGoAfterAMonth() throws {
        let b = try HandBench(list)
        try b.hand(1)
        try b.report(try #require(try b.take()).claim, "Yes")
        #expect(b.records.map(\.base) == [Data()])
        b.now += HandedLine.lifetime + 1
        try b.hand(try b.text().components(separatedBy: "\n").firstIndex(of: "- [ ] Call the bank") ?? 0)
        #expect(b.records.count == 1)
    }

    // MARK: Naming the place

    @Test(arguments: [
        "- [ ] a", "- [ ] a\n- [ ] a\n- [ ] a\n", "a\r\na\r\na", "e\u{301}\ne\n", "password: hunter2horse9\nplain\n",
        "  x", "\n\nx\n\n",
    ])
    func anInsertionIsTheSameAsAnEdit(text: String) throws {
        let bytes = Array(text.utf8)
        let secrets = BlackOut.cover(text).spots.map(\.source)
        for line in NoteLines(bytes).lines where !line.isBlank {
            let at = line.range.upperBound
            let change = try #require(HandedLineChange.make(adding: "\n  - X", at: at, in: bytes))
            let request = AgentEditRequest(path: "Scratch/a.md", base: NoteVersion.of(bytes), changes: [change], turn: "t", agent: "a")
            let range = try #require(try request.place(in: bytes).first)
            #expect(!secrets.contains { $0.overlaps(range) })
            let out = Array(bytes[..<range.lowerBound]) + Array(change.replace.utf8) + Array(bytes[range.upperBound...])
            #expect(out == Array(bytes[..<at]) + Array("\n  - X".utf8) + Array(bytes[at...]))
        }
    }

    @Test func nothingIsWrittenWhereOnlyASecretMarksThePlace() throws {
        let text = "plain\n- [ ] use password: hunter2horse9\n"
        let b = try HandBench(text)
        try b.hand(1)
        let claim = try #require(try b.take()).claim
        #expect(throws: HandedLineError.besideSecret) { try b.report(claim, "Yes") }
        #expect(try b.text() == text)
        #expect(b.ws.agentTurns().turns.isEmpty)
    }

    /// Random edits by the person between reports: every line of theirs is
    /// there afterwards, in order, and the answers are below the right line.
    @Test func theirWordsAlwaysStay() throws {
        var random = Seeded(state: 7)
        for _ in 0..<40 {
            let b = try HandBench("Top\n- [ ] one task\n- [ ] the handed line\n- [ ] one task\nEnd\n")
            try b.hand(2)
            let claim = try #require(try b.take()).claim
            for n in 0..<3 {
                var lines = try b.text().components(separatedBy: "\n")
                for _ in 0..<Int.random(in: 0...3, using: &random) {
                    switch Int.random(in: 0..<3, using: &random) {
                    case 0: lines.insert("words \(Int.random(in: 0..<9999, using: &random))", at: 0)
                    case 1: lines.append("- [ ] one task")
                    default: lines = lines.map { $0.replacingOccurrences(of: "[ ] the handed", with: "[x] the handed") }
                    }
                }
                try b.put(lines.joined(separator: "\n"))
                try b.report(claim, "answer \(n)", .working, key: "\(n)")
                var after = try b.text().components(separatedBy: "\n")
                let at = try #require(after.firstIndex { $0.hasSuffix("the handed line") })
                #expect(after[at + 1 + n] == "  - Helper (working): answer \(n)")
                after.remove(at: at + 1 + n)
                #expect(after == lines)
            }
        }
    }
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
