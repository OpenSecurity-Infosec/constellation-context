import ContextStore
import Foundation
import Observation

/// The state for "What the AIs changed": every turn on record, newest
/// first, and the person's answers about one turn. Reads happen off the
/// main thread; commands run here, on the main thread, because
/// `applyTurn` must run on the thread that stages typing. Every change
/// goes through `Workspace.apply(.turn(…))`; nothing here touches disk.
@MainActor
@Observable
final class AIHistoryModel {
    struct Row: Identifiable, Equatable {
        enum Kind: Equatable { case turn, damaged }
        var kind: Kind
        var id: String
        var agent: String?
        var asked: String?
        var started: Date?
        var noteCount: Int
        var changeCount: Int
        var stateText: String

        var isDamaged: Bool { kind == .damaged }

        /// The headline: what was asked, when known.
        var headline: String {
            if isDamaged { return "Can't be read" }
            let ask = asked?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !ask.isEmpty { return ask }
            return "Changes to \(noteCount) \(noteCount == 1 ? "note" : "notes")"
        }

        var subline: String {
            if isDamaged { return "This turn's record is damaged." }
            let when = started.map { AIHistoryModel.timeText($0) } ?? ""
            let notes = "\(noteCount) \(noteCount == 1 ? "note" : "notes")"
            let changes = "\(changeCount) \(changeCount == 1 ? "change" : "changes")"
            return [when, notes, changes, stateText]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }

        var agentInitial: String {
            let name = agent?.trimmingCharacters(in: .whitespaces) ?? ""
            return name.first.map { String($0).uppercased() } ?? "?"
        }
    }

    struct Section: Identifiable, Equatable {
        var id: String
        var title: String
        var rows: [Row]
    }

    /// One turn in the list order, damaged records last.
    private(set) var rows: [Row] = []
    private(set) var sections: [Section] = []
    private(set) var turnsByID: [String: AgentTurn] = [:]
    var selectedID: String?
    /// "turnID:changeID" of the change the arrow keys are on.
    var selectedChangeKey: String?
    /// The outcome of the last command, as one quiet line. No alerts.
    var status: String?
    /// Conflicts from the last command, still to be answered.
    var conflicts: [TurnConflict] = []

    @ObservationIgnored let workspace: Workspace
    @ObservationIgnored let openNote: (String) -> Bool
    @ObservationIgnored private let loadList: @Sendable () -> AgentTurnList
    @ObservationIgnored private var generation = 0

    init(
        workspace: Workspace,
        openNote: @escaping (String) -> Bool = { _ in false },
        loadList: (@Sendable () -> AgentTurnList)? = nil
    ) {
        self.workspace = workspace
        self.openNote = openNote
        self.loadList = loadList ?? { workspace.agentTurns() }
    }

    var isEmpty: Bool { rows.isEmpty }

    var selectedTurn: AgentTurn? {
        guard let selectedID, !damagedIDs.contains(selectedID) else { return nil }
        return turnsByID[selectedID]
    }

    var selectedRow: Row? { rows.first { $0.id == selectedID } }
    var selectedIsDamaged: Bool { selectedRow?.isDamaged ?? false }

    private var damagedIDs: Set<String> {
        Set(rows.filter(\.isDamaged).map(\.id))
    }

    // MARK: - Refresh (reading off the main thread)

    /// Re-reads the turns. The list itself is built on a detached task;
    /// a slower earlier refresh never overwrites a newer one.
    func refresh() async {
        generation += 1
        let gen = generation
        let load = loadList
        let list = await Task.detached(priority: .utility) { load() }.value
        guard gen == generation else { return }
        apply(list)
    }

    private func apply(_ list: AgentTurnList) {
        let turns = list.turns.sorted { ($0.started, $0.id) > ($1.started, $1.id) }
        turnsByID = Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0) })
        let turnRows = turns.map(Self.row(for:))
        let damagedRows = list.damaged.sorted().map { id in
            Row(kind: .damaged, id: id, agent: nil, asked: nil, started: nil,
                noteCount: 0, changeCount: 0, stateText: "Can't be read")
        }
        rows = turnRows + damagedRows
        sections = Self.sections(turnRows: turnRows, damagedRows: damagedRows)
        if let selectedID, !rows.contains(where: { $0.id == selectedID }) {
            self.selectedID = rows.first?.id
            selectedChangeKey = nil
            conflicts = []
        } else if selectedID == nil {
            self.selectedID = rows.first?.id
        }
        pruneSelectedChange()
    }

    func select(_ id: String?) {
        guard id != selectedID else { return }
        selectedID = id
        selectedChangeKey = nil
        conflicts = []
        status = nil
    }

    // MARK: - Commands, on the staging thread

    func keepAll() { run(verb: .kept) { turn in .keep(turn: turn) } }
    func dropAll() { run(verb: .dropped) { turn in .drop(turn: turn) } }
    func undoTurn() { run(verb: .undone) { turn in .undo(turn: turn) } }

    func keepChange(_ changeID: Int) {
        run(verb: .kept) { turn in .keep(turn: turn, changes: [changeID]) }
    }

    func dropChange(_ changeID: Int) {
        run(verb: .dropped) { turn in .drop(turn: turn, changes: [changeID]) }
    }

    func settle(_ conflict: TurnConflict, choice: TurnChoice) {
        run(command: .settle(conflict, choice), verb: .kept)
    }

    enum Verb: Equatable { case kept, dropped, undone }

    private func run(verb: Verb, _ make: (String) -> TurnCommand) {
        guard let turn = selectedTurn else { return }
        run(command: make(turn.id), verb: verb)
    }

    private func run(command: TurnCommand, verb: Verb) {
        do {
            guard case .turn(let report) = try workspace.apply(.turn(command)) else {
                status = "That change couldn't be saved. Nothing was changed. Try again."
                return
            }
            conflicts = report.conflicts
            status = Self.statusLine(report: report, verb: verb)
        } catch let error as AgentEditError {
            status = Self.errorLine(error)
            if error == .noSuchTurn || error == .turnUnreadable {
                conflicts = []
            }
        } catch {
            status = "That change couldn't be saved. Nothing was changed. Try again."
        }
        // Refresh after each action; the reading itself runs off-main.
        Task { await refresh() }
    }

    // MARK: - Keyboard selection

    /// Change keys of the selected turn, in the order it made them.
    var changeKeys: [String] {
        guard let turn = selectedTurn else { return [] }
        return turn.changes.map { Self.changeKey(turn: turn.id, change: $0) }
    }

    static func changeKey(turn: String, change: AgentChange) -> String {
        "\(turn):\(change.id):\(change.path)"
    }

    private func pruneSelectedChange() {
        if let key = selectedChangeKey, !changeKeys.contains(key) {
            selectedChangeKey = nil
        }
    }

    /// Arrow keys through changes. Nothing destructive lives on a key.
    func moveChange(by delta: Int) {
        let keys = changeKeys
        guard !keys.isEmpty else { return }
        guard let key = selectedChangeKey, let i = keys.firstIndex(of: key) else {
            selectedChangeKey = delta < 0 ? keys.last : keys.first
            return
        }
        let next = min(max(i + delta, 0), keys.count - 1)
        selectedChangeKey = keys[next]
    }

    /// Return opens the selected change's note, through the same path the
    /// `context://show` link uses (the caller's closure).
    @discardableResult
    func openSelectedChange() -> Bool {
        guard let key = selectedChangeKey, let turn = selectedTurn,
              let change = turn.changes.first(where: { Self.changeKey(turn: turn.id, change: $0) == key })
        else { return false }
        return openNote(change.path)
    }

    @discardableResult
    func openNote(at path: String) -> Bool {
        let shown = openNote(path)
        if !shown { status = "That note isn't in Context anymore." }
        return shown
    }

    // MARK: - Words

    static func row(for turn: AgentTurn) -> Row {
        Row(
            kind: .turn, id: turn.id, agent: turn.agent, asked: turn.asked,
            started: turn.started, noteCount: turn.paths.count,
            changeCount: turn.changes.count, stateText: stateText(turn.changes)
        )
    }

    /// The turn's state in plain words.
    static func stateText(_ changes: [AgentChange]) -> String {
        let waiting = changes.count { $0.state == .waiting }
        let kept = changes.count { $0.state == .kept }
        let undone = changes.count { $0.state == .undone }
        let dropped = changes.count { $0.state == .dropped }
        if waiting > 0, kept > 0 || undone > 0 { return "Some of each waiting" }
        if waiting > 0 { return "Waiting for you" }
        if kept > 0, undone > 0 { return "Partly undone" }
        if kept > 0 { return "Kept" }
        if undone > 0 { return "Undone" }
        if dropped > 0 { return "Dropped" }
        return "No changes"
    }

    static func stateText(_ state: AgentChange.State) -> String {
        switch state {
        case .waiting: "Waiting for you"
        case .kept: "Kept"
        case .dropped: "Dropped"
        case .undone: "Undone"
        }
    }

    /// One quiet line, true to the report.
    static func statusLine(report: TurnReport, verb: Verb) -> String {
        let total = report.notes.count
        var saved = 0, unchanged = 0, conflicted = 0, missing = 0, locked = 0, notSaved = 0
        var firstLocked: String?
        var firstMissing: String?
        for note in report.notes {
            switch note.outcome {
            case .saved: saved += 1
            case .unchanged: unchanged += 1
            case .conflict: conflicted += 1
            case .missing: missing += 1; firstMissing = firstMissing ?? noteName(note.path)
            case .readOnly: locked += 1; firstLocked = firstLocked ?? noteName(note.path)
            case .notSaved: notSaved += 1
            }
        }
        let failures = missing + locked + notSaved
        var parts: [String] = []
        if conflicted > 0 {
            parts.append("Some changes meet words you edited. Nothing was changed there — choose below.")
        }
        if failures > 0, total > 0 {
            let past: String = switch verb {
            case .kept: "couldn't be kept"
            case .dropped: "couldn't be dropped"
            case .undone: "couldn't be undone"
            }
            parts.append("\(failures) of \(total) \(total == 1 ? "note" : "notes") \(past).")
        }
        if locked == 1, let firstLocked {
            parts.append("“\(firstLocked)” is locked, so nothing there changed.")
        } else if locked > 1 {
            parts.append("\(locked) notes are locked, so nothing there changed.")
        }
        if missing == 1, let firstMissing {
            parts.append("“\(firstMissing)” is missing, so nothing there changed.")
        } else if missing > 1 {
            parts.append("\(missing) notes are missing, so nothing there changed.")
        }
        if notSaved > 0 {
            parts.append(notSaved == 1
                ? "One note couldn't be saved. Try again in a moment."
                : "\(notSaved) notes couldn't be saved. Try again in a moment.")
        }
        guard parts.isEmpty else { return parts.joined(separator: " ") }
        switch verb {
        case .kept:
            return saved > 0
                ? "Kept. \(saved) \(saved == 1 ? "note" : "notes") saved."
                : "Kept — nothing needed changing."
        case .dropped:
            return "Dropped. Your notes didn't change."
        case .undone:
            if total == 0 { return "Nothing to undo." }
            return saved > 0
                ? "Undone. \(saved) \(saved == 1 ? "note is" : "notes are") back as \(saved == 1 ? "it was" : "they were")."
                : "Undone — nothing needed changing."
        }
    }

    static func errorLine(_ error: AgentEditError) -> String {
        switch error {
        case .busy:
            "Context is busy with another change. Nothing was changed. Try again in a moment."
        case .couldNotSave:
            "That change couldn't be saved. Nothing was changed. Try again."
        case .noSuchTurn:
            "That turn isn't there anymore. The list has been refreshed."
        case .turnUnreadable:
            "That turn's record can't be read, so nothing was changed."
        case .noSuchChange:
            "That change isn't waiting anymore. The list has been refreshed."
        case .nothingChosen:
            "Nothing was chosen, so nothing changed."
        default:
            "That change couldn't be made. Nothing was changed. Try again."
        }
    }

    static func noteName(_ path: String) -> String {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        return last.hasSuffix(".md") ? String(last.dropLast(3)) : last
    }

    /// The line(s) around a differing passage, so a conflict shows the
    /// passage in its words, not just the changed fragment. `range` is in
    /// `whole` when known (the current version); otherwise the needle is
    /// found in `whole`. Empty needle (a deletion) stays empty.
    nonisolated static func contextualPassage(whole: String, needle: String, range: NSRange?) -> String {
        guard !needle.isEmpty else { return "" }
        let found: Range<String.Index>?
        if let range, let converted = Range(range, in: whole), whole[converted] == needle {
            found = converted
        } else {
            found = whole.range(of: needle)
        }
        guard let found else { return needle }
        let lines = whole.lineRange(for: found)
        return String(whole[lines]).trimmingCharacters(in: .newlines)
    }

    /// Long passages are cut, with a way to see all (the view's button).
    static func preview(_ text: String, expanded: Bool, limit: Int = 240) -> (text: String, truncated: Bool) {
        guard !expanded, text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)) + "…", true)
    }

    nonisolated static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func dayTitle(for date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMMM"
        return formatter.string(from: date)
    }

    private static func sections(turnRows: [Row], damagedRows: [Row]) -> [Section] {
        var out: [Section] = []
        for row in turnRows {
            let day = row.started.map { Calendar.current.startOfDay(for: $0) } ?? Date.distantPast
            if out.last?.id == "day-\(day.timeIntervalSince1970)" {
                out[out.count - 1].rows.append(row)
            } else {
                out.append(Section(
                    id: "day-\(day.timeIntervalSince1970)",
                    title: row.started.map { dayTitle(for: $0) } ?? "Earlier",
                    rows: [row]
                ))
            }
        }
        if !damagedRows.isEmpty {
            out.append(Section(id: "damaged", title: "Can't be read", rows: damagedRows))
        }
        return out
    }
}
