import Foundation
import Testing
@testable import InkCore

struct BoardMergeTests {
    private func shape(
        _ id: String?, version: Int? = 1, nonce: Int? = 0, index: LosslessJSON? = .string("a0"), x: Int = 0, deleted: Bool = false
    ) -> LosslessJSON {
        var members: [LosslessJSON.Member] = [
            .init(key: "type", value: .string("ellipse")), .init(key: "x", value: .number(String(x))),
            .init(key: "y", value: .number("0")), .init(key: "width", value: .number("9")),
            .init(key: "height", value: .number("9")), .init(key: "isDeleted", value: .bool(deleted)),
        ]
        if let id { members.append(.init(key: "id", value: .string(id))) }
        if let version { members.append(.init(key: "version", value: .number(String(version)))) }
        if let nonce { members.append(.init(key: "versionNonce", value: .number(String(nonce)))) }
        if let index { members.append(.init(key: "index", value: index)) }
        return .object(members)
    }

    /// Few ids, versions, nonces and indexes, so ties of every kind happen.
    private func randomShape(_ random: inout SeededGenerator) -> LosslessJSON {
        shape(
            ["a", "b", "c", "d", "é", "✏️", nil].randomElement(using: &random) ?? nil,
            version: [nil, 1, 2, 3].randomElement(using: &random) ?? nil,
            nonce: [nil, 0, 5, 2_147_483_647].randomElement(using: &random) ?? nil,
            index: [nil, .null, .string("a0"), .string("a1"), .string("a1V"), .string("Zz")].randomElement(using: &random) ?? nil,
            x: Int.random(in: 0...2, using: &random),
            deleted: Bool.random(using: &random)
        )
    }

    @Test func everyCopyEndsTheSameInAnyOrder() {
        for seed in 1...500 {
            var random = SeededGenerator(state: UInt64(seed))
            let messages = (0..<12).map { _ in
                (0..<Int.random(in: 1...4, using: &random)).map { _ in randomShape(&random) }
            }
            var results: [[LosslessJSON]] = []
            for _ in 0..<4 {
                // Messages arrive in another order, some twice, some joined on the way.
                var queue = messages.shuffled(using: &random) + [messages[Int.random(in: 0..<12, using: &random)]]
                queue.append(BoardMerge.merge(queue.removeFirst(), queue.removeFirst()))
                results.append(queue.reduce([]) { BoardMerge.merge($0, $1.shuffled(using: &random)) })
            }
            #expect(results.allSatisfy { $0 == results[0] }, "seed \(seed)")
            #expect(BoardMerge.merge(results[0], results[0]) == results[0], "seed \(seed)")
        }
    }

    @Test func theHigherVersionWinsThenTheLowerNonce() {
        let old = shape("a", version: 1, nonce: 1, x: 1), new = shape("a", version: 2, nonce: 9, x: 2)
        #expect(BoardMerge.merge([new], [old]) == [new])
        #expect(BoardMerge.merge([old], [new]) == [new])
        let low = shape("a", version: 2, nonce: 3, x: 3)
        #expect(BoardMerge.merge([new], [low]) == [low])
        #expect(BoardMerge.merge([low], [new]) == [low])
    }

    @Test func aDeletedShapeStaysDeleted() {
        let gone = shape("a", version: 5, deleted: true)
        #expect(BoardMerge.merge([gone], [shape("a", version: 4)]) == [gone])
    }

    @Test func aMissingIndexGoesOnTopWhateverTheOrder() {
        let shapes = [shape("m", index: nil), shape("z", index: .string("a0")), shape("a", index: .null), shape("b", index: .string("a1"))]
        for start in shapes.indices {
            let turned = Array(shapes[start...] + shapes[..<start])
            #expect(BoardMerge.merge(turned, []).map { $0["id"]?.stringValue } == ["z", "b", "a", "m"])
        }
    }

    @Test func madeIndexesSortAsText() {
        #expect([0, 9, 61, 62, 3905, 3906].map(BoardMerge.index) == ["a0", "a9", "az", "b00", "bzz", "c000"])
        let keys = (0..<5000).map(BoardMerge.index)
        #expect(keys == keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) })
    }

    @Test func mergingIntoAFileKeepsItsFieldsAndUnsavedEdits() throws {
        var file = try BoardFile(try Fixture.named("made-unknown-fields.excalidraw").data)
        file.board.elements[0].x = 77
        try file.merge([shape("guest", index: .string("a0V"))])
        let saved = try file.encoded()
        let elements = try #require(try tree(saved)["elements"]?.arrayValue)
        #expect(elements.map { $0["id"]?.stringValue } == ["box", "guest", "arrow", "ink", "pic", "next"])
        #expect(elements[0]["x"] == .number("77"))
        #expect(elements[0]["futureElement"] != nil)
        #expect(elements[2]["startArrowhead"] == .string("cardinality_one_or_many"))
        #expect(file.board.elements.count == 6)
        #expect(try tree(saved)["futureTop"] != nil)
        try expectValidForExcalidraw(saved)
    }

    @Test func anOldBoardWithoutIndexesKeepsItsOrder() throws {
        let fixture = try Fixture.named("jetbrains-hello.excalidraw")
        let order = try BoardFile(fixture.data).board.elements.map(\.id)
        #expect(try tree(fixture.data)["elements"]?.arrayValue?.first?["index"] == nil)
        var mine = try BoardFile(fixture.data), theirs = try BoardFile(fixture.data)
        try mine.merge([])
        #expect(mine.board.elements.map(\.id) == order)
        try theirs.merge(mine.elements())
        try mine.merge(theirs.elements())
        #expect(try mine.encoded() == theirs.encoded())
        #expect(theirs.board.elements.map(\.id) == order)
    }

    @Test func aBadIncomingShapeLeavesTheBoardAlone() throws {
        let data = try Fixture.named("made-every-shape.excalidraw").data
        var file = try BoardFile(data)
        #expect(throws: BoardFileError.self) { try file.merge([.object([.init(key: "id", value: .string("x"))])]) }
        #expect(try file.encoded() == data)
    }
}
