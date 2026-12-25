import Foundation
import Testing
@testable import InkCore

/// Boards that several people have open: order, ids and what a merge may touch.
struct SharingTests {
    private func box(_ id: String?, index: String? = nil, x: Int = 0, more: String = "") -> String {
        let id = id.map { #""id":"\#($0)","# } ?? ""
        let index = index.map { #","index":"\#($0)""# } ?? ""
        return #"{\#(id)"type":"ellipse","x":\#(x),"y":0,"width":9,"height":9\#(index)\#(more)}"#
    }

    private func board(_ elements: String...) -> Data {
        Data(#"{"type":"excalidraw","version":2,"elements":[\#(elements.joined(separator: ","))]}"#.utf8)
    }

    private func ids(_ file: BoardFile) -> [String] { file.board.elements.map(\.id) }

    private func text(_ id: String, _ words: String) -> String {
        #"{"id":"\#(id)","type":"text","x":0,"y":0,"width":9,"height":9,"text":"\#(words)","index":"a\#(id)"}"#
    }

    // MARK: Order

    @Test func anOldBoardSharedWithAnEmptyOneKeepsItsLayers() throws {
        let host = try BoardFile(board(box("z"), box("m"), box("a")))
        var joiner = try BoardFile(board())
        try joiner.merge(host.elements())
        #expect(ids(joiner) == ["z", "m", "a"])
        var hostAfter = host
        try hostAfter.merge(joiner.elements())
        #expect(ids(hostAfter) == ["z", "m", "a"])
        #expect(try hostAfter.elements() == joiner.elements())
    }

    @Test func mergingNothingChangesNothing() throws {
        for data in [
            board(box("x", index: "a1"), box("y", index: "a0")), board(box("x"), box("y", index: "a0")),
            board(box("x", index: "a1"), box("y"), box("z", index: "a2")), board(box("b", index: "a1"), box("a", index: "a1")),
            board(box("x", index: "nonsense!"), box("y", index: "a10"), box("z", index: "")),
        ] {
            var file = try BoardFile(data)
            let order = ids(file)
            try file.merge([])
            #expect(ids(file) == order)
            #expect(try file.encoded() == data)
            try file.merge(file.elements())
            #expect(ids(file) == order)
            #expect(try file.encoded() == data)
        }
    }

    @Test(arguments: Fixture.all) func sharedShapesHaveGrowingIndexesInTheirOrder(_ fixture: Fixture) throws {
        let file = try BoardFile(fixture.data)
        let shared = try file.elements()
        #expect(shared.compactMap { $0["id"]?.stringValue } == ids(file))
        let indexes = shared.compactMap { $0["index"]?.stringValue }
        #expect(indexes.count == shared.count)
        #expect(zip(indexes, indexes.dropFirst()).allSatisfy { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) })
    }

    // MARK: Shapes with one id

    @Test func shapesWithOneIDAreBothShared() throws {
        let data = board(box("a", x: 1), box("a-2", x: 2), box("a", x: 3), box(nil, x: 4))
        var file = try BoardFile(data)
        #expect(file.board.elements.map(\.x) == [1, 2, 3, 4])
        #expect(Set(ids(file)).count == 4)
        #expect(ids(file) == ids(try BoardFile(data)))
        #expect(try file.encoded() == data)
        try file.merge([])
        #expect(try file.encoded() == data)
        var joiner = try BoardFile(board())
        try joiner.merge(file.elements())
        #expect(joiner.board.elements.map(\.x) == [1, 2, 3, 4])
    }

    // MARK: What a merge keeps

    @Test func aMergeKeepsTheBoardsID() throws {
        var file = try BoardFile(board(box("a", index: "a0")))
        let id = file.board.id
        try file.merge(BoardFile(board(box("b", index: "a1"))).elements())
        #expect(ids(file) == ["a", "b"])
        #expect(file.board.id == id)
    }

    @Test func aMergeKeepsTheListOfChangedWords() throws {
        let drawing = String(decoding: board(text("1", "one"), text("2", "two")), as: UTF8.self)
        var file = try BoardFile(Data("# Drawing\n```json\n\(drawing)\n```\n".utf8))
        guard case .text(var first) = file.board.elements[0] else { return }
        first.text = "uno"
        file.board.elements[0] = .text(first)
        #expect(file.textMissingFromMarkdown == ["1"])

        let news = text("2", "dos").replacingOccurrences(of: #""x":0"#, with: #""version":9,"x":0"#)
        try file.merge(BoardFile(board(news, text("3", "tres"))).elements())
        #expect(file.textMissingFromMarkdown == ["1", "2", "3"])
    }

    // MARK: é in one or two code points

    @Test func idsThatOnlyLookAlikeStayApart() throws {
        var file = try BoardFile(board(box("\u{E9}", index: "a0", x: 1)))
        try file.merge(BoardFile(board(box("e\u{301}", index: "a1", x: 2))).elements())
        #expect(file.board.elements.map(\.x) == [1, 2])
    }

    @Test func keysThatOnlyLookAlikeKeepTheirValues() throws {
        var file = try BoardFile(board(box("a", index: "a0", more: ",\"customData\":{\"\u{E9}\":1,\"e\u{301}\":2}")))
        file.board.elements[0].x = 5
        file.board.elements[0].customData["new"] = 3
        let saved = String(decoding: try file.encoded(), as: UTF8.self)
        #expect(Array(saved.utf8).split(separator: UInt8(ascii: "{")).last.map { String(decoding: $0, as: UTF8.self) }?.utf8
            .starts(with: "\"\u{E9}\":1,\"e\u{301}\":2,\"new\":3}".utf8) == true)
    }

    @Test func aChangeOnlyInCodePointsIsSaved() throws {
        var file = try BoardFile(board(text("1", "caf\u{E9}")))
        guard case .text(var words) = file.board.elements[0] else { return }
        words.text = "cafe\u{301}"
        file.board.elements[0] = .text(words)
        let saved = try tree(file.encoded())["elements"]?.arrayValue?.first?["text"]?.stringValue
        #expect(saved.map { Array($0.utf8) } == Array("cafe\u{301}".utf8))
    }
}
