import AppKit
import ContextStore
import ContextVault
import Observation

/// A change an AI would like to make, placed on the page. Ranges are UTF-16,
/// in the text without what an input method is composing.
struct HeldMark: Equatable, Sendable {
    var key: HeldKey
    var agent: String
    var why: String
    /// The words the AI named. Once the person edits any of them the change is
    /// out of date.
    var whole: NSRange
    /// Those of them that would go; may be empty.
    var old: NSRange
    var oldText: String
    /// What would come right after `old`.
    var new: String

    /// Only what differs, by whole words, and from the first difference to the
    /// last in one piece, so that it reads.
    init(_ mark: AgentMark, agent: String, in text: NSString) {
        key = HeldKey(turn: mark.turn, change: mark.change)
        self.agent = agent
        why = CleanText.line(mark.why, limit: 240)
        whole = mark.range
        let find = text.substring(with: mark.range), replace = LineEndings.plain(mark.replacement)
        (old, oldText, new) = (whole, find, replace)
        let edit = TextEdit.between(find, replace, wholeWords: true)
        guard let part = edit.whole(in: replace as NSString) else { return }
        var place = NSRange(location: whole.location + part.range.location, length: part.range.length)
        var words = part.replacement
        if place.length == 0, words.hasSuffix("\n"), !words.hasPrefix("\n") {
            // A line that comes in above another one belongs to the end of the
            // line before it. Without one, both lines are shown.
            guard place.location > whole.location, text.character(at: place.location - 1) == 0x0A else { return }
            place.location -= 1
            words = "\n" + words.dropLast()
        }
        if place.length > 0, words.contains("\n") {
            // Lines are easier to read whole than from the middle of one.
            let start = text.lineRange(for: NSRange(location: place.location, length: 0)).location, end = NSMaxRange(text.lineRange(for: place))
            let wider = NSIntersectionRange(NSRange(location: start, length: end - start), whole)
            words = text.substring(with: NSRange(location: wider.location, length: place.location - wider.location)) + words
                + text.substring(with: NSRange(location: NSMaxRange(place), length: NSMaxRange(wider) - NSMaxRange(place)))
            place = wider
        }
        old = place
        oldText = text.substring(with: place)
        new = words
    }
}

/// What the AIs would change on one page, and the person's answers. The page
/// may be a text view, which shows the changes where they belong
/// (`EditorHeld`), or just text to read.
///
/// Nothing of it is ever in the page's text. `HeldTurns` says what is waiting,
/// `Workspace.agentMarks` where that is in the text as it is now, worked out
/// off the main thread when typing pauses.
@MainActor @Observable
final class HeldPage {
    struct Waiting: Equatable {
        var agent: String
        var changes: Int
        var notes: Int
    }

    /// What the row at the bottom says about the turn it is for.
    private(set) var waiting: Waiting?
    /// The AI that just saved something here.
    private(set) var savedBy: String?
    /// What came of a press, when the page doesn't show it.
    private(set) var said: String?
    /// How many pills `HeldRow` shows now.
    var rows: Int { [waiting != nil, savedBy != nil, said != nil].count { $0 } }
    /// Told each time the row is worked out, for what lies above it.
    @ObservationIgnored var rowsChanged: (() -> Void)?

    @ObservationIgnored private unowned let editor: OpenEditor
    @ObservationIgnored private var placed: [HeldMark] = []
    /// The change the keys are on.
    @ObservationIgnored private(set) var chosen: HeldKey?
    @ObservationIgnored private var path: String?
    @ObservationIgnored private var saved: [HeldTurns.Fresh] = []
    /// Until the detached lookup finishes, an incoming save may belong to
    /// another page. A press always acts on the turn the row actually showed.
    @ObservationIgnored private var shownSave: HeldTurns.Fresh?
    var recentTurns: [String] { saved.map(\.turn.id) }
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var cancelLook: (() -> Void)?
    @ObservationIgnored private var deadlines: [HeldKey: Date] = [:]
    @ObservationIgnored private var cancelSaved: (() -> Void)?
    @ObservationIgnored private var cancelSaid: (() -> Void)?
    /// Being worked out, or soon to be.
    @ObservationIgnored private(set) var isLooking = false
    /// Typing hasn't paused long enough yet.
    var waitsForPause: Bool { cancelLook != nil }

    /// Long enough to see it and press Undo.
    static let savedTime: TimeInterval = 10

    init(_ editor: OpenEditor) { self.editor = editor }

    /// The editor this page belongs to, for what lies over the page.
    var openEditor: OpenEditor { editor }

    private var turns: HeldTurns { editor.notes.held }
    private var timing: Timing { editor.notes.timing }

    /// The changes on the page. While it is being typed on, the text view knows
    /// best which are still there.
    var marks: [HeldMark] {
        guard let view = editor.view else { return placed }
        return view.held?.marks ?? []
    }

    // MARK: - Following

    func attached(_ view: ContextTextView) {
        view.heldPage = self
        noteChanged()
    }

    /// Another note, or this one under another name.
    func noteChanged() {
        cancelSaved?()
        cancelSaved = nil
        deadlines = [:]
        cancelSaid?()
        cancelSaid = nil
        saved = []
        shownSave = nil
        said = nil
        path = nil
        show([], saved: [])
        look()
    }

    /// Called on every key, so with nothing held it does nothing.
    func textChanged(byHand: Bool = false) {
        guard !turns.isEmpty || !saved.isEmpty || isLooking else { return }
        if byHand { choose(nil) }
        cancelLook?()
        generation += 1
        isLooking = true
        cancelLook = timing.after(0.3) { [weak self] in self?.look() }
    }

    func turnsChanged(fresh: [HeldTurns.Fresh]) {
        // Keep the complete current snapshot for the store's seen-state check,
        // even when only a different note in this turn has changed.
        saved = saved.compactMap { prior in
            guard let turn = turns.read.recent[prior.turn.id] else { return nil }
            let kept = prior.changes.filter { turns.read.states[HeldKey(turn: turn.id, change: $0)] == .kept }
            return kept.isEmpty ? nil : HeldTurns.Fresh(turn: turn, changes: kept)
        }
        let until = timing.now().addingTimeInterval(Self.savedTime)
        for var next in fresh {
            for id in next.changes { deadlines[HeldKey(turn: next.turn.id, change: id)] = until }
            if let i = saved.firstIndex(where: { $0.turn.id == next.turn.id }) { next.changes.formUnion(saved.remove(at: i).changes) }
            saved.append(next)
        }
        scheduleExpiry()
        look()
    }

    private struct Found: Sendable {
        var path: String?
        var marks: [HeldMark] = []
        var answers: [HeldTurns.Fresh] = []
        var saved: [NSRange] = []
    }

    private func look() {
        cancelLook?()
        cancelLook = nil
        generation += 1
        let mine = generation, waiting = turns.read.waiting, open = turns.read.open, saved = saved
        guard let note = editor.note, let url = editor.notes.url(of: note), !waiting.isEmpty || !saved.isEmpty else {
            isLooking = false
            shownSave = nil
            return show([], saved: [])
        }
        isLooking = true
        let text = editor.text, workspace = editor.notes.workspace()
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { Self.find(workspace, url, text, waiting, open, saved) }.value
            guard let self, generation == mine else { return }
            guard TextEdit.same(text, editor.text) else { return textChanged() }
            isLooking = false
            path = found.path
            // A later save in another note, even in this same turn, must
            // never extend the time for an earlier save on this page.
            self.saved = found.answers
            shownSave = self.saved.first
            show(found.marks.filter { self.turns.isWaiting($0.key) }, saved: self.saved.isEmpty ? [] : found.saved)
        }
    }

    private nonisolated static func find(
        _ workspace: Workspace, _ url: URL, _ text: String, _ waiting: [AgentTurn], _ open: Set<String>, _ saved: [HeldTurns.Fresh]
    ) -> Found {
        guard let path = workspace.turnPath(of: url), open.contains(path), !NotePrivacy.isPrivate(text: text) else { return Found() }
        let here = waiting.filter { $0.paths.contains(path) }
        let answers = saved.compactMap { $0.onPage(path) }.sorted {
            ($0.turn.lastSave(of: $0.changes), $0.turn.id) > ($1.turn.lastSave(of: $1.changes), $1.turn.id)
        }
        let names = Dictionary(here.map { ($0.id, AIHistoryReader.agentName($0)) }) { first, _ in first }
        let page = text as NSString
        return Found(
            path: path,
            marks: here.isEmpty ? [] : Workspace.agentMarks(for: path, in: text, turns: here).filter { !$0.isConflicted }
                .map { HeldMark($0, agent: names[$0.turn] ?? "", in: page) },
            answers: answers,
            saved: answers.flatMap { Workspace.savedMarks(of: $0.changes, for: path, in: text, turn: $0.turn) })
    }

    private func show(_ marks: [HeldMark], saved: [NSRange]) {
        placed = marks
        if let chosen, !marks.contains(where: { $0.key == chosen }) { self.chosen = nil }
        // First the row, because room for it can move the page.
        updateRow(marks)
        editor.view?.showHeld(marks, saved: saved, chosen: chosen)
    }

    private func updateRow(_ marks: [HeldMark]) {
        var next: Waiting?
        if let turn = chosen?.turn ?? marks.first?.key.turn, let agent = marks.first(where: { $0.key.turn == turn })?.agent {
            let others = turns.waiting(in: turn, outside: path)
            next = Waiting(agent: agent, changes: marks.count { $0.key.turn == turn } + others.count, notes: 1 + Set(others.map(\.path)).count)
        }
        if waiting != next { waiting = next }
        let by = shownSave.map { AIHistoryReader.agentName($0.turn) }
        if savedBy != by { savedBy = by }
        editor.view?.leaveRoom(below: CGFloat(rows) * HeldRow.height)
        rowsChanged?()
    }

    private func scheduleExpiry() {
        cancelSaved?()
        cancelSaved = nil
        guard let first = deadlines.values.min() else { return }
        cancelSaved = timing.after(max(0, first.timeIntervalSince(timing.now()))) { [weak self] in
            guard let self else { return }
            let now = timing.now()
            deadlines = deadlines.filter { $0.value > now }
            for i in saved.indices {
                let turn = saved[i].turn.id
                saved[i].changes = saved[i].changes.filter { deadlines[HeldKey(turn: turn, change: $0)] != nil }
            }
            saved.removeAll { $0.changes.isEmpty }
            if let shownSave, !isCurrent(shownSave) {
                self.shownSave = nil
                show(marks, saved: [])
            }
            scheduleExpiry()
            look()
        }
    }

    private func isCurrent(_ item: HeldTurns.Fresh) -> Bool {
        let now = timing.now()
        return item.changes.contains { (deadlines[HeldKey(turn: item.turn.id, change: $0)] ?? .distantPast) > now }
    }

    // MARK: - Deciding

    /// On to the next change, or back. The caret stays where it is.
    func choose(by step: Int) {
        let marks = marks
        guard !marks.isEmpty else { return }
        let next: Int
        if let at = marks.firstIndex(where: { $0.key == chosen }) {
            next = (at + step + marks.count) % marks.count
        } else {
            let caret = editor.view?.selectedRange().location ?? 0
            next = step > 0 ? marks.firstIndex { NSMaxRange($0.old) >= caret } ?? 0 : marks.lastIndex { $0.old.location < caret } ?? marks.count - 1
        }
        choose(marks[next].key)
        editor.view?.scrollRangeToVisible(marks[next].old)
    }

    private func choose(_ key: HeldKey?) {
        guard chosen != key else { return }
        chosen = key
        editor.view?.held?.choose(key)
        updateRow(marks)
    }

    /// The change named, or else the one chosen, or else the whole turn of the
    /// row at the bottom.
    func keep(_ key: HeldKey? = nil) { decide(key ?? chosen, keep: true) }
    func undo(_ key: HeldKey? = nil) { decide(key ?? chosen, keep: false) }
    func keepTurn() { decide(nil, keep: true) }
    func undoTurn() { decide(nil, keep: false) }

    private func decide(_ key: HeldKey?, keep: Bool) {
        let marks = marks
        guard let id = key?.turn ?? chosen?.turn ?? marks.first?.key.turn, let turn = turns.turn(id) else { return }
        // Only what is shown is decided: not what has gone out of date, and
        // nothing in a private note.
        let ids = key.map { [$0.change] } ?? Set(marks.filter { $0.key.turn == id }.map(\.key.change) + turns.waiting(in: id, outside: path).map(\.id))
        guard !ids.isEmpty else { return }
        finish(turns.run(keep ? .keep(turn: id, changes: ids) : .drop(turn: id, changes: ids), on: turn), turn: id)
    }

    /// Takes back all a turn just saved, here and in other notes.
    func undoSaved() {
        guard let last = shownSave, isCurrent(last), saved.contains(where: { $0.turn.id == last.turn.id && !$0.changes.isDisjoint(with: last.changes) }) else { return }
        let outcome = turns.run(.undo(turn: last.turn.id), on: last.turn)
        if !outcome.canRetry {
            saved.removeAll { $0.turn.id == last.turn.id }
            shownSave = nil
        }
        finish(outcome, turn: last.turn.id)
    }

    private func finish(_ outcome: HeldTurns.Outcome, turn: String) {
        if !outcome.isPlain {
            said = outcome.line
            cancelSaid?()
            cancelSaid = timing.after(6) { [weak self] in
                guard let self else { return }
                said = nil
                cancelSaid = nil
                updateRow(marks)
            }
        }
        show(marks.filter { turns.isWaiting($0.key) }, saved: [])
        look()
        announce(outcome.line)
        if outcome.needsChoice { turns.showHistory(turn) }
    }

    private func announce(_ line: String) {
        guard let window = editor.view?.window, !line.isEmpty else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: line, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}
