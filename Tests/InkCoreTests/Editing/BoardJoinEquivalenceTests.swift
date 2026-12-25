import Foundation
import Testing
@testable import InkCore

/// The away-from-main-thread join against the plain join, on other seeds
/// and on raw boards with shapes this version cannot read.
@MainActor
struct BoardJoinEquivalenceTests {
    let harness = BoardJoinSpeedTests()

    @Test func shiftedSeedsGiveWhatThePlainJoinGave() async throws {
        for seed in 0..<30 {
            var rng = SeededGenerator(state: 0x5EED_9100 &+ UInt64(seed) &* 2_654_435_761)
            func random(_ limit: Int) -> Int { Int(rng.next() % UInt64(limit)) }
            let clock = BoardJoinSpeedTests.Clock()
            let start = try BoardFile(Data(BoardEditorFuzzTests.start.utf8))
            let (mine, its) = seed % 2 == 0 ? (10, 5_000_000_000) : (5_000_000_000, 10)
            let live = harness.editor(start, "me", clock, nonces: mine)
            let plain = harness.editor(start, "me", clock, nonces: mine)
            func both(_ times: Int) {
                for _ in 0..<times {
                    clock.time += 1000
                    let from = SeededGenerator(state: rng.next())
                    var (one, two) = (from, from)
                    harness.act(live, &one)
                    harness.act(plain, &two)
                }
            }
            for round in 0..<4 {
                let place = "shifted seed \(seed) round \(round)"
                both(random(4))
                clock.time += random(2) * 500
                let other = harness.editor(try BoardFile(live.file.encoded()), "other\(round)", clock, nonces: its + round * 1000)
                for _ in 0..<random(5) { BoardEditorFuzzTests().step(other, &rng) }
                let data = try other.file.encoded()

                let joiner = BoardJoiner()
                try await joiner.read(data)
                var tries = 0
                while tries < 6 {
                    let snapshot = live.snapshot()
                    async let joining = joiner.join(snapshot)
                    if tries < 3 { both(random(3)) }
                    let joined = try #require(try await joining)
                    if live.take(joined) != nil { break }
                    tries += 1
                }
                #expect(tries < 6, "\(place): join never settled")
                _ = try plain.plainJoin(data: data)
                try harness.expectSame(live, plain, place)
                #expect(live.brokenLink == nil, "\(place)")
                try expectSameEncoded(live, plain, place)
            }
        }
    }

    /// Saved bytes agree but for the relinked shapes' nonces and times.
    func expectSameEncoded(_ live: BoardEditor, _ plain: BoardEditor, _ place: String) throws {
        func stripped(_ value: LosslessJSON) -> LosslessJSON {
            switch value {
            case .object(let members):
                return .object(members.filter { $0.key != "versionNonce" && $0.key != "updated" }
                    .map { LosslessJSON.Member(key: $0.key, value: stripped($0.value)) })
            case .array(let items): return .array(items.map(stripped))
            default: return value
            }
        }
        let one = stripped(try tree(live.file.encoded()))
        let two = stripped(try tree(plain.file.encoded()))
        #expect(one == two, "\(place): saved boards differ")
    }

    /// Raw boards with locked shapes, unknown kinds, unreadable shapes and
    /// repeated ids, changed on both sides at the JSON level.
    @Test(arguments: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
    func rawBoardsWithStrangeShapes(seed: Int) throws {
        var rng = SeededGenerator(state: 0xBA5E &+ UInt64(seed) &* 97_531)
        func random(_ limit: Int) -> Int { Int(rng.next() % UInt64(limit)) }
        let base = """
        {"type":"excalidraw","version":2,"elements":[
        {"id":"lock","type":"rectangle","x":0,"y":0,"width":50,"height":50,"index":"a0","version":1,"versionNonce":11,"locked":true},
        {"id":"a","type":"rectangle","x":100,"y":0,"width":50,"height":50,"index":"a1","version":1,"versionNonce":12,"boundElements":[{"type":"text","id":"lab"},{"type":"arrow","id":"arr"}]},
        {"id":"lab","type":"text","x":110,"y":10,"width":30,"height":25,"index":"a2","version":1,"versionNonce":13,"text":"Hi","originalText":"Hi","fontSize":20,"fontFamily":1,"lineHeight":1.25,"textAlign":"left","verticalAlign":"top","containerId":"a"},
        {"id":"arr","type":"arrow","x":150,"y":25,"width":100,"height":10,"index":"a3","version":1,"versionNonce":14,"points":[[0,0],[100,10]],"startBinding":{"elementId":"a","focus":0.5,"gap":1},"endBinding":{"elementId":"b","focus":0,"gap":1},"endArrowhead":"arrow"},
        {"id":"b","type":"ellipse","x":250,"y":0,"width":50,"height":50,"index":"a4","version":1,"versionNonce":15,"boundElements":[{"type":"arrow","id":"arr"}]},
        {"id":"dup","type":"rectangle","x":0,"y":100,"width":50,"height":50,"index":"a5","version":1,"versionNonce":16},
        {"id":"dup","type":"rectangle","x":60,"y":100,"width":50,"height":50,"index":"a6","version":1,"versionNonce":17},
        {"id":"holo","type":"hologram","x":0,"y":200,"width":10,"height":10,"index":"a7","version":1,"versionNonce":18,"depth":3},
        {"id":"wide","type":"rectangle","x":"wide","y":200,"width":10,"height":10,"index":"a8","version":1,"versionNonce":19}
        ],"appState":{"viewBackgroundColor":"#ffffff"},"files":{}}
        """
        func mutated(_ file: BoardFile, _ id: String) -> BoardFile {
            var file = file
            for position in file.board.elements.indices where file.board.elements[position].id == id {
                var element = file.board.elements[position]
                switch random(4) {
                case 0: element.x += Double(random(50))
                case 1: element.isDeleted = true
                case 2: element.locked = true
                default: element.strokeColor = "#ff0000"
                }
                element.version &+= 1
                element.versionNonce = random(1_000_000_000)
                element.updated = Int(1_700_000_000_000) + random(10_000)
                file.board.elements[position] = element
            }
            return file
        }
        let start = try BoardFile(Data(base.utf8))
        let mine = mutated(start, ["a", "b", "lock", "dup", "holo", "wide"][random(6)])
        var theirs = mutated(start, ["a", "b", "lab", "arr", "lock", "dup"][random(6)])
        if random(2) == 0 {
            var extra = try BoardFile(Data(#"{"type":"excalidraw","version":2,"elements":[{"id":"new1","type":"rectangle","x":400,"y":0,"width":20,"height":20,"index":"a9","version":1}],"appState":{},"files":{}}"#.utf8))
            extra.board.elements[0].versionNonce = random(1_000_000)
            theirs.board.elements.append(extra.board.elements[0])
        }
        let data = try theirs.encoded()
        let clock = BoardJoinSpeedTests.Clock()
        let live = harness.editor(mine, "me", clock, nonces: 10)
        let plain = harness.editor(mine, "me", clock, nonces: 10)
        _ = try live.applyRemote(data: data)
        _ = try plain.plainJoin(data: data)
        // The shared comparator cannot judge unknown shapes: `isSame` writes
        // an `updated` into their raw JSON. Compare those by their raw JSON.
        let one = live.file.board.elements, two = plain.file.board.elements
        #expect(one.map(\.id) == two.map(\.id), "raw seed \(seed)")
        for (first, second) in zip(one, two) {
            if case .unknown(let a) = first, case .unknown(let b) = second {
                let ra = a.raw.filter { $0.key != "updated" && $0.key != "versionNonce" }
                let rb = b.raw.filter { $0.key != "updated" && $0.key != "versionNonce" }
                #expect(ra == rb, "raw seed \(seed) unknown \(first.id)")
            } else {
                #expect(BoardEditor.isSame(first, second, links: true) && first.version == second.version,
                        "raw seed \(seed) \(first.id)")
            }
        }
        #expect(live.brokenLink == nil, "raw seed \(seed)")
        try expectSameEncoded(live, plain, "raw seed \(seed)")
    }

    @Test func outOfRangeAndTooManyShapesAreRefusedByBothJoins() throws {
        let base = try BoardEditor.makeEmptyFile()
        let clock = BoardJoinSpeedTests.Clock()
        func refused(_ data: Data) throws -> Bool {
            let live = harness.editor(base, "me", clock, nonces: 10)
            let plain = harness.editor(base, "me", clock, nonces: 10)
            let liveError = (try? live.applyRemote(data: data)) == nil
            let plainError = (try? plain.plainJoin(data: data)) == nil
            #expect(live.file.board.elements.isEmpty && plain.file.board.elements.isEmpty)
            return liveError && plainError
        }
        let far = #"{"type":"excalidraw","version":2,"elements":[{"id":"f","type":"rectangle","x":20000000,"y":0,"width":10,"height":10,"index":"a0","version":1}],"appState":{},"files":{}}"#
        #expect(try refused(Data(far.utf8)))
        let many = (0...BoardFile.maximumShapes).map { i in
            #"{"id":"s\#(i)","type":"rectangle","x":0,"y":0,"width":1,"height":1,"index":"a0","version":1}"#
        }
        let huge = #"{"type":"excalidraw","version":2,"elements":[\#(many.joined(separator: ","))],"appState":{},"files":{}}"#
        #expect(try refused(Data(huge.utf8)))
    }

    /// 1,000 shapes pasted in while a join is being worked out: each once.
    @Test func aThousandShapesPastedDuringAJoinAreKeptOnce() async throws {
        let clock = BoardJoinSpeedTests.Clock()
        let start = try BoardFile(Data(BoardEditorFuzzTests.start.utf8))
        let live = harness.editor(start, "me", clock, nonces: 10)
        let other = harness.editor(start, "other", clock, nonces: 5_000_000_000)
        var seed42 = SeededGenerator(state: 42)
        BoardEditorFuzzTests().step(other, &seed42)
        let data = try other.file.encoded()
        let joiner = BoardJoiner()
        try await joiner.read(data)
        let snapshot = live.snapshot()
        async let joining = joiner.join(snapshot)
        let pasted = (0..<1000).map { i in
            CanvasElement.shape(ShapeElement(id: "paste-\(i)", x: Double(i % 50) * 20, y: 500, width: 10, height: 20))
        }
        live.commit([:], adding: pasted)
        let joined = try #require(try await joining)
        if live.take(joined) == nil {
            _ = try live.applyRemote(data: data)
        }
        let ids = live.file.board.elements.filter { !$0.isDeleted }.map(\.id)
        #expect(Set(ids).count == ids.count, "a shape was doubled")
        #expect(ids.count == 1006, "\(ids.count)")
        #expect(live.brokenLink == nil)
    }
}
