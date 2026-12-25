import ContextAI
import ContextDomain
import Foundation

/// The synchronous heart of the meter: reservations, settled day
/// totals and the stub of each finished call waiting for its gate
/// release. Lock-guarded because the two sides of a settlement run
/// on different threads -- the sink records the real count, then the
/// gate's release closure (synchronous, by the client's design)
/// swaps the reservation for that count. The swap happens inside one
/// lock acquisition, so there is no moment when a running call is
/// counted by neither its reservation nor its real use.
///
/// Day attribution: a call counts for the local day it *started* on,
/// stamped here at reservation time and kept on its token. A call
/// that finishes after midnight therefore charges the day whose
/// budget the reservation was checked against, never the new day.
final class MeterLedger: @unchecked Sendable {
    struct Token: Sendable {
        var estimate: Int
        var day: String
        var at: Date
    }

    struct Actual: Sendable {
        var total: Int
        var day: String
        var at: Date
    }

    private let lock = NSLock()
    private var tokens: [UUID: Token] = [:]
    private var reservedByDay: [String: Int] = [:]
    /// Real totals reported by the sink, waiting for the release.
    private var pendingActuals: [UUID: Actual] = [:]
    /// Totals already on disk (seeded lazily from the store per day).
    private var seededByDay: [String: Int] = [:]
    /// Totals settled this session but not yet known to be on disk.
    /// Kept apart from `seededByDay` so seeding a day late (a call
    /// settled before its day was first reserved against) adds to
    /// the stored total instead of replacing or duplicating it.
    private var sessionSettledByDay: [String: Int] = [:]

    func lockNow() { lock.lock() }
    func unlock() { lock.unlock() }

    // The methods below run with the lock already held by `Meter`,
    // inside one actor step, except `recordActual`/`settle`, which
    // take the lock themselves (sink and release closures).

    func isSeeded(_ day: String) -> Bool { seededByDay[day] != nil }

    func seed(_ day: String, storedTotal: Int) {
        seededByDay[day] = storedTotal
    }

    func settledTotal(_ day: String) -> Int {
        (seededByDay[day] ?? 0) + (sessionSettledByDay[day] ?? 0)
    }

    func reservedTotal(_ day: String) -> Int { reservedByDay[day] ?? 0 }

    func addReservation(callID: UUID, estimate: Int, day: String, at: Date) {
        tokens[callID] = Token(estimate: estimate, day: day, at: at)
        reservedByDay[day, default: 0] += estimate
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
    func recordActual(callID: UUID, total: Int, day: String, at: Date) {
        lock.lock()
        pendingActuals[callID] = Actual(total: total, day: day, at: at)
        lock.unlock()
    }

    /// Settles one reservation: removes it and, when the sink already
    /// reported the real count, adds that count to the reservation's
    /// day -- both inside this one lock, so the call is always
    /// counted. With no reported count (the call never reached the
    /// transport) the reservation simply goes away. Idempotent.
    func settle(callID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard let token = tokens.removeValue(forKey: callID) else {
            // No reservation (sink-only use): count the actual under
            // its own day so the day total still reflects it.
            if let actual = pendingActuals.removeValue(forKey: callID) {
                sessionSettledByDay[actual.day, default: 0] += actual.total
            }
            return
        }
        reservedByDay[token.day, default: 0] -= token.estimate
        if reservedByDay[token.day] == 0 { reservedByDay[token.day] = nil }
        if let actual = pendingActuals.removeValue(forKey: callID) {
            sessionSettledByDay[token.day, default: 0] += actual.total
        }
    }

    /// Settled total for a day, for tests and the usage screen.
    func total(forDay day: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return settledTotal(day) + reservedTotal(day)
    }
}

/// Holds every call to the daily token limit, in the same step that
/// reserves budget for it.
///
/// Unlike the plan's draft, `reserve` reads the day's total here --
/// settled rows plus live reservations -- instead of trusting a
/// number the caller read earlier. Calls that start together are
/// therefore judged one after another against an up-to-date total
/// and cannot pass the limit together. The clock and calendar are
/// injected and consulted on every call, so midnight, a clock or
/// time-zone change, and 23/25-hour DST days all take effect on the
/// next call; rules are likewise re-read from the provider on every
/// call, so a limit changed in Settings applies to the next call.
///
/// Rule meanings decided here (settings allow 0, so 0 must mean
/// something safe): `dailyLimit == 0` disables the daily limit --
/// there is otherwise no way to say "unlimited", and a zero limit
/// would brick every job. `askOver == 0` disables asking.
/// `warnOnly` lets calls run past the limit. When the usage file is
/// unusable, foreground calls still run and count in memory while
/// background jobs wait (`ModelError.waitsUntil`).
public actor Meter {
    /// Asks the person before a large foreground call. The app's
    /// current version always answers false (no confirmation screen
    /// exists yet; card M3), so such calls are refused with a plain
    /// sentence. Background jobs never reach this closure.
    public typealias Confirm = @Sendable (_ estimatedTokens: Int) async -> Bool

    private let recorder: UsageRecorder
    private let ledger = MeterLedger()
    private let rules: @Sendable () -> UsageRules
    private let confirm: Confirm
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    public init(
        recorder: UsageRecorder,
        rules: @escaping @Sendable () -> UsageRules,
        confirm: @escaping @Sendable (Int) async -> Bool,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.recorder = recorder
        self.rules = rules
        self.confirm = confirm
        self.now = now
        self.calendar = calendar
    }

    /// Convenience for a meter with the production-shaped store at
    /// `path` (nil = in-memory usage file).
    public init(
        path: String?,
        rules: @escaping @Sendable () -> UsageRules,
        confirm: @escaping @Sendable (Int) async -> Bool,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        recorder = UsageRecorder(path: path)
        self.rules = rules
        self.confirm = confirm
        self.now = now
        self.calendar = calendar
    }

    // MARK: - Days

    /// The local day containing `date` in `calendar`, `yyyy-MM-dd`.
    public static func dayString(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// The next local midnight after `date`. `Calendar` arithmetic
    /// makes this land correctly on 23- and 25-hour DST days.
    public static func startOfNextDay(after date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    // MARK: - Reserving

    /// Reserves `estimate` tokens for one call, or throws
    /// `ModelError.waitsUntil` / `.gateRefused` before anything is
    /// sent. The day total is read and the reservation made in this
    /// one actor step (the only suspension, the confirm prompt,
    /// happens before the decision and everything is re-read after
    /// it), so concurrent calls cannot slip past the limit together.
    public func reserve(callID: UUID, job: ModelJob, estimate: Int) async throws {
        let preliminaryRules = rules()
        if preliminaryRules.askOver > 0, estimate > preliminaryRules.askOver {
            if job.isBackground {
                throw ModelError.waitsUntil(Self.startOfNextDay(after: now(), calendar: calendar))
            }
            guard await confirm(estimate) else {
                throw ModelError.gateRefused(
                    "That call is estimated at \(estimate) tokens, over your ask-before limit, so it was not sent."
                )
            }
        }
        let startedAt = now()
        let day = Self.dayString(startedAt, calendar: calendar)
        let tomorrow = Self.startOfNextDay(after: startedAt, calendar: calendar)
        if job.isBackground, !recorder.isPersistent {
            throw ModelError.waitsUntil(tomorrow)
        }
        seedIfNeeded(day)
        let finalRules = rules()
        // Decision and reservation in one lock acquisition: the total
        // that was judged is the total the reservation then joins.
        let waits: Bool = {
            ledger.lockNow()
            defer { ledger.unlock() }
            let total = ledger.settledTotal(day) + ledger.reservedTotal(day) + estimate
            if finalRules.dailyLimit > 0, total > finalRules.dailyLimit {
                switch finalRules.atLimit {
                case .pauseAll: return true
                case .pauseBackground: return job.isBackground
                case .warnOnly: break
                }
            }
            ledger.addReservation(callID: callID, estimate: estimate, day: day, at: startedAt)
            return false
        }()
        if waits { throw ModelError.waitsUntil(tomorrow) }
    }

    private func seedIfNeeded(_ day: String) {
        ledger.lockNow()
        let seeded = ledger.isSeeded(day)
        ledger.unlock()
        guard !seeded else { return }
        let stored = recorder.storedTotal(day: day) ?? 0
        ledger.lockNow()
        if !ledger.isSeeded(day) { ledger.seed(day, storedTotal: stored) }
        ledger.unlock()
    }

    /// Tokens accounted to a local day so far: settled real counts
    /// plus live reservations. For the usage screen (card M3); the
    /// durable record is the store itself.
    public func accounted(forDay day: String) -> Int {
        seedIfNeeded(day)
        return ledger.total(forDay: day)
    }

    // MARK: - Client wiring

    /// The gate for `ModelClient`: reserves against the limit and
    /// returns the release that settles the reservation with the
    /// real count the sink reported (the client calls the sink
    /// first, then the release, exactly once per passed gate).
    public nonisolated func makeGate() -> ModelGate {
        { [weak self] job, _, estimate, callID in
            guard let self else { return nil }
            try await reserve(callID: callID, job: job, estimate: estimate)
            return { [ledger] in ledger.settle(callID: callID) }
        }
    }

    /// The sink for `ModelClient`: stamps the record with its
    /// reservation's start day (see `MeterLedger`), notes the real
    /// count for the release to settle with, and queues the row for
    /// disk without blocking the caller.
    public nonisolated func makeSink() -> UsageSink {
        let now = self.now
        let calendar = self.calendar
        return { [ledger, recorder] record in
            let fallback = now()
            let stamp = ledger.stamp(
                for: record.callID,
                fallbackAt: fallback,
                fallbackDay: Self.dayString(fallback, calendar: calendar)
            )
            ledger.recordActual(callID: record.callID, total: record.use.total, day: stamp.day, at: stamp.at)
            recorder.enqueue(record, at: stamp.at, day: stamp.day)
        }
    }

    /// Marks a suggestion taken or passed against its call (card
    /// Z2), through the recorder so unflushed rows are handled too.
    @discardableResult
    public nonisolated func markOutcome(callID: UUID, outcome: SuggestionOutcome) -> Bool {
        recorder.markOutcome(callID: callID, outcome: outcome)
    }

    /// Rows on disk in a day range, after draining pending writes.
    /// Nil when the usage file is unusable; the in-memory ledger
    /// still holds the counts in that case.
    public nonisolated func storedRows(fromDay: String, throughDay: String) -> [UsageRow]? {
        recorder.storedRows(fromDay: fromDay, throughDay: throughDay)
    }
}
