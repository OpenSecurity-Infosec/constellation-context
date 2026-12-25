import AppKit
@testable import InkCore
import Testing
@testable import ContextApp

/// Saving, against a made-up disk that can be slow, broken, or changed by
/// somebody else.
@MainActor
struct WhiteboardDocumentTests {
    struct Broken: Error {}

    @MainActor
    final class Disk {
        var data: Data
        var number = 0
        var version: String { "v\(number)" }
        var saves: [Data] = []
        var tries = 0
        var running = 0
        var mostRunning = 0
        var failures = 0
        /// Runs in the middle of every save.
        var during: () async throws -> Void = {}

        init(_ data: Data) { self.data = data }

        func save(_ data: Data, _ expected: String) async throws -> String {
            tries += 1
            running += 1
            mostRunning = max(mostRunning, running)
            defer { running -= 1 }
            try await during()
            // What the real one does: it gives up when it is cancelled.
            try Task.checkCancellation()
            if failures > 0 {
                failures -= 1
                throw Broken()
            }
            guard expected == version else { throw WhiteboardSaveConflict() }
            write(data)
            saves.append(data)
            return version
        }

        var beside: Disk?
        var copyFails = false

        func saveCopy(_ data: Data) async throws -> WhiteboardDocument.Place {
            if copyFails { throw Broken() }
            let new = Disk(data)
            beside = new
            return .init(version: new.version, save: new.save, load: { (new.data, new.version) })
        }

        func write(_ data: Data) {
            self.data = data
            number += 1
        }

        var shapes: Int { (try? BoardFile(data).board.elements.filter { !$0.isDeleted }.count) ?? -1 }
    }

    func makeEditor(_ data: Data? = nil) throws -> BoardEditor {
        BoardEditor(file: try data.map(BoardFile.init) ?? BoardEditor.makeEmptyFile())
    }

    func open(_ editor: BoardEditor? = nil) throws -> (BoardEditor, Disk, WhiteboardDocument) {
        let editor = try editor ?? makeEditor()
        let disk = Disk(try editor.file.encoded())
        return (editor, disk, WhiteboardDocument(
            editor: editor, expectedVersion: disk.version, save: disk.save, load: { (disk.data, disk.version) }, saveCopy: disk.saveCopy,
            delay: .milliseconds(5), pauses: [.milliseconds(5), .milliseconds(20)]))
    }

    func draw(_ editor: BoardEditor, _ x: Double) {
        editor.handle(.key(.tool(.rectangle)))
        for (phase, corner) in [(EditorPointer.Phase.down, Point2D(x: x, y: 0)), (.up, Point2D(x: x + 80, y: 50))] {
            editor.handle(.pointer(EditorPointer(phase: phase, point: corner)))
        }
    }

    func waitUntil(_ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(60)
        // Also a number of turns: the main thread may be busy for all that time.
        var turns = 0
        while Date() < end || turns < 500, !condition() {
            turns += 1
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func aCleanBoardWritesNothing() async throws {
        let (_, disk, document) = try open()
        document.markChanged()
        #expect(await document.close())
        #expect(disk.tries == 0)
    }

    @Test func aChangeIsSavedByItselfAndCloseSavesTheRest() async throws {
        let (editor, disk, document) = try open()
        draw(editor, 0)
        document.markChanged()
        #expect(document.state == .unsaved)
        #expect(await waitUntil { document.state == .saved })
        #expect(disk.shapes == 1)
        #expect(document.expectedVersion == "v1")
        draw(editor, 100)
        document.markChanged()
        #expect(await document.close())
        #expect(disk.shapes == 2)
        #expect(!document.isDirty)
    }

    @Test func anEditDuringASaveIsSavedToo() async throws {
        let (editor, disk, document) = try open()
        draw(editor, 0)
        disk.during = {
            if editor.visibleElements.count == 1 { draw(editor, 100) }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await document.saveNow())
        #expect(disk.shapes == 2)
        #expect(disk.saves.count == 2)
        #expect(disk.mostRunning == 1)
        #expect(!document.isDirty)
    }

    @Test func aTimedSaveLooksAgainAfterAnEditDuringIt() async throws {
        let (editor, disk, document) = try open()
        draw(editor, 0)
        disk.during = {
            if editor.visibleElements.count == 1 {
                draw(editor, 100)
                document.markChanged()
            }
        }
        document.markChanged()
        #expect(await waitUntil { disk.shapes == 2 && document.state == .saved })
    }

    @Test func aFailedSaveIsTriedAgainWithoutAnEdit() async throws {
        let (editor, disk, document) = try open()
        var states: [WhiteboardDocument.State] = []
        document.onStateChange = { states.append($0) }
        disk.failures = 3
        draw(editor, 0)
        document.markChanged()
        #expect(await waitUntil { document.state == .failed })
        #expect(document.isDirty)
        #expect(await waitUntil { document.state == .saved })
        #expect(disk.tries == 4)
        #expect(disk.shapes == 1)
        #expect(states.contains(.failed) && states.last == .saved)
    }

    @Test func closeSaysWhenTheBoardIsNotSavedAndKeepsTrying() async throws {
        let (editor, disk, document) = try open()
        disk.failures = 2
        draw(editor, 0)
        #expect(await !document.close())
        #expect(document.isDirty)
        #expect(editor.visibleElements.count == 1)
        #expect(await waitUntil { disk.shapes == 1 })
        #expect(await document.close())
    }

    @Test func closingInMidGestureFinishesIt() async throws {
        let (editor, disk, document) = try open()
        draw(editor, 0)
        editor.handle(.pointer(EditorPointer(phase: .down, point: Point2D(x: 40, y: 25))))
        editor.handle(.pointer(EditorPointer(phase: .moved, point: Point2D(x: 140, y: 25))))
        #expect(await document.close())
        let saved = try #require(try BoardFile(disk.data).board.elements.first)
        #expect(saved.x == 100)
        #expect(saved.version == 2)
    }

    @Test func aSaveInMidGestureWritesTheBoardFromBefore() async throws {
        let (editor, disk, document) = try open()
        draw(editor, 0)
        editor.handle(.key(.tool(.ellipse)))
        editor.handle(.pointer(EditorPointer(phase: .down, point: Point2D(x: 200, y: 200))))
        editor.handle(.pointer(EditorPointer(phase: .moved, point: Point2D(x: 300, y: 300))))
        document.markChanged()
        #expect(await waitUntil { document.state == .saved })
        #expect(disk.shapes == 1)
        editor.handle(.key(.escape))
        #expect(!document.isDirty)
        #expect(editor.visibleElements.count == 1)
    }

    @Test func aChangedFileIsJoinedNotOverwritten() async throws {
        let (editor, disk, document) = try open()
        var joined = 0
        document.onJoin = { _ in joined += 1 }
        let other = try makeEditor(disk.data)
        draw(other, 300)
        disk.write(try other.file.encoded())
        draw(editor, 0)
        #expect(await document.saveNow())
        #expect(disk.shapes == 2)
        #expect(editor.visibleElements.count == 2)
        #expect(joined == 1)
        #expect(try editor.file.encoded() == disk.data)
    }

    /// The file changes again each time it is read, a few times.
    @Test func aFileThatKeepsChangingIsJoinedAgain() async throws {
        let (editor, disk, document) = try open()
        var others = 0
        disk.during = {
            guard others < 3 else { return }
            others += 1
            let other = try makeEditor(disk.data)
            draw(other, Double(others) * 200)
            disk.write(try other.file.encoded())
        }
        draw(editor, 0)
        #expect(await document.saveNow())
        #expect(disk.shapes == 4)
        #expect(editor.visibleElements.count == 4)
    }

    /// A file with a shape from some later Excalidraw, and one that is broken.
    func strange(_ y: Int, version: Int = 1, more: String = "") -> Data {
        Data(#"""
        {"type":"excalidraw","version":2,"elements":[
        {"id":"low","type":"rectangle","x":0,"y":0,"width":90,"height":50,"index":"a0","version":1},
        {"id":"wide","type":"rectangle","x":"wide","y":\#(y),"width":10,"height":10,"index":"a1","version":\#(version),"versionNonce":4,"boundElements":[{"id":"later","type":"arrow"}]},
        {"id":"later","type":"hologram","x":5,"y":{"from":\#(y)},"depth":1e3,"index":"a2","version":\#(version),"versionNonce":5,"startBinding":{"elementId":"low"}}\#(more)
        ],"appState":{},"files":{}}
        """#.utf8)
    }

    func raw(_ data: Data, _ id: String) throws -> LosslessJSON? {
        try LosslessJSON(parsing: [UInt8](data))["elements"]?.arrayValue?.first { $0["id"]?.stringValue == id }
    }

    /// Join after join, shapes this version cannot read stay as they were
    /// written, at their place, on whichever side they are.
    @Test func shapesThatCannotBeReadAreKeptThroughEveryJoin() async throws {
        for isGone in [false, true] {
            let (editor, disk, document) = try open(makeEditor(strange(7)))
            for round in 0..<4 {
                // Somebody else saves, with or without the strange shapes.
                let other = try makeEditor(isGone ? nil : disk.data)
                draw(other, Double(300 + round * 100))
                disk.write(try other.file.encoded())
                draw(editor, Double(-300 - round * 100))
                #expect(await document.saveNow())
                #expect(document.state == .saved)
                for id in ["wide", "later"] { #expect(try raw(disk.data, id) == raw(strange(7), id)) }
                #expect(try editor.file.encoded() == disk.data)
                let ids = editor.file.board.elements.map(\.id)
                #expect(ids.filter { ["low", "wide", "later"].contains($0) } == ["low", "wide", "later"])
                editor.handle(.key(.selectAll))
                #expect(!editor.selection.contains("wide") && !editor.selection.contains("later"))
            }
            // A newer one from the disk is taken as it is there.
            disk.write(strange(9, version: 2))
            draw(editor, 0)
            #expect(await document.saveNow())
            for id in ["wide", "later"] { #expect(try raw(disk.data, id) == raw(strange(9, version: 2), id)) }
        }
    }

    @Test func aFileThatIsNoBoardAnyMoreEndsInACopy() async throws {
        let (editor, disk, document) = try open()
        let container = WhiteboardContainerView(
            document: document, pasteboard: NSPasteboard(name: NSPasteboard.Name("whiteboard-copy-\(UUID().uuidString)")))
        disk.write(Data("Not a board".utf8))
        draw(editor, 0)
        container.boardView.applyOutcome(EditOutcome())
        #expect(await waitUntil { document.state == .stuck })
        #expect(container.statusLabel.stringValue == WhiteboardDocument.stuckSentence)
        #expect(!container.copyButton.isHidden)
        // It has stopped trying, and nothing was written over.
        let tries = disk.tries
        #expect(tries == 3)
        try await Task.sleep(for: .milliseconds(200))
        #expect(disk.tries == tries)
        #expect(disk.data == Data("Not a board".utf8))
        #expect(await !container.close())
        #expect(document.state == .stuck)

        disk.copyFails = true
        #expect(await !document.saveCopy())
        #expect(document.state == .stuck && document.isDirty)
        disk.copyFails = false
        container.copyButton.sendAction(container.copyButton.action, to: container.copyButton.target)
        #expect(await waitUntil { document.state == .saved })
        #expect(container.copyButton.isHidden && container.statusLabel.isHidden)
        #expect(await container.close())
        #expect(disk.beside?.shapes == 1)
        // From here on the copy is the board.
        draw(editor, 200)
        #expect(await document.saveNow())
        #expect(disk.beside?.shapes == 2)
        #expect(disk.data == Data("Not a board".utf8))
    }

    @Test func aFileThatIsWholeAgainIsJoined() async throws {
        let (editor, disk, document) = try open()
        let whole = disk.data
        disk.write(whole.prefix(20))
        draw(editor, 0)
        #expect(await !document.saveNow())
        #expect(document.state == .failed)
        disk.write(whole)
        #expect(await waitUntil { document.state == .saved })
        #expect(disk.shapes == 1)
    }

    /// Drawing on during every try at joining another copy cannot put the
    /// save off for good: after a few tries the join is finished at once,
    /// with the board as it then is.
    @Test func drawingDuringEveryJoinTryStillSaves() async throws {
        let (editor, disk, document) = try open()
        var joined = 0
        document.onJoin = { _ in joined += 1 }
        let other = try makeEditor(disk.data)
        draw(other, 300)
        disk.write(try other.file.encoded())
        draw(editor, 0)
        var tries = 0
        document.beforeJoin = { _ in
            tries += 1
            draw(editor, Double(1000 + tries * 100))
            document.markChanged()
        }
        #expect(await document.saveNow())
        #expect(tries == 4)
        #expect(joined == 1)
        #expect(disk.shapes == 6)
        #expect(editor.visibleElements.count == 6)
        #expect(try editor.file.encoded() == disk.data)
    }

    /// Letting the board go while another copy is being joined: nothing is
    /// written afterwards, and trying stops.
    @Test func leavingWithoutSavingDuringAJoinWritesNothing() async throws {
        let (editor, disk, document) = try open()
        let other = try makeEditor(disk.data)
        draw(other, 300)
        disk.write(try other.file.encoded())
        draw(editor, 0)
        document.beforeJoin = { _ in
            Task { await document.closeWithoutSaving() }
            for _ in 0..<20 { await Task.yield() }
        }
        #expect(await !document.saveNow())
        #expect(disk.saves.isEmpty)
        let tries = disk.tries
        try await Task.sleep(for: .milliseconds(100))
        #expect(disk.tries == tries)
        #expect(disk.saves.isEmpty)
    }

    @Test func closingWithoutSavingStopsTrying() async throws {
        let (editor, disk, document) = try open()
        disk.failures = .max
        draw(editor, 0)
        #expect(await !document.close())
        await document.closeWithoutSaving()
        let tries = disk.tries
        try await Task.sleep(for: .milliseconds(200))
        #expect(disk.tries == tries)
    }

    @Test func theOwnerSeesThatTheBoardIsNotSaved() async throws {
        let (editor, disk, document) = try open()
        let container = WhiteboardContainerView(
            document: document, pasteboard: NSPasteboard(name: NSPasteboard.Name("whiteboard-save-\(UUID().uuidString)")))
        disk.failures = .max
        draw(editor, 0)
        container.boardView.applyOutcome(EditOutcome())
        #expect(await waitUntil { !container.statusLabel.isHidden })
        #expect(container.statusLabel.stringValue == WhiteboardDocument.saveFailureSentence)
        // Drawing on does not take the sentence away.
        container.boardView.send(.key(.nudge(x: 5, y: 0)))
        #expect(!container.statusLabel.isHidden)
        disk.failures = 0
        #expect(await waitUntil { container.statusLabel.isHidden })
        container.boardView.applyOutcome(editor.beginNewText(at: .zero, containerID: nil))
        container.boardView.textEditorView?.string = "Last words"
        #expect(await container.close())
        #expect(disk.shapes == 2)
    }

    @Test func openingReadsTheVersionWithTheFile() async throws {
        let (_, disk, _) = try open()
        disk.number = 7
        let document = try await WhiteboardDocument.open(load: { (disk.data, disk.version) }, save: disk.save, saveCopy: disk.saveCopy)
        #expect(document.expectedVersion == "v7")
        draw(document.editor, 0)
        #expect(await document.close())
        #expect(disk.shapes == 1)
    }

    /// Drawing, typing and dragging on one board while another keeps changing
    /// the same file and saves fail now and then. After a quiet moment the file
    /// is what is on screen, on both.
    @Test func afterAQuietMomentTheFileIsTheScreen() async throws {
        for seed in 1...6 {
            let (editor, disk, document) = try open()
            let second = try makeEditor(disk.data)
            let other = WhiteboardDocument(
                editor: second, expectedVersion: disk.version, save: disk.save, load: { (disk.data, disk.version) }, saveCopy: disk.saveCopy,
                delay: .milliseconds(3), pauses: [.milliseconds(3)])
            var random = UInt64(seed)
            func next(_ limit: UInt64) -> UInt64 {
                random = random &* 6364136223846793005 &+ 1442695040888963407
                return (random >> 33) % limit
            }
            for step in 0..<60 {
                let (mine, its) = next(2) == 0 ? (editor, document) : (second, other)
                switch next(7) {
                case 5:
                    // Left in the middle of a drag; the next input ends it.
                    mine.handle(.key(.tool(.select)))
                    let place = mine.visibleElements.last?.box.center ?? .zero
                    mine.handle(.pointer(EditorPointer(phase: .down, point: place)))
                    mine.handle(.pointer(EditorPointer(phase: .moved, point: place + Point2D(x: 15, y: 9))))
                case 6: mine.finishGesture()
                case 0, 1: draw(mine, Double(step) * 30)
                case 2:
                    mine.handle(.key(.selectAll))
                    mine.handle(.key(.nudge(x: 3, y: 1)))
                case 3: mine.undo()
                default: disk.failures = 1
                }
                its.markChanged()
                if next(3) == 0 { try await Task.sleep(for: .milliseconds(4)) }
            }
            for (one, its) in [(editor, document), (second, other)] {
                one.finishGesture()
                its.markChanged()
            }
            // Two rounds: the first join may bring in what the other needs too.
            #expect(await waitUntil { document.state == .saved && other.state == .saved })
            try editor.applyRemote(data: disk.data)
            try second.applyRemote(data: disk.data)
            #expect(await document.saveNow())
            try second.applyRemote(data: disk.data)
            #expect(try editor.file.encoded() == disk.data)
            #expect(try second.file.encoded() == disk.data)
        }
    }

    // MARK: - Somebody saves over the file while the board is open

    enum Look: CaseIterable { case close, saveNow, call }

    func look(_ look: Look, _ document: WhiteboardDocument, _ disk: Disk) async -> Bool {
        switch look {
        case .close: return await document.close()
        case .saveNow: return await document.saveNow()
        case .call:
            document.fileMayHaveChanged()
            return await waitUntil { document.state == .saved && !document.isDirty && document.expectedVersion == disk.version }
        }
    }

    /// Drawn, saved, and gone from the file again by an older copy.
    @Test(arguments: Look.allCases) func anOlderCopySavedOverACleanBoardTakesNothing(_ way: Look) async throws {
        let (editor, disk, document) = try open()
        draw(editor, 0)
        #expect(await document.saveNow())
        let older = disk.data
        draw(editor, 100)
        #expect(await document.saveNow())
        #expect(document.state == .saved && !document.isDirty)
        disk.write(older)
        #expect(disk.shapes == 1)
        #expect(await look(way, document, disk))
        #expect(disk.shapes == 2)
        #expect(try editor.file.encoded() == disk.data)
        // My steps are still mine to take back.
        editor.undo()
        #expect(editor.visibleElements.count == 1)
    }

    @Test func whatIsNewOutsideIsShownWithoutWritingAnything() async throws {
        let (editor, disk, document) = try open()
        let other = try makeEditor(disk.data)
        draw(other, 0)
        disk.write(try other.file.encoded())
        var joined = 0
        document.onJoin = { joined += $0.changedIDs.count }
        document.fileMayHaveChanged()
        #expect(await waitUntil { !document.isDirty && document.expectedVersion == "v1" && document.state == .saved })
        #expect(editor.visibleElements.count == 1)
        #expect(joined == 1)
        #expect(disk.tries == 0)
        #expect(!document.isDirty)
        // Told of its own save, or of nothing at all.
        document.fileMayHaveChanged()
        #expect(await document.close())
        #expect(disk.tries == 0 && joined == 1)
    }

    @Test func aChangeOutsideLeavesADragAndOpenWordsAlone() async throws {
        let (editor, disk, document) = try open()
        draw(editor, 0)
        #expect(await document.saveNow())
        let id = try #require(editor.visibleElements.first).id
        let other = try makeEditor(disk.data)
        draw(other, 300)
        editor.handle(.key(.tool(.select)))
        editor.handle(.pointer(EditorPointer(phase: .down, point: Point2D(x: 40, y: 25))))
        editor.handle(.pointer(EditorPointer(phase: .moved, point: Point2D(x: 70, y: 25))))
        #expect(editor.isInteracting)
        let dragged = editor.element(id: id)?.x
        disk.write(try other.file.encoded())
        document.fileMayHaveChanged()
        #expect(await waitUntil { !document.isDirty && document.expectedVersion == disk.version && document.state == .saved })
        #expect(editor.isInteracting)
        #expect(editor.element(id: id)?.x == dragged)
        #expect(editor.visibleElements.count == 2)
        editor.finishGesture()
        #expect(editor.element(id: id)?.x == dragged)

        let text = try #require(editor.beginNewText(at: Point2D(x: 0, y: 300), containerID: nil).editingTextID)
        #expect(await document.saveNow())
        try other.applyRemote(data: disk.data)
        draw(other, 600)
        disk.write(try other.file.encoded())
        document.fileMayHaveChanged()
        #expect(await waitUntil { !document.isDirty && document.expectedVersion == disk.version && document.state == .saved })
        #expect(editor.editingTextID == text)
        editor.commitText(id: text, text: "Lobby")
        #expect(await document.close())
        #expect(disk.shapes == 4)
    }

    @Test func aCleanBoardWhoseFileIsGoneCanBeCopied() async throws {
        let editor = try makeEditor()
        let disk = Disk(try editor.file.encoded())
        let document = WhiteboardDocument(
            editor: editor, expectedVersion: "v0", save: disk.save, load: { throw Broken() }, saveCopy: disk.saveCopy,
            delay: .milliseconds(5), pauses: [.milliseconds(5)])
        #expect(await !document.close())
        #expect(await waitUntil { document.state == .stuck })
        #expect(await document.saveCopy())
        #expect(await document.close())
        #expect(document.state == .saved)
    }

    /// Another program that never looks: it saves the copy it opened long ago,
    /// at any moment, also in the middle of a save.
    @Test func aBlindWriterWithAnOlderCopyTakesNothing() async throws {
        for seed in 1...40 {
            let (editor, disk, document) = try open()
            var random = UInt64(seed)
            func next(_ limit: UInt64) -> UInt64 {
                random = random &* 6364136223846793005 &+ 1442695040888963407
                return (random >> 33) % limit
            }
            var copies = [disk.data]
            var drawn: Set<String> = []
            for step in 0..<30 {
                switch next(8) {
                case 0, 1, 2:
                    draw(editor, Double(step) * 100)
                    drawn.formUnion(editor.selection)
                    document.markChanged()
                case 3:
                    copies.append(disk.data)
                case 4, 5:
                    disk.write(copies[Int(next(UInt64(copies.count)))])
                    if next(2) == 0 { document.fileMayHaveChanged() }
                case 6:
                    let old = copies[Int(next(UInt64(copies.count)))]
                    disk.during = {
                        disk.during = {}
                        disk.write(old)
                    }
                default:
                    #expect(await document.saveNow(), "seed \(seed)")
                }
                if next(3) == 0 { try await Task.sleep(for: .milliseconds(2)) }
            }
            disk.during = {}
            #expect(await document.saveNow(), "seed \(seed)")
            disk.write(copies[Int(next(UInt64(copies.count)))])
            #expect(await document.close(), "seed \(seed)")
            #expect(document.state == .saved, "seed \(seed)")
            #expect(try editor.file.encoded() == disk.data, "seed \(seed)")
            let saved = Set(try BoardFile(disk.data).board.elements.filter { !$0.isDeleted }.map(\.id))
            #expect(!drawn.isEmpty && saved == drawn, "seed \(seed)")
        }
    }
}
