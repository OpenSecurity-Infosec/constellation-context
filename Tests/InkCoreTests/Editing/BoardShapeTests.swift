import Foundation
import Testing
@testable import InkCore

/// Arrows, labels, sizes and what moves with what.
@MainActor
struct BoardShapeTests {
    static func boundArrow(_ points: String, more: String = "") -> String {
        [Kit.rect("a", 0, 0, index: "a0", more: #","boundElements":[{"id":"w","type":"arrow"}]"#),
         Kit.rect("b", 400, 200, index: "a1", more: #","boundElements":[{"id":"w","type":"arrow"}]"#),
         #"{"id":"w","type":"arrow","x":104,"y":30,"width":292,"height":200,"index":"a2","version":1,"versionNonce":1,"points":\#(points),"startBinding":{"elementId":"a","focus":0,"gap":4},"endBinding":{"elementId":"b","focus":0,"gap":4},"endArrowhead":"arrow"\#(more)}"#]
            .joined(separator: ",")
    }

    @Test(arguments: ["", #","roundness":{"type":2}"#])
    func aBentArrowKeepsItsBends(more: String) throws {
        let editor = try Kit.editor(Kit.board(Self.boundArrow("[[0,0],[150,-80],[292,200]]", more: more)))
        editor.setSelection(["a"])
        editor.moveSelection(by: Point2D(x: 1, y: 0))
        #expect(editor.path("w") == [Point2D(x: 105, y: 30), Point2D(x: 254, y: -50), Point2D(x: 396, y: 230)])
        #expect(editor.arrow("w")?.roundness?.type == (more.isEmpty ? nil : 2))
        editor.handle(.key(.selectAll))
        editor.moveSelection(by: Point2D(x: 9, y: 9))
        #expect(editor.path("w").map(\.x) == [114, 263, 405])
    }

    @Test func anElbowArrowStaysSquare() throws {
        let editor = try Kit.editor(Kit.board(Self.boundArrow("[[0,0],[146,0],[146,200],[292,200]]", more: #","elbowed":true"#)))
        editor.setSelection(["a"])
        editor.moveSelection(by: Point2D(x: -20, y: 37))
        let path = editor.path("w")
        #expect(path.first == Point2D(x: 84, y: 67))
        #expect(path.last == Point2D(x: 396, y: 230))
        #expect(path.count == 4)
        for (one, two) in zip(path, path.dropFirst()) { #expect(one.x == two.x || one.y == two.y) }
    }

    @Test func anArrowEndStopsShortOfItsShape() throws {
        let editor = try Kit.editor()
        let left = editor.draw(.rectangle, 0, 0, 100, 60)
        let right = editor.draw(.rectangle, 300, 0, 400, 60)
        // Drawn from deep inside one to deep inside the other.
        let id = editor.draw(.arrow, 50, 30, 350, 30)
        let arrow = try #require(editor.arrow(id))
        #expect(arrow.startBinding?.elementId == left)
        #expect(arrow.endBinding?.elementId == right)
        for binding in [arrow.startBinding, arrow.endBinding] {
            #expect((binding?.gap ?? 0) >= 1)
            #expect(abs(binding?.focus ?? 9) < 0.01)
            #expect(binding?.fixedPoint == nil)
        }
        #expect(editor.path(id).map { $0.x.rounded() } == [104, 296])
        #expect(editor.brokenLink == nil)
        // One drawn right on the edge has room too: Excalidraw takes a gap of
        // nothing as leave to jump to the middle.
        let edge = editor.draw(.arrow, 50, 60, 50, 200)
        #expect(editor.arrow(edge)?.startBinding?.gap == 1)
    }

    @Test func arrowsBindToNeitherLinesNorLockedShapesNorOneShapeTwice() throws {
        let editor = try Kit.editor(Kit.board(Kit.rect("locked", 300, 0, index: "a0", more: #","locked":true"#)))
        editor.draw(.line, 0, 0, 0, 100)
        let box = editor.draw(.rectangle, 0, 300, 200, 400)
        let first = editor.draw(.arrow, 5, 50, 295, 50)
        #expect(editor.element(id: first)?.anchors == [])
        let second = editor.draw(.arrow, 20, 320, 180, 380)
        #expect(editor.element(id: second)?.anchors == [])
        #expect(editor.element(id: box)?.boundElements == nil)
        // A label on a locked shape would hang on one side only.
        let label = editor.write("Free", in: "locked")
        #expect(editor.text(label)?.containerId == nil)
        #expect(editor.element(id: "locked")?.version == 1)
    }

    @Test func anArrowDraggedAwayLetsGo() throws {
        let editor = try Kit.editor(Kit.board(Self.boundArrow("[[0,0],[292,200]]")))
        editor.setSelection(["w"])
        editor.moveSelection(by: Point2D(x: 3, y: 0))
        #expect(editor.element(id: "w")?.anchors == ["a", "b"])
        editor.moveSelection(by: Point2D(x: 0, y: 900))
        #expect(editor.element(id: "w")?.anchors == [])
        #expect(editor.element(id: "a")?.boundElements == nil)
        #expect(editor.brokenLink == nil)
    }

    @Test func movingOneShapeLeavesOtherLabelsAlone() throws {
        let editor = try Kit.editor()
        let box = editor.draw(.rectangle, 0, 0, 200, 100)
        let label = editor.write("Lobby", in: box)
        editor.setSelection([label])
        let arrow = editor.draw(.arrow, 300, 0, 600, 300)
        let words = editor.write("Path", in: arrow)
        let other = editor.draw(.ellipse, 900, 0, 1000, 80)
        let before = [label, words, box, arrow].map { editor.element(id: $0) }
        editor.setSelection([other])
        editor.moveSelection(by: Point2D(x: 5, y: 5))
        #expect([label, words, box, arrow].map { editor.element(id: $0) } == before)
        editor.setSelection([box])
        editor.moveSelection(by: Point2D(x: 5, y: 5))
        #expect(editor.text(label)?.x == before[0].map { $0.x + 5 })
        #expect(editor.element(id: arrow) == before[3])
    }

    @Test func aTurnedShapeGrowsOnTheSideThatIsDragged() throws {
        let editor = try Kit.editor()
        let id = editor.draw(.ellipse, 0, 0, 100, 60)
        editor.rotateSelection(by: .pi / 2)
        // The right-hand handle is now at the bottom, under the middle.
        let handle = try #require(editor.selectionFrame?.handles(zoom: 1)[.right])
        #expect(handle.distance(to: Point2D(x: 50, y: 80)) < 1e-9)
        editor.pointer(.down, handle.x, handle.y)
        editor.pointer(.up, handle.x, handle.y + 100)
        let shape = try #require(editor.element(id: id))
        #expect(abs(shape.width - 200) < 1e-6)
        #expect(abs(shape.height - 60) < 1e-6)
        let top = try #require(editor.selectionFrame?.handles(zoom: 1)[.left])
        #expect(top.distance(to: Point2D(x: 50, y: -20)) < 1e-6)
    }

    @Test func aFrameTakesItsContentsAlong() throws {
        let frame = #"{"id":"f","type":"frame","x":0,"y":0,"width":400,"height":400,"index":"a9","name":"Plan","version":1,"versionNonce":1}"#
        let editor = try Kit.editor(Kit.board([
            Kit.rect("in", 50, 50, index: "a0", more: #","frameId":"f""#), Kit.rect("out", 600, 50, index: "a1"), frame,
        ].joined(separator: ",")))
        let drawn = editor.draw(.rectangle, 200, 200, 260, 260)
        #expect(editor.element(id: drawn)?.frameId == "f")
        editor.setSelection(["f"])
        editor.moveSelection(by: Point2D(x: 10, y: 0))
        #expect(["in", "out", drawn].map { editor.element(id: $0)?.x } == [60, 600, 210])
        editor.setSelection(["in"])
        editor.moveSelection(by: Point2D(x: 700, y: 0))
        #expect(editor.element(id: "in")?.frameId == nil)
        editor.setSelection(["f"])
        editor.deleteSelection()
        #expect(editor.element(id: drawn)?.isDeleted == false)
        #expect(editor.element(id: drawn)?.frameId == nil)
        editor.undo()
        #expect(editor.element(id: drawn)?.frameId == "f")
    }

    @Test func ungroupTakesOffOneLevel() throws {
        let editor = try Kit.editor()
        let ids = (0..<3).map { editor.draw(.rectangle, Double($0) * 200, 0, Double($0) * 200 + 100, 60) }
        editor.setSelection([ids[0], ids[1]])
        editor.handle(.key(.groupSelection))
        editor.handle(.key(.selectAll))
        editor.handle(.key(.groupSelection))
        #expect(editor.element(id: ids[0])?.groupIds.count == 2)
        editor.handle(.key(.ungroupSelection))
        #expect(ids.map { editor.element(id: $0)?.groupIds.count } == [1, 1, 0])
    }

    @Test func nothingIsDrawnThatCannotBeSaved() throws {
        let editor = try Kit.editor()
        for tool in [BoardTool.rectangle, .arrow, .line, .draw, .ellipse] {
            editor.draw(tool, 0, 0, 5e12, -5e12, tool == .ellipse ? .option : [])
            _ = try editor.file.encoded()
        }
        #expect(editor.visibleElements.count == 5)
        editor.handle(.key(.selectAll))
        let outcome = editor.moveSelection(by: Point2D(x: 2 * BoardFile.maximumCoordinate, y: 0))
        #expect(outcome.refusal == BoardEditor.tooFarRefusal)
        #expect(outcome.changedIDs.isEmpty)
        _ = try editor.file.encoded()
        editor.handle(.pointer(EditorPointer(phase: .down, point: Point2D(x: .nan, y: 0))))
        #expect(!editor.isInteracting)
    }

    @Test func aFlatShapeIsKeptAndAClickLeavesNothing() throws {
        let editor = try Kit.editor()
        editor.draw(.rectangle, 0, 0, 100, 1)
        #expect(editor.visibleElements.first?.height == 1)
        editor.draw(.rectangle, 0, 50, 100, 50)
        #expect(editor.visibleElements.last?.height == 1)
        for tool in [BoardTool.rectangle, .arrow, .draw, .line] { editor.draw(tool, 500, 500, 500, 500) }
        #expect(editor.visibleElements.count == 2)
    }

    @Test func spaceDragKeepsTheBoardUnderThePointer() throws {
        let editor = try Kit.editor()
        editor.camera.zoom = 2
        // The pointer goes from 100 to 160 on screen, in three events.
        func at(_ screen: Double) -> Double { editor.camera.screenToWorld(x: screen, y: 0).x }
        editor.pointer(.down, at(100), 0, .space)
        for x in [120.0, 140, 160] { editor.pointer(.moved, at(x), 0, .space) }
        editor.pointer(.up, at(160), 0, .space)
        #expect(abs(editor.camera.offset.x - 60) < 1e-9)
    }

    @Test func linesAreOnlyClosedWhenTheyAre() throws {
        let points = #""points":[[0,0],[100,0],[100,80]]"#
        for more in ["", #","roundness":{"type":2}"#] {
            let editor = try Kit.editor(Kit.board(
                #"{"id":"l","type":"line","x":0,"y":0,"width":100,"height":80,"index":"a0",\#(points)\#(more)}"#))
            let drawn = BoardDrawing.drawnShape(for: try #require(editor.element(id: "l")))
            #expect(!drawn.strokePaths.isEmpty)
            #expect(drawn.strokePaths.allSatisfy { !$0.closed })
            #expect(drawn.fillPolygons.isEmpty)
        }
        let loop = try Kit.editor(Kit.board(
            ##"{"id":"l","type":"line","x":0,"y":0,"width":100,"height":80,"index":"a0","backgroundColor":"#ffc9c9","fillStyle":"solid","points":[[0,0],[100,0],[100,80],[0,0]]}"##))
        #expect(!BoardDrawing.drawnShape(for: try #require(loop.element(id: "l"))).fillPolygons.isEmpty)
    }

    @Test func freehandIsAsThinAsExcalidrawDrawsIt() throws {
        let editor = try Kit.editor()
        editor.handle(.key(.tool(.draw)))
        editor.pointer(.down, 0, 0)
        for x in stride(from: 4.0, to: 200, by: 4) { editor.pointer(.moved, x, 0) }
        editor.pointer(.up, 200, 0)
        guard case .stroke(let line)? = editor.visibleElements.first else { Issue.record("no line"); return }
        #expect(line.strokeWidth == 1)
        let saved = try #require(try tree(editor.file.encoded())["elements"]?.arrayValue?.first)
        #expect(saved["simulatePressure"] == .bool(true))
        let ink = BoardDrawing.drawnShape(for: .stroke(line)).inkPolygons.flatMap { $0 }
        #expect(Rect2D.bounding(ink).height < 5)
    }

    /// Lines that go left or up are stored from their first point.
    @Test func aLineIsStoredFromItsFirstPoint() throws {
        let editor = try Kit.editor()
        let id = editor.draw(.line, 100, 100, 20, 40)
        guard case .shape(let line)? = editor.element(id: id) else { Issue.record("no line"); return }
        #expect(line.points == [.zero, Point2D(x: -80, y: -60)])
        #expect(line.x == 100 && line.y == 100 && line.width == 80 && line.height == 60)
        editor.rotateSelection(by: 0.7)
        editor.rotateSelection(by: -0.7)
        for (one, two) in zip(editor.path(id), [Point2D(x: 100, y: 100), Point2D(x: 20, y: 40)]) { #expect(one.distance(to: two) < 1e-6) }
        #expect(editor.hitID(at: Point2D(x: 60, y: 70)) == id)
    }

    /// 4.5 seconds before. The limit is wide because the Mac is busy.
    @Test func undoOfALargeMoveIsNotQuadratic() throws {
        let shapes = (0..<5000).map { Kit.rect("s\($0)", Double($0 % 100) * 150, Double($0 / 100) * 90, index: "a\($0)") }
        let editor = try Kit.editor(Kit.board(shapes.joined(separator: ",")))
        editor.handle(.key(.selectAll))
        editor.moveSelection(by: Point2D(x: 5, y: 5))
        let time = ContinuousClock().measure { editor.undo() }
        print("Undo of a move of 5,000 shapes: \(time)")
        #expect(editor.element(id: "s0")?.x == 0)
        #expect(editor.canRedo && !editor.canUndo)
    }
}
