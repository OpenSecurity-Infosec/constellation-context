import CryptoKit
import Foundation

/// One thing a job reads: what it is called and a hash of what is in it. Never
/// its text.
public struct RefreshInput: Hashable, Sendable {
    public var id: String
    public var hash: String

    public init(id: String, hash: String) { (self.id, self.hash) = (id, hash) }

    /// SHA-256 as text, for names and for contents.
    public static func hash(_ data: some DataProtocol) -> String {
        SHA256.hash(data: data).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }
}

/// All a job reads as one short text. The same things in any order give the
/// same one, and any other name or content gives another.
public enum RefreshFingerprint {
    public static func of(_ inputs: some Sequence<RefreshInput>) -> String {
        var all = Data()
        for input in inputs.sorted(by: { ($0.id, $0.hash) < ($1.id, $1.hash) }) {
            // With its length before it, no part can pass for two.
            for part in [input.id, input.hash] {
                withUnsafeBytes(of: UInt64(part.utf8.count).bigEndian) { all.append(contentsOf: $0) }
                all.append(contentsOf: part.utf8)
            }
        }
        return RefreshInput.hash(all)
    }
}

/// How a run ended.
public enum RefreshOutcome: String, Sendable {
    /// It did its work, also when nothing came of it.
    case done
    /// Nothing it reads had changed, so it did nothing.
    case unchanged
    /// It goes on by itself, later.
    case waits
    /// It can't go on without the person.
    case needsPerson
    case failed
}

/// Why a job did not do its work, or did only a part of it.
public enum RefreshReason: String, CaseIterable, Sendable {
    case dailyLimit, edited, power, countsUnknown, notReady
    case allPaused, tooLarge, noKey, noNote, hiddenNote, namesClient, holdsSecret, stillWaiting, unsure, scripts
    case unreachable, badAnswer, failed
}

/// One run, for the person's own screen: numbers and words of ours, no text.
public struct RefreshRun: Equatable, Sendable {
    public var at: Date
    public var outcome: RefreshOutcome
    public var changes: Int
    /// What the models used, also when it failed.
    public var tokens: Int
    public var reason: RefreshReason?

    public init(at: Date, outcome: RefreshOutcome, changes: Int = 0, tokens: Int = 0, reason: RefreshReason? = nil) {
        (self.at, self.outcome, self.changes, self.tokens, self.reason) = (at, outcome, max(0, changes), max(0, tokens), reason)
    }
}

/// What is remembered about a job between its runs.
public struct RefreshPast: Equatable, Sendable {
    /// Every time in the plan up to here is dealt with. A new job starts with
    /// the moment it was first seen, so it waits for its first time.
    public var anchor: Date
    /// Something it listens to has changed since it last looked.
    public var changedAt: Date?
    /// Of what it read when it last did its work.
    public var fingerprint: String?
    /// When it last did its work, or found that nothing had changed.
    public var checkedAt: Date?
    /// Failures in a row.
    public var failures = 0
    /// When to try again. It goes before the plan.
    public var retryAt: Date?
    /// Why it is waiting, or what was left undone.
    public var reason: RefreshReason?

    public init(anchor: Date) { self.anchor = anchor }
}

/// When a job runs and whether it has to: pure rules, with no clock, no disk
/// and no model. Whatever wakes jobs up, this app or another scheduler, asks
/// here.
public enum RefreshPlanner {
    /// A change is looked at after this long without another one.
    public static let settle: TimeInterval = 20
    /// After a failure. After the last one it waits for its next time.
    public static let backOff: [TimeInterval] = [5 * 60, 30 * 60]
    /// How often to look whether the Mac is plugged in by now.
    public static let powerCheck: TimeInterval = 10 * 60

    // MARK: - When

    /// When the job wants to run next: a time that has passed says now. Nil
    /// while it is paused, and while it waits for a change. Several times
    /// missed in a row are one time, because all lie after the same `anchor`.
    public static func next(_ rule: ResolvedRefresh, _ past: RefreshPast, now: Date, calendar: Calendar) -> Date? {
        guard !rule.paused else { return nil }
        // Not one from before the clock was put back.
        if let retry = past.retryAt, retry < now.addingTimeInterval(2 * 86_400) { return retry }
        let from = min(past.anchor, now)
        switch rule.when {
        case .every(let minutes): return from.addingTimeInterval(Double(max(1, minutes)) * 60)
        case .daily(let hour, let weekdaysOnly):
            var day = from
            for _ in 0..<8 {
                guard let next = time(after: day, hour, calendar: calendar) else { return nil }
                if !weekdaysOnly || (2...6).contains(calendar.component(.weekday, from: next)) { return next }
                day = next
            }
            return nil
        case .weekly(let weekday, let hour): return time(after: from, hour, weekday: weekday, calendar: calendar)
        case .afterQuiet(let minutes): return past.changedAt?.addingTimeInterval(Double(max(0, minutes)) * 60)
        case .whenChanged: return past.changedAt?.addingTimeInterval(settle)
        }
    }

    private static func time(after date: Date, _ hour: Int, weekday: Int? = nil, calendar: Calendar) -> Date? {
        func next(_ date: Date) -> Date? {
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: 0, second: 0, weekday: weekday), matchingPolicy: .nextTime)
        }
        guard let time = next(date) else { return nil }
        // The night the clocks go back has this hour twice. Only the first counts.
        return calendar.component(.hour, from: time.addingTimeInterval(-3_600)) == hour ? next(time) : time
    }

    /// After the clock was put back: nothing remembered lies ahead. Else the
    /// next time moves on with every look and is never reached.
    public static func caughtUp(_ past: RefreshPast, now: Date) -> RefreshPast {
        var past = past
        past.anchor = min(past.anchor, now)
        past.changedAt = past.changedAt.map { min($0, now) }
        past.checkedAt = past.checkedAt.map { min($0, now) }
        return past
    }

    // MARK: - Whether

    public enum Step: Equatable, Sendable {
        /// Nothing changed: no model is asked, and a run with 0 tokens is
        /// written down.
        case skip
        case wait(until: Date, RefreshReason)
        case run
    }

    /// `editedAt` is when the person last changed the note the job writes in.
    /// `byHand` is a press of Run now: whoever presses it is not in the way.
    public static func step(
        _ rule: ResolvedRefresh, _ inputs: [RefreshInput], _ past: RefreshPast, editedAt: Date? = nil, byHand: Bool = false, now: Date
    ) -> Step {
        guard !inputs.isEmpty else { return .skip }
        if rule.onlyIfChanged, past.fingerprint == RefreshFingerprint.of(inputs) { return .skip }
        if !byHand, let editedAt, editedAt <= now {
            let free = editedAt.addingTimeInterval(Double(max(0, rule.skipIfEditedWithinMinutes)) * 60)
            if free > now { return .wait(until: free, .edited) }
        }
        return .run
    }

    // MARK: - Afterwards

    /// What to remember of a run. The fingerprint is a new one only when the
    /// work is done, so that nothing is taken for read that came to nothing.
    public static func after(
        _ outcome: RefreshOutcome, _ past: RefreshPast, fingerprint: String? = nil, retryAt: Date? = nil, reason: RefreshReason? = nil, now: Date
    ) -> RefreshPast {
        var past = past
        (past.retryAt, past.reason) = (nil, reason)
        switch outcome {
        case .done, .unchanged:
            (past.anchor, past.checkedAt, past.failures) = (now, now, 0)
            if outcome == .done, let fingerprint { past.fingerprint = fingerprint }
        case .waits:
            past.retryAt = retryAt ?? now.addingTimeInterval(backOff[0])
        case .needsPerson:
            (past.anchor, past.failures) = (now, 0)
        case .failed:
            if past.failures < backOff.count {
                past.retryAt = now.addingTimeInterval(backOff[past.failures])
                past.failures += 1
            } else {
                (past.anchor, past.failures) = (now, 0)
            }
        }
        return past
    }

    public static func isOld(_ rule: ResolvedRefresh, _ past: RefreshPast, now: Date) -> Bool {
        guard rule.oldAfterHours > 0, let checkedAt = past.checkedAt else { return false }
        return now.timeIntervalSince(checkedAt) > Double(rule.oldAfterHours) * 3_600
    }

    /// What a run costs, by its last five that asked a model. Nil before the
    /// first one. `runs` in any order.
    public static func usualCost(_ runs: [RefreshRun]) -> Int? {
        let last = runs.filter { $0.outcome == .done && $0.tokens > 0 }.sorted { $0.at > $1.at }.prefix(5)
        return last.isEmpty ? nil : last.reduce(0) { $0 + $1.tokens } / last.count
    }
}
