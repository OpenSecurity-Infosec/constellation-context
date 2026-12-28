import ContextDomain
import Foundation

/// A job as the person sees it in Settings, Refresh.
public struct RefreshJobState: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var about: String
    public var detail: String?
    public var usesModel: Bool
    public var changesNote: Bool
    public var times: [RefreshWhen]
    public var past: RefreshPast
    /// When it runs next. In the past or now: in a moment.
    public var next: Date?
    /// Newest first.
    public var runs: [RefreshRun]
    public var isRunning = false
    public var note: RefreshNote?

    public init(
        id: String, title: String, about: String, detail: String? = nil, usesModel: Bool, changesNote: Bool = false, times: [RefreshWhen], past: RefreshPast, next: Date? = nil,
        runs: [RefreshRun] = [], isRunning: Bool = false, note: RefreshNote? = nil
    ) {
        (self.id, self.title, self.about, self.detail, self.usesModel, self.changesNote, self.times) = (id, title, about, detail, usesModel, changesNote, times)
        (self.past, self.next, self.runs, self.isRunning, self.note) = (past, next, runs, isRunning, note)
    }
}

/// Runs the jobs that only touch this Mac. It has no timer: something calls
/// `runDue` and is told when to call again. That is `RefreshCenter` in the app
/// today; another scheduler can take its place, or call `run` for one job.
public actor RefreshRunner {
    public let jobs: [any RefreshJob]
    private let ledger: RefreshLedger
    private let rules: @Sendable () async -> RefreshSettings
    private let isOnPower: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let calendar: @Sendable () -> Calendar

    /// What the file says too, but a disk that is full must not make a job run
    /// over and over.
    private var pasts: [String: RefreshPast] = [:]
    private var lastRules: [String: ResolvedRefresh] = [:]
    private var busy: Set<String> = []
    /// Of `busy`: those that took longer than `limit`. They count as failed, are
    /// not started again, and tell how it went if they do end.
    private var late: Set<String> = []
    private let limit: Duration

    /// The most time the others wait for one job.
    public static let limit = Duration.seconds(10 * 60)

    public init(
        jobs: [any RefreshJob], ledger: RefreshLedger, rules: @escaping @Sendable () async -> RefreshSettings,
        isOnPower: @escaping @Sendable () -> Bool = { true }, now: @escaping @Sendable () -> Date = { Date() }, calendar: @escaping @Sendable () -> Calendar = { .current },
        limit: Duration = RefreshRunner.limit
    ) {
        self.limit = limit
        (self.jobs, self.ledger, self.rules, self.isOnPower, self.now, self.calendar) = (jobs, ledger, rules, isOnPower, now, calendar)
    }

    // MARK: - When

    /// Runs what is due, one after the other, and gives back when to ask again.
    /// Asked late, after a night's sleep, it runs each job once.
    public func runDue() async -> Date? {
        for job in jobs where await job.isThere() {
            let rule = await rule(job)
            guard let next = RefreshPlanner.next(rule, followed(job.id, rule), now: now(), calendar: calendar()), next <= now() else { continue }
            await work(job, rule, byHand: false)
        }
        var next: Date?
        for job in jobs where await job.isThere() {
            let rule = await rule(job)
            guard !busy.contains(job.id), let at = RefreshPlanner.next(rule, followed(job.id, rule), now: now(), calendar: calendar()) else { continue }
            next = min(next ?? at, at)
        }
        return next
    }

    /// Runs one job now, whatever its plan says. Nil when it is running already
    /// or there is no such job. What has not changed is still not sent, and the
    /// meter is still asked.
    @discardableResult
    public func run(_ id: String) async -> RefreshRun? {
        guard let job = jobs.first(where: { $0.id == id }), await job.isThere() else { return nil }
        let rule = await rule(job)
        _ = followed(id, rule)
        return await work(job, rule, byHand: true)
    }

    /// Files changed, relative to the vault. No path at all: any may have.
    /// True when a job waits for one of them.
    @discardableResult
    public func heard(_ paths: [String]) -> Bool {
        var isAny = false
        for job in jobs where (paths.isEmpty ? [""] : paths).contains(where: job.hears) {
            var past = past(job.id)
            past.changedAt = now()
            keep(past, job.id)
            isAny = true
        }
        return isAny
    }

    private func rule(_ job: any RefreshJob) async -> ResolvedRefresh { await rules().resolved(job.id) }

    /// A job that was just turned on, or got another time, starts from now:
    /// what it missed meanwhile was not wanted.
    private func followed(_ id: String, _ rule: ResolvedRefresh) -> RefreshPast {
        var past = past(id)
        if let last = lastRules[id], (last.paused && !rule.paused) || last.when != rule.when {
            (past.anchor, past.retryAt, past.failures) = (now(), nil, 0)
            // It can have missed a change while it was off.
            if last.paused { past.changedAt = now() }
            keep(past, id)
        }
        let caughtUp = RefreshPlanner.caughtUp(past, now: now())
        if caughtUp != past {
            past = caughtUp
            keep(past, id)
        }
        lastRules[id] = rule
        return past
    }

    // MARK: - One run

    @discardableResult
    private func work(_ job: any RefreshJob, _ rule: ResolvedRefresh, byHand: Bool) async -> RefreshRun? {
        guard busy.insert(job.id).inserted else { return nil }
        let start = now(), before = past(job.id)
        let (ends, end) = AsyncStream.makeStream(of: RefreshRun?.self)
        Task {
            end.yield(await attempt(job, rule, byHand: byHand))
            end.finish()
        }
        // One that waits for a dead disk can't be stopped, only left alone. The
        // time the Mac sleeps doesn't count.
        let timer = Task { [limit] in
            if (try? await Task.sleep(for: limit, clock: .suspending)) != nil { end.finish() }
        }
        defer { timer.cancel() }
        for await run in ends { return run }
        // Whoever asked has gone, or it ended this very moment.
        guard !Task.isCancelled, busy.contains(job.id) else { return nil }
        late.insert(job.id)
        var past = before
        past.changedAt = self.past(job.id).changedAt
        keep(RefreshPlanner.after(.failed, past, reason: .failed, now: now()), job.id)
        let run = RefreshRun(at: start, outcome: .failed, reason: .failed)
        try? ledger.record(run, job: job.id)
        return run
    }

    private func attempt(_ job: any RefreshJob, _ rule: ResolvedRefresh, byHand: Bool) async -> RefreshRun? {
        defer {
            busy.remove(job.id)
            late.remove(job.id)
        }
        let start = now()
        var past = past(job.id)
        if rule.onlyOnPower, !byHand, !isOnPower() {
            keep(RefreshPlanner.after(.waits, past, retryAt: start.addingTimeInterval(RefreshPlanner.powerCheck), reason: .power, now: start), job.id)
            return nil
        }
        let isForChange = past.changedAt != nil && rule.when.isAfterChange && !byHand
        // What changes from here on is looked at again.
        past.changedAt = nil
        keep(past, job.id)
        let spent = RefreshSpent()
        var fingerprint: String?, run: RefreshRun?, retryAt: Date?, isWritten = true

        do {
            let seen = rule.onlyIfChanged ? (try? ledger.seen(job: job.id)) ?? RefreshSeen() : RefreshSeen()
            let reading = try await job.read(RefreshQuestion(
                now: start, seen: seen, maxTokens: job.usesModel ? rule.maxTokens : 0,
                lastLooked: past.checkedAt ?? (try? ledger.runs(job: job.id))?.last?.at))
            var known = past
            if reading.hasWork { known.fingerprint = nil }
            switch RefreshPlanner.step(rule, reading.inputs, known, editedAt: reading.editedAt, byHand: byHand, now: start) {
            case .skip:
                run = RefreshRun(at: start, outcome: .unchanged, reason: reading.reason)
                // That a file it doesn't read was saved is no news.
                isWritten = !isForChange
            case .wait(let until, let reason):
                run = RefreshRun(at: start, outcome: .waits, reason: reason)
                (retryAt, isWritten) = (until, false)
            case .run:
                if job.usesModel {
                    guard reading.tokens <= rule.maxTokens else { throw RefreshStop.needsPerson(.tooLarge) }
                    try await job.ask(reading.tokens)
                }
                // Should Context end in the middle of it, this is what it
                // finds at its next start, and not a job that was never tried.
                keep(RefreshPlanner.after(.failed, past, now: start), job.id)
                let done = try await job.run(reading, spent)
                fingerprint = RefreshFingerprint.of(reading.inputs)
                try? ledger.see(reading.inputs, job: job.id, at: start)
                run = RefreshRun(at: start, outcome: .done, changes: done.changes, tokens: spent.tokens, reason: done.reason)
            }
        } catch RefreshStop.waits(let until, let reason) {
            run = RefreshRun(at: start, outcome: .waits, tokens: spent.tokens, reason: reason)
            (retryAt, isWritten) = (until, reason == .dailyLimit || spent.tokens > 0)
        } catch RefreshStop.edited {
            run = RefreshRun(at: start, outcome: .waits, tokens: spent.tokens, reason: .edited)
            // Also with the choice off: each try can cost tokens.
            let quiet = max(Double(rule.skipIfEditedWithinMinutes) * 60, RefreshPlanner.backOff.last ?? 0)
            (retryAt, isWritten) = (now().addingTimeInterval(quiet), spent.tokens > 0)
        } catch RefreshStop.needsPerson(let reason) {
            run = RefreshRun(at: start, outcome: .needsPerson, tokens: spent.tokens, reason: reason)
        } catch {
            let reason: RefreshReason = if case RefreshStop.failed(let why) = error { why } else { .failed }
            run = RefreshRun(at: start, outcome: .failed, tokens: spent.tokens, reason: reason)
        }

        guard let run else { return nil }
        // `heard` can have put a change there meanwhile.
        past.changedAt = self.past(job.id).changedAt
        keep(RefreshPlanner.after(run.outcome, past, fingerprint: fingerprint, retryAt: retryAt, reason: run.reason, now: now()), job.id)
        if isWritten { try? ledger.record(run, job: job.id) }
        return run
    }

    // MARK: - What is remembered

    private func past(_ id: String) -> RefreshPast {
        if let past = pasts[id] { return past }
        let past: RefreshPast
        if let known = try? ledger.past(job: id) { past = known } else {
            past = RefreshPast(anchor: now())
            try? ledger.save(past, job: id)
        }
        pasts[id] = past
        return past
    }

    private func keep(_ past: RefreshPast, _ id: String) {
        pasts[id] = past
        try? ledger.save(past, job: id)
    }

    // MARK: - For the screen

    public func states() async -> [RefreshJobState] {
        var out: [RefreshJobState] = []
        for job in jobs where await job.isThere() {
            let rule = await rule(job), note = await job.note(), past = followed(job.id, rule)
            out.append(RefreshJobState(
                id: job.id, title: job.title, about: job.about, detail: job.detail, usesModel: job.usesModel, changesNote: job.changesNote, times: job.times, past: past,
                next: RefreshPlanner.next(rule, past, now: now(), calendar: calendar()), runs: (try? ledger.runs(job: job.id)) ?? [],
                isRunning: busy.contains(job.id) && !late.contains(job.id), note: note))
        }
        return out
    }
}

extension RefreshWhen {
    /// It waits for something to change and not for a time.
    public var isAfterChange: Bool {
        switch self {
        case .whenChanged, .afterQuiet: true
        case .every, .daily, .weekly: false
        }
    }
}
