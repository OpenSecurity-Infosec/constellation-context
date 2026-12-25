@testable import ContextMeter
import ContextAI
import ContextDomain
import ContextSQLite
import Foundation
import Testing

// MARK: - Helpers

func tempUsagePath() -> String {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("context-meter-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("usage.sqlite").path
}

func tempDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, timeZone: TimeZone) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    guard let date = calendar.date(from: components) else { fatalError("bad test date") }
    return date
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var now: Date { lock.lock(); defer { lock.unlock() }; return current }
    func set(_ date: Date) { lock.lock(); current = date; lock.unlock() }
}

final class RulesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UsageRules
    init(_ value: UsageRules) { self.value = value }
    var rules: UsageRules { lock.lock(); defer { lock.unlock() }; return value }
    func update(_ newValue: UsageRules) { lock.lock(); value = newValue; lock.unlock() }
}

final class ConfirmBox: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Bool
    private(set) var calls = 0
    init(_ answer: Bool) { self.answer = answer }
    func confirm(_ tokens: Int) async -> Bool {
        lock.withLock {
            calls += 1
            return answer
        }
    }
}

final class CountingTransport: ModelTransport, @unchecked Sendable {
    var status = 200
    var usageJSON = #"{"prompt_tokens":10,"completion_tokens":5,"cost":0.001}"#
    var failure: Error?
    var delay: Duration?

    private let lock = NSLock()
    private var postCallsStorage = 0
    private var streamCallsStorage = 0
    private var enteredStorage = false

    var postCalls: Int { lock.lock(); defer { lock.unlock() }; return postCallsStorage }
    var streamCalls: Int { lock.lock(); defer { lock.unlock() }; return streamCallsStorage }
    var entered: Bool { lock.lock(); defer { lock.unlock() }; return enteredStorage }

    var calls: Int { postCalls + streamCalls }

    private func payload() -> Data {
        Data(#"{"model":"srv-1","choices":[{"message":{"content":"ok"}}],"usage":"#.utf8 + Data(usageJSON.utf8) + Data("}".utf8))
    }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        lock.withLock {
            postCallsStorage += 1
            enteredStorage = true
        }
        if let delay { try await Task.sleep(for: delay) }
        if let failure { throw failure }
        return (status, payload())
    }

    func stream(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) -> AsyncThrowingStream<Data, Error> {
        lock.lock()
        streamCallsStorage += 1
        enteredStorage = true
        lock.unlock()
        let failure = self.failure
        let delay = self.delay
        let usage = self.usageJSON
        return AsyncThrowingStream { continuation in
            let task = Task {
                if let delay { try? await Task.sleep(for: delay) }
                if let failure {
                    continuation.finish(throwing: failure)
                    return
                }
                continuation.yield(Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n".utf8))
                continuation.yield(Data("data: {\"choices\":[],\"usage\":\(usage)}\n".utf8))
                continuation.yield(Data("data: [DONE]\n".utf8))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

func eventually(timeout: Duration = .seconds(60), _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

func makeRules(dailyLimit: Int = 250_000, askOver: Int = 0, atLimit: AtLimit = .pauseBackground) -> UsageRules {
    var rules = UsageRules()
    rules.dailyLimit = dailyLimit
    rules.askOver = askOver
    rules.atLimit = atLimit
    return rules
}

struct MeterHarness {
    var meter: Meter
    var recorder: UsageRecorder
    var clock: FakeClock
    var calendar: Calendar
    var path: String

    func client(transport: CountingTransport) -> ModelClient {
        ModelClient(apiKey: "k", transport: transport, usageSink: meter.makeSink(), gate: meter.makeGate())
    }

    func storedRows() throws -> [UsageRow] {
        // The bounded flush is 1 s; poll it (it returns at once once
        // the worker has drained) instead of assuming one round is
        // enough on a busy machine.
        for _ in 0..<600 {
            if recorder.flush() { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return try UsageStore(path: path).rows()
    }
}

func makeHarness(
    rules: UsageRules,
    at date: Date,
    calendar: Calendar,
    confirm: ConfirmBox = ConfirmBox(false),
    path: String = tempUsagePath()
) -> MeterHarness {
    let recorder = UsageRecorder(path: path)
    let box = RulesBox(rules)
    let clock = FakeClock(date)
    let meter = Meter(
        recorder: recorder,
        rules: rules,
        confirm: { tokens in await confirm.confirm(tokens) },
        now: { clock.now },
        timeZone: { calendar.timeZone }
    )
    return MeterHarness(meter: meter, recorder: recorder, clock: clock, calendar: calendar, path: path)
}

/// Waits until the store worker's first load has landed, the way
/// app launch precedes any burst of calls.
func awaitTotalsLoaded(_ meter: Meter, day: String) async {
    for _ in 0..<600 {
        if await meter.accounted(forDay: day) != nil { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("confirmed totals never loaded")
}

func record(_ job: ModelJob, _ model: String, input: Int, output: Int, cost: Int? = nil, estimated: Bool = false, outcome: ModelOutcome = .completed) -> UsageRecord {
    UsageRecord(job: job, model: model, use: TokenUse(input: input, output: output, costMicros: cost, estimated: estimated), outcome: outcome)
}

// MARK: - Usage store

@Suite struct UsageStoreTests {
    @Test func rowsSurviveCloseAndReopen() throws {
        let path = tempUsagePath()
        let first = try UsageStore(path: path)
        _ = try first.append(record(.ask, "m1", input: 40, output: 10, cost: 900), at: tempDate(2026, 12, 24, 9, timeZone: TimeZone(secondsFromGMT: 0)!), day: "2026-12-24")
        first.close()

        let reopened = try UsageStore(path: path)
        #expect(try reopened.totalTokens(day: "2026-12-24") == 50)
        #expect(try reopened.rowCount() == 1)
        #expect(try reopened.rows().first?.model == "m1")
    }

    @Test func inMemoryStoreWorks() throws {
        let store = try UsageStore()
        #expect(try store.totalTokens(day: "2026-12-24") == 0)
        _ = try store.append(record(.suggest, "m1", input: 3, output: 4), at: Date(), day: "2026-12-24")
        #expect(try store.totalTokens(day: "2026-12-24") == 7)
    }

    @Test func newerVersionFileIsLeftUntouched() throws {
        let path = tempUsagePath()
        let first = try UsageStore(path: path)
        let call = record(.ask, "m1", input: 5, output: 5, cost: 1)
        _ = try first.append(call, at: Date(), day: "2026-12-24")
        first.close()

        let raw = try SQLiteDatabase(path: path)
        try raw.setUserVersion(99)
        raw.close()
        let bytesBefore = try Data(contentsOf: URL(fileURLWithPath: path))

        #expect(throws: SQLiteError.newerVersion(found: 99, supported: 1)) {
            _ = try UsageStore(path: path)
        }
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytesBefore)

        let rawAgain = try SQLiteDatabase(path: path)
        try rawAgain.setUserVersion(1)
        rawAgain.close()
        #expect(try UsageStore(path: path).rowCount() == 1)
    }

    @Test func byJobReportsUnpricedInsteadOfZeroCost() throws {
        let store = try UsageStore()
        _ = try store.append(record(.ask, "m1", input: 60, output: 40, cost: 2500), at: Date(), day: "2026-12-24")
        _ = try store.append(record(.ask, "m1", input: 10, output: 10), at: Date(), day: "2026-12-24")
        _ = try store.append(record(.suggest, "m2", input: 5, output: 5, cost: 100), at: Date(), day: "2026-12-24")
        _ = try store.append(record(.ask, "m1", input: 700, output: 300, cost: 9), at: Date(), day: "2026-12-25")

        let usages = try store.byJob(fromDay: "2026-12-24", throughDay: "2026-12-24")
        let ask = usages.first { $0.job == .ask }
        #expect(ask?.tokens == 120)
        #expect(ask?.unpriced == 1)
        #expect(ask?.costMicros == nil)
        let suggest = usages.first { $0.job == .suggest }
        #expect(suggest?.tokens == 10)
        #expect(suggest?.unpriced == 0)
        #expect(suggest?.costMicros == 100)
    }

    @Test func byModelSharesTakenSuggestions() throws {
        let store = try UsageStore()
        var calls: [UsageRecord] = []
        for _ in 0..<3 {
            let call = record(.suggest, "m1", input: 20, output: 5, cost: 10)
            calls.append(call)
            _ = try store.append(call, at: Date(), day: "2026-12-24")
        }
        _ = try store.append(record(.fillIn, "m1", input: 100, output: 100, cost: 10), at: Date(), day: "2026-12-24")
        _ = try store.append(record(.suggest, "m2", input: 20, output: 5, cost: 10), at: Date(), day: "2026-12-24")

        #expect(try store.markOutcome(callID: calls[0].callID, outcome: .taken))
        #expect(try store.markOutcome(callID: calls[1].callID, outcome: .taken))
        #expect(try store.markOutcome(callID: calls[2].callID, outcome: .passed))
        // First mark wins; unknown calls are not marked.
        #expect(try !store.markOutcome(callID: calls[0].callID, outcome: .passed))
        #expect(try !store.markOutcome(callID: UUID(), outcome: .taken))

        let usages = try store.byModel(fromDay: "2026-12-24", throughDay: "2026-12-24")
        let m1 = usages.first { $0.model == "m1" }
        #expect(m1?.tokens == 275)
        #expect(m1?.taken == 2)
        #expect(m1?.passed == 1)
        #expect(m1?.shown == 3)
        #expect(abs((m1?.takenShare ?? -1) - (2.0 / 3.0)) < 0.0001)
        let m2 = usages.first { $0.model == "m2" }
        #expect(m2?.takenShare == nil)
    }

    @Test func csvExportQuotesAndHasNoText() throws {
        let store = try UsageStore()
        let noteID = UUID()
        var weird = record(.suggest, "mo,del \"x\"", input: 12, output: 3, cost: 42)
        weird.noteID = noteID
        _ = try store.append(weird, at: tempDate(2026, 12, 24, 9, 30, timeZone: TimeZone(secondsFromGMT: 0)!), day: "2026-12-24")
        _ = try store.append(record(.ask, "plain", input: 1, output: 2, estimated: true, outcome: .failed), at: Date(), day: "2026-12-24")

        let csv = try store.csvExport()
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.first == UsageStore.columns.joined(separator: ","))
        #expect(csv.contains("\"mo,del \"\"x\"\"\""))
        #expect(csv.contains(noteID.uuidString))
        #expect(lines.count == 4)  // header, two rows, trailing newline
        #expect(try store.rows().last?.outcome == "failed")
        #expect(try store.rows().last?.estimated == true)
        #expect(try store.rows().last?.costMicros == nil)
    }

    @Test func storedRowsFiltersInSQLByDayRange() throws {
        let store = try UsageStore()
        _ = try store.append(record(.ask, "m", input: 1, output: 1), at: Date(), day: "2026-12-24")
        _ = try store.append(record(.ask, "m", input: 2, output: 2), at: Date(), day: "2026-12-25")
        _ = try store.append(record(.ask, "m", input: 3, output: 3), at: Date(), day: "2026-12-26")
        let rows = try store.storedRows(fromDay: "2026-12-24", throughDay: "2026-12-25")
        #expect(rows.map(\.day) == ["2026-12-24", "2026-12-25"])
        #expect(try store.dayTotals() == ["2026-12-24": 2, "2026-12-25": 4, "2026-12-26": 6])
    }

    @Test func recorderKeepsOrderAndFlushes() throws {
        let path = tempUsagePath()
        let recorder = UsageRecorder(path: path)
        let calls = (0..<5).map { _ in record(.ask, "m", input: 1, output: 1, cost: 1) }
        for call in calls {
            recorder.enqueue(call, at: Date(), day: "2026-12-24")
        }
        #expect(recorder.flush())
        #expect(recorder.retainedCount == 0)
        let rows = try UsageStore(path: path).rows()
        #expect(rows.map(\.callID) == calls.map(\.callID))
    }
}

// MARK: - Meter through the model client

@Suite struct MeterClientTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    var noon: Date { tempDate(2026, 12, 24, 12, timeZone: TimeZone(identifier: "America/New_York")!) }

    @Test func transportCallsAndRowsMatchAcrossOutcomes() async throws {
        // Success.
        do {
            let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar)
            let fake = CountingTransport()
            _ = try await harness.client(transport: fake).complete(job: .ask, system: "", user: "")
            #expect(fake.calls == 1)
            #expect(try harness.storedRows().count == fake.calls)
        }
        // Failure status.
        do {
            let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar)
            let fake = CountingTransport()
            fake.status = 502
            await #expect(throws: ModelError.self) {
                try await harness.client(transport: fake).complete(job: .ask, system: "prompt text", user: "")
            }
            #expect(fake.calls == 1)
            #expect(try harness.storedRows().count == fake.calls)
        }
        // Cancelled partway: an estimated row, never zero.
        do {
            let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar)
            let fake = CountingTransport()
            fake.delay = .seconds(60)
            let task = Task { try await harness.client(transport: fake).complete(job: .suggest, system: "prompt text here", user: "") }
            #expect(await eventually { fake.entered })
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            let rows = try harness.storedRows()
            #expect(fake.calls == 1)
            #expect(rows.count == 1)
            #expect(rows.first?.estimated == true)
            #expect(rows.first?.outcome == "cancelled")
            // The full reserved estimate: 4 prompt tokens + 4096 uncapped allowance.
            #expect(rows.first?.total == 4100)
        }
        // Timeout.
        do {
            let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar)
            let fake = CountingTransport()
            fake.delay = .seconds(60)
            await #expect(throws: ModelError.timedOut) {
                try await harness.client(transport: fake).complete(job: .ask, system: "prompt", user: "", timeout: 0.05)
            }
            #expect(fake.calls == 1)
            let timeoutRows = try harness.storedRows()
            #expect(timeoutRows.count == fake.calls)
            // 2 prompt tokens + 4096 uncapped allowance, stored estimated.
            #expect(timeoutRows.first?.total == 4098)
            #expect(timeoutRows.first?.estimated == true)
        }
        // Streaming success.
        do {
            let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar)
            let fake = CountingTransport()
            var final: ModelReply?
            for try await event in harness.client(transport: fake).completeStreaming(job: .suggest, system: "", user: "") {
                if case .completed(let reply) = event { final = reply }
            }
            #expect(final?.text == "ok")
            #expect(fake.calls == 1)
            #expect(try harness.storedRows().count == fake.calls)
        }
        // Refused by the meter gate: no transport call, no row.
        do {
            let harness = makeHarness(rules: makeRules(dailyLimit: 10, atLimit: .pauseAll), at: noon, calendar: calendar)
            let fake = CountingTransport()
            await #expect(throws: ModelError.self) {
                try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "", maxOutputTokens: 100)
            }
            #expect(fake.calls == 0)
            #expect(try harness.storedRows().count == 0)
        }
    }

    @Test func livingNoteWaitsAtLimitWhileSuggestRuns() async throws {
        let harness = makeHarness(rules: makeRules(dailyLimit: 1000), at: noon, calendar: calendar)
        await awaitTotalsLoaded(harness.meter, day: "2026-12-24")
        let fake = CountingTransport()
        fake.usageJSON = #"{"prompt_tokens":600,"completion_tokens":400,"cost":0.01}"#
        _ = try await harness.client(transport: fake).complete(job: .ask, system: "", user: "")

        let expectedTomorrow = tempDate(2026, 12, 25, 0, timeZone: calendar.timeZone)
        do {
            _ = try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "", maxOutputTokens: 10)
            Issue.record("expected waitsUntil")
        } catch let error as ModelError {
            #expect(error == .waitsUntil(expectedTomorrow))
        }
        #expect(fake.calls == 1)

        // Foreground work still runs under pauseBackground.
        _ = try await harness.client(transport: fake).complete(job: .suggest, system: "", user: "", maxOutputTokens: 10)
        #expect(fake.calls == 2)
    }

    @Test func fiftyConcurrentCallsLetExactlyTenThrough() async throws {
        let harness = makeHarness(rules: makeRules(dailyLimit: 1000, atLimit: .pauseAll), at: noon, calendar: calendar)
        let fake = CountingTransport()
        fake.delay = .milliseconds(500)
        let client = harness.client(transport: fake)
        await awaitTotalsLoaded(harness.meter, day: "2026-12-24")

        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    do {
                        _ = try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 100)
                        return true
                    } catch {
                        return false
                    }
                }
            }
            var outcomes: [Bool] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }
        #expect(results.filter { $0 }.count == 10)
        #expect(fake.postCalls == 10)
        #expect(try harness.storedRows().count == 10)
    }

    @Test func reservationIsReplacedByTheRealCount() async throws {
        let harness = makeHarness(rules: makeRules(dailyLimit: 1000, atLimit: .pauseAll), at: noon, calendar: calendar)
        let fake = CountingTransport()
        fake.usageJSON = #"{"prompt_tokens":55,"completion_tokens":5}"#
        let client = harness.client(transport: fake)
        let day = Meter.dayString(noon, timeZone: calendar.timeZone)
        await awaitTotalsLoaded(harness.meter, day: day)

        fake.delay = .seconds(2)
        let slow = Task { try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 100) }
        #expect(await eventually { fake.entered })
        fake.delay = nil
        // Nine quick calls settle at 60 each; the slow call's 100-token
        // reservation is still counted: 9*60 + 100 = 640.
        for _ in 0..<9 {
            _ = try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 100)
        }
        #expect(await harness.meter.accounted(forDay: day) == 640)
        // A 400-token call would take the day to 1040 while the slow
        // call is merely reserved, so it waits.
        await #expect(throws: ModelError.self) {
            try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 400)
        }
        _ = try await slow.value
        // Now the real 60 replaced the reservation: 600, and the same
        // 400-token call fits exactly.
        #expect(await harness.meter.accounted(forDay: day) == 600)
        _ = try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 400)
    }
}

// MARK: - Limits, days, broken store

@Suite struct MeterLimitTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    var noon: Date { tempDate(2026, 12, 24, 12, timeZone: TimeZone(identifier: "America/New_York")!) }

    @Test func askOverAsksForegroundAndNeverBackground() async throws {
        // Foreground, declined: refused with a sentence, nothing sent.
        do {
            let confirm = ConfirmBox(false)
            let harness = makeHarness(rules: makeRules(askOver: 100), at: noon, calendar: calendar, confirm: confirm)
            let fake = CountingTransport()
            await #expect(throws: ModelError.self) {
                try await harness.client(transport: fake).complete(job: .ask, system: "", user: "", maxOutputTokens: 200)
            }
            #expect(confirm.calls == 1)
            #expect(fake.calls == 0)
            #expect(try harness.storedRows().count == 0)
        }
        // Foreground, accepted: the call runs.
        do {
            let confirm = ConfirmBox(true)
            let harness = makeHarness(rules: makeRules(askOver: 100), at: noon, calendar: calendar, confirm: confirm)
            let fake = CountingTransport()
            _ = try await harness.client(transport: fake).complete(job: .ask, system: "", user: "", maxOutputTokens: 200)
            #expect(confirm.calls == 1)
            #expect(fake.calls == 1)
        }
        // Background above askOver: never asks, waits typed.
        do {
            let confirm = ConfirmBox(true)
            let harness = makeHarness(rules: makeRules(askOver: 100), at: noon, calendar: calendar, confirm: confirm)
            let fake = CountingTransport()
            do {
                _ = try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "", maxOutputTokens: 200)
                Issue.record("expected tooLargeNeedsApproval")
            } catch let error as ModelError {
                #expect(error == .tooLargeNeedsApproval(estimate: 200))
            }
            #expect(confirm.calls == 0)
            #expect(fake.calls == 0)
        }
    }

    @Test func zeroDailyLimitMeansUnlimitedAndZeroAskOverMeansNeverAsk() async throws {
        let confirm = ConfirmBox(false)
        let harness = makeHarness(rules: makeRules(dailyLimit: 0, askOver: 0, atLimit: .pauseAll), at: noon, calendar: calendar, confirm: confirm)
        let fake = CountingTransport()
        fake.usageJSON = #"{"prompt_tokens":900,"completion_tokens":900}"#
        for _ in 0..<3 {
            _ = try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "", maxOutputTokens: 5000)
        }
        #expect(fake.calls == 3)
        #expect(confirm.calls == 0)
    }

    @Test func warnOnlyRunsPastTheLimit() async throws {
        let harness = makeHarness(rules: makeRules(dailyLimit: 10, atLimit: .warnOnly), at: noon, calendar: calendar)
        let fake = CountingTransport()
        _ = try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "", maxOutputTokens: 100)
        #expect(fake.calls == 1)
    }

    @Test func changedLimitAppliesToTheNextCall() async throws {
        let clock = FakeClock(noon)
        let recorder = UsageRecorder(path: tempUsagePath())
        let meter = Meter(recorder: recorder, rules: makeRules(dailyLimit: 1000, atLimit: .pauseAll), confirm: { _ in false }, now: { clock.now }, timeZone: { calendar.timeZone })
        let fake = CountingTransport()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: meter.makeSink(), gate: meter.makeGate())
        await awaitTotalsLoaded(meter, day: "2026-12-24")
        _ = try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 100)

        meter.updateRules(makeRules(dailyLimit: 10, atLimit: .pauseAll))
        await #expect(throws: ModelError.self) {
            try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 100)
        }
        #expect(fake.calls == 1)

        meter.updateRules(makeRules(dailyLimit: 250_000, atLimit: .pauseAll))
        _ = try await client.complete(job: .ask, system: "", user: "", maxOutputTokens: 100)
        #expect(fake.calls == 2)
    }

    @Test func dstDaysWaitUntilTheRightMidnight() async throws {
        // Spring forward: 2026-03-08 in New York is 23 hours long.
        do {
            let start = tempDate(2026, 3, 8, 1, 30, timeZone: TimeZone(identifier: "America/New_York")!)
            let harness = makeHarness(rules: makeRules(dailyLimit: 10, atLimit: .pauseAll), at: start, calendar: calendar)
            await awaitTotalsLoaded(harness.meter, day: "2026-03-08")
            let fake = CountingTransport()
            do {
                _ = try await harness.client(transport: fake).complete(job: .ask, system: "", user: "", maxOutputTokens: 100)
                Issue.record("expected waitsUntil")
            } catch let error as ModelError {
                #expect(error == .waitsUntil(tempDate(2026, 3, 9, 0, timeZone: calendar.timeZone)))
            }
            #expect(Meter.dayString(start, timeZone: calendar.timeZone) == "2026-03-08")
        }
        // Fall back: 2026-11-01 is 25 hours long.
        do {
            let start = tempDate(2026, 11, 1, 0, 30, timeZone: TimeZone(identifier: "America/New_York")!)
            let harness = makeHarness(rules: makeRules(dailyLimit: 10, atLimit: .pauseAll), at: start, calendar: calendar)
            await awaitTotalsLoaded(harness.meter, day: "2026-11-01")
            let fake = CountingTransport()
            do {
                _ = try await harness.client(transport: fake).complete(job: .ask, system: "", user: "", maxOutputTokens: 100)
                Issue.record("expected waitsUntil")
            } catch let error as ModelError {
                #expect(error == .waitsUntil(tempDate(2026, 11, 2, 0, timeZone: calendar.timeZone)))
            }
            #expect(Meter.dayString(start, timeZone: calendar.timeZone) == "2026-11-01")
        }
    }

    @Test func callFinishingAfterMidnightCountsForItsStartDay() async throws {
        let beforeMidnight = tempDate(2026, 12, 24, 23, 59, timeZone: TimeZone(identifier: "America/New_York")!)
        let harness = makeHarness(rules: makeRules(), at: beforeMidnight, calendar: calendar)
        let fake = CountingTransport()
        fake.delay = .milliseconds(400)
        let task = Task { try await harness.client(transport: fake).complete(job: .ask, system: "", user: "") }
        #expect(await eventually { fake.entered })
        harness.clock.set(tempDate(2026, 12, 25, 0, 1, timeZone: TimeZone(identifier: "America/New_York")!))
        _ = try await task.value

        let rows = try harness.storedRows()
        #expect(rows.count == 1)
        #expect(rows.first?.day == "2026-12-24")
        // 10 in + 5 out from the fake payload, on the start day only.
        #expect(await harness.meter.accounted(forDay: "2026-12-24") == 15)
        #expect(await harness.meter.accounted(forDay: "2026-12-25") == 0)
    }

    @Test func brokenUsageFileForegroundRunsBackgroundWaitsAndNothingIsLostOrReplaced() async throws {
        let path = tempUsagePath()
        let garbage = Data("this is not a sqlite file".utf8)
        try garbage.write(to: URL(fileURLWithPath: path))

        let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar, path: path)
        let fake = CountingTransport()
        _ = try await harness.client(transport: fake).complete(job: .suggest, system: "", user: "")
        #expect(fake.calls == 1)
        #expect(!harness.recorder.flush())
        #expect(harness.recorder.retainedCount == 1)

        do {
            _ = try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "")
            Issue.record("expected usageStoreUnavailable")
        } catch let error as ModelError {
            #expect(error == .usageStoreUnavailable)
        }
        #expect(fake.calls == 1)
        // The damaged file was not deleted or recreated.
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == garbage)
    }

    @Test func markOutcomeThroughMeterReachesStoredRow() async throws {
        let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar)
        let fake = CountingTransport()
        let reply = try await harness.client(transport: fake).complete(job: .suggest, system: "", user: "")
        #expect(harness.recorder.flush())
        #expect(harness.meter.markOutcome(callID: reply.callID, outcome: .taken))
        #expect(try harness.storedRows().first?.outcome == "taken")
        let stored = try harness.storedRows()
        #expect(stored.first?.callID == reply.callID)
    }
}

// MARK: - Review fixes (written to fail on the pre-fix code)

final class ZoneBox: @unchecked Sendable {
    private let lock = NSLock()
    private var zone: TimeZone
    init(_ zone: TimeZone) { self.zone = zone }
    var current: TimeZone { lock.lock(); defer { lock.unlock() }; return zone }
    func set(_ newZone: TimeZone) { lock.lock(); zone = newZone; lock.unlock() }
}

final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var stored: Bool?
    func set(_ newValue: Bool) { lock.lock(); value = true; stored = newValue; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    var result: Bool? { lock.lock(); defer { lock.unlock() }; return stored }
}

@Suite struct ReviewFixTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    var noon: Date { tempDate(2026, 12, 24, 12, timeZone: TimeZone(identifier: "America/New_York")!) }

    @Test func csvNeutralizesFormulaCellsButNotNumbers() throws {
        #expect(UsageStore.csvField("=2+5+cmd") == "'=2+5+cmd")
        #expect(UsageStore.csvField("+cmd") == "'+cmd")
        #expect(UsageStore.csvField("-cmd") == "'-cmd")
        #expect(UsageStore.csvField("@cmd") == "'@cmd")
        #expect(UsageStore.csvField("\tcmd") == "'\tcmd")
        #expect(UsageStore.csvField("-123") == "-123")
        #expect(UsageStore.csvField("+3.5") == "+3.5")
        #expect(UsageStore.csvField("\r\nx") == "\"'\r\nx\"")
        #expect(UsageStore.csvField("\"e\u{301}") == "\"\"\"e\u{301}\"")
    }

    @Test func dayStringIsGregorianInTheZone() {
        // The day key comes from a Gregorian calendar in the given
        // zone; a Buddhist-calendar year (2569) can never leak in.
        #expect(Meter.dayString(noon, timeZone: TimeZone(identifier: "America/New_York")!) == "2026-12-24")
        #expect(Meter.dayString(noon, timeZone: TimeZone(identifier: "Asia/Tokyo")!) == "2026-12-25")
    }

    @Test func nextDayIsFirstMomentWhenMidnightIsSkipped() {
        // Pacific/Apia skipped 2011-12-30 entirely (date-line move):
        // "tomorrow" after Dec 29 is Dec 31 00:00, the first moment
        // of the next day that exists.
        let apia = TimeZone(identifier: "Pacific/Apia")!
        let before = tempDate(2011, 12, 29, 10, timeZone: apia)
        #expect(Meter.startOfNextDay(after: before, timeZone: apia) == tempDate(2011, 12, 31, 0, timeZone: apia))
        #expect(Meter.dayString(before, timeZone: apia) == "2011-12-29")
    }

    @Test func gateAnswersWhileFileIsLocked() async throws {
        let path = tempUsagePath()
        _ = try UsageStore(path: path)
        let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar, path: path)
        #expect(await eventually { harness.recorder.isPersistent })

        let raw = try SQLiteDatabase(path: path)
        try raw.execute("BEGIN EXCLUSIVE")
        let fake = CountingTransport()
        fake.delay = .seconds(60)
        let task = Task { try await harness.client(transport: fake).complete(job: .suggest, system: "", user: "") }
        // Order, not duration: the transport must be entered while the
        // exclusive lock is still held. Polling stops well short of the
        // 5 s SQLite busy timeout the old seeding read waited out.
        let enteredWhileLocked = await eventually(timeout: .seconds(3)) { fake.entered }
        try? raw.execute("ROLLBACK")
        raw.close()
        #expect(enteredWhileLocked)
        task.cancel()
        _ = try? await task.value
    }

    @Test func flushIsBoundedAndWritesSidefile() async throws {
        let path = tempUsagePath()
        _ = try UsageStore(path: path)
        let recorder = UsageRecorder(path: path)
        #expect(await eventually { recorder.isPersistent })

        let raw = try SQLiteDatabase(path: path)
        try raw.execute("BEGIN EXCLUSIVE")
        for _ in 0..<3 {
            recorder.enqueue(record(.ask, "m", input: 10, output: 5, cost: 1), at: Date(), day: "2026-12-24")
        }
        let done = FlagBox()
        let flushTask = Task {
            let result = recorder.flush()
            done.set(result)
            return result
        }
        let finishedPromptly = await eventually(timeout: .seconds(3)) { done.isSet }
        try? raw.execute("ROLLBACK")
        raw.close()
        #expect(finishedPromptly)
        #expect(done.result == false)
        #expect(FileManager.default.fileExists(atPath: path + ".pending.json"))
        _ = await flushTask.value
    }

    @Test func fileDeletedWhileRunningIsReopened() async throws {
        let path = tempUsagePath()
        let recorder = UsageRecorder(path: path)
        let first = record(.ask, "m", input: 10, output: 5, cost: 1)
        recorder.enqueue(first, at: Date(), day: "2026-12-24")
        #expect(await eventually { recorder.flush() })

        try FileManager.default.removeItem(atPath: path)
        let second = record(.ask, "m", input: 20, output: 5, cost: 1)
        recorder.enqueue(second, at: Date(), day: "2026-12-24")
        #expect(await eventually { recorder.flush() })
        let rows = try UsageStore(path: path).rows()
        #expect(rows.map(\.callID) == [second.callID])
    }

    @Test func readOnlyDirectoryAtOpenRecovers() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-meter-ro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("usage.sqlite").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        let recorder = UsageRecorder(path: path)
        recorder.enqueue(record(.ask, "m", input: 10, output: 5, cost: 1), at: Date(), day: "2026-12-24")
        _ = recorder.flush()

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        recorder.enqueue(record(.ask, "m", input: 20, output: 5, cost: 1), at: Date(), day: "2026-12-24")
        #expect(await eventually { recorder.flush() })
        #expect(try UsageStore(path: path).rowCount() == 2)
    }
}

// MARK: - Unknown totals, side file, quit, compaction, zones

@Suite struct ReviewRecoveryTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    var noon: Date { tempDate(2026, 12, 24, 12, timeZone: TimeZone(identifier: "America/New_York")!) }

    @Test func unknownTotalWaitsBackgroundThenMeantimeCountsAreAddedOnTop() async throws {
        let path = tempUsagePath()
        try Data("not a database".utf8).write(to: URL(fileURLWithPath: path))
        let harness = makeHarness(rules: makeRules(dailyLimit: 1000), at: noon, calendar: calendar, path: path)
        let fake = CountingTransport()
        fake.usageJSON = #"{"prompt_tokens":600,"completion_tokens":0}"#

        // Foreground runs while the total is unknown, counted in memory.
        _ = try await harness.client(transport: fake).complete(job: .ask, system: "", user: "", maxOutputTokens: 10)
        #expect(fake.calls == 1)
        #expect(await harness.meter.accounted(forDay: "2026-12-24") == nil)

        // Background waits with its own reason, not "tomorrow".
        do {
            _ = try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "", maxOutputTokens: 10)
            Issue.record("expected usageStoreUnavailable")
        } catch let error as ModelError {
            #expect(error == .usageStoreUnavailable)
        }
        #expect(fake.calls == 1)

        // The file becomes usable with 300 tokens already stored.
        // No foreground call is needed: the worker retry loads it,
        // and the meantime's 600 is added on top (300 + 600 = 900),
        // so the background call fits under the 1,000 limit.
        try FileManager.default.removeItem(atPath: path)
        let repair = try UsageStore(path: path)
        _ = try repair.append(record(.ask, "m", input: 300, output: 0, cost: 1), at: noon, day: "2026-12-24")
        repair.close()

        var ran = false
        for _ in 0..<300 {
            do {
                _ = try await harness.client(transport: fake).complete(job: .livingNote, system: "", user: "", maxOutputTokens: 10)
                ran = true
                break
            } catch ModelError.usageStoreUnavailable {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        #expect(ran)
        // 300 stored + 600 meantime + 600 background call.
        var total: Int?
        for _ in 0..<300 {
            total = await harness.meter.accounted(forDay: "2026-12-24")
            if total == 1500 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(total == 1500)
    }

    @Test func sidefileImportsExactlyOnceAtNextLaunch() async throws {
        let path = tempUsagePath()
        _ = try UsageStore(path: path)
        let recorder = UsageRecorder(path: path)
        #expect(await eventually { recorder.isPersistent })
        let sidefile = path + ".pending.json"

        let raw = try SQLiteDatabase(path: path)
        try raw.execute("BEGIN EXCLUSIVE")
        for _ in 0..<3 {
            recorder.enqueue(record(.ask, "m", input: 10, output: 5, cost: 1), at: Date(), day: "2026-12-24")
        }
        #expect(!recorder.flush())
        #expect(FileManager.default.fileExists(atPath: sidefile))
        try? raw.execute("ROLLBACK")
        raw.close()

        // The rows also reach the database this session...
        #expect(await eventually { recorder.flush() })
        #expect(try UsageStore(path: path).rowCount() == 3)
        // ...so the next launch imports the side file without
        // duplicating (call_id is UNIQUE) and removes it.
        let relaunched = UsageRecorder(path: path)
        #expect(await eventually { !FileManager.default.fileExists(atPath: sidefile) })
        #expect(await eventually { relaunched.isPersistent })
        #expect(try UsageStore(path: path).rowCount() == 3)
    }

    @Test func quitSavesReservationsOfRunningCalls() async throws {
        let harness = makeHarness(rules: makeRules(), at: noon, calendar: calendar)
        let fake = CountingTransport()
        fake.delay = .seconds(60)
        let task = Task {
            try await harness.client(transport: fake).complete(job: .ask, system: "", user: "", maxOutputTokens: 100)
        }
        #expect(await eventually { fake.entered })

        let reservations = harness.meter.reservationRows()
        #expect(reservations.count == 1)
        #expect(reservations.first?.record.use.total == 100)
        #expect(reservations.first?.record.use.estimated == true)
        #expect(reservations.first?.record.outcome == .cancelled)
        #expect(harness.recorder.finishAtQuit(reservationRows: reservations))

        let rows = try harness.storedRows()
        #expect(rows.first?.callID == reservations.first?.record.callID)
        #expect(rows.first?.total == 100)
        #expect(rows.first?.outcome == "cancelled")
        task.cancel()
        _ = try? await task.value
    }

    @Test func retainedRowsCompactWithoutLosingCounts() async throws {
        let path = tempUsagePath()
        try Data("not a database".utf8).write(to: URL(fileURLWithPath: path))
        let recorder = UsageRecorder(path: path, retainedLimit: 5)
        for _ in 0..<12 {
            recorder.enqueue(record(.ask, "m", input: 10, output: 0, cost: 1), at: Date(), day: "2026-12-24")
        }
        // Twelve rows over the bound join per job/model/day (the
        // join runs when the bound is crossed, so at most a joined
        // row plus the rows since the last join remain).
        #expect(recorder.retainedCount <= 2)

        try FileManager.default.removeItem(atPath: path)
        #expect(await eventually { recorder.flush() })
        let rows = try UsageStore(path: path).rows()
        #expect(rows.count <= 2)
        #expect(rows.reduce(0) { $0 + $1.total } == 120)
    }

    @Test func timeZoneIsReadForEachCall() async throws {
        let boxes = ZoneBox(TimeZone(identifier: "America/New_York")!)
        let path = tempUsagePath()
        let recorder = UsageRecorder(path: path)
        let clock = FakeClock(tempDate(2026, 12, 24, 20, timeZone: TimeZone(identifier: "America/New_York")!))
        let meter = Meter(
            recorder: recorder, rules: makeRules(), confirm: { _ in false },
            now: { clock.now }, timeZone: { boxes.current }
        )
        let client = ModelClient(apiKey: "k", transport: CountingTransport(), usageSink: meter.makeSink(), gate: meter.makeGate())
        _ = try await client.complete(job: .suggest, system: "", user: "")
        #expect(await eventually { recorder.flush() })
        #expect(try UsageStore(path: path).rows().first?.day == "2026-12-24")

        // Same instant, new zone (the person travelled): Tokyo is
        // already on the 25th, and the next call is stamped so --
        // no relaunch needed.
        boxes.set(TimeZone(identifier: "Asia/Tokyo")!)
        _ = try await client.complete(job: .suggest, system: "", user: "")
        #expect(await eventually { recorder.flush() })
        #expect(try UsageStore(path: path).rows().last?.day == "2026-12-25")
    }

    @Test func busyAtFirstOpenRetriesAndConstructionDoesNotWait() async throws {
        let path = tempUsagePath()
        _ = try UsageStore(path: path)
        let raw = try SQLiteDatabase(path: path)
        try raw.execute("BEGIN EXCLUSIVE")

        // Constructing the recorder and meter while the file is
        // locked must not wait for it, and the open is retried
        // with back-off instead of being given up for the session.
        let recorder = UsageRecorder(path: path)
        let meter = Meter(recorder: recorder, rules: makeRules(), confirm: { _ in false }, timeZone: { calendar.timeZone })
        let fake = CountingTransport()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: meter.makeSink(), gate: meter.makeGate())
        let task = Task { try await client.complete(job: .suggest, system: "", user: "") }
        let enteredWhileLocked = await eventually(timeout: .seconds(3)) { fake.entered }
        #expect(enteredWhileLocked)
        _ = try? await task.value

        try? raw.execute("ROLLBACK")
        raw.close()
        #expect(await eventually { recorder.flush() })
        #expect(try UsageStore(path: path).rowCount() == 1)
    }
}
