import ContextDomain
import ContextStore
import Foundation

/// What the Refresh tab says, worked out from the facts alone.
struct RefreshWords {
    var now: Date
    var calendar: Calendar = .current
    var locale: Locale = .current

    // MARK: - When, as it is saved

    static func code(_ when: RefreshWhen) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(when)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func when(_ code: String) -> RefreshWhen? { try? JSONDecoder().decode(RefreshWhen.self, from: Data(code.utf8)) }

    // MARK: - Times

    private func text(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        (formatter.calendar, formatter.timeZone, formatter.locale) = (calendar, calendar.timeZone, locale)
        formatter.setLocalizedDateFormatFromTemplate(format)
        // A narrow space that nobody could type into find.
        return formatter.string(from: date).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// "7 AM", and "3:53 PM" when it is not on the hour.
    func time(_ date: Date) -> String { text(date, calendar.component(.minute, from: date) == 0 ? "j" : "jmm") }

    /// "7:00 AM", for a choice.
    func hour(_ hour: Int) -> String { onHour(hour).map { text($0, "jmm") } ?? "\(hour):00" }

    private func onHour(_ hour: Int) -> Date? { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) }

    private func days(to date: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// "Today", "Yesterday", "Tuesday", "Dec 3"
    func day(_ date: Date) -> String {
        switch days(to: date) {
        case 0: "Today"
        case -1: "Yesterday"
        case -6..<0: text(date, "EEEE")
        default: text(date, "MMMd")
        }
    }

    func weekday(_ weekday: Int) -> String {
        let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return names.indices.contains(weekday - 1) ? names[weekday - 1] : ""
    }

    // MARK: - The plan

    /// Without its hour: what the first box says.
    func kind(_ when: RefreshWhen) -> String {
        switch when {
        case .every(let minutes): Self.every(minutes).prefix(1).uppercased() + Self.every(minutes).dropFirst()
        case .daily(_, let weekdaysOnly): weekdaysOnly ? "Weekdays" : "Every day"
        case .weekly(let day, _): weekday(day) + "s"
        case .afterQuiet(let minutes): "\(minutes) minutes after an edit"
        case .whenChanged: "When one changes"
        }
    }

    private static func every(_ minutes: Int) -> String {
        if minutes == 60 { return "every hour" }
        return minutes % 60 == 0 ? "every \(minutes / 60) hours" : "every \(minutes) minutes"
    }

    /// The second line of a row.
    func plan(_ job: RefreshJobState, _ rule: ResolvedRefresh) -> String {
        let when: String
        switch rule.when {
        case .every(let minutes): when = Self.every(minutes)
        case .daily(hour: 20..., weekdaysOnly: false): when = "every night"
        case .daily(let hour, let weekdaysOnly): when = (weekdaysOnly ? "weekdays" : "every day") + " at " + (onHour(hour).map(time) ?? "\(hour)")
        case .weekly: when = kind(rule.when)
        case .afterQuiet(let minutes): when = "\(minutes) minutes after you stop writing"
        case .whenChanged: when = "when one changes"
        }
        if let detail = job.detail { return when + ", " + detail }
        if case .daily = rule.when, rule.onlyIfChanged { return when + ", if something changed" }
        return when
    }

    /// What stands at the right of a row.
    func next(_ job: RefreshJobState, _ rule: ResolvedRefresh) -> String {
        if job.isRunning { return "running now" }
        if let held = job.note?.held, held > 0 { return held == 1 ? "1 change to look at" : "\(held) changes to look at" }
        if rule.paused { return "off" }
        guard let next = job.next else { return "" }
        if next.timeIntervalSince(now) < 60 { return "in a moment" }
        let clock = time(next)
        switch days(to: next) {
        case 0: return calendar.component(.hour, from: next) >= 18 ? "tonight, " + clock : clock
        case 1: return "tomorrow, " + clock
        case 2...6: return text(next, "EEEE") + ", " + clock
        default: return text(next, "MMMd") + ", " + clock
        }
    }

    static let noTokens = "no tokens"

    /// "about 22k", from its last runs. Before the first one, the most it may use.
    func cost(_ job: RefreshJobState, _ rule: ResolvedRefresh) -> String {
        guard job.usesModel else { return Self.noTokens }
        guard let usual = RefreshPlanner.usualCost(job.runs) else { return "up to " + UsageFormatting.compact(rule.maxTokens) }
        return "about " + Self.short(usual)
    }

    /// To the thousand once there are ten.
    static func short(_ tokens: Int) -> String { UsageFormatting.compact(tokens >= 10_000 ? (tokens + 500) / 1_000 * 1_000 : tokens) }

    // MARK: - How it stands

    /// "last looked on Tuesday", for one that is marked old.
    func old(_ job: RefreshJobState, _ rule: ResolvedRefresh) -> String? {
        guard !rule.paused, RefreshPlanner.isOld(rule, job.past, now: now), let last = job.past.checkedAt else { return nil }
        return "old, it last looked " + (days(to: last) < -6 ? "on " : "") + day(last).replacingOccurrences(of: "Today", with: "today").replacingOccurrences(of: "Yesterday", with: "yesterday")
    }

    /// A sentence for the person when it can't do its work, or waits. What they
    /// can put right is told of the last time: it is only looked at again when
    /// the job runs.
    func standing(_ job: RefreshJobState, _ rule: ResolvedRefresh) -> String? {
        if let held = job.note?.held, held > 0 {
            return held == 1 ? "1 change waits in the note for you to keep or undo." : "\(held) changes wait in the note for you to keep or undo."
        }
        if job.changesNote, let note = job.note, note.path == nil { return "There\u{2019}s no note on how you write yet." }
        // It waits for nothing while it is off.
        if rule.paused, let reason = job.past.reason, [.dailyLimit, .edited, .power, .countsUnknown, .notReady].contains(reason) { return nil }
        return switch job.past.reason {
        case nil, .noNote, .stillWaiting: nil
        case .dailyLimit: "Today\u{2019}s token limit is reached. It waits until tomorrow."
        case .edited: "You changed the note a moment ago, so it waits."
        case .power: "It waits until the Mac is plugged in."
        case .countsUnknown: "Context can\u{2019}t read yet what was used today, so it waits."
        case .notReady: "It waits until Context has looked through your notes."
        case .allPaused: "Last time all AI work was paused, under Usage."
        case .tooLarge: "Last time it would have taken more than one run may use, so nothing was sent."
        case .noKey: "Last time there was no key that worked. You can add one on the Models tab, under Change."
        case .hiddenNote: "Last time your note was kept from AIs, so nothing was sent."
        case .namesClient: "Last time your note named a client, so nothing was sent."
        case .holdsSecret: "Last time your note held a password or a key, so nothing was sent."
        case .unsure: "Last time Context couldn\u{2019}t tell for certain which pages may go, so nothing was sent."
        case .scripts: "A skill with scripts waits for your yes. Open the skill to give it."
        case .unreachable: job.usesModel ? "The model couldn\u{2019}t be reached. Nothing was changed." : "A linked vault didn\u{2019}t answer. Its projects stay as they were."
        case .badAnswer: "The answer was no good, so nothing was changed."
        case .failed: job.usesModel ? "It didn\u{2019}t work. Nothing was changed." : "Not all of it worked. The rest stays as it was."
        }
    }

    // MARK: - Last five

    struct Line: Equatable, Identifiable {
        var id: Int
        var day: String
        var result: String
        var tokens: String
        var isFree: Bool
    }

    func last(_ job: RefreshJobState) -> [Line] {
        let runs = job.runs.prefix(5), days = runs.map { day($0.at) }
        return zip(runs, days).enumerated().map { at, one in
            let (run, day) = one
            // Two on one day are told apart by the time.
            let isAlone = days.count { $0 == day } == 1
            let when = isAlone ? day : day == "Today" ? time(run.at) : (self.days(to: run.at) > -7 ? text(run.at, "EEE") : day) + " " + time(run.at)
            return Line(id: at, day: when, result: result(run), tokens: run.tokens == 0 ? "0" : Self.short(run.tokens), isFree: run.tokens == 0)
        }
    }

    func result(_ run: RefreshRun) -> String {
        switch run.outcome {
        case .done: run.changes == 0 ? "no changes" : run.changes == 1 ? "1 change" : "\(run.changes) changes"
        case .unchanged: "nothing changed"
        case .waits: run.reason == .dailyLimit ? "at the limit, waited" : "waited"
        case .needsPerson:
            switch run.reason {
            case .tooLarge: "too large, not sent"
            case .noKey: "no key"
            case .noNote: "no note yet"
            case .allPaused: "all AI work paused"
            case .stillWaiting: "last changes still wait"
            default: "not sent"
            }
        case .failed: run.reason == .unreachable ? "no answer" : run.reason == .badAnswer ? "no good answer" : "didn\u{2019}t work"
        }
    }

    // MARK: - Choices

    static let oldAfterChoices = [24, 48, 168, 336, 672, 0]
    static let maxTokensChoices = [10_000, 20_000, 30_000, 50_000]

    static func oldAfter(_ hours: Int) -> String {
        switch hours {
        case 0: "never"
        case 24: "a day"
        case 168: "a week"
        case let h where h % 168 == 0: "\(h / 168) weeks"
        case let h where h % 24 == 0: "\(h / 24) days"
        case 1: "an hour"
        default: "\(hours) hours"
        }
    }

    static func tokens(_ most: Int) -> String { UsageFormatting.compact(most) + " tokens" }
}

extension RefreshWhen {
    var hour: Int? {
        switch self {
        case .daily(let hour, _), .weekly(_, let hour): hour
        case .every, .afterQuiet, .whenChanged: nil
        }
    }

    func at(_ hour: Int) -> RefreshWhen {
        switch self {
        case .daily(_, let weekdaysOnly): .daily(hour: hour, weekdaysOnly: weekdaysOnly)
        case .weekly(let weekday, _): .weekly(weekday: weekday, hour: hour)
        case .every, .afterQuiet, .whenChanged: self
        }
    }
}
