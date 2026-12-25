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

    @Test func shapesThatNameARepeatedIDAreReported() throws {
        func shape(_ id: String, _ more: String, type: String = "ellipse") -> String {
            #"{"id":"\#(id)","type":"\#(type)","x":0,"y":0,"width":1,"height":1,\#(more)}"#
        }
        let file = try BoardFile(board([
            shape("a", #""groupIds":["g"]"#, type: "frame"), shape("a", #""groupIds":["a"]"#, type: "frame"),
            shape("in-frame", #""frameId":"a""#), shape("label", #""containerId":"a""#, type: "text"),
            shape("bound", #""boundElements":[{"id":"a","type":"arrow"}]"#),
            shape("old", #""boundElementIds":["a"]"#),
            shape("from", #""startBinding":{"elementId":"a","focus":0,"gap":1}"#, type: "arrow"),
            shape("to", #""endBinding":{"elementId":"a","focus":0,"gap":1}"#, type: "arrow"),
            shape("other", #""frameId":"label","groupIds":["a"]"#),
        ].joined(separator: ",")))
        #expect(file.renamedShapes == ["a-2"])
        #expect(file.shapesWithUnclearReferences == ["in-frame", "label", "bound", "old", "from", "to"])
        #expect(file.board.elements[2].frameId == "a")
        #expect(try BoardFile(board(shape("b", #""frameId":"a""#))).shapesWithUnclearReferences.isEmpty)
    }

    @Test(arguments: [
        #""type":"ellipse","x":"wide""#, #""type":"ellipse","width":null"#, #""type":"line","points":"nope""#,
        #""type":"arrow","points":[[0,0],[1,"b"]]"#, #""type":"freedraw","points":[[0,0]],"pressures":["hard"]"#,
        #""type":"text","text":5"#, #""type":"rectangle","isDeleted":"no""#, #""type":"rectangle","version":"2""#,
        #""type":"arrow","startBinding":{"elementId":3}"#, #""type":"rectangle","roundness":3"#,
        #""type":"rectangle","customData":[1]"#, #""type":"frame","name":{}"#, #""type":"image","fileId":1"#,
    ]) func aFieldOfTheWrongTypeIsNotGuessed(_ fields: String) throws {
        let bad = #"{"id":"bad","index":"a1",\#(fields)}"#
        var file = try BoardFile(board(box))
        #expect(try file.merge(BoardFile.shapes(from: Data("[\(bad)]".utf8))) == ["bad"])
        #expect(try file.encoded() == board(box))

        // In a file it stays, and an edit elsewhere leaves it as it was.
        var opened = try BoardFile(board("\(box),\(bad)"))
        #expect(opened.unreadableShapes == ["bad"])
        guard case .unknown = opened.board.elements[1] else {
            Issue.record("the shape was read")
            return
        }
        opened.board.elements[0].x = 7
        let news = box.replacingOccurrences(of: #""a""#, with: #""b""#).replacingOccurrences(of: "a0", with: "a2")
        #expect(try opened.merge(BoardFile.shapes(from: Data("[\(news)]".utf8))).isEmpty)
        #expect(opened.board.elements.count == 3)
        #expect(String(decoding: try opened.encoded(), as: UTF8.self).contains(bad))
    }

    @Test func missingFieldsGetDefaults() throws {
        var file = try BoardFile(board(box))
        let bare = #"[{"id":"b","type":"rectangle","index":"a1","roundness":null,"frameId":null,"boundElements":null}]"#
        #expect(try file.merge(BoardFile.shapes(from: Data(bare.utf8))).isEmpty)
        #expect(file.board.elements[1].opacity == 1)
        #expect(file.unreadableShapes.isEmpty)
    }

    @Test func aMessageOurReaderRefusesIsNotWritten() throws {
        for word in ["inf", "nan", "1e999", "", "01", " 1", "1 ", "0x10", "+1", "1,2"] {
            #expect(throws: BoardFileError.unwritableNumber, "\(word)") { try BoardFile.data(for: [.array([.number(word)])]) }
        }
        for word in ["-0.0", "1e3", "9007199254740993", "1E-7"] {
            #expect(try BoardFile.shapes(from: BoardFile.data(for: [.number(word)])) == [.number(word)])
        }
        let one = LosslessJSON.Member(key: "x", value: .null)
        #expect(throws: BoardFileError.repeatedKey) { try BoardFile.data(for: [.object([one, one])]) }
    }

    @Test func everyErrorHasASentence() {
        let errors: [BoardFileError] = [
            .tooLarge, .tooComplex, .tooManyShapes, .malformedJSON(offset: 1), .noDrawingBlock, .damagedCompressedDrawing,
            .notADrawing("SECRET"), .shapeOutOfRange(element: 1), .unwritableNumber, .repeatedKey,
        ]
        let sentences = errors.map(\.localizedDescription)
        #expect(Set(sentences).count == errors.count)
        #expect(sentences.allSatisfy { $0.hasSuffix(".") && $0.hasPrefix("Th") || $0.hasPrefix("A ") })
        #expect(!sentences.contains { $0.contains("SECRET") || $0.contains("BoardFileError") })
    }
}
