import Foundation
import Testing
@testable import InkCore

struct DamagedFileTests {
    private func drawing(_ element: String) -> Data {
        Data(#"{"type":"excalidraw","version":2,"elements":[\#(element)]}"#.utf8)
    }

    @Test(arguments: [
        "", "   ", "{", "[", "{\"type\"", "{\"type\":}", "[1,]", "{\"a\":1,}", "{\"a\":01}", "{\"a\":1.}", "{\"a\":-}",
        "{\"a\":1e}", "{\"a\":1e999}", "{\"a\":NaN}", "{\"a\":\"\u{1}\"}", "{\"a\":\"\\x\"}", "{\"a\":\"\\ud83d\"}",
        "{\"a\":\"\\u12\"}", "{\"a\":tru}", "{} {}", "{\"a\" 1}", "null", "42",
        "{}", "[]", "{\"type\":\"excalidraw\"}", "{\"type\":\"excalidrawlib\",\"elements\":[]}",
        "{\"type\":\"excalidraw\",\"elements\":{}}", "{\"type\":\"excalidraw\",\"elements\":[1]}",
        "{\"type\":\"excalidraw\",\"elements\":[{}]}", "# Notes\n\nNo drawing here.", "## Drawing\n```json\n{",
        "## Drawing\n```compressed-json\n!!!!\n```\n", "## Drawing\n```compressed-json\nN4KABG\n```\n",
        "## Drawing\n```compressed-json\n```\n", "## Drawing\n```json\nnot json\n```\n",
    ]) func badInputGivesATypedError(_ text: String) {
        #expect(throws: BoardFileError.self) { try BoardFile(Data(text.utf8)) }
    }

    @Test func badTextEncodingGivesATypedError() {
        #expect(throws: BoardFileError.self) { try BoardFile(Data([0x7B, 0x22, 0xFF, 0x22, 0x3A, 0x31, 0x7D])) }
    }

    @Test func aHugeFileIsRefusedBeforeItIsRead() {
        #expect(throws: BoardFileError.tooLarge) { try BoardFile(Data(count: BoardFile.maximumBytes + 1)) }
    }

    @Test func deepNestingIsRefused() {
        let deep = "{\"a\":" + String(repeating: "[", count: 200_000)
        #expect(throws: BoardFileError.tooComplex) { try BoardFile(Data(deep.utf8)) }
    }

    @Test func aSmallBlockThatUnpacksToAHugeOneIsRefused() throws {
        let packed = LZString.compressToBase64(String(repeating: "a", count: 100_000))
        #expect(packed.count < 1_000)
        #expect(throws: LZString.Failure.tooLarge) { try LZString.decompressFromBase64(packed, maximumBytes: 50_000) }
        #expect(try LZString.decompressFromBase64(packed, maximumBytes: 100_000).count == 100_000)
    }

    /// Cuts and flips in every file: an error or a board, never a crash.
    @Test(arguments: Fixture.all.filter { $0.data.count < 20_000 }) func randomDamageNeverCrashes(_ fixture: Fixture) {
        var random = SeededGenerator(state: 7)
        for round in 0..<60 {
            var bytes = [UInt8](fixture.data)
            if round.isMultiple(of: 2) {
                bytes.removeLast(Int.random(in: 1..<bytes.count, using: &random))
            } else {
                for _ in 0..<3 { bytes[Int.random(in: bytes.indices, using: &random)] = UInt8.random(in: 32...126, using: &random) }
            }
            do {
                let file = try BoardFile(Data(bytes))
                _ = SVGExporter.export(board: file.board)
            } catch {
                #expect(error is BoardFileError)
            }
        }
    }

    @Test func numbersTooLargeToDrawAreRefused() {
        for number in ["1e300", "-1e300", "20000000"] {
            #expect(throws: BoardFileError.shapeOutOfRange(element: 0)) {
                try BoardFile(drawing(#"{"id":"a","type":"ellipse","x":0,"y":0,"width":\#(number),"height":1}"#))
            }
            #expect(throws: BoardFileError.shapeOutOfRange(element: 0)) {
                try BoardFile(drawing(#"{"id":"a","type":"arrow","x":0,"y":0,"width":1,"height":1,"points":[[0,0],[\#(number),0]]}"#))
            }
        }
    }

    @Test(arguments: ["rectangle", "text", "future-shape"]) func hugeNumbersElsewhereAreKept(_ type: String) throws {
        let keys = ["version", "versionNonce", "updated", "seed", "roughness", "fontFamily"]
        let fields = keys.map { "\"\($0)\":1e300" }.joined(separator: ",")
        var file = try BoardFile(drawing(#"{"id":"a","type":"\#(type)","x":0,"y":0,"width":1,"height":1,\#(fields)}"#))
        let element = file.board.elements[0]
        #expect(element.version == .max)
        _ = (element.versionNonce, element.updated, element.seed, element.roughness)
        file.board.elements[0].x = 4
        let saved = try tree(file.encoded())["elements"]?.arrayValue?.first
        for key in keys { #expect(saved?[key] == .number("1e300")) }
    }

    @Test func anEditThatLeavesInfinityIsNotSaved() throws {
        var file = try BoardFile(drawing(#"{"id":"a","type":"ellipse","x":0,"y":0,"width":1,"height":1}"#))
        file.board.elements[0].x = .infinity
        #expect(throws: BoardFileError.unwritableNumber) { try file.encoded() }
    }

    @Test func twoShapesWithOneIDStaySeparate() throws {
        let shape = #"{"id":"a","type":"ellipse","x":0,"y":0,"width":9,"height":9,"mark":"#
        var file = try BoardFile(drawing(shape + "1}," + shape + "2}"))
        file.board.elements[1].x = 3
        let saved = try #require(try tree(file.encoded())["elements"]?.arrayValue)
        #expect(saved.map { $0["mark"] } == [.number("1"), .number("2")])
        #expect(saved.map { $0["x"] } == [.number("0"), .number("3")])
        _ = ShapeSnapper.routeArrow(ArrowElement(width: 5, height: 5, startElementId: "a"), among: file.board.elements)
    }

    /// Made with lz-string 1.5.0 itself.
    @Test(arguments: [
        ("", "Q==="), ("a", "IZA="), ("aaaaaaaa", "IY0o"), ("hello hello hello", "BYUwNmD2AEoTcpA="),
        ("日本語 ✏️ é", "qemhpzR5UQBI8OSPB/EJdA=="),
    ]) func packingMatchesLZString(_ text: String, _ packed: String) throws {
        #expect(String(decoding: LZString.compressToBase64(text), as: UTF8.self) == packed)
        #expect(try LZString.decompressFromBase64(packed.utf8, maximumBytes: 100) == Array(text.utf16))
    }
}
