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
        let saved = try #require(harness.saves.last)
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

    @Test func attentionIsRightFromTheWiringWithoutTheTab() async throws {
        // The row is in the file before the meter exists, as a
        // previous day's calls are at launch; no tab model exists.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("context-usage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("usage.sqlite").path
        let store = try UsageStore(path: path)
        _ = try store.appendRaw(
            callID: UUID(), at: Harness.date(day: "2026-12-24"), day: "2026-12-24",
            jobRaw: ModelJob.ask.rawValue, background: false, model: "m1", noteID: nil,
            use: TokenUse(input: 40_000, output: 10_000, costMicros: 500), outcomeRaw: nil
        )
        store.close()
        let harness = Harness(usagePath: path)
        await UsageMetering.refreshAttention(meter: harness.meter, dailyLimit: { 50_000 }, day: "2026-12-24")
        #expect(UsageAttention.shared.isAtLimit)
        await UsageMetering.refreshAttention(meter: harness.meter, dailyLimit: { 60_000 }, day: "2026-12-24")
        #expect(!UsageAttention.shared.isAtLimit)
        UsageAttention.shared.isAtLimit = false
    }

    @Test func tabRefreshesAfterANewSettledRow() async throws {
        let harness = Harness()
        try harness.insertRow(day: "2026-12-24", job: .ask, input: 100, output: 50, cost: 500)
        let model = harness.usageModel()
        await model.load()
        #expect(model.summary?.totalTokens == 150)
        try harness.insertRow(day: "2026-12-24", job: .ask, input: 200, output: 50, cost: 500)
        await model.requestRefresh()
        #expect(model.summary?.totalTokens == 400)
    }

    @Test func refresherBatchesBumpsToOneASecond() async {
        let refresher = UsageRefresher()
        refresher.bump()
        #expect(refresher.counter == 1)
        refresher.bump()
        refresher.bump()
        #expect(refresher.counter == 1)
        // The held bump is delivered once the second is up.
        await until("the held bump") { refresher.counter >= 2 }
        #expect(refresher.counter == 2)
    }

    @Test func nextMidnightIsTheNextLocalDay() {
        let gmt = TimeZone(secondsFromGMT: 0)!
        let before = Harness.date(day: "2026-12-24", hour: 23)
        #expect(Meter.dayString(UsageMetering.nextMidnight(after: before, timeZone: gmt), timeZone: gmt) == "2026-12-25")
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
        // Above zero but under one cent is never "$0.00".
        #expect(UsageFormatting.dollars(micros: 1) == "less than $0.01")
        #expect(UsageFormatting.dollars(micros: 4_999) == "less than $0.01")
        #expect(UsageFormatting.dollars(micros: 9_999) == "less than $0.01")
        #expect(UsageFormatting.dollars(micros: 10_000) == "$0.01")
        #expect(UsageFormatting.costWords(micros: 5_000).contains("less than $0.01"))
    }

    @Test func recentTitlesCarryNoQuestionWords() {
        #expect(UsageFormatting.recentTitle(jobRaw: "ask", outcome: nil) == "Answered a question")
        #expect(UsageFormatting.recentTitle(jobRaw: "suggest", outcome: "taken") == "Suggested a line, taken")
        #expect(UsageFormatting.recentTitle(jobRaw: "suggest", outcome: "passed") == "Suggested a line, not taken")
        #expect(UsageFormatting.recentTitle(jobRaw: "suggest", outcome: "failed") == "Suggested a line, failed")
        #expect(UsageFormatting.jobTitle(raw: "fillIn") == "Write in a note")
        #expect(UsageFormatting.recentTitle(jobRaw: "fillIn", outcome: nil) == "Wrote in a note")
        #expect(ModelsTabView.liveJobs.first { $0.raw == "fillIn" }?.title == "Write in a note")
        #expect(UsageFormatting.jobTitle(raw: "someNewJob") == "someNewJob")
    }

    @Test func chartMaxCoversTallestDayAndLimitInSteps() {
        #expect(UsageFormatting.chartMax(dayTokens: [0, 0], dailyLimit: 250_000) == 250_000)
        #expect(UsageFormatting.chartMax(dayTokens: [123_456], dailyLimit: 10_000) == 130_000)
        #expect(UsageFormatting.chartMax(dayTokens: [], dailyLimit: 0) == 50_000)
        // Very large limits cannot overflow the scale arithmetic.
        #expect(UsageFormatting.chartMax(dayTokens: [Int.max], dailyLimit: Int.max) == 1_000_000_000)
        #expect(UsageFormatting.chartMax(dayTokens: [-5], dailyLimit: -5) == 50_000)
    }

    @Test func withNoLimitADragAnywhereSetsOneAndTheLimitCanBeCleared() {
        let scale = UsageFormatting.dragScale(dayTokens: [86_000], dailyLimit: 0)
        // No line to grab: a drag from the middle starts.
        #expect(UsageFormatting.dragStartsLimit(startY: 75, limit: 0, chartHeight: 150, scale: scale))
        // With a limit only a drag near the line starts.
        let lineY = UsageFormatting.limitY(forLimit: 50_000, chartHeight: 150, scale: scale)
        #expect(UsageFormatting.dragStartsLimit(startY: lineY + 5, limit: 50_000, chartHeight: 150, scale: scale))
        #expect(!UsageFormatting.dragStartsLimit(startY: lineY - 40, limit: 50_000, chartHeight: 150, scale: scale))
        // A drag from a click's height gives a real limit, never 0.
        #expect(UsageFormatting.dailyLimit(atY: 75, chartHeight: 150, scale: scale) > 0)
        // And one call takes the limit away.
        let model = UsageTabHarness().usageModel()
        model.setDailyLimit(120_000)
        model.clearDailyLimit()
        #expect(model.usage.dailyLimit == 0)
    }

    @Test func dragScaleIsFrozenWithHeadroomAndRoundTrips() {
        // The brief's numbers: 250k limit, tallest day 86k, chart
        // 150 points tall. The frozen scale carries a fifth of
        // headroom above the line, so the line can go up as well
        // as down.
        let scale = UsageFormatting.dragScale(dayTokens: [86_000], dailyLimit: 250_000)
        #expect(scale == 300_000)
        let lineY = UsageFormatting.limitY(forLimit: 250_000, chartHeight: 150, scale: scale)
        #expect(UsageFormatting.dailyLimit(atY: lineY + 20, chartHeight: 150, scale: scale) == 210_000)
        // Up raises it (headroom), and there-and-back returns.
        #expect(UsageFormatting.dailyLimit(atY: lineY - 5, chartHeight: 150, scale: scale) == 260_000)
        #expect(UsageFormatting.dailyLimit(atY: -40, chartHeight: 150, scale: scale) == 300_000)
        // The floor is a small limit, never "no limit".
        #expect(UsageFormatting.dailyLimit(atY: 200, chartHeight: 150, scale: scale) == 10_000)
        let downY = UsageFormatting.limitY(forLimit: 220_000, chartHeight: 150, scale: scale)
        #expect(UsageFormatting.dailyLimit(atY: downY, chartHeight: 150, scale: scale) == 220_000)
        #expect(UsageFormatting.dailyLimit(atY: lineY, chartHeight: 150, scale: scale) == 250_000)
    }

    @Test func extremeLimitsClampWhenTypedAndLoadedAndSpareTheRest() throws {
        let harness = Harness()
        let panel = harness.panelModel
        panel.setDailyLimit(Int.max)
        #expect(panel.settings.usage.dailyLimit == 1_000_000_000)
        panel.setAskOver(Int.max)
        #expect(panel.settings.usage.askOver == 1_000_000_000)
        panel.setDailyLimit(-50_000)
        #expect(panel.settings.usage.dailyLimit == 0)
        panel.setAskOver(-1)
        #expect(panel.settings.usage.askOver == 0)
        // Through the double-valued slider path too: no trap, clamped.
        panel.setNumber("usage.dailyLimit", 9.3e18)
        #expect(panel.settings.usage.dailyLimit == 1_000_000_000)
        panel.setNumber("usage.askOver", -9.3e18)
        #expect(panel.settings.usage.askOver == 0)
        panel.adjustDailyLimit(bySteps: Int.max / 2)
        #expect(panel.settings.usage.dailyLimit == 1_000_000_000)

        // Loaded from a file: both clamp, the neighbours survive.
        let file = harness.directory.appendingPathComponent("settings-extreme.json")
        let json = #"{"fontSize": 20, "usage": {"dailyLimit": 9223372036854775807, "askOver": -5, "atLimit": "warnOnly", "paused": true}}"#
        try Data(json.utf8).write(to: file)
        let loaded = ContextSettings.load(from: file)
        #expect(loaded.usage.dailyLimit == 1_000_000_000)
        #expect(loaded.usage.askOver == 0)
        #expect(loaded.usage.atLimit == .warnOnly)
        #expect(loaded.usage.paused)
        #expect(loaded.fontSize == 20)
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
        #expect(await confirmer.ask(tokens: 140_000, window: nil) == false)
    }

    @Test func confirmationPresenterAnswersAndSeesTheMessage() async {
        let confirmer = LargeJobConfirmation()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: false)
        var seen: [String] = []
        confirmer.presenter = { message, _ in
            seen.append(message)
            return true
        }
        #expect(await confirmer.ask(tokens: 140_000, window: window) == true)
        #expect(seen == ["This job will use about 140,000 tokens. Run it?"])
        confirmer.presenter = { _, _ in false }
        #expect(await confirmer.ask(tokens: 140_000, window: window) == false)
    }

    @Test func askUsesTheWindowCarriedByItsOwnTask() async {
        let confirmer = LargeJobConfirmation()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: false)
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var value: NSWindow?
            var window: NSWindow? { lock.lock(); defer { lock.unlock() }; return value }
            func set(_ w: NSWindow) { lock.lock(); value = w; lock.unlock() }
        }
        let seen = Seen()
        confirmer.presenter = { _, w in
            seen.set(w)
            return true
        }
        let box = LargeJobWindowBox(window)
        let answer = await LargeJobWindow.$current.withValue(box) {
            await confirmer.ask(tokens: 140_000)
        }
        #expect(answer)
        #expect(seen.window === window)
    }

    /// Overlapping asks, each with its own window and request,
    /// answered in the order `order` puts them. Neither ask is
    /// refused because the other is open, and neither ending
    /// takes away the other's question.
    @MainActor
    func overlappingAsks(endOrder: [Int]) async -> [Bool] {
        final class AskGate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuations: [String: CheckedContinuation<Bool, Never>] = [:]
            private(set) var enteredCount = 0
            var entered: Int { lock.lock(); defer { lock.unlock() }; return enteredCount }
            func wait(_ key: String) async -> Bool {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                        lock.withLock {
                            continuations[key] = cont
                            enteredCount += 1
                        }
                    }
                } onCancel: {
                    let cont = lock.withLock { continuations.removeValue(forKey: key) }
                    cont?.resume(returning: false)
                }
            }
            func open(_ key: String, _ value: Bool) {
                let cont = lock.withLock { continuations.removeValue(forKey: key) }
                cont?.resume(returning: value)
            }
        }
        let gate = AskGate()
        let confirmer = LargeJobConfirmation()
        confirmer.presenter = { message, _ in await gate.wait(message) }
        let windows = (0..<2).map { _ in
            NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: false)
        }
        let tokens = [140_000, 150_000]
        let tasks = (0..<2).map { index in
            Task { @MainActor in await confirmer.ask(tokens: tokens[index], window: windows[index]) }
        }
        #expect(await eventually { gate.entered == 2 })
        var answers = [false, false]
        for index in endOrder {
            gate.open(LargeJobConfirmation.message(tokens: tokens[index]), index == 0)
        }
        for index in 0..<2 {
            answers[index] = await tasks[index].value
        }
        return answers
    }

    @Test func overlappingActionsBothGetTheirQuestionInEitherEndOrder() async {
        // First ends first: answers follow their own requests.
        #expect(await overlappingAsks(endOrder: [0, 1]) == [true, false])
        // Second ends first: same, unaffected by the other's end.
        #expect(await overlappingAsks(endOrder: [1, 0]) == [true, false])
    }

    @Test func confirmationWaitCanBeCancelled() async {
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
        }
        let gate = Gate()
        let confirmer = LargeJobConfirmation()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: false)
        confirmer.presenter = { _, _ in await gate.wait() }

        let waiting = Task { @MainActor in await confirmer.ask(tokens: 140_000, window: window) }
        #expect(await eventually { gate.hasEntered })
        waiting.cancel()
        #expect(await waiting.value == false)
    }

    @Test func closingTheParentWindowEndsTheSheetAsNo() async {
        let confirmer = LargeJobConfirmation()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        final class Done: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Bool?
            var answer: Bool? { lock.lock(); defer { lock.unlock() }; return value }
            func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
        }
        let done = Done()
        let waiting = Task { @MainActor in
            let answer = await confirmer.ask(tokens: 140_000, window: window)
            done.set(answer)
        }
        // Wait (up to the long limit) for the sheet to be up: it is
        // the parent's attached sheet (childWindows stays empty for
        // a sheet).
        await until("the sheet is up") { window.attachedSheet != nil }
        #expect(window.attachedSheet != nil)
        #expect(window.attachedSheet?.sheetParent === window)
        window.close()
        await until("the answer") { done.answer != nil }
        #expect(done.answer == false)
        waiting.cancel()
        _ = await waiting.value
    }

    @Test func returnAndEscPressCancelRunIsPlain() throws {
        let alert = LargeJobConfirmation.makeAlert(message: "Run it?")
        try #require(alert.buttons.map(\.title) == ["Cancel", "Run"])
        #expect(alert.buttons[0].keyEquivalent == "\u{1b}")
        #expect(alert.buttons[1].keyEquivalent.isEmpty)
        // Return (36), keypad Enter (76) and Esc (53) press Cancel
        // through the sheet's key monitor; Space (49), which
        // activates a Tab-focused Run, does not.
        #expect(LargeJobConfirmation.isCancelKey(keyCode: 53))
        #expect(LargeJobConfirmation.isCancelKey(keyCode: 36))
        #expect(LargeJobConfirmation.isCancelKey(keyCode: 76))
        #expect(!LargeJobConfirmation.isCancelKey(keyCode: 49))
        #expect(!LargeJobConfirmation.isCancelKey(keyCode: 0))
    }
}

/// Waits for a condition, never for a time. Gives up only after five minutes
/// and a thousand looks: on a busy Mac minutes can pass before the work waited
/// for gets a turn, and then the looks are as rare as its turns.
func eventually(_ condition: @Sendable () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(300)
    var looks = 0
    while ContinuousClock.now < end || looks < 1_000 {
        if condition() { return true }
        looks += 1
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
