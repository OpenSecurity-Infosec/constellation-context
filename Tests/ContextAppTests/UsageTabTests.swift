import AppKit
import ContextAI
import ContextDomain
@testable import ContextMeter
@testable import ContextApp
import Foundation
import Testing

/// Card M3: the Usage tab's model and the settings behind it.
/// Temp folders, fake stores and made-up rows only — never the real
/// settings file, usage file, clipboard or a live model.
final class UsageConfirmBox: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Bool
    private(set) var calls = 0
    init(_ answer: Bool) { self.answer = answer }
    func set(_ newValue: Bool) { lock.withLock { answer = newValue } }
    func confirm(_ tokens: Int) async -> Bool {
        lock.withLock {
            calls += 1
            return answer
        }
    }
}

@MainActor
@Suite(.serialized) struct UsageTabTests {
    /// A panel whose saves land in memory (or a temp file) and whose
    /// usage relayer hands the rules to a meter, like production.
    @MainActor
    final class Harness {
        var saves: [ContextSettings] = []
        var usageRelays = 0
        var seenPaused: [Bool] = []
        private(set) var store: BoxSettingsStore!
        private(set) var panel: SettingsPanelModel!
        let meter: Meter
        let confirmBox = UsageConfirmBox(true)
        let directory: URL
        let usagePath: String

        init(usagePath: String? = nil, initial: ContextSettings = ContextSettings()) {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("context-usage-tests-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.usagePath = usagePath ?? directory.appendingPathComponent("usage.sqlite").path
            let recorder = UsageRecorder(path: self.usagePath)
            let box = confirmBox
            meter = Meter(
                recorder: recorder,
                rules: initial.usage,
                confirm: { tokens in await box.confirm(tokens) }
            )
            let store = BoxSettingsStore(value: initial) { [weak self] newSettings in
                self?.saves.append(newSettings)
            }
            self.store = store
            panel = SettingsPanelModel(
                store: store,
                relayers: SettingsPanelModel.Relayers(
                    dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in },
                    lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in },
                    usageChanged: { [weak self] in
                        guard let self else { return }
                        usageRelays += 1
                        seenPaused.append(store.get().usage.paused)
                        meter.updateRules(store.get().usage)
                        meter.setPaused(store.get().usage.paused)
                    }
                )
            )
        }

        var panelModel: SettingsPanelModel { panel! }

        func usageModel(now: Date? = nil, timeZone: TimeZone? = nil) -> UsageTabModel {
            let nowValue = now ?? Harness.fixedNow
            let zoneValue = timeZone ?? Harness.gmt
            return UsageTabModel(panel: panel, meter: meter, now: { nowValue }, timeZone: { zoneValue })
        }

        func insertRow(day: String, job: ModelJob = .ask, input: Int, output: Int,
                       cached: Int = 0, cost: Int? = nil, estimated: Bool = false,
                       outcome: String? = nil, noteID: UUID? = nil) throws {
            let store = try UsageStore(path: usagePath)
            defer { store.close() }
            let at = Self.date(day: day)
            _ = try store.appendRaw(
                callID: UUID(), at: at, day: day, jobRaw: job.rawValue,
                background: job.isBackground, model: "m1", noteID: noteID,
                use: TokenUse(input: input, cached: cached, output: output, costMicros: cost, estimated: estimated),
                outcomeRaw: outcome
            )
        }

        static let gmt = TimeZone(secondsFromGMT: 0)!
        static var fixedNow: Date { date(day: "2026-12-24", hour: 12) }

        static func date(day: String, hour: Int = 9) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = gmt
            let parts = day.split(separator: "-").compactMap { Int($0) }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: hour))!
        }
    }

    // MARK: - Panel setters, relay and persistence

    @Test func usageSettersSaveRelayAndSnapToTenThousandSteps() {
        let harness = Harness()
        let panel = harness.panelModel

        panel.setDailyLimit(123_456)
        #expect(panel.settings.usage.dailyLimit == 120_000)
        panel.adjustDailyLimit(bySteps: 1)
        #expect(panel.settings.usage.dailyLimit == 130_000)
        panel.adjustDailyLimit(bySteps: -1)
        #expect(panel.settings.usage.dailyLimit == 120_000)
        panel.setAskOver(42_000)
        panel.setAtLimit(.pauseAll)
        panel.setPaused(true)

        #expect(panel.settings.usage.askOver == 42_000)
        #expect(panel.settings.usage.atLimit == .pauseAll)
        #expect(panel.settings.usage.paused)
        #expect(harness.usageRelays == 6)
        #expect(harness.saves.count == 6)
        #expect(harness.saves.last?.usage.paused == true)
        #expect(harness.seenPaused.last == true)
        #expect(harness.meter.isPaused)
    }

    @Test func zeroLimitsReadNoLimitAndNeverAsk() {
        let harness = Harness()
        let model = harness.usageModel()
        #expect(model.dailyLimitWords == "250,000 tokens")
        #expect(model.askOverWords == "100,000 tokens")

        harness.panelModel.setDailyLimit(0)
        harness.panelModel.setAskOver(0)
        #expect(model.dailyLimitWords == "No limit")
        #expect(model.askOverWords == "Never ask")
    }

    @Test func pausedOnAtLaunchStartsPausedWithoutARelay() {
        var initial = ContextSettings()
        initial.usage.paused = true
        let harness = Harness(initial: initial)
        #expect(harness.meter.isPaused)
    }

    @Test func limitsSurviveRestartThroughATempSettingsFile() throws {
        let harness = Harness()
        harness.panelModel.setDailyLimit(80_000)
        harness.panelModel.setAskOver(5_000)
        harness.panelModel.setAtLimit(.warnOnly)
        harness.panelModel.setPaused(true)
        let saved = harness.saves.last!
        let file = harness.directory.appendingPathComponent("settings.json")
        try saved.save(to: file)

        let restored = ContextSettings.load(from: file)
        #expect(restored.usage.dailyLimit == 80_000)
        #expect(restored.usage.askOver == 5_000)
        #expect(restored.usage.atLimit == .warnOnly)
        #expect(restored.usage.paused)
    }

    // MARK: - Next call sees a changed limit, while the tab is open

    @Test func changedAskOverAndPauseApplyToTheNextCall() async throws {
        var initial = ContextSettings()
        initial.usage.askOver = 0
        let harness = Harness(initial: initial)
        let callID = UUID()

        // No ask-over yet: a large foreground estimate reserves.
        try await harness.meter.reserve(callID: callID, job: .ask, estimate: 50_000)

        // The tab is open; lowering askOver asks on the next call.
        harness.panelModel.setAskOver(10_000)
        harness.confirmBox.set(false)
        do {
            _ = try await harness.meter.reserve(callID: UUID(), job: .ask, estimate: 50_000)
            Issue.record("large call ran without a yes")
        } catch let error as ModelError {
            #expect(error == .gateRefused("This job is larger than your limit for one run, so it didn't start."))
        }
        harness.confirmBox.set(true)
        try await harness.meter.reserve(callID: UUID(), job: .ask, estimate: 50_000)
        #expect(harness.confirmBox.calls == 2)

        // Background work never asks, even with a yes ready.
        do {
            _ = try await harness.meter.reserve(callID: UUID(), job: .livingNote, estimate: 50_000)
            Issue.record("large background call ran")
        } catch let error as ModelError {
            #expect(error == .tooLargeNeedsApproval(estimate: 50_000))
        }
        #expect(harness.confirmBox.calls == 2)

        // Pausing refuses foreground and background alike, unasked,
        // with words that send the person to the switch.
        harness.panelModel.setPaused(true)
        for job in [ModelJob.ask, ModelJob.livingNote] {
            do {
                _ = try await harness.meter.reserve(callID: UUID(), job: job, estimate: 10)
                Issue.record("paused call ran")
            } catch let error as ModelError {
                #expect(error == .gateRefused(Meter.pausedMessage))
            }
        }
        #expect(harness.confirmBox.calls == 2)
        harness.panelModel.setPaused(false)
        try await harness.meter.reserve(callID: UUID(), job: .ask, estimate: 10)
    }

    // MARK: - Loading: empty, one, many, unknown, at the limit

    @Test func emptyMonthLoadsAsZeroNotUnknown() async throws {
        let harness = Harness()
        let model = harness.usageModel()
        await model.load()
        #expect(model.state == .loaded)
        #expect(model.summary?.isEmpty == true)
        #expect(model.summary?.totalTokens == 0)
        #expect(model.todayAccounted == 0)
        #expect(model.todayTokens == 0)
        #expect(model.atLimitLine == nil)
    }

    @Test func oneRowAndManyRowsSumToTheRows() async throws {
        let harness = Harness()
        var expected = 0
        try harness.insertRow(day: "2026-12-01", job: .ask, input: 100, output: 50, cost: 1_000)
        expected += 150
        let model = harness.usageModel()
        await model.load()
        #expect(model.summary?.totalTokens == expected)
        #expect(model.summary?.days.first?.tokens == 150)

        for index in 0..<50 {
            let input = 10 + index
            try harness.insertRow(day: "2026-12-24", job: .fillIn, input: input, output: 5, cost: 200)
            expected += input + 5
        }
        let reloaded = harness.usageModel()
        await reloaded.load()
        #expect(reloaded.summary?.rowCount == 51)
        #expect(reloaded.summary?.totalTokens == expected)
        #expect(reloaded.summary?.days.last?.tokens == expected - 150)
        #expect(reloaded.summary?.jobs.map(\.tokens).reduce(0, +) == expected)
        #expect(reloaded.todayTokens == expected - 150)
    }

    @Test func unknownTotalsStayUnknownNeverZero() async throws {
        // The usage path is an existing directory: no store opens.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-usage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let harness = Harness(usagePath: directory.path)
        let model = harness.usageModel()
        await model.load()
        #expect(model.state == .unknown)
        #expect(model.summary == nil)
        #expect(model.todayTokens == nil)
        #expect(model.atLimitLine == nil)
        #expect(!UsageAttention.shared.isAtLimit)
    }

    @Test func atLimitLineAndDotFollowTodayAndTheLimitChoice() async throws {
        let harness = Harness()
        try harness.insertRow(day: "2026-12-24", job: .ask, input: 40_000, output: 10_000, cost: 500)
        let model = harness.usageModel()
        await model.load()
        #expect(model.todayTokens == 50_000)
        #expect(model.atLimitLine == nil)

        harness.panelModel.setDailyLimit(50_000)
        model.settingsChanged()
        #expect(model.isAtLimit)
        #expect(model.atLimitLine?.contains("Background work waits") == true)
        #expect(UsageAttention.shared.isAtLimit)

        harness.panelModel.setAtLimit(.pauseAll)
        model.settingsChanged()
        #expect(model.atLimitLine?.contains("Everything waits") == true)
        harness.panelModel.setAtLimit(.warnOnly)
        model.settingsChanged()
        #expect(model.atLimitLine?.contains("Only telling you") == true)

        harness.panelModel.setDailyLimit(0)
        model.settingsChanged()
        #expect(model.atLimitLine == nil)
        #expect(!UsageAttention.shared.isAtLimit)
        UsageAttention.shared.isAtLimit = false
    }

    // MARK: - Cache and estimate lines, formatting

    private func presetModel(rows: [UsageRow]) -> UsageTabModel {
        let harness = Harness()
        let model = harness.usageModel()
        model.summary = UsageMonthSummary.make(rows: rows, days: ["2026-12-24"])
        model.state = .loaded
        model.todayAccounted = rows.map(\.total).reduce(0, +)
        return model
    }

    private func presetRow(input: Int, output: Int, cached: Int = 0, estimated: Bool = false, cost: Int? = 100) -> UsageRow {
        UsageRow(
            id: 1, callID: UUID(), at: "2026-12-24T15:41:00.000Z", day: "2026-12-24",
            job: .ask, jobRaw: "ask", background: false, model: "m1", noteID: nil,
            tokensIn: input, tokensCached: cached, tokensOut: output, tokensThinking: 0,
            costMicros: cost, estimated: estimated, outcome: nil
        )
    }

    @Test func cacheLineOnlyWhenTrueAndOverTwentyPercent() {
        #expect(presetModel(rows: [presetRow(input: 1_000, output: 100, cached: 250)]).cacheLine?.contains("25%") == true)
        #expect(presetModel(rows: [presetRow(input: 1_000, output: 100, cached: 200)]).cacheLine == nil)
        #expect(presetModel(rows: [presetRow(input: 1_000, output: 100, cached: 0)]).cacheLine == nil)
        #expect(presetModel(rows: [presetRow(input: 0, output: 100)]).cacheLine == nil)
    }

    @Test func estimatedLineOnlyWhenOverFivePercent() {
        #expect(presetModel(rows: [presetRow(input: 900, output: 0), presetRow(input: 100, output: 0, estimated: true)]).estimatedLine == "100 tokens are estimates.")
        #expect(presetModel(rows: [presetRow(input: 950, output: 0), presetRow(input: 50, output: 0, estimated: true)]).estimatedLine == nil)
        #expect(presetModel(rows: []).estimatedLine == nil)
    }

    @Test func formattingNeverShowsUnknownPriceAsZero() {
        #expect(UsageFormatting.full(1_910_000) == "1,910,000")
        #expect(UsageFormatting.compact(1_910_000) == "1.91M")
        #expect(UsageFormatting.compact(640_000) == "640k")
        #expect(UsageFormatting.compact(86_000) == "86k")
        #expect(UsageFormatting.compact(4_100) == "4.1k")
        #expect(UsageFormatting.compact(999) == "999")
        #expect(UsageFormatting.compact(0) == "0")
        #expect(UsageFormatting.dollars(micros: 13_410_000) == "$13.41")
        #expect(UsageFormatting.costWords(micros: 13_410_000) == "about $13.41")
        #expect(UsageFormatting.costWords(micros: nil) == "some prices unknown")
        #expect(UsageFormatting.costWords(micros: 0) == "about $0.00")
    }

    @Test func recentTitlesCarryNoQuestionWords() {
        #expect(UsageFormatting.recentTitle(jobRaw: "ask", outcome: nil) == "Answered a question")
        #expect(UsageFormatting.recentTitle(jobRaw: "suggest", outcome: "taken") == "Suggested a line, taken")
        #expect(UsageFormatting.recentTitle(jobRaw: "suggest", outcome: "passed") == "Suggested a line, not taken")
        #expect(UsageFormatting.recentTitle(jobRaw: "suggest", outcome: "failed") == "Suggested a line, failed")
        #expect(UsageFormatting.jobTitle(raw: "fillIn") == "Fill in after a call")
        #expect(UsageFormatting.jobTitle(raw: "someNewJob") == "someNewJob")
    }

    @Test func chartMaxCoversTallestDayAndLimitInSteps() {
        #expect(UsageFormatting.chartMax(dayTokens: [0, 0], dailyLimit: 250_000) == 250_000)
        #expect(UsageFormatting.chartMax(dayTokens: [123_456], dailyLimit: 10_000) == 130_000)
        #expect(UsageFormatting.chartMax(dayTokens: [], dailyLimit: 0) == 50_000)
    }

    // MARK: - Export

    @Test func exportHoldsIdsAndNumbersOnly() async throws {
        let harness = Harness()
        let noteID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        try harness.insertRow(day: "2026-12-24", job: .ask, input: 10, output: 5, cost: 100, noteID: noteID)
        let model = harness.usageModel()
        let csv = try #require(await model.csvExport())
        #expect(csv.contains(UsageStore.columns.joined(separator: ",")))
        #expect(csv.contains(noteID.uuidString))
        #expect(!csv.contains("made-up"))
        #expect(!csv.contains(harness.usagePath))
        #expect(!csv.contains(harness.directory.path))

        let file = harness.directory.appendingPathComponent("usage.csv")
        #expect(await model.exportCSV(to: file))
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written == csv)
    }

    // MARK: - The yes

    @Test func largeJobMessageAsksTheExactQuestion() {
        #expect(LargeJobConfirmation.message(tokens: 140_000) == "This job will use about 140,000 tokens. Run it?")
        #expect(LargeJobConfirmation.message(tokens: 999) == "This job will use about 999 tokens. Run it?")
    }

    @Test func confirmationWithoutAWindowOrPresenterIsNo() async {
        let confirmer = LargeJobConfirmation()
        #expect(await confirmer.ask(tokens: 140_000) == false)
    }

    @Test func confirmationPresenterAnswersAndSeesTheMessage() async {
        let confirmer = LargeJobConfirmation()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: false)
        confirmer.window = window
        var seen: [String] = []
        confirmer.presenter = { message, _ in
            seen.append(message)
            return true
        }
        #expect(await confirmer.ask(tokens: 140_000) == true)
        #expect(seen == ["This job will use about 140,000 tokens. Run it?"])
        confirmer.presenter = { _, _ in false }
        #expect(await confirmer.ask(tokens: 140_000) == false)
    }

    @Test func confirmationWaitCanBeCancelledAndSecondAskIsRefused() async {
        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Bool, Never>?
            private var entered = false
            var hasEntered: Bool { lock.lock(); defer { lock.unlock() }; return entered }
            func wait() async -> Bool {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                        lock.withLock {
                            continuation = cont
                            entered = true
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
            func resume(_ value: Bool) {
                let cont = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                    let cont = continuation
                    continuation = nil
                    return cont
                }
                cont?.resume(returning: value)
            }
        }
        let gate = Gate()
        let confirmer = LargeJobConfirmation()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: false)
        confirmer.window = window
        confirmer.presenter = { _, _ in await gate.wait() }

        let waiting = Task { @MainActor in await confirmer.ask(tokens: 140_000) }
        #expect(await eventually(timeout: .seconds(60)) { gate.hasEntered })
        #expect(await confirmer.ask(tokens: 140_000) == false)
        waiting.cancel()
        #expect(await waiting.value == false)
    }
}

/// Waits for a condition with a long limit (60 s), never a fixed
/// short delay, so a busy machine cannot flake it.
func eventually(timeout: Duration = .seconds(60), _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
