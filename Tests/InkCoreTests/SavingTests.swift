import Foundation
import Testing
@testable import InkCore

/// Saves that must not happen, and edits that must not touch their neighbours.
struct SavingTests {
    private func drawing(_ element: String) -> Data {
        Data(#"{"type":"excalidraw","version":2,"elements":[\#(element)]}"#.utf8)
    }

    private var ellipse: Data {
        drawing(#"{"id":"a","type":"ellipse","x":0,"y":0,"width":1,"height":1,"index":"a0"}"#)
    }

    private func first(_ file: BoardFile) throws -> LosslessJSON {
        try #require(try tree(file.encoded())["elements"]?.arrayValue?.first)
    }

    // MARK: A file we would not open again is not written

    @Test func aShapeTooFarAwayIsNotSaved() throws {
        var file = try BoardFile(ellipse)
        file.board.elements[0].x = 1.5e7
        #expect(throws: BoardFileError.shapeOutOfRange(element: 0)) { try file.encoded() }
    }

    @Test func dataNestedTooDeeplyIsNotSaved() throws {
        var file = try BoardFile(ellipse)
        var deep: JSONValue = 1
        for _ in 0..<130 { deep = .array([deep]) }
        file.board.elements[0].customData["deep"] = deep
        #expect(throws: BoardFileError.tooComplex) { try file.encoded() }
    }

    @Test func anImageTooLargeToOpenIsNotSaved() throws {
        var file = try BoardFile(ellipse)
        file.board.files["big"] = ExcalidrawEmbeddedFile(id: "big", dataURL: String(repeating: "A", count: BoardFile.maximumBytes))
        #expect(throws: BoardFileError.tooLarge) { try file.encoded() }
    }

    // MARK: Points

    @Test func addingAPointKeepsTheOthersAsWritten() throws {
        var file = try BoardFile(drawing(
            #"{"id":"a","type":"arrow","x":0,"y":0,"width":9,"height":9,"index":"a0","points":[[0.0,0,0.5],[1e1,2.50,0.7]]}"#
        ))
        guard case .arrow(var arrow) = file.board.elements[0] else { return }
        arrow.points.insert(Point2D(x: 5, y: 1), at: 1)
        file.board.elements[0] = .arrow(arrow)
        let points = String(decoding: try #require(try first(file)["points"]).encoded(), as: UTF8.self)
        #expect(points == "[[0.0,0,0.5],[5,1],[1e1,2.50,0.7]]")
        arrow.points.remove(at: 1)
        arrow.points.append(Point2D(x: 9, y: 9))
        file.board.elements[0] = .arrow(arrow)
        #expect(String(decoding: try #require(try first(file)["points"]).encoded(), as: UTF8.self) == "[[0.0,0,0.5],[1e1,2.50,0.7],[9,9]]")
    }

    @Test func pressuresTheFileDidNotHaveAreNotInvented() throws {
        let line = #"{"id":"a","type":"freedraw","x":0,"y":0,"width":9,"height":9,"index":"a0","points":[[0,0],[1,1]],"pressures":[]}"#
        var file = try BoardFile(drawing(line))
        guard case .stroke(var stroke) = file.board.elements[0] else { return }
        stroke.points.append(StrokePoint(x: 2, y: 2))
        file.board.elements[0] = .stroke(stroke)
        #expect(try first(file)["points"]?.arrayValue?.count == 3)
        #expect(try first(file)["pressures"] == .array([]))
        stroke.points[2].pressure = 0.75
        file.board.elements[0] = .stroke(stroke)
        #expect(try first(file)["pressures"] == .array([.number("0.5"), .number("0.5"), .number("0.75")]))
    }

    // MARK: Line endings and Markdown that starts with a link

    @Test func windowsLineEndingsStayInsideTheBlock() throws {
        let json = "{\r\n\t\"type\": \"excalidraw\",\r\n\t\"version\": 2,\r\n\t\"elements\": [],\r\n\t\"source\": \"a\"\r\n}"
        for text in [json, "Hi\r\n# Drawing\r\n```json\r\n\(json)\r\n```\r\n"] {
            var file = try BoardFile(Data(text.utf8))
            file.board.source = "b"
            #expect(try file.encoded() == Data(text.replacingOccurrences(of: "\"a\"", with: "\"b\"").utf8))
        }
    }

    @Test(arguments: ["[[Home]]", "[a link](x)", "{{title}}"]) func markdownMayStartWithABracket(_ start: String) throws {
        let text = "\(start)\n\n# Drawing\n```json\n\(String(decoding: ellipse, as: UTF8.self))\n```\n"
        let file = try BoardFile(Data(text.utf8))
        #expect(file.kind == .obsidianMarkdown)
        #expect(file.board.elements.count == 1)
    }

    // MARK: Styles we do not know

    @Test func choosingTheStyleWeFellBackToIsSaved() throws {
        let data = drawing(#"{"id":"a","type":"rectangle","x":0,"y":0,"width":1,"height":1,"index":"a0","fillStyle":"dots","strokeStyle":"wavy"}"#)
        var file = try BoardFile(data)
        guard case .shape(var shape) = file.board.elements[0] else { return }
        shape.fillStyle = .hachure
        file.board.elements[0] = .shape(shape)
        #expect(try first(file)["fillStyle"] == .string("hachure"))
        #expect(try first(file)["strokeStyle"] == .string("wavy"))
        file.board.elements[0].strokeStyle = .solid
        #expect(try first(file)["strokeStyle"] == .string("solid"))
    }

    @Test func removingAnArrowheadWeDoNotKnowIsSaved() throws {
        let data = drawing(#"{"id":"a","type":"arrow","x":0,"y":0,"width":1,"height":1,"index":"a0","points":[[0,0],[1,1]],"startArrowhead":"star","endArrowhead":"star","strokeStyle":"wavy"}"#)
        var file = try BoardFile(data)
        guard case .arrow(var arrow) = file.board.elements[0] else { return }
        arrow.arrowheadEndStyle = .none
        arrow.strokeStyle = .solid
        file.board.elements[0] = .arrow(arrow)
        #expect(try first(file)["startArrowhead"] == .string("star"))
        #expect(try first(file)["endArrowhead"] == .null)
        #expect(try first(file)["strokeStyle"] == .string("solid"))
    }
}
