import ContextDomain
@testable import ContextStore
import Foundation
import Synchronization
import Testing

/// A clock that only moves when it is told to.
final class RefreshClock: Sendable {
    private let time: Mutex<Date>
    init(_ date: Date) { time = Mutex(date) }
    var now: Date { time.withLock { $0 } }
    func set(_ date: Date) { time.withLock { $0 = date } }
    func add(minutes: Double) { time.withLock { $0 += minutes * 60 } }
}

/// A job made up for the tests: what it reads, what the meter says and how it
/// ends are set from outside, and it counts what it was asked.
final class FakeRefreshJob: RefreshJob {
    struct Now {
        var inputs = [RefreshInput(id: "a.md", hash: "1")]
        var tokens = 5_000
        var editedAt: Date?
        var used = 4_200
        var changes = 2
        var isThere = true
        var meter: RefreshStop?
        var fails: (any Error)?
    }

    let id: String, title = "A job", about = "Reads a.md.", usesModel: Bool, times: [RefreshWhen] = []
    let now = Mutex(Now())
    let asked = Mutex(0), sent = Mutex(0)

    init(_ id: String = "job", usesModel: Bool = true) { (self.id, self.usesModel) = (id, usesModel) }

    func set(_ change: (inout Now) -> Void) { now.withLock { change(&$0) } }
    func isThere() async -> Bool { now.withLock { $0.isThere } }
    func hears(_ path: String) -> Bool { path.isEmpty || path == "a.md" }
    func read(_ question: RefreshQuestion) async throws -> RefreshReading {
        let now = now.withLock { $0 }
        return RefreshReading(now.inputs.filter { !question.seen.has($0) }, tokens: now.tokens, editedAt: now.editedAt)
    }
    func ask(_ tokens: Int) async throws {
        asked.withLock { $0 += 1 }
        if let stop = now.withLock({ $0.meter }) { throw stop }
    }
    func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone {
        sent.withLock { $0 += 1 }
        let now = now.withLock { $0 }
        spent.add(now.used)
        if let error = now.fails { throw error }
        return RefreshDone(changes: now.changes)
    }
    var sends: Int { sent.withLock { $0 } }
    var asks: Int { asked.withLock { $0 } }
}

@Suite("Refresh: running the jobs")
struct RefreshRunnerTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    /// A runner with one job, weekdays at 7, on a Monday at 6.
    final class Bench: Sendable {
        let clock = RefreshClock(at(21, 6))
        let job: FakeRefreshJob
        let ledger: RefreshLedger
        let rules = Mutex(RefreshSettings())
        let power = Mutex(true)

        init(_ job: FakeRefreshJob = FakeRefreshJob(), path: String? = nil) throws {
            self.job = job
            ledger = try RefreshLedger(path: path, vaultRoot: URL(fileURLWithPath: "/tmp/a vault"))
        }

        func choose(_ change: (inout RefreshChoice) -> Void) {
            rules.withLock { settings in
                var choice = settings.jobs[job.id] ?? RefreshChoice()
                change(&choice)
                settings.jobs[job.id] = choice
            }
        }

        func runner() -> RefreshRunner {
            RefreshRunner(
                jobs: [job], ledger: ledger, rules: { self.rules.withLock { $0 } }, isOnPower: { self.power.withLock { $0 } },
                now: { self.clock.now }, calendar: { RefreshRunnerTests.calendar })
        }

        func runs() throws -> [RefreshRun] { try ledger.runs(job: job.id) }
    }

    @Test("A job waits for its first time, runs, and is written down")
    func first() async throws {
        let bench = try Bench(), runner = bench.runner()
        #expect(await runner.runDue() == Self.at(21, 7))
        #expect(bench.job.sends == 0)
        bench.clock.set(Self.at(21, 7))
        #expect(await runner.runDue() == Self.at(22, 7))
        #expect(try bench.runs() == [RefreshRun(at: Self.at(21, 7), outcome: .done, changes: 2, tokens: 4_200)])
    }

    @Test("Nothing changed: a run with 0 tokens is written down, and nothing is asked or sent")
    func unchanged() async throws {
        let bench = try Bench(), runner = bench.runner()
        _ = await runner.runDue()
        for day in 21...23 {
            bench.clock.set(Self.at(day, 7))
            _ = await runner.runDue()
        }
        #expect(bench.job.sends == 1 && bench.job.asks == 1)
        #expect(try bench.runs().map(\.outcome) == [.unchanged, .unchanged, .done])
        #expect(try bench.runs().map(\.tokens) == [0, 0, 4_200])

        bench.job.set { $0.inputs = [RefreshInput(id: "a.md", hash: "2")] }
        bench.clock.set(Self.at(24, 7))
        _ = await runner.runDue()
        #expect(bench.job.sends == 2)
    }

    @Test("Run now sends nothing either when nothing changed, unless changes don't matter")
    func byHand() async throws {
        let bench = try Bench(), runner = bench.runner()
        #expect(await runner.run("job")?.outcome == .done)
        #expect(await runner.run("job")?.outcome == .unchanged)
        #expect(bench.job.sends == 1)
        bench.choose { $0.onlyIfChanged = false }
        #expect(await runner.run("job")?.outcome == .done)
        #expect(await runner.run("another") == nil)
        #expect(bench.job.sends == 2)
    }

    @Test("Several nights of sleep are one run")
    func sleep() async throws {
        let bench = try Bench(), runner = bench.runner()
        _ = await runner.runDue()
        bench.clock.set(Self.at(24, 9))
        #expect(await runner.runDue() == Self.at(25, 7))
        #expect(try bench.runs().count == 1)
    }

    @Test("At the daily limit it waits until tomorrow, says so, and then runs")
    func limit() async throws {
        let bench = try Bench(), runner = bench.runner(), tomorrow = Self.at(22, 0)
        bench.job.set { $0.meter = .waits(until: tomorrow, .dailyLimit) }
        _ = await runner.runDue()
        bench.clock.set(Self.at(21, 7))
        #expect(await runner.runDue() == tomorrow)
        #expect(try bench.runs() == [RefreshRun(at: Self.at(21, 7), outcome: .waits, reason: .dailyLimit)])
        #expect(await runner.states().first?.past.reason == .dailyLimit)
        #expect(bench.job.sends == 0)
        // Asked again meanwhile, it does not ask the meter over and over.
        bench.clock.set(Self.at(21, 12))
        #expect(await runner.runDue() == tomorrow)
        #expect(bench.job.asks == 1)

        bench.job.set { $0.meter = nil }
        bench.clock.set(tomorrow)
        #expect(await runner.runDue() == Self.at(22, 7))
        #expect(bench.job.sends == 1)
    }

    @Test("More than it may use at once: it stops before asking and before sending")
    func tooLarge() async throws {
        let bench = try Bench(), runner = bench.runner()
        bench.job.set { $0.tokens = 30_001 }
        #expect(await runner.run("job") == RefreshRun(at: Self.at(21, 6), outcome: .needsPerson, reason: .tooLarge))
        #expect(bench.job.asks == 0 && bench.job.sends == 0)
        bench.choose { $0.maxTokens = 60_000 }
        #expect(await runner.run("job")?.outcome == .done)
    }

    @Test("After a failure it tries again after 5 and 30 minutes, then at its next time, and what it used is counted")
    func failure() async throws {
        let bench = try Bench(), runner = bench.runner()
        bench.job.set { $0.fails = RefreshStop.failed(.badAnswer) }
        _ = await runner.runDue()
        bench.clock.set(Self.at(21, 7))
        #expect(await runner.runDue() == Self.at(21, 7, 5))
        bench.clock.set(Self.at(21, 7, 5))
        #expect(await runner.runDue() == Self.at(21, 7, 35))
        bench.clock.set(Self.at(21, 7, 35))
        #expect(await runner.runDue() == Self.at(22, 7))
        #expect(try bench.runs().map(\.reason) == [.badAnswer, .badAnswer, .badAnswer])
        #expect(try bench.runs().first?.tokens == 4_200)
        // What failed was not read: next time it is new again.
        bench.job.set { $0.fails = nil }
        bench.clock.set(Self.at(22, 7))
        _ = await runner.runDue()
        #expect(try bench.runs().first?.outcome == .done)
    }

    @Test("Not plugged in: it looks again later and writes nothing down; Run now does it anyway")
    func power() async throws {
        let bench = try Bench(), runner = bench.runner()
        bench.choose { $0.onlyOnPower = true }
        bench.power.withLock { $0 = false }
        _ = await runner.runDue()
        bench.clock.set(Self.at(21, 7))
        #expect(await runner.runDue() == Self.at(21, 7, 10))
        #expect(try bench.runs().isEmpty)
        #expect(await runner.states().first?.past.reason == .power)
        #expect(await runner.run("job")?.outcome == .done)
    }

    @Test("The person is in the note: it waits for them")
    func edited() async throws {
        let bench = try Bench(), runner = bench.runner()
        bench.job.set { $0.editedAt = Self.at(21, 6, 45) }
        _ = await runner.runDue()
        bench.clock.set(Self.at(21, 7))
        #expect(await runner.runDue() == Self.at(21, 7, 45))
        #expect(bench.job.sends == 0)
        #expect(try bench.runs().isEmpty)
    }

    @Test("The note changes while it runs: it starts again later, also with that choice off, and it is no failure")
    func editedMeanwhile() async throws {
        let bench = try Bench(), runner = bench.runner()
        bench.job.set { $0.fails = RefreshStop.edited }
        #expect(await runner.run("job") == RefreshRun(at: Self.at(21, 6), outcome: .waits, tokens: 4_200, reason: .edited))
        #expect(await runner.states().first?.past.failures == 0)
        #expect(await runner.states().first?.next == Self.at(21, 7))
        bench.choose { $0.skipIfEditedWithinMinutes = 0 }
        _ = await runner.run("job")
        #expect(await runner.states().first?.next == Self.at(21, 6, 30))
        #expect(try bench.runs().count == 2)
    }

    @Test("Paused it does nothing, and turned on again it does not catch up")
    func pause() async throws {
        let bench = try Bench(), runner = bench.runner()
        bench.choose { $0.paused = true }
        _ = await runner.runDue()
        bench.clock.set(Self.at(23, 9))
        #expect(await runner.runDue() == nil)
        bench.choose { $0.paused = false }
        #expect(await runner.runDue() == Self.at(24, 7))
        #expect(bench.job.sends == 0)
    }

    @Test("A job that listens runs once it is quiet; a change of something else is no run")
    func hears() async throws {
        let bench = try Bench(FakeRefreshJob(usesModel: false)), runner = bench.runner()
        bench.choose { $0.when = .whenChanged }
        #expect(await runner.runDue() == nil)
        #expect(await !runner.heard(["b.md"]))
        #expect(await runner.heard(["b.md", "a.md"]))
        #expect(await runner.runDue() == Self.at(21, 6).addingTimeInterval(20))
        bench.clock.add(minutes: 1)
        #expect(await runner.runDue() == nil)
        #expect(bench.job.sends == 1 && bench.job.asks == 0)
        // Saved again with the same content.
        await runner.heard([])
        bench.clock.add(minutes: 1)
        _ = await runner.runDue()
        #expect(try bench.runs().map(\.outcome) == [.done])
    }

    @Test("The next start goes on where the last one ended")
    func restart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("refresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = RefreshLedger.url(besideIndex: folder.appendingPathComponent("index.sqlite")).path
        let bench = try Bench(path: path)
        _ = await bench.runner().runDue()
        bench.clock.set(Self.at(21, 7))
        _ = await bench.runner().runDue()
        bench.ledger.close()

        let again = try Bench(path: path)
        again.clock.set(Self.at(22, 8))
        #expect(await again.runner().runDue() == Self.at(23, 7))
        #expect(again.job.sends == 0)
        #expect(try again.runs().map(\.tokens) == [0, 4_200])

        // Another vault has its own.
        let other = try RefreshLedger(path: path, vaultRoot: URL(fileURLWithPath: "/tmp/another"))
        #expect(try other.runs(job: "job").isEmpty)
        #expect(try other.past(job: "job") == nil)
        // No name of a file is in it.
        again.ledger.close()
        other.close()
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        #expect(bytes.range(of: Data("a.md".utf8)) == nil && bytes.range(of: Data("a vault".utf8)) == nil)
    }

    @Test("Context ended in the middle of a run: the next start does not begin with it again")
    func crash() async throws {
        let bench = try Bench(), clock = bench.clock
        final class Peek: Sendable { let retry = Mutex<Date?>(nil) }
        struct Dies: RefreshJob {
            let id = "job", title = "", about = "", usesModel = false, times: [RefreshWhen] = []
            let ledger: RefreshLedger, peek: Peek
            func read(_ question: RefreshQuestion) async throws -> RefreshReading { RefreshReading([RefreshInput(id: "a", hash: "1")]) }
            func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone {
                let past = try ledger.past(job: id)
                peek.retry.withLock { $0 = past?.retryAt }
                return RefreshDone(changes: 0)
            }
        }
        let peek = Peek()
        let runner = RefreshRunner(jobs: [Dies(ledger: bench.ledger, peek: peek)], ledger: bench.ledger, rules: { RefreshSettings() }, now: { clock.now }, calendar: { Self.calendar })
        await runner.run("job")
        #expect(peek.retry.withLock { $0 } == Self.at(21, 6, 5))
    }

    @Test("A clock that was a month ahead and is right again does not stop a job", arguments: [RefreshWhen.every(minutes: 60), .daily(hour: 7, weekdaysOnly: false), .weekly(weekday: 1, hour: 21)])
    func clockPutBack(_ when: RefreshWhen) async throws {
        let bench = try Bench(FakeRefreshJob(usesModel: false)), runner = bench.runner(), right = Self.at(1, 8)
        bench.choose { ($0.when, $0.onlyIfChanged) = (when, false) }
        bench.clock.set(right.addingTimeInterval(30 * 86_400))
        await runner.run("job")
        bench.clock.set(right)
        // Woken every 15 minutes at the latest, as `RefreshCenter` does it.
        while bench.clock.now < right.addingTimeInterval(8 * 86_400) {
            _ = await runner.runDue()
            bench.clock.add(minutes: 15)
        }
        #expect(bench.job.sends > 1)
    }

    /// Waits until it is told to end, whatever else happens.
    private final class Stuck: RefreshJob {
        let id = "stuck", title = "", about = "", usesModel = false, times: [RefreshWhen] = []
        let starts = Mutex(0)
        private let ends = AsyncStream.makeStream(of: Void.self)
        func end() { ends.continuation.finish() }
        func read(_ question: RefreshQuestion) async throws -> RefreshReading {
            starts.withLock { $0 += 1 }
            for await _ in ends.stream {}
            return RefreshReading([RefreshInput(id: "a", hash: "1")])
        }
        func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone { RefreshDone(changes: 3) }
    }

    @Test("A job that never ends counts as failed, holds no other up and is not started twice", .timeLimit(.minutes(1)))
    func neverEnds() async throws {
        let stuck = Stuck(), other = FakeRefreshJob(usesModel: false), clock = RefreshClock(Self.at(21, 6)), ledger = try RefreshLedger(path: nil, vaultRoot: URL(fileURLWithPath: "/tmp/v"))
        var rules = RefreshSettings()
        for id in [stuck.id, other.id] { rules.jobs[id] = RefreshChoice(); rules.jobs[id]?.when = .every(minutes: 60) }
        let runner = RefreshRunner(jobs: [stuck, other], ledger: ledger, rules: { [rules] in rules }, now: { clock.now }, calendar: { Self.calendar }, limit: .milliseconds(200))
        defer { stuck.end() }
        _ = await runner.runDue()
        for hour in 7...9 {
            clock.set(Self.at(21, hour))
            _ = await runner.runDue()
        }
        #expect(try ledger.runs(job: other.id).count == 3)
        #expect(stuck.starts.withLock { $0 } == 1)
        #expect(try ledger.runs(job: stuck.id) == [RefreshRun(at: Self.at(21, 7), outcome: .failed, reason: .failed)])
        let state = await runner.states().first
        #expect(state?.isRunning == false && state?.past.failures == 1)

        // It does end after all, and says how it went.
        stuck.end()
        for _ in 0..<2_000 where try ledger.runs(job: stuck.id).count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try ledger.runs(job: stuck.id).first?.changes == 3)
        #expect(await runner.run(stuck.id)?.outcome == .unchanged)
    }

    @Test("Only the last runs are kept")
    func most() throws {
        let ledger = try RefreshLedger(path: nil, vaultRoot: URL(fileURLWithPath: "/tmp/v"))
        for n in 0..<(RefreshLedger.mostRuns + 5) { try ledger.record(RefreshRun(at: Self.at(21, 6), outcome: .done, tokens: n), job: "job") }
        try ledger.record(RefreshRun(at: Self.at(21, 6), outcome: .done), job: "another")
        #expect(try ledger.runs(job: "job").count == RefreshLedger.mostRuns)
        #expect(try ledger.runs(job: "job").first?.tokens == RefreshLedger.mostRuns + 4)
        #expect(try ledger.runs(job: "another").count == 1)
    }
}
