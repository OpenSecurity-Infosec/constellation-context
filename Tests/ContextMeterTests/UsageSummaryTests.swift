@testable import ContextMeter
import ContextAI
import ContextDomain
import Foundation
import Testing

/// Card M3: the Usage tab's sums must equal the rows -- over
/// midnight, a time-zone change and a clock change (rows keep the
/// local day they started on) -- and the pause switch and CSV
/// export must behave. Made-up rows only, in a temp folder.

func summaryRow(
    _ id: Int64, day: String, job: String = "ask", input: Int, output: Int,
    cached: Int = 0, cost: Int? = nil, estimated: Bool = false, outcome: String? = nil
) -> UsageRow {
    UsageRow(
        id: id, callID: UUID(), at: "2026-12-24T15:41:00.000Z", day: day,
        job: ModelJob(rawValue: job), jobRaw: job, background: false, model: "m1",
        noteID: nil, tokensIn: input, tokensCached: cached, tokensOut: output,
        tokensThinking: 0, costMicros: cost, estimated: estimated, outcome: outcome
    )
}

@Suite struct UsageSummaryTests {
    @Test func emptyRowsAreZeroAndQuiet() {
        let days = UsageMonthSummary.dayStrings(fromDay: "2026-12-01", throughDay: "2026-12-03")
        let summary = UsageMonthSummary.make(rows: [], days: days)
        #expect(summary.isEmpty)
        #expect(summary.rowCount == 0)
        #expect(summary.totalTokens == 0)
        #expect(summary.costMicros == 0)
        #expect(summary.days.map(\.tokens) == [0, 0, 0])
        #expect(summary.jobs.isEmpty)
        #expect(summary.recent.isEmpty)
        #expect(summary.cachedShare == nil)
    }

    @Test func oneRowSumsToItselfEverywhere() {
        let summary = UsageMonthSummary.make(
            rows: [summaryRow(1, day: "2026-12-02", input: 100, output: 50, cached: 40, cost: 1_500)],
            days: ["2026-12-01", "2026-12-02", "2026-12-03"]
        )
        #expect(summary.totalTokens == 150)
        #expect(summary.costMicros == 1_500)
        #expect(summary.days.map(\.tokens) == [0, 150, 0])
        #expect(summary.jobs.first?.tokens == 150)
        #expect(summary.jobs.first?.costMicros == 1_500)
        #expect(summary.recent.first?.total == 150)
        #expect(summary.cachedShare == 40.0 / 100.0)
        #expect(summary.estimatedShare == 0)
    }

    @Test func manyRowsPartitionIntoDaysJobsAndMonth() {
        let rows = [
            summaryRow(1, day: "2026-12-01", job: "ask", input: 100, output: 50, cost: 1_000),
            summaryRow(2, day: "2026-12-01", job: "fillIn", input: 200, output: 100, cost: 2_000),
            summaryRow(3, day: "2026-12-02", job: "ask", input: 10, output: 5, cost: nil, estimated: true),
            summaryRow(4, day: "2026-12-02", job: "suggest", input: 30, output: 20, cost: 500, outcome: "taken"),
        ]
        let summary = UsageMonthSummary.make(rows: rows, days: ["2026-12-01", "2026-12-02"])
        #expect(summary.totalTokens == 515)
        #expect(summary.days.map(\.tokens) == [450, 65])
        #expect(summary.days.map(\.tokens).reduce(0, +) == summary.totalTokens)
        #expect(summary.jobs.map(\.tokens).reduce(0, +) == summary.totalTokens)
        // The unpriced row poisons only its own job's price, and the
        // month's: never shown as $0.
        #expect(summary.costMicros == nil)
        #expect(summary.jobs.first { $0.jobRaw == "ask" }?.costMicros == nil)
        #expect(summary.jobs.first { $0.jobRaw == "ask" }?.unpriced == 1)
        #expect(summary.jobs.first { $0.jobRaw == "fillIn" }?.costMicros == 2_000)
        #expect(summary.estimatedTokens == 15)
        #expect(summary.estimatedShare == 15.0 / 515.0)
        // Largest job first.
        #expect(summary.jobs.map(\.jobRaw) == ["fillIn", "ask", "suggest"])
        // Recent is newest first, by job and outcome, tokens only.
        #expect(summary.recent.map(\.id) == [4, 3, 2, 1])
        #expect(summary.recent.first?.outcome == "taken")
    }

    @Test func hundredThousandRowsSumEqualTheRows() {
        // Deterministic pseudo-random rows (an LCG, no fixed seed
        // from the system), summed again independently below.
        var state: UInt64 = 0x243F6A8885A308D3
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let days = UsageMonthSummary.dayStrings(fromDay: "2026-11-01", throughDay: "2026-11-30")
        let jobNames = ["ask", "fillIn", "suggest", "livingNote", "read", "embed"]
        var rows: [UsageRow] = []
        rows.reserveCapacity(100_000)
        var expectedTotal = 0
        var expectedByDay: [String: Int] = [:]
        var expectedByJob: [String: Int] = [:]
        for id in 1...100_000 {
            let day = days[Int(next() % UInt64(days.count))]
            let job = jobNames[Int(next() % UInt64(jobNames.count))]
            let input = Int(next() % 5_000)
            let output = Int(next() % 1_000)
            let estimated = next() % 17 == 0
            let row = summaryRow(Int64(id), day: day, job: job, input: input, output: output,
                                   cost: next() % 7 == 0 ? nil : Int(next() % 10_000), estimated: estimated)
            rows.append(row)
            expectedTotal += input + output
            expectedByDay[day, default: 0] += input + output
            expectedByJob[job, default: 0] += input + output
        }
        let summary = UsageMonthSummary.make(rows: rows, days: days)
        #expect(summary.rowCount == 100_000)
        #expect(summary.totalTokens == expectedTotal)
        for dayTotal in summary.days {
            #expect(dayTotal.tokens == (expectedByDay[dayTotal.day] ?? 0), "\(dayTotal.day)")
        }
        for jobTotal in summary.jobs {
            #expect(jobTotal.tokens == (expectedByJob[jobTotal.jobRaw] ?? 0), "\(jobTotal.jobRaw)")
        }
        #expect(summary.costMicros == nil)
        #expect(summary.unpricedRows > 0)
        #expect(summary.recent.count == 8)
        #expect(summary.recent.first?.id == 100_000)
    }

    @Test func sumsHoldOverMidnightDstAndZoneChanges() {
        // Rows keep the local day they started on. These day strings
        // straddle the 2026 US spring-forward (Mar 8, 02:00 does not
        // exist in America/New_York) and the fall-back's repeated
        // hour (Nov 1): grouping by day string still sums exactly.
        let rows = [
            summaryRow(1, day: "2026-03-07", input: 100, output: 0),
            summaryRow(2, day: "2026-03-08", input: 200, output: 0),
            summaryRow(3, day: "2026-03-08", input: 300, output: 0),
            summaryRow(4, day: "2026-03-09", input: 400, output: 0),
            summaryRow(5, day: "2026-11-01", input: 500, output: 0),
        ]
        let summary = UsageMonthSummary.make(
            rows: rows,
            days: ["2026-03-07", "2026-03-08", "2026-03-09"] + UsageMonthSummary.dayStrings(fromDay: "2026-11-01", throughDay: "2026-11-01")
        )
        #expect(summary.days.map(\.tokens) == [100, 500, 400, 500])
        #expect(summary.totalTokens == 1_500)
        // The meter stamps starts, not finishes: a call starting
        // 23:59 in one zone counts for that day even when the zone
        // (and the date there) changes before it finishes.
        let zone = TimeZone(identifier: "America/New_York")!
        let beforeMidnight = tempDate(2026, 3, 7, 23, 59, timeZone: zone)
        #expect(Meter.dayString(beforeMidnight, timeZone: zone) == "2026-03-07")
        let afterMidnight = tempDate(2026, 3, 8, 0, 1, timeZone: zone)
        #expect(Meter.dayString(afterMidnight, timeZone: zone) == "2026-03-08")
        // On the skipped-hour morning both 01:30 EST and 03:30 EDT
        // are still Mar 8.
        #expect(Meter.dayString(tempDate(2026, 3, 8, 1, 30, timeZone: zone), timeZone: zone) == "2026-03-08")
    }

    @Test func dayStringsCoverLeapYearsAndYearEnds() {
        #expect(UsageMonthSummary.dayStrings(fromDay: "2026-02-27", throughDay: "2026-03-02")
            == ["2026-02-27", "2026-02-28", "2026-03-01", "2026-03-02"])
        #expect(UsageMonthSummary.dayStrings(fromDay: "2028-02-28", throughDay: "2028-03-01")
            == ["2028-02-28", "2028-02-29", "2028-03-01"])
        #expect(UsageMonthSummary.dayStrings(fromDay: "2026-12-31", throughDay: "2027-01-02")
            == ["2026-12-31", "2027-01-01", "2027-01-02"])
        // Over the US DST jump the calendar days are still consecutive.
        #expect(UsageMonthSummary.dayStrings(fromDay: "2026-03-07", throughDay: "2026-03-09")
            == ["2026-03-07", "2026-03-08", "2026-03-09"])
        #expect(UsageMonthSummary.dayStrings(fromDay: "2026-12-03", throughDay: "2026-12-01").isEmpty)
        #expect(UsageMonthSummary.dayStrings(fromDay: "2026-13-01", throughDay: "2026-12-01").isEmpty)
        #expect(UsageMonthSummary.dayStrings(fromDay: "nope", throughDay: "2026-12-01").isEmpty)
    }
}

/// A confirm closure the test holds open, then answers or cancels.
final class ConfirmGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var enteredStorage = false
    var hasEntered: Bool { lock.lock(); defer { lock.unlock() }; return enteredStorage }
    func wait() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                lock.withLock {
                    continuation = cont
                    enteredStorage = true
                }
            }
        } onCancel: {
            let cont = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                let cont = continuation
                continuation = nil
                return cont
            }
            cont?.resume(returning: false)
        }
    }
    func open(_ value: Bool) {
        let cont = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            let cont = continuation
            continuation = nil
            return cont
        }
        cont?.resume(returning: value)
    }
}

func gatedMeter(gate: ConfirmGate) -> Meter {
    let gmt = TimeZone(secondsFromGMT: 0)!
    let recorder = UsageRecorder(path: tempUsagePath())
    return Meter(
        recorder: recorder,
        rules: makeRules(dailyLimit: 250_000, askOver: 100, atLimit: .pauseAll),
        confirm: { _ in await gate.wait() },
        now: { tempDate(2026, 12, 24, 9, timeZone: gmt) },
        timeZone: { gmt }
    )
}

@Suite struct UsagePausedAndExportTests {
    @Test func pauseWhileTheQuestionIsOpenRefusesAfterYes() async throws {
        let gate = ConfirmGate()
        let meter = gatedMeter(gate: gate)
        await awaitTotalsLoaded(meter, day: "2026-12-24")
        let attempt = Task {
            do {
                try await meter.reserve(callID: UUID(), job: .ask, estimate: 5_000)
                return "sent"
            } catch {
                return "\(error)"
            }
        }
        #expect(await eventually { gate.hasEntered })
        meter.setPaused(true)
        gate.open(true)
        let outcome = await attempt.value
        #expect(outcome.contains("paused") || outcome.contains("Pause"))
        #expect(await meter.accounted(forDay: "2026-12-24") == 0)
    }

    @Test func limitAndOtherCallsWhileTheQuestionIsOpenAreRechecked() async throws {
        let gate = ConfirmGate()
        let meter = gatedMeter(gate: gate)
        await awaitTotalsLoaded(meter, day: "2026-12-24")
        let attempt = Task {
            do {
                try await meter.reserve(callID: UUID(), job: .ask, estimate: 5_000)
                return "sent"
            } catch {
                return "\(error)"
            }
        }
        #expect(await eventually { gate.hasEntered })
        // Another call reserves against the day while the question
        // is up, and the limit itself drops far below both.
        try await meter.reserve(callID: UUID(), job: .ask, estimate: 50)
        meter.updateRules(makeRules(dailyLimit: 1_000, askOver: 100, atLimit: .pauseAll))
        gate.open(true)
        let outcome = await attempt.value
        #expect(outcome != "sent")
        #expect(outcome.contains("2026-12-25") || outcome.contains("tomorrow") || outcome.contains("aint"))
    }

    @Test func cancellingWhileTheQuestionIsOpenCancels() async throws {
        let gate = ConfirmGate()
        let meter = gatedMeter(gate: gate)
        await awaitTotalsLoaded(meter, day: "2026-12-24")
        let attempt = Task {
            do {
                try await meter.reserve(callID: UUID(), job: .ask, estimate: 5_000)
                return "sent"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "other"
            }
        }
        #expect(await eventually { gate.hasEntered })
        attempt.cancel()
        #expect(await attempt.value == "cancelled")
        #expect(await meter.accounted(forDay: "2026-12-24") == 0)
    }

    @Test func pausedRefusesForegroundAndBackgroundWithoutAsking() async throws {
        let confirm = ConfirmBox(true)
        let harness = makeHarness(
            rules: makeRules(dailyLimit: 250_000, askOver: 100),
            at: tempDate(2026, 12, 24, 9, timeZone: TimeZone(secondsFromGMT: 0)!),
            calendar: Calendar(identifier: .gregorian),
            confirm: confirm
        )
        let transport = CountingTransport()
        let client = harness.client(transport: transport)
        await awaitTotalsLoaded(harness.meter, day: "2026-12-24")

        harness.meter.setPaused(true)
        #expect(harness.meter.isPaused)
        // A small foreground job is refused with the pause words,
        // and a large one never reaches the confirmation.
        for job in [ModelJob.ask, ModelJob.livingNote] {
            do {
                _ = try await client.complete(job: job, system: "s", user: String(repeating: "x", count: 800_000))
                Issue.record("paused call ran")
            } catch let error as ModelError {
                #expect(error == .gateRefused(Meter.pausedMessage))
            }
        }
        #expect(transport.calls == 0)
        #expect(confirm.calls == 0)

        harness.meter.setPaused(false)
        #expect(!harness.meter.isPaused)
        _ = try await client.complete(job: .ask, system: "s", user: "hello")
        #expect(transport.calls == 1)
    }

    @Test func csvExportHoldsIdsAndNumbersOnly() async throws {
        let harness = makeHarness(
            rules: makeRules(dailyLimit: 250_000, askOver: 0),
            at: tempDate(2026, 12, 24, 9, timeZone: TimeZone(secondsFromGMT: 0)!),
            calendar: Calendar(identifier: .gregorian)
        )
        let transport = CountingTransport()
        let client = harness.client(transport: transport)
        _ = try await client.complete(job: .ask, system: "s", user: "hello", noteID: UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        _ = try await client.complete(job: .fillIn, system: "s", user: "hello again")

        let csv = try #require(await harness.meter.csvExport())
        let lines = csv.components(separatedBy: "\n").filter { !$0.isEmpty }
        #expect(lines.first == UsageStore.columns.joined(separator: ","))
        #expect(lines.count == 3)
        #expect(csv.contains("11111111-2222-3333-4444-555555555555"))
        // No reply text, no prompt text, no file path: ids and
        // numbers only.
        #expect(!csv.contains("hello"))
        #expect(!csv.contains(harness.path))
    }
}
