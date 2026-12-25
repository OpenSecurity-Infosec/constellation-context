import Foundation
import Testing
@testable import InkCore

/// Somebody else's changes, coming in at any moment.
@MainActor
struct BoardJoinTests {
    @Test func aJoinWhileTypingKeepsBothWhateverHappensToTheText() throws {
        for keeps in [true, false] {
            let editor = try Kit.editor()
            let box = editor.draw(.rectangle, 0, 0, 200, 100)
            let id = try #require(editor.beginNewText(at: .zero, containerID: box).editingTextID)
            try editor.joinOther { $0.draw(.rectangle, 300, 0, 400, 80) }
            #expect(editor.editingTextID == id)
            let theirs = try #require(editor.visibleElements.last).id
            if keeps { editor.commitText(id: id, text: "Lobby") } else { editor.cancelText() }
            #expect(editor.element(id: theirs)?.isDeleted == false)
            if keeps { #expect(editor.text(id)?.text == "Lobby") }
            while editor.canUndo { editor.undo() }
            #expect(editor.element(id: theirs)?.isDeleted == false)
            #expect(editor.element(id: theirs)?.version == 1)
        }
    }

    @Test func typedWordsOutliveATextOrShapeThatWasDeleted() throws {
        let editor = try Kit.editor()
        let note = editor.write("Old words")
        let box = editor.draw(.rectangle, 0, 100, 200, 200)
        editor.beginTextEditing(hitID: note)
        try editor.joinOther { $0.setSelection([note]); $0.deleteSelection() }
        editor.commitText(id: note, text: "New words")
        #expect(editor.text(note)?.isDeleted == false)
        #expect(editor.text(note)?.text == "New words")

        let label = try #require(editor.beginNewText(at: .zero, containerID: box).editingTextID)
        try editor.joinOther { $0.setSelection([box]); $0.deleteSelection() }
        editor.commitText(id: label, text: "Kept")
        #expect(editor.text(label)?.isDeleted == false)
        #expect(editor.text(label)?.containerId == nil)
    }

    @Test func aJoinDuringADragKeepsTheDragGoing() throws {
        let editor = try Kit.editor()
        let box = editor.draw(.rectangle, 0, 0, 100, 60)
        editor.pointer(.down, 50, 30)
        editor.pointer(.moved, 80, 30)
        try editor.joinOther { other in
            other.draw(.rectangle, 300, 0, 400, 80)
            other.setSelection([box])
            other.setSelectionBackgroundColor("#d0ebff")
            other.moveSelection(by: Point2D(x: 0, y: 500))
        }
        #expect(editor.isInteracting)
        #expect(editor.element(id: box)?.x == 30)
        editor.pointer(.up, 90, 30)
        // The place is mine, the colour theirs.
        #expect(editor.element(id: box)?.x == 40)
        #expect(editor.element(id: box)?.y == 0)
        #expect(editor.element(id: box)?.backgroundColor == "#d0ebff")
        #expect(editor.visibleElements.count == 2)
    }

    @Test func aJoinDuringAFreehandLineKeepsTheLine() throws {
        let editor = try Kit.editor()
        editor.handle(.key(.tool(.draw)))
        editor.pointer(.down, 0, 0)
        for x in 1...20 { editor.pointer(.moved, Double(x) * 5, Double(x % 3) * 4) }
        try editor.joinOther { $0.draw(.rectangle, 300, 0, 400, 80) }
        for x in 21...40 { editor.pointer(.moved, Double(x) * 5, 0) }
        editor.pointer(.up, 200, 0)
        #expect(editor.visibleElements.count == 2)
        guard case .stroke(let line)? = editor.visibleElements.last else { Issue.record("no line"); return }
        #expect(line.points.count >= 40)
        #expect(line.width == 200)
    }

    /// Everything that is not a shape comes from the other copy.
    @Test func aJoinKeepsWhatTheOtherFileHasRoundTheDrawing() throws {
        func note(_ words: String, _ background: String, _ more: String = "") -> Data {
            let drawing = ##"{"type":"excalidraw","version":2,"elements":[\##(Kit.rect("a", 0, 0, index: "a0"))\##(more)],"appState":{"viewBackgroundColor":"\##(background)","madeUp":7},"files":{}}"##
            return Data("---\ntag: x\n---\n\(words)\n\n## Drawing\n```json\n\(drawing)\n```\n".utf8)
        }
        let editor = try Kit.editor(BoardFile(note("First", "#ffffff")))
        editor.draw(.rectangle, 200, 0, 300, 90)
        let odd = #",{"id":"odd","type":"rectangle","x":"wide","y":0,"width":10,"height":10,"index":"a5"}"#
        try editor.applyRemote(data: note("First, and more written since", "#fff3bf", odd))
        let saved = String(decoding: try editor.file.encoded(), as: UTF8.self)
        #expect(saved.contains("First, and more written since"))
        #expect(saved.contains("#fff3bf"))
        #expect(saved.contains("madeUp"))
        #expect(saved.contains(#""wide""#))
        #expect(editor.visibleElements.count == 2)
        editor.handle(.key(.selectAll))
        #expect(!editor.selection.contains("odd"))
    }

    @Test func aJoinThatCannotWorkChangesNothing() throws {
        let editor = try Kit.editor()
        editor.draw(.rectangle, 0, 0, 100, 60)
        let before = try editor.file.encoded()
        #expect(throws: (any Error).self) { try editor.applyRemote(data: Data("not a board".utf8)) }
        #expect(try editor.file.encoded() == before)
    }

    @Test func theFileHoldsTheBoardFromBeforeAGesture() throws {
        let editor = try Kit.editor()
        editor.draw(.rectangle, 0, 0, 100, 60)
        let before = try editor.file.encoded()
        editor.pointer(.down, 50, 30)
        editor.pointer(.moved, 400, 30)
        #expect(try editor.file.encoded() == before)
        editor.handle(.key(.escape))
        #expect(editor.visibleElements.first?.x == 0)
        editor.handle(.key(.tool(.ellipse)))
        editor.pointer(.down, 200, 200)
        editor.pointer(.moved, 260, 260)
        #expect(try editor.file.encoded() == before)
        // Closing lets the mouse go: the shape is finished, with its version.
        editor.finishGesture()
        #expect(editor.visibleElements.count == 2)
        #expect(!editor.isInteracting)
        #expect(try BoardFile(editor.file.encoded()).board.elements.last?.width == 60)
    }

    // MARK: Undo beside others

    @Test func undoNeverReordersSomebodyElsesShape() throws {
        let editor = try Kit.editor()
        let first = editor.draw(.rectangle, 0, 0, 100, 60)
        let second = editor.draw(.rectangle, 200, 0, 300, 60)
        editor.setSelection([first])
        editor.bringToFront()
        try editor.joinOther { other in
            other.draw(.rectangle, 400, 0, 500, 60)
            other.sendToBack()
        }
        let theirs = try #require(editor.visibleElements.first).id
        let before = try #require(editor.element(id: theirs))
        editor.undo()
        #expect(editor.visibleElements.map(\.id).filter { $0 != theirs } == [first, second])
        #expect(editor.element(id: theirs) == before)
    }

    @Test func undoNeverUnbindsSomebodyElsesArrow() throws {
        let editor = try Kit.editor()
        editor.draw(.rectangle, 300, 0, 400, 60)
        let mine = editor.draw(.rectangle, 0, 0, 100, 60)
        editor.moveSelection(by: Point2D(x: 0, y: 5))
        try editor.joinOther { $0.draw(.arrow, 110, 35, 290, 35) }
        let theirs = try #require(editor.visibleElements.compactMap(\.asArrow).first)
        #expect(theirs.startBinding?.elementId == mine)
        while editor.canUndo { editor.undo() }
        #expect(editor.element(id: mine)?.isDeleted == false)
        #expect(editor.element(id: mine)?.y == 5)
        #expect(editor.arrow(theirs.id) == theirs)
        #expect(editor.brokenLink == nil)
    }

    @Test func undoOfAPictureKeepsItsBytes() throws {
        let editor = try Kit.editor()
        editor.insertImage(data: Data([1, 2, 3]), mimeType: "image/png", naturalWidth: 40, naturalHeight: 40, at: .zero)
        let files = editor.file.board.files
        try editor.joinOther { other in
            other.handle(.key(.selectAll))
            other.duplicateSelection()
        }
        editor.undo()
        #expect(editor.visibleElements.count == 1)
        #expect(editor.file.board.files == files)
    }

    @Test func undoWaitsUntilTheMouseIsLetGo() throws {
        let editor = try Kit.editor()
        let box = editor.draw(.rectangle, 0, 0, 100, 60)
        editor.moveSelection(by: Point2D(x: 10, y: 0))
        editor.pointer(.down, 60, 30)
        editor.pointer(.moved, 90, 30)
        editor.handle(.key(.undo))
        editor.pointer(.up, 90, 30)
        #expect(editor.element(id: box)?.x == 40)
        editor.undo()
        #expect(editor.element(id: box)?.x == 10)
        editor.undo()
        #expect(editor.element(id: box)?.x == 0)
    }

    /// Two people each hang an arrow on the same shape.
    @Test func bothArrowsAreListedAfterAJoin() throws {
        let editor = try Kit.editor(Kit.board([
            Kit.rect("a", 0, 0, index: "a0"), Kit.rect("b", 300, 0, index: "a1"), Kit.rect("c", 0, 300, index: "a2"),
        ].joined(separator: ",")))
        let start = try editor.file.encoded()
        editor.draw(.arrow, 105, 30, 295, 30)
        let other = try Kit.editor(BoardFile(start), name: "other")
        other.draw(.arrow, 50, 65, 50, 295)
        try editor.applyRemote(data: other.file.encoded())
        try other.applyRemote(data: editor.file.encoded())
        #expect(editor.brokenLink == nil)
        #expect(editor.element(id: "a")?.boundElements?.count == 2)
        try editor.applyRemote(data: other.file.encoded())
        #expect(try editor.file.encoded() == other.file.encoded())
    }

    /// Undo compares what it left with what is there now. That only works if a
    /// shape reads back from a file exactly as it was made.
    @Test func everyShapeReadsBackAsItWasMade() throws {
        let editor = try Kit.editor()
        for (index, tool) in [BoardTool.rectangle, .ellipse, .diamond, .line, .arrow, .draw].enumerated() {
            editor.draw(tool, Double(index) * 200, 90.3, Double(index) * 200 + 77.7, 11.1)
        }
        editor.draw(.arrow, 60, 60, 240, 60)
        editor.write("A longer label for this", in: editor.visibleElements[0].id)
        editor.write("Free text", at: 0, 300)
        editor.insertImage(data: Data([1, 2, 3]), mimeType: "image/png", naturalWidth: 40, naturalHeight: 30, at: Point2D(x: 500, y: 500))
        editor.handle(.key(.selectAll))
        editor.rotateSelection(by: 0.3)
        editor.handle(.key(.groupSelection))
        let again = try BoardFile(editor.file.encoded())
        for (mine, read) in zip(editor.file.board.elements, again.board.elements) {
            #expect(BoardEditor.isSame(mine, read, links: true), "\(mine.kind) \(mine.id)")
        }
    }

    /// Two people with a copy each. `Kit`'s clock starts at the same time for
    /// both, so who was last is set here.
    @Test func aDeletedShapeGoesUnlessItWasChangedAfterwards() throws {
        for changesAfter in [true, false] {
            for changes in [1, 5] {
                let file = try Kit.board(Kit.rect("a", 0, 0, index: "a0"))
                func person(_ start: Int) -> BoardEditor {
                    var tick = start
                    return BoardEditor(file: file, now: { tick += 1; return tick })
                }
                let mine = person(changesAfter ? 2000 : 1000)
                let its = person(changesAfter ? 1000 : 2000)
                mine.setSelection(["a"])
                for _ in 0..<changes { mine.moveSelection(by: Point2D(x: 10, y: 0)) }
                its.setSelection(["a"])
                // More changes, or fewer, than the one that deletes it.
                for _ in 0..<2 { its.moveSelection(by: Point2D(x: 0, y: 10)) }
                its.deleteSelection()
                let (one, other) = (try mine.file.encoded(), try its.file.encoded())
                try mine.applyRemote(data: other)
                try its.applyRemote(data: one)
                for editor in [mine, its] {
                    #expect(editor.element(id: "a")?.isDeleted == !changesAfter)
                    if changesAfter { #expect(editor.element(id: "a")?.x == Double(changes) * 10) }
                }
                #expect(mine.element(id: "a") == its.element(id: "a"))
                let settled = try mine.file.encoded()
                try mine.applyRemote(data: its.file.encoded())
                #expect(try mine.file.encoded() == settled)
            }
        }
    }

    @Test func aShapeMissingOutsideWithoutAMarkStays() throws {
        let editor = try Kit.editor(Kit.board(Kit.rect("a", 0, 0, index: "a0") + "," + Kit.rect("b", 200, 0, index: "a1")))
        try editor.applyRemote(data: Kit.board(Kit.rect("a", 0, 0, index: "a0")).encoded())
        #expect(editor.visibleElements.map(\.id) == ["a", "b"])
    }

    @Test func aLabelChangedAfterItsShapeWasDeletedStaysAsAText() throws {
        let editor = try Kit.editor()
        let box = editor.draw(.rectangle, 0, 0, 200, 100)
        let label = editor.write("Old", in: box)
        let older = try editor.file.encoded()
        let other = BoardEditor(file: try BoardFile(older), now: { 1_700_000_500_000 })
        other.setSelection([box])
        other.deleteSelection()
        let mine = BoardEditor(file: try BoardFile(older), now: { 1_700_000_900_000 })
        mine.beginTextEditing(hitID: label)
        mine.commitText(id: label, text: "New")
        try mine.applyRemote(data: other.file.encoded())
        #expect(mine.text(label)?.isDeleted == false)
        #expect(mine.text(label)?.text == "New")
        #expect(mine.element(id: box)?.isDeleted == false || mine.text(label)?.containerId == nil)
        #expect(mine.brokenLink == nil)
    }

    /// Freehand lines are as thick as in Excalidraw, which is some four times
    /// thicker than its line tool. The areas are from perfect-freehand 1.2.0 with
    /// Excalidraw's options.
    @Test func freehandIsAsThickAsInExcalidraw() {
        for (width, step, area) in [(1.0, 2.0, 786.05), (1, 6, 1040.65), (2, 2, 2612.55), (2, 6, 3366.25)] {
            let line = StrokeElement(
                id: "s", points: (0..<60).map { StrokePoint(point: Point2D(x: Double($0) * step, y: 30 * sin(Double($0) / 8))) },
                strokeWidth: width, customData: ["inkDraw": .object(["penStyle": .string("ballpoint")])],
                extraFields: ["simulatePressure": true])
            let ink = BoardDrawing.drawnShape(for: .stroke(line)).inkPolygons.first ?? []
            var twice = 0.0
            for (p, q) in zip(ink, ink.dropFirst() + ink.prefix(1)) { twice += p.x * q.y - q.x * p.y }
            #expect(abs(abs(twice / 2) / area - 1) < 0.03)
        }
    }
}
