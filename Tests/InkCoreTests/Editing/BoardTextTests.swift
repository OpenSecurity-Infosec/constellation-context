import Foundation
import Testing
@testable import InkCore

@MainActor
struct BoardTextTests {
    /// How wide Excalidraw's own letters are, without any margin.
    func trueWidth(_ line: String, font: Int = 5, size: Double = 20) -> Double {
        line.unicodeScalars.reduce(0) { $0 + Double(TextWidths.table[font]?[Int($1.value) - 32] ?? 0) } * size / 1000
    }

    @Test func aTextIsWideEnoughForExcalidrawsLetters() throws {
        for words in ["WWWWWWWWWW", "Guest Wi-Fi", "illi", "MMMM @@@@"] {
            let editor = try Kit.editor()
            let text = try #require(editor.text(editor.write(words)))
            #expect(text.width >= trueWidth(words))
            #expect(text.width <= trueWidth(words) * 1.1 + 1)
            #expect(text.excalidrawFontFamily == 5)
        }
    }

    @Test func aLabelIsWrappedToItsShape() throws {
        let words = "Guest Wi-Fi for everybody in the building"
        for tool in [BoardTool.rectangle, .ellipse, .diamond] {
            let editor = try Kit.editor()
            let box = editor.draw(tool, 0, 0, 160, 60)
            let label = editor.write(words, in: box)
            let text = try #require(editor.text(label))
            let shape = try #require(editor.element(id: box))
            #expect(text.originalText == words)
            #expect(text.text.filter { !$0.isWhitespace } == words.filter { !$0.isWhitespace })
            #expect(text.text.contains("\n"))
            #expect(text.text.components(separatedBy: "\n").allSatisfy { trueWidth($0) <= text.width })
            let room = BoardText.room(in: shape, fontSize: 20)
            #expect(text.width <= room.width && text.height <= room.height)
            #expect(abs(text.y + text.height / 2 - shape.y - shape.height / 2) < 1)
            // Narrower: wrapped again, and still from the same words.
            editor.setSelection([box])
            editor.pointer(.down, 160, shape.height)
            editor.pointer(.up, 130, shape.height)
            #expect(editor.text(label)?.originalText == words)
            #expect(editor.brokenLink == nil)
        }
    }

    @Test func aWordTooLongForItsShapeIsBroken() {
        let lines = BoardText.wrapped("Incomprehensibilities, twice", to: 80, font: 5, size: 20).components(separatedBy: "\n")
        #expect(lines.count > 2)
        #expect(lines.allSatisfy { BoardText.width($0, font: 5, size: 20) <= 80 })
        #expect(lines.joined().filter { $0 != " " } == "Incomprehensibilities,twice")
    }

    @Test func openingALabelAndClosingItChangesNothing() throws {
        let editor = try Kit.editor()
        let box = editor.draw(.rectangle, 0, 0, 120, 60)
        let label = editor.write("Words that need several lines", in: box)
        let before = try editor.file.encoded()
        let revision = editor.revision
        editor.beginTextEditing(hitID: box)
        #expect(editor.editingWords == "Words that need several lines")
        editor.commitText(id: label, text: editor.editingWords)
        #expect(try editor.file.encoded() == before)
        #expect(editor.revision == revision)
    }

    @Test(arguments: ["", "   ", " \n\t "])
    func blankTextLeavesNothing(words: String) throws {
        let editor = try Kit.editor()
        editor.handle(.key(.tool(.text)))
        editor.pointer(.down, 10, 10)
        editor.commitText(id: try #require(editor.editingTextID), text: words)
        #expect(editor.file.board.elements.isEmpty)
        #expect(editor.tool == .select)
        #expect(!editor.canUndo)
        let id = editor.write("Something")
        editor.beginTextEditing(hitID: id)
        editor.commitText(id: id, text: words)
        #expect(editor.text(id)?.isDeleted == true)
        editor.undo()
        #expect(editor.text(id)?.isDeleted == false)
    }

    /// Making a shape taller for its label takes the arrows below it along.
    @Test func arrowsFollowAShapeThatGrewForItsLabel() throws {
        let editor = try Kit.editor()
        let box = editor.draw(.rectangle, 0, 0, 120, 40)
        let arrow = editor.draw(.arrow, 60, 44, 60, 300)
        editor.write("Many words that will not fit in this at all", in: box)
        let height = try #require(editor.element(id: box)).height
        #expect(height > 40)
        #expect(editor.path(arrow)[0].y > height)
        editor.undo()
        #expect(editor.element(id: box)?.height == 40)
        #expect(editor.path(arrow)[0].y == 44)
    }

    @Test func excalidrawsClipboardIsPasted() throws {
        let editor = try Kit.editor()
        let shapes = Kit.rect("x", 5000, 5000, index: "a0") + "," + Kit.rect("y", 5200, 5000, index: "a1")
        for type in ["excalidraw/clipboard", "excalidraw", "excalidraw-api/clipboard"] {
            let outcome = editor.pastePayload(Data(#"{"type":"\#(type)","elements":[\#(shapes)],"files":{}}"#.utf8))
            #expect(outcome.changedIDs.count == 2)
            // Out of sight where it came from, so it lands in the middle.
            #expect(editor.selectionBounds?.center == Point2D(x: 400, y: 300))
        }
        #expect(editor.pastePayload(Data(#"{"type":"other","elements":[1]}"#.utf8)) == EditOutcome())
        let far = #"{"type":"excalidraw","elements":[\#(Kit.rect("x", 1e300, 0, index: "a0"))]}"#
        #expect(editor.pastePayload(Data(far.utf8)).refusal == BoardEditor.pasteRefusal)
        #expect(editor.visibleElements.count == 6)
    }
}
