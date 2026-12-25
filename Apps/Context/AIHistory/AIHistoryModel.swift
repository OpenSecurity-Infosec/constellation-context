import AppKit
import ContextStore
import Foundation
import Observation

/// Counts change rows the view actually built, so tests can prove the
/// detail stack is lazy (a 1,000-change turn must not build 1,000 rows).
final class AIHistoryBuildCounter {
    var value = 0
}

/// The state for "What the AIs changed": every turn on record, newest
/// first, and the person's answers about one entry. Reads happen off the
/// main thread; commands run here, on the main thread, because
/// `applyTurn` must run on the thread that stages typing. Every change
/// goes through `Workspace.apply(.turn(…))`; nothing here touches disk.
@MainActor
@Observable
final class AIHistoryModel {
    struct Row: Identifiable, Equatable {
        var isDamaged: Bool
        var id: String
        var agent: String?
        var asked: String?
        var started: Date?
        var noteCount: Int
        var changeCount: Int
        var stateText: String
        /// Display name of the one note, when there is exactly one.
        var firstNoteName: String?

        /// The headline: what was asked, when known. AI-supplied text,
        /// shown through the one sanitizer.
        var headline: String {
            if isDamaged { return "Can't be read" }
            let ask = AIHistoryModel.sanitized(asked ?? "")
            if !ask.isEmpty { return ask }
            return "Changed \(noteCount) \(noteCount == 1 ? "note" : "notes")"
        }

        var subline: String {
            if isDamaged { return "This record is damaged." }
            let notes: String
            if noteCount == 1, let firstNoteName {
                notes = firstNoteName
            } else {
                notes = "\(noteCount) \(noteCount == 1 ? "note" : "notes")"
            }
            let changes = "\(changeCount) \(changeCount == 1 ? "change" : "changes")"
            return "\(notes) · \(changes) · \(stateText)"
        }

        var detailSubline: String {
            let when = started.map { AIHistoryModel.timeText($0) } ?? ""
            return [when, subline].filter { !$0.isEmpty }.joined(separator: " · ")
        }

        var agentInitial: String {
            let name = AIHistoryModel.sanitized(agent ?? "", limit: 64)
            return name.first.map { String($0).uppercased() } ?? "?"
        }

        var accessibilityLabel: String {
            if isDamaged { return "Can't be read" }
            let who = AIHistoryModel.sanitized(agent ?? "AI", limit: 64)
            let when = started.map { AIHistoryModel.timeText($0) } ?? ""
            return [who, when, headline, subline].filter { !$0.isEmpty }.joined(separator: ". ")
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
    /// Key of the change the arrow keys are on.
    var selectedChangeKey: String?
    /// The outcome of the last command, as one quiet line. No alerts.
    var status: String?
    /// Conflicts from the last command, still to be answered.
    var conflicts: [TurnConflict] = []
    /// True once a first read has finished; the empty sentence waits for it.
    private(set) var hasLoaded = false
    /// True from a press until the reread lands; every button is off.
    private(set) var isBusy = false

    @ObservationIgnored let workspaceProvider: @MainActor () -> Workspace
    @ObservationIgnored let openNote: (String) -> Bool
    @ObservationIgnored let beforeChange: () -> Void
    @ObservationIgnored let afterChange: () -> Void
    @ObservationIgnored let buildCounter = AIHistoryBuildCounter()
    @ObservationIgnored private let loadList: @Sendable (Workspace) -> AgentTurnList
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var selectionSerial = 0
    @ObservationIgnored private var userChose = false
    @ObservationIgnored private var hasAutoPicked = false
    /// The last command actually sent, for tests.
    @ObservationIgnored private(set) var lastSentCommand: TurnCommand?

    init(
        workspaceProvider: @escaping @MainActor () -> Workspace,
        openNote: @escaping (String) -> Bool = { _ in false },
        beforeChange: @escaping () -> Void = {},
        afterChange: @escaping () -> Void = {},
        loadList: (@Sendable (Workspace) -> AgentTurnList)? = nil
    ) {
        self.workspaceProvider = workspaceProvider
        self.openNote = openNote
        self.beforeChange = beforeChange
        self.afterChange = afterChange
        self.loadList = loadList ?? { $0.agentTurns() }
    }

    convenience init(
        workspace: Workspace,
        openNote: @escaping (String) -> Bool = { _ in false },
        beforeChange: @escaping () -> Void = {},
        afterChange: @escaping () -> Void = {},
        loadList: (@Sendable (Workspace) -> AgentTurnList)? = nil
    ) {
        self.init(workspaceProvider: { workspace }, openNote: openNote,
                  beforeChange: beforeChange, afterChange: afterChange, loadList: loadList)
    }

    /// The properties views and tests read without a completed read.
    var isEmpty: Bool { hasLoaded && rows.isEmpty }
    var showsEmptyState: Bool { hasLoaded && rows.isEmpty }

    var selectedTurn: AgentTurn? {
        guard let selectedID else { return nil }
        return turnsByID[selectedID]
    }

    var selectedRow: Row? { rows.first { $0.id == selectedID } }
    var selectedIsDamaged: Bool { selectedRow?.isDamaged ?? false }

    // MARK: - Refresh (reading off the main thread)

    /// Re-reads the turns. The list itself is built on a detached task;
    /// a slower earlier refresh never overwrites a newer one, and a
    /// selection made while it ran is never pulled away.
    func refresh() async {
        generation += 1
        let gen = generation
        let serial = selectionSerial
        let load = loadList
        let workspace = workspaceProvider()
        let list = await Task.detached(priority: .utility) { load(workspace) }.value
        guard gen == generation else { return }
        apply(list, serialAtStart: serial)
    }

    private func apply(_ list: AgentTurnList, serialAtStart: Int) {
        // `agentTurns()` already sorts newest first; do not sort again.
        turnsByID = Dictionary(uniqueKeysWithValues: list.turns.map { ($0.id, $0) })
        let turnRows = list.turns.map(Self.row(for:))
        let damagedRows = list.damaged.sorted().map { id in
            Row(isDamaged: true, id: id, agent: nil, asked: nil, started: nil,
                noteCount: 0, changeCount: 0, stateText: "Can't be read", firstNoteName: nil)
        }
        rows = turnRows + damagedRows
        sections = Self.sections(turnRows: turnRows, damagedRows: damagedRows)
        hasLoaded = true
        isBusy = false
        if let selectedID {
            if !rows.contains(where: { $0.id == selectedID }) {
                // The picked entry vanished: select nothing, never
                // silently move to another entry.
                self.selectedID = nil
                selectedChangeKey = nil
                conflicts = []
            }
        } else if serialAtStart == selectionSerial, !hasAutoPicked, !userChose, let first = rows.first?.id {
            self.selectedID = first
            hasAutoPicked = true
        }
        pruneSelectedChange()
    }

    func select(_ id: String?) {
        selectionSerial += 1
        userChose = true
        guard id != selectedID else { return }
        selectedID = id
        selectedChangeKey = nil
        conflicts = []
        status = nil
    }

    /// Closing lets go of whole notes and conflicts.
    func clearTransientState() {
        conflicts = []
        turnsByID = [:]
        selectedChangeKey = nil
        status = nil
    }

    // MARK: - Commands, on the staging thread

    /// Keep all: the ids on screen at the press, never nil — a change
    /// that arrives later was never shown and is never kept by it.
    func keepAll() {
        guard !isBusy, let turn = selectedTurn else { return }
        let ids = Set(turn.waiting.map(\.id))
        guard !ids.isEmpty else { return }
        run(.keep(turn: turn.id, changes: ids), expectedTurn: turn.id)
    }

    func dropAll() {
        guard !isBusy, let turn = selectedTurn else { return }
        let ids = Set(turn.waiting.map(\.id))
        guard !ids.isEmpty else { return }
        run(.drop(turn: turn.id, changes: ids), expectedTurn: turn.id)
    }

    /// Undo the whole entry.
    func undoTurn() {
        guard !isBusy, let turn = selectedTurn else { return }
        run(.undo(turn: turn.id), expectedTurn: turn.id)
    }

    /// Undo only the saved changes in one note.
    func undoNote(_ path: String) {
        guard !isBusy, let turn = selectedTurn else { return }
        run(.undo(turn: turn.id, paths: [path]), expectedTurn: turn.id)
    }

    func keepChange(_ changeID: Int) {
        guard !isBusy, let turn = selectedTurn else { return }
        run(.keep(turn: turn.id, changes: [changeID]), expectedTurn: turn.id)
    }

    func dropChange(_ changeID: Int) {
        guard !isBusy, let turn = selectedTurn else { return }
        run(.drop(turn: turn.id, changes: [changeID]), expectedTurn: turn.id)
    }

    func settle(_ conflict: TurnConflict, choice: TurnChoice) {
        guard !isBusy else { return }
        guard conflicts.contains(where: { Self.sameConflict($0, conflict) }) else { return }
        run(.settle(conflict, choice), expectedTurn: conflict.turn)
    }

    static func sameConflict(_ a: TurnConflict, _ b: TurnConflict) -> Bool {
        a.turn == b.turn && a.path == b.path && a.version == b.version && a.action == b.action
    }

    private func run(_ command: TurnCommand, expectedTurn: String) {
        // A second press while busy, or aimed at an entry that is no
        // longer selected, must never act on another entry.
        guard !isBusy, selectedTurn?.id == expectedTurn else { return }
        isBusy = true
        lastSentCommand = command
        beforeChange()
        var report: TurnReport?
        var failure: Error?
        do {
            guard case .turn(let value) = try workspaceProvider().apply(.turn(command)) else {
                failure = AgentEditError.couldNotSave
                report = nil
                afterChange()
                status = Self.errorLine(.couldNotSave)
                announce(status!)
                Task { await refresh() }
                return
            }
            report = value
        } catch {
            failure = error
        }
        afterChange()
        if let report {
            if case .settle(let conflict, _) = command {
                // Answering one leaves the others on screen; a fresh
                // conflict for the answered note joins them.
                conflicts = conflicts.filter { !Self.sameConflict($0, conflict) }
                for fresh in report.conflicts where !conflicts.contains(where: { Self.sameConflict($0, fresh) }) {
                    conflicts.append(fresh)
                }
            } else {
                conflicts = report.conflicts
            }
            status = Self.statusLine(report: report)
        } else if let failure = failure as? AgentEditError {
            status = Self.errorLine(failure)
            if failure == .noSuchTurn || failure == .turnUnreadable {
                conflicts = []
            }
        } else {
            status = "That change couldn't be saved. Nothing was changed. Try again."
        }
        if let status { announce(status) }
        Task { await refresh() }
    }

    private func announce(_ text: String) {
        let app: NSApplication? = NSApp
        guard let app else { return }
        NSAccessibility.post(
            element: app.windows.first ?? app,
            notification: .announcementRequested,
            userInfo: [.announcement: text]
        )
    }

    // MARK: - Keyboard selection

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

    /// Arrow keys through changes, for when the detail pane has focus.
    /// Nothing destructive lives on a key.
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
        return openNote(at: change.path)
    }

    @discardableResult
    func openNote(at path: String) -> Bool {
        let shown = openNote(path)
        if !shown {
            status = "That note isn't in Context anymore."
            if let status { announce(status) }
        }
        return shown
    }

    // MARK: - Sanitizing AI text

    /// The one treatment for every piece of text an AI supplied (its
    /// name, what it says it was asked, its reason, the words it
    /// proposes): one line, control and direction marks taken out, runs
    /// of whitespace collapsed, length limited — so it can never pose as
    /// the window itself.
    nonisolated static func sanitized(_ text: String, limit: Int = 240) -> String {
        let bidiMarks: Set<UnicodeScalar> = [
            "\u{061C}", "\u{200E}", "\u{200F}",
            "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
            "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{FEFF}",
        ]
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if bidiMarks.contains(scalar) { continue }
            if CharacterSet.controlCharacters.contains(scalar) {
                scalars.append(" ")
                continue
            }
            scalars.append(scalar)
        }
        let collapsed = String(String.UnicodeScalarView(scalars))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(max(0, limit - 1))) + "…"
    }

    // MARK: - Words

    static func row(for turn: AgentTurn) -> Row {
        Row(
            isDamaged: false, id: turn.id, agent: turn.agent, asked: turn.asked,
            started: turn.started, noteCount: turn.paths.count,
            changeCount: turn.changes.count, stateText: stateText(turn.changes),
            firstNoteName: turn.paths.count == 1 ? sanitized(noteName(turn.paths[0])) : nil
        )
    }

    /// The entry's state in plain words, exact for every mix.
    static func stateText(_ changes: [AgentChange]) -> String {
        let waiting = changes.count { $0.state == .waiting }
        let kept = changes.count { $0.state == .kept }
        let undone = changes.count { $0.state == .undone }
        let dropped = changes.count { $0.state == .dropped }
        let total = changes.count
        guard total > 0 else { return "No changes" }
        if waiting == total { return "Waiting for you" }
        if kept == total { return "Kept" }
        if undone == total { return "Undone" }
        if dropped == total { return "Dropped" }
        var parts: [String] = []
        if waiting > 0 { parts.append("\(waiting) waiting") }
        if kept > 0 { parts.append("\(kept) kept") }
        if undone > 0 { parts.append("\(undone) undone") }
        if dropped > 0 { parts.append("\(dropped) dropped") }
        return parts.joined(separator: ", ")
    }

    static func stateText(_ state: AgentChange.State) -> String {
        switch state {
        case .waiting: "Waiting for you"
        case .kept: "Kept"
        case .dropped: "Dropped"
        case .undone: "Undone"
        }
    }

    /// One quiet line, written from the report alone — every outcome,
    /// saved, unchanged, conflict, missing, locked and not saved, and
    /// every mix. The command that produced it is never consulted.
    static func statusLine(report: TurnReport) -> String {
        var saved = 0, unchanged = 0, conflicted = 0, missing = 0, locked = 0, notSaved = 0
        var droppedWaiting = 0
        var firstLocked: String?
        var firstMissing: String?
        for note in report.notes {
            droppedWaiting += note.dropped.count
            switch note.outcome {
            case .saved: saved += 1
            case .unchanged: unchanged += 1
            case .conflict: conflicted += 1
            case .missing: missing += 1; firstMissing = firstMissing ?? noteName(note.path)
            case .readOnly: locked += 1; firstLocked = firstLocked ?? noteName(note.path)
            case .notSaved: notSaved += 1
            }
        }
        var parts: [String] = []
        if saved > 0 {
            parts.append("\(saved) \(saved == 1 ? "note" : "notes") saved.")
        }
        if conflicted > 0 {
            parts.append(conflicted == 1
                ? "1 note needs your choice. Nothing was changed there."
                : "\(conflicted) notes need your choice. Nothing was changed there.")
        }
        if missing == 1, let firstMissing {
            parts.append("“\(firstMissing)” is missing, so nothing there changed.")
        } else if missing > 1 {
            parts.append("\(missing) notes are missing, so nothing there changed.")
        }
        if locked == 1, let firstLocked {
            parts.append("“\(firstLocked)” is locked, so nothing there changed.")
        } else if locked > 1 {
            parts.append("\(locked) notes are locked, so nothing there changed.")
        }
        if notSaved == 1 {
            parts.append("1 note couldn't be saved. Try again in a moment.")
        } else if notSaved > 1 {
            parts.append("\(notSaved) notes couldn't be saved. Try again in a moment.")
        }
        if droppedWaiting > 0 {
            parts.append("\(droppedWaiting) waiting \(droppedWaiting == 1 ? "change was" : "changes were") dropped.")
            if saved == 0, conflicted == 0, missing == 0, locked == 0, notSaved == 0 {
                parts.append("Your notes didn't change.")
            }
        }
        guard parts.isEmpty else { return parts.joined(separator: " ") }
        if unchanged > 0 { return "Nothing needed changing." }
        return "Nothing was changed."
    }

    /// Kept for callers that still pass the verb; the line comes from the
    /// report alone either way.
    static func statusLine(report: TurnReport, verb: Verb) -> String {
        statusLine(report: report)
    }

    enum Verb: Equatable { case kept, dropped, undone }

    static func errorLine(_ error: AgentEditError) -> String {
        switch error {
        case .busy:
            "Context is busy with another change. Nothing was changed. Try again in a moment."
        case .couldNotSave:
            "That change couldn't be saved. Nothing was changed. Try again."
        case .noSuchTurn:
            "That entry isn't there anymore. The list has been refreshed."
        case .turnUnreadable:
            "That entry's record can't be read, so nothing was changed."
        case .noSuchChange:
            "That change isn't waiting anymore. The list has been refreshed."
        case .noSuchPath:
            "That note isn't part of this entry, so nothing was changed there."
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

    // MARK: - Passages

    /// Long passages are cut, with a way to see all (the view's button).
    static func preview(_ text: String, expanded: Bool, limit: Int = 240) -> (text: String, truncated: Bool) {
        guard !expanded, text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)) + "…", true)
    }

    /// Old and new words for one inline change row. Sanitized to one
    /// line; each side cut past 140 characters unless expanded.
    static func diffPreview(old: String, new: String, expanded: Bool) -> (old: String, new: String, truncated: Bool) {
        let cleanOld = sanitized(old, limit: 10_000)
        let cleanNew = sanitized(new, limit: 10_000)
        guard !expanded else { return (cleanOld, cleanNew, false) }
        func cut(_ text: String) -> (String, Bool) {
            text.count > 140 ? (String(text.prefix(140)) + "…", true) : (text, false)
        }
        let (o, oCut) = cut(cleanOld)
        let (n, nCut) = cut(cleanNew)
        return (o, n, oCut || nCut)
    }

    /// Both versions of every differing passage in a conflict, each
    /// widened to its line and centered on what differs. Ranges come
    /// from `TurnConflict.differences` for the current side; the other
    /// side follows at the same offset (the gaps between differences
    /// are unchanged text). A side that only takes words out shows its
    /// line without them.
    nonisolated static func conflictPassages(_ conflict: TurnConflict) -> [(current: String, other: String)] {
        var out: [(current: String, other: String)] = []
        var otherIndex = conflict.other.startIndex
        var previousCurrentEnd: String.Index?
        for difference in conflict.differences {
            guard let currentRange = Range(difference.range, in: conflict.current) else { continue }
            if let previous = previousCurrentEnd {
                let gap = conflict.current.distance(from: previous, to: currentRange.lowerBound)
                otherIndex = conflict.other.index(otherIndex, offsetBy: gap, limitedBy: conflict.other.endIndex)
                    ?? conflict.other.endIndex
            }
            let otherEnd = conflict.other.index(otherIndex, offsetBy: difference.other.count,
                                                 limitedBy: conflict.other.endIndex) ?? conflict.other.endIndex
            let otherRange = otherIndex..<otherEnd
            let otherPassage: String
            if conflict.other[otherRange] == difference.other {
                otherPassage = centeredLine(conflict.other, otherRange)
                otherIndex = otherRange.upperBound
            } else if let found = conflict.other.range(of: difference.other, range: otherIndex..<conflict.other.endIndex) {
                otherPassage = centeredLine(conflict.other, found)
                otherIndex = found.upperBound
            } else {
                otherPassage = centeredLine(conflict.other, otherIndex..<otherIndex)
            }
            out.append((centeredLine(conflict.current, currentRange), otherPassage))
            previousCurrentEnd = currentRange.upperBound
        }
        return out
    }

    /// The line(s) containing `range`, centered on it when long.
    nonisolated static func centeredLine(_ whole: String, _ range: Range<String.Index>, limit: Int = 240) -> String {
        let lines = whole.lineRange(for: range)
        let line = whole[lines]
        if line.count <= limit {
            return String(line).trimmingCharacters(in: .newlines)
        }
        let rangeLength = whole.distance(from: range.lowerBound, to: range.upperBound)
        let start: String.Index
        if rangeLength >= limit {
            start = range.lowerBound
        } else {
            let before = (limit - rangeLength) / 2
            start = whole.index(range.lowerBound, offsetBy: -before, limitedBy: lines.lowerBound) ?? lines.lowerBound
        }
        let taken = whole.distance(from: start, to: range.upperBound)
        let end = whole.index(range.upperBound, offsetBy: max(0, limit - taken),
                              limitedBy: lines.upperBound) ?? lines.upperBound
        var text = String(whole[start..<end]).trimmingCharacters(in: .newlines)
        if start > lines.lowerBound { text = "…" + text }
        if end < lines.upperBound { text += "…" }
        return text
    }

    /// Kept for compatibility: the line around `needle`, by range when
    /// known. New code uses `conflictPassages`.
    nonisolated static func contextualPassage(whole: String, needle: String, range: NSRange?) -> String {
        if let range, let converted = Range(range, in: whole) {
            return centeredLine(whole, converted)
        }
        guard !needle.isEmpty, let found = whole.range(of: needle) else { return needle }
        return centeredLine(whole, found)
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
