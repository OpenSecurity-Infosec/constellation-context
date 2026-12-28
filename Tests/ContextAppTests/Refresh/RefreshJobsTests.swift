@testable import ContextApp
import ContextDomain
@testable import ContextHarness
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import Synchronization
import Testing

/// A vault made up for the tests: notes by id, or none that answers.
final class MadeUpVault: VaultConnector {
    let id: String
    init(_ id: String = "made-up") { self.id = id }
    let kind = VaultKind.anytype, displayName = "Made up"
    let notes = Mutex<[String: String]>([:])
    let isClosed = Mutex(false)

    func list() async throws -> [VaultNoteSummary] { [] }
    func search(_ query: String) async throws -> [VaultNoteSummary] { [] }
    func read(_ ref: VaultNoteRef) async throws -> VaultNote {
        guard !isClosed.withLock({ $0 }) else { throw VaultError.unavailable("closed") }
        guard let text = notes.withLock({ $0[ref.noteID] }) else { throw VaultError.notFound }
        return VaultNote(ref: ref, document: MarkdownDocument(parsing: text))
    }
    func write(_ note: VaultNote) async throws -> VaultNote { throw VaultError.unsupported("no") }
    func create(title: String, body: String) async throws -> VaultNote { throw VaultError.unsupported("no") }
}

@MainActor
@Suite("Refresh: the jobs without a model", .serialized) struct RefreshJobsTests {
    private func runner(_ job: any RefreshJob, _ rules: RefreshSettings = RefreshSettings()) throws -> RefreshRunner {
        RefreshRunner(jobs: [job], ledger: try RefreshLedger(path: nil, vaultRoot: URL(fileURLWithPath: "/tmp/v")), rules: { rules })
    }

    // MARK: Skills in other apps

    private func skills() async throws -> SkillBench {
        try await SkillBench { root in
            try SampleFiles.write(Data(SkillBench.report.utf8), "Skills/client-report/SKILL.md", in: root)
            try SampleFiles.write(Data(SkillBench.words.utf8), "Skills/severity-words/SKILL.md", in: root)
        }
    }

    @Test("An edit here goes to the copy, and only to copies Context made")
    func skillCopies() async throws {
        let b = try await skills()
        defer { b.end() }
        let runner = try runner(SkillCopyJob(shelf: { b.shelf }))
        #expect(await runner.states().isEmpty, "no copy, no row")
        #expect(await runner.run("skills") == nil)

        try await b.shelf.put("client-report", in: "claude-code")
        #expect(await runner.states().map(\.title) == ["Skills in other apps"])
        #expect(await runner.run("skills")?.changes == 0)
        #expect(await runner.run("skills")?.outcome == .unchanged)

        let edited = SkillBench.report.replacingOccurrences(of: "Worst first.", with: "Worst first, always.")
        try b.write("Skills/client-report/SKILL.md", edited)
        #expect(await runner.heard(["Skills/client-report/SKILL.md"]))
        #expect(await !runner.heard(["Scratch/A note.md"]))
        let run = await runner.run("skills")
        #expect(run?.changes == 1 && run?.tokens == 0)
        #expect(b.text("client-report/SKILL.md", in: b.claude) == edited)
        #expect(b.text("severity-words/SKILL.md", in: b.claude) == nil, "it makes no new copy")
        #expect(await runner.run("skills")?.outcome == .unchanged)
    }

    @Test("A copy that was edited over there, taken away, or is private here stays as it is")
    func skillsLeftAlone() async throws {
        let b = try await skills()
        defer { b.end() }
        let runner = try runner(SkillCopyJob(shelf: { b.shelf }))
        try await b.shelf.put("client-report", in: "claude-code")
        try await b.shelf.put("severity-words", in: "claude-code")
        let theirs = SkillBench.report + "\nTheirs.\n"
        try b.write("client-report/SKILL.md", theirs, in: b.claude)
        try b.write("Skills/client-report/SKILL.md", SkillBench.report + "\nMine.\n")
        try FileManager.default.removeItem(at: b.claude.appendingPathComponent("severity-words"))
        try b.write("Skills/severity-words/SKILL.md", SkillBench.words + "\nMore.\n")
        #expect(await runner.run("skills")?.changes == 0)
        #expect(b.text("client-report/SKILL.md", in: b.claude) == theirs && b.text("severity-words/SKILL.md", in: b.claude) == nil)

        let c = try await skills()
        defer { c.end() }
        try await c.shelf.put("client-report", in: "claude-code")
        try c.write("Skills/client-report/SKILL.md", SkillBench.report + "\n#private\n")
        let other = try self.runner(SkillCopyJob(shelf: { c.shelf }))
        #expect(await other.run("skills")?.changes == 0)
        #expect(c.text("client-report/SKILL.md", in: c.claude) == SkillBench.report)
    }

    @Test("A script waits for the person's yes")
    func scripts() async throws {
        let b = try await skills()
        defer { b.end() }
        try await b.shelf.put("client-report", in: "claude-code")
        try b.write("Skills/client-report/scripts/run.sh", "#!/bin/sh\necho hello\n")
        let runner = try runner(SkillCopyJob(shelf: { b.shelf })), run = await runner.run("skills")
        #expect(run?.changes == 0 && run?.reason == .scripts)
        #expect(b.text("client-report/scripts/run.sh", in: b.claude) == nil)
        func sentence() async throws -> String? { RefreshWords(now: Date()).standing(try #require(await runner.states().first), RefreshSettings().resolved("skills")) }
        #expect(try await sentence()?.contains("waits for your yes") == true)
        // Still so after a run that finds nothing new, and gone after the yes.
        #expect(await runner.run("skills")?.outcome == .unchanged)
        #expect(try await sentence()?.contains("waits for your yes") == true)
        try await b.shelf.put("client-report", in: "claude-code", scripts: try await b.shelf.scripts("client-report").fingerprint)
        _ = await runner.run("skills")
        #expect(try await sentence() == nil)
    }

    @Test("A skill of the same name in another vault does not go over the copy by itself")
    func twoVaults() async throws {
        let b = try await skills()
        defer { b.end() }
        try await b.shelf.put("client-report", in: "claude-code")
        let second = b.folder.appendingPathComponent("second", isDirectory: true), others = SkillBench.report + "\nSecond vault only.\n"
        try b.write("Skills/client-report/SKILL.md", others, in: second)
        let places = SkillPlaces(index: b.folder.appendingPathComponent("support/index.sqlite"), claude: b.claude, registry: .standard)
        let shelf = SkillShelf(root: second, places: places)
        defer { shelf.close() }
        let first = try runner(SkillCopyJob(shelf: { b.shelf })), other = try runner(SkillCopyJob(shelf: { shelf }))
        func copy() -> String? { b.text("client-report/SKILL.md", in: b.claude) }
        #expect(await other.states().isEmpty)
        _ = await other.run("skills")
        #expect(try await !shelf.bringUp(.init(skill: "client-report", app: "claude-code", state: .behind, mark: "", waitsForYes: false)))
        #expect(copy() == SkillBench.report)
        // Looking at its page over there changes nothing about whose it is.
        _ = await shelf.card("client-report")
        let edited = SkillBench.report + "\nFirst.\n"
        try b.write("Skills/client-report/SKILL.md", edited)
        #expect(await first.run("skills")?.changes == 1)
        #expect(copy() == edited)

        // The person's own press makes it the other vault's, until they press here.
        try await shelf.put("client-report", in: "claude-code")
        #expect(copy() == others)
        try b.write("Skills/client-report/SKILL.md", SkillBench.report)
        _ = await first.run("skills")
        #expect(await first.states().isEmpty && copy() == others)

        // One from before the vault was written down.
        let list = try SkillCopyLedger(url: places.copies), sent = try #require(try list.record(skill: "client-report", target: "claude-code")?.sentHash)
        try list.remember(skill: "client-report", target: "claude-code", sentHash: sent)
        #expect(await first.states().isEmpty)
        #expect(await other.states().isEmpty)
        try await b.shelf.put("client-report", in: "claude-code")
        #expect(copy() == SkillBench.report)
        try b.write("Skills/client-report/SKILL.md", edited + "Again.\n")
        #expect(await first.run("skills")?.changes == 1)
        #expect(copy() == edited + "Again.\n")
    }

    @Test("A look from another vault that has the same words doesn't cost an edit made over there")
    func lookedAtFromAnotherVault() async throws {
        let b = try await skills()
        defer { b.end() }
        try await b.shelf.put("client-report", in: "claude-code")
        try await b.shelf.put("severity-words", in: "claude-code")
        let runner = try runner(SkillCopyJob(shelf: { b.shelf })), edited = SkillBench.report + "\nEdited over there.\n"
        _ = await runner.run("skills")
        try b.write("client-report/SKILL.md", edited, in: b.claude)
        let second = b.folder.appendingPathComponent("second", isDirectory: true)
        try b.write("Skills/client-report/SKILL.md", edited, in: second)
        let shelf = SkillShelf(root: second, places: SkillPlaces(index: b.folder.appendingPathComponent("support/index.sqlite"), claude: b.claude, registry: .standard))
        defer { shelf.close() }
        #expect(await shelf.standing("client-report").copies.map(\.state) == [.same])
        _ = await shelf.card("client-report")
        try b.write("Skills/severity-words/SKILL.md", SkillBench.words + "\nMore.\n")
        #expect(await runner.run("skills")?.changes == 1)
        try b.write("Skills/client-report/SKILL.md", SkillBench.report + "\nMine.\n")
        #expect(await runner.run("skills")?.changes == 0)
        #expect(b.text("client-report/SKILL.md", in: b.claude) == edited)
    }

    @Test("When an edit over there is taken back, the copy is brought up although nothing changed here")
    func editTakenBack() async throws {
        let b = try await skills()
        defer { b.end() }
        try await b.shelf.put("client-report", in: "claude-code")
        let runner = try runner(SkillCopyJob(shelf: { b.shelf })), mine = SkillBench.report + "\nMine.\n"
        try b.write("client-report/SKILL.md", SkillBench.report + "\nTheirs.\n", in: b.claude)
        try b.write("Skills/client-report/SKILL.md", mine)
        #expect(await runner.run("skills")?.changes == 0)
        #expect(await runner.run("skills")?.outcome == .unchanged)
        try b.write("client-report/SKILL.md", SkillBench.report, in: b.claude)
        #expect(await runner.run("skills")?.changes == 1)
        #expect(b.text("client-report/SKILL.md", in: b.claude) == mine)
        #expect(await runner.run("skills")?.outcome == .unchanged)
    }

    // MARK: Projects with linked notes

    @Test("A linked note that changed makes the project's file again, and one that didn't doesn't")
    func linkedNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-linked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(vault: BaseVault(root: root)), other = MadeUpVault(), service = ProjectContextService()
        _ = try workspace.apply(.createProject(name: "Larkspur"))
        let job = LinkedNotesJob(
            projects: { workspace.projects.map(workspace.project) }, connectors: { [other.id: other] },
            write: { try await service.refreshNow($0, workspace: workspace, connectors: $1) })
        let runner = try runner(job), project = workspace.project("Larkspur")
        func file() -> String { (try? String(contentsOf: project.output, encoding: .utf8)) ?? "" }
        #expect(await runner.states().isEmpty, "nothing is linked, so there is no row")

        other.notes.withLock { $0["1"] = "# Kickoff\n\nWe start on Monday.\n" }
        _ = try workspace.apply(.attachReference(project: "Larkspur", ProjectReference(ref: VaultNoteRef(vaultID: other.id, noteID: "1"), title: "Kickoff")))
        #expect(await runner.states().count == 1)
        #expect(await runner.run("linkedNotes")?.changes == 1)
        #expect(file().contains("We start on Monday."))
        let same = await runner.run("linkedNotes")
        #expect(same?.outcome == .unchanged && same?.tokens == 0)

        other.notes.withLock { $0["1"] = "# Kickoff\n\nWe start on Tuesday.\n" }
        #expect(await runner.run("linkedNotes")?.changes == 1)
        #expect(file().contains("We start on Tuesday."))

        // The other app is closed: the file keeps the note.
        other.isClosed.withLock { $0 = true }
        let run = await runner.run("linkedNotes")
        #expect(run?.outcome == .waits && run?.reason == .unreachable)
        #expect(file().contains("We start on Tuesday."))
        other.isClosed.withLock { $0 = false }
        other.notes.withLock { $0["1"] = "# Kickoff\n\n#private Tuesday.\n" }
        #expect(await runner.run("linkedNotes")?.changes == 1)
        #expect(!file().contains("Tuesday"))

        // The folder can't be written in: the note is not taken for read.
        other.notes.withLock { $0["1"] = "# Kickoff\n\nWe start on Friday.\n" }
        let folder = project.output.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        let failed = await runner.run("linkedNotes")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        #expect(failed?.outcome == .failed && !file().contains("Friday"))
        #expect(await runner.run("linkedNotes")?.changes == 1)
        #expect(file().contains("Friday"))
    }

    @Test("The disk with a linked vault is not there: the file keeps its notes, and a note that is really gone goes")
    func diskAway() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-linked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("disk", isDirectory: true), away = root.appendingPathComponent("away", isDirectory: true), folder = disk.appendingPathComponent("Notes", isDirectory: true)
        try SampleFiles.write(Data("# Kickoff\n\nWe start on Monday.\n".utf8), "Kickoff.md", in: folder)
        let workspace = Workspace(vault: BaseVault(root: root.appendingPathComponent("base", isDirectory: true))), service = ProjectContextService()
        _ = try workspace.apply(.createProject(name: "Larkspur"))
        _ = try workspace.apply(.attachReference(project: "Larkspur", ProjectReference(ref: VaultNoteRef(vaultID: "o", noteID: "Kickoff.md"), title: "Kickoff")))
        let project = workspace.project("Larkspur")
        // Made anew for each run, as the app does.
        let runner = try runner(LinkedNotesJob(
            projects: { workspace.projects.map(workspace.project) }, connectors: { ["o": ObsidianConnector(id: "o", displayName: "O", root: folder)] },
            write: { try await service.refreshNow($0, workspace: workspace, connectors: $1) }))
        func hasNote() -> Bool { (try? String(contentsOf: project.output, encoding: .utf8))?.contains("We start on Monday.") == true }
        #expect(await runner.run("linkedNotes")?.changes == 1)
        #expect(hasNote())

        try FileManager.default.moveItem(at: disk, to: away)
        let run = await runner.run("linkedNotes")
        #expect(run?.outcome == .waits && run?.reason == .unreachable)
        #expect(hasNote())

        try FileManager.default.moveItem(at: away, to: disk)
        #expect(await runner.run("linkedNotes")?.outcome == .unchanged)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Kickoff.md"))
        #expect(await runner.run("linkedNotes")?.changes == 1)
        #expect(!hasNote())
    }

    @Test("While one of two vaults doesn't answer it says so, also when nothing else changed")
    func oneClosed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-linked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(vault: BaseVault(root: root)), open = MadeUpVault(), closed = MadeUpVault("closed")
        for (project, vault) in [("Larkspur", open), ("Halden", closed)] {
            vault.notes.withLock { $0["1"] = "# Kickoff\n" }
            _ = try workspace.apply(.createProject(name: project))
            _ = try workspace.apply(.attachReference(project: project, ProjectReference(ref: VaultNoteRef(vaultID: vault.id, noteID: "1"), title: "Kickoff")))
        }
        closed.isClosed.withLock { $0 = true }
        let runner = try runner(LinkedNotesJob(projects: { workspace.projects.map(workspace.project) }, connectors: { [open.id: open, closed.id: closed] }, write: { _, _ in true }))
        #expect(await runner.run("linkedNotes")?.changes == 1)
        for _ in 0..<2 {
            #expect(await runner.states().first?.past.reason == .unreachable)
            #expect(await runner.run("linkedNotes")?.outcome == .unchanged)
        }
        closed.isClosed.withLock { $0 = false }
        _ = await runner.run("linkedNotes")
        #expect(await runner.states().first?.past.reason == nil)
    }

    // MARK: What wakes them

    @Test("It wakes for a change and at the time that comes next, and a new vault has jobs of its own")
    func center() async throws {
        let job = CountingJob(), open = OpenVault()
        var made = 0
        var rules = RefreshSettings()
        rules.jobs["count"] = RefreshChoice()
        rules.jobs["count"]?.when = .afterQuiet(minutes: 0)
        let center = RefreshCenter(root: { open.root }) { [rules] in
            made += 1
            return try? RefreshRunner(jobs: [job], ledger: RefreshLedger(path: nil, vaultRoot: open.root), rules: { rules })
        }
        center.start()
        defer { center.stop() }
        func until(_ condition: () async -> Bool) async throws {
            for _ in 0..<2_000 { if await condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
            Issue.record("Waited too long")
        }
        #expect(!center.hasIndex)
        center.heard(["another.md"])
        center.heard(["count.md"])
        try await until { job.runs.withLock { $0 } == 1 }
        center.heard([])
        #expect(center.hasIndex && made == 1)
        open.root = URL(fileURLWithPath: "/tmp/two")
        center.heard(["count.md"])
        #expect(!center.hasIndex && made == 2)
        let was = job.runs.withLock { $0 }
        await center.runNow("count")
        #expect(job.runs.withLock { $0 } > was)
        #expect(await center.states().map(\.id) == ["count"])
    }
}

@MainActor private final class OpenVault { var root = URL(fileURLWithPath: "/tmp/one") }

private final class CountingJob: RefreshJob {
    let id = "count", title = "Count", about = "", usesModel = false, times: [RefreshWhen] = []
    let runs = Mutex(0)
    func hears(_ path: String) -> Bool { path == "count.md" || path.isEmpty }
    func read(_ question: RefreshQuestion) async throws -> RefreshReading { RefreshReading([RefreshInput(id: "n", hash: UUID().uuidString)]) }
    func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone {
        runs.withLock { $0 += 1 }
        return RefreshDone(changes: 0)
    }
}
