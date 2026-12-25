import Foundation

/// One step to take back: the shapes this person changed, before and after.
struct HistoryEntry {
    struct Change {
        /// How the shape was before the step. For a new shape: deleted.
        var was: CanvasElement
        /// How the step left it.
        var left: CanvasElement
    }
    var changes: [Change] = []
    /// How much had been taken in from others when the step was made.
    var joins: Int
}

/// Undo is only ever about this person's own changes. A shape somebody else
/// changed since is left as they made it, and so is one that they have hung
/// something on, when taking the step back would move or remove it from under
/// their arrow or label. Pictures stay in the file, because a copy of the board
/// somewhere may still show them.
extension BoardEditor {
    @discardableResult
    public func undo() -> EditOutcome { step(from: \.undoStack, to: \.redoStack) }

    @discardableResult
    public func redo() -> EditOutcome { step(from: \.redoStack, to: \.undoStack) }

    private func step(from: ReferenceWritableKeyPath<BoardEditor, [HistoryEntry]>,
                      to other: ReferenceWritableKeyPath<BoardEditor, [HistoryEntry]>) -> EditOutcome {
        guard !isInteracting, typing == nil else { return EditOutcome() }
        // A step with nothing left to take back is passed over.
        while let entry = self[keyPath: from].popLast() {
            let changes = revertible(entry)
            let before = Dictionary(changes.keys.compactMap { id in scene[id].map { (id, $0) } }) { first, _ in first }
            var outcome = commit(changes, recorded: false)
            if outcome.refusal != nil { return outcome }
            if outcome.changedIDs.isEmpty { continue }
            let after = scene
            self[keyPath: other].append(HistoryEntry(
                changes: entry.changes.compactMap { change in
                    guard let was = before[change.left.id], let left = after[change.left.id] else { return nil }
                    return .init(was: was, left: left)
                }, joins: joins))
            outcome.selectionChanged = true
            return outcome
        }
        return EditOutcome()
    }

    private func revertible(_ entry: HistoryEntry) -> [String: CanvasElement] {
        let scene = scene
        var next: [String: CanvasElement] = [:]
        for change in entry.changes {
            let id = change.left.id
            // Only its links were put right, and they follow from the rest.
            if Self.isSame(change.was, change.left, links: false), change.was.index == change.left.index { continue }
            guard let current = scene[id], lastJoined[id] ?? 0 <= entry.joins,
                  Self.isSame(current, change.left, links: false) else { continue }
            var element = change.was
            element.boundElements = current.boundElements
            let isPlaceMine = current.index == change.left.index && lastReordered[id] ?? 0 <= entry.joins
            if change.was.index == change.left.index || !isPlaceMine { element.index = current.index }
            next[id] = element
        }
        func lives(_ id: String) -> Bool { (next[id] ?? scene[id]).map { !$0.isDeleted } ?? false }

        let mine = Set(entry.changes.map(\.left.id))
        var isSettled = false
        while !isSettled {
            isSettled = true
            for (id, element) in next {
                guard let current = scene[id] else { continue }
                let leaves = element.isDeleted && !current.isDeleted
                guard leaves || !BoardGeometry.isSamePlace(element, current) else { continue }
                let dependents = Set((scene.hanging[id] ?? []) + (scene.framed[id] ?? [])).filter { other in
                    lives(other) && next[other].map { !$0.anchors.contains(id) && $0.frameId != id } != true
                }
                let isHeld = dependents.contains { other in
                    if leaves { return true }
                    return next[other] == nil && (mine.contains(other) || lastJoined[other] ?? 0 > entry.joins)
                }
                if isHeld {
                    next[id] = nil
                    isSettled = false
                }
            }
        }
        // What a shape was hung on may be gone by now.
        for (id, element) in next where !element.isDeleted {
            var element = element
            if let frame = element.frameId, scene[frame] != nil, !lives(frame) { element.frameId = nil }
            if case .text(var text) = element, let container = text.containerId {
                let holdsAnother = scene.labels[container].map { $0 != id && lives($0) } ?? false
                if !lives(container) || holdsAnother { text.containerId = nil }
                element = .text(text)
            }
            if case .arrow(var arrow) = element {
                if let target = arrow.startBinding?.elementId, scene[target] != nil, !lives(target) { arrow.startBinding = nil }
                if let target = arrow.endBinding?.elementId, scene[target] != nil, !lives(target) { arrow.endBinding = nil }
                element = .arrow(arrow)
            }
            next[id] = element
        }
        return next
    }

    // MARK: - Taking in somebody else's changes

    /// Joins this board with another copy of it: the newest file on disk, or
    /// what somebody else sent. The other copy is the base, so everything in it
    /// that is not a shape stays as it is there. A running gesture or an open
    /// text goes on. When it throws, nothing has changed.
    ///
    /// A shape goes only when one copy marks it as deleted and the other has not
    /// changed it after that; one that is merely missing from a copy was never
    /// deleted by a person, and stays.
    @discardableResult
    public func applyRemote(data: Data) throws -> EditOutcome {
        let other = try BoardFile(data)
        var next = other
        try next.join(file)
        settleDeletions(in: &next, from: other)

        let before = scene
        file = next
        joins += 1
        unreadable = Set(next.unreadableShapes)
        boardChanged()
        var outcome = EditOutcome()
        var changes: [String: CanvasElement] = [:]
        for element in file.board.elements {
            if let old = before[element.id], old == element { continue }
            changes[element.id] = element
            // What it hung on before may still list it.
            for anchor in before[element.id]?.anchors ?? [] { changes[anchor] = scene[anchor] }
            let isMoved = before[element.id]?.index != element.index
            let isChanged = before[element.id].map { !Self.isSame($0, element, links: false) } ?? true
            if isMoved { lastReordered[element.id] = joins }
            if isChanged { lastJoined[element.id] = joins }
            guard isMoved || isChanged else { continue }
            outcome.changedIDs.append(element.id)
        }
        // When both hung something on one shape, only one list of links won.
        _ = apply(changes, recorded: false)
        rebaseGesture()
        pruneSelection()
        return outcome
    }

    /// Versions count changes, so they do not say which of a deletion and a
    /// change came last. Both sides find the same result, down to its version.
    private func settleDeletions(in next: inout BoardFile, from other: BoardFile) {
        let theirs = Dictionary(other.board.elements.map { ($0.id, $0) }) { first, _ in first }
        let unclear = unreadable.union(other.unreadableShapes)
        var gone: Set<String> = []
        for position in next.board.elements.indices {
            let winner = next.board.elements[position]
            guard let mine = scene[winner.id], let its = theirs[winner.id], mine.isDeleted != its.isDeleted,
                  mine.kind != .unknown, its.kind != .unknown, !unclear.contains(winner.id) else { continue }
            let loser = winner.isDeleted == mine.isDeleted ? its : mine
            guard loser.updated > winner.updated else {
                if winner.isDeleted { gone.insert(winner.id) }
                continue
            }
            var element = loser
            element.version = winner.version &+ 1
            element.index = winner.index
            next.board.elements[position] = element
            if element.isDeleted { gone.insert(element.id) }
        }
        // A label whose shape is gone stays as a text of its own.
        for position in next.board.elements.indices {
            guard case .text(var text) = next.board.elements[position], !text.isDeleted, !unclear.contains(text.id),
                  let container = text.containerId, gone.contains(container) else { continue }
            text.version &+= 1
            text.containerId = nil
            next.board.elements[position] = .text(text)
        }
    }
}
