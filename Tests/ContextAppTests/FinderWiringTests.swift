import CryptoKit
import AppKit
@testable import ContextApp
import ContextAI
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// The app's own overlay with an index in a temporary folder.
@MainActor
final class SearchDesk {
    let desk: Desk
    let index: AppIndex
    let support = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-support-\(UUID().uuidString)", isDirectory: true)
    var controller: ContextWindowController { desk.controller }
    var revealed: [URL] = []

    init(_ text: String) throws {
        index = AppIndex(databaseURL: support.appendingPathComponent("index.sqlite"))
        desk = try Desk(text, index: index)
        controller.reveal = { [weak self] in self?.revealed.append($0) }
    }

    func start() async {
        controller.startIndex()
        #expect(await isBuilt())
    }

    func isBuilt() async -> Bool { await eventually { try await self.index.find("", inProject: nil).notice == nil } }

    func eventually(seconds: Int = 600, _ condition: () async throws -> Bool) async -> Bool {
        // The first scan of a vault waits behind everything else on a very busy Mac.
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            if (try? await condition()) == true { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func write(_ path: String, _ text: String) throws {
        let url = desk.vault.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: desk.vault.root.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: desk.vault.root.appendingPathComponent(path).path) }

    /// ⌘K, and the row of `path` marked for `text`. Asks again until the index
    /// has a file that was just written.
    @discardableResult
    func find(_ text: String, _ path: String) async throws -> FinderController {
        if controller.finder?.isOpen != true { controller.toggleFinder() }
        let finder = try #require(controller.finder)
        // Another test's window may take the keyboard, and then it would close.
        finder.panel.delegate = nil
        finder.view.field.stringValue = text
        finder.model.type(text)
        #expect(await eventually { finder.model.isCurrent && finder.model.markedItem?.path == path }, "found \(path)")
        return finder
    }

    func press(_ finder: FinderController) { #expect(finder.view.handle(#selector(NSResponder.insertNewline(_:)))) }

    func close() {
        controller.hideFinder()
        controller.library.window?.close()
        index.closeForQuit(waitingAtMost: .seconds(30))
        desk.close()
        try? FileManager.default.removeItem(at: support)
    }
}

@MainActor
@Suite(.serialized) struct FinderWiringTests {
    @Test func findsAndOpensANoteFromAnotherProgramAndKeepsTyping() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        let tv = try search.desk.overlayView()
        await search.start()
        search.desk.type("unsaved words", into: tv)
        try search.write("Scratch/Heron.md", "# Heron\n\nkingfisher\n")
        try search.write("Scratch/Later.md", "written after it")
        let finder = try await search.find("kingfisher", "Scratch/Heron.md")
        #expect(finder.panel.parent === search.controller.window)
        #expect(try search.desk.file() == "First\nunsaved words", "saved before searching")
        // More is typed while the finder is open.
        search.desk.type(", more", into: tv)
        search.press(finder)
        #expect(!finder.isOpen)
        #expect(search.controller.note.text == "# Heron\n\nkingfisher\n")
        #expect(tv.string == "# Heron\n\nkingfisher\n")
        #expect(try search.desk.file() == "First\nunsaved words, more")
        // Not the first: the note left behind was saved in the same moment.
        #expect(await search.eventually {
            let paths = try await search.index.find("", inProject: nil).answer.hits.map(\.path)
            guard let opened = paths.firstIndex(of: "Scratch/Heron.md"), let later = paths.firstIndex(of: "Scratch/Later.md") else { return false }
            return opened < later
        })
    }

    @Test func everyKindOfFileOpensSomewhere() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        _ = try search.desk.workspace.apply(.createProject(name: "Marsh"))
        try search.write("Projects/Marsh/docs/Reeds.md", "# Reeds\n\nbittern\n")
        try search.write("Papers/Loose.md", "# Loose\n\navocet\n")
        try search.write("Projects/Marsh/docs/plan.pdf", "%PDF-1.4 made up")
        await search.start()
        search.press(try await search.find("bittern", "Projects/Marsh/docs/Reeds.md"))
        #expect(search.controller.library.model?.selection == .doc(project: "Marsh", fileName: "Reeds.md"))
        #expect(search.controller.library.model?.text == "# Reeds\n\nbittern\n")
        search.controller.library.window?.orderOut(nil)
        search.press(try await search.find("avocet", "Papers/Loose.md"))
        #expect(search.controller.library.model?.text == "# Loose\n\navocet\n")
        #expect(search.revealed.isEmpty)
        search.controller.library.window?.orderOut(nil)
        search.press(try await search.find("plan.pdf", "Projects/Marsh/docs/plan.pdf"))
        #expect(search.controller.library.model?.selection == .file("Projects/Marsh/docs/plan.pdf"))
        #expect(search.revealed.isEmpty)

        let model = try #require(search.controller.library.model)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("finder-\(UUID().uuidString)"))
        model.file.pasteboard = { pasteboard }
        let board = #"{"type":"excalidraw","version":2,"elements":[]}"#
        for (path, text) in [
            ("Papers/ducks.csv", "name\nteal\n"), ("Papers/pond.excalidraw", board), ("Papers/count.txt", "nine"), ("Papers/count.py", "n = 9"),
            ("Papers/sedge.excalidraw.md", "---\nexcalidraw-plugin: parsed\n---\n## Drawing\n```json\n\(board)\n```\n"),
        ] {
            try search.write(path, text)
            search.controller.library.window?.orderOut(nil)
            let name = (path as NSString).lastPathComponent.split(separator: ".").first.map(String.init) ?? ""
            search.press(try await search.find(path.hasSuffix("py") ? "count type:code" : path.hasSuffix("txt") ? "count type:text" : name, path))
            #expect(model.selection == .file(path))
            #expect(await search.eventually { model.file.pane != nil })
            #expect((model.file.pane?.board != nil) == path.contains("excalidraw"), "\(path)")
        }
        // Text in a project's documents opens to be read and changed, as ever.
        try search.write("Projects/Marsh/docs/levels.yaml", "a: 1")
        search.press(try await search.find("levels", "Projects/Marsh/docs/levels.yaml"))
        #expect(await search.eventually { model.selection == .doc(project: "Marsh", fileName: "levels.yaml") })

        // What the index's watcher hears reaches the list and the open board.
        model.source = .linkedFolder(Workspace.baseSourceID, "Papers")
        try search.write("Papers/new.csv", "a\n1\n")
        #expect(await search.eventually { model.items.contains { $0.id == .file("Papers/new.csv") } })
    }

    @Test func aProjectIsSearchedFirstAndALinkBringsItsWords() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        _ = try search.desk.workspace.apply(.createProject(name: "Marsh"))
        search.controller.switchPad(.project("Marsh"))
        search.controller.toggleFinder()
        #expect(search.controller.finder?.model.project == "Marsh")
        search.controller.toggleFinder()
        #expect(search.controller.finder?.isOpen == false)
        search.controller.find("reed bed")
        #expect(search.controller.finder?.isOpen == true && search.controller.finder?.model.text == "reed bed")
        // Hiding the overlay takes the finder along.
        search.controller.toggle()
        #expect(search.controller.finder?.isOpen == false && !search.controller.window.isVisible)
    }

    @Test func trashAndUndo() async throws {
        let search = try SearchDesk("Second\n")
        defer { search.close() }
        let tv = try search.desk.overlayView()
        await search.start()
        search.desk.type("bittern", into: tv)
        // The note on the page, with typing that isn't saved yet.
        let finder = try await search.find("bittern", "Scratch/Sample.md")
        search.desk.type("!", into: tv)
        finder.view.commandDelete(isRepeat: false)
        #expect(search.exists("Scratch/Sample.md"), "the words are deleted first")
        finder.view.field.stringValue = ""
        finder.model.type("")
        #expect(await search.eventually { finder.model.isCurrent && finder.model.markedItem?.path == "Scratch/Sample.md" })
        finder.view.commandDelete(isRepeat: false)
        #expect(!search.exists("Scratch/Sample.md") && search.controller.noteID != search.desk.note)
        #expect(finder.model.canUndoTrash && finder.model.markedItem?.path != "Scratch/Sample.md")
        finder.model.undoLastTrash()
        #expect(try search.read("Scratch/Sample.md") == "Second\nbittern!")
        #expect(search.controller.noteID == search.desk.note && tv.string == "Second\nbittern!")
    }

    @Test func aProjectDocumentIsNotTrashed() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        _ = try search.desk.workspace.apply(.createProject(name: "Marsh"))
        try search.write("Projects/Marsh/docs/Reeds.md", "# Reeds\n\nbittern\n")
        await search.start()
        let finder = try await search.find("type:note project:Marsh reeds", "Projects/Marsh/docs/Reeds.md")
        finder.view.field.currentEditor()?.selectedRange = NSRange(location: 0, length: 0)
        finder.view.commandDelete(isRepeat: false)
        #expect(finder.model.warning == "Context can't bring this file back from the trash yet, so it was left where it is.")
        #expect(search.exists("Projects/Marsh/docs/Reeds.md") && !finder.model.canUndoTrash)
    }

    @Test func anotherVaultAndQuitting() async throws {
        let search = try SearchDesk("Old bittern\n")
        defer { search.close() }
        await search.start()
        let finder = try await search.find("bittern", "Scratch/Sample.md")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-other-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let other = Workspace(vault: BaseVault(root: root))
        _ = try other.apply(.createNote(.scratch, text: "New avocet"))
        let tv = try search.desk.overlayView()
        search.desk.type("typed", into: tv)
        search.controller.use(other)
        #expect(!finder.isOpen && search.index.vaultRoot == root)
        #expect(try search.desk.file() == "Old bittern\ntyped", "saved in the vault it belongs to")
        #expect(try await search.index.find("bittern", inProject: nil).answer.hits.isEmpty)
        #expect(await search.isBuilt())
        #expect(try await search.index.find("avocet", inProject: nil).answer.hits.count == 1)

        search.desk.type(" at last", into: tv)
        search.controller.quit()
        #expect(other.store(for: .scratch).liveNotes.first?.text == "New avocet at last")
        let file = try #require(other.store(for: .scratch).liveNotes.first.flatMap { other.store(for: .scratch).fileURL(id: $0.id) })
        #expect(try String(contentsOf: file, encoding: .utf8) == "New avocet at last")
        #expect(search.index.vaultRoot == nil)
        await #expect(throws: IndexError.notBuilt) { try await search.index.find("", inProject: nil) }
    }

    /// The project isn't open anywhere, and the file an AI tool reads must
    /// lose the words all the same.
    @Test func aNoteMadePrivateElsewhereLeavesTheProjectFile() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        _ = try search.desk.workspace.apply(.createProject(name: "Marsh"))
        try search.write("Projects/Marsh/docs/Reeds.md", "# Reeds\n\nbittern\n")
        let output = ".context/projects/Marsh.md"
        await search.start()
        #expect(await search.eventually { try search.read(output).contains("bittern") })
        try search.write("Projects/Marsh/docs/Reeds.md", "---\nprivate: true\n---\n# Reeds\n\nbittern\n")
        #expect(await search.eventually { try !search.read(output).contains("bittern") })
        // And when it happened while Context wasn't running.
        try search.write(output, "bittern")
        search.controller.quit()
        search.controller.startIndex()
        #expect(await search.eventually { try !search.read(output).contains("bittern") })
    }

    @Test func anOpenNoteFollowsTheWatcher() async throws {
        let search = try SearchDesk("First\nlast")
        defer { search.close() }
        let tv = try search.desk.overlayView()
        await search.start()
        search.desk.type(" typed", into: tv)
        try search.desk.saveOutside("First, changed\nlast")
        #expect(await search.eventually { tv.string == "First, changed\nlast typed" })
    }

    /// Only another program's change to an open note's own file is worth
    /// reading the whole folder.
    @Test func onlyOtherProgramsChangesAreLookedAt() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        let tv = try search.desk.overlayView()
        let notices = search.controller.notices
        let check = notices.checkOpenNotes
        var checks = 0
        notices.checkOpenNotes = { checks += 1; check() }
        search.desk.type("typed", into: tv)
        search.controller.flushNow()
        await notices.takeUp(["Scratch/Sample.md"])
        search.desk.type(" on", into: tv)
        try search.write("Scratch/Other.md", "other")
        for paths in [["Scratch/Sample.md", ".context/index.json", "Scratch/.draft"], ["Scratch/Other.md"], []] as [Set<String>] { await notices.takeUp(paths) }
        #expect(checks == 0)
        #expect(tv.string == "First\ntyped on" && !tv.hasMarkedText() && tv.window != nil, "typed as it should be")
        // Context may have saved " on" by now, or not. The other program changes
        // the file as it is, or it would be the one that took " on" away.
        let there = try String(contentsOf: search.desk.url, encoding: .utf8)
        try search.desk.saveOutside(there.replacingOccurrences(of: "First", with: "First!"))
        await notices.takeUp(["Scratch/Sample.md"])
        #expect(checks == 1)
        #expect(tv.string == "First!\ntyped on")
        search.controller.flushNow()

        // Renamed: followed. Deleted: looked at once, and it stays on the page.
        let renamed = search.desk.vault.scratch.appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: search.desk.url, to: renamed)
        await notices.takeUp(["Scratch/Sample.md", "Scratch/Renamed.md"])
        #expect(checks == 2 && search.controller.store.fileURL(id: search.controller.noteID)?.lastPathComponent == "Renamed.md")
        try FileManager.default.removeItem(at: renamed)
        for _ in 0..<3 { await notices.takeUp(["Scratch/Renamed.md"]) }
        #expect(checks == 3)
        #expect(tv.string == "First!\ntyped on")
    }

    @Test func aDocumentInTheLibraryFollowsToo() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        _ = try search.desk.workspace.apply(.createProject(name: "Marsh"))
        try search.write("Projects/Marsh/docs/Reeds.md", "Reeds")
        search.controller.library.show(selecting: .doc(project: "Marsh", fileName: "Reeds.md"))
        await search.controller.notices.takeUp([])
        try search.write("Projects/Marsh/docs/Reeds.md", "Reeds grow")
        await search.controller.notices.takeUp(["Projects/Marsh/docs/Reeds.md"])
        #expect(search.controller.library.model?.text == "Reeds grow")
    }

    @Test func theFinderOverTheLibraryOpensThere() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        try search.write("Scratch/Heron.md", "# Heron\n\nkingfisher\n")
        await search.start()
        search.controller.library.show(selecting: .note(.scratch, search.desk.note))
        let page = try #require(search.controller.library.window)
        search.controller.toggleFinder(from: page)
        #expect(search.controller.finder?.panel.parent === page)
        search.press(try await search.find("kingfisher", "Scratch/Heron.md"))
        #expect(search.controller.library.model?.text == "# Heron\n\nkingfisher\n")
        #expect(search.controller.noteID == search.desk.note, "the overlay stays on its note")
        #expect(page.isVisible && !search.controller.window.isVisible)
        // The overlay's hotkey while the finder is over the Library.
        search.controller.toggleFinder(from: page)
        search.controller.toggle()
        #expect(search.controller.window.isVisible)
        search.controller.toggle()
        #expect(search.controller.finder?.isOpen == false && !search.controller.window.isVisible && page.isVisible)
    }

    @Test func escapeTwiceAndTheHotkey() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        let tv = try search.desk.overlayView()
        let window = search.controller.window
        func escape(in window: NSWindow) throws {
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)))
        }
        search.desk.type("typed", into: tv)
        search.controller.toggleFinder()
        let finder = try #require(search.controller.finder)
        finder.panel.delegate = nil
        try escape(in: finder.panel)
        #expect(!finder.isOpen && window.isVisible && window.firstResponder === tv)
        try escape(in: window)
        #expect(!finder.isOpen && !window.isVisible, "the second one closes the overlay, as without a finder")
        #expect(try search.desk.file() == "First\ntyped")
        search.controller.toggle()
        search.desk.type(" on", into: tv)
        #expect(tv.string == "First\ntyped on")

        // The hotkey hides both, and brings back the overlay alone.
        search.controller.toggleFinder()
        search.controller.toggle()
        #expect(!finder.isOpen && !window.isVisible)
        search.controller.toggle()
        #expect(!finder.isOpen && window.isVisible && tv.string == "First\ntyped on")
        #expect(try search.desk.file() == "First\ntyped on")
    }

    /// Another copy of Context has the index: notes are found all the same.
    @Test func aLockedIndex() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        try search.write("Scratch/Heron.md", "# Heron\n\nkingfisher\n")
        try FileManager.default.createDirectory(at: search.support, withIntermediateDirectories: true)
        let lock = Darwin.open(search.support.appendingPathComponent("index.sqlite.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        try #require(lock >= 0)
        defer { Darwin.close(lock) }
        try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
        search.controller.startIndex()
        let finder = try await search.find("kingfisher", "Scratch/Heron.md")
        #expect(finder.model.notice?.hasSuffix("Only notes are searched.") == true)
        search.press(finder)
        #expect(search.controller.note.text == "# Heron\n\nkingfisher\n")
        try #require(flock(lock, LOCK_UN) == 0)
        try search.write("Scratch/Wren.md", "# Wren\n")
        #expect(await search.isBuilt(), "it recovers by itself")
    }

    @Test func theMenusHaveTheirLines() throws {
        let menu = ContextAppDelegate().buildMenu()
        func items(_ title: String) -> [NSMenuItem] { menu.items.first { $0.submenu?.title == title }?.submenu?.items ?? [] }
        let find = items("File").filter { $0.title == "Find…" }
        #expect(find.map(\.keyEquivalent) == ["k", "f"] && find.map(\.isHidden) == [false, true])
        #expect(items("Window").map(\.title) == ["Toggle Context", "Library", "What the AIs changed…"])
        #expect(!items("File").contains { $0.title.hasPrefix("Search") })
    }

    /// Opt-in: set CONTEXT_SNAPSHOT_DIR to a folder.
    @Test(.enabled(if: SnapshotTests.dir != nil)) func pictures() async throws {
        let search = try SearchDesk("Marsh kickoff\nWren and Finch on the call\npassword: Zq8vLm2xRt5wKp9n\nwho owns the jump box?\n")
        defer { search.close() }
        _ = try search.desk.workspace.apply(.createProject(name: "Marsh"))
        try search.write("Projects/Marsh/docs/Reeds.md", "# Reeds\n\nThe jump box moves in spring.\n")
        try search.write("Scratch/Heron.md", "# Heron\n\nAsk Wren about the jump box.\n")
        try search.desk.keepAIEdit(find: "who owns", replace: "Finch owns")
        await search.start()
        _ = try search.desk.overlayView()
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = search.controller.window
            let was = NSApp.appearance
            NSApp.appearance = NSAppearance(named: look)
            window.appearance = NSAppearance(named: look)
            defer { NSApp.appearance = was }
            let finder = try await search.find("jump box", "Scratch/Sample.md")
            #expect(await finderWait { finder.model.preview != nil })
            try SnapshotTests().snap(finder.panel, "20-finder-\(name)")
            search.controller.hideFinder()
            search.controller.showAIHistory()
            let history = try #require(AIHistoryWindowController.shared)
            history.window.appearance = NSAppearance(named: look)
            await ready(history.model)
            try SnapshotTests().snap(history.window, "21-ai-history-\(name)")
            history.window.close()
            search.controller.aiState = .failed(AIActionError.blackedOutReply.message)
            search.controller.render()
            try SnapshotTests().snap(window, "22-refused-\(name)")
            search.controller.rejectProposal()
        }
    }

    /// Processor time of the main thread, which another program's work doesn't
    /// change much. Opt-in: CONTEXT_OPENING=10000 notes in Scratch.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_OPENING"] != nil))
    func mainThreadCosts() async throws {
        let count = ProcessInfo.processInfo.environment["CONTEXT_OPENING"].flatMap(Int.init) ?? 1_000
        func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
        func say(_ name: String, _ all: [Double]) {
            let sorted = all.sorted()
            print("cost, \(name): median \(sorted[sorted.count / 2]) ms, least \(sorted[0]), most \(sorted[sorted.count - 1]), of \(all.count)")
        }
        let (without, with) = (try SearchDesk("First\n"), try SearchDesk("First\n"))
        defer { without.close(); with.close() }
        for desk in [without, with] {
            for number in 0..<count { try desk.write("Scratch/N\(number).md", "# Note \(number)\n\nsome words\n") }
            desk.desk.workspace.store(for: .scratch).reloadFromDisk()
        }
        var took: [[Double]] = [[], []]
        func open(_ times: Int) async {
            took = [[], []]
            for round in 0..<times {
                for which in round % 2 == 0 ? [0, 1] : [1, 0] {
                    let controller = (which == 0 ? without : with).controller
                    let start = now()
                    controller.toggle()
                    controller.window.displayIfNeeded()
                    took[which].append(now() - start)
                    controller.toggle()
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
        await open(5)
        var start = now()
        with.controller.startIndex()
        print("cost, starting the index: \(now() - start) ms")
        await open(20)
        say("opening, no index", took[0]); say("opening, index being built", took[1])
        #expect(await with.isBuilt())
        await open(60)
        say("opening, no index", took[0]); say("opening, index ready", took[1])
        with.controller.quit()

        let store = with.desk.workspace.store(for: .scratch)
        func notice(_ name: String, _ paths: Set<String>, _ before: () throws -> Void = {}) async throws {
            var all: [Double] = []
            for _ in 0..<30 {
                try before()
                start = now()
                await with.controller.notices.takeUp(paths)
                all.append(now() - start)
            }
            say("notice, " + name, all)
        }
        try await notice("1 path", ["Scratch/N1.md"])
        try await notice("500 paths", Set((0..<500).map { "Scratch/N\($0).md" }))
        try await notice("empty", [])
        var number = 0
        try await notice("the open note changed", ["Scratch/Sample.md"]) {
            number += 1
            try with.desk.saveOutside("First \(number)\n")
        }
        start = now()
        for _ in 0..<10 { store.reloadFromDisk() }
        print("cost, reloadFromDisk alone: \((now() - start) / 10) ms")
    }
}

@MainActor
@Suite(.serialized) struct AIHistoryWiringTests {
    @Test func undoingWhileTypingLosesNothing() async throws {
        let desk = try Desk("one two\nthree\n")
        defer { desk.close() }
        try desk.keepAIEdit(find: "two", replace: "TWO")
        let tv = try desk.overlayView()
        desk.controller.openNotes.checkFiles()
        #expect(tv.string == "one TWO\nthree\n")
        desk.controller.showAIHistory()
        let history = try #require(AIHistoryWindowController.shared)
        defer { history.window.close() }
        await ready(history.model)
        #expect(history.model.detail != nil)
        desk.type("typed", into: tv)
        history.model.undoAll()
        #expect(tv.string == "one two\nthree\ntyped", "at once")
        #expect(try desk.file() == "one two\nthree\ntyped")
        desk.type(" on", into: tv)
        #expect(tv.string == "one two\nthree\ntyped on")
        await ready(history.model)

        // With an input method half way through a word.
        try desk.saveOutside("one two\nthree\ntyped on\n")
        desk.controller.openNotes.checkFiles()
        try desk.keepAIEdit(find: "three", replace: "THREE")
        desk.controller.openNotes.checkFiles()
        await history.model.refresh()
        history.model.select(history.model.rows.first?.id)
        await until("the newest turn is shown") { history.model.detail?.keptPaths.isEmpty == false }
        await ready(history.model)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        history.model.undoAll()
        #expect(tv.hasMarkedText(), "left alone")
        tv.insertText("蚊", replacementRange: tv.markedRange())
        desk.controller.flushNow()
        #expect(tv.string.contains("three") && !tv.string.contains("THREE") && tv.string.hasSuffix("蚊"))
        #expect(try desk.file() == tv.string)
        await ready(history.model)
    }

    @Test func theHistoryFollowsTheVaultAndOpensNotes() async throws {
        let desk = try Desk("one two\n")
        defer { desk.close() }
        desk.controller.showAIHistory()
        let history = try #require(AIHistoryWindowController.shared)
        defer { history.window.close() }
        #expect(history.model.workspaceProvider() === desk.workspace)
        #expect(history.model.openNote("Scratch/Sample.md"))
        // No dialog: the window says it itself.
        #expect(!history.model.openNote("Scratch/Missing.md"))
    }
}

/// Answers every call with `reply`, and keeps what it was sent.
private final class WireTap: ModelTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []
    private let reply: String
    var sent: [String] { lock.withLock { bodies } }

    /// While the answer is on its way.
    private let during: @Sendable () -> Void

    init(reply: String, during: @escaping @Sendable () -> Void = {}) { (self.reply, self.during) = (reply, during) }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        lock.withLock { bodies.append(String(decoding: body, as: UTF8.self)) }
        during()
        return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": reply]]]]))
    }
}

@MainActor
@Suite(.serialized) struct AIActionPrivacyTests {
    private let secret = "Zq8vLm2xRt5wKp9n"

    private func run(_ action: AIAction, on desk: Desk, reply: String) async -> WireTap {
        let tap = WireTap(reply: reply)
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: tap) }
        desk.controller.runAI(action)
        await until("answered") { if case .thinking = desk.controller.aiState { false } else { true } }
        return tap
    }

    @Test func aPasswordIsNeverSentAndStaysInTheNote() async throws {
        let desk = try Desk("Jump box\npassword: \(secret)\n")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let tap = await run(.summarize, on: desk, reply: "- one jump box")
        #expect(tap.sent.count == 1 && !tap.sent[0].contains(secret) && tap.sent[0].contains("blacked out"))
        guard case .ready(let proposal, _) = desk.controller.aiState else { Issue.record("no proposal"); return }
        #expect(proposal.original.contains(secret))
        desk.controller.acceptProposal()
        desk.controller.flushNow()
        #expect(tv.string.contains(secret) && tv.string.contains("- one jump box"))
        #expect(try desk.file() == tv.string)
    }

    @Test func aProjectsPasswordIsNotSentEither() async throws {
        let desk = try Desk("The portal moved\n")
        defer { desk.close() }
        _ = try desk.workspace.apply(.createProject(name: "Marsh"))
        try desk.saveOutside("# Marsh\n\npassword: \(secret)\n", to: desk.vault.root.appendingPathComponent("Projects/Marsh/context.md"))
        let tap = await run(.extract(project: "Marsh"), on: desk, reply: "- portal moved")
        #expect(tap.sent.count == 1 && !tap.sent[0].contains(secret))
        guard case .ready(let proposal, _) = desk.controller.aiState else { Issue.record("no proposal"); return }
        #expect(proposal.original.contains(secret) && proposal.proposed.contains(secret))
    }

    @Test func aReplyWithTheMarkChangesNothing() async throws {
        let desk = try Desk("Jump box\npassword: \(secret)\n")
        defer { desk.close() }
        let before = try desk.file()
        _ = await run(.tidy, on: desk, reply: "# Jump box\n\npassword: \(BlackOut.mark)")
        #expect(desk.controller.aiState == .failed(AIActionError.blackedOutReply.message))
        desk.controller.acceptProposal()
        desk.controller.flushNow()
        #expect(try desk.file() == before)
    }

    /// Also when another program made it private and nobody told the page.
    @Test func aPrivateNoteSendsNothing() async throws {
        let desk = try Desk("Jump box\n")
        defer { desk.close() }
        _ = try desk.overlayView()
        try desk.saveOutside("---\nprivate: true\n---\nJump box\n")
        let tap = await run(.tidy, on: desk, reply: "- no")
        #expect(tap.sent.isEmpty)
        #expect(desk.controller.aiState == .failed(AIActionError.privateNote.message))
    }

    /// "No AI ever sees": by a tag, by a folder, and when nobody can tell.
    @Test func whatThePersonKeepsFromAIsSendsNothing() async throws {
        let settings = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-list-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: settings) }
        let list = HiddenList(settingsURL: settings) { String(decoding: $0, as: UTF8.self).components(separatedBy: "\n") }
        let desk = try Desk("Jump box #client\n", hiddenList: list)
        defer { desk.close() }
        _ = try desk.workspace.apply(.createProject(name: "Marsh"))
        try desk.saveOutside("# Marsh\n\nwords\n", to: desk.vault.root.appendingPathComponent("Projects/Marsh/context.md"))
        for (line, action, expected) in [
            ("#client", AIAction.tidy, AIActionError.privateNote.message), ("Scratch/", .tidy, AIActionError.privateNote.message),
            ("Projects/Marsh/", .extract(project: "Marsh"), AIActionError.privateProject.message),
            ("client", .tidy, HiddenListError.messageForPerson), ("Gone/", .tidy, HiddenListError.messageForPerson),
        ] {
            try Data(line.utf8).write(to: settings, options: .atomic)
            let tap = await run(action, on: desk, reply: "- no")
            #expect(tap.sent.isEmpty && desk.controller.aiState == .failed(expected), "\(line)")
        }
        try Data("#other".utf8).write(to: settings, options: .atomic)
        #expect(await run(.tidy, on: desk, reply: "- yes").sent.count == 1)
    }

    /// "What the AI gets" asks the same list as an action: nothing of a note
    /// that is hidden, by tag or folder, and nothing when nobody can tell.
    @Test func theEyeShowsNothingOfWhatThePersonKeepsFromAIs() async throws {
        let settings = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-list-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: settings) }
        let list = HiddenList(settingsURL: settings) { String(decoding: $0, as: UTF8.self).components(separatedBy: "\n") }
        let desk = try Desk("Jump box #client\n", hiddenList: list)
        defer { desk.close() }
        for line in ["#client", "Scratch/", "client", "Gone/"] {
            try Data(line.utf8).write(to: settings, options: .atomic)
            let gets = try #require(await desk.controller.showAIGets().value)
            #expect(gets.text == nil && gets.tokens == 0, "\(line)")
        }
        try Data("#other".utf8).write(to: settings, options: .atomic)
        let open = try #require(await desk.controller.showAIGets().value)
        #expect(open.text != nil)
    }

    /// An action sends the whole note, so one with parts left out isn't sent.
    @Test func aNoteItsCompanionKeepsFromAIsSendsNothing() async throws {
        let page = "Jump box\n"
        let hash = SHA256.hash(data: Data(page.utf8)).map { String(format: "%02x", $0) }.joined()
        let desk = try Desk(page)
        defer { desk.close() }
        let head = "---\nsource: \(desk.url.lastPathComponent)\nsource_hash: \(hash)\n"
        let place = URL(fileURLWithPath: desk.url.path + ".md")
        let nowhere = String(repeating: "0", count: 64)
        for companion in ["#private\n", head + "leave_out: [p1]\n---\n", "private: true\n",
                          "---\nsource: \(desk.url.lastPathComponent)\nsource_hash: \(nowhere)\nleave_out: [p1]\n---\n",
                          "---\nsource_hash: 12\n---\n"] {
            try desk.saveOutside(companion, to: place)
            let tap = await run(.tidy, on: desk, reply: "- no")
            #expect(tap.sent.isEmpty && desk.controller.aiState == .failed(AIActionError.privateNote.message), "\(companion)")
        }
        // Renamed: the companion stayed behind under the old name.
        try FileManager.default.removeItem(at: place)
        let stray = desk.url.deletingLastPathComponent().appendingPathComponent("Old.md.md")
        try desk.saveOutside("---\nsource: Old.md\nsource_hash: \(hash)\nleave_out: [p1]\n---\n", to: stray)
        let renamedTap = await run(.tidy, on: desk, reply: "- no")
        #expect(renamedTap.sent.isEmpty && desk.controller.aiState == .failed(AIActionError.privateNote.message), "renamed")
        try FileManager.default.removeItem(at: stray)
        try desk.saveOutside(head + "---\nmine\n", to: place)
        #expect(await run(.tidy, on: desk, reply: "- yes").sent.count == 1)
    }

    enum When: CaseIterable { case atOnce, afterTheMeter, duringTheAnswer }

    @Test(arguments: When.allCases, [false, true])
    func madePrivateMeanwhile(_ when: When, _ isProject: Bool) async throws {
        let desk = try Desk("Jump box\n")
        defer { desk.close() }
        _ = try desk.workspace.apply(.createProject(name: "Marsh"))
        let url = isProject ? desk.vault.root.appendingPathComponent("Projects/Marsh/context.md") : desk.url
        let hide: @Sendable () -> Void = { try? Data("---\nprivate: true\n---\nJump box\n".utf8).write(to: url, options: .atomic) }
        let tap = WireTap(reply: "- one", during: { if when == .duringTheAnswer { hide() } })
        let released = ReleaseCount()
        desk.controller.aiClient = {
            ModelClient(apiKey: "made-up", transport: tap, gate: { _, _, _, _ in
                if when == .afterTheMeter { hide() }
                return { released.add() }
            })
        }
        desk.controller.runAI(isProject ? .extract(project: "Marsh") : .tidy)
        if when == .atOnce { hide() }
        await until("answered") { if case .thinking = desk.controller.aiState { false } else { true } }
        #expect(tap.sent.count == (when == .duringTheAnswer ? 1 : 0))
        #expect(desk.controller.aiState == .failed((isProject ? AIActionError.privateProject : .privateNote).message))
        #expect(released.count == 1, "the meter gets its reservation back once")
    }

    /// Typed, not saved yet.
    @Test func madePrivateByTyping() async throws {
        let desk = try Desk("Jump box\n")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let tap = WireTap(reply: "- one")
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: tap) }
        desk.controller.runAI(.tidy)
        desk.type("#private ", into: tv)
        await until("answered") { if case .thinking = desk.controller.aiState { false } else { true } }
        #expect(tap.sent.isEmpty && desk.controller.aiState == .failed(AIActionError.privateNote.message))
    }
}

private final class ReleaseCount: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    var count: Int { lock.withLock { number } }
    func add() { lock.withLock { number += 1 } }
}
