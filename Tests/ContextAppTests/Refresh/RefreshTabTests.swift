import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import Foundation
import Testing

/// The jobs of board 35 with made-up runs. Nothing here is the app's own list:
/// three of these jobs do not exist.
@MainActor
enum RefreshBoard {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    /// Thursday 24 December 2026.
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }
    static let now = at(24, 15, 40)

    static func state(_ id: String, _ title: String, _ about: String = "", detail: String? = nil, model: Bool = true, note: Bool = false, next: Date? = nil, runs: [RefreshRun] = []) -> RefreshJobState {
        var past = RefreshPast(anchor: now)
        past.checkedAt = now
        return RefreshJobState(
            id: id, title: title, about: about, detail: detail, usesModel: model, changesNote: note,
            times: [.daily(hour: 7, weekdaysOnly: true), .daily(hour: 7, weekdaysOnly: false), .weekly(weekday: 1, hour: 21)], past: past, next: next, runs: runs,
            note: note ? RefreshNote(path: "Where Larkspur stands.md") : nil)
    }

    static func run(_ day: Int, _ changes: Int, _ tokens: Int) -> RefreshRun {
        RefreshRun(at: at(day, 7), outcome: tokens == 0 ? .unchanged : .done, changes: changes, tokens: tokens)
    }

    static let jobs = [
        state("living", "Where Larkspur stands", "Reads the Larkspur pack and mail with Priya", note: true, next: at(25, 7),
              runs: [run(24, 2, 22_000), run(23, 0, 0), run(22, 1, 19_000), run(21, 4, 25_000), run(18, 0, 0)]),
        state("embed", "Find by meaning", detail: "changed notes only", next: at(24, 23), runs: [run(23, 1, 11_000)]),
        state("summarize", "Tags and one-line summaries", next: at(24, 15, 50), runs: [run(23, 1, 4_000)]),
        state("voice", "How I write", detail: "from what you wrote that week", next: at(27, 21), runs: [run(20, 1, 15_000)]),
        state("weather", "Weather, Seattle", model: false, next: at(24, 15, 53)),
        state("team", "Team notes in Anytype", model: false, next: at(24, 15, 49)),
        state("skills", "Skills in other apps", model: false),
    ]

    static var settings: ContextSettings {
        var settings = ContextSettings()
        func choose(_ job: String, _ change: (inout RefreshChoice) -> Void) {
            var choice = RefreshChoice()
            change(&choice)
            settings.refresh.jobs[job] = choice
        }
        choose("voice") { $0.paused = false }
        choose("weather") { $0.when = .every(minutes: 30) }
        choose("team") { $0.when = .every(minutes: 10) }
        return settings
    }

    /// The jobs the app really has, as they come and after a while.
    static func real(held: Int = 0, hasNote: Bool = true) -> [RefreshJobState] {
        let voice = VoiceJob(desk: .init(places: { nil }, writing: { WritingSettings() }, client: { fatalError("never asked") }, ledger: WriterLedger(file: nil), save: {}, hold: { _ in }))
        let linked = LinkedNotesJob(projects: { [] }, connectors: { [:] }, write: { _, _ in false }), skills = SkillCopyJob(shelf: { nil })
        func state(_ job: any RefreshJob, next: Date?, note: RefreshNote? = nil, runs: [RefreshRun]) -> RefreshJobState {
            var past = RefreshPast(anchor: now)
            past.checkedAt = runs.first?.at
            return RefreshJobState(
                id: job.id, title: job.title, about: job.about, detail: job.detail, usesModel: job.usesModel, changesNote: job.changesNote, times: job.times, past: past,
                next: next, runs: runs, note: note)
        }
        return [
            state(voice, next: at(27, 21), note: RefreshNote(path: hasNote ? "How I write.md" : nil, held: held), runs: hasNote ? [run(20, 2, 14_600), run(13, 0, 0)] : []),
            state(linked, next: at(24, 16, 12), runs: [run(24, 0, 0), RefreshRun(at: at(24, 6), outcome: .done, changes: 1), run(23, 0, 0)]),
            state(skills, next: nil, runs: [RefreshRun(at: at(23, 11, 8), outcome: .done, changes: 1)]),
        ]
    }
}

@MainActor
@Suite("Refresh: the tab", .serialized) struct RefreshTabTests {
    private let words = RefreshWords(now: RefreshBoard.now, calendar: RefreshBoard.calendar, locale: Locale(identifier: "en_US"))

    private func model(_ settings: ContextSettings = RefreshBoard.settings) -> SettingsPanelModel {
        SettingsPanelModel(store: BoxSettingsStore(value: settings) { _ in }, relayers: SettingsPanelModel.Relayers(
            dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in }, lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in }, vimChanged: { _ in },
            usageChanged: {}, hiddenListChanged: {}, keysChanged: {}))
    }

    @Test("The rows say when, what comes next and what it costs, as on the board")
    func rows() {
        let model = model(), lines = RefreshBoard.jobs.map { job in
            let rule = model.refreshRule(job.id)
            return [words.plan(job, rule), words.next(job, rule), words.cost(job, rule)]
        }
        #expect(lines == [
            ["weekdays at 7 AM, if something changed", "tomorrow, 7 AM", "about 22k"],
            ["every night, changed notes only", "tonight, 11 PM", "about 11k"],
            ["10 minutes after you stop writing", "3:50 PM", "about 4k"],
            ["Sundays, from what you wrote that week", "Sunday, 9 PM", "about 15k"],
            ["every 30 minutes", "3:53 PM", "no tokens"],
            ["every 10 minutes", "3:49 PM", "no tokens"],
            ["when one changes", "", "no tokens"],
        ])
    }

    @Test("The last five are told apart, and 0 tokens are 0")
    func lastFive() {
        let lines = words.last(RefreshBoard.jobs[0])
        #expect(lines.map(\.day) == ["Today", "Yesterday", "Tuesday", "Monday", "Friday"])
        #expect(lines.map(\.result) == ["2 changes", "nothing changed", "1 change", "4 changes", "nothing changed"])
        #expect(lines.map(\.tokens) == ["22k", "0", "19k", "25k", "0"] && lines.map(\.isFree) == [false, true, false, false, true])
        var job = RefreshBoard.jobs[0]
        job.runs = [RefreshRun(at: RefreshBoard.at(24, 15), outcome: .waits, reason: .dailyLimit), RefreshRun(at: RefreshBoard.at(24, 14, 5), outcome: .failed, tokens: 900, reason: .unreachable)]
        #expect(words.last(job).map(\.day) == ["3 PM", "2:05 PM"])
        #expect(words.last(job).map(\.result) == ["at the limit, waited", "no answer"])
    }

    @Test("Before its first run it says the most it may use; old, waiting and paused ones say so")
    func standing() {
        var job = RefreshBoard.jobs[3], rule = model().refreshRule("voice")
        job.runs = []
        #expect(words.cost(job, rule) == "up to 30k")
        #expect(words.old(job, rule) == nil && words.standing(job, rule) == nil)
        job.past.checkedAt = RefreshBoard.at(1, 21)
        #expect(words.old(job, rule) == "old, it last looked on Dec 1")
        rule.paused = true
        #expect(words.next(job, rule) == "off" && words.old(job, rule) == nil)
        job.note = RefreshNote(path: "How I write.md", held: 2)
        #expect(words.next(job, rule) == "2 changes to look at")
        for reason in RefreshReason.allCases where ![.noNote, .stillWaiting].contains(reason) {
            var job = RefreshBoard.jobs[3]
            job.past.reason = reason
            rule.paused = false
            #expect(words.standing(job, rule)?.hasSuffix(".") == true, "\(reason)")
            // Off, it waits for nothing.
            rule.paused = true
            let waits = [RefreshReason.dailyLimit, .edited, .power, .countsUnknown, .notReady].contains(reason)
            #expect((words.standing(job, rule) == nil) == waits, "\(reason)")
        }
        // The key may be there by now: it is only looked at in a run.
        job.note = nil
        job.past.reason = .noKey
        #expect(words.standing(job, rule)?.hasPrefix("Last time") == true)
    }

    @Test("Every choice is saved, read back and undone")
    func choices() {
        let model = model(ContextSettings())
        #expect(model.refreshRule("voice").paused && model.isRefreshNew("voice"))
        model.setRefresh("voice", "paused", false)
        #expect(!model.refreshRule("voice").paused && !model.isRefreshNew("voice"))
        model.setRefresh("voice", .weekly(weekday: 6, hour: 17))
        #expect(model.refreshRule("voice").when == .weekly(weekday: 6, hour: 17))
        model.undoManager.undo()
        #expect(model.refreshRule("voice").when == .weekly(weekday: 1, hour: 21))
        model.setRefresh("voice", "onlyIfChanged", false)
        model.setRefresh("voice", "onlyOnPower", true)
        model.setRefresh("voice", "skipIfEditedWithinMinutes", 0)
        model.setRefresh("voice", "oldAfterHours", 168)
        model.setRefresh("voice", "maxTokens", 10_000)
        let rule = model.refreshRule("voice")
        #expect(!rule.onlyIfChanged && rule.onlyOnPower && rule.skipIfEditedWithinMinutes == 0 && rule.oldAfterHours == 168 && rule.maxTokens == 10_000)
        #expect(model.refreshRule("skills") == ContextSettings().refresh.resolved("skills"), "the others are left alone")
        #expect(SettingsShown.ids.contains("refresh.jobs") && model.reveal("refresh.jobs") && model.selectedTab == .refresh)
    }

    @Test("A choice of when keeps its hour, and any that is saved can be read")
    func when() {
        #expect(RefreshWhen.weekly(weekday: 1, hour: 21).at(7) == .weekly(weekday: 1, hour: 7))
        #expect(RefreshWhen.every(minutes: 5).at(7) == .every(minutes: 5))
        for when in [RefreshWhen.every(minutes: 15), .daily(hour: 7, weekdaysOnly: true), .weekly(weekday: 1, hour: 21), .afterQuiet(minutes: 10), .whenChanged] {
            #expect(RefreshWords.code(when).flatMap(RefreshWords.when) == when)
        }
        #expect(RefreshWords.when("no") == nil)
        #expect(words.kind(.every(minutes: 60)) == "Every hour" && words.kind(.every(minutes: 120)) == "Every 2 hours" && words.hour(7) == "7:00 AM")
        #expect([24, 48, 168, 336, 0].map(RefreshWords.oldAfter) == ["a day", "2 days", "a week", "2 weeks", "never"])
    }

    @Test("Without jobs there is no row, and the chosen one is always one that is there")
    func loading() async {
        let model = model()
        await model.loadRefreshJobs()
        #expect(model.refreshJobs.isEmpty && model.selectedRefresh == nil)
        model.refresh.states = { RefreshBoard.real() }
        await model.loadRefreshJobs()
        #expect(model.selectedRefresh == "voice")
        model.selectedRefresh = "skills"
        await model.loadRefreshJobs()
        #expect(model.selectedRefresh == "skills")
    }
}
