import Foundation

/// This board joined with another copy of it, worked out from a snapshot.
///
/// For a large board this takes a good part of a second, so it is made away
/// from the main thread. `BoardEditor.take` then puts it in place, if the
/// person has not changed the board since the snapshot.
public struct BoardJoin: Sendable {
    /// The board at one moment, for `BoardJoin.init`.
    public struct Snapshot: Sendable {
        let file: BoardFile
        let scene: BoardScene
        let unreadable: Set<String>
        let revision: Int
        let time: Int
        /// The nonces of the links that are put right are made from this one.
        let nonce: Int
    }

    /// The shapes that are not as they were, to get ready to draw them.
    public private(set) var newShapes: [CanvasElement] = []
    let revision: Int
    let file: BoardFile
    let scene: BoardScene
    let unreadable: Set<String>
    /// Ids of shapes that the other copy changed, and of those it moved up or
    /// down.
    private(set) var changed: [String] = []
    private(set) var reordered: [String] = []
    private(set) var outcome = EditOutcome()

    /// The other copy is the base, so everything in it that is not a shape stays
    /// as it is there.
    ///
    /// A shape goes only when one copy marks it as deleted and the other has not
    /// changed it after that; one that is merely missing from a copy was never
    /// deleted by a person, and stays.
    public init(_ mine: Snapshot, with other: BoardFile) throws {
        var next = other
        try next.join(mine.file)
        Self.settleDeletions(in: &next, mine: mine, other: other)
        revision = mine.revision
        unreadable = Set(next.unreadableShapes)

        let before = mine.scene
        let joined = BoardScene(next.board.elements, unreadable: unreadable)
        var changes: [String: CanvasElement] = [:]
        for element in next.board.elements {
            let old = before[element.id]
            if old == element { continue }
            changes[element.id] = element
            // What it hung on before may still list it.
            for anchor in old?.anchors ?? [] { changes[anchor] = joined[anchor] }
            let isMoved = old?.index != element.index
            let isChanged = old.map { !BoardEditor.isSame($0, element, links: false) } ?? true
            if isMoved { reordered.append(element.id) }
            if isChanged { changed.append(element.id) }
            if isMoved || isChanged { outcome.changedIDs.append(element.id) }
        }
        // When both hung something on one shape, only one list of links won.
        let isRelinked = BoardEditor.putRight(&changes, in: joined, unreadable: unreadable)
        guard isRelinked else {
            (file, scene) = (next, joined)
            newShapes = outcome.changedIDs.compactMap { joined[$0] }
            return
        }
        var nonces = SplitMix(state: UInt64(bitPattern: Int64(mine.nonce)))
        for position in next.board.elements.indices {
            let old = next.board.elements[position]
            guard var element = changes[old.id] else { continue }
            element.version = old.version &+ 1
            element.versionNonce = Int(nonces.next() % 1_000_000_001)
            element.updated = mine.time
            next.board.elements[position] = element
        }
        (file, scene) = (next, BoardScene(next.board.elements, unreadable: unreadable))
        newShapes = Set(changes.keys).union(outcome.changedIDs).compactMap { scene[$0] }
    }

    private struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Versions count changes, so they do not say which of a deletion and a
    /// change came last. Both sides find the same result, down to its version.
    private static func settleDeletions(in next: inout BoardFile, mine snapshot: Snapshot, other: BoardFile) {
        let theirs = Dictionary(other.board.elements.map { ($0.id, $0) }) { first, _ in first }
        let unclear = snapshot.unreadable.union(other.unreadableShapes)
        var gone: Set<String> = []
        for position in next.board.elements.indices {
            let winner = next.board.elements[position]
            guard let mine = snapshot.scene[winner.id], let its = theirs[winner.id], mine.isDeleted != its.isDeleted,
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

/// Another copy of a board, to join with away from the main thread. It is also
/// let go of there.
public actor BoardJoiner {
    private var other: BoardFile?

    public init() {}

    public func read(_ data: Data) throws { other = try BoardFile(data) }
    /// Nil before anything was read.
    public func join(_ mine: BoardJoin.Snapshot) throws -> BoardJoin? { try other.map { try BoardJoin(mine, with: $0) } }
    public func letGo() { other = nil }
}

extension BoardEditor {
    /// The board as it is now, without a running gesture or an open text.
    public func snapshot() -> BoardJoin.Snapshot {
        .init(file: file, scene: scene, unreadable: unreadable, revision: revision, time: now(), nonce: makeNonce())
    }

    /// Puts a finished join in place. Nil, and nothing has changed, when the
    /// board is no longer the one in the snapshot: then join again. A running
    /// gesture or an open text goes on.
    public func take(_ join: BoardJoin) -> EditOutcome? {
        guard join.revision == revision else { return nil }
        replaceBoard(join.file, scene: join.scene)
        unreadable = join.unreadable
        joins += 1
        for id in join.reordered { lastReordered[id] = joins }
        for id in join.changed { lastJoined[id] = joins }
        rebaseGesture()
        pruneSelection()
        return join.outcome
    }

    /// All of a join at once, on this thread. For small boards, and for tests.
    /// When it throws, nothing has changed.
    @discardableResult
    public func applyRemote(data: Data) throws -> EditOutcome {
        take(try BoardJoin(snapshot(), with: BoardFile(data))) ?? EditOutcome()
    }
}
