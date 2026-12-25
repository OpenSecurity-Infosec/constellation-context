import AppKit
@testable import ContextStore
@testable import ContextApp
import ContextVault
import Foundation
import SwiftUI
import Testing

/// A temp vault with notes written straight to disk, and an AI that asks
/// for edits through `Workspace.apply(.agent(…))`, as the engine's own
/// tests do. Made-up sample content only.
@MainActor
final class AIHistoryBench {
    let vault: BaseVault
    let ws: Workspace

    init() {
        vault = BaseVault(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-ai-history-\(UUID().uuidString)", isDirectory: true))
        ws = Workspace(vault: vault)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: vault.root)
    }

    func put(_ text: String, at path: String) throws {
        let url = vault.url(forRelativePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func text(_ path: String) throws -> String {
        String(decoding: try Data(contentsOf: vault.url(forRelativePath: path)), as: UTF8.self)
    }

    func hand(_ old: String, _ new: String, at path: String) throws {
        let now = try text(path)
        #expect(now.contains(old))
        try put(now.replacingOccurrences(of: old, with: new), at: path)
    }

    @discardableResult
    func edit(
        _ changes: [(String, String)], at path: String,
        turn: String = "t-1", saving: AgentEditSaving = .hold, asked: String? = "tidy the sample notes"
    ) throws -> AgentReply {
        let version = NoteVersion.of(try Data(contentsOf: vault.url(forRelativePath: path)))
        guard case .agent(let reply) = try ws.apply(.agent(.edit(
            AgentEditRequest(
                path: path, base: version,
                changes: changes.map { AgentReplacement(find: $0.0, replace: $0.1, why: "sample reason") },
                turn: turn, agent: "sample-ai", asked: asked
            ), saving: saving
        ))) else { throw AIHistoryBenchError.unexpected }
        return reply
    }

    func turn(_ id: String) -> AgentTurn? { try? ws.agentTurn(id) }

    func model(openNote: @escaping (String) -> Bool = { _ in false }) -> AIHistoryModel {
        AIHistoryModel(workspace: ws, openNote: openNote)
    }

    /// The reset-link note with an AI change held over it and the same
    /// words edited by hand since — the conflict in its smallest form.
    func conflictNote() throws {
        try put("The reset link never expires. It also works on phones.\n", at: "Scratch/Findings.md")
        try edit([("never expires", "lasts for days")], at: "Scratch/Findings.md")
        try hand("never expires", "works for days", at: "Scratch/Findings.md")
    }
}

enum AIHistoryBenchError: Error { case unexpected }

@MainActor
@Suite(.serialized) struct AIHistoryTests {
    /// An action refreshes on its own; settle runs two refreshes so the
    /// model's rows are the disk's, whatever order they landed in.
    func settled(_ model: AIHistoryModel) async {
        await model.refresh()
        await model.refresh()
    }

    @Test func undoSevenNoteTaggingTurnKeepsHandEditsElsewhere() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        for i in 1...7 {
            let path = "Scratch/Note \(i).md"
            try b.put("Sample note \(i)\n\nbody \(i) here.\n", at: path)
            try b.edit([("body \(i) here", "body \(i) #sampletag here")], at: path, turn: "t-tag")
        }
        let model = b.model()
        await model.refresh()
        #expect(model.rows.count == 1)
        #expect(model.selectedRow?.stateText == "Waiting for you")
        #expect(model.selectedRow?.noteCount == 7)

        model.keepAll()
        #expect(model.status == "7 notes saved.")
        for i in 1...7 {
            #expect(try b.text("Scratch/Note \(i).md").contains("#sampletag"))
        }

        // Two notes edited by hand, in a passage the AI did not touch.
        for i in [2, 3] {
            try b.hand("here.", "here, edited by hand.", at: "Scratch/Note \(i).md")
        }

        await settled(model)
        model.undoTurn()
        #expect(model.status == "7 notes saved.")
        await settled(model)
        for i in 1...7 {
            let text = try b.text("Scratch/Note \(i).md")
            #expect(!text.contains("#sampletag"), "note \(i) still tagged")
            #expect(text.contains("body \(i) here"))
        }
        for i in [2, 3] {
            #expect(try b.text("Scratch/Note \(i).md").contains("edited by hand"))
        }
        #expect(model.selectedRow?.stateText == "Undone")
    }

    @Test func keepOneChangeOfThreeLeavesTheOtherTwoWaiting() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo charlie delta\n", at: "Scratch/Note.md")
        let reply = try b.edit(
            [("alpha", "ALPHA"), ("bravo", "BRAVO"), ("charlie", "CHARLIE")],
            at: "Scratch/Note.md"
        )
        let model = b.model()
        await model.refresh()

        model.keepChange(reply.added[1])
        #expect(model.status == "1 note saved.")
        #expect(try b.text("Scratch/Note.md") == "alpha BRAVO charlie delta\n")

        await settled(model)
        let turn = try #require(b.turn("t-1"))
        #expect(turn.waiting.map(\.id) == [reply.added[0], reply.added[2]])
        #expect(model.selectedRow?.stateText == "2 waiting, 1 kept")
    }

    @Test func dropAllLeavesTheNoteAlone() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/Note.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Note.md")
        let model = b.model()
        await model.refresh()

        model.dropAll()
        #expect(model.status == "1 waiting change was dropped. Your notes didn't change.")
        #expect(try b.text("Scratch/Note.md") == "alpha bravo\n")
        await settled(model)
        #expect(model.selectedRow?.stateText == "Dropped")
    }

    @Test func conflictChangesNothingUntilAnsweredKeepMine() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.conflictNote()
        let model = b.model()
        await model.refresh()

        model.keepAll()
        #expect(model.status?.contains("needs your choice") == true)
        await settled(model)
        #expect(try b.text("Scratch/Findings.md")
            == "The reset link works for days. It also works on phones.\n")
        let conflict = try #require(model.conflicts.first)
        #expect(!conflict.differences.isEmpty)
        #expect(conflict.current.contains("works for days"))
        #expect(conflict.other.contains("lasts for days"))

        model.settle(conflict, choice: .current)
        #expect(try b.text("Scratch/Findings.md")
            == "The reset link works for days. It also works on phones.\n")
        await settled(model)
        #expect(b.turn("t-1")?.waiting.isEmpty == true)
        #expect(model.conflicts.isEmpty)
    }

    @Test func conflictUseTheOtherWritesTheOtherBytes() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.conflictNote()
        let model = b.model()
        await model.refresh()

        model.keepAll()
        await settled(model)
        let conflict = try #require(model.conflicts.first)
        model.settle(conflict, choice: .other)
        #expect(try b.text("Scratch/Findings.md")
            == "The reset link lasts for days. It also works on phones.\n")
        await settled(model)
        #expect(b.turn("t-1")?.waiting.isEmpty == true)
        #expect(b.turn("t-1")?.canUndo == true)
    }

    @Test func settleWithMovedOnNoteShowsTheFreshConflict() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.conflictNote()
        let model = b.model()
        await model.refresh()
        model.keepAll()
        await settled(model)
        let stale = try #require(model.conflicts.first)

        try b.hand("works for days", "works for weeks", at: "Scratch/Findings.md")
        model.settle(stale, choice: .other)
        #expect(try b.text("Scratch/Findings.md")
            == "The reset link works for weeks. It also works on phones.\n")
        let fresh = try #require(model.conflicts.first)
        #expect(fresh.version != stale.version)
        #expect(fresh.current.contains("works for weeks"))
        #expect(model.status?.contains("needs your choice") == true)
    }

    @Test func undoConflictChangesNothingUntilAnswered() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("The reset link never expires. It also works on phones.\n", at: "Scratch/Findings.md")
        try b.edit([("never expires", "lasts for days")], at: "Scratch/Findings.md", saving: .rightAway)
        try b.hand("lasts for days", "lasts for weeks", at: "Scratch/Findings.md")
        let model = b.model()
        await model.refresh()

        model.undoTurn()
        await settled(model)
        #expect(try b.text("Scratch/Findings.md")
            == "The reset link lasts for weeks. It also works on phones.\n")
        let conflict = try #require(model.conflicts.first)
        #expect(!conflict.differences.isEmpty)
        #expect(conflict.current.contains("lasts for weeks"))
        #expect(conflict.other.contains("never expires"))

        model.settle(conflict, choice: .other)
        #expect(try b.text("Scratch/Findings.md")
            == "The reset link never expires. It also works on phones.\n")
    }

    @Test func damagedRecordIsListedWithNothingToPress() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/Note.md")
        let folder = b.vault.state.appendingPathComponent("turns", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a turn record".utf8).write(to: folder.appendingPathComponent("t-bad.json"))

        let model = b.model()
        await model.refresh()
        let row = try #require(model.rows.first { $0.id == "t-bad" })
        #expect(row.isDamaged)
        #expect(row.headline == "Can't be read")
        #expect(row.stateText == "Can't be read")

        model.select("t-bad")
        #expect(model.selectedIsDamaged)
        #expect(model.selectedTurn == nil)
        model.keepAll()
        model.dropAll()
        model.undoTurn()
        #expect(model.status == nil)
        #expect(try b.text("Scratch/Note.md") == "alpha\n")
    }

    @Test func missingNoteIsSaidPlainlyAndChangesNothing() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/Gone.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Gone.md")
        try FileManager.default.removeItem(at: b.vault.url(forRelativePath: "Scratch/Gone.md"))
        let model = b.model()
        await model.refresh()

        model.keepAll()
        #expect(model.status?.contains("Gone") == true)
        #expect(model.status?.contains("missing") == true)
        await settled(model)
        #expect(b.turn("t-1")?.waiting.count == 1)
    }

    @Test func lockedNoteIsSaidPlainlyAndChangesNothing() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/Locked.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Locked.md")
        let url = b.vault.url(forRelativePath: "Scratch/Locked.md")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let model = b.model()
        await model.refresh()

        model.keepAll()
        #expect(model.status?.contains("locked") == true)
        #expect(try b.text("Scratch/Locked.md") == "alpha bravo\n")
        await settled(model)
        #expect(b.turn("t-1")?.waiting.count == 1)
    }

    @Test func turnFromAnotherProcessAppearsAfterRefresh() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/Note.md")
        let model = b.model()
        await model.refresh()
        #expect(model.isEmpty)

        // A second Workspace on the same vault, as contextctl would be.
        let other = Workspace(vault: b.vault)
        let version = NoteVersion.of(try Data(contentsOf: b.vault.url(forRelativePath: "Scratch/Note.md")))
        _ = try other.apply(.agent(.edit(
            AgentEditRequest(
                path: "Scratch/Note.md", base: version,
                changes: [AgentReplacement(find: "alpha", replace: "ALPHA", why: "sample")],
                turn: "t-other", agent: "other-ai", asked: "tidy it"
            ), saving: .hold
        )))

        await model.refresh()
        #expect(model.rows.map(\.id) == ["t-other"])
        #expect(model.selectedTurn?.agent == "other-ai")
    }

    @Test func arrowsMoveThroughChangesAndReturnOpensTheNote() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo charlie\n", at: "Scratch/Note.md")
        try b.edit([("alpha", "ALPHA"), ("bravo", "BRAVO")], at: "Scratch/Note.md")
        var opened: [String] = []
        let model = b.model(openNote: { path in opened.append(path); return true })
        await model.refresh()

        #expect(model.selectedChangeKey == nil)
        model.moveChange(by: 1)
        let first = try #require(model.selectedChangeKey)
        model.moveChange(by: 1)
        #expect(model.selectedChangeKey != first)
        model.moveChange(by: 1)
        #expect(model.selectedChangeKey != first)
        model.moveChange(by: -1)
        #expect(model.selectedChangeKey == first)

        #expect(model.openSelectedChange())
        #expect(opened == ["Scratch/Note.md"])
    }

    @Test func missingNoteOnOpenSaysSoQuietly() throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        let model = b.model(openNote: { _ in false })
        #expect(!model.openNote(at: "Scratch/Gone.md"))
        #expect(model.status == "That note isn't in Context anymore.")
    }

    @Test func emptyOneAndTwoThousandRows() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        let empty = b.model()
        await empty.refresh()
        #expect(empty.isEmpty)
        #expect(empty.selectedID == nil)

        try b.put("alpha\n", at: "Scratch/Note.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Note.md")
        let real = b.ws.agentTurns()
        #expect(real.turns.count == 1)
        let big = AgentTurnList(
            turns: real.turns,
            damaged: (0..<2000).map { "damaged-\($0)" }
        )
        let model = AIHistoryModel(workspace: b.ws, loadList: { _ in big })
        await model.refresh()
        #expect(model.rows.count == 2001)
        #expect(model.rows.first?.id == "t-1")
        #expect(model.sections.last?.rows.count == 2000)
        #expect(model.sections.last?.title == "Can't be read")
    }

    @Test func wordsForBusyNotSavedAndLongPassages() {
        #expect(AIHistoryModel.errorLine(.busy).contains("busy"))
        #expect(AIHistoryModel.errorLine(.couldNotSave).contains("couldn't be saved"))
        #expect(AIHistoryModel.errorLine(.noSuchTurn).contains("isn't there anymore"))

        let long = String(repeating: "word ", count: 100)
        let cut = AIHistoryModel.preview(long, expanded: false)
        #expect(cut.truncated)
        #expect(cut.text.hasSuffix("…"))
        #expect(cut.text.count == 241)
        let all = AIHistoryModel.preview(long, expanded: true)
        #expect(!all.truncated)
        #expect(all.text == long)
        #expect(AIHistoryModel.noteName("Scratch/Some Note.md") == "Some Note")

        // A conflict's differing fragment widened to its line.
        let whole = "first line\nThe reset link works for days. It also works on phones.\nlast line\n"
        let current = AIHistoryModel.contextualPassage(whole: whole, needle: "works", range: nil)
        #expect(current == "The reset link works for days. It also works on phones.")
        #expect(AIHistoryModel.contextualPassage(whole: whole, needle: "", range: nil).isEmpty)
    }

    @Test func keepAllSendsOnlyTheShownIDs() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo charlie\n", at: "Scratch/Note.md")
        let reply = try b.edit([("alpha", "ALPHA"), ("bravo", "BRAVO")], at: "Scratch/Note.md")
        let model = b.model()
        await model.refresh()

        model.keepAll()
        #expect(model.lastSentCommand == .keep(turn: "t-1", changes: Set(reply.added)))
        #expect(model.isBusy, "buttons stay off from the press until the reread")

        // A change arriving after the press was never shown.
        try b.edit([("charlie", "CHARLIE")], at: "Scratch/Note.md")
        await settled(model)
        #expect(!model.isBusy)
        #expect(b.turn("t-1")?.waiting.count == 1)
        #expect(try b.text("Scratch/Note.md") == "ALPHA BRAVO charlie\n")

        let shown = Set(b.turn("t-1")?.waiting.map(\.id) ?? [])
        model.dropAll()
        #expect(model.lastSentCommand == .drop(turn: "t-1", changes: shown))
    }

    @Test func secondPressWhileBusyNeverActsOnAnotherEntry() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/Note.md")
        let reply = try b.edit([("alpha", "ALPHA"), ("bravo", "BRAVO")], at: "Scratch/Note.md")
        let model = b.model()
        await model.refresh()

        model.keepChange(reply.added[0])
        model.keepChange(reply.added[1])
        #expect(try b.text("Scratch/Note.md") == "ALPHA bravo\n")
        await settled(model)
        #expect(b.turn("t-1")?.waiting.map(\.id) == [reply.added[1]])
    }

    @Test func vanishingPickedEntrySelectsNothing() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.put("bravo\n", at: "Scratch/B.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md", turn: "t-1")
        try b.edit([("bravo", "BRAVO")], at: "Scratch/B.md", turn: "t-2")
        let model = b.model()
        await model.refresh()
        let picked = try #require(model.rows.last?.id)
        model.select(picked)
        try FileManager.default.removeItem(at: b.vault.state.appendingPathComponent("turns/\(picked).json"))
        await settled(model)
        #expect(model.selectedID == nil)
        #expect(model.rows.count == 1)
    }

    @Test func lateSelectionIsNotPulledAwayByARunningRefresh() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.put("bravo\n", at: "Scratch/B.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md", turn: "t-1")
        try b.edit([("bravo", "BRAVO")], at: "Scratch/B.md", turn: "t-2")
        let model = AIHistoryModel(workspace: b.ws, loadList: { ws in
            Thread.sleep(forTimeInterval: 0.3)
            return ws.agentTurns()
        })
        let running = Task { await model.refresh() }
        model.select("t-1")
        await running.value
        #expect(model.selectedID == "t-1")
    }

    @Test func beforeAndAfterChangeRunOnSuccessAndFailure() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/Note.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Note.md")
        final class Counter { var value = 0 }
        let before = Counter(), after = Counter()
        let model = AIHistoryModel(
            workspace: b.ws,
            beforeChange: { before.value += 1 },
            afterChange: { after.value += 1 }
        )
        await model.refresh()
        model.keepAll()
        #expect(before.value == 1)
        #expect(after.value == 1)
        await settled(model)
        model.dropChange(999)
        #expect(before.value == 2)
        #expect(after.value == 2, "afterChange runs also when the command fails")
        #expect(model.status?.contains("isn't waiting anymore") == true)
    }

    @Test func workspaceClosureFollowsAVaultSwitch() async throws {
        let b1 = AIHistoryBench()
        let b2 = AIHistoryBench()
        defer { b1.cleanup(); b2.cleanup() }
        try b1.put("alpha\n", at: "Scratch/A.md")
        try b2.put("bravo\n", at: "Scratch/B.md")
        try b2.edit([("bravo", "BRAVO")], at: "Scratch/B.md", turn: "t-two")
        var current = b1.ws
        let model = AIHistoryModel(workspaceProvider: { current })
        await model.refresh()
        #expect(model.rows.isEmpty)
        current = b2.ws
        await model.refresh()
        #expect(model.rows.map(\.id) == ["t-two"])
        model.keepAll()
        #expect(try b2.text("Scratch/B.md") == "BRAVO\n")
        current = b1.ws
        model.undoTurn()
        #expect(try b2.text("Scratch/B.md") == "BRAVO\n", "the switched-away vault is untouched")
    }

    @Test func undoOneNoteThroughTheModel() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        for (name, word) in [("A", "alpha"), ("B", "bravo")] {
            try b.put("\(word) body\n", at: "Scratch/\(name).md")
            try b.edit([(word, word.uppercased())], at: "Scratch/\(name).md")
        }
        let model = b.model()
        await model.refresh()
        model.keepAll()
        await settled(model)
        model.undoNote("Scratch/A.md")
        #expect(model.lastSentCommand == .undo(turn: "t-1", paths: ["Scratch/A.md"]))
        #expect(try b.text("Scratch/A.md") == "alpha body\n")
        #expect(try b.text("Scratch/B.md") == "BRAVO body\n")
    }

    @Test func answeringOneConflictLeavesTheOthers() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha one here\n", at: "Scratch/A.md")
        try b.put("bravo two here\n", at: "Scratch/B.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md")
        try b.edit([("bravo", "BRAVO")], at: "Scratch/B.md")
        try b.hand("alpha", "a1pha", at: "Scratch/A.md")
        try b.hand("bravo", "brav0", at: "Scratch/B.md")
        let model = b.model()
        await model.refresh()
        model.keepAll()
        await settled(model)
        #expect(model.conflicts.count == 2)
        let first = try #require(model.conflicts.first)
        model.settle(first, choice: .current)
        await settled(model)
        #expect(model.conflicts.map(\.path) == ["Scratch/B.md"])
        #expect(try b.text("Scratch/A.md") == "a1pha one here\n")
        #expect(try b.text("Scratch/B.md") == "brav0 two here\n")
    }

    @Test func emptySentenceWaitsForAFinishedRead() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        let model = b.model()
        #expect(!model.hasLoaded)
        #expect(!model.isEmpty)
        await model.refresh()
        #expect(model.hasLoaded)
        #expect(model.showsEmptyState)
    }

    @Test func statusLinesAreTrueForEveryOutcomeAndMix() {
        func note(_ path: String, _ outcome: TurnOutcome, dropped: [Int] = []) -> TurnReport.Note {
            .init(path: path, outcome: outcome, dropped: dropped)
        }
        let conflict = TurnConflict(
            turn: "t-1", path: "Scratch/X.md", action: .undo, version: "v",
            current: "mine\n", other: "other\n"
        )
        // Saved only (an undo answered with "Use the other" lands here).
        #expect(AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/X.md", .saved(version: "v"))])) == "1 note saved.")
        // Unchanged with dropped waiting changes (a "Keep mine" settle).
        let dropped = AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/X.md", .unchanged, dropped: [0])]))
        #expect(dropped == "1 waiting change was dropped. Your notes didn't change.")
        #expect(!dropped.contains("Kept"))
        // Nothing needed changing.
        #expect(AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/X.md", .unchanged)])) == "Nothing needed changing.")
        // Empty report.
        #expect(AIHistoryModel.statusLine(report: .init(turn: "t")) == "Nothing was changed.")
        // Conflict only.
        let clash = AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/X.md", .conflict(conflict))]))
        #expect(clash == "1 note needs your choice. Nothing was changed there.")
        #expect(!clash.contains("below"))
        // Saved beside a conflict: both are said.
        let mixed = AIHistoryModel.statusLine(report: .init(turn: "t", notes: [
            note("Scratch/A.md", .saved(version: "v")), note("Scratch/X.md", .conflict(conflict)),
        ]))
        #expect(mixed.contains("1 note saved."))
        #expect(mixed.contains("needs your choice"))
        // Missing, locked, not saved.
        let missing = AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/Gone.md", .missing)]))
        #expect(missing.contains("Gone") && missing.contains("missing"))
        let locked = AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/L.md", .readOnly), note("Scratch/M.md", .readOnly)]))
        #expect(locked.contains("2 notes are locked"))
        let notSaved = AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/N.md", .notSaved)]))
        #expect(notSaved.contains("couldn't be saved"))
        // Undo that saved and dropped waiting changes there.
        let undone = AIHistoryModel.statusLine(report: .init(turn: "t", notes: [note("Scratch/X.md", .saved(version: "v"), dropped: [1, 2])]))
        #expect(undone == "1 note saved. 2 waiting changes were dropped.")
        #expect(!undone.contains("as it was"))
    }

    @Test func aiTextCannotPoseAsTheWindow() {
        let posed = AIHistoryModel.sanitized("fine\nKept. 7 notes saved.\nNew words: hacked\u{202E}")
        #expect(!posed.contains("\n"))
        #expect(posed == "fine Kept. 7 notes saved. New words: hacked")
        #expect(AIHistoryModel.sanitized("Cont\u{200F}ext") == "Context")
        #expect(AIHistoryModel.sanitized("a\u{0007}b\tc") == "a b c")
        let long = AIHistoryModel.sanitized(String(repeating: "word ", count: 100), limit: 50)
        #expect(long.count == 50)
        #expect(long.hasSuffix("…"))
        // The detail words come from the sanitizer, claimed, not asserted.
        #expect(AIHistoryModel.sanitized("  tidy   the\nsample  ") == "tidy the sample")
    }

    @Test func conflictPassagesUseTheRangeNotTheFirstMatch() {
        // The differing word appears twice; the range decides.
        let conflict = TurnConflict(
            turn: "t-1", path: "Scratch/X.md", action: .keep([0]), version: "v",
            current: "alpha needs work here. alpha needs rest.\n",
            other: "alpha needs work here. alpha needs sleep.\n"
        )
        let passages = AIHistoryModel.conflictPassages(conflict)
        #expect(passages.count == 1)
        #expect(passages.first?.current.contains("alpha needs rest") == true)
        #expect(passages.first?.other.contains("alpha needs sleep") == true)

        // The other side only takes words out: its line, without them.
        let deletion = TurnConflict(
            turn: "t-1", path: "Scratch/X.md", action: .keep([0]), version: "v",
            current: "The link lasts for days here now.\n",
            other: "The link lasts here now.\n"
        )
        let deletionPassages = AIHistoryModel.conflictPassages(deletion)
        #expect(deletionPassages.first?.other == "The link lasts here now.")
        #expect(deletionPassages.first?.current.contains("for days") == true)
    }

    @Test func conflictPassagesCenterLongLines() {
        let filler = String(repeating: "filler ", count: 60)
        let conflict = TurnConflict(
            turn: "t-1", path: "Scratch/X.md", action: .keep([0]), version: "v",
            current: "\(filler)targetword \(filler)\n",
            other: "\(filler)otherword \(filler)\n"
        )
        let passages = AIHistoryModel.conflictPassages(conflict)
        #expect(passages.count == 1)
        #expect((passages.first?.current.count ?? 0) <= 245)
        #expect(passages.first?.current.contains("targetword") == true)
        #expect(passages.first?.current.hasPrefix("…") == true)
        #expect(passages.first?.other.contains("otherword") == true)
    }

    @Test func stateWordsAreClearForEveryMix() {
        func change(_ state: AgentChange.State) -> AgentChange {
            AgentChange(id: 0, path: "Scratch/X.md", find: "a", replace: "b", why: "",
                        state: state, spot: TextSpot(text: "x", start: 0, length: 1))
        }
        #expect(AIHistoryModel.stateText([change(.waiting)]) == "Waiting for you")
        #expect(AIHistoryModel.stateText([change(.kept), change(.kept)]) == "Kept")
        #expect(AIHistoryModel.stateText([change(.waiting), change(.kept), change(.kept)]) == "1 waiting, 2 kept")
        #expect(AIHistoryModel.stateText([change(.kept), change(.dropped)]) == "1 kept, 1 dropped")
        #expect(AIHistoryModel.stateText([change(.waiting), change(.waiting), change(.dropped)]) == "2 waiting, 1 dropped")
        #expect(AIHistoryModel.stateText([]) == "No changes")
    }
}

@MainActor
@Suite(.serialized) struct AIHistoryWindowTests {
    func pump(_ seconds: TimeInterval = 0.4) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func axTree(_ window: NSWindow) -> [(id: String, label: String)] {
        _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer { _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false)) }
        pump(0.5)
        var out: [(String, String)] = []
        var seen = Set<ObjectIdentifier>()
        func axString(_ object: Any, _ name: String) -> String? {
            guard let obj = object as? NSObject else { return nil }
            let sel = NSSelectorFromString(name)
            guard obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() else { return nil }
            return result as? String
        }
        func axChildren(_ object: Any) -> [Any] {
            guard let obj = object as? NSObject else { return [] }
            let sel = NSSelectorFromString("accessibilityChildren")
            guard obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() else { return [] }
            return (result as? [Any]) ?? []
        }
        func collect(_ object: Any, depth: Int) {
            guard depth < 24, seen.insert(ObjectIdentifier(object as AnyObject)).inserted else { return }
            if let id = axString(object, "accessibilityIdentifier"), !id.isEmpty {
                out.append((id, axString(object, "accessibilityLabel") ?? ""))
            }
            for child in axChildren(object) { collect(child, depth: depth + 1) }
            if let view = object as? NSView {
                for sub in view.subviews { collect(sub, depth: depth + 1) }
            }
        }
        collect(window, depth: 0)
        if let hosting = window.contentView?.subviews.first {
            collect(hosting, depth: 0)
        }
        return out
    }

    @Test func buttonsAndConflictVersionsStayInTheAccessibilityTree() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.conflictNote()
        let controller = AIHistoryWindowController(workspace: b.ws)
        defer { controller.window.orderOut(nil) }
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 980, height: 720), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        await controller.model.refresh()
        await controller.model.refresh()
        controller.model.keepAll()
        pump(0.6)
        await controller.model.refresh()
        pump(0.4)

        let tree = axTree(controller.window)
        let ids = tree.map(\.id)
        for expected in [
            "ai-history.change.keep.0", "ai-history.change.drop.0",
            "ai-history.conflict.keepMine.0", "ai-history.conflict.useOther.0",
            "ai-history.conflict.0.current.0", "ai-history.conflict.0.other.0",
            "ai-history.keepAll", "ai-history.status",
        ] {
            #expect(ids.contains(expected), "missing \(expected) in \(ids)")
        }
        let current = tree.first { $0.id == "ai-history.conflict.0.current.0" }?.label ?? ""
        let other = tree.first { $0.id == "ai-history.conflict.0.other.0" }?.label ?? ""
        #expect(current.hasPrefix("Yours now:"))
        #expect(current.contains("works for days"))
        #expect(other.hasPrefix("The other version:"))
        #expect(other.contains("lasts for days"))
        let keepMine = tree.first { $0.id == "ai-history.conflict.keepMine.0" }?.label ?? ""
        #expect(keepMine.contains("Findings"))
        let status = tree.first { $0.id == "ai-history.status" }?.label ?? ""
        #expect(status.contains("needs your choice"))
    }

    @Test func thousandChangeTurnBuildsOnlyVisibleRows() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        for n in 0..<10 {
            let words = (0..<100).map { "n\(n)w\($0)q" }
            try b.put(words.joined(separator: " ") + "\n", at: "Scratch/N\(n).md")
            try b.edit(words.map { ($0, $0.uppercased()) }, at: "Scratch/N\(n).md", turn: "t-big")
        }
        let controller = AIHistoryWindowController(workspace: b.ws)
        defer { controller.window.orderOut(nil) }
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 980, height: 620), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        await controller.model.refresh()
        await controller.model.refresh()
        pump(0.8)
        #expect(controller.model.buildCounter.value > 0)
        #expect(controller.model.buildCounter.value < 200,
                "built \(controller.model.buildCounter.value) of 1000 rows")
    }

    @Test func escapeClosesTheEmptyWindow() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        let controller = AIHistoryWindowController(workspace: b.ws)
        defer { controller.window.orderOut(nil) }
        controller.window.makeKeyAndOrderFront(nil)
        await controller.model.refresh()
        pump(0.4)
        #expect(controller.window.isVisible)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: controller.window.windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: 53
        ))
        controller.window.sendEvent(event)
        pump(0.4)
        #expect(!controller.window.isVisible)
    }
}
