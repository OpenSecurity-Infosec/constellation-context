import Foundation
import InkCore
import Testing

/// Without `@testable`, so this sees only what another module sees.
struct PublicInterfaceTests {
    private func board(_ elements: String) -> Data {
        Data(#"{"type":"excalidraw","version":2,"elements":[\#(elements)]}"#.utf8)
    }

    private let box = #"{"id":"a","type":"ellipse","x":0.50,"y":0,"width":9,"height":9,"index":"a0","version":3,"future":1e2}"#

    @Test func shapesTravelAsData() throws {
        let sender = try BoardFile(board(box))
        let message = try BoardFile.data(for: sender.elements())
        #expect(String(decoding: message, as: UTF8.self) == "[\(box)]")
        var receiver = try BoardFile(board(""))
        #expect(try receiver.merge(BoardFile.shapes(from: message)).isEmpty)
        #expect(receiver.board.elements == sender.board.elements)
        #expect(try receiver.encoded() == sender.encoded())
    }

    @Test func aMessageHasTheLimitsOfAFile() throws {
        #expect(throws: BoardFileError.malformedJSON(offset: 1)) { try BoardFile.shapes(from: Data("[".utf8)) }
        #expect(throws: BoardFileError.self) { try BoardFile.shapes(from: Data("{}".utf8)) }
        #expect(throws: BoardFileError.tooLarge) { try BoardFile.shapes(from: Data(count: BoardFile.maximumBytes + 1)) }
        #expect(throws: BoardFileError.tooComplex) { try BoardFile.shapes(from: Data(String(repeating: "[", count: 1_000).utf8)) }
        let many = [LosslessJSON](repeating: .null, count: BoardFile.maximumShapes + 1)
        #expect(throws: BoardFileError.tooManyShapes) { try BoardFile.data(for: many) }
        let text = "[" + String(repeating: "1,", count: BoardFile.maximumShapes) + "1]"
        #expect(throws: BoardFileError.tooManyShapes) { try BoardFile.shapes(from: Data(text.utf8)) }
        var deep = LosslessJSON.null
        for _ in 0..<200 { deep = .array([deep]) }
        #expect(throws: BoardFileError.tooComplex) { try BoardFile.data(for: [deep]) }
        let made = LosslessJSON.object([.init(key: "id", value: .string("a"))])
        #expect(try BoardFile.shapes(from: BoardFile.data(for: [made])) == [made])
    }

    @Test func aBadShapeIsSkippedAndTheRestIsTaken() throws {
        func shape(_ id: String, _ rest: String) -> String { #"{"id":"\#(id)","width":1,"height":1,"y":0,\#(rest)}"# }
        let deep = String(repeating: "[", count: 127) + String(repeating: "]", count: 127)
        let message = "[" + [
            shape("far", #""type":"ellipse","x":2e7,"index":"a1""#),
            shape("untyped", #""x":0,"index":"a1""#),
            shape("unplaced", #""type":"ellipse","x":0"#),
            shape("oddly-placed", #""type":"ellipse","x":0,"index":"a00""#),
            shape("deep", #""type":"ellipse","x":0,"index":"a1","customData":\#(deep)"#),
            #"{"type":"ellipse","index":"a1"}"#, "7",
            shape("good", #""type":"ellipse","x":0,"index":"a1""#),
        ].joined(separator: ",") + "]"
        var file = try BoardFile(board(box))
        let skipped = try file.merge(BoardFile.shapes(from: Data(message.utf8)))
        #expect(skipped == ["far", "untyped", "unplaced", "oddly-placed", "deep", "", ""])
        #expect(file.board.elements.map(\.id) == ["a", "good"])
        _ = try BoardFile(file.encoded())
    }

    @Test func shapesThatHadToBeRenamedAreReported() throws {
        let file = try BoardFile(board("\(box),\(box),\(box.replacingOccurrences(of: #""id":"a","#, with: ""))"))
        #expect(file.renamedShapes == ["a-2", "shape-2"])
        #expect(file.board.elements.map(\.id) == ["a", "a-2", "shape-2"])
        #expect(try BoardFile(board(box)).renamedShapes.isEmpty)
    }
}
