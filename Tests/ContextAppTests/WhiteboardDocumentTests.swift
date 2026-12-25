import Foundation
import InkCore
import Testing
@testable import ContextApp

@MainActor
struct WhiteboardDocumentTests {

    final class Box {
        var saves: [(Data, String)] = []
        var loads = 0
    }

    func makeEditor(prefix: String = "doc") throws -> BoardEditor {
        var tick = 1_700_000_000_000
        var ids = 0
        var nonces = 0
        return BoardEditor(
            file: try BoardEditor.makeEmptyFile(),
            now: { tick += 1000; return tick },
            makeID: { ids += 1; return "\(prefix)-\(ids)" },
            makeNonce: { nonces += 1; return nonces * 31 + 7 },
            makeSeed: { 99 }
        )
    }

    func drawRect(_ editor: BoardEditor, x: Double) {
        editor.handle(.key(.tool(.rectangle)))
        editor.handle(.pointer(EditorPointer(phase: .down, point: Point2D(x: x, y: 0))))
        editor.handle(.pointer(EditorPointer(phase: .moved, point: Point2D(x: x + 80, y: 50))))
        editor.handle(.pointer(EditorPointer(phase: .up, point: Point2D(x: x + 80, y: 50))))
    }

    @Test func closingACleanBoardWritesNothing() async throws {
        let box = Box()
        let document = WhiteboardDocument(
            editor: try makeEditor(),
            expectedVersion: "v0",
            save: { data, expected in
                box.saves.append((data, expected))
                return "v1"
            })
        await document.close()
        #expect(box.saves.isEmpty)
    }

    @Test func saveSendsEncodedBytesWithTheExpectedVersion() async throws {
        let box = Box()
        let editor = try makeEditor()
        drawRect(editor, x: 0)
        let document = WhiteboardDocument(
            editor: editor,
            expectedVersion: "v0",
            save: { data, expected in
                box.saves.append((data, expected))
                return "v1"
            })
        document.markChanged()
        await document.saveNow()
        #expect(box.saves.count == 1)
        #expect(box.saves.first?.1 == "v0")
        #expect(document.expectedVersion == "v1")
        #expect(!document.isDirty)
        let reopened = try BoardFile(try #require(box.saves.first?.0))
        #expect(reopened.board.elements.count == 1)
    }

    @Test func closeFlushesAWaitingSave() async throws {
        let box = Box()
        let editor = try makeEditor()
        drawRect(editor, x: 0)
        let document = WhiteboardDocument(
            editor: editor,
            expectedVersion: "v0",
            save: { data, expected in
                box.saves.append((data, expected))
                return "v1"
            })
        document.markChanged()
        await document.close()
        #expect(box.saves.count == 1)
        #expect(!document.isDirty)
    }

    @Test func conflictMergesBothBoardsAndRetries() async throws {
        let box = Box()
        let editor = try makeEditor()
        drawRect(editor, x: 0)
        let mineID = try #require(editor.file.board.elements.first).id

        let remoteEditor = try makeEditor(prefix: "remote")
        drawRect(remoteEditor, x: 300)
        let remoteData = try remoteEditor.file.encoded()
        let remoteToken = WhiteboardDocument.versionToken(for: remoteData)

        var calls = 0
        let document = WhiteboardDocument(
            editor: editor,
            expectedVersion: "v0",
            save: { data, expected in
                box.saves.append((data, expected))
                calls += 1
                if calls == 1 { throw WhiteboardSaveConflict() }
                return "v9"
            },
            load: {
                box.loads += 1
                return remoteData
            })
        document.markChanged()
        await document.saveNow()

        #expect(box.loads == 1)
        #expect(box.saves.count == 2)
        // The retry saved against the disk copy's version, never over it.
        #expect(box.saves.last?.1 == remoteToken)
        let merged = try BoardFile(try #require(box.saves.last?.0))
        let ids = Set(merged.board.elements.map(\.id))
        #expect(ids.contains(mineID))
        #expect(merged.board.elements.count == 2)
        #expect(document.expectedVersion == "v9")
        #expect(!document.isDirty)
    }

    @Test func failedSaveKeepsTheBoardAndSaysSo() async throws {
        let editor = try makeEditor()
        drawRect(editor, x: 0)
        let document = WhiteboardDocument(
            editor: editor,
            expectedVersion: "v0",
            save: { _, _ in throw NSError(domain: "test", code: 7) })
        document.markChanged()
        await document.saveNow()
        #expect(document.isDirty)
        #expect(document.saveErrorMessage == WhiteboardDocument.saveFailureSentence)
        #expect(editor.file.board.elements.count == 1)
    }

    @Test func openLoadsThroughTheGivenReader() async throws {
        let editor = try makeEditor()
        drawRect(editor, x: 10)
        let data = try editor.file.encoded()
        let box = Box()
        let document = try await WhiteboardDocument.open(
            load: { data },
            save: { saved, expected in
                box.saves.append((saved, expected))
                return "v2"
            })
        #expect(document.editor.file.board.elements.count == 1)
        #expect(document.expectedVersion == WhiteboardDocument.versionToken(for: data))
        await document.close()
        #expect(box.saves.isEmpty)
    }
}
