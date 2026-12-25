import AppKit
import ContextAI
import ContextDomain
import ContextMeter
import Foundation

/// The one usage meter for the app, shared by every `ModelClient`
/// `AIConfig` makes so reservations and day totals are never split
/// across instances. The composition root lives here, not in a view:
/// views never touch the disk. The Usage tab (card M3) reads the
/// meter through `UsageTabModel`; this file only composes them.
///
/// The usage file is `~/Library/Application Support/ConstellationContext/usage.sqlite`.
/// Creating the recorder and meter touches no disk: the recorder's
/// worker opens and migrates the file off the main thread and loads
/// confirmed day totals into the meter. If the file cannot be used,
/// the worker retries with back-off and keeps rows in memory;
/// foreground calls still run and count, background jobs wait with
/// their own reason (see `ModelError.usageStoreUnavailable`).
///
/// Rules are handed over as a value: the meter never reads
/// `ContextSettings.shared` itself (the settings panel writes that
/// on the main actor -- a data race). `refreshRules()` runs on the
/// main thread when a usage setting changes (the panel's relayer)
/// and again whenever a client is made, updating the meter's copy.
///
/// Two app instances running at once each keep their own in-memory
/// reservations and day totals, so each enforces the limit on its
/// own calls; rows still land in the one shared file. Accepted:
/// the alternative is cross-process reservation, which a meter
/// should not need.
///
/// On quit, `NSApplication.willTerminateNotification` hands the
/// recorder the reservations of calls still running (stored as
/// estimated rows) and runs one bounded flush -- at most a second,
/// then whatever is left goes to the side file the next launch
/// imports exactly once.
enum UsageMetering {
    static let recorder: UsageRecorder = {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ConstellationContext", isDirectory: true)
        return UsageRecorder(path: directory.appendingPathComponent("usage.sqlite").path)
    }()

    static let meter = Meter(
        recorder: recorder,
        // The initial value, read where the shared meter is first
        // touched (in practice the main thread, from `AIFlow`);
        // `refreshRules` keeps it current afterwards.
        rules: ContextSettings.shared.usage,
        // A foreground call over the ask-before limit asks the
        // person at the window where it was started (card M3);
        // with no such window the answer is no. Background jobs
        // never reach this closure.
        confirm: { tokens in
            let confirmer = await MainActor.run { LargeJobConfirmation.shared }
            return await confirmer.ask(tokens: tokens)
        }
    )

    /// Copies the current usage rules from the shared settings into
    /// the meter. Must run on the main thread (where the panel
    /// writes the shared settings); off the main thread it leaves
    /// the meter's copy alone rather than racing the panel. Also
    /// refreshes the at-limit dot, so it is right whether or not
    /// the Usage tab has ever been opened.
    static func refreshRules() {
        guard Thread.isMainThread else { return }
        meter.updateRules(ContextSettings.shared.usage)
        meter.setPaused(ContextSettings.shared.usage.paused)
        ensureStarted()
        scheduleAttentionRefresh()
    }

    private nonisolated(unsafe) static var terminateObserver: NSObjectProtocol?
    private nonisolated(unsafe) static var started = false

    /// One-time wiring start, from the first client the app makes
    /// (launch, in practice): refresh the dot now and at each local
    /// midnight afterwards. No polling timer — one task sleeps
    /// until midnight, refreshes, and sleeps again.
    static func ensureStarted() {
        guard !started else { return }
        started = true
        scheduleAttentionRefresh()
        scheduleMidnight()
    }

    /// Recomputes the at-limit dot from the meter's accounted total
    /// for today and the current daily limit. Run from the wiring —
    /// at start, after each settled call, when limits or pause
    /// change (`refreshRules`), and at midnight — never from the
    /// tab, so the dot is right even if Usage was never opened.
    static func refreshAttention() async {
        await refreshAttention(
            meter: meter,
            dailyLimit: { await MainActor.run { ContextSettings.shared.usage.dailyLimit } }
        )
    }

    static func refreshAttention(
        meter: Meter,
        dailyLimit: @escaping @Sendable () async -> Int,
        day: String? = nil
    ) async {
        let day = day ?? Meter.dayString(Date(), timeZone: TimeZone.current)
        var accounted = await meter.accounted(forDay: day)
        if accounted == nil {
            // Totals have not loaded yet (start-up): one drain
            // attempt on the worker publishes them, as the tab's
            // load does first, instead of reading unknown as not
            // at the limit.
            _ = await meter.storedRows(fromDay: day, throughDay: day)
            accounted = await meter.accounted(forDay: day)
        }
        let limit = await dailyLimit()
        await MainActor.run {
            UsageAttention.shared.update(todayTokens: accounted, dailyLimit: limit)
        }
    }

    /// The next local midnight after `date`.
    static func nextMidnight(after date: Date, timeZone: TimeZone) -> Date {
        Meter.startOfNextDay(after: date, timeZone: timeZone)
    }

    @MainActor private static var attentionRefreshScheduled = false
    @MainActor private static var midnightTask: Task<Void, Never>?

    /// Coalesced dot refresh plus a batched nudge to an open Usage
    /// tab. Call after each settled call and on rule changes. Safe
    /// from any thread; the work itself hops to the main actor.
    static func scheduleAttentionRefresh() {
        Task { @MainActor in scheduleAttentionRefreshOnMain() }
    }

    @MainActor
    private static func scheduleAttentionRefreshOnMain() {
        UsageRefresher.shared.bump()
        guard !attentionRefreshScheduled else { return }
        attentionRefreshScheduled = true
        Task { @MainActor in
            await refreshAttention()
            attentionRefreshScheduled = false
        }
    }

    static func scheduleMidnight() {
        Task { @MainActor in scheduleMidnightOnMain() }
    }

    @MainActor
    private static func scheduleMidnightOnMain() {
        guard midnightTask == nil else { return }
        midnightTask = Task { @MainActor in
            while !Task.isCancelled {
                let now = Date()
                let wait = nextMidnight(after: now, timeZone: TimeZone.current).timeIntervalSince(now)
                try? await Task.sleep(for: .seconds(max(wait, 0)))
                guard !Task.isCancelled else { break }
                await refreshAttention()
                UsageRefresher.shared.bump()
            }
            midnightTask = nil
        }
    }

    static var sink: UsageSink {
        flushOnQuit()
        ensureStarted()
        let base = meter.makeSink()
        return { record in
            base(record)
            // The call has settled (the sink runs before the gate
            // release settles it, and the release wrapper below
            // schedules again): refresh the dot and nudge the tab.
            Task { @MainActor in scheduleAttentionRefresh() }
        }
    }

    static var gate: ModelGate {
        flushOnQuit()
        ensureStarted()
        let base = meter.makeGate()
        return { job, model, estimate, callID in
            let release = try await base(job, model, estimate, callID)
            return {
                release?()
                Task { @MainActor in scheduleAttentionRefresh() }
            }
        }
    }

    /// Flushes pending usage rows on quit. Called once, lazily, the
    /// first time the shared meter is used.
    static func flushOnQuit() {
        guard terminateObserver == nil else { return }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil, queue: nil
        ) { _ in
            // Rows for calls still running, then one bounded flush
            // (at most a second, then the side file) -- quit never
            // waits row by row on a locked file.
            recorder.finishAtQuit(reservationRows: meter.reservationRows())
        }
    }
}
