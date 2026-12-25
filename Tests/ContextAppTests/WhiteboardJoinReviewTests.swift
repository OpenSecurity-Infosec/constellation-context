import AppKit
import InkCore
import Testing
@testable import ContextApp

/// Prepared drawing paths, and files that vanish or are replaced while a
/// join is being worked out.
@MainActor
struct WhiteboardJoinReviewTests {
    func makeEditor(_ data: Data) throws -> BoardEditor {
        var tick = 1_700_000_000_000
        var nonces = 0
        return BoardEditor(
            file: try BoardFile(data),
            now: { tick += 1000; return tick },
            makeNonce: { nonces += 1; return nonces * 31 + 7 })
    }

    func rectBoard(width: Int, x: Int = 0, version: Int = 1, nonce: Int = 3) -> Data {
        Data(##"{"type":"excalidraw","version":2,"elements":[{"id":"r","type":"rectangle","x":\##(x),"y":0,"width":\##(width),"height":100,"index":"a0","version":\##(version),"versionNonce":\##(nonce),"strokeColor":"#ff0000","backgroundColor":"#ff0000","fillStyle":"solid","seed":9}],"appState":{"viewBackgroundColor":"#ffffff"},"files":{}}"##.utf8)
    }

    func makeView(_ editor: BoardEditor) -> WhiteboardView {
        let view = WhiteboardView(
            editor: editor,
            pasteboard: NSPasteboard(name: NSPasteboard.Name("whiteboard-join-probe-\(UUID().uuidString)")))
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        view.layoutSubtreeIfNeeded()
        return view
    }

    func redCount(_ rep: NSBitmapImageRep, xRange: ClosedRange<Int>) -> Int {
        // In points: with a Retina display attached there are two pixels to one.
        let scale = max(1, rep.pixelsWide / max(1, Int(rep.size.width)))
        var count = 0
        for y in stride(from: 0, to: 620, by: 2) {
            for x in xRange {
                guard let color = rep.colorAt(x: x * scale, y: y * scale) else { continue }
                if color.redComponent > 0.7, color.redComponent > color.greenComponent + 0.25,
                   color.redComponent > color.blueComponent + 0.25 { count += 1 }
            }
        }
        return count
    }

    func draw(_ view: WhiteboardView) throws -> NSBitmapImageRep {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    @Test func preparedPathIsNotUsedForAShapeThatChangedAgain() async throws {
        let editor = try makeEditor(rectBoard(width: 100))
        let view = makeView(editor)
        let before = redCount(try draw(view), xRange: 0...800)
        #expect(before > 1000, "\(before)")
        // Paths made ahead for the shape as it was...
        await view.painter.prepare(editor.file.board.elements)
        // ...then it comes back wider from outside.
        try editor.applyRemote(data: rectBoard(width: 300, version: 2, nonce: 99))
        let after = redCount(try draw(view), xRange: 0...800)
        #expect(after > before * 2, "\(before) -> \(after)")
    }

    @Test func preparedPathFollowsAShapeThatOnlyMoved() async throws {
        let editor = try makeEditor(rectBoard(width: 100))
        let view = makeView(editor)
        _ = try draw(view)
        await view.painter.prepare(editor.file.board.elements)
        try editor.applyRemote(data: rectBoard(width: 100, x: 400, version: 2, nonce: 99))
        let rep = try draw(view)
        #expect(redCount(rep, xRange: 350...550) > 1000)
        #expect(redCount(rep, xRange: 0...150) < 50)
    }

    @Test func preparedPathsDrawInDarkModeToo() async throws {
        let editor = try makeEditor(rectBoard(width: 100))
        let view = makeView(editor)
        await view.painter.prepare(editor.file.board.elements)
        view.painter.isDark = true
        let rep = try draw(view)
        let paper = rep.colorAt(x: 850, y: 10)
        var different = 0
        for y in stride(from: 0, to: 620, by: 2) {
            for x in stride(from: 0, to: 200, by: 2) {
                guard let color = rep.colorAt(x: x, y: y), color != paper else { continue }
                different += 1
            }
        }
        #expect(different > 500, "\(different)")
    }

    /// Fifty joins bringing in new shapes each time, paths made ahead for
    /// every one: what is drawn at the end is the last board, complete.
    @Test func fiftyJoinsWorthOfPreparedPathsStillDraw() async throws {
        let editor = try makeEditor(rectBoard(width: 100))
        let view = makeView(editor)
        var last: BoardFile?
        for round in 0..<50 {
            let shapes = (0..<100).map { i in
                ##"{"id":"j\##(round)-\##(i)","type":"rectangle","x":\##(i * 4),"y":0,"width":3,"height":100,"index":"a0","version":1,"versionNonce":\##(i + 1),"strokeColor":"#ff0000","backgroundColor":"#ff0000","fillStyle":"solid","seed":9}"##
            }
            let data = Data(##"{"type":"excalidraw","version":2,"elements":[\##(shapes.joined(separator: ","))],"appState":{"viewBackgroundColor":"#ffffff"},"files":{}}"##.utf8)
            let incoming = try BoardFile(data)
            await view.painter.prepare(incoming.board.elements)
            last = incoming
        }
        try editor.applyRemote(data: try #require(last).encoded())
        #expect(editor.file.board.elements.count == 101)
        let rep = try draw(view)
        #expect(redCount(rep, xRange: 0...800) > 250)
        // And the saved board is the board on screen.
        let reopened = try BoardFile(editor.file.encoded())
        #expect(reopened.board.elements.count == 101)
    }

    // MARK: - The file does something during a join

    @MainActor
    final class Disk {
        var data: Data
        var number = 0
        var saves = 0
        var gone = false
        init(_ data: Data) { self.data = data }
        var version: String { "v\(number)" }
        func save(_ data: Data, _ expected: String) async throws -> String {
            guard !gone, expected == version else { throw WhiteboardSaveConflict() }
            self.data = data
            number += 1
            saves += 1
            return version
        }
        func load() async throws -> (data: Data, version: String) {
            if gone { throw CocoaError(.fileNoSuchFile) }
            return (data, version)
        }
        func write(_ data: Data) { self.data = data; number += 1 }
    }

    func drawRect(_ editor: BoardEditor, _ x: Double) {
        editor.handle(.key(.tool(.rectangle)))
        editor.handle(.pointer(EditorPointer(phase: .down, point: Point2D(x: x, y: 0))))
        editor.handle(.pointer(EditorPointer(phase: .up, point: Point2D(x: x + 40, y: 40))))
    }

    @Test func aFileReplacedByRubbishDuringAJoinIsNotOverwritten() async throws {
        let editor = try makeEditor(rectBoard(width: 100))
        let disk = Disk(try editor.file.encoded())
        let document = WhiteboardDocument(
            editor: editor, expectedVersion: disk.version,
            save: disk.save, load: disk.load,
            saveCopy: { _ in throw CocoaError(.featureUnsupported) },
            delay: .milliseconds(5), pauses: [.milliseconds(5), .milliseconds(20)])
        let other = try makeEditor(rectBoard(width: 100, x: 300, version: 2))
        disk.write(try other.file.encoded())
        drawRect(editor, 500)
        var replaced = false
        document.beforeJoin = { _ in
            if !replaced {
                replaced = true
                disk.write(Data("rubbish".utf8))
            }
        }
        #expect(await !document.saveNow())
        #expect(disk.data == Data("rubbish".utf8))
        #expect(editor.visibleElements.count == 2)
    }

    @Test func aFileDeletedDuringAJoinKeepsTheBoard() async throws {
        let editor = try makeEditor(rectBoard(width: 100))
        let disk = Disk(try editor.file.encoded())
        let document = WhiteboardDocument(
            editor: editor, expectedVersion: disk.version,
            save: disk.save, load: disk.load,
            saveCopy: { _ in throw CocoaError(.featureUnsupported) },
            delay: .milliseconds(5), pauses: [.milliseconds(5), .milliseconds(20)])
        let other = try makeEditor(rectBoard(width: 100, x: 300, version: 2))
        disk.write(try other.file.encoded())
        drawRect(editor, 500)
        document.beforeJoin = { _ in disk.gone = true }
        #expect(await !document.saveNow())
        #expect(disk.saves == 0)
        #expect(editor.visibleElements.count == 2)
    }

    @Test func aBoardWhoseViewIsGoneStillJoins() async throws {
        let editor = try makeEditor(rectBoard(width: 100))
        let disk = Disk(try editor.file.encoded())
        let document = WhiteboardDocument(
            editor: editor, expectedVersion: disk.version,
            save: disk.save, load: disk.load,
            saveCopy: { _ in throw CocoaError(.featureUnsupported) },
            delay: .milliseconds(5), pauses: [.milliseconds(5), .milliseconds(20)])
        var container: WhiteboardContainerView? = WhiteboardContainerView(
            editor: editor,
            pasteboard: NSPasteboard(name: NSPasteboard.Name("whiteboard-join-probe-\(UUID().uuidString)")),
            document: document)
        container = nil
        let other = try makeEditor(rectBoard(width: 100, x: 300, version: 2))
        disk.write(try other.file.encoded())
        drawRect(editor, 500)
        #expect(await document.saveNow())
        #expect(editor.visibleElements.count == 2)
        #expect(try BoardFile(disk.data).board.elements.count == 2)
    }
}
