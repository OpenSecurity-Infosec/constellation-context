import Foundation
import Testing
@testable import InkCore

/// The board Context itself writes: one of each shape. Built with a
/// deterministic editor, so the committed fixture is what a rebuild
/// produces. Run once with CONTEXT_WRITE_FIXTURE=1 to write it.
@MainActor
struct MadeByContextFixtureTests {

    static let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=")!

    func buildBoard() throws -> BoardEditor {
        var tick = 1_700_000_000_000
        var ids = 0
        var nonces = 0
        var seeds: UInt32 = 400
        let editor = BoardEditor(
            file: try BoardEditor.makeEmptyFile(),
            now: { tick += 1000; return tick },
            makeID: { ids += 1; return "context-\(ids)" },
            makeNonce: { nonces += 1; return nonces * 104729 + 17 },
            makeSeed: { seeds += 13; return seeds }
        )
        func draw(_ tool: BoardTool, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
            editor.handle(.key(.tool(tool)))
            editor.handle(.pointer(EditorPointer(phase: .down, point: Point2D(x: x, y: y))))
            editor.handle(.pointer(EditorPointer(phase: .moved, point: Point2D(x: x + w, y: y + h))))
            editor.handle(.pointer(EditorPointer(phase: .up, point: Point2D(x: x + w, y: y + h))))
        }
        draw(.rectangle, 0, 0, 160, 90)
        let box = editor.file.board.elements.last?.id ?? ""
        draw(.ellipse, 220, 0, 140, 90)
        draw(.diamond, 420, 0, 140, 90)
        draw(.line, 0, 150, 160, 40)
        draw(.arrow, 160, 45, 60, 0)
        // Freehand squiggle.
        editor.handle(.key(.tool(.draw)))
        let points = [Point2D(x: 220, y: 150), Point2D(x: 270, y: 190),
                      Point2D(x: 320, y: 145), Point2D(x: 370, y: 185)]
        editor.handle(.pointer(EditorPointer(phase: .down, point: points[0])))
        for point in points.dropFirst() {
            editor.handle(.pointer(EditorPointer(phase: .moved, point: point)))
        }
        editor.handle(.pointer(EditorPointer(phase: .up, point: points[3])))
        // A label inside the rectangle, a free text, and a picture.
        let label = editor.beginNewText(at: Point2D(x: 80, y: 45), containerID: box)
        if let id = label.editingTextID { editor.commitText(id: id, text: "Made by Context") }
        let note = editor.beginNewText(at: Point2D(x: 420, y: 150), containerID: nil)
        if let id = note.editingTextID { editor.commitText(id: id, text: "One of each shape") }
        editor.insertImage(data: Self.tinyPNG, mimeType: "image/png",
                           naturalWidth: 1, naturalHeight: 1, at: Point2D(x: 480, y: 220))
        return editor
    }

    @Test func madeByContextFixtureHasOneOfEachShape() throws {
        let editor = try buildBoard()
        let kinds = Set(editor.file.board.elements.filter { !$0.isDeleted }.map(\.kind))
        #expect(kinds == [.shape, .arrow, .stroke, .text, .image])
        let shapeKinds = Set(editor.file.board.elements.compactMap { element -> ShapeKind? in
            if case .shape(let shape) = element { return shape.shapeKind }
            return nil
        })
        #expect(shapeKinds == [.rectangle, .ellipse, .diamond, .line])

        let data = try editor.file.encoded()
        if ProcessInfo.processInfo.environment["CONTEXT_WRITE_FIXTURE"] == "1" {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Fixtures/made-by-context.excalidraw")
            try data.write(to: url)
        }
        let reopened = try BoardFile(data)
        #expect(reopened.board.elements.count == editor.file.board.elements.count)
    }
}
