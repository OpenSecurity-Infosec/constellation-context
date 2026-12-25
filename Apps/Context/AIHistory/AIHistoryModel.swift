import AppKit
import ContextStore
import ContextVault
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
        var did: String?
        var started: Date?
        var noteCount: Int
        var changeCount: Int
        var stateText: String
        /// Display name of the one note, when there is exactly one.
        var firstNoteName: String?

        /// Stored, worked out once when the row is built: the headline is
        /// what the AI says it did, else "Changed N notes" — the asked
        /// words appear only once, in the detail.
        let headline: String
        let subline: String
        let agentInitial: String
        let accessibilityLabel: String

        init(isDamaged: Bool, id: String, agent: String?, asked: String?, did: String? = nil,
             started: Date?, noteCount: Int, changeCount: Int, stateText: String,
             firstNoteName: String?) {
            self.isDamaged = isDamaged
            self.id = id
            self.agent = agent
            self.asked = asked
            self.did = did
            self.started = started
            self.noteCount = noteCount
            self.changeCount = changeCount
            self.stateText = stateText
            self.firstNoteName = firstNoteName

            let agentName = AIHistoryModel.sanitized(agent ?? "", limit: 64)
            if isDamaged {
                headline = "Can't be read"
                subline = "This record is damaged."
                agentInitial = "!"
                accessibilityLabel = "Can't be read"
                return
            }
            let didText = AIHistoryModel.sanitized(did ?? "", limit: 120)
            headline = !didText.isEmpty ? didText
                : "Changed \(noteCount) \(noteCount == 1 ? "note" : "notes")"
            let notes: String
            if noteCount == 1, let firstNoteName {
                notes = firstNoteName
            } else {
                notes = "\(noteCount) \(noteCount == 1 ? "note" : "notes")"
            }
            let changes = "\(changeCount) \(changeCount == 1 ? "change" : "changes")"
            let parts = [agentName.isEmpty ? nil : agentName, notes, changes, stateText].compactMap { $0 }
            subline = parts.joined(separator: " · ")
            agentInitial = agentName.first.map { String($0).uppercased() } ?? "?"
            let when = started.map { AIHistoryModel.timeText($0) } ?? ""
            accessibilityLabel = [when, headline, subline].filter { !$0.isEmpty }.joined(separator: ". ")
        }

        var detailSubline: String {
            let when = started.map { AIHistoryModel.timeText($0) } ?? ""
            return [when, subline].filter { !$0.isEmpty }.joined(separator: " · ")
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
    @ObservationIgnored var announceTarget: (@MainActor () -> NSObject?)?
    let buildCounter = AIHistoryBuildCounter()
    @ObservationIgnored private let loadList: @Sendable (Workspace) -> AgentTurnList
    private var generation = 0
    private var selectionSerial = 0
    private var hasAutoPicked = false
    /// The vault root the rows on screen were read from. A press after a
    /// switch to another vault is refused, never sent to the new vault.
    private(set) var loadedRoot: URL?
    /// Display text per change, worked out once on load (item 16).
    @ObservationIgnored private var displays: [String: ChangeDisplay] = [:]
    /// Conflict passages per conflict, likewise worked out once.
    @ObservationIgnored private var passageCache: [String: [(current: String, other: String)]] = [:]
    /// The last command actually sent, for tests.
    private(set) var lastSentCommand: TurnCommand?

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
        apply(list, serialAtStart: serial, workspace: workspace)
    }

    private func apply(_ list: AgentTurnList, serialAtStart: Int, workspace: Workspace) {
        // `agentTurns()` already sorts newest first; do not sort again.
        turnsByID = Dictionary(uniqueKeysWithValues: list.turns.map { ($0.id, $0) })
        loadedRoot = workspace.vault.root
        // Display text and privacy, worked out once, here on load.
        displays = [:]
        passageCache = [:]
        for turn in list.turns {
            for change in turn.changes {
                displays[Self.changeKey(turn: turn.id, change: change)] =
                    Self.makeDisplay(turn: turn, change: change, vault: workspace.vault)
            }
        }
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
                // silently move to another entry. Its conflicts are gone
                // with it; other entries' conflicts stay on screen.
                self.selectedID = nil
                selectedChangeKey = nil
                conflicts = conflicts.filter { id in rows.contains { $0.id == id.turn } }
            }
        } else if serialAtStart == selectionSerial, !hasAutoPicked, let first = rows.first?.id {
            self.selectedID = first
            hasAutoPicked = true
        }
        pruneSelectedChange()
    }

    func select(_ id: String?) {
        selectionSerial += 1
        guard id != selectedID else { return }
        selectedID = id
        selectedChangeKey = nil
        status = nil
    }

    /// Closing lets go of whole notes and conflicts, and cancels any
    /// refresh still in flight so nothing comes back into memory.
    func clearTransientState() {
        generation += 1
        selectionSerial += 1
        conflicts = []
        turnsByID = [:]
        displays = [:]
        passageCache = [:]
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

    /// Undo the whole entry: exactly the kept notes on screen, never
    /// `paths: nil`. Kept work that arrived after drawing refuses the
    /// press — refresh, say so, and wait for a second press.
    func undoTurn() {
        guard !isBusy, let turn = selectedTurn else { return }
        let shownKept = Set(turn.changes.filter { $0.state == .kept }.map(\.id))
        let shownPaths = Set(turn.paths.filter { p in turn.changes.contains { $0.path == p && $0.state == .kept } })
        guard !shownPaths.isEmpty else {
            run(.undo(turn: turn.id, paths: []), expectedTurn: turn.id)
            return
        }
        run(.undo(turn: turn.id, paths: shownPaths), expectedTurn: turn.id, undoCheck: { workspace in
            guard let fresh = try? workspace.agentTurn(turn.id) else { return false }
            return Set(fresh.changes.filter { $0.state == .kept }.map(\.id)) == shownKept
        })
    }

    /// Undo only the saved changes in one note, as shown.
    func undoNote(_ path: String) {
        guard !isBusy, let turn = selectedTurn else { return }
        let shownKept = Set(turn.changes.filter { $0.path == path && $0.state == .kept }.map(\.id))
        run(.undo(turn: turn.id, paths: [path]), expectedTurn: turn.id, undoCheck: { workspace in
            guard let fresh = try? workspace.agentTurn(turn.id) else { return false }
            return Set(fresh.changes.filter { $0.path == path && $0.state == .kept }.map(\.id)) == shownKept
        })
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

    private func run(_ command: TurnCommand, expectedTurn: String,
                     undoCheck: ((_ workspace: Workspace) -> Bool)? = nil) {
        // A second press while busy, or aimed at an entry that is no
        // longer selected, must never act on another entry.
        guard !isBusy, selectedTurn?.id == expectedTurn else { return }
        // Raising the generation means a refresh already in flight can
        // no longer land after this press and switch the buttons back on
        // with stale rows.
        generation += 1
        let workspace = workspaceProvider()
        if let loadedRoot, workspace.vault.root != loadedRoot {
            status = "The vault changed, so nothing was changed. The list has been refreshed."
            if let status { announce(status) }
            Task { await refresh() }
            return
        }
        if let undoCheck, !undoCheck(workspace) {
            status = "Something new came in. Have a look and press again."
            if let status { announce(status) }
            Task { await refresh() }
            return
        }
        isBusy = true
        lastSentCommand = command
        beforeChange()
        var report: TurnReport?
        var failure: Error?
        do {
            report = try workspace.applyTurn(command, patience: .milliseconds(200))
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
        let element: NSObject = announceTarget?() ?? app.keyWindow ?? app.windows.first ?? app
        NSAccessibility.post(
            element: element,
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

    /// Arrow keys through the list order.
    func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        guard let selectedID, let i = rows.firstIndex(where: { $0.id == selectedID }) else {
            select(rows.first?.id)
            return
        }
        let next = min(max(i + delta, 0), rows.count - 1)
        select(rows[next].id)
    }

    /// Return keeps the selected change. Never silent: a busy window or
    /// a change that is no longer waiting says so.
    func keepSelectedChange() {
        if isBusy { sayBusy(); return }
        guard let change = selectedChange() else { return }
        if change.state != .waiting {
            status = "That change isn't waiting, so nothing was kept."
            if let status { announce(status) }
            return
        }
        keepChange(change.id)
    }

    /// Delete drops the selected change. Never silent, as above.
    func dropSelectedChange() {
        if isBusy { sayBusy(); return }
        guard let change = selectedChange() else { return }
        if change.state != .waiting {
            status = "That change isn't waiting, so nothing was dropped."
            if let status { announce(status) }
            return
        }
        dropChange(change.id)
    }

    /// ⌘Z undoes the selected change's note. Never silent, as above.
    func undoSelectedNote() {
        if isBusy { sayBusy(); return }
        guard let change = selectedChange() else {
            status = "Choose a change first, then undo its note."
            if let status { announce(status) }
            return
        }
        undoNote(change.path)
    }

    private func sayBusy() {
        status = Self.errorLine(.busy)
        if let status { announce(status) }
    }

    private func selectedChange() -> AgentChange? {
        guard let key = selectedChangeKey, let turn = selectedTurn else {
            status = "Choose a change first."
            if let status { announce(status) }
            return nil
        }
        return turn.changes.first { Self.changeKey(turn: turn.id, change: $0) == key }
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
    /// Scalars that never show: direction marks, zero-width characters
    /// and tag characters (U+E0000 block), which can dress text up as
    /// other text or as the window itself.
    nonisolated static func isInvisibleScalar(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return value == 0x061C || value == 0x200B || value == 0x200C || value == 0x200D
            || (0x200E...0x200F).contains(value)
            || (0x202A...0x202E).contains(value)
            || value == 0x2060 || (0x2066...0x2069).contains(value)
            || value == 0xFEFF || value == 0xE0001 || (0xE0020...0xE007F).contains(value)
    }

    /// The one cleaning for AI text (name, asked, did, reason): invisible
    /// scalars dropped, controls to spaces, whitespace collapsed to one
    /// line. No length limit here; `sanitized` adds one.
    nonisolated static func cleanedForDisplay(_ text: String) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if isInvisibleScalar(scalar) { continue }
            if CharacterSet.controlCharacters.contains(scalar) {
                scalars.append(" ")
                continue
            }
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// `cleanedForDisplay`, cut to `limit` scalars — scalars, because one
    /// Character can hold any number of combining marks.
    nonisolated static func sanitized(_ text: String, limit: Int = 240) -> String {
        let collapsed = cleanedForDisplay(text)
        let all = Array(collapsed.unicodeScalars)
        guard all.count > limit else { return collapsed }
        return String(String.UnicodeScalarView(all.prefix(max(0, limit - 1)))) + "…"
    }

    /// A change's own words, made visible instead of cleaned away: a line
    /// break shows as ↵, a tab as →, and an invisible character is named
    /// in words, so a change that only touches those still reads as one.
    nonisolated static func visibleText(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var out = ""
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            switch scalar.value {
            case 0x0D:
                if i + 1 < scalars.count, scalars[i + 1].value == 0x0A { i += 1 }
                out += "↵"
            case 0x0A:
                out += "↵"
            case 0x09:
                out += "→"
            default:
                if isInvisibleScalar(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                    out += "[invisible character]"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
            i += 1
        }
        return out
    }

    // MARK: - Words

    static func row(for turn: AgentTurn) -> Row {
        Row(
            isDamaged: false, id: turn.id, agent: turn.agent, asked: turn.asked, did: turn.did,
            started: turn.started, noteCount: turn.paths.count,
            changeCount: turn.changes.count, stateText: stateText(turn.changes),
            firstNoteName: turn.paths.count == 1 ? sanitized(noteName(turn.paths[0])) : nil
        )
    }

    /// Under did's title: "You asked <agent> to “…”." The asked words
    /// appear here once, and nowhere else.
    static func askedLine(_ turn: AgentTurn) -> String? {
        let ask = sanitized(turn.asked ?? "")
        guard !ask.isEmpty else { return nil }
        let who = sanitized(turn.agent, limit: 64)
        return "You asked \(who.isEmpty ? "the AI" : who) to “\(ask)”."
    }

    /// The per-note undo button's words: undoing a note with waiting
    /// changes drops them, and says so beforehand.
    static func undoNoteTitle(turn: AgentTurn, path: String) -> String {
        let waiting = turn.changes.count { $0.path == path && $0.state == .waiting }
        return waiting > 0 ? "Undo and drop \(waiting) waiting" : "Undo"
    }

    /// "10,000 of 100,000 characters shown", grouped as people write it.
    static func charactersShownText(shown: Int, total: Int) -> String {
        func grouped(_ n: Int) -> String {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            return f.string(from: NSNumber(value: n)) ?? "\(n)"
        }
        return "\(grouped(shown)) of \(grouped(total)) characters shown"
    }

    /// One colour per AI, from the design guide's Mocha palette, picked
    /// by the agent's name so the same AI keeps its colour.
    static let agentPalette = ["F9D698", "8FB8FF", "A6E3A1", "FAB387", "F38BA8", "B4BEFE", "89B4FA"]

    static func agentColourHex(_ agent: String) -> String {
        var hash = 0
        for scalar in agent.unicodeScalars { hash = hash &* 31 &+ Int(scalar.value) }
        let index = ((hash % agentPalette.count) + agentPalette.count) % agentPalette.count
        return agentPalette[index]
    }

    static func agentInitialText(agent: String?) -> String {
        sanitized(agent ?? "", limit: 64).first.map { String($0).uppercased() } ?? "?"
    }

    /// A conflict's title. Where only part of the differing words overlap
    /// — the two versions share words inside the difference — it says
    /// "near"; where they wholly replace each other, "the same words".
    static func conflictTitle(_ conflict: TurnConflict) -> String {
        func words(_ s: String) -> Set<String> {
            Set(s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() })
        }
        var partial = conflict.differences.count > 1
        for difference in conflict.differences {
            let a = words(difference.current), b = words(difference.other)
            if !a.isDisjoint(with: b) { partial = true; break }
            if !difference.current.isEmpty, !difference.other.isEmpty,
               difference.current.contains(difference.other) || difference.other.contains(difference.current) {
                partial = true; break
            }
            // A shared run of a few letters inside the differing words is
            // a part-overlap too, not a clean replacement.
            let (short, long) = difference.current.count <= difference.other.count
                ? (difference.current, difference.other) : (difference.other, difference.current)
            var sharesRun = false
            if short.count >= 3 {
                for start in short.indices {
                    let end = short.index(start, offsetBy: 3, limitedBy: short.endIndex) ?? short.endIndex
                    if long.contains(String(short[start..<end])) { sharesRun = true; break }
                }
            }
            if sharesRun { partial = true; break }
        }
        let verse = partial ? "near these words" : "the same words"
        return "You edited \(verse) in “\(sanitized(noteName(conflict.path), limit: 120))”"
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
            // A save that dropped waiting changes beside it is an undo:
            // keep never drops waiting work, undo always does.
            let verb = droppedWaiting > 0 ? "undone" : "saved"
            parts.append("\(saved) \(saved == 1 ? "note" : "notes") \(verb).")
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

    // MARK: - Display text, worked out once

    /// Everything a change row shows, computed when the turn is loaded —
    /// never on each redraw. A private note's words never reach here.
    struct ChangeDisplay: Equatable {
        var isPrivate = false
        var oldFull = ""
        var newFull = ""
        var oldCut = ""
        var newCut = ""
        var truncated = false
        var shown = 0
        var total = 0
        var privacyText: String { isPrivate ? "A private note" : "" }
    }

    static let previewLimit = 140

    static func makeDisplay(turn: AgentTurn, change: AgentChange, vault: BaseVault) -> ChangeDisplay {
        let url = vault.url(forRelativePath: change.path)
        let priv = FileManager.default.fileExists(atPath: url.path)
            && NotePrivacy.isPrivate(contentsOf: url)
        if priv { return ChangeDisplay(isPrivate: true) }
        let oldFull = visibleText(change.find)
        let newFull = visibleText(change.replace)
        func cut(_ text: String) -> (String, Int) {
            text.count > previewLimit ? (String(text.prefix(previewLimit)) + "\u{2026}", previewLimit) : (text, text.count)
        }
        let (oldCut, oldShown) = cut(oldFull)
        let (newCut, newShown) = cut(newFull)
        return ChangeDisplay(
            isPrivate: false, oldFull: oldFull, newFull: newFull,
            oldCut: oldCut, newCut: newCut,
            truncated: oldFull.count > previewLimit || newFull.count > previewLimit,
            shown: oldShown + newShown,
            total: change.find.count + change.replace.count
        )
    }

    /// The cached display for a change; a note that became private after
    /// loading shows no words either, checked before showing.
    func display(for change: AgentChange, in turn: AgentTurn) -> ChangeDisplay {
        let key = Self.changeKey(turn: turn.id, change: change)
        if let cached = displays[key] {
            if cached.isPrivate { return cached }
            if isPrivateNote(change.path) { return ChangeDisplay(isPrivate: true) }
            return cached
        }
        let made = Self.makeDisplay(turn: turn, change: change, vault: workspaceProvider().vault)
        displays[key] = made
        return made
    }

    /// Whether the note at `path` is private now, on disk.
    func isPrivateNote(_ path: String) -> Bool {
        let url = workspaceProvider().vault.url(forRelativePath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return NotePrivacy.isPrivate(contentsOf: url)
    }

    static func conflictKey(_ conflict: TurnConflict) -> String {
        "\(conflict.turn)|\(conflict.path)|\(conflict.version)|\(conflict.action)"
    }

    /// Conflict passages for display, worked out once and cleaned for
    /// display only (the note's bytes are never touched). A private note
    /// shows no passages at all.
    func conflictPassages(for conflict: TurnConflict) -> [(current: String, other: String)] {
        if isPrivateNote(conflict.path) { return [] }
        let key = Self.conflictKey(conflict)
        if let cached = passageCache[key] { return cached }
        let made = Self.conflictPassages(conflict)
        passageCache[key] = made
        return made
    }

    // MARK: - Passages

    /// Old and new words for one inline change row, made visible: line
    /// breaks as the return sign, invisible characters named. Each side
    /// cut past `previewLimit` characters unless expanded, counts said.
    static func diffPreview(old: String, new: String, expanded: Bool) -> (old: String, new: String, truncated: Bool, shown: Int, total: Int) {
        let oldFull = visibleText(old)
        let newFull = visibleText(new)
        let total = old.count + new.count
        guard !expanded else { return (oldFull, newFull, false, oldFull.count + newFull.count, total) }
        func cut(_ text: String) -> (String, Int) {
            text.count > previewLimit ? (String(text.prefix(previewLimit)) + "\u{2026}", previewLimit) : (text, text.count)
        }
        let (o, oShown) = cut(oldFull)
        let (n, nShown) = cut(newFull)
        return (o, n, oldFull.count > previewLimit || newFull.count > previewLimit, oShown + nShown, total)
    }

    /// Both versions of every differing passage in a conflict, each
    /// widened to its line and centered on what differs. The other side
    /// is walked in step with the current side: the text before the first
    /// difference is the same in both, and the gaps between differences
    /// are unchanged, so the other side's offset stays right throughout.
    /// A side that only takes words out shows its line without them.
    /// Display only: passages are cleaned for showing; no byte of either
    /// version changes.
    nonisolated static func conflictPassages(_ conflict: TurnConflict) -> [(current: String, other: String)] {
        var out: [(current: String, other: String)] = []
        var otherIndex = conflict.other.startIndex
        var previousCurrentEnd = conflict.current.startIndex
        for difference in conflict.differences {
            guard let currentRange = Range(difference.range, in: conflict.current) else { continue }
            let gap = conflict.current.distance(from: previousCurrentEnd, to: currentRange.lowerBound)
            otherIndex = conflict.other.index(otherIndex, offsetBy: gap, limitedBy: conflict.other.endIndex)
                ?? conflict.other.endIndex
            let otherEnd = conflict.other.index(otherIndex, offsetBy: difference.other.count,
                                                 limitedBy: conflict.other.endIndex) ?? conflict.other.endIndex
            let otherRange = otherIndex..<otherEnd
            out.append((
                cleanedForDisplay(centeredLine(conflict.current, currentRange)),
                cleanedForDisplay(centeredLine(conflict.other, otherRange))
            ))
            otherIndex = otherRange.upperBound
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
