import ContextAI
@testable import ContextApp
import ContextDomain
import ContextIndex
import ContextMeter
@testable import ContextStore
import ContextVault
import Foundation
import Synchronization
import Testing

/// "How I write" on a vault with a real index and a real meter, a fake model
/// and a clock that stands still. All names are made up.
@MainActor
final class VoiceBench {
    nonisolated static let note = "---\ntype: voice\n---\n# How I write\n\n- short sentences, plain words\n- no throat-clearing\n"
    nonisolated static let better = "# How I write\n\n- short sentences, plain words\n- no throat-clearing\n- says who did it"

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-voice-\(UUID().uuidString)", isDirectory: true)
    let vault: BaseVault
    let workspace: Workspace
    let index: AppIndex
    let transport = WriterTransport()
    let ledger = WriterLedger(file: nil)
    let runs: RefreshLedger
    let meter: Meter
    var writing = WritingSettings()
    var rules = RefreshSettings()
    var hasIndex = true
    var hasKey = true
    /// Called when the job asks for its client, before it sends.
    var beforeSending: () throws -> Void = {}
    var saves = 0
    nonisolated let clock = Mutex(Date())

    init(_ files: [String: String], limit: Int = 0) async throws {
        vault = BaseVault(root: folder.appendingPathComponent("vault", isDirectory: true))
        workspace = Workspace(vault: vault)
        for (path, text) in files { try SampleFiles.write(Data(text.utf8), path, in: vault.root) }
        index = AppIndex(databaseURL: folder.appendingPathComponent("support/index.sqlite"), registry: .standard)
        runs = try RefreshLedger(path: folder.appendingPathComponent("support/refresh.sqlite").path, vaultRoot: vault.root)
        var usage = UsageRules()
        usage.dailyLimit = limit
        meter = Meter(recorder: UsageRecorder(path: folder.appendingPathComponent("support/usage.sqlite").path), rules: usage, confirm: { _ in false })
        rules.jobs["voice"] = RefreshChoice()
        rules.jobs["voice"]?.paused = false
        transport.reply = { _, _ in Self.better }
        index.start(vaultRoot: vault.root)
        try await until("the index") { (try? await self.index.find("", inProject: nil).notice) == .some(nil) }
        // Background work waits while the meter doesn't know yet what was used.
        let gate = meter.makeGate()
        try await until("the meter") {
            guard let release = try? await gate(.style, "m", 1, UUID()) else { return false }
            release()
            return true
        }
    }

    func end() {
        index.closeForQuit(waitingAtMost: .seconds(30))
        runs.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func until(_ what: String, _ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(300)
        while ContinuousClock.now < end {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Waited too long: \(what)")
        throw CancellationError()
    }

    func runner() -> RefreshRunner {
        let desk = VoiceJob.Desk(
            places: { [vault, index] in (vault, self.hasIndex ? index.reader : nil) }, writing: { self.writing },
            client: {
                // The first one is for asking the meter.
                self.asked += 1
                if self.asked % 2 == 0 { try? self.beforeSending() }
                return ModelClient(
                    config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1") ?? URL(fileURLWithPath: "/"), model: "made-up-1"), apiKey: self.hasKey ? "k" : nil,
                    transport: self.transport, usageSink: self.meter.makeSink(), gate: self.meter.makeGate(), fallbackModel: "made-up-2")
            }, ledger: ledger, save: { self.saves += 1 }, hold: { [workspace] in _ = try workspace.apply(.agent(.edit($0, saving: .hold))) })
        return RefreshRunner(jobs: [VoiceJob(desk: desk)], ledger: runs, rules: { await MainActor.run { self.rules } }, now: { self.clock.withLock { $0 } })
    }
    private var asked = 0

    var file: String { (try? String(contentsOf: vault.url(forRelativePath: "How I write.md"), encoding: .utf8)) ?? "" }
    var turns: [AgentTurn] { workspace.agentTurns().turns }
    var sent: String { transport.bodies.joined(separator: "\n") }
}

@MainActor
@Suite("Refresh: How I write", .serialized) struct VoiceJobTests {
    private nonisolated static func blog(_ word: String, _ front: String = "tags: [blog]") -> String { "---\n\(front)\n---\n# \(word)\n\n" + writerProse(word) }

    @Test("It proposes changes to the note, holds them, and changes nothing by itself")
    func proposes() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Work/On doors.md": Self.blog("doors")])
        defer { b.end() }
        let runner = b.runner()
        let run = try #require(await runner.run("voice"))
        #expect(run.outcome == .done && run.changes == 1 && run.tokens > 0, "\(run)")
        #expect(b.transport.bodies.count == 1 && b.sent.contains("The doors0 held up") && b.sent.contains("throat-clearing") && b.saves > 0)
        #expect(!b.sent.contains("On doors"), "the page's name stays here")
        // Held, not written.
        #expect(b.file == VoiceBench.note)
        let turn = try #require(b.turns.first)
        #expect(turn.waiting.count == 1 && turn.paths == ["How I write.md"] && turn.id.hasPrefix(VoiceJob.turnPrefix))
        let state = try #require(await runner.states().first)
        #expect(state.note == RefreshNote(path: "How I write.md", held: 1))

        // Kept, it is one step that can be taken back.
        _ = try b.workspace.apply(.turn(.keep(turn: turn.id)))
        #expect(b.file == "---\ntype: voice\n---\n" + VoiceBench.better + "\n")
        _ = try b.workspace.apply(.turn(.undo(turn: turn.id)))
        #expect(b.file == VoiceBench.note)
    }

    @Test("Nothing new was written: a run with 0 tokens, and nothing is sent")
    func unchanged() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        b.transport.reply = { _, _ in String(VoiceBench.note.dropFirst("---\ntype: voice\n---\n".count)) }
        let runner = b.runner()
        #expect(await runner.run("voice")?.changes == 0)
        let run = try #require(await runner.run("voice"))
        #expect(run.outcome == .unchanged && run.tokens == 0)
        #expect(b.transport.bodies.count == 1)
        #expect(try b.runs.runs(job: "voice").map(\.outcome) == [.unchanged, .done])
        // Another page is news, and goes alone.
        try SampleFiles.write(Data(Self.blog("windows").utf8), "Windows.md", in: b.vault.root)
        try await b.until("the new page") { await runner.run("voice")?.outcome == .done }
        #expect(b.transport.bodies.count == 2 && b.transport.bodies.last?.contains("windows0") == true && b.transport.bodies.last?.contains("doors0") == false)
    }

    @Test("At a limit of 1,000 tokens it waits until tomorrow, says so, and sends nothing")
    func limit() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")], limit: 1_000)
        defer { b.end() }
        let runner = b.runner(), run = try #require(await runner.run("voice")), now = b.clock.withLock { $0 }
        #expect(run.outcome == .waits && run.reason == .dailyLimit && run.tokens == 0)
        #expect(b.transport.bodies.isEmpty)
        let state = try #require(await runner.states().first)
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)))
        #expect(state.next == tomorrow)
        #expect(RefreshWords(now: now).standing(state, b.rules.resolved("voice")) == "Today\u{2019}s token limit is reached. It waits until tomorrow.")
    }

    @Test("Private pages, clients' pages, an AI's pages and passwords never leave")
    func privacy() async throws {
        // In other words than the rest: four in a row are enough to know an AI's.
        let answer = (0..<20).map { "Every answer\($0) comes from somewhere nobody asked about today." }.joined(separator: " ")
        let b = try await VoiceBench([
            "How I write.md": VoiceBench.note,
            "Own.md": Self.blog("own") + "\n\nThe password: hunter2hunter2 opened it for us on the very first day we tried.\n",
            "Private.md": Self.blog("private", "tags: [blog, private]"),
            "Flag.md": Self.blog("flag", "tags: [blog]\nprivate: true"),
            "Theirs.md": Self.blog("theirs", "tags: [blog]\nclient: Larkspur Logistics"),
            "Named.md": Self.blog("named") + "\n\nLarkspur said so.\n",
            "Clients/Halden/Page.md": Self.blog("halden"),
            "Made.md": Self.blog("made", "tags: [blog]\nopened_by: Servitor"),
            "Pack.md": Self.blog("pack", "tags: [blog]\ntype: pack\nsharing: client-data"),
            "Draft.md": Self.blog("draft", "tags: [blog, draft]"),
            "Todo.md": Self.blog("todo", "tags: [todo]"),
            "Answer.md": "---\ntags: [blog]\n---\n# Answer\n\n" + answer,
        ])
        defer { b.end() }
        b.writing.neverFrom = ["#private", "#draft"]
        b.ledger.wrote(answer, in: "Answer.md")
        #expect(await b.runner().run("voice")?.outcome == .done)
        #expect(b.sent.contains("own0"))
        for word in ["private0", "flag0", "theirs0", "named0", "halden", "made0", "pack0", "draft0", "todo0", "answer0", "hunter2", "Larkspur"] { #expect(!b.sent.contains(word), "\(word)") }
    }

    @Test("A page made private after it was read is not sent")
    func lastLook() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        b.beforeSending = { try SampleFiles.write(Data(Self.blog("doors", "tags: [blog, private]").utf8), "Doors.md", in: b.vault.root) }
        let runner = b.runner()
        #expect(await runner.run("voice")?.outcome == .failed)
        #expect(b.transport.bodies.isEmpty && b.turns.isEmpty)
        // And not when it is made private while the model thinks.
        let c = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { c.end() }
        let root = c.vault.root
        c.transport.reply = { _, _ in
            try? Data(Self.blog("doors", "tags: [blog, private]").utf8).write(to: root.appendingPathComponent("Doors.md"))
            return VoiceBench.better
        }
        #expect(await c.runner().run("voice")?.outcome == .failed)
        #expect(c.transport.bodies.count == 1 && c.turns.isEmpty && c.file == VoiceBench.note)
    }

    @Test("A page that is written on while the model thinks doesn't throw the answer away")
    func writtenOn() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        let root = b.vault.root
        b.transport.reply = { _, _ in
            try? Data((Self.blog("doors") + " And one more.\n").utf8).write(to: root.appendingPathComponent("Doors.md"))
            return VoiceBench.better
        }
        let runner = b.runner(), run = try #require(await runner.run("voice"))
        #expect(run.outcome == .done && run.changes == 1)
        #expect(b.transport.bodies.count == 1 && b.turns.first?.waiting.count == 1)
        // What was added is new the next time.
        _ = try b.workspace.apply(.turn(.keep(turn: try #require(b.turns.first?.id))))
        b.transport.reply = { _, _ in VoiceBench.better }
        #expect(await runner.run("voice")?.outcome == .done)
        #expect(b.transport.bodies.count == 2)
    }

    @Test("The note is changed while the model thinks: it waits for the person, and that is no failure")
    func noteChanged() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        let root = b.vault.root, mine = VoiceBench.note + "- mine\n"
        b.transport.reply = { _, _ in
            try? Data(mine.utf8).write(to: root.appendingPathComponent("How I write.md"))
            return VoiceBench.better
        }
        let runner = b.runner(), run = try #require(await runner.run("voice")), now = b.clock.withLock { $0 }
        #expect(run.outcome == .waits && run.reason == .edited && run.tokens > 0)
        #expect(b.turns.isEmpty && b.file == mine)
        let state = try #require(await runner.states().first)
        #expect(state.past.failures == 0 && state.next == now.addingTimeInterval(3_600))
    }

    @Test("What was written before a run that couldn't go on is read by the next, for up to four weeks", arguments: [(8.0, true), (30, false)])
    func missed(_ days: Double, _ isRead: Bool) async throws {
        let b = try await VoiceBench(["Doors.md": Self.blog("doors")])
        defer { b.end() }
        let runner = b.runner()
        #expect(await runner.run("voice")?.reason == .noNote)
        try SampleFiles.write(Data(VoiceBench.note.utf8), "How I write.md", in: b.vault.root)
        try await b.until("the note") { await runner.states().first?.note?.path != nil }
        b.clock.withLock { $0 += days * 86_400 }
        #expect(await runner.run("voice")?.outcome == (isRead ? .done : .unchanged))
        #expect(b.transport.bodies.count == (isRead ? 1 : 0))
    }

    @Test("Make the note makes one, by its name, however often it is pressed")
    func makeNote() async throws {
        let b = try await VoiceBench(["Work/On doors.md": Self.blog("doors")])
        defer { b.end() }
        #expect(VoiceJob.makeNote(in: b.workspace) == "Scratch/How I write.md")
        #expect(VoiceJob.makeNote(in: b.workspace) == "Scratch/How I write.md")
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.vault.scratch.path).filter { $0.hasSuffix(".md") } == ["How I write.md"])
        #expect(try String(contentsOf: b.vault.scratch.appendingPathComponent("How I write.md"), encoding: .utf8) == VoiceJob.newNote)
        // Another page with that name stays, and the note gets a number.
        let other = try await VoiceBench(["Scratch/How I write.md": "# Something else\n"])
        defer { other.end() }
        #expect(VoiceJob.makeNote(in: other.workspace) == "Scratch/How I write 2.md")
    }

    @Test("What stops it before anything is sent", arguments: [
        ("no note", RefreshReason.noNote), ("private note", .hiddenNote), ("a client in the note", .namesClient), ("a password in the note", .holdsSecret), ("no key", .noKey),
        ("no index", .notReady),
    ])
    func stops(_ what: String, _ reason: RefreshReason) async throws {
        var files = ["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors"), "Clients/Larkspur.md": "# L\n"]
        switch what {
        case "no note": files["How I write.md"] = nil
        case "private note": files["How I write.md"] = "---\ntype: voice\ntags: [private]\n---\n# How I write\n"
        case "a client in the note": files["How I write.md"] = VoiceBench.note + "- shorter for Larkspur\n"
        case "a password in the note": files["How I write.md"] = VoiceBench.note + "\npassword: hunter2hunter2\n"
        default: break
        }
        let b = try await VoiceBench(files)
        defer { b.end() }
        (b.hasKey, b.hasIndex) = (what != "no key", what != "no index")
        let runner = b.runner()
        #expect(await runner.run("voice")?.reason == reason)
        #expect(b.transport.bodies.isEmpty && b.turns.isEmpty)
        #expect(RefreshWords(now: Date()).standing(try #require(await runner.states().first), b.rules.resolved("voice")) != nil)
    }

    @Test("While its last changes wait for the person it makes no others")
    func waiting() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        b.rules.jobs["voice"]?.onlyIfChanged = false
        let runner = b.runner()
        #expect(await runner.run("voice")?.changes == 1)
        #expect(await runner.run("voice")?.reason == .stillWaiting)
        #expect(b.transport.bodies.count == 1)
    }

    @Test("A bad answer and a dead line change nothing, and count what they used")
    func failures() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        b.transport.reply = { _, _ in "I can\u{2019}t do that." }
        let run = try #require(await b.runner().run("voice"))
        #expect(run.outcome == .failed && run.reason == .badAnswer && run.tokens > 0)
        #expect(b.turns.isEmpty && b.file == VoiceBench.note)
    }

    @Test("Pages of more than a week ago are left alone")
    func old() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        b.clock.withLock { $0 += 8 * 86_400 }
        #expect(await b.runner().run("voice")?.outcome == .unchanged)
        #expect(b.transport.bodies.isEmpty)
    }

    @Test("It is off until the person turns it on")
    func off() async throws {
        let b = try await VoiceBench(["How I write.md": VoiceBench.note, "Doors.md": Self.blog("doors")])
        defer { b.end() }
        b.rules = RefreshSettings()
        let runner = b.runner()
        #expect(await runner.runDue() == nil)
        b.clock.withLock { $0 += 30 * 86_400 }
        #expect(await runner.runDue() == nil)
        #expect(b.transport.bodies.isEmpty)
    }
}
