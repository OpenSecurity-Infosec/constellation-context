import ContextAI
import ContextDomain
import Foundation

/// Value hand-off for the usage rules. The settings panel (main
/// actor) writes `ContextSettings.shared`; the meter must never read
/// that from its actor, so it holds its own copy, updated with
/// `updateRules` whenever the panel changes a usage setting.
final class MeterRulesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UsageRules

    init(_ value: UsageRules) { self.value = value }

    func get() -> UsageRules {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: UsageRules) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// The "Pause all of it" switch, handed over as a value like the
/// rules: the panel owns the switch, the meter only reads its copy.
final class MeterPausedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ value: Bool) { self.value = value }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// The synchronous heart of the meter: reservations, the totals the
/// store worker has confirmed, and session counts the disk has not
/// accepted yet. Lock-guarded because its three sides run on
/// different threads -- the gate reserves (meter actor), the sink
/// records the real count (client thread), the worker confirms
/// persisted rows (worker thread). Settlement swaps a reservation
/// for its real count inside one lock acquisition, so a running
/// call is never counted by neither.
///
/// Day totals are never seeded by reading the disk here. The store
/// worker loads confirmed totals and pushes them in with
/// `noteStoredTotals`; until that first load lands, `totalsLoaded`
/// is false and the day's total is *unknown* -- the meter treats
/// unknown as unknown (foreground runs and counts in memory,
/// background waits), never as zero. Rows settled this session sit
/// in `unpersisted` and are added on top of the confirmed base;
/// when the worker persists one it moves base-ward atomically with
/// `notePersisted`, so the load that lands later adds to, never
/// replaces or duplicates, the counts from the meantime.
///
/// Day attribution: a call counts for the local day it *started* on,
/// stamped at reservation time and kept on its token.
final class MeterLedger: @unchecked Sendable {
    struct Token: Sendable {
        var estimate: Int
        var day: String
        var at: Date
        var job: ModelJob
        var model: String
        var noteID: UUID?
    }

    struct Actual: Sendable {
        var total: Int
        var day: String
    }

    private let lock = NSLock()
    private var tokens: [UUID: Token] = [:]
    private var reservedByDay: [String: Int] = [:]
    /// Real totals reported by the sink, waiting for the release.
    private var pendingActuals: [UUID: Actual] = [:]
    /// Real totals settled this session but not yet confirmed on
    /// disk, per call and per day.
    private var unpersisted: [UUID: Actual] = [:]
    private var unpersistedByDay: [String: Int] = [:]
    /// Totals the store worker has confirmed (loaded from disk or
    /// written this session). Merged by max on (re)load so a file
    /// deleted and recreated under us cannot lower the day.
    private var storedBaseByDay: [String: Int] = [:]
    private var totalsLoaded = false

    func lockNow() { lock.lock() }
    func unlock() { lock.unlock() }

    // The methods below run with the lock already held by `Meter`,
    // inside one actor step, except `recordActual`/`settle` and the
    // worker callbacks, which take the lock themselves.

    func isTotalsLoadedLocked() -> Bool { totalsLoaded }

    func settledTotalLocked(_ day: String) -> Int {
        (storedBaseByDay[day] ?? 0) + (unpersistedByDay[day] ?? 0)
    }

    /// Session counts only (settled-but-unpersisted plus live
    /// reservations), without any stored base. While the stored
    /// total is unknown this is the ceiling `pauseAll` can enforce.
    func inMemoryTotalLocked(_ day: String) -> Int {
        (unpersistedByDay[day] ?? 0) + (reservedByDay[day] ?? 0)
    }

    func reservedTotalLocked(_ day: String) -> Int { reservedByDay[day] ?? 0 }

    func addReservation(callID: UUID, token: Token) {
        tokens[callID] = token
        reservedByDay[token.day, default: 0] += token.estimate
    }

    private func addUnpersistedLocked(callID: UUID, actual: Actual) {
        if let previous = unpersisted[callID] {
            unpersistedByDay[previous.day, default: 0] -= previous.total
        }
        unpersisted[callID] = actual
        unpersistedByDay[actual.day, default: 0] += actual.total
    }

    /// The stamp a sink record should be stored with: its
    /// reservation's start when it has one, else the fallback (the
    /// finish time, for sink-only use without the gate).
    func stamp(for callID: UUID, fallbackAt: Date, fallbackDay: String) -> (at: Date, day: String) {
        lock.lock()
        defer { lock.unlock() }
        if let token = tokens[callID] { return (token.at, token.day) }
        return (fallbackAt, fallbackDay)
    }

    /// Records a finished call's real total. Takes the lock itself;
    /// called on the client's thread from the usage sink.
    func recordActual(callID: UUID, total: Int, day: String) {
        lock.lock()
        pendingActuals[callID] = Actual(total: total, day: day)
        lock.unlock()
    }

    /// Settles one reservation: removes it and, when the sink already
    /// reported the real count, counts that count for the
    /// reservation's day -- both inside this one lock. With no
    /// reported count (the call never reached the transport) the
    /// reservation simply goes away. Idempotent.
    func settle(callID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard let token = tokens.removeValue(forKey: callID) else {
            if let actual = pendingActuals.removeValue(forKey: callID) {
                addUnpersistedLocked(callID: callID, actual: actual)
            }
            return
        }
        reservedByDay[token.day, default: 0] -= token.estimate
        if reservedByDay[token.day] == 0 { reservedByDay[token.day] = nil }
        if let actual = pendingActuals.removeValue(forKey: callID) {
            addUnpersistedLocked(callID: callID, actual: Actual(total: actual.total, day: token.day))
        }
    }

    /// Confirmed totals pushed by the store worker. Takes the lock
    /// itself (called from the worker thread).
    func noteStoredTotals(_ totals: [String: Int]) {
        lock.lock()
        defer { lock.unlock() }
        totalsLoaded = true
        for (day, total) in totals {
            storedBaseByDay[day] = max(storedBaseByDay[day] ?? 0, total)
        }
    }

    /// One row reached the disk: move its calls' settled counts from
    /// `unpersisted` into the confirmed base, atomically. Rows with
    /// no unpersisted entry (quit-time reservation rows) do not move
    /// anything, so they never double-count against the reservation
    /// still counted in `reservedByDay`.
    func notePersisted(callID: UUID, total: Int, day: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let actual = unpersisted.removeValue(forKey: callID) else {
            // Stored before its call was released: settle the pending
            // actual straight into the base, or a reopen would load it
            // there while `settle` also adds it as unpersisted.
            if pendingActuals.removeValue(forKey: callID) != nil {
                storedBaseByDay[day, default: 0] += total
            }
            return
        }
        unpersistedByDay[actual.day, default: 0] -= actual.total
        if unpersistedByDay[actual.day] == 0 { unpersistedByDay[actual.day] = nil }
        storedBaseByDay[day, default: 0] += total
    }

    /// Whether confirmed totals have loaded, and the settled plus
    /// reserved total for a day, in one lock acquisition.
    func totals(forDay day: String) -> (loaded: Bool, total: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (totalsLoaded, settledTotalLocked(day) + reservedTotalLocked(day))
    }

    /// Settled plus reserved total for a day, nil while confirmed
    /// totals have not loaded (unknown is not zero).
    func knownTotal(forDay day: String) -> Int? {
        let result = totals(forDay: day)
        return result.loaded ? result.total : nil
    }

    /// Estimated rows for calls still running, for the quit path:
    /// each reservation becomes a row carrying its full estimate,
    /// marked cancelled and estimated, so a call cut off by quit is
    /// still counted. If the real record arrives afterwards, the
    /// UNIQUE `call_id` keeps exactly one row.
    func reservationRows() -> [(record: UsageRecord, at: Date, day: String)] {
        lock.lock()
        defer { lock.unlock() }
        return tokens.sorted { a, b in
            a.value.at != b.value.at ? a.value.at < b.value.at : a.key.uuidString < b.key.uuidString
        }.map { callID, token in
            (
                record: UsageRecord(
                    job: token.job,
                    model: token.model,
                    use: TokenUse(input: max(token.estimate, 1), estimated: true),
                    outcome: .cancelled,
                    callID: callID,
                    noteID: token.noteID
                ),
                at: token.at,
                day: token.day
            )
        }
    }
}

/// Holds every call to the daily token limit, in the same step that
/// reserves budget for it -- without ever waiting for the disk. The
/// store worker (see `UsageRecorder`) owns the file and pushes
/// confirmed totals into the ledger; this actor only reads memory.
///
/// Rules (card M3 shows them): `dailyLimit == 0` means no daily
/// limit (the settings screen shows "No limit"); `askOver == 0`
/// means never ask ("Never ask"). `warnOnly` lets calls run past
/// the limit. A background job over `askOver` is refused with
/// `ModelError.tooLargeNeedsApproval`, never asked and never told
/// "tomorrow". While confirmed day totals have not loaded yet
/// (file locked, missing, read-only or damaged), foreground calls
/// run and count in memory and background jobs are refused with
/// `ModelError.usageStoreUnavailable` until the worker's load lands;
/// under `pauseAll`, foreground runs only until the in-memory count
/// alone reaches the daily limit. Counts from the meantime are
/// already in the ledger and stay counted on top of the loaded base.
public actor Meter {
    /// Asks the person before a large foreground call (card M3).
    /// Background jobs never reach this closure.
    public typealias Confirm = @Sendable (_ estimatedTokens: Int) async -> Bool

    /// What a person is told when a call meets the pause switch:
    /// said where the AI action was started, in the refusal itself.
    public static let pausedMessage = "AI work is paused in Settings → Usage. Switch “Pause all of it” off to run it again."

    private let recorder: UsageRecorder
    private let ledger = MeterLedger()
    private let rulesBox: MeterRulesBox
    private let pausedBox: MeterPausedBox
    private let confirm: Confirm
    private let now: @Sendable () -> Date
    private let timeZoneProvider: @Sendable () -> TimeZone

    public init(
        recorder: UsageRecorder,
        rules: UsageRules,
        confirm: @escaping @Sendable (Int) async -> Bool,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current },
        paused: Bool? = nil
    ) {
        self.recorder = recorder
        rulesBox = MeterRulesBox(rules)
        pausedBox = MeterPausedBox(paused ?? rules.paused)
        self.confirm = confirm
        self.now = now
        timeZoneProvider = timeZone
        recorder.attach(ledger: ledger)
    }

    /// Hands the meter a new rules value (from the main thread,
    /// when a usage setting changes). Applies to the next call.
    public nonisolated func updateRules(_ rules: UsageRules) {
        rulesBox.set(rules)
    }

    /// Hands the meter the "Pause all of it" switch (from the main
    /// thread, when the panel flips it). Applies to the next call.
    public nonisolated func setPaused(_ paused: Bool) {
        pausedBox.set(paused)
    }

    /// Whether "Pause all of it" is on.
    public nonisolated var isPaused: Bool { pausedBox.get() }

    // MARK: - Days

    /// The Gregorian local day containing `date` in `timeZone`,
    /// `yyyy-MM-dd`. Always Gregorian: the person's calendar (for
    /// example Buddhist years) must not leak into day keys.
    public static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// The first moment of the next local day after `date`. Where
    /// midnight is skipped (a DST jump at 00:00, or a whole skipped
    /// date), calendar arithmetic lands on the first moment that
    /// does exist, never back on the same day.
    public static func startOfNextDay(after date: Date, timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: date)
        var next = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        var attempts = 0
        while (next <= date || calendar.isDate(next, inSameDayAs: date)) && attempts < 3 {
            next = calendar.date(byAdding: .day, value: 1, to: next) ?? next.addingTimeInterval(86_400)
            attempts += 1
        }
        return next
    }

    // MARK: - Reserving

    /// Reserves `estimate` tokens for one call, or throws
    /// `ModelError.gateRefused` (paused, or a declined large job),
    /// `.waitsUntil` (daily limit), `.tooLargeNeedsApproval`
    /// (background over `askOver`), `.usageStoreUnavailable`
    /// (background while day totals are unknown) or `.gateRefused`
    /// (foreground over `askOver`, declined) before anything is
    /// sent. The decision and the reservation happen in one lock
    /// acquisition over in-memory totals (the only suspension, the
    /// confirm prompt, happens before and everything is re-read
    /// after it), so concurrent calls cannot pass the limit
    /// together and no call ever waits on the disk here.
    public func reserve(callID: UUID, job: ModelJob, estimate: Int, model: String = "") async throws {
        // The pause switch comes first: while it is on, no call runs
        // and nobody is asked -- background work and questions both
        // wait for it to be switched off, told in the refusal.
        if pausedBox.get() {
            throw ModelError.gateRefused(Self.pausedMessage)
        }
        let preliminaryRules = rulesBox.get()
        if preliminaryRules.askOver > 0, estimate > preliminaryRules.askOver {
            if job.isBackground {
                throw ModelError.tooLargeNeedsApproval(estimate: estimate)
            }
            guard await confirm(estimate) else {
                // A cancelled wait is a cancellation, not a refusal:
                // the caller already knows they stopped it.
                if Task.isCancelled { throw CancellationError() }
                throw ModelError.gateRefused(
                    "This job is larger than your limit for one run, so it didn't start."
                )
            }
        }
        let startedAt = now()
        // The zone is read fresh for every call, so a time-zone
        // change takes effect on the next call, not at relaunch.
        let timeZone = timeZoneProvider()
        let day = Self.dayString(startedAt, timeZone: timeZone)
        let tomorrow = Self.startOfNextDay(after: startedAt, timeZone: timeZone)
        // Everything is re-read and re-decided below, inside the one
        // lock acquisition that also makes the reservation: the
        // question above may have been open while the pause switch
        // was flipped, the limits changed, other calls used or
        // reserved tokens, or this task was cancelled. No `await`
        // sits between that check and the reservation, so a yes
        // given while the question was up is not sent after any of
        // those changed underneath it.
        let wasCancelled = Task.isCancelled

        enum Decision { case allow, paused, cancelled, waitAtLimit, waitBackgroundAtLimit, waitForCounts }
        let decision: Decision = {
            ledger.lockNow()
            defer { ledger.unlock() }
            if wasCancelled || Task.isCancelled { return .cancelled }
            if pausedBox.get() { return .paused }
            let finalRules = rulesBox.get()
            if finalRules.dailyLimit > 0 {
                if !ledger.isTotalsLoadedLocked() {
                    // Unknown is not zero, but it is not unlimited
                    // either: under `pauseAll` foreground runs only
                    // until the in-memory count alone reaches the
                    // limit, then the normal limit answer holds it.
                    // Background waits for the worker's load instead
                    // of a guessed total -- unless the rules say
                    // never to hold calls at all (`warnOnly`).
                    switch finalRules.atLimit {
                    case .pauseAll:
                        if ledger.inMemoryTotalLocked(day) + estimate > finalRules.dailyLimit {
                            return .waitAtLimit
                        }
                        if job.isBackground { return .waitForCounts }
                    case .pauseBackground:
                        if job.isBackground { return .waitForCounts }
                    case .warnOnly:
                        break
                    }
                } else {
                    let total = ledger.settledTotalLocked(day) + ledger.reservedTotalLocked(day) + estimate
                    if total > finalRules.dailyLimit {
                        switch finalRules.atLimit {
                        case .pauseAll: return .waitAtLimit
                        case .pauseBackground: if job.isBackground { return .waitBackgroundAtLimit }
                        case .warnOnly: break
                        }
                    }
                }
            }
            ledger.addReservation(callID: callID, token: MeterLedger.Token(
                estimate: estimate, day: day, at: startedAt, job: job, model: model, noteID: nil
            ))
            return .allow
        }()
        switch decision {
        case .paused:
            throw ModelError.gateRefused(Self.pausedMessage)
        case .cancelled:
            throw CancellationError()
        case .allow:
            if !ledger.totals(forDay: day).loaded { recorder.kick() }
            return
        case .waitAtLimit:
            throw ModelError.waitsUntil(tomorrow)
        case .waitBackgroundAtLimit:
            throw ModelError.backgroundWaitsUntilTomorrow(tomorrow)
        case .waitForCounts:
            recorder.kick()
            throw ModelError.usageStoreUnavailable
        }
    }

    /// Tokens accounted to a local day so far: confirmed stored
    /// totals plus session counts not yet on disk plus live
    /// reservations. Nil while confirmed totals have not loaded --
    /// unknown is not zero. For the usage screen (card M3).
    public func accounted(forDay day: String) -> Int? {
        ledger.knownTotal(forDay: day)
    }

    // MARK: - Client wiring

    /// The gate for `ModelClient`: reserves against the limit and
    /// returns the release that settles the reservation with the
    /// real count the sink reported (the client calls the sink
    /// first, then the release, exactly once per passed gate).
    public nonisolated func makeGate() -> ModelGate {
        { [weak self] job, model, estimate, callID in
            guard let self else { return nil }
            try await reserve(callID: callID, job: job, estimate: estimate, model: model)
            return { [ledger] in ledger.settle(callID: callID) }
        }
    }

    /// The sink for `ModelClient`: stamps the record with its
    /// reservation's start day (see `MeterLedger`), notes the real
    /// count for the release to settle with, and queues the row for
    /// the store worker without blocking the caller.
    public nonisolated func makeSink() -> UsageSink {
        let now = self.now
        let timeZoneProvider = self.timeZoneProvider
        return { [ledger, recorder] record in
            let fallback = now()
            let stamp = ledger.stamp(
                for: record.callID,
                fallbackAt: fallback,
                fallbackDay: Self.dayString(fallback, timeZone: timeZoneProvider())
            )
            ledger.recordActual(callID: record.callID, total: record.use.total, day: stamp.day)
            recorder.enqueue(record, at: stamp.at, day: stamp.day)
        }
    }

    /// Estimated rows for calls still running, for the quit path
    /// (see `MeterLedger.reservationRows`).
    public nonisolated func reservationRows() -> [(record: UsageRecord, at: Date, day: String)] {
        ledger.reservationRows()
    }

    /// Marks a suggestion taken or passed against its call (card
    /// Z2), through the recorder so unflushed rows are handled too.
    @discardableResult
    public nonisolated func markOutcome(callID: UUID, outcome: SuggestionOutcome) async -> Bool {
        await recorder.markOutcome(callID: callID, outcome: outcome)
    }

    /// Rows on disk in a day range, after a drain attempt on the
    /// worker. Nil when the usage file cannot be opened; the
    /// in-memory ledger still holds the counts in that case.
    public nonisolated func storedRows(fromDay: String, throughDay: String) async -> [UsageRow]? {
        await recorder.storedRows(fromDay: fromDay, throughDay: throughDay)
    }

    /// The whole usage table as CSV (ids and numbers only), after a
    /// drain attempt on the worker. Nil when the usage file cannot
    /// be opened.
    public nonisolated func csvExport() async -> String? {
        await recorder.csvExport()
    }
}
