import AppKit
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import InkCore
import Testing

/// Made-up boards.
enum SampleBoards {
    static func json(_ shapes: [String]) -> String {
        #"{"type":"excalidraw","version":2,"source":"made up","elements":["# + shapes.joined(separator: ",") + #"],"appState":{},"files":{}}"#
    }
    static func box(_ id: String, _ x: Int, _ y: Int = 60, order: String = "a1", colour: String = "transparent") -> String {
        ##"{"id":"\##(id)","type":"rectangle","x":\##(x),"y":\##(y),"width":150,"height":70,"seed":7,"version":3,"versionNonce":5,"updated":1,"index":"\##(order)","isDeleted":false,"strokeColor":"#1e1e1e","backgroundColor":"\##(colour)","fillStyle":"hachure","strokeWidth":2,"roughness":1,"opacity":100,"angle":0,"groupIds":[],"boundElements":null}"##
    }
    static func words(_ id: String, _ text: String, _ x: Int, _ y: Int, order: String) -> String {
        ##"{"id":"\##(id)","type":"text","x":\##(x),"y":\##(y),"width":120,"height":25,"text":"\##(text)","originalText":"\##(text)","fontSize":20,"fontFamily":5,"textAlign":"left","verticalAlign":"top","containerId":null,"lineHeight":1.25,"seed":9,"version":2,"versionNonce":4,"updated":1,"index":"\##(order)","isDeleted":false,"strokeColor":"#1e1e1e","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":2,"roughness":1,"opacity":100,"angle":0,"groupIds":[],"boundElements":null}"##
    }
    static let plain = Data(json([box("one", 80)]).utf8)
    static let obsidian = Data("---\nexcalidraw-plugin: parsed\nmine: kept\n---\n# Excalidraw Data\n## Text Elements\n%%\n## Drawing\n```json\n\(json([box("one", 80)]))\n```\n%%".utf8)
    static let network = Data(json([
        box("a", 330, 130, order: "a1", colour: "#d0ebff"), words("b", "VPN portal", 355, 152, order: "a2"),
        box("c", 620, 130, order: "a3", colour: "#fff3bf"), words("d", "Jump box", 650, 152, order: "a4"),
        box("e", 480, 330, order: "a5", colour: "#ffdeeb"), words("f", "Payroll", 520, 352, order: "a6"),
    ]).utf8)
}

extension FileDesk {
    var board: OpenBoard? { model.file.pane?.board }
    var boardView: WhiteboardView? { board?.container.boardView }

    func openBoard(_ path: String) async throws -> WhiteboardView {
        try await open(path)
        try await until("a board") { boardView?.window != nil }
        return try #require(boardView)
    }

    /// The live shapes in a file.
    func shapes(_ path: String) -> Set<String> {
        guard let data = try? Data(contentsOf: url(path)), let file = try? BoardFile(data) else { return [] }
        return Set(file.board.elements.filter { !$0.isDeleted }.map(\.id))
    }

    func pointer(_ phase: EditorPointer.Phase, _ x: Double, _ y: Double) {
        boardView?.send(.pointer(EditorPointer(phase: phase, point: Point2D(x: x, y: y))))
    }

    /// `isDone` false leaves the mouse button down.
    func drawBox(at x: Double = 300, isDone: Bool = true) {
        boardView?.send(.key(.tool(.rectangle)))
        pointer(.down, x, 300)
        pointer(.moved, x + 90, 380)
        if isDone { pointer(.up, x + 90, 380) }
    }
}

/// What never happens fails after a while. It must not hold up the others.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(60))) struct LibraryBoardTests {
    private let path = "Work/Net.excalidraw"

    private func desk(_ more: (URL) throws -> Void = { _ in }) throws -> FileDesk {
        try FileDesk { root in
            try SampleFiles.write(SampleBoards.plain, path, in: root)
            try SampleFiles.write(SampleBoards.obsidian, "Work/Plan.excalidraw.md", in: root)
            try SampleFiles.write(SampleFiles.csv(5), "Work/a.csv", in: root)
            try more(root)
        }
    }

    // MARK: - Looking

    @Test func aBoardThatIsOnlyLookedAtIsNeverWritten() async throws {
        let desk = try desk { root in
            try SampleFiles.write(SampleFiles.boardNote, "Work/empty.excalidraw.md", in: root)
            try SampleFiles.write(Data(#"{"type":"excalidraw","elements":[{"#.utf8), "Work/half.excalidraw", in: root)
        }
        defer { desk.end() }
        let all = [path, "Work/Plan.excalidraw.md", "Work/empty.excalidraw.md", "Work/half.excalidraw"]
        let before = try desk.originals(all)
        for path in all.prefix(2) {
            let view = try await desk.openBoard(path)
            view.send(.key(.selectAll))
            view.send(.key(.zoomFit))
            desk.pointer(.down, 700, 500)
            desk.pointer(.moved, 60, 40)
            desk.pointer(.up, 60, 40)
            desk.model.cameForward()
            try await Task.sleep(for: .milliseconds(700))
        }
        for path in all.suffix(2) {
            try await desk.open(path)
            #expect(desk.board == nil && desk.model.file.pane != nil)
        }
        desk.model.selection = nil
        try await desk.until("no handle") { desk.handles == 0 }
        #expect(try desk.originals(all) == before)

        // A shape somebody else took out for good doesn't come back, and the
        // file is theirs, byte for byte.
        let view = try await desk.openBoard(path)
        // A change made while the watch is being put on is found only by
        // looking, which is slow on a busy Mac. Write once it is listening.
        try await desk.until("listening") { desk.model.file.isListening }
        view.editor.camera.pan(by: Point2D(x: 40, y: 0))
        let camera = view.editor.camera
        let theirs = Data(SampleBoards.json([SampleBoards.box("two", 400)]).utf8)
        try theirs.write(to: desk.url(path), options: .atomic)
        try await desk.until("their board") { desk.boardView?.editor.visibleElements.map(\.id) == ["two"] }
        #expect(desk.boardView?.editor.camera == camera)
        desk.model.selection = nil
        try await desk.until("no handle") { desk.handles == 0 }
        #expect(try Data(contentsOf: desk.url(path)) == theirs)
    }

    @Test func lockedAndLinkedBoardsCannotBeChanged() async throws {
        let desk = try desk()
        defer { desk.end() }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url(path).path)
        let linked = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-linked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: linked) }
        try SampleFiles.write(SampleBoards.obsidian, "Drawing.md", in: linked)
        try LinkedVaultRegistry(fileURL: desk.vault.state.appendingPathComponent("vaults.json")).linkObsidian(folder: linked)
        desk.model.reloadSources()
        let vault = try #require(desk.model.linked.first)

        func tryToChange(_ sentence: String) throws {
            let view = try #require(desk.boardView)
            #expect(desk.board?.container.statusLabel.stringValue == sentence && desk.board?.container.statusLabel.isHidden == false)
            #expect(desk.board?.container.bar.isHidden == true)
            desk.drawBox()
            view.send(.key(.selectAll))
            view.delete(nil)
            view.cut(nil)
            view.paste(nil)
            #expect(!view.insertPicture(SampleFiles.png, at: .zero))
            #expect(!view.canPerform(#selector(WhiteboardView.delete(_:))) && view.canPerform(#selector(WhiteboardView.copy(_:))))
            #expect(view.editor.revision == 0 && !desk.model.file.mustSettle)
        }
        _ = try await desk.openBoard(path)
        try tryToChange(BoardDisk.locked)
        desk.model.selection = .linked(VaultNoteRef(vaultID: vault.id, noteID: "Drawing.md"))
        try await desk.until("the linked board") { desk.board != nil && desk.model.file.name == "Drawing.md" }
        try tryToChange(BoardDisk.inLinkedVault)
        #expect(desk.model.editor.note == nil && desk.views(ContextTextView.self).isEmpty)
        #expect(try Data(contentsOf: linked.appendingPathComponent("Drawing.md")) == SampleBoards.obsidian)
        #expect(try Data(contentsOf: desk.url(path)) == SampleBoards.plain)
    }

    @Test func aBoardInAHiddenFolderCanOnlyBeLookedAt() async throws {
        let desk = try desk { root in
            try SampleFiles.write(SampleBoards.plain, ".trash/Net.excalidraw", in: root)
        }
        defer { desk.end() }
        let view = try await desk.openBoard(".trash/Net.excalidraw")
        #expect(desk.board?.onlyToLook == BoardDisk.inHiddenFolder)
        #expect(desk.board?.container.statusLabel.stringValue == BoardDisk.inHiddenFolder
            && desk.board?.container.statusLabel.isHidden == false)
        let revision = view.editor.revision
        desk.drawBox()
        view.send(.key(.selectAll))
        view.delete(nil)
        #expect(view.editor.revision == revision && !desk.model.file.mustSettle)
        #expect(try Data(contentsOf: desk.url(".trash/Net.excalidraw")) == SampleBoards.plain)
    }

    // MARK: - Leaving

    /// Drawn, still being drawn, and typed: at once another file, another
    /// note, nothing, and another vault.
    @Test(arguments: ["Work/Net.excalidraw", "Work/Plan.excalidraw.md"]) func nothingDrawnIsLostOnTheWayOut(_ path: String) async throws {
        let desk = try desk()
        defer { desk.end() }
        guard case .note(let note) = try desk.workspace.apply(.createNote(.scratch, text: "One")) else { return }
        var count = 1
        for next in [LibraryItemID.file("Work/a.csv"), .note(.scratch, note), nil] {
            for isDone in [true, false] {
                _ = try await desk.openBoard(path)
                desk.drawBox(at: Double(count) * 120, isDone: isDone)
                desk.model.selection = next
                #expect(desk.model.selection == next)
                try await desk.until("the board is gone") { desk.board == nil }
                count += 1
                #expect(desk.shapes(path).count == count, "\(String(describing: next)) \(isDone)")
                #expect(desk.model.selection == next)
                if next == .note(.scratch, note) {
                    #expect(desk.model.text == "One" && !desk.model.file.isOpen)
                } else if next != nil {
                    try await desk.until("the table") { desk.model.file.pane != nil && desk.model.file.name == "a.csv" }
                }
            }
        }
        // Many at once: only the last one opens.
        _ = try await desk.openBoard(path)
        desk.drawBox(at: 1200)
        for next in [LibraryItemID.file("Work/a.csv"), nil, .note(.scratch, note)] { desk.model.selection = next }
        try await desk.until("the note") { desk.model.text == "One" }
        #expect(desk.shapes(path).count == count + 1 && !desk.model.file.isOpen)

        // The vault changes under it without asking first.
        _ = try await desk.openBoard(path)
        desk.drawBox(at: 1400)
        desk.model.vaultSwitched()
        #expect(desk.board == nil && desk.model.selection == nil)
        try await desk.until("saved in its vault") { desk.shapes(path).count == count + 2 }
        try await desk.until("no handle") { desk.handles == 0 }
        if path.hasSuffix(".md") {
            #expect(try String(contentsOf: desk.url(path), encoding: .utf8).contains("excalidraw-plugin: parsed\nmine: kept\n"))
        }
    }

    @Test func wordsBeingTypedOnABoardAreKept() async throws {
        let desk = try desk()
        defer { desk.end() }
        let view = try await desk.openBoard(path)
        view.applyOutcome(view.editor.beginNewText(at: Point2D(x: 300, y: 300), containerID: nil))
        view.textEditorView?.string = "Jump box"
        desk.model.selection = .file("Work/a.csv")
        try await desk.until("the table") { desk.board == nil }
        #expect(try String(contentsOf: desk.url(path), encoding: .utf8).contains("Jump box"))
    }

    /// The real window and the real overlay.
    @Test func closingTheWindowAndQuittingWaitForTheBoard() async throws {
        let desk = try Desk("One")
        defer { desk.close() }
        func shapes() throws -> Int { try BoardFile(Data(contentsOf: desk.vault.url(forRelativePath: path))).board.elements.count }
        try SampleFiles.write(SampleBoards.plain, path, in: desk.vault.root)
        let library = desk.controller.library
        library.show(selecting: .note(.scratch, desk.note))
        let model = try #require(library.model), window = try #require(library.window)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("library-window-\(UUID().uuidString)"))
        model.file.pasteboard = { pasteboard }
        func until(_ condition: () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(300)
            while !condition() {
                try #require(ContinuousClock.now < end)
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func draw(_ x: Double) async throws {
            library.show(selecting: .file(path))
            try await until { model.file.pane?.board != nil }
            let view = try #require(model.file.pane?.board?.container.boardView)
            view.send(.key(.tool(.rectangle)))
            for (phase, at) in [(EditorPointer.Phase.down, x), (.moved, x + 80)] { view.send(.pointer(EditorPointer(phase: phase, point: Point2D(x: at, y: at)))) }
        }
        try await draw(300)
        let requests = desk.controller.pageRequests
        guard case .offered = requests.deliver("Scratch/Sample.md", from: "servitor", on: desk.controller) else {
            Issue.record("Delivery must wait for the drawing"); return
        }
        requests.openOfferedPage()
        #expect(model.selection == .file(path) && model.file.boardMustSettle)
        #expect(!desk.controller.window.isVisible)
        #expect(!library.windowShouldClose(window) && window.isVisible)
        try await until { !window.isVisible }
        #expect(try shapes() == 2 && !model.file.isOpen)
        #expect(library.windowShouldClose(window))

        // Opened again where it was, and then ⌘Q.
        try await draw(500)
        #expect(desk.controller.boardMustSettle)
        #expect(await desk.controller.settleBoard())
        #expect(try shapes() == 3)
        // A board that can't be saved holds both up, if the person wants it.
        try await draw(700)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.vault.url(forRelativePath: path).path)
        var asked = 0
        model.askAboutBoard = { _ in asked += 1; return .keepOpen }
        #expect(await !desk.controller.settleBoard())
        #expect(asked == 1 && model.file.pane?.board != nil)
        model.askAboutBoard = { _ in .discard }
        #expect(!library.windowShouldClose(window))
        try await until { !window.isVisible }
        #expect(try shapes() == 3)
    }

    @Test func aBoardThatCannotBeSavedStaysUntilThePersonDecides() async throws {
        let desk = try desk()
        defer { desk.end() }
        var asked = 0
        func lock(_ path: String, _ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: desk.url(path).path) }
        _ = try await desk.openBoard(path)
        try lock(path, 0o444)
        desk.answer = { asked += 1; return .keepOpen }
        desk.drawBox()
        desk.model.selection = .file("Work/a.csv")
        try await desk.until("back on the board") { asked == 1 && desk.model.selection == .file(path) }
        #expect(desk.boardView?.editor.visibleElements.count == 2 && desk.board?.container.statusLabel.isHidden == false)
        // It can be saved again, and by itself is.
        try lock(path, 0o644)
        try await desk.until("saved after all") { desk.shapes(path).count == 2 }

        try lock(path, 0o444)
        desk.answer = { .saveCopy }
        desk.drawBox(at: 600)
        desk.model.selection = .file("Work/a.csv")
        try await desk.until("the table") { desk.model.file.name == "a.csv" }
        #expect(desk.shapes("Work/Net (copy).excalidraw").count == 3 && desk.shapes(path).count == 2)

        try lock(path, 0o644)
        _ = try await desk.openBoard(path)
        try lock(path, 0o444)
        desk.answer = { .discard }
        desk.drawBox(at: 600)
        desk.model.selection = nil
        try await desk.until("gone") { desk.board == nil }
        try lock(path, 0o644)
        try await Task.sleep(for: .seconds(3))
        #expect(desk.shapes(path).count == 2)
    }

    // MARK: - A save that never returns

    /// Holds the command itself, at the step where the disk is asked.
    private final class Stuck: Sendable {
        private let gate = DispatchSemaphore(value: 0)
        init(_ workspace: Workspace) {
            workspace.swap = { [gate] draft, file in
                gate.wait()
                gate.signal()
                return VaultFile.swap(draft, file)
            }
        }
        func letGo() { gate.signal() }
    }

    @MainActor private final class QuitDesk {
        let desk: Desk, model: LibraryModel, window: NSWindow, stuck: Stuck
        var replies: [Bool] = []
        init(_ path: String) async throws {
            desk = try Desk("One")
            try SampleFiles.write(SampleBoards.plain, path, in: desk.vault.root)
            try SampleFiles.write(SampleFiles.csv(5), "Work/a.csv", in: desk.vault.root)
            let library = desk.controller.library
            library.show(selecting: .note(.scratch, desk.note))
            model = try #require(library.model)
            window = try #require(library.window)
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("library-quit-\(UUID().uuidString)"))
            model.file.pasteboard = { pasteboard }
            model.file.patience = (.milliseconds(300), .milliseconds(300))
            stuck = Stuck(desk.workspace)
            model.selection = .file(path)
            try await until { model.file.pane?.board != nil }
            let view = try #require(model.file.pane?.board?.container.boardView)
            view.send(.key(.tool(.rectangle)))
            for (phase, at) in [(EditorPointer.Phase.down, 300.0), (.moved, 380), (.up, 380)] {
                view.send(.pointer(EditorPointer(phase: phase, point: Point2D(x: at, y: at))))
            }
        }
        func quit() -> NSApplication.TerminateReply { desk.controller.shouldQuit { self.replies.append($0) } }
        func until(_ condition: () -> Bool) async throws {
            try #require(await waitInTurns("the board", pump: {}) { condition() })
        }
        /// The real question on the Library's window.
        func press(_ title: String) throws {
            func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
            let button = try #require(window.attachedSheet?.contentView.map(buttons)?.first { $0.title == title })
            button.sendAction(button.action, to: button.target)
        }
        var words: [String] {
            func texts(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts) }
            return window.attachedSheet?.contentView.map(texts) ?? []
        }
        func shapes(_ path: String) throws -> Int { try BoardFile(Data(contentsOf: desk.vault.url(forRelativePath: path))).board.elements.count }
        func end() {
            stuck.letGo()
            window.close()
            desk.close()
        }
    }

    @Test func quittingAsksOnceWhenASaveNeverReturns() async throws {
        let quit = try await QuitDesk(path)
        defer { quit.end() }
        #expect(quit.quit() == .terminateLater)
        #expect(quit.quit() == .terminateCancel, "the second ⌘Q")
        try await quit.until { quit.window.attachedSheet != nil }
        #expect(quit.words.contains("Context is still saving “Net.excalidraw”."))
        #expect(quit.quit() == .terminateCancel && quit.window.sheets.count == 1)
        // Return is "Keep Waiting", and after that it asks again.
        #expect((quit.window.attachedSheet?.defaultButtonCell?.controlView as? NSButton)?.title == "Keep Waiting")
        let first = quit.window.attachedSheet
        try quit.press("Keep Waiting")
        try await quit.until { quit.window.attachedSheet != nil && quit.window.attachedSheet !== first }
        #expect(quit.replies.isEmpty)
        try quit.press("Quit Without Saving")
        try await quit.until { !quit.replies.isEmpty }
        #expect(quit.replies == [true])
        #expect(try quit.shapes(path) == 1, "the save still hangs")
        #expect(quit.quit() == .terminateNow)
    }

    @Test func aSaveThatFinishesClosesTheQuestionAndQuits() async throws {
        let quit = try await QuitDesk(path)
        defer { quit.end() }
        #expect(quit.quit() == .terminateLater)
        try await quit.until { quit.window.attachedSheet != nil }
        quit.stuck.letGo()
        try await quit.until { !quit.replies.isEmpty }
        #expect(quit.replies == [true] && quit.window.attachedSheet == nil)
        #expect(try quit.shapes(path) == 2)
    }

    @Test func aQuickSaveNeverAsks() async throws {
        let quit = try await QuitDesk(path)
        defer { quit.end() }
        // A save that is done is never asked about. How soon is "quick" depends on the Mac:
        // a loaded one takes longer than the app's five seconds to get to it.
        quit.model.file.patience = (.seconds(120), .seconds(120))
        var asked = 0
        quit.model.askAboutWaiting = { _ in asked += 1; return false }
        quit.stuck.letGo()
        #expect(quit.quit() == .terminateLater)
        try await quit.until { !quit.replies.isEmpty }
        #expect(quit.replies == [true] && asked == 0)
        #expect(try quit.shapes(path) == 2)
    }

    /// Without a question the Library would show nothing but this board.
    @Test func closingAndSwitchingAskToo() async throws {
        let quit = try await QuitDesk(path)
        defer { quit.end() }
        quit.model.selection = .file("Work/a.csv")
        try await quit.until { quit.window.attachedSheet != nil }
        try quit.press("Leave Without Saving")
        try await quit.until { quit.model.file.name == "a.csv" && quit.model.file.pane != nil }

        // The next board has a save of its own, which hangs as well.
        try SampleFiles.write(SampleBoards.plain, "Work/b.excalidraw", in: quit.desk.vault.root)
        quit.model.selection = .file("Work/b.excalidraw")
        try await quit.until { quit.model.file.pane?.board != nil }
        let view = try #require(quit.model.file.pane?.board?.container.boardView)
        view.send(.key(.selectAll))
        view.send(.key(.nudge(x: 10, y: 0)))
        #expect(!quit.desk.controller.library.windowShouldClose(quit.window))
        try await quit.until { quit.window.attachedSheet != nil }
        // ⌘Q now waits for the answer that is already asked for.
        #expect(quit.quit() == .terminateLater && quit.window.sheets.count == 1)
        try quit.press("Leave Without Saving")
        try await quit.until { !quit.window.isVisible && !quit.replies.isEmpty }
        #expect(quit.replies == [true])
    }

    // MARK: - Undo

    @Test func undoGoesOnAfterASwitch() async throws {
        let desk = try desk()
        defer { desk.end() }
        guard case .note(let note) = try desk.workspace.apply(.createNote(.scratch, text: "One")) else { return }
        _ = try await desk.openBoard(path)
        desk.drawBox()
        desk.model.selection = .note(.scratch, note)
        try await desk.until("the note") { desk.model.text == "One" }
        #expect(desk.shapes(path).count == 2)
        let view = try await desk.openBoard(path)
        #expect(view.editor.canUndo)
        view.undo(nil)
        desk.model.selection = .note(.scratch, note)
        try await desk.until("the note again") { desk.model.text == "One" && desk.board == nil }
        #expect(desk.shapes(path) == ["one"])
        #expect(desk.workspace.store(for: .scratch).note(id: note)?.text == "One")
        // Not once somebody else changed the board.
        try Data(SampleBoards.json([SampleBoards.box("two", 400)]).utf8).write(to: desk.url(path), options: .atomic)
        #expect(try await !desk.openBoard(path).editor.canUndo)
    }

    // MARK: - Others

    @Test func anotherProgramSavesDuringADrag() async throws {
        let desk = try desk()
        defer { desk.end() }
        _ = try await desk.openBoard(path)
        // First on a board nothing was changed on yet, then on one that was.
        for (index, x) in [300.0, 700.0].enumerated() {
            desk.drawBox(at: x, isDone: false)
            let there = try BoardFile(Data(contentsOf: desk.url(path)))
            var shapes = there.board.elements.map(\.id)
            #expect(shapes.contains("one"))
            shapes.append("theirs\(index)")
            var root = try JSONSerialization.jsonObject(with: Data(contentsOf: desk.url(path))) as? [String: Any] ?? [:]
            let new = try JSONSerialization.jsonObject(with: Data(SampleBoards.box("theirs\(index)", 80, 500 + index * 90, order: "b\(index + 1)").utf8))
            root["elements"] = (root["elements"] as? [Any] ?? []) + [new]
            try JSONSerialization.data(withJSONObject: root).write(to: desk.url(path), options: .atomic)
            try await Task.sleep(for: .milliseconds(1500))
            #expect(desk.boardView?.editor.isInteracting == true, "the drag goes on")
            desk.pointer(.moved, x + 120, 420)
            desk.pointer(.up, x + 120, 420)
            try await desk.until("both on screen and in the file") {
                desk.shapes(path).count == 3 + index * 2 && desk.boardView?.editor.visibleElements.count == 3 + index * 2
            }
            #expect(desk.shapes(path).contains("theirs\(index)"))
        }
    }

    @Test func aRenamedOrDeletedBoardIsFollowed() async throws {
        let desk = try desk()
        defer { desk.end() }
        try await desk.showAll()
        let view = try await desk.openBoard(path)
        desk.drawBox()
        try await desk.until("saved") { desk.shapes(path).count == 2 }
        desk.model.cameForward()
        // The move may come before the saved file is watched: no notice comes
        // then, and the Library must look by itself.
        try FileManager.default.moveItem(at: desk.url(path), to: desk.url("Work/Lan.excalidraw"))
        try await desk.until("followed") { desk.model.selection == .file("Work/Lan.excalidraw") }
        #expect(desk.boardView === view && desk.model.file.name == "Lan.excalidraw" && desk.model.file.message == nil)
        desk.drawBox(at: 600)
        try await desk.until("saved there") { desk.shapes("Work/Lan.excalidraw").count == 3 }
        #expect(!FileManager.default.fileExists(atPath: desk.url(path).path))

        // Deleted with something on it that isn't saved: it stays.
        desk.drawBox(at: 900, isDone: false)
        try FileManager.default.removeItem(at: desk.url("Work/Lan.excalidraw"))
        try await Task.sleep(for: .seconds(2))
        desk.pointer(.up, 990, 380)
        try await desk.until("says so") { desk.board?.container.copyButton.isHidden == false }
        #expect(await desk.board?.saveCopy() == true)
        try await desk.until("goes on in the copy") { desk.model.selection == .file("Work/Lan (copy).excalidraw") }
        #expect(desk.shapes("Work/Lan (copy).excalidraw").count == 4 && desk.boardView === view)

        // Deleted with everything saved.
        try await Task.sleep(for: .seconds(1))
        try FileManager.default.removeItem(at: desk.url("Work/Lan (copy).excalidraw"))
        try await desk.until("said") { desk.model.file.message == "This file was deleted or moved out of your vault." }
    }

    // MARK: - Size

    @Test func twoHundredSwitchesLeaveNothingOpen() async throws {
        let desk = try desk()
        defer { desk.end() }
        guard case .note(let note) = try desk.workspace.apply(.createNote(.scratch, text: "One")) else { return }
        final class Seen { weak var view: WhiteboardContainerView?; init(_ view: WhiteboardContainerView?) { self.view = view } }
        var seen: [Seen] = [], drawn = 0
        let ids: [LibraryItemID] = [.file(path), .file("Work/a.csv"), .file("Work/Plan.excalidraw.md"), .note(.scratch, note)]
        for round in 0..<200 {
            let id = ids[round % ids.count]
            desk.model.selection = id
            // Some at once, some when it is there.
            guard round % 3 != 0 else { continue }
            if id.filePath != nil {
                try await desk.until("open") { desk.model.file.pane != nil && desk.model.file.name == (id.filePath as NSString?)?.lastPathComponent }
            }
            guard let board = desk.board else { continue }
            seen.append(Seen(board.container))
            if round % 5 == 0, id == .file(path) {
                desk.drawBox(at: Double(drawn) * 100)
                drawn += 1
            }
        }
        desk.model.selection = nil
        try await desk.until("no handle") { desk.handles == 0 && desk.board == nil }
        #expect(drawn > 0 && desk.shapes(path).count == 1 + drawn)
        try await desk.until("no view kept") { seen.allSatisfy { $0.view == nil } }
        #expect(seen.count > 40)
    }

    @Test func fiveThousandShapesOpenWithoutAFeltPause() async throws {
        let shapes = (0..<5000).map { SampleBoards.box("s\($0)", ($0 % 100) * 180, ($0 / 100) * 90, order: "b" + String(format: "%04d", $0) + "1") }
        let desk = try desk { try SampleFiles.write(Data(SampleBoards.json(shapes).utf8), "Work/big.excalidraw", in: $0) }
        defer { desk.end() }
        var time = Duration.zero
        let pause = try await LibraryFilesTests().longestPause {
            let start = ContinuousClock.now
            _ = try await desk.openBoard("Work/big.excalidraw")
            time = .now - start
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(desk.boardView?.editor.visibleElements.count == 5000)
        let leaving = try await LibraryFilesTests().longestPause {
            desk.drawBox(at: 100)
            desk.model.selection = .file("Work/a.csv")
            try await desk.until("the table") { desk.board == nil }
        }
        print("5,000 shapes: on screen after \(time), longest pause \(pause); drawn and left, longest pause \(leaving)")
        #expect(desk.shapes("Work/big.excalidraw").count == 5001)
        #expect(pause < .seconds(30))

        // Somebody else's version joins an edited board.
        _ = try await desk.openBoard("Work/big.excalidraw")
        desk.drawBox(at: 700)
        try await desk.until("saved") { desk.shapes("Work/big.excalidraw").count == 5002 }
        let theirs = try String(contentsOf: desk.url("Work/big.excalidraw"), encoding: .utf8)
            .replacingOccurrences(of: #""id":"s7","#, with: #""id":"theirs","#)
        #expect(theirs.contains("theirs"))
        let joining = try await LibraryFilesTests().longestPause {
            try Data(theirs.utf8).write(to: desk.url("Work/big.excalidraw"), options: .atomic)
            try await desk.until("joined") { desk.boardView?.editor.visibleElements.contains { $0.id == "theirs" } == true }
            try await Task.sleep(for: .milliseconds(500))
        }
        print("5,000 shapes: joining another program's save, longest pause \(joining)")
    }

    @Test func theKeysFindTheirWayOut() async throws {
        let desk = try desk()
        defer { desk.end() }
        try await desk.showAll()
        let view = try await desk.openBoard(path)
        try await desk.until("a way out") { desk.board?.container.viewAfterBoard != nil }
        #expect(desk.board?.container.viewAfterBoard is NSTableView)
        view.window?.makeFirstResponder(view)
        view.send(.key(.selectAll))
        let delete = try #require(EditMenu.make().item(withTitle: "Delete"))
        #expect(delete.action == #selector(WhiteboardView.delete(_:)) && view.validateMenuItem(delete))
        #expect(NSApp.sendAction(try #require(delete.action), to: view, from: delete))
        #expect(view.editor.visibleElements.isEmpty)
        view.undo(nil)
        #expect(view.editor.visibleElements.count == 1)
    }

    @Test func aDrawingFarAwayIsBroughtIntoView() async throws {
        let desk = try desk { try SampleFiles.write(Data(SampleBoards.json([SampleBoards.box("far", -9000, 7000)]).utf8), "Work/far.excalidraw", in: $0) }
        defer { desk.end() }
        let editor = try await desk.openBoard("Work/far.excalidraw").editor
        try await desk.until("in view") { !editor.shapes(in: editor.camera.visibleWorldRect(screenSize: editor.viewportSize)).isEmpty }
        #expect(editor.revision == 0)
    }

    /// See `SnapshotTests`: only with CONTEXT_SNAPSHOT_DIR.
    @Test(.enabled(if: SnapshotTests.dir != nil)) func pictures() async throws {
        let desk = try desk { root in
            try SampleFiles.write(SampleBoards.network, "Work/Larkspur network.excalidraw", in: root)
            try SampleFiles.write(SampleBoards.network, "Work/Locked network.excalidraw", in: root)
        }
        defer { desk.end() }
        try await desk.showAll()
        for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            desk.window.appearance = NSAppearance(named: name)
            _ = try await desk.openBoard("Work/Larkspur network.excalidraw")
            desk.model.reveal.showAll()
            desk.model.reveal.openedNote()
            try await Task.sleep(for: .seconds(1))
            try SnapshotTests().snap(desk.window, "board-open-\(look)")
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url("Work/Locked network.excalidraw").path)
            _ = try await desk.openBoard("Work/Locked network.excalidraw")
            try await Task.sleep(for: .seconds(1))
            try SnapshotTests().snap(desk.window, "board-locked-\(look)")
        }
    }
}
