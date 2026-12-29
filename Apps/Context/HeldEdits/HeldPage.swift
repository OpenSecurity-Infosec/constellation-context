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
    /// Where what it adds is from, sentence by sentence. Such a change only adds
    /// a line below one of the person's (`isFillIn`).
    var from: [AgentSource] = []
    /// The words the AI named. Once the person edits any of them the change is
    /// out of date.
    var whole: NSRange
    /// Those of them that would go. Empty when it only adds something, which can
    /// be behind words the person has added to the line since.
    var old: NSRange
    var oldText: String
    /// What would come right after `old`.
    var new: String
    /// The words of `whole`, when all it does is add lines below their line. It
    /// stays for as long as they stand there (`Workspace.places`). Nil for every
    /// other change.
    private(set) var line: String?

    /// It leaves the line as it is and adds one below it, with where that is
    /// from.
    var isFillIn: Bool { !from.isEmpty && old.length == 0 && new.hasPrefix("\n") }

    /// Only what differs, by whole words, and from the first difference to the
    /// last in one piece, so that it reads.
    init(_ mark: AgentMark, agent: String, in text: NSString) {
        key = HeldKey(turn: mark.turn, change: mark.change)
        self.agent = agent
        why = CleanText.line(mark.why, limit: 240)
        from = mark.from
        let whole = mark.range
        self.whole = mark.named
        let find = text.substring(with: whole), replace = LineEndings.plain(mark.replacement)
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
        if old.length == 0, new.hasPrefix("\n"), old.location >= NSMaxRange(self.whole), old.location == text.length || text.character(at: old.location) == 0x0A {
            line = text.substring(with: self.whole)
        }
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
        /// The notes they are in.
        var notes: Int
        /// This page isn't one of them, or shows only a part, so they are
        /// decided where they show.
        var isElsewhere = false
        /// The AI is at it still, so there is a Stop.
        var isWriting = false
        /// All it would do is add lines below the person's, on this page.
        var isFillIn = false
    }

    /// An AI that is at it still, and that no other pill is about.
    struct Writer: Equatable, Identifiable {
        var agent: String
        var id: String { agent }
    }

    /// What the row at the bottom says about the turn it is for.
    private(set) var waiting: Waiting?
    /// The AI that just saved something here.
    private(set) var savedBy: String?
    /// It is at it still.
    private(set) var savedIsWriting = false
    /// In a row of a table here, not in this note.
    private(set) var savedInRow = false
    /// Whoever else writes here, so that each of them can be stopped.
    private(set) var writers: [Writer] = []
    /// What came of a press, when the page doesn't show it.
    private(set) var said: String?
    /// How many pills `HeldRow` shows now.
    var rows: Int { [waiting != nil, savedBy != nil, said != nil].count { $0 } + writers.count }
    /// What they need at the foot of the page.
    var room: CGFloat { HeldRow.room(rows, isPlain: waiting.map(HeldRow.isPlain) == true) }
    /// Told each time the row is worked out, for what lies above it.
    @ObservationIgnored var rowsChanged: (() -> Void)?

    @ObservationIgnored private unowned let editor: OpenEditor
    @ObservationIgnored private var placed: [HeldMark] = []
    /// Lines that were to go below one that the person has changed or taken
    /// out since. The page shows nothing of them, so they go with the rest of
    /// their turn.
    @ObservationIgnored private var outdated: Set<HeldKey> = []
    /// The change the keys are on.
    @ObservationIgnored private(set) var chosen: HeldKey?
    @ObservationIgnored private var path: String?
    /// The turn the row at the bottom is for.
    @ObservationIgnored private var rowTurn: String?
    /// Changes to other notes that a table here shows.
    @ObservationIgnored private var inTables = HeldShown()
    /// The turns that had to do with a row of those tables. The AI may be at the
    /// next note, or the row gone from its table.
    @ObservationIgnored private var tableTurns: Set<String> = []
    @ObservationIgnored private var saved: [HeldTurns.Fresh] = []
    /// Saves in notes that no table here had when the page looked. One may get
    /// such a row a moment later, and then the save is said after all.
    @ObservationIgnored private(set) var missed: [(save: HeldTurns.Fresh, until: Date)] = []
    /// Until the detached lookup finishes, an incoming save may belong to
    /// another page. A press always acts on the turn the row actually showed.
    @ObservationIgnored private var shownSave: HeldTurns.Fresh?
    var recentTurns: [String] { (saved + missed.map(\.save)).map(\.turn.id) }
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

    /// The last change of each turn here: where the AI's name goes.
    func newest(_ marks: [HeldMark]) -> Set<HeldKey> {
        // Lines that are filled in have the row at the bottom to say whose
        // they are.
        Set(Dictionary(grouping: marks.filter { !$0.isFillIn }.map(\.key), by: \.turn).values.compactMap { $0.max { $0.change < $1.change } })
    }

    /// Whether the AI is writing, and this is the last it wrote anywhere.
    func isAtCaret(_ key: HeldKey) -> Bool {
        turns.isWriting(key.turn) && turns.turn(key.turn)?.changes.map(\.id).max() == key.change
    }

    /// The AI whose saves are marked, when they are all of one.
    var savedAgent: String? {
        let names = Set(saved.map { HeldAgent.name($0.turn) })
        return names.count == 1 ? names.first : nil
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
        missed = []
        shownSave = nil
        said = nil
        path = nil
        tableTurns = []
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
            // One that is new since the last read is as that read had it.
            let turn = turns.read.recent[prior.turn.id] ?? prior.turn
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
        var outdated: Set<HeldKey> = []
        var answers: [HeldTurns.Fresh] = []
        var saved: [NSRange] = []
        /// The notes in rows here that something was saved in.
        var rows: Set<String> = []
    }

    private func look() {
        cancelLook?()
        cancelLook = nil
        generation += 1
        let mine = generation, waiting = turns.read.waiting, unfinished = turns.read.unfinished, open = turns.read.open, saved = saved
        guard let note = editor.note, let url = editor.notes.url(of: note), !waiting.isEmpty || !unfinished.isEmpty || !saved.isEmpty else {
            isLooking = false
            shownSave = nil
            path = nil
            outdated = []
            return show([], saved: [])
        }
        isLooking = true
        let text = editor.text, workspace = editor.notes.workspace(), rows = saved.isEmpty ? [] : inRows
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { Self.find(workspace, url, text, waiting, open, saved, rows) }.value
            guard let self, generation == mine else { return }
            guard TextEdit.same(text, editor.text) else { return textChanged() }
            isLooking = false
            path = found.path
            outdated = found.outdated
            let here = found.rows.union([found.path].compactMap(\.self))
            // Not one in a row that was here: that note is private by now.
            if path != nil {
                let until = timing.now().addingTimeInterval(Self.savedTime)
                missed += self.saved.filter { $0.on(here) == nil && rows.isDisjoint(with: $0.paths) }.map { ($0, until) }
            }
            // A later save in another note, even in this same turn, must
            // never extend the time for an earlier save on this page.
            self.saved = found.answers
            shownSave = self.saved.first
            show(found.marks.filter { self.turns.isWaiting($0.key) }, saved: self.saved.isEmpty ? [] : found.saved)
            // The rows may have come during the look.
            sayMissed()
        }
    }

    private nonisolated static func find(
        _ workspace: Workspace, _ url: URL, _ text: String, _ waiting: [AgentTurn], _ open: Set<String>, _ saved: [HeldTurns.Fresh], _ rows: Set<String>
    ) -> Found {
        // A page no turn names can have a table of notes that some do.
        guard let path = workspace.turnPath(of: url), open.contains(path) || workspace.noteSight(path) == .open, !NotePrivacy.isPrivate(text: text) else { return Found() }
        let here = waiting.filter { $0.paths.contains(path) }
        // Here is this note, and the notes in rows of its tables.
        let rows = rows.intersection(saved.flatMap(\.paths)).filter { workspace.noteSight($0) == .open }
        let answers = saved.compactMap { $0.on(rows.union([path])) }.sorted {
            ($0.turn.lastSave(of: $0.changes), $0.turn.id) > ($1.turn.lastSave(of: $1.changes), $1.turn.id)
        }
        let names = Dictionary(here.map { ($0.id, HeldAgent.name($0)) }) { first, _ in first }
        let page = text as NSString, all = here.isEmpty ? [] : Workspace.agentMarks(for: path, in: text, turns: here)
        return Found(
            path: path,
            marks: all.filter { !$0.isConflicted }.map { shown($0, workspace) }.map { HeldMark($0, agent: names[$0.turn] ?? "", in: page) },
            outdated: Set(all.filter { $0.isConflicted && !$0.from.isEmpty }.map { HeldKey(turn: $0.turn, change: $0.change) }),
            answers: answers,
            saved: answers.flatMap { Workspace.savedMarks(of: $0.changes, for: path, in: text, turn: $0.turn) },
            rows: rows)
    }

    /// Without the words of another note that has been hidden since.
    private nonisolated static func shown(_ mark: AgentMark, _ workspace: Workspace) -> AgentMark {
        var mark = mark
        for i in mark.from.indices {
            guard let note = mark.from[i].note else { continue }
            // One that was moved can't be asked whether it is still open.
            switch workspace.noteSight(note) {
            case .open: continue
            case .hidden: mark.from[i].title = "A note that is hidden now"
            case .gone: mark.from[i].title = "A note that was moved, renamed or deleted since"
            }
            mark.from[i].words = ""
        }
        return mark
    }

    private func show(_ marks: [HeldMark], saved: [NSRange]) {
        placed = marks
        if let chosen, !marks.contains(where: { $0.key == chosen }) { self.chosen = nil }
        inTables = shownInTables()
        // First the row, because room for it can move the page.
        updateRow(marks)
        editor.view?.showHeld(marks, saved: saved, chosen: chosen)
    }

    /// A table came, or has other rows now.
    func tablesChanged() {
        sayMissed()
        guard !turns.isEmpty || !inTables.isEmpty else { return }
        let known = tableTurns, now = shownInTables()
        guard now != inTables || tableTurns != known else { return }
        inTables = now
        updateRow(marks)
    }

    /// A table here has a row now for something that was saved a moment ago.
    private func sayMissed() {
        guard !missed.isEmpty else { return }
        let rows = inRows, now = timing.now()
        // A later save of the same turn stands for this one too.
        missed.removeAll { old in old.until <= now || saved.contains { $0.turn.id == old.save.turn.id } }
        let late = missed.filter { !rows.isDisjoint(with: $0.save.paths) }
        guard !late.isEmpty else { return }
        missed.removeAll { !rows.isDisjoint(with: $0.save.paths) }
        turnsChanged(fresh: late.map(\.save))
    }

    private func shownInTables() -> HeldShown {
        // Nothing of an AI shows on a note it may not see.
        let cells = path == nil ? [] : turns.cells
        var shown = HeldShown()
        for part in followers {
            let next = part.follow(cells, on: self)
            shown.full.formUnion(next.full)
            shown.partly.formUnion(next.partly)
        }
        shown.partly.subtract(shown.full)
        if path != nil { tableTurns.formUnion(turns.writing(at: inRows.intersection(turns.read.open)).map(\.id)) }
        return shown
    }

    /// The notes in the rows of tables here.
    private var inRows: Set<String> { Set(followers.flatMap(\.paths)) }

    private var followers: [any HeldFollower] { (editor.view?.extensions ?? []).compactMap { $0 as? any HeldFollower } }

    private func updateRow(_ marks: [HeldMark]) {
        var next: Waiting?
        func inOrder(_ keys: Set<HeldKey>) -> [HeldKey] { keys.sorted { ($0.turn, $0.change) < ($1.turn, $1.change) } }
        let writing = path.map { turns.writing(at: [$0], or: tableTurns) } ?? [], atIt = writing.map(HeldAgent.name), here = marks.map(\.key) + inOrder(inTables.full), partly = inOrder(inTables.partly)
        // What can be decided here first, and of that what is still being
        // written. An AI that writes and has nothing here has its own pill.
        rowTurn = chosen?.turn ?? [here, partly].lazy.compactMap { keys in (keys.first { self.turns.isWriting($0.turn) } ?? keys.first)?.turn }.first ?? writing.first?.id
        if let id = rowTurn, let turn = turns.turn(id) {
            let own = marks.count { $0.key.turn == id }, others = turns.waiting(in: id, outside: path)
            let isHere = own > 0 || inTables.full.contains { $0.turn == id }
            let otherNotes = Set(others.filter { !inTables.full.contains(HeldKey(turn: id, change: $0.id)) }.map(\.path)).count
            let agent = HeldAgent.name(turn)
            next = Waiting(
                agent: agent, changes: own + others.count, notes: (isHere ? 1 : 0) + otherNotes,
                isElsewhere: !isHere && !others.isEmpty, isWriting: atIt.contains(agent),
                isFillIn: own > 0 && others.isEmpty && marks.allSatisfy { $0.key.turn != id || $0.isFillIn })
        }
        if next?.changes == 0, next?.isWriting == false { next = nil }
        let last = path == nil ? nil : shownSave, by = last.map { HeldAgent.name($0.turn) }
        // One Stop for each AI, for all it is at here: on the row about its
        // changes, or on the one about what it saved, or on one of its own.
        if next?.changes == 0, next?.agent == by { next = nil }
        if waiting != next { waiting = next }
        if savedBy != by { savedBy = by }
        let isInRow = last.map { $0.on([path ?? ""]) == nil } ?? false
        if savedInRow != isInRow { savedInRow = isInRow }
        let isAtIt = by.map { atIt.contains($0) && $0 != next?.agent } ?? false
        if savedIsWriting != isAtIt { savedIsWriting = isAtIt }
        var rest: [Writer] = []
        for agent in atIt where agent != next?.agent && agent != by && !rest.contains(where: { $0.agent == agent }) { rest.append(Writer(agent: agent)) }
        if writers != rest { writers = rest }
        let room = room
        // What lies on the page makes way for the pills (`NoteTableExtension`).
        if let view = editor.view, view.enclosingScrollView?.contentInsets.bottom != room { view.needsLayout = true }
        editor.view?.leaveRoom(below: room)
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

    /// A click on it does so, or the keys.
    func choose(_ key: HeldKey?) {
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
        guard let id = key?.turn ?? chosen?.turn ?? rowTurn, let turn = turns.turn(id), key != nil || waiting?.isElsewhere != true else { return }
        // Only what is shown is decided: not what has gone out of date, and
        // nothing in a private note.
        let ids = key.map { [$0.change] } ?? Set(marks.filter { $0.key.turn == id }.map(\.key.change) + turns.waiting(in: id, outside: path).map(\.id))
        guard !ids.isEmpty else { return }
        // When all of the turn is decided, what no longer fits its line is not
        // to wait on where nobody sees it.
        let old = key == nil && !isLooking ? outdated.filter { $0.turn == id && turns.isWaiting($0) } : []
        let here = keep ? Set(turn.changes.filter { ids.contains($0.id) && $0.path == path }.map { HeldKey(turn: id, change: $0.id) }) : []
        let outcome = keeping(here) { turns.run(keep ? .keep(turn: id, changes: ids) : .drop(turn: id, changes: ids), on: turn) }
        if keep, outcome.isPlain {
            let keys = Set(ids.map { HeldKey(turn: id, change: $0) })
            for part in followers {
                part.kept(keys) { [weak turns] shown in
                    // With whatever else was kept in the same notes.
                    let paths = Set(turn.changes.filter { shown.contains(HeldKey(turn: id, change: $0.id)) }.map(\.path))
                    try turns?.unkeep(Set(turn.changes.filter { ids.contains($0.id) && paths.contains($0.path) }.map(\.id)), of: id)
                }
            }
        }
        if outcome.isPlain, !old.isEmpty { _ = turns.run(.drop(turn: id, changes: Set(old.map(\.change))), on: turn) }
        finish(outcome, turn: id)
    }

    /// ⌘Z took this keep off the page, so its changes wait again. Where the
    /// note is no longer as it was before, they stay as they are.
    func tookBack(_ kept: Set<HeldKey>) {
        guard let turn = kept.first?.turn else { return }
        try? turns.unkeep(Set(kept.map(\.change)), of: turn)
    }

    /// ⇧⌘Z after that. False when the change was thrown away since.
    func keepAgain(_ kept: Set<HeldKey>) -> Bool {
        guard let turn = kept.first?.turn else { return true }
        return keeping(kept) { turns.keepAgain(Set(kept.map(\.change)), of: turn) }
    }

    /// Every window this note is open in gets a step of its own for the keep,
    /// and ⌘Z in any of them has to know what it was.
    private func keeping<Result>(_ kept: Set<HeldKey>, _ body: () -> Result) -> Result {
        let views = editor.notes.editors.filter { $0.note == editor.note }.compactMap(\.view)
        for view in views { view.keeping = kept }
        defer { for view in views { view.keeping = [] } }
        return body()
    }

    /// Leads to what the row counts and this page doesn't show.
    func showElsewhere() {
        if let rowTurn { turns.showHistory(rowTurn) }
    }

    /// Lets the AI change nothing more in all it is at here. What it has done
    /// stays, to keep or undo. Without a name, the AI of the row.
    func stop(_ agent: String? = nil) {
        guard let path, let agent = agent ?? waiting?.agent ?? savedBy else { return }
        let results = turns.writing(at: [path], or: tableTurns).filter { HeldAgent.name($0) == agent }.map { (turn: $0.id, outcome: turns.stop($0)) }
        // One that couldn't be stopped is what there is to say.
        if let result = results.first(where: { !$0.outcome.isPlain }) ?? results.first { finish(result.outcome, turn: result.turn) }
    }

    /// Stops the AI that just saved something here.
    func stopSaved() { stop(savedBy) }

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
