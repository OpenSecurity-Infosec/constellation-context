import Foundation
import Testing
@testable import InkCore

/// Drawing must end, and not fill memory, whatever numbers a file holds.
struct DrawingLimitsTests {
    private func drawing(_ elements: [String]) -> Data {
        Data(#"{"type":"excalidraw","version":2,"elements":[\#(elements.joined(separator: ","))]}"#.utf8)
    }

    private static let types = ["rectangle", "diamond", "ellipse", "line", "triangle", "arrow", "curve", "freedraw", "text", "frame", "image", "future"]

    private func shape(_ type: String, size: Int = 40, more: String) -> String {
        let extra = switch type {
        case "triangle": #","customData":{"inkDraw":{"shapeKind":"triangle"}}"#
        case "curve": #","roundness":{"type":2}"#
        default: ""
        }
        let name = ["triangle": "line", "curve": "arrow"][type] ?? type
        return ##"{"id":"a","type":"\##(name)","x":0,"y":0,"width":\##(size),"height":\##(size),"text":"hi","fileId":"f","backgroundColor":"#ffaa00","endArrowhead":"arrow","points":[[0,0],[9,\##(size)],[\##(size),3]]\##(extra),\##(more)}"##
    }

    @Test(arguments: types) func hugeStyleNumbersCanBeDrawn(_ type: String) throws {
        for number in ["1e20", "1e300", "-1e300"] {
            for style in ["solid", "dotted"] {
                let more = ["roughness", "seed", "opacity", "version", "fontFamily"].map { "\"\($0)\":\(number)" }.joined(separator: ",")
                    + #","strokeStyle":"\#(style)","fillStyle":"zigzag","pressures":[\#(number),\#(number),\#(number)]"#
                let board = try BoardFile(drawing([shape(type, more: more)])).board
                #expect(SVGExporter.export(board: board).hasSuffix("</svg>"))
            }
        }
    }

    private func points(_ svg: String) -> Int {
        svg.components(separatedBy: "M ").count + svg.components(separatedBy: "L ").count - 2
    }

    @Test(arguments: ["rectangle", "ellipse"], ["hachure", "cross-hatch", "zigzag"])
    func aLargeFilledShapeHasALimitedNumberOfLines(_ type: String, _ fill: String) throws {
        for size in fill == "zigzag" ? [1_000, 10_000_000] : [10_000_000] {
            let board = try BoardFile(drawing([shape(type, size: size, more: #""fillStyle":"\#(fill)""#)])).board
            let count = points(SVGExporter.export(board: board))
            #expect(count > 5_000)
            #expect(count <= 50_000, "\(size)")
        }
    }

    @Test(arguments: ["rectangle", "ellipse", "line", "arrow", "curve"], ["dashed", "dotted"])
    func aLargeOutlineHasALimitedNumberOfDots(_ type: String, _ style: String) throws {
        let board = try BoardFile(drawing([shape(type, size: 10_000_000, more: #""strokeStyle":"\#(style)","fillStyle":"solid""#)])).board
        let count = points(SVGExporter.export(board: board))
        #expect(count > 5_000)
        #expect(count <= 50_000)
    }

    @Test func aBoardFullOfLargeShapesHasALimitedNumberOfLines() throws {
        let one = shape("rectangle", size: 5_000, more: #""fillStyle":"zigzag","strokeStyle":"dotted""#)
        let board = try BoardFile(drawing(Array(repeating: one, count: 12))).board
        let svg = SVGExporter.export(board: board)
        #expect(points(svg) <= 500_000)
        #expect(svg.components(separatedBy: "stroke-width").count > 12)
    }

    @Test func anUnpackedFileIsMeasuredInBytes() throws {
        let packed = LZString.compressToBase64(String(repeating: "日", count: 100))
        #expect(throws: LZString.Failure.tooLarge) { try LZString.decompressFromBase64(packed, maximumBytes: 299) }
        #expect(try LZString.decompressFromBase64(packed, maximumBytes: 300).count == 100)
        let pair = LZString.compressToBase64("✏️🖍️")
        #expect(try LZString.decompressFromBase64(pair, maximumBytes: "✏️🖍️".utf8.count).count == 5)
    }

    @Test func aBoardOfTooManyShapesIsRefused() throws {
        let one = #"{"type":"x"}"#
        let text = #"{"type":"excalidraw","elements":["# + String(repeating: one + ",", count: BoardFile.maximumShapes) + one + "]}"
        #expect(throws: BoardFileError.tooManyShapes) { try BoardFile(Data(text.utf8)) }
    }
}
