import ContextStore
import Foundation

/// One change of one turn.
struct HeldKey: Hashable, Sendable {
    var turn: String
    var change: Int
}

/// What the AIs have waiting for the person, and what they just saved, for
/// every open page. Turn records are read off the main thread when a watcher
/// says one was written, when Context comes forward and after each command;
/// never for a key.
@MainActor
final class HeldTurns {
    /// A turn's saves that nobody has seen yet.
    struct Fresh: Sendable {
        var turn: AgentTurn
        var changes: Set<Int>

        func onPage(_ path: String) -> Fresh? {
            let here = turn.changes.filter { $0.path == path && changes.contains($0.id) }
            return here.isEmpty ? nil : Fresh(turn: turn, changes: Set(here.map(\.id)))
        }
    }

    struct Read: Sendable {
        /// Those with something waiting.
        var waiting: [AgentTurn] = []
        var fresh: [Fresh] = []
        /// A turn can change in another window while Undo is still visible.
        var recent: [String: AgentTurn] = [:]
        /// Notes an AI's words may be shown for. Private and missing ones aren't here.
        var open: Set<String> = []
        /// Every note some turn has touched.
        var paths: Set<String> = []
        var states: [HeldKey: AgentChange.State] = [:]
    }

    private let workspace: () -> Workspace
    private unowned let notes: OpenNotes
    private(set) var read = Read()
    /// Nil until a first read: what was saved before that isn't news.
    private var known: [HeldKey: AgentChange.State]?
    /// What was decided here since the last read.
    private var decided: [HeldKey: AgentChange.State] = [:]
    private var generation = 0
    private(set) var isReading = false
    private var readAgain = false
    /// Something was decided since the read under way began.
    private var isStale = false
    /// Opens "What the AIs changed" on a turn that needs an answer.
    var showHistory: (String) -> Void = { _ in }

    init(notes: OpenNotes, workspace: @escaping () -> Workspace) {
        self.notes = notes
        self.workspace = workspace
    }

    var isEmpty: Bool { read.waiting.isEmpty }

    /// For a file watcher; paths as `AppIndex.onFilesChanged` has them. Also a
    /// touched note counts: with its old text back, a kept change waits again.
    func hear(_ paths: [String]) {
        if paths.isEmpty || paths.contains(where: { $0.hasPrefix(".context/turns") || $0 == ".context" || read.paths.contains($0) }) { refresh() }
    }

    func refresh() {
        guard !isReading else { return readAgain = true }
        isReading = true
        generation += 1
        let mine = generation, workspace = workspace(), known = known
        // A later file notification must recheck access to a visible save
        // without announcing it again or extending its ten-second lifetime.
        let recent = Set(notes.editors.flatMap { $0.held.recentTurns })
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Self.read(workspace, known: known, recent: recent) }.value
            guard let self, generation == mine else { return }
            isReading = false
            if !isStale {
                read = result
                self.known = result.states
                decided = [:]
                notes.heldChanged(fresh: result.fresh)
            }
            if isStale || readAgain {
                (isStale, readAgain) = (false, false)
                refresh()
            }
        }
    }

    /// The vault was switched.
    func forget() {
        generation += 1
        (isReading, readAgain, isStale) = (false, false, false)
        read = Read()
        known = nil
        decided = [:]
        notes.heldChanged(fresh: [])
        refresh()
    }

    private nonisolated static func read(_ workspace: Workspace, known: [HeldKey: AgentChange.State]?, recent: Set<String>) -> Read {
        var out = Read(), sights: [String: Bool] = [:]
        func isOpen(_ path: String) -> Bool {
            if let open = sights[path] { return open }
            let open = workspace.noteSight(path) == .open
            sights[path] = open
            if open { out.open.insert(path) }
            return open
        }
        for turn in workspace.agentTurns().turns {
            if recent.contains(turn.id) { out.recent[turn.id] = turn }
            out.paths.formUnion(turn.paths)
            var fresh = Set<Int>()
            for change in turn.changes {
                let key = HeldKey(turn: turn.id, change: change.id)
                out.states[key] = change.state
                if change.state == .waiting || (change.state == .kept && recent.contains(turn.id)) { _ = isOpen(change.path) }
                if change.state == .kept, let known, known[key] == nil, isOpen(change.path) { fresh.insert(change.id) }
            }
            if !turn.waiting.isEmpty { out.waiting.append(turn) }
            if !fresh.isEmpty { out.fresh.append(Fresh(turn: turn, changes: fresh)) }
        }
        return out
    }

    /// Still waiting as far as is known here.
    func isWaiting(_ key: HeldKey) -> Bool { decided[key] == nil }

    func turn(_ id: String) -> AgentTurn? { read.waiting.first { $0.id == id } }

    /// What the turn has waiting in other notes that may be shown.
    func waiting(in turn: String, outside path: String?) -> [AgentChange] {
        (self.turn(turn)?.waiting ?? []).filter { $0.path != path && read.open.contains($0.path) && isWaiting(HeldKey(turn: turn, change: $0.id)) }
    }

    // MARK: - Commands

    struct Outcome {
        var line = ""
        /// It went as pressed, and the page shows it.
        var isPlain = false
        var needsChoice = false
        var canRetry = false
    }

    /// Decides, with exactly what was on screen. Keeping is one step on the
    /// page's ⌘Z; nothing else is.
    func run(_ command: TurnCommand, on turn: AgentTurn) -> Outcome {
        var seen: [Int: AgentChange.State] = [:]
        for change in turn.changes { seen[change.id] = decided[HeldKey(turn: turn.id, change: change.id)] ?? change.state }
        var isKeep = false, ids: Set<Int> = []
        var result = Outcome()
        switch command {
        case .keep(_, let some): (isKeep, ids) = (true, some ?? [])
        case .drop(_, let some): ids = some ?? []
        case .undo, .redo, .settle: break
        }
        notes.beforeChange()
        do {
            guard case .turn(let report) = try workspace().apply(.turn(command, seen: seen), patience: .milliseconds(200)) else { return result }
            for note in report.notes {
                switch note.outcome {
                case .saved, .unchanged:
                    for change in turn.changes where change.path == note.path && ids.contains(change.id) {
                        decided[HeldKey(turn: turn.id, change: change.id)] = isKeep ? .kept : .dropped
                    }
                default: break
                }
            }
            result.line = AIHistoryModel.resultLine(command, report)
            result.needsChoice = !report.conflicts.isEmpty
            result.isPlain = report.notes.allSatisfy { note in
                switch note.outcome {
                case .saved, .unchanged: true
                default: false
                }
            }
        } catch {
            switch error {
            case AgentEditError.busy, AgentEditError.somethingNew: result.canRetry = true
            default: break
            }
            result.line = AIHistoryModel.refusalLine(error)
        }
        isStale = isReading
        notes.afterChange(asStep: isKeep)
        refresh()
        return result
    }
}
