import Foundation
import Testing
@testable import InkCore

/// A join made away from the main thread gives what the plain one gave: all at
/// once, on the board as it is when it is done.
@MainActor
struct BoardJoinSpeedTests {
    @MainActor
    final class Clock { var time = 1_700_000_000_000 }

    /// Two editors with the same input stay the same, down to the ids. Their
    /// nonces are all on one side of those from outside: only then does it not
    /// matter to who wins that the two joins use up a different number of them.
    func editor(_ file: BoardFile, _ name: String, _ clock: Clock, nonces: Int) -> BoardEditor {
        var (ids, nonce, seed) = (0, nonces, UInt32(5))
        return BoardEditor(file: file, now: { clock.time }, makeID: { ids += 1; return "\(name)-\(ids)" },
                           makeNonce: { nonce += 1; return nonce }, makeSeed: { seed += 7; return seed })
    }

    /// One thing a person does, perhaps leaving a drag or a text open.
    func act(_ editor: BoardEditor, _ rng: inout SeededGenerator) {
        func random(_ limit: Int) -> Int { Int(rng.next() % UInt64(limit)) }
        if let id = editor.editingTextID {
            switch random(3) {
            case 0: break
            case 1: editor.cancelText()
            default: editor.commitText(id: id, text: "Typed \(random(9))")
            }
        } else if editor.isInteracting {
            switch random(4) {
            case 0, 1: editor.pointer(.moved, Double(random(500)), Double(random(400)))
            case 2: editor.pointer(.up, Double(random(500)), Double(random(400)))
            default: editor.handle(.key(.escape))
            }
        } else {
            switch random(8) {
            case 0, 1:
                editor.handle(.key(.tool([.select, .select, .rectangle, .arrow, .draw][random(5)])))
                let middle = editor.visibleElements.randomElement(using: &rng).map(BoardGeometry.center) ?? .zero
                editor.pointer(.down, middle.x, middle.y)
                editor.pointer(.moved, middle.x + Double(random(90)), middle.y + Double(random(90)))
            case 2: _ = editor.beginTextEditing(hitID: editor.visibleElements.randomElement(using: &rng)?.id ?? "")
            case 3: editor.undo()
            case 4: editor.redo()
            default: BoardEditorFuzzTests().step(editor, &rng)
            }
        }
    }

    func expectSame(_ live: BoardEditor, _ plain: BoardEditor, _ place: String) throws {
        struct Differs: Error, CustomStringConvertible { let description: String }
        let (one, two) = (live.file.board, plain.file.board)
        guard one.elements.map(\.id) == two.elements.map(\.id) else { throw Differs(description: "\(place): other shapes") }
        // Not `updated`: links are put right at the time the join began.
        for (first, second) in zip(one.elements, two.elements) {
            guard BoardEditor.isSame(first, second, links: true), first.version == second.version else {
                throw Differs(description: "\(place): \(first.id)\nis \(first)\nnot \(second)")
            }
        }
        #expect(one.appState == two.appState && one.files == two.files, "\(place)")
        // What is on screen, with what is being drawn, dragged or typed.
        #expect(live.visibleElements.count == plain.visibleElements.count, "\(place)")
        for (first, second) in zip(live.visibleElements, plain.visibleElements) {
            #expect(BoardEditor.isSame(first, second, links: true), "\(place)")
        }
        #expect(live.selection == plain.selection, "\(place)")
        #expect(live.editingTextID == plain.editingTextID && live.isInteracting == plain.isInteracting, "\(place)")
        #expect(live.undoStack.count == plain.undoStack.count && live.redoStack.count == plain.redoStack.count, "\(place)")
        #expect(live.lastJoined == plain.lastJoined && live.lastReordered == plain.lastReordered, "\(place)")
        // What was worked out elsewhere is what this board would find itself.
        let known = live.scene, found = BoardScene(one.elements, unreadable: Set(live.file.unreadableShapes))
        #expect(known.elements == found.elements && known.shown == found.shown && known.bounds == found.bounds, "\(place)")
        #expect(known.labels == found.labels && known.hanging == found.hanging && known.framed == found.framed, "\(place)")
    }

    @Test func editsBeforeDuringAndAfterAJoinGiveWhatThePlainJoinGave() async throws {
        var again = 0, straight = 0, relinked = 0
        for seed in 0..<Int(500 * BoardEditorFuzzTests.factor) {
            var rng = SeededGenerator(state: 0x10_1A &+ UInt64(seed) &* 15_485_863)
            func random(_ limit: Int) -> Int { Int(rng.next() % UInt64(limit)) }
            let clock = Clock()
            let start = try BoardFile(Data(BoardEditorFuzzTests.start.utf8))
            let (mine, its) = seed % 2 == 0 ? (10, 5_000_000_000) : (5_000_000_000, 10)
            let live = editor(start, "me", clock, nonces: mine), plain = editor(start, "me", clock, nonces: mine)
            var copies = [try start.encoded()]
            func both(_ times: Int) {
                for _ in 0..<times {
                    clock.time += 1000
                    let from = SeededGenerator(state: rng.next())
                    var (one, two) = (from, from)
                    act(live, &one)
                    act(plain, &two)
                }
            }
            for round in 0..<4 {
                let place = "seed \(seed) round \(round)"
                copies.append(try live.file.encoded())
                both(random(4))
                // Somebody works on a copy: the newest, or an older one.
                clock.time += random(2) * 500
                let copy = random(3) == 0 ? copies[random(copies.count)] : copies[copies.count - 1]
                let other = editor(try BoardFile(copy), "other\(round)", clock, nonces: its + round * 1000)
                for _ in 0..<random(5) { BoardEditorFuzzTests().step(other, &rng) }
                let data = try other.file.encoded()

                let joiner = BoardJoiner()
                try await joiner.read(data)
                var tries = 0
                while true {
                    let snapshot = live.snapshot()
                    async let joining = joiner.join(snapshot)
                    // It must come to an end: they stop after a while.
                    if tries < 3 { both(random(3)) }
                    let joined = try #require(try await joining)
                    if live.take(joined) != nil { break }
                    #expect(live.revision != snapshot.revision)
                    tries += 1
                }
                if tries > 0 { again += 1 } else { straight += 1 }
                if try plain.plainJoin(data: data) { relinked += 1 }
                try expectSame(live, plain, place)
                #expect(live.brokenLink == nil, "\(place)")
                both(random(4))
                try expectSame(live, plain, "\(place) and on")
            }
            for one in [live, plain] {
                one.finishGesture()
                one.cancelText()
                while one.canUndo { one.undo() }
            }
            try expectSame(live, plain, "seed \(seed) undone")
            for one in [live, plain] { while one.canRedo { one.redo() } }
            try expectSame(live, plain, "seed \(seed) redone")
        }
        // Each way was taken.
        #expect(again > 20 && straight > 20 && relinked > 0, "\(again) \(straight) \(relinked)")
        print("BoardJoin: \(straight) joins at once, \(again) with edits meanwhile, \(relinked) with links put right")
    }
}

/// The join as it was before it left the main thread, to compare with.
extension BoardEditor {
    /// True when links had to be put right.
    func plainJoin(data: Data) throws -> Bool {
        let other = try BoardFile(data)
        var next = other
        try next.join(file)
        plainlySettleDeletions(in: &next, from: other)
        let before = scene
        file = next
        joins += 1
        unreadable = Set(next.unreadableShapes)
        boardChanged()
        var changes: [String: CanvasElement] = [:]
        for element in file.board.elements {
            if let old = before[element.id], old == element { continue }
            changes[element.id] = element
            for anchor in before[element.id]?.anchors ?? [] { changes[anchor] = scene[anchor] }
            if before[element.id]?.index != element.index { lastReordered[element.id] = joins }
            if before[element.id].map({ !Self.isSame($0, element, links: false) }) ?? true { lastJoined[element.id] = joins }
        }
        let isRelinked = Self.putRight(&changes, in: scene, unreadable: unreadable)
        if isRelinked {
            for position in file.board.elements.indices {
                let old = file.board.elements[position]
                guard var element = changes[old.id] else { continue }
                element.version = old.version &+ 1
                element.versionNonce = makeNonce()
                element.updated = now()
                file.board.elements[position] = element
            }
            boardChanged()
        }
        rebaseGesture()
        pruneSelection()
        return isRelinked
    }

    private func plainlySettleDeletions(in next: inout BoardFile, from other: BoardFile) {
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
        for position in next.board.elements.indices {
            guard case .text(var text) = next.board.elements[position], !text.isDeleted, !unclear.contains(text.id),
                  let container = text.containerId, gone.contains(container) else { continue }
            text.version &+= 1
            text.containerId = nil
            next.board.elements[position] = .text(text)
        }
    }
}
