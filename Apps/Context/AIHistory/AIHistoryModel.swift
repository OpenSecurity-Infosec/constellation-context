import AppKit
import ContextStore
import ContextVault
import Observation

/// The state of "What the AIs changed". `AIHistoryReader` reads off the main
/// thread; commands run here, on the thread that stages typing, and all go
/// through `Workspace.apply(.turn(…))` with exactly what was on screen.
@MainActor
@Observable
final class AIHistoryModel {
    private(set) var sections: [AIHistorySection] = []
    private(set) var selectedID: String?
    private(set) var detail: AIHistoryDetail?
    private(set) var panels: [AIHistoryPanel] = []
    /// The change the arrow keys are on.
    var selectedChange: Int?
    /// What the last press did, as one quiet line. No alerts.
    private(set) var status: String?
    /// True once a first read has finished; the empty sentence waits for it.
    private(set) var hasLoaded = false
    /// From a press until the reread: every button is off.
    private(set) var isBusy = false
    /// While it is not known whether a note has become private meanwhile, its
    /// name and words are out of sight.
    private(set) var isChecking = false

    /// Where the time slider was put; nil until it is moved, then "just before
    /// the chosen entry".
    private(set) var pickedTime: Date?
    /// The slider's right end, as of the last read.
    private(set) var now = Date()
    /// What the last "Go back" took out, so one press can put it back. Gone
    /// with the next command, a switch of vault or the window closing.
    private(set) var lastGoBack: AIHistoryPutBack?

    @ObservationIgnored let workspaceProvider: @MainActor () -> Workspace
    @ObservationIgnored let openNote: (String) -> Bool
    @ObservationIgnored let beforeChange: () -> Void
    @ObservationIgnored let afterChange: () -> Void
    @ObservationIgnored let reader: AIHistoryReader
    @ObservationIgnored let clock: () -> Date
    /// Where VoiceOver announcements come from.
    @ObservationIgnored weak var window: NSWindow?

    @ObservationIgnored private var conflicts: [TurnConflict] = []
    /// The vault the screen shows. A press after a switch acts on nothing.
    @ObservationIgnored private var root: URL?
    /// Counts reads; only the latest one lands.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var needsList = true
    @ObservationIgnored private var picksFirst = true

    init(
        workspace: @escaping @MainActor () -> Workspace,
        openNote: @escaping (String) -> Bool = { _ in false },
        beforeChange: @escaping () -> Void = {},
        afterChange: @escaping () -> Void = {},
        reader: AIHistoryReader = AIHistoryReader(),
        clock: @escaping () -> Date = { Date() }
    ) {
        self.clock = clock
        workspaceProvider = workspace
        self.openNote = openNote
        self.beforeChange = beforeChange
        self.afterChange = afterChange
        self.reader = reader
    }

    var rows: [AIHistoryRow] { sections.flatMap(\.rows) }
    var isEmpty: Bool { hasLoaded && sections.isEmpty }

    // MARK: - Reading

    /// Reads the list and the chosen entry again. `hiding` keeps names and
    /// words out of sight until it is done, for when the window was away.
    func refresh(hiding: Bool = false) async {
        needsList = true
        if hiding { isChecking = true }
        await read()
    }

    func select(_ id: String?) {
        picksFirst = false
        guard id != selectedID else { return }
        selectedID = id
        selectedChange = nil
        detail = nil
        status = nil
        pickedTime = nil
        lastGoBack = nil
        Task { await read() }
    }

    private func read() async {
        let workspace = workspaceProvider()
        // Before this read takes its number: forgetting ends every read so far.
        if let root, root != workspace.vault.root { forget() }
        root = workspace.vault.root
        generation += 1
        now = clock()
        let mine = generation, list = needsList
        let reader = reader, chosen = selectedID, first = picksFirst, open = conflicts
        let result = await Task.detached(priority: .userInitiated) {
            reader.read(workspace, list: list, chosen: chosen, picksFirst: first, conflicts: open)
        }.value
        guard mine == generation else { return }
        // Switched meanwhile: this is the old vault's. Reads once more per switch.
        guard workspaceProvider().vault.root == workspace.vault.root else { return await read() }
        if let sections = result.sections {
            self.sections = sections
            needsList = false
            hasLoaded = true
            if !sections.isEmpty { picksFirst = false }
        }
        detail = result.detail
        selectedID = result.detail?.id
        panels = result.panels
        conflicts = result.panels.map(\.conflict)
        if let change = selectedChange, detail?.changes.contains(where: { $0.id == change }) != true { selectedChange = nil }
        isBusy = false
        isChecking = false
    }

    /// Lets go of every word, on closing and when the vault is another one.
    func forget() {
        generation += 1
        root = nil
        sections = []
        detail = nil
        panels = []
        conflicts = []
        selectedID = nil
        selectedChange = nil
        status = nil
        pickedTime = nil
        lastGoBack = nil
        hasLoaded = false
        needsList = true
        picksFirst = false
        isBusy = false
        isChecking = false
    }

    /// The window was closed; the next opening starts afresh.
    func close() {
        forget()
        picksFirst = true
    }

    // MARK: - Going back

    /// The time "Go back to" means: where the slider was put, or the minute
    /// before the chosen entry began.
    var goBackTime: Date? {
        if let pickedTime { return pickedTime }
        guard let started = rows.first(where: { $0.id == selectedID })?.started else { return nil }
        return Self.minute(before: started)
    }

    /// The slider runs from the oldest entry to now.
    var sliderRange: ClosedRange<Date>? {
        let starts = rows.compactMap(\.started)
        guard let first = starts.min() else { return nil }
        // An entry on the very hour must still be reachable.
        let from = Self.hour(of: first.addingTimeInterval(-1))
        return from...max(now, from.addingTimeInterval(3600))
    }

    var goBackPlan: AIHistoryGoBack? { goBackTime.map { AIHistoryGoBack(rows: rows, after: $0) } }

    func pickTime(_ date: Date) {
        guard let range = sliderRange else { return }
        pickedTime = min(max(date, range.lowerBound), range.upperBound)
    }

    /// The minute before `date` begins: 1:10:45 gives 1:09:00, so the entry
    /// at 1:10 is always after it.
    static func minute(before date: Date) -> Date {
        let whole = Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
        return whole.addingTimeInterval(-60)
    }

    static func hour(of date: Date) -> Date { Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date }

    /// Takes back, newest entry first, what the AIs saved after the chosen
    /// time. Each entry goes through the same `.undo` as its own button, so
    /// the person's later words in a note stay, and a note they changed in
    /// the same place becomes a question instead of a change.
    func goBack() {
        guard !isBusy, !isChecking, let plan = goBackPlan, !plan.isEmpty else { return }
        let workspace = workspaceProvider()
        guard workspace.vault.root == root else {
            forget()
            say("The vault was switched, so nothing was changed.")
            Task { await refresh() }
            return
        }
        generation += 1
        isBusy = true
        beforeChange()
        // Notes, counted once however many entries changed them.
        var undoneNotes = Set<String>(), goneNotes = Set<String>(), asks: [TurnConflict] = [], stopped: String?
        var taken: [AIHistoryPutBack.Entry] = []
        for row in plan.rows {
            do {
                guard case .turn(let report) = try workspace.apply(
                    .turn(.undo(turn: row.id), seen: row.seen), patience: .milliseconds(200)
                ) else { continue }
                let touched = Set(report.notes.map(\.path))
                conflicts.removeAll { $0.turn == report.turn && touched.contains($0.path) }
                conflicts += report.conflicts
                asks += report.conflicts
                let saved = report.notes.compactMap { note -> String? in if case .saved = note.outcome { note.path } else { nil } }
                undoneNotes.formUnion(saved)
                goneNotes.formUnion(report.notes.filter { $0.outcome == .missing }.map(\.path))
                if !saved.isEmpty { taken.append(.init(turn: row.id, paths: Set(saved))) }
            } catch {
                stopped = Self.refusalLine(error)
                break
            }
        }
        let undone = undoneNotes.count, gone = goneNotes.count
        var line = undone == 0 ? "Nothing was changed." : "Went back to \(AIHistoryGoBack.clock(plan.time)): undone in \(undone == 1 ? "1 note" : "\(undone) notes")."
        if gone > 0 { line += " \(gone == 1 ? "1 note is" : "\(gone) notes are") gone, so nothing was changed there." }
        lastGoBack = taken.isEmpty ? nil : AIHistoryPutBack(time: plan.time, entries: taken.reversed())
        if undone > 0 { line += " Press Put it back to bring it all back." }
        if !asks.isEmpty {
            line += " \(asks.count == 1 ? "1 note needs" : "\(asks.count) notes need") your choice; nothing was changed there."
            if let first = asks.first { picksFirst = false; selectedID = first.turn }
        }
        if let stopped { line += " It stopped early. " + stopped }
        pickedTime = nil
        say(line)
        afterChange()
        Task { await refresh() }
    }

    /// Brings back what the last "Go back" took out, oldest entry first, in
    /// one press. A note you have changed since stays as it is.
    func putBack() {
        guard !isBusy, !isChecking, let back = lastGoBack else { return }
        let workspace = workspaceProvider()
        guard workspace.vault.root == root else {
            forget()
            say("The vault was switched, so nothing was changed.")
            Task { await refresh() }
            return
        }
        generation += 1
        isBusy = true
        beforeChange()
        var restoredNotes = Set<String>(), changedNotes = Set<String>(), stopped: String?
        for entry in back.entries {
            do {
                guard case .turn(let report) = try workspace.apply(
                    .turn(.redo(turn: entry.turn, paths: entry.paths), seen: nil), patience: .milliseconds(200)
                ) else { continue }
                for note in report.notes {
                    switch note.outcome {
                    case .saved: restoredNotes.insert(note.path)
                    case .missing, .readOnly, .notSaved, .conflict, .unchanged: changedNotes.insert(note.path)
                    }
                }
            } catch {
                stopped = Self.refusalLine(error)
                break
            }
        }
        lastGoBack = nil
        pickedTime = nil
        let restored = restoredNotes.count, changed = changedNotes.count
        var line = restored == 0 ? "Nothing was put back." : "Put back in \(restored == 1 ? "1 note" : "\(restored) notes")."
        if changed > 0 { line += " \(changed == 1 ? "1 note was" : "\(changed) notes were") changed since, so it stays as it is." }
        if let stopped { line += " It stopped early. " + stopped }
        say(line)
        afterChange()
        Task { await refresh() }
    }

    // MARK: - Commands

    func keepAll() {
        guard let detail, !detail.waiting.isEmpty else { return }
        run(.keep(turn: detail.id, changes: detail.waiting))
    }

    func dropAll() {
        guard let detail, !detail.waiting.isEmpty else { return }
        run(.drop(turn: detail.id, changes: detail.waiting))
    }

    func undoAll() {
        guard let detail, !detail.keptPaths.isEmpty else { return }
        run(.undo(turn: detail.id, paths: detail.keptPaths))
    }

    func keep(_ change: Int) {
        guard let detail else { return }
        run(.keep(turn: detail.id, changes: [change]))
    }

    func drop(_ change: Int) {
        guard let detail else { return }
        run(.drop(turn: detail.id, changes: [change]))
    }

    func undoNote(_ path: String) {
        guard let detail else { return }
        run(.undo(turn: detail.id, paths: [path]))
    }

    func settle(_ panel: AIHistoryPanel, _ choice: TurnChoice) {
        guard panels.contains(panel) else { return }
        run(.settle(panel.conflict, choice))
    }

    /// For a panel whose note is gone: there is nothing left to answer.
    func dismiss(_ panel: AIHistoryPanel) {
        panels.removeAll { $0.id == panel.id }
        conflicts.removeAll { $0.turn == panel.conflict.turn && $0.path == panel.conflict.path }
    }

    private func run(_ command: TurnCommand) {
        guard !isBusy, !isChecking, let detail else { return }
        let workspace = workspaceProvider()
        guard workspace.vault.root == root else {
            forget()
            say("The vault was switched, so nothing was changed.")
            Task { await refresh() }
            return
        }
        lastGoBack = nil
        // A read already on its way is older than this press.
        generation += 1
        isBusy = true
        beforeChange()
        do {
            if case .turn(let report) = try workspace.apply(.turn(command, seen: detail.seen), patience: .milliseconds(200)) {
                // What this command was about is answered or asked anew. Every
                // other conflict stays.
                let touched = Set(report.notes.map(\.path))
                conflicts.removeAll { $0.turn == report.turn && touched.contains($0.path) }
                conflicts += report.conflicts
                say(Self.resultLine(command, report))
            }
        } catch {
            say(Self.refusalLine(error))
        }
        afterChange()
        Task { await refresh() }
    }

    private func say(_ text: String) {
        status = text
        // Nil in tests that have no app.
        let app: NSApplication? = NSApp
        guard let element = window as NSObject? ?? app else { return }
        NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // MARK: - Keys

    func moveSelection(by step: Int) {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        let at = selectedID.flatMap(ids.firstIndex(of:))
        select(ids[at.map { min(max($0 + step, 0), ids.count - 1) } ?? 0])
    }

    func moveChange(by step: Int) {
        guard let ids = detail?.changes.map(\.id), let first = ids.first, let last = ids.last else { return }
        guard let at = selectedChange.flatMap(ids.firstIndex(of:)) else {
            selectedChange = step < 0 ? last : first
            return
        }
        selectedChange = ids[min(max(at + step, 0), ids.count - 1)]
    }

    func keepSelected() {
        guard let change = chosenChange() else { return }
        guard change.state == .waiting else { return say("That change isn't waiting, so nothing was kept.") }
        keep(change.id)
    }

    func dropSelected() {
        guard let change = chosenChange() else { return }
        guard change.state == .waiting else { return say("That change isn't waiting, so nothing was dropped.") }
        drop(change.id)
    }

    /// ⌘Z. Takes back only what was kept, as the button beside it does.
    func undoSelected() {
        guard let change = chosenChange() else { return }
        guard change.state == .kept else { return say("That change isn't in your note, so there is nothing to undo.") }
        undoNote(change.path)
    }

    private func chosenChange() -> AIHistoryChange? {
        guard !isBusy, !isChecking else { return nil }
        guard let change = detail?.changes.first(where: { $0.id == selectedChange }) else {
            say("Choose a change first.")
            return nil
        }
        return change
    }

    func open(_ change: AIHistoryChange) {
        if !openNote(change.path) { say("That note couldn't be opened.") }
    }

    // MARK: - What a press did

    static func resultLine(_ command: TurnCommand, _ report: TurnReport) -> String {
        var saved = 0, same = 0, asks = 0, gone = 0, locked = 0, failed = 0, dropped = 0
        for note in report.notes {
            dropped += note.dropped.count
            switch note.outcome {
            case .saved: saved += 1
            case .unchanged: same += 1
            case .conflict: asks += 1
            case .missing: gone += 1
            case .readOnly: locked += 1
            case .notSaved: failed += 1
            }
        }
        func notes(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 note \(one)" : "\(n) notes \(many)" }
        var parts: [String] = []
        let isUndo = switch command {
        case .undo, .redo, .unkeep: true
        case .settle(let conflict, _): conflict.action == .undo
        case .keep, .drop, .stop: false
        }
        if saved > 0 { parts.append("\(isUndo ? "Undone" : "Kept") in \(saved == 1 ? "1 note" : "\(saved) notes").") }
        if same > 0 {
            switch command {
            case .drop, .stop: break
            case .settle(_, .current): parts.append("Your version stays.")
            case .keep, .unkeep, .undo, .redo, .settle: parts.append(notes(same, "already read that way.", "already read that way."))
            }
        }
        if asks > 0 { parts.append(notes(asks, "needs your choice.", "need your choice.") + " Nothing was changed there.") }
        if gone > 0 { parts.append(notes(gone, "is gone, so nothing was changed there.", "are gone, so nothing was changed there.")) }
        if locked > 0 { parts.append(notes(locked, "is locked, so nothing was changed there.", "are locked, so nothing was changed there.")) }
        if failed > 0 { parts.append(notes(failed, "couldn't be saved. Try again in a moment.", "couldn't be saved. Try again in a moment.")) }
        if dropped > 0 { parts.append(dropped == 1 ? "1 waiting change was dropped." : "\(dropped) waiting changes were dropped.") }
        if case .stop = command { parts.append("Stopped. That AI can change nothing more in this piece of work.") }
        if case .drop = command { parts.append("Your notes didn't change.") }
        return parts.isEmpty ? "Nothing was changed." : parts.joined(separator: " ")
    }

    static func refusalLine(_ error: Error) -> String {
        switch error as? AgentEditError {
        case .somethingNew, .noSuchChange, .noSuchPath: "Something new came in. Have a look and press again."
        case .busy: "Context is busy with another change. Nothing was changed. Try again in a moment."
        case .noSuchTurn: "That entry is gone, so nothing was changed."
        case .turnUnreadable, .turnTaken: "That entry's record can't be read, so nothing was changed."
        default: "That couldn't be saved. Nothing was changed. Try again."
        }
    }
}


/// What the last "Go back" took out: per entry, the notes it saved, oldest
/// entry first (the order to put them back in).
struct AIHistoryPutBack: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let turn: String
        let paths: Set<String>
    }

    let time: Date
    let entries: [Entry]
}

/// What "Go back to" would do, worked out from the list alone.
struct AIHistoryGoBack: Equatable, Sendable {
    let time: Date
    /// The entries that saved something after `time`, newest first.
    let rows: [AIHistoryRow]

    init(rows all: [AIHistoryRow], after time: Date) {
        self.time = time
        rows = all.filter { !$0.isDamaged && !$0.keptNotes.isEmpty && ($0.started ?? .distantPast) > time }
            .sorted { ($0.started ?? .distantPast) > ($1.started ?? .distantPast) }
    }

    var isEmpty: Bool { rows.isEmpty }
    var changes: Int { rows.reduce(0) { $0 + $1.keptChanges } }
    var waiting: Int { rows.reduce(0) { $0 + $1.waitingInKept } }
    /// Counted once however many entries touched it.
    var notes: Int { rows.reduce(into: Set<Int>()) { $0.formUnion($1.keptNotes) }.count }

    /// The machine's own; a test or a picture may fix it.
    nonisolated(unsafe) static var locale: Locale = .current

    static func clock(_ date: Date) -> String {
        var time = date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute().locale(locale))
        // "1:09", as drawn, whatever the machine's habit of a leading zero.
        if time.count > 4, time.hasPrefix("0"), time.dropFirst().first?.isNumber == true { time.removeFirst() }
        return Calendar.current.isDateInToday(date) ? time : date.formatted(.dateTime.weekday(.abbreviated)) + " " + time
    }

    /// With the day's am or pm, for VoiceOver and the sentence.
    static func spoken(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? time : date.formatted(.dateTime.weekday(.abbreviated)) + " " + time
    }

    /// Plain words: what is taken back, what stays.
    var sentence: String {
        let at = Self.spoken(time)
        guard !isEmpty else { return "No AI saved anything after \(at), so there is nothing to take back." }
        func n(_ count: Int, _ one: String, _ many: String) -> String { count == 1 ? "1 \(one)" : "\(count) \(many)" }
        var out = "This takes back what the AIs saved after \(at): \(n(changes, "change", "changes")) in \(n(notes, "note", "notes")), newest first. "
        out += "Words you wrote yourself stay. Where you changed the same words, you choose. "
        if waiting > 0 { out += "\(n(waiting, "change that waits", "changes that wait")) in those notes will be dropped. " }
        out += "Everything up to \(at) stays. Afterwards, Put it back brings it back."
        return out
    }
}
