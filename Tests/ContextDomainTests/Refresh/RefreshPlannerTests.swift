import ContextDomain
import Foundation
import Testing

@Suite("Refresh: when a job runs, and whether it has to")
struct RefreshPlannerTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return calendar
    }

    /// Friday 25 December 2026 is day 25.
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    func rule(_ when: RefreshWhen, paused: Bool = false) -> ResolvedRefresh {
        var rule = RefreshSettings().resolved("a job")
        (rule.when, rule.paused) = (when, paused)
        return rule
    }

    // MARK: Fingerprint

    @Test("The same things in any order give the same fingerprint, and any change another")
    func fingerprint() {
        let a = RefreshInput(id: "a.md", hash: "1"), b = RefreshInput(id: "b.md", hash: "2")
        #expect(RefreshFingerprint.of([a, b]) == RefreshFingerprint.of([b, a]))
        #expect(RefreshFingerprint.of([a, b]) != RefreshFingerprint.of([a]))
        #expect(RefreshFingerprint.of([a]) != RefreshFingerprint.of([RefreshInput(id: "a.md", hash: "2")]))
        #expect(RefreshFingerprint.of([a]) != RefreshFingerprint.of([RefreshInput(id: "c.md", hash: "1")]))
        #expect(RefreshFingerprint.of([RefreshInput(id: "ab", hash: "c")]) != RefreshFingerprint.of([RefreshInput(id: "a", hash: "bc")]))
    }

    // MARK: When

    @Test("A paused job has no next time")
    func paused() {
        var past = RefreshPast(anchor: at(21, 9))
        past.retryAt = at(21, 10)
        #expect(RefreshPlanner.next(rule(.every(minutes: 5), paused: true), past, now: at(22, 9), calendar: calendar) == nil)
    }

    @Test("Weekdays skip Saturday and Sunday, and every night does not")
    func daily() {
        let past = RefreshPast(anchor: at(25, 8))
        #expect(RefreshPlanner.next(rule(.daily(hour: 7, weekdaysOnly: true)), past, now: at(25, 9), calendar: calendar) == at(28, 7))
        #expect(RefreshPlanner.next(rule(.daily(hour: 7, weekdaysOnly: false)), past, now: at(25, 9), calendar: calendar) == at(26, 7))
    }

    @Test("Weekly is the next such day at that hour")
    func weekly() {
        let when = rule(.weekly(weekday: 1, hour: 21))
        #expect(RefreshPlanner.next(when, RefreshPast(anchor: at(25, 8)), now: at(25, 9), calendar: calendar) == at(27, 21))
        #expect(RefreshPlanner.next(when, RefreshPast(anchor: at(20, 21)), now: at(25, 9), calendar: calendar) == at(27, 21))
    }

    @Test("Several times missed count as one")
    func wakeUps() {
        let when = rule(.daily(hour: 7, weekdaysOnly: false)), now = at(25, 9)
        // Asleep for four mornings.
        var past = RefreshPast(anchor: at(21, 8))
        #expect(RefreshPlanner.next(when, past, now: now, calendar: calendar) == at(22, 7))
        past = RefreshPlanner.after(.done, past, fingerprint: "f", now: now)
        #expect(RefreshPlanner.next(when, past, now: now, calendar: calendar) == at(26, 7))
    }

    @Test("A clock that was put back does not hold a job up")
    func clockBack() {
        var past = RefreshPast(anchor: at(31, 8))
        past.retryAt = at(31, 9)
        #expect(RefreshPlanner.next(rule(.every(minutes: 30)), past, now: at(21, 8), calendar: calendar) == at(21, 8, 30))
    }

    @Test("Nothing remembered lies ahead once the clock was put back")
    func caughtUp() {
        var past = RefreshPast(anchor: at(31, 8))
        (past.changedAt, past.checkedAt) = (at(30, 8), at(31, 8))
        let now = RefreshPlanner.caughtUp(past, now: at(21, 8))
        #expect(now.anchor == at(21, 8) && now.changedAt == at(21, 8) && now.checkedAt == at(21, 8))
        #expect(RefreshPlanner.caughtUp(past, now: at(31, 9)) == past)
    }

    @Test("On the nights the clocks change a job runs once, at any hour")
    func clocksChange() throws {
        for (month, day) in [(3, 6), (10, 30)] {
            let start = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
            for hour in 0..<4 {
                var past = RefreshPast(anchor: start), days: [Int] = []
                for _ in 0..<4 {
                    let next = try #require(RefreshPlanner.next(rule(.daily(hour: hour, weekdaysOnly: false)), past, now: past.anchor, calendar: calendar))
                    days.append(calendar.component(.day, from: next))
                    past = RefreshPlanner.after(.done, past, now: next.addingTimeInterval(1))
                }
                #expect(days == (month == 3 ? [7, 8, 9, 10] : [31, 1, 2, 3]), "at \(hour)")
            }
        }
        // 1 November 2026, the Sunday it is.
        let saturday = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 12))), weekly = rule(.weekly(weekday: 1, hour: 1))
        let first = try #require(RefreshPlanner.next(weekly, RefreshPast(anchor: saturday), now: saturday, calendar: calendar))
        let second = try #require(RefreshPlanner.next(weekly, RefreshPast(anchor: first), now: first, calendar: calendar))
        #expect(calendar.component(.day, from: first) == 1 && calendar.component(.day, from: second) == 8)
    }

    @Test("A change is looked at once it is quiet, and without one there is nothing to do")
    func change() {
        var past = RefreshPast(anchor: at(21, 8))
        #expect(RefreshPlanner.next(rule(.whenChanged), past, now: at(21, 9), calendar: calendar) == nil)
        past.changedAt = at(21, 9)
        #expect(RefreshPlanner.next(rule(.whenChanged), past, now: at(21, 9), calendar: calendar) == at(21, 9).addingTimeInterval(RefreshPlanner.settle))
        #expect(RefreshPlanner.next(rule(.afterQuiet(minutes: 10)), past, now: at(21, 9), calendar: calendar) == at(21, 9, 10))
    }

    // MARK: Whether

    @Test("Nothing changed: nothing to do, unless the person wants it anyway")
    func unchanged() {
        let inputs = [RefreshInput(id: "a.md", hash: "1")]
        var rule = rule(.daily(hour: 7, weekdaysOnly: true)), past = RefreshPast(anchor: at(21, 8))
        #expect(RefreshPlanner.step(rule, inputs, past, now: at(21, 9)) == .run)
        past.fingerprint = RefreshFingerprint.of(inputs)
        #expect(RefreshPlanner.step(rule, inputs, past, now: at(21, 9)) == .skip)
        #expect(RefreshPlanner.step(rule, inputs, past, byHand: true, now: at(21, 9)) == .skip)
        #expect(RefreshPlanner.step(rule, [RefreshInput(id: "a.md", hash: "2")], past, now: at(21, 9)) == .run)
        rule.onlyIfChanged = false
        #expect(RefreshPlanner.step(rule, inputs, past, now: at(21, 9)) == .run)
        #expect(RefreshPlanner.step(rule, [], past, now: at(21, 9)) == .skip)
    }

    @Test("A note the person just edited is left alone for as long as they said")
    func edited() {
        let inputs = [RefreshInput(id: "a.md", hash: "1")], past = RefreshPast(anchor: at(21, 6))
        var rule = rule(.daily(hour: 7, weekdaysOnly: true))
        #expect(RefreshPlanner.step(rule, inputs, past, editedAt: at(21, 6, 30), now: at(21, 7)) == .wait(until: at(21, 7, 30), .edited))
        #expect(RefreshPlanner.step(rule, inputs, past, editedAt: at(21, 6, 0), now: at(21, 7)) == .run)
        #expect(RefreshPlanner.step(rule, inputs, past, editedAt: at(21, 6, 30), byHand: true, now: at(21, 7)) == .run)
        // A date in the future says nothing.
        #expect(RefreshPlanner.step(rule, inputs, past, editedAt: at(22, 6), now: at(21, 7)) == .run)
        rule.skipIfEditedWithinMinutes = 0
        #expect(RefreshPlanner.step(rule, inputs, past, editedAt: at(21, 6, 59), now: at(21, 7)) == .run)
    }

    // MARK: Afterwards

    @Test("After a failure: 5 minutes, then 30, then its next time")
    func backOff() {
        let when = rule(.daily(hour: 7, weekdaysOnly: false))
        var past = RefreshPast(anchor: at(21, 6))
        past.fingerprint = "old"
        past = RefreshPlanner.after(.failed, past, fingerprint: "new", reason: .failed, now: at(21, 7))
        #expect(RefreshPlanner.next(when, past, now: at(21, 7), calendar: calendar) == at(21, 7, 5))
        past = RefreshPlanner.after(.failed, past, reason: .failed, now: at(21, 7, 5))
        #expect(RefreshPlanner.next(when, past, now: at(21, 7, 5), calendar: calendar) == at(21, 7, 35))
        past = RefreshPlanner.after(.failed, past, reason: .failed, now: at(21, 7, 35))
        #expect(RefreshPlanner.next(when, past, now: at(21, 7, 35), calendar: calendar) == at(22, 7))
        #expect(past.fingerprint == "old")
        #expect(past.checkedAt == nil)
        past = RefreshPlanner.after(.done, past, fingerprint: "new", now: at(22, 7))
        #expect(past.failures == 0 && past.fingerprint == "new" && past.reason == nil)
    }

    @Test("Marked old only after its time, and never at 0")
    func old() {
        var rule = RefreshSettings().resolved("a job"), past = RefreshPast(anchor: at(21, 7))
        #expect(!RefreshPlanner.isOld(rule, past, now: at(30, 7)))
        past.checkedAt = at(21, 7)
        #expect(!RefreshPlanner.isOld(rule, past, now: at(23, 7)))
        #expect(RefreshPlanner.isOld(rule, past, now: at(23, 8)))
        rule.oldAfterHours = 0
        #expect(!RefreshPlanner.isOld(rule, past, now: at(30, 7)))
    }

    @Test("What a run costs is the average of the last five that asked a model")
    func cost() {
        #expect(RefreshPlanner.usualCost([]) == nil)
        var runs = [RefreshRun(at: at(1, 7), outcome: .done, tokens: 900_000)]
        for day in 2...6 { runs.append(RefreshRun(at: at(day, 7), outcome: .done, tokens: 1_000 * day)) }
        runs.append(RefreshRun(at: at(7, 7), outcome: .unchanged))
        runs.append(RefreshRun(at: at(8, 7), outcome: .failed, tokens: 50_000))
        #expect(RefreshPlanner.usualCost(runs) == 4_000)
    }
}
