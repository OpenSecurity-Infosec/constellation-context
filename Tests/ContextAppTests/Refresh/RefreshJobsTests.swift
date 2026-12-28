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
    let id = "made-up", kind = VaultKind.anytype, displayName = "Made up"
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
        #expect(RefreshWords(now: Date()).standing(try #require(await runner.states().first))?.contains("waits for your yes") == true)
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
            write: { await service.refreshNow($0, workspace: workspace, connectors: $1) })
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
