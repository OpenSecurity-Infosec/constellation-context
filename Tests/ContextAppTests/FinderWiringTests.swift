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
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-support-\(UUID().uuidString)", isDirectory: true)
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

    func eventually(_ condition: () async throws -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(120)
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
        #expect(await search.eventually { try await search.index.find("", inProject: nil).answer.hits.first?.path == "Scratch/Heron.md" })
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
        #expect(search.revealed.map(\.lastPathComponent) == ["plan.pdf"])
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

    /// A save is no news, but the same file with another text is.
    @Test func onlyOtherProgramsChangesAreLookedAt() async throws {
        let search = try SearchDesk("First\n")
        defer { search.close() }
        let tv = try search.desk.overlayView()
        search.controller.startIndex()
        let hear = search.index.onFilesChanged
        search.controller.quit()
        search.controller.notices.waiting = nil
        #expect(await finderWait { !search.controller.notices.isBusy })
        search.desk.type("typed", into: tv)
        search.controller.flushNow()
        search.desk.type(" on", into: tv)
        hear(["Scratch/Sample.md", ".context/index.json", "Scratch/.draft"])
        #expect(search.controller.notices.waiting == nil)
        try search.desk.saveOutside("First!\ntyped")
        hear(["Scratch/Sample.md"])
        #expect(search.controller.notices.waiting == ["Scratch/Sample.md"])
        hear([])
        hear(["Scratch/Other.md"])
        #expect(search.controller.notices.waiting == [], "anything stays anything")
        #expect(await finderWait { tv.string == "First!\ntyped on" })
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

    /// Opt-in, because it takes minutes: CONTEXT_OPENING=10000 notes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_OPENING"] != nil))
    func openingTheOverlay() async throws {
        let count = ProcessInfo.processInfo.environment["CONTEXT_OPENING"].flatMap(Int.init) ?? 1_000
        let search = try SearchDesk("First\n")
        defer { search.close() }
        let words = (0..<120).map { "word\($0)" }.joined(separator: " ")
        for number in 0..<count { try search.write("\(number % 5 == 0 ? "Scratch" : "Papers")/N\(number).md", "# Note \(number)\n\n\(words)\n") }
        search.desk.workspace.store(for: .scratch).reloadFromDisk()
        func open(_ name: String, times: Int) async {
            var took: [Double] = []
            for _ in 0..<times {
                if search.controller.window.isVisible { search.controller.toggle() }
                let time = ContinuousClock().measure {
                    search.controller.toggle()
                    search.controller.window.displayIfNeeded()
                }
                took.append(time / .milliseconds(1))
                try? await Task.sleep(for: .milliseconds(50))
            }
            took.sort()
            print("opening, \(name): median \(took[took.count / 2]) ms, most \(took[took.count - 1]) ms")
        }
        await open("warming up", times: 10)
        await open("without an index", times: 40)
        let launch = ContinuousClock().measure { search.controller.startIndex() }
        print("opening: starting the index held the main thread \(launch / .milliseconds(1)) ms")
        await open("while the index is built", times: 40)
        print("opening: still building: \((try? await search.index.find("", inProject: nil).notice != nil) ?? true)")
        #expect(await search.isBuilt())
        await open("with the index", times: 40)
        let notice = ContinuousClock().measure { search.controller.lookAt(["Scratch/N0.md"]) }
        print("opening: one notice held the main thread \(notice / .milliseconds(1)) ms")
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

    init(reply: String) { self.reply = reply }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        lock.withLock { bodies.append(String(decoding: body, as: UTF8.self)) }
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
}
