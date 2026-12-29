import Foundation
import Testing
@testable import InkCore

@MainActor
struct BoardEditorTests {
    // Deterministic generators: every run makes the same board.
    func makeEditor(_ data: Data? = nil) throws -> BoardEditor {
        let file = data == nil ? try BoardEditor.makeEmptyFile() : try BoardFile(data!)
        var tick = 1_700_000_000_000
        var ids = 0
        var nonces = 0
        var seeds: UInt32 = 100
        return BoardEditor(
            file: file,
            now: { tick += 1000; return tick },
            makeID: { ids += 1; return "made-\(ids)" },
            makeNonce: { nonces += 1; return nonces * 7919 + 13 },
            makeSeed: { seeds += 7; return seeds }
        )
    }

    @discardableResult
    func draw(_ editor: BoardEditor, tool: BoardTool, from start: Point2D, to end: Point2D,
              modifiers: EditorModifiers = []) -> EditOutcome {
        editor.handle(.key(.tool(tool)))
        editor.handle(.pointer(EditorPointer(phase: .down, point: start, modifiers: modifiers)))
        editor.handle(.pointer(EditorPointer(phase: .moved, point: end, modifiers: modifiers)))
        return editor.handle(.pointer(EditorPointer(phase: .up, point: end, modifiers: modifiers)))
    }

    func rect(_ editor: BoardEditor, x: Double = 0, y: Double = 0, w: Double = 100, h: Double = 60) {
        draw(editor, tool: .rectangle, from: Point2D(x: x, y: y), to: Point2D(x: x + w, y: y + h))
    }

    func findArrowID(in editor: BoardEditor) throws -> String {
        let arrow = try #require(editor.file.board.elements.first { if case .arrow = $0 { return true }; return false })
        return arrow.id
    }

    // MARK: Drawing basics

    @Test func drawingARectangleSelectsItAndReturnsToSelect() throws {
        let editor = try makeEditor()
        let outcome = draw(editor, tool: .rectangle, from: Point2D(x: 10, y: 20), to: Point2D(x: 110, y: 80))
        #expect(editor.file.board.elements.count == 1)
        let element = try #require(editor.element(id: outcome.changedIDs.first ?? ""))
        guard case .shape(let shape) = element else { Issue.record("not a shape"); return }
        #expect(shape.shapeKind == .rectangle)
        #expect(shape.x == 10 && shape.y == 20 && shape.width == 100 && shape.height == 60)
        #expect(shape.version == 1)
        #expect(shape.versionNonce != 0)
        #expect(shape.updated > 0)
        #expect(editor.tool == .select)
        #expect(editor.selection == [element.id])
    }

    @Test func shiftMakesASquareAndOptionDrawsFromTheMiddle() throws {
        let editor = try makeEditor()
        draw(editor, tool: .ellipse, from: Point2D(x: 0, y: 0), to: Point2D(x: 90, y: 30), modifiers: [.shift])
        let ellipse = try #require(editor.file.board.elements.first)
        #expect(ellipse.width == 90 && ellipse.height == 90)

        let editor2 = try makeEditor()
        draw(editor2, tool: .rectangle, from: Point2D(x: 100, y: 100), to: Point2D(x: 150, y: 130), modifiers: [.option])
        let rect = try #require(editor2.file.board.elements.first)
        #expect(rect.x == 50 && rect.y == 70 && rect.width == 100 && rect.height == 60)
    }

    @Test func aTinyDragDrawsNothing() throws {
        let editor = try makeEditor()
        draw(editor, tool: .rectangle, from: Point2D(x: 0, y: 0), to: Point2D(x: 1, y: 1))
        #expect(editor.file.board.elements.isEmpty)
        #expect(!editor.canUndo)
    }

    @Test func movingRaisesVersionAndChangesNonce() throws {
        let editor = try makeEditor()
        rect(editor)
        let id = try #require(editor.file.board.elements.first).id
        let before = try #require(editor.element(id: id))
        let outcome = editor.handle(.key(.nudge(x: 5, y: 0)))
        let after = try #require(editor.element(id: id))
        #expect(outcome.changedIDs == [id])
        #expect(after.x == before.x + 5)
        #expect(after.version == before.version + 1)
        #expect(after.versionNonce != before.versionNonce)
        #expect(after.updated > before.updated)
    }

    @Test func deleteKeepsTheShapeAsTombstoneAndUndoBringsItBackHigher() throws {
        let editor = try makeEditor()
        rect(editor)
        let id = try #require(editor.file.board.elements.first).id
        editor.handle(.key(.deleteSelection))
        var element = try #require(editor.element(id: id))
        #expect(element.isDeleted)
        #expect(editor.file.board.elements.count == 1)
        let deletedVersion = element.version
        editor.handle(.key(.undo))
        element = try #require(editor.element(id: id))
        #expect(!element.isDeleted)
        #expect(element.version > deletedVersion)
        editor.handle(.key(.redo))
        element = try #require(editor.element(id: id))
        #expect(element.isDeleted)
    }

    @Test func aPresentationHitsTheVisibleShapeEvenWhenLocked() throws {
        let json = ##"""
        {"type":"excalidraw","version":2,"elements":[
          {"id":"back","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a0"},
          {"id":"front","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a1","locked":true},
          {"id":"invisible","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a2","locked":true,"opacity":0},
          {"id":"noInk","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a3","locked":true,"strokeColor":"transparent","backgroundColor":"transparent"},
          {"id":"clear","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a4","locked":true,"strokeColor":"#abc0","backgroundColor":"#abc12300"},
          {"id":"open","type":"line","x":0,"y":0,"width":100,"height":0,"points":[[0,0],[100,0]],"index":"a5","locked":true,"strokeColor":"transparent","backgroundColor":"#ffffff"},
          {"id":"direction","type":"arrow","x":0,"y":0,"width":100,"height":0,"points":[[0,0],[100,0]],"index":"a6","locked":true,"strokeColor":"transparent","backgroundColor":"#ffffff"}
        ]}
        """##
        let editor = try makeEditor(Data(json.utf8)), point = Point2D(x: 50, y: 0)
        #expect(editor.visibleElements.count == 7)
        #expect(editor.presentedID(at: point, in: Rect2D(x: 0, y: 0, width: 100, height: 100)) == "front")
        #expect(editor.hitID(at: point) == "back")
        #expect(editor.selection.isEmpty)
    }

    @Test func aClippedForegroundDoesNotWinByHitTolerance() throws {
        let json = #"""
        {"type":"excalidraw","version":2,"elements":[
          {"id":"visible","type":"rectangle","x":0,"y":0,"width":100,"height":60,"index":"a0"},
          {"id":"clipped","type":"rectangle","x":0,"y":0,"width":47,"height":60,"index":"a1"}
        ]}
        """#
        let editor = try makeEditor(Data(json.utf8)), point = Point2D(x: 50.5, y: 0)
        editor.camera = Camera2D(offset: .zero, zoom: 2)
        #expect(editor.presentedID(at: point, in: Rect2D(x: 0, y: 0, width: 100, height: 60)) == "clipped")
        #expect(editor.presentedID(at: point, in: Rect2D(x: 50, y: 0, width: 50, height: 60)) == "visible")
    }

    @Test func presentationClipsDiagonalPathsAndIncludesFilledLoops() throws {
        let json = ##"""
        {"type":"excalidraw","version":2,"elements":[
          {"id":"loop","type":"line","x":0,"y":0,"width":100,"height":100,"points":[[0,0],[100,0],[100,100],[0,100],[0,0]],"index":"a0","strokeColor":"transparent","backgroundColor":"#ffffff","fillStyle":"solid"},
          {"id":"diagonal","type":"line","x":0,"y":100,"width":100,"height":100,"points":[[0,0],[100,-100]],"index":"a1","strokeColor":"#111111"}
        ]}
        """##
        let editor = try makeEditor(Data(json.utf8)), point = Point2D(x: 56, y: 56)
        let whole = Rect2D(x: 0, y: 0, width: 100, height: 100), clipped = Rect2D(x: 55, y: 55, width: 45, height: 45)
        #expect(editor.presentedID(at: point, in: whole) == "diagonal")
        #expect(editor.presentedID(at: point, in: clipped) == "loop")
        #expect(editor.hitID(at: point) == "diagonal")
    }

    @Test func presentationFollowsTheCurveAndTheFilledArrowheadBeyondTheShaft() throws {
        let json = #"""
        {"type":"excalidraw","version":2,"elements":[
          {"id":"curve","type":"line","x":0,"y":0,"width":320,"height":320,"points":[[0,0],[320,0],[320,320]],"index":"a0","roughness":0,"roundness":{"type":2},"strokeWidth":2},
          {"id":"head","type":"arrow","x":0,"y":0,"width":100,"height":0,"points":[[0,0],[100,0]],"index":"a1","endArrowhead":"triangle","strokeWidth":4}
        ]}
        """#
        let editor = try makeEditor(Data(json.utf8))
        editor.camera = Camera2D(offset: .zero, zoom: 2)
        let near = Rect2D(x: 140, y: -5, width: 40, height: 70), above = Rect2D(x: 140, y: -30, width: 40, height: 20)
        #expect(editor.presentedID(at: Point2D(x: 160, y: 0), in: near) == nil)
        #expect(editor.presentedID(at: Point2D(x: 160, y: -20), in: above) == "curve")
        let below = Rect2D(x: 0, y: 3, width: 100, height: 100)
        #expect(editor.presentedID(at: Point2D(x: 85, y: 6), in: below) == "head")
        #expect(editor.presentedBounds(of: "head")?.intersects(below) == true)
    }

    @Test func aVisibleCurveSurvivesThePresentationPaintersTileFilter() throws {
        let json = #"""
        {"type":"excalidraw","version":2,"elements":[
          {"id":"curve","type":"line","x":0,"y":0,"width":1600,"height":1600,"points":[[0,0],[1600,0],[1600,1600]],"index":"a0","roughness":0,"roundness":{"type":2},"strokeWidth":2}
        ]}
        """#
        let file = try BoardFile(Data(json.utf8)), editor = BoardEditor(file: file, presenting: true)
        editor.camera = Camera2D(offset: .zero, zoom: 2)
        let viewport = Rect2D(x: 720, y: -370, width: 160, height: 300)
        let tile = viewport.expanded(by: 60 / editor.camera.zoom + 20)
        #expect(editor.shapes(in: tile).map(\.id) == ["curve"])
        #expect(editor.presentedID(at: Point2D(x: 800, y: -100), in: viewport) == "curve")
        #expect(BoardEditor(file: file).shapes(in: tile).isEmpty)
    }

    @Test func lockedShapesStayPut() throws {
        let json = #"{"type":"excalidraw","version":2,"elements":[{"id":"lock1","type":"rectangle","x":0,"y":0,"width":10,"height":10,"index":"a0","locked":true}]}"#
        let editor = try makeEditor(Data(json.utf8))
        let outcome = editor.handle(.key(.selectAll))
        #expect(editor.selection.isEmpty)
        #expect(outcome.changedIDs.isEmpty)
        editor.handle(.key(.nudge(x: 9, y: 0)))
        #expect(editor.element(id: "lock1")?.x == 0)
        #expect(!editor.canUndo)
    }

    @Test func unreadableShapesAreNotDrawnSelectedOrChanged() throws {
        let json = #"{"type":"excalidraw","version":2,"elements":[{"id":"bad1","type":"rectangle","x":"wide","y":0,"width":10,"height":10,"index":"a0"},{"id":"good1","type":"rectangle","x":50,"y":0,"width":10,"height":10,"index":"a1"}]}"#
        let editor = try makeEditor(Data(json.utf8))
        #expect(editor.file.unreadableShapes == ["bad1"])
        editor.handle(.key(.selectAll))
        #expect(editor.selection == ["good1"])
        editor.handle(.key(.nudge(x: 3, y: 0)))
        let bad = try #require(editor.element(id: "bad1"))
        #expect(bad.version == 1)
        let saved = try tree(editor.file.encoded())
        let elements = try #require(saved["elements"]?.arrayValue)
        #expect(elements[0]["x"] == .string("wide"))
    }

    // MARK: Arrows stay attached

    @Test func aNewArrowBindsToShapesAtBothEnds() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let left = try #require(editor.file.board.elements.first).id
        rect(editor, x: 300, y: 0)
        let right = try #require(editor.file.board.elements.last).id
        draw(editor, tool: .arrow, from: Point2D(x: 100, y: 30), to: Point2D(x: 300, y: 30))
        let arrowID = try findArrowID(in: editor)
        let arrow = try #require(editor.element(id: arrowID))
        guard case .arrow(let value) = arrow else { Issue.record("not an arrow"); return }
        #expect(value.startBinding?.elementId == left)
        #expect(value.endBinding?.elementId == right)
        for shapeID in [left, right] {
            let shape = try #require(editor.element(id: shapeID))
            #expect(shape.boundElements?.contains { $0.id == arrowID && $0.type == .arrow } == true)
        }
        // Moving the left shape moves the arrow's start with it.
        editor.setSelection([left])
        editor.handle(.key(.nudge(x: 10, y: 0)))
        let moved = try #require(editor.element(id: arrowID))
        guard case .arrow(let movedArrow) = moved else { Issue.record("not an arrow"); return }
        let endpoints = ShapeSnapper.worldEndpoints(of: movedArrow)
        #expect(endpoints.start.x == 110)
        #expect(movedArrow.startBinding?.elementId == left)
    }

    @Test func deletingAShapeLetsGoOfItsArrows() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let left = try #require(editor.file.board.elements.first).id
        rect(editor, x: 300, y: 0)
        let right = try #require(editor.file.board.elements.last).id
        draw(editor, tool: .arrow, from: Point2D(x: 100, y: 30), to: Point2D(x: 300, y: 30))
        let arrowID = try findArrowID(in: editor)
        editor.setSelection([left])
        editor.handle(.key(.deleteSelection))
        let arrow = try #require(editor.element(id: arrowID))
        guard case .arrow(let value) = arrow else { Issue.record("not an arrow"); return }
        #expect(value.startBinding == nil)
        #expect(value.endBinding?.elementId == right)
        #expect(editor.element(id: right)?.boundElements?.contains { $0.id == arrowID } == true)
    }

    @Test func boundTextMovesWithItsShape() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0, w: 200, h: 100)
        let box = try #require(editor.file.board.elements.first).id
        let begun = editor.beginNewText(at: Point2D(x: 100, y: 50), containerID: box)
        let textID = try #require(begun.editingTextID)
        editor.commitText(id: textID, text: "Lobby")
        let label = try #require(editor.element(id: textID))
        let labelX = label.x
        editor.setSelection([box])
        editor.handle(.key(.nudge(x: 7, y: 0)))
        #expect(editor.element(id: textID)?.x == labelX + 7)
        #expect(editor.element(id: box)?.boundElements?.contains { $0.id == textID && $0.type == .text } == true)
    }

    // MARK: Text

    @Test func textCanBeCreatedEndedAndCleared() throws {
        let editor = try makeEditor()
        let begun = editor.beginNewText(at: Point2D(x: 5, y: 5), containerID: nil)
        let id = try #require(begun.editingTextID)
        editor.commitText(id: id, text: "Hello board")
        guard case .text(let value) = try #require(editor.element(id: id)) else { Issue.record("not text"); return }
        #expect(value.text == "Hello board")
        #expect(value.width > 10)

        // Clearing an existing text deletes it, undoably.
        editor.beginTextEditing(hitID: id)
        editor.commitText(id: id, text: "")
        #expect(editor.element(id: id)?.isDeleted == true)
        editor.handle(.key(.undo))
        #expect(editor.element(id: id)?.isDeleted == false)
    }

    @Test func obsidianTextEditsAreRefusedInOneSentence() throws {
        let drawing = #"{"type":"excalidraw","version":2,"elements":[{"id":"t1","type":"text","x":0,"y":0,"width":50,"height":25,"index":"a0","text":"Old words","originalText":"Old words","fontSize":20,"fontFamily":1,"textAlign":"left","verticalAlign":"top"}]}"#
        let markdown = "Note\n\n## Drawing\n```json\n\(drawing)\n```\n"
        let editor = try makeEditor(Data(markdown.utf8))
        #expect(editor.isObsidian)
        let refused = editor.beginTextEditing(hitID: "t1")
        #expect(refused.refusal == BoardEditor.textEditRefusal)
        #expect(refused.editingTextID == nil)
        let refusedNew = editor.beginNewText(at: Point2D(x: 1, y: 1), containerID: nil)
        #expect(refusedNew.refusal != nil)
        guard case .text(let value) = try #require(editor.element(id: "t1")) else { Issue.record("not text"); return }
        #expect(value.text == "Old words")
    }

    // MARK: Groups, order, duplicate

    @Test func groupMovesTogetherAndUngroupFreesThem() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let first = try #require(editor.file.board.elements.first).id
        rect(editor, x: 200, y: 0)
        let second = try #require(editor.file.board.elements.last).id
        editor.setSelection([first, second])
        editor.handle(.key(.groupSelection))
        #expect(editor.element(id: first)?.groupIds.isEmpty == false)
        #expect(editor.element(id: first)?.groupIds == editor.element(id: second)?.groupIds)
        editor.handle(.key(.nudge(x: 4, y: 0)))
        #expect(editor.element(id: first)?.x == 4)
        #expect(editor.element(id: second)?.x == 204)
        editor.handle(.key(.ungroupSelection))
        #expect(editor.element(id: first)?.groupIds.isEmpty == true)
    }

    @Test func bringToFrontReordersAndRaisesVersions() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let first = try #require(editor.file.board.elements.first).id
        rect(editor, x: 200, y: 0)
        let second = try #require(editor.file.board.elements.last).id
        let firstVersion = editor.element(id: first)?.version ?? 0
        let secondVersion = editor.element(id: second)?.version ?? 0
        editor.setSelection([first])
        let outcome = editor.bringToFront()
        #expect(editor.file.board.elements.last?.id == first)
        // updateIndexes moves as few indexes as it can, so one of the two
        // shapes is raised; the order change is what other people need.
        #expect((editor.element(id: first)?.version ?? 0) + (editor.element(id: second)?.version ?? 0)
            > firstVersion + secondVersion)
        #expect(!outcome.changedIDs.isEmpty)
        #expect(editor.file.board.elements.first?.id == second)
    }

    @Test func duplicateMakesFreshIdsAndSelectsThem() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let original = try #require(editor.file.board.elements.first).id
        editor.handle(.key(.duplicateSelection))
        #expect(editor.file.board.elements.count == 2)
        let copy = try #require(editor.file.board.elements.last)
        #expect(copy.id != original)
        #expect(copy.x == 16 && copy.y == 16)
        #expect(editor.selection == [copy.id])
    }

    // MARK: Selective undo

    @Test func undoLeavesWhatSomebodyElseChangedSince() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let box = try #require(editor.file.board.elements.first).id
        rect(editor, x: 300, y: 0)
        let other = try #require(editor.file.board.elements.last).id
        draw(editor, tool: .arrow, from: Point2D(x: 100, y: 30), to: Point2D(x: 300, y: 30))
        let arrowID = try findArrowID(in: editor)

        // We move the left box; the arrow follows in the same step.
        editor.setSelection([box])
        editor.handle(.key(.nudge(x: 20, y: 0)))

        // Somebody else moves the same box further, and we take their shape in.
        var remoteFile = try BoardFile(editor.file.encoded())
        guard let remoteIndex = remoteFile.board.elements.firstIndex(where: { $0.id == box }) else {
            Issue.record("remote box missing"); return
        }
        remoteFile.board.elements[remoteIndex].x += 50
        remoteFile.board.elements[remoteIndex].version += 1
        remoteFile.board.elements[remoteIndex].versionNonce = 424242
        try editor.applyRemote(data: remoteFile.encoded())
        let theirs = editor.element(id: box)?.x ?? -1

        // Undo rolls back our arrow reroute, but not their move of the box.
        editor.handle(.key(.undo))
        #expect(editor.element(id: box)?.x == theirs)
        let arrow = try #require(editor.element(id: arrowID))
        guard case .arrow(let value) = arrow else { Issue.record("not an arrow"); return }
        let endpoints = ShapeSnapper.worldEndpoints(of: value)
        #expect(endpoints.start.x == 100)
        #expect(value.startBinding?.elementId == box)
        _ = other
    }

    @Test func redoIsSkippedWhereSomebodyElseChanged() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let box = try #require(editor.file.board.elements.first).id
        editor.handle(.key(.nudge(x: 10, y: 0)))
        editor.handle(.key(.undo))
        #expect(editor.element(id: box)?.x == 0)

        var remoteFile = try BoardFile(editor.file.encoded())
        guard let remoteIndex = remoteFile.board.elements.firstIndex(where: { $0.id == box }) else {
            Issue.record("remote box missing"); return
        }
        remoteFile.board.elements[remoteIndex].x = 99
        remoteFile.board.elements[remoteIndex].version += 1
        remoteFile.board.elements[remoteIndex].versionNonce = 777
        try editor.applyRemote(data: remoteFile.encoded())

        editor.handle(.key(.redo))
        #expect(editor.element(id: box)?.x == 99)
    }

    // MARK: Pictures and clipboard

    static let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=")!

    @Test func picturesAreStoredAsFilesAndUndone() throws {
        let editor = try makeEditor()
        let outcome = editor.insertImage(data: Self.tinyPNG, mimeType: "image/png",
                                         naturalWidth: 1, naturalHeight: 1, at: Point2D(x: 40, y: 40))
        #expect(outcome.refusal == nil)
        #expect(editor.file.boardElementsImagesOnly().count == 1)
        let image = try #require(editor.file.board.elements.first)
        guard case .image(let value) = image else { Issue.record("not an image"); return }
        #expect(editor.file.board.files[value.fileId]?.dataURL.hasPrefix("data:image/png;base64,") == true)
        editor.handle(.key(.undo))
        #expect(editor.element(id: value.id)?.isDeleted == true)
        // The bytes stay: a copy of the board somewhere may still show them.
        #expect(editor.file.board.files[value.fileId] != nil)
    }

    @Test func oversizedPicturesAreRefused() throws {
        let editor = try makeEditor()
        let outcome = editor.insertImage(data: Data(count: BoardEditor.maximumImageBytes + 1),
                                         mimeType: "image/png", naturalWidth: 10, naturalHeight: 10,
                                         at: Point2D(x: 0, y: 0))
        #expect(outcome.refusal != nil)
        #expect(editor.file.board.elements.isEmpty)
    }

    @Test func copyAndPasteUseExcalidrawFormatWithRemappedBindings() throws {
        let editor = try makeEditor()
        rect(editor, x: 0, y: 0)
        let left = try #require(editor.file.board.elements.first).id
        rect(editor, x: 300, y: 0)
        let right = try #require(editor.file.board.elements.last).id
        draw(editor, tool: .arrow, from: Point2D(x: 100, y: 30), to: Point2D(x: 300, y: 30))
        editor.handle(.key(.selectAll))
        let copied = editor.handle(.key(.copySelection)).copiedData
        let payload = try #require(copied)
        let text = String(decoding: payload, as: UTF8.self)
        #expect(text.contains(#""type":"excalidraw""#))

        let editor2 = try makeEditor()
        let pasted = editor2.handle(.key(.paste(payload)))
        #expect(pasted.changedIDs.count == 3)
        #expect(editor2.file.board.elements.count == 3)
        let arrow = editor2.file.board.elements.first { if case .arrow = $0 { return true }; return false }
        let arrowElement = try #require(arrow)
        guard case .arrow(let value) = arrowElement else { Issue.record("not an arrow"); return }
        #expect(value.startBinding.flatMap { editor2.element(id: $0.elementId) }?.boundElements?.first?.id == value.id)
        #expect(value.endBinding.flatMap { editor2.element(id: $0.elementId) }?.boundElements?.first?.id == value.id)
        // Pasted where it was copied, nothing keeps its id.
        let again = editor.handle(.key(.paste(payload)))
        #expect(again.changedIDs.count == 3)
        #expect(Set(again.changedIDs).isDisjoint(with: [left, right]))
        #expect(editor2.selection.count == 3)
    }
}

private extension BoardFile {
    func boardElementsImagesOnly() -> [CanvasElement] {
        board.elements.filter { if case .image = $0 { return true }; return false }
    }
}
