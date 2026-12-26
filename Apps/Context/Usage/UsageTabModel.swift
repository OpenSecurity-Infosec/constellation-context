import ContextDomain
import ContextMeter
import Foundation
import Observation

/// The Usage tab's logic, apart from its views. Sums come from
/// stored rows through the meter (`storedRows` drains on the
/// recorder's worker, and the sums themselves are made off the
/// main thread), so 100,000 rows never stall the tab. Today's
/// accounted total comes from the meter ledger: nil while the
/// confirmed totals have not loaded, and unknown is shown as
/// unknown, never as 0.
@MainActor
@Observable
final class UsageTabModel {
    enum State: Equatable {
        case loading
        case unknown
        case loaded
    }

    var state: State = .loading
    var summary: UsageMonthSummary?
    /// The meter's accounted tokens for today (stored plus session
    /// counts plus live reservations). Nil is unknown, not zero.
    var todayAccounted: Int?

    @ObservationIgnored let panel: SettingsPanelModel
    @ObservationIgnored let meter: Meter
    /// Batched refresh nudges from the meter wiring (settled call,
    /// midnight, window showing). The view loads on each bump; the
    /// refresher itself holds bumps to at most one a second.
    @ObservationIgnored let refresher: UsageRefresher
    @ObservationIgnored private let nowProvider: @Sendable () -> Date
    @ObservationIgnored private let timeZoneProvider: @Sendable () -> TimeZone
    @ObservationIgnored private var loading = false

    init(
        panel: SettingsPanelModel,
        meter: Meter,
        refresher: UsageRefresher = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current }
    ) {
        self.panel = panel
        self.meter = meter
        self.refresher = refresher
        nowProvider = now
        timeZoneProvider = timeZone
    }

    var usage: UsageRules { panel.settings.usage }

    /// "No limit" at 0, as the tab reads it.
    var dailyLimitWords: String {
        usage.dailyLimit > 0 ? "\(UsageFormatting.full(usage.dailyLimit)) tokens" : "No limit"
    }

    /// "Never ask" at 0, as the tab reads it.
    var askOverWords: String {
        usage.askOver > 0 ? "\(UsageFormatting.full(usage.askOver)) tokens" : "Never ask"
    }

    /// Today's tokens for display and the at-limit dot. Once rows
    /// are loaded they are authoritative — the tab's sums must equal
    /// the rows — while before that the ledger's accounted total
    /// stands in, and nil (not loaded) stays unknown.
    var todayTokens: Int? {
        if state == .loaded, let summary {
            return summary.days.last?.tokens ?? todayAccounted
        }
        return todayAccounted
    }

    var isAtLimit: Bool {
        usage.dailyLimit > 0 && (todayTokens ?? -1) >= usage.dailyLimit
    }

    /// The one quiet at-limit line's words, or nil under the limit.
    var atLimitLine: String? {
        guard isAtLimit else { return nil }
        switch usage.atLimit {
        case .pauseBackground:
            return "Today's limit is reached. Background work waits until tomorrow; work you start yourself still runs."
        case .pauseAll:
            return "Today's limit is reached. Everything waits until tomorrow."
        case .warnOnly:
            return "Today's limit is reached. Only telling you, as asked."
        }
    }

    /// The cache line, only when it is true and over 20% of input
    /// was cached.
    var cacheLine: String? {
        guard let summary, let share = summary.cachedShare, share > 0.20 else { return nil }
        return "\(UsageFormatting.percent(share))% of what it sent was already cached, "
            + "so it cost less than the count suggests."
    }

    /// How many tokens are estimates, only when over 5% of the month.
    var estimatedLine: String? {
        guard let summary, summary.totalTokens > 0, summary.estimatedShare > 0.05 else { return nil }
        return "\(UsageFormatting.full(summary.estimatedTokens)) tokens are estimates."
    }

    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let today = Meter.dayString(nowProvider(), timeZone: timeZoneProvider())
        let firstDay = String(today.prefix(8)) + "01"
        // Rows first: the drain attempt opens the file and publishes
        // confirmed totals, so the accounted check after it is not
        // racing the worker's first load.
        guard let rows = await meter.storedRows(fromDay: firstDay, throughDay: today) else {
            state = .unknown
            summary = nil
            todayAccounted = nil
            updateAttention()
            return
        }
        guard let accounted = await meter.accounted(forDay: today) else {
            state = .unknown
            summary = nil
            todayAccounted = nil
            updateAttention()
            return
        }
        let days = UsageMonthSummary.dayStrings(fromDay: firstDay, throughDay: today)
        let made = await Task.detached(priority: .utility) {
            UsageMonthSummary.make(rows: rows, days: days)
        }.value
        summary = made
        todayAccounted = accounted
        state = .loaded
        updateAttention()
    }

    /// Re-reads the panel's limits (they may have changed while the
    /// tab is open) and updates the at-limit dot. No reload needed.
    func settingsChanged() {
        updateAttention()
    }

    /// Re-reads the month (after a settled call, at midnight, when
    /// the window shows again). A load already running stands in
    /// for this one, so bursts settle into a single re-read.
    func requestRefresh() async {
        await load()
    }

    func updateAttention() {
        UsageAttention.shared.update(todayTokens: todayTokens, dailyLimit: usage.dailyLimit)
    }

    // MARK: - Limit changes (next call sees them, via the panel)

    func setDailyLimit(_ tokens: Int) {
        panel.setDailyLimit(tokens)
        settingsChanged()
    }

    /// Takes the daily limit away (0 is "No limit").
    func clearDailyLimit() { setDailyLimit(0) }

    func adjustDailyLimit(bySteps steps: Int) {
        panel.adjustDailyLimit(bySteps: steps)
        settingsChanged()
    }

    func setAskOver(_ tokens: Int) { panel.setAskOver(tokens) }

    func setAtLimit(_ choice: AtLimit) { panel.setAtLimit(choice) }

    func setPaused(_ paused: Bool) { panel.setPaused(paused) }

    // MARK: - Export

    /// The whole table as CSV (ids and numbers only), from the
    /// meter's worker. Nil when the usage file cannot be opened.
    func csvExport() async -> String? {
        await meter.csvExport()
    }

    /// Writes the CSV to `url`, off the main actor. False when the
    /// export is unavailable or the write fails (the tab says so
    /// plainly); the file is written atomically by the caller-chosen
    /// save panel URL, never a fixed path.
    @discardableResult
    func exportCSV(to url: URL) async -> Bool {
        guard let csv = await csvExport() else { return false }
        let data = Data(csv.utf8)
        return await Task.detached(priority: .utility) {
            (try? data.write(to: url, options: [.atomic])) != nil
        }.value
    }
}
