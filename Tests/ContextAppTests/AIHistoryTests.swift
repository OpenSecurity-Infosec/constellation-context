@testable import ContextStore
@testable import ContextApp
import ContextVault
import Foundation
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
        #expect(model.status == "Kept. 7 notes saved.")
        for i in 1...7 {
            #expect(try b.text("Scratch/Note \(i).md").contains("#sampletag"))
        }

        // Two notes edited by hand, in a passage the AI did not touch.
        for i in [2, 3] {
            try b.hand("here.", "here, edited by hand.", at: "Scratch/Note \(i).md")
        }

        model.undoTurn()
        #expect(model.status?.contains("Undone") == true)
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
        #expect(model.status == "Kept. 1 note saved.")
        #expect(try b.text("Scratch/Note.md") == "alpha BRAVO charlie delta\n")

        await settled(model)
        let turn = try #require(b.turn("t-1"))
        #expect(turn.waiting.map(\.id) == [reply.added[0], reply.added[2]])
        #expect(model.selectedRow?.stateText == "Some of each waiting")
    }

    @Test func dropAllLeavesTheNoteAlone() async throws {
        let b = AIHistoryBench()
        defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/Note.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Note.md")
        let model = b.model()
        await model.refresh()

        model.dropAll()
        #expect(model.status == "Dropped. Your notes didn't change.")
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
        #expect(model.status?.contains("meet words you edited") == true)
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
        let stale = try #require(model.conflicts.first)

        try b.hand("works for days", "works for weeks", at: "Scratch/Findings.md")
        model.settle(stale, choice: .other)
        #expect(try b.text("Scratch/Findings.md")
            == "The reset link works for weeks. It also works on phones.\n")
        let fresh = try #require(model.conflicts.first)
        #expect(fresh.version != stale.version)
        #expect(fresh.current.contains("works for weeks"))
        #expect(model.status?.contains("meet words you edited") == true)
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
        #expect(model.status?.contains("couldn't be kept") == true)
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
        #expect(model.status?.contains("couldn't be kept") == true)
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
        let model = AIHistoryModel(workspace: b.ws, loadList: { big })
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
}
