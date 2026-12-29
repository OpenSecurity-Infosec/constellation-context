import AppKit
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import os
import Testing

/// A linked folder that can stop answering.
private final class Gate: VaultConnector {
    private struct State {
        var isShut = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var writes = 0
    }

    private let inner: ObsidianConnector
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ vault: LinkedVault) {
        inner = ObsidianConnector(id: vault.id, displayName: vault.name, root: URL(fileURLWithPath: vault.path ?? "/nowhere", isDirectory: true))
    }

    /// How many writes were asked for.
    var writes: Int { state.withLock { $0.writes } }
    func shut() { state.withLock { $0.isShut = true } }
    func open() {
        let waiting = state.withLock { state in
            defer { (state.isShut, state.waiting) = (false, []) }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    private func pass() async {
        await withCheckedContinuation { next in
            let goesOn = state.withLock { state in
                if state.isShut { state.waiting.append(next) }
                return !state.isShut
            }
            if goesOn { next.resume() }
        }
    }

    var id: String { inner.id }
    var displayName: String { inner.displayName }
    var kind: VaultKind { .obsidian }
    var folder: URL? { inner.folder }
    func file(of ref: VaultNoteRef) -> URL? { inner.file(of: ref) }
    func list() async throws -> [VaultNoteSummary] { try await inner.list() }
    func search(_ query: String) async throws -> [VaultNoteSummary] { try await inner.search(query) }
    func read(_ ref: VaultNoteRef) async throws -> VaultNote {
        await pass()
        return try await inner.read(ref)
    }
    func write(_ note: VaultNote) async throws -> VaultNote {
        state.withLock { $0.writes += 1 }
        await pass()
        return try await inner.write(note)
    }
    func create(title: String, body: String) async throws -> VaultNote { try await inner.create(title: title, body: body) }
}

/// What is typed in a note of a linked folder, on its way to the file.
@MainActor
@Suite(.serialized) struct LinkedSavesTests {
    @MainActor private final class Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-linked-saves-\(UUID().uuidString)", isDirectory: true)
        let desk: Desk
        private(set) var gates: [String: Gate] = [:]
        private var window: NSWindow?
        var replies: [Bool] = []

        init() throws {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("Main"), withIntermediateDirectories: true)
            let settings = folder.appendingPathComponent("list")
            try Data("Clients/".utf8).write(to: settings)
            desk = try Desk("First own note\n", hiddenList: HiddenList(settingsURL: settings) { String(decoding: $0, as: UTF8.self).components(separatedBy: "\n") })
            try FileManager.default.createDirectory(at: clients, withIntermediateDirectories: true)
        }

        var main: URL { folder.appendingPathComponent("Main") }
        var clients: URL { desk.vault.root.appendingPathComponent("Clients") }
        var plan: URL { main.appendingPathComponent("Plan.md") }
        var own: LibraryItemID { .note(.scratch, desk.note) }
        var notes: OpenNotes { desk.controller.openNotes }
        /// The real Library.
        var model: LibraryModel { get throws { try #require(desk.controller.library.model) } }

        func openLibrary() throws {
            desk.controller.library.show(selecting: own)
            window = desk.controller.library.window
            try model.connect = { [weak self] vault in
                let gate = Gate(vault)
                self?.gates[vault.id] = gate
                return gate
            }
        }

        /// Links a folder and opens its Plan.md, which says `text`.
        @discardableResult
        func open(_ text: String, in root: URL? = nil) async throws -> LibraryItemID {
            if desk.controller.library.model == nil { try openLibrary() }
            let root = root ?? main, model = try model
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: root.appendingPathComponent("Plan.md"))
            let vault = try #require(desk.controller.libraryRegistry).linkObsidian(folder: root)
            model.reloadSources()
            let id = LibraryItemID.linked(VaultNoteRef(vaultID: vault.id, noteID: "Plan.md"))
            model.selection = id
            try await until { model.text == text }
            return id
        }

        func gate(_ id: LibraryItemID) throws -> Gate {
            guard case .linked(let ref) = id else { throw WorkspaceError.noSuchNote }
            return try #require(gates[ref.vaultID])
        }

        /// The person writes behind all that is there.
        func type(_ text: String) throws { try model.textChanged(model.text + text) }

        func until(_ what: String = #function, _ condition: () -> Bool) async throws {
            try #require(await waitInTurns(what, pump: {}) { condition() })
        }

        func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

        /// The notes in Scratch, as their files say, but for the first one.
        var scratch: [String] {
            let files = (try? FileManager.default.contentsOfDirectory(at: desk.vault.scratch, includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "md" }.compactMap(text).filter { $0 != "First own note\n" }
        }

        var kept: String { scratch.first ?? "" }

        func quit() -> NSApplication.TerminateReply { desk.controller.shouldQuit { self.replies.append($0) } }

        func close() {
            gates.values.forEach { $0.open() }
            window?.orderOut(nil)
            desk.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - Another program's version

    @Test(arguments: [-3_600.0, 0, 3_600]) func anotherVersionIsJoinedWhateverItsDate(_ seconds: Double) async throws {
        let bench = try Bench()
        defer { bench.close() }
        try await bench.open("one\n\ntwo\n")
        let date = try #require(FileManager.default.attributesOfItem(atPath: bench.plan.path)[.modificationDate] as? Date)
        try bench.type("typed\n")
        try bench.desk.saveOutside("one other\n\ntwo\n", to: bench.plan)
        try FileManager.default.setAttributes([.modificationDate: date.addingTimeInterval(seconds)], ofItemAtPath: bench.plan.path)
        try bench.model.saveNow()
        try await bench.until { bench.text(bench.plan) == "one other\n\ntwo\ntyped\n" }
        #expect(bench.scratch.isEmpty)
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(try bench.model.text == "one other\n\ntwo\ntyped\n")
    }

    /// On the same words the other version is in Scratch, and the Library goes on saying so.
    @Test func aClashIsToldAndStaysTold() async throws {
        let bench = try Bench()
        defer { bench.close() }
        try await bench.open("one two\n")
        try bench.model.textChanged("one mine\n")
        try bench.desk.saveOutside("one theirs\n", to: bench.plan)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3_600)], ofItemAtPath: bench.plan.path)
        try bench.model.saveNow()
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(bench.text(bench.plan) == "one mine\n")
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("one theirs\n"))
        #expect(!NotePrivacy.isPrivate(text: bench.kept))
        #expect(try bench.model.status?.contains("conflict") == true)
    }

    @Test func aDeletedNoteIsNotBroughtBack() async throws {
        let bench = try Bench()
        defer { bench.close() }
        try await bench.open("one\n")
        try FileManager.default.removeItem(at: bench.plan)
        try bench.type("typed\n")
        try bench.model.saveNow()
        try await bench.until { (try? bench.model.status) == VaultError.notFound.message }
        #expect(!FileManager.default.fileExists(atPath: bench.plan.path))
        #expect(try bench.model.text == "one\ntyped\n")
        try await bench.model.settleLinked()
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("one\ntyped\n"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: bench.main.path).isEmpty)
    }

    // MARK: - A folder no AI sees

    /// Asks at every moment a page tells its parts of, as the writer does.
    @MainActor private final class Watcher: EditorExtension {
        weak var view: ContextTextView?
        var privacy: WriterPrivacy?
        var wrong = 0, asked = 0
        func install(textView: ContextTextView, scroll: NSScrollView) { (view, privacy) = (textView, WriterExtension.privacy(for: textView)) }
        func look() {
            guard let text = view?.textStorage?.string, text.contains("secret"), let privacy else { return }
            asked += 1
            if privacy.mayRead() || privacy.mayReadNow() { wrong += 1 }
        }
        func textChanged(edit: TextEdit) { privacy?.textChanged(); look() }
        func textReplaced() { privacy?.textChanged(); look() }
        func selectionChanged(_ range: NSRange) { look() }
        func styling(storage: NSTextStorage, lines: NSRange?) {
            if lines == nil { privacy?.textChanged() }
            look()
        }
    }

    /// The linked folder is a link, and it leads to a hidden folder now.
    @Test(arguments: [-9_000.0, 9_000]) func aNoteThatLiesInAHiddenFolderNowIsNeverOpen(_ seconds: Double) async throws {
        let bench = try Bench()
        defer { bench.close() }
        let link = bench.folder.appendingPathComponent("link"), fm = FileManager.default
        let secret = bench.clients.appendingPathComponent("Plan.md")
        try Data("the secret plan\n".utf8).write(to: secret)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: seconds)], ofItemAtPath: secret.path)
        try Data("the open plan\n".utf8).write(to: bench.plan)
        try fm.createSymbolicLink(at: link, withDestinationURL: bench.main)
        let id = try #require(bench.desk.controller.libraryRegistry).linkObsidian(folder: link).id
        let view = try bench.desk.libraryView(.linked(VaultNoteRef(vaultID: id, noteID: "Plan.md"))), watcher = Watcher()
        view.install([watcher], scroll: try #require(view.enclosingScrollView))
        try await bench.until { view.string.contains("open") }
        try await bench.until { watcher.privacy?.mayReadNow() == true }
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: bench.clients)
        bench.desk.model.reloadSources()
        bench.desk.type("typed", into: view)
        bench.desk.controller.openNotes.save()
        try await bench.until {
            watcher.look()
            return bench.notes.unsavedLinked.isEmpty && bench.text(secret)?.contains("typed") == true
        }
        #expect(watcher.asked > 0 && watcher.wrong == 0)
        #expect(bench.text(secret)?.contains("secret") == true, "the other folder's note was written over")
        #expect(bench.text(bench.plan) == "the open plan\n")
        #expect(watcher.privacy?.mayReadNow() == false)
        // What the open note said where the two clash is in no danger; a copy of the hidden one is hidden.
        #expect(bench.scratch.allSatisfy { !$0.contains("secret") || NotePrivacy.isPrivate(text: $0) })
    }

    /// The same words are there, so nothing clashes and the page stays as it is.
    @Test func afterAWriteThePlaceIsAskedAgain() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let link = bench.folder.appendingPathComponent("link"), fm = FileManager.default
        try Data("the plan\n".utf8).write(to: bench.clients.appendingPathComponent("Plan.md"))
        try Data("the plan\n".utf8).write(to: bench.plan)
        try fm.createSymbolicLink(at: link, withDestinationURL: bench.main)
        let vault = try #require(bench.desk.controller.libraryRegistry).linkObsidian(folder: link).id
        let id = LibraryItemID.linked(VaultNoteRef(vaultID: vault, noteID: "Plan.md"))
        let view = try bench.desk.libraryView(id)
        try await bench.until { view.string.contains("plan") }
        let privacy = WriterExtension.privacy(for: view)
        #expect(privacy.mayReadNow())
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: bench.clients)
        bench.desk.model.reloadSources()
        bench.desk.type("typed", into: view)
        bench.desk.controller.openNotes.save()
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(!privacy.mayReadNow() && bench.notes.place(of: id).file?.path.contains("/Clients/") == true)
    }

    /// Scratch is open to AIs, so what comes there from a hidden folder is marked.
    @Test func copiesFromAHiddenFolderArePrivate() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let folder = bench.clients.appendingPathComponent("Halden")
        let id = try await bench.open("one two\n", in: folder)
        try bench.model.textChanged("one mine\n")
        try bench.desk.saveOutside("one theirs\n", to: folder.appendingPathComponent("Plan.md"))
        try bench.model.saveNow()
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(bench.scratch.count == 1)
        try bench.gate(id).shut()
        try bench.type("typed\n")
        #expect(bench.quit() == .terminateLater)
        try await bench.until { try! bench.gate(id).writes == 3 }
        bench.desk.time.pass(5)
        try await bench.until { bench.replies == [true] }
        #expect(bench.scratch.count == 2 && bench.scratch.allSatisfy { NotePrivacy.isPrivate(text: $0) })
    }

    // MARK: - The last words

    @Test func wordsTypedJustBeforeQuittingReachTheFile() async throws {
        let bench = try Bench()
        defer { bench.close() }
        try await bench.open("one\n")
        #expect(bench.quit() == .terminateNow, "nothing to wait for")
        try bench.type("typed\n")
        #expect(bench.quit() == .terminateLater)
        #expect(bench.quit() == .terminateCancel, "the second ⌘Q")
        try await bench.until { !bench.replies.isEmpty }
        #expect(bench.replies == [true] && bench.text(bench.plan) == "one\ntyped\n")
        #expect(bench.scratch.isEmpty && bench.quit() == .terminateNow)
    }

    /// Letters an input method still composes, and a save that is on its way already.
    @Test func whatIsBeingComposedAndSavedCountsToo() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let id = try await bench.open("one")
        let model = try bench.model
        model.editing = true
        try await bench.until { model.editor.view != nil }
        let view = try #require(model.editor.view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.setMarkedText(" にほ", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!model.linkedMustSettle)
        try bench.gate(id).shut()
        #expect(bench.quit() == .terminateLater)
        try await bench.until { try! bench.gate(id).writes == 1 }
        // Typed while the last save is on its way.
        try bench.type(" more")
        try bench.gate(id).open()
        try await bench.until { !bench.replies.isEmpty }
        #expect(bench.text(bench.plan) == "one にほ more" && bench.scratch.isEmpty)
    }

    @Test func aVaultThatHangsHoldsUpQuittingForAMomentOnly() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let id = try await bench.open("---\ntags: [a]\n---\none\n")
        try bench.gate(id).shut()
        try bench.type("typed\n")
        #expect(bench.quit() == .terminateLater)
        try await bench.until { try! bench.gate(id).writes == 1 }
        #expect(bench.replies.isEmpty && bench.scratch.isEmpty)
        bench.desk.time.pass(5)
        try await bench.until { !bench.replies.isEmpty }
        #expect(bench.replies == [true])
        let kept = try #require(bench.scratch.first)
        #expect(kept.contains("Kept from “Plan” in Main") && kept.contains("tags: [a]") && kept.hasSuffix("one\ntyped\n"))
        #expect(bench.scratch.count == 1 && !NotePrivacy.isPrivate(text: kept))
        #expect(bench.text(bench.plan)?.contains("typed") == false)
        // It was waited for, and that is that.
        #expect(bench.quit() == .terminateNow)
    }

    /// It answers, and says no: nobody has to wait.
    @Test func aVaultThatIsAwayDoesNotHoldUpQuitting() async throws {
        let bench = try Bench()
        defer { bench.close() }
        try await bench.open("one\n")
        let away = bench.folder.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: bench.main, to: away)
        try bench.type("typed\n")
        #expect(bench.quit() == .terminateLater)
        try await bench.until { !bench.replies.isEmpty }
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("one\ntyped\n"))
        #expect(!FileManager.default.fileExists(atPath: bench.main.path))
        #expect(bench.text(away.appendingPathComponent("Plan.md")) == "one\n")
    }

    /// The Mac can end an app without asking it.
    @Test func quittingWithoutAQuestionKeepsThemInScratch() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let id = try await bench.open("one\n")
        try bench.gate(id).shut()
        try bench.type("typed\n")
        bench.notes.quitting(Notification(name: NSApplication.willTerminateNotification))
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("one\ntyped\n"))
    }

    enum Leaving: CaseIterable { case window, note, pause }

    @Test(arguments: Leaving.allCases) func leavingTheNoteSavesIt(_ how: Leaving) async throws {
        let bench = try Bench()
        defer { bench.close() }
        try await bench.open("one\n")
        try bench.type("typed\n")
        switch how {
        case .window: try #require(bench.desk.controller.library.window).close()
        case .note: try bench.model.selection = bench.own
        case .pause: bench.desk.time.pass(0.6)
        }
        try await bench.until { bench.text(bench.plan) == "one\ntyped\n" }
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(bench.scratch.isEmpty)
    }

    @Test func anUnlinkedVaultGetsItsLastWords() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let id = try await bench.open("one\n"), registry = try #require(bench.desk.controller.libraryRegistry)
        guard case .linked(let ref) = id else { return }
        try bench.type("typed\n")
        try registry.remove(id: ref.vaultID)
        try bench.model.reloadSources()
        try await bench.until { bench.text(bench.plan) == "one\ntyped\n" }
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(bench.scratch.isEmpty)
        // What is typed from now on has no vault to go to, and the page goes on in Scratch.
        try bench.type("later\n")
        bench.desk.time.pass(0.6)
        #expect(bench.scratch.count == 1 && bench.kept.contains("in Main") && bench.kept.hasSuffix("one\ntyped\nlater\n"))
        #expect(try bench.model.selection != id)
        try bench.type("last\n")
        bench.desk.time.pass(0.6)
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("later\nlast\n"))
        #expect(bench.text(bench.plan) == "one\ntyped\n")
    }

    @Test func anUnlinkedVaultThatHangsLeavesThemInScratch() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let id = try await bench.open("one\n"), gate = try bench.gate(id)
        guard case .linked(let ref) = id else { return }
        gate.shut()
        try bench.type("typed\n")
        try #require(bench.desk.controller.libraryRegistry).remove(id: ref.vaultID)
        try bench.model.reloadSources()
        try await bench.until { gate.writes == 1 }
        #expect(bench.scratch.isEmpty)
        // The wait begins a moment later.
        try await bench.until {
            bench.desk.time.pass(1)
            return !bench.scratch.isEmpty
        }
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("one\ntyped\n") && bench.notes.unsavedLinked.isEmpty)
    }

    @Test func anotherContextVaultLeavesThemInTheOldOne() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let id = try await bench.open("one\n"), next = bench.folder.appendingPathComponent("Next")
        try bench.gate(id).shut()
        try bench.type("typed\n")
        bench.desk.controller.use(Workspace(vault: BaseVault(root: next)))
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("one\ntyped\n"))
    }

    @Test func aVaultThatHangsHoldsUpNoOther() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let first = try await bench.open("one\n"), other = bench.folder.appendingPathComponent("Other")
        // Another vault is read first, because linking it makes new connectors.
        let second = try await bench.open("two\n", in: other)
        try bench.model.selection = first
        try await bench.until { (try? bench.model.text) == "one\n" }
        try bench.gate(first).shut()
        try bench.type("typed\n")
        try bench.model.selection = second
        try await bench.until { (try? bench.model.text) == "two\n" }
        try bench.type("typed\n")
        try bench.model.saveNow()
        try await bench.until { bench.text(other.appendingPathComponent("Plan.md")) == "two\ntyped\n" }
        try await bench.until { bench.notes.unsavedLinked == [first] }
        #expect(bench.text(bench.plan) == "one\n")
        try bench.gate(first).open()
        try await bench.until { bench.text(bench.plan) == "one\ntyped\n" }
    }

    /// The page is empty until a slow vault gives the note.
    @Test func wordsTypedBeforeTheNoteIsThereJoinIt() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let id = try await bench.open("---\ntags: [a]\n---\none\n"), model = try bench.model, gate = try bench.gate(id)
        /// Goes away and comes back while the vault says nothing.
        func openSlowly() {
            model.selection = bench.own
            model.saveNow()
            #expect(bench.notes.text(of: id) == nil)
            gate.shut()
            model.selection = id
            #expect(model.text.isEmpty)
        }
        openSlowly()
        model.textChanged("early")
        gate.open()
        try await bench.until { model.text == "---\ntags: [a]\n---\nearly\none\n" }
        model.saveNow()
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(bench.text(bench.plan) == model.text)
        // Left again before it is there.
        openSlowly()
        model.textChanged("first\n")
        model.selection = bench.own
        gate.open()
        try await bench.until { bench.notes.unsavedLinked.isEmpty }
        #expect(bench.text(bench.plan) == "---\ntags: [a]\n---\nfirst\nearly\none\n" && bench.scratch.isEmpty)
        // It never comes.
        openSlowly()
        model.textChanged("never\n")
        #expect(bench.quit() == .terminateLater)
        try await bench.until {
            bench.desk.time.pass(1)
            return !bench.replies.isEmpty
        }
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("never\n"))
        #expect(bench.text(bench.plan)?.contains("never") == false)
    }

    /// It turns out to be a board, which is no text to type in.
    @Test func wordsTypedBeforeABoardIsThereStayOffIt() async throws {
        let bench = try Bench()
        defer { bench.close() }
        try bench.openLibrary()
        let board = bench.main.appendingPathComponent("Drawing.md"), model = try bench.model
        try SampleBoards.obsidian.write(to: board)
        model.connect = { ObsidianConnector(id: $0.id, displayName: $0.name, root: bench.main) }
        let vault = try #require(bench.desk.controller.libraryRegistry).linkObsidian(folder: bench.main)
        model.reloadSources()
        model.selection = .linked(VaultNoteRef(vaultID: vault.id, noteID: "Drawing.md"))
        model.textChanged("early\n")
        try await bench.until { !bench.scratch.isEmpty }
        await model.settleLinked()
        #expect(bench.scratch.count == 1 && bench.kept.hasSuffix("early\n"))
        #expect(try Data(contentsOf: board) == SampleBoards.obsidian)
    }

    // MARK: - Everything mixed

    /// Eight walks; `STRESS_SEEDS=40` makes forty, and `STRESS_SEED=5` just that one.
    nonisolated static let seeds: [UInt64] = ProcessInfo.processInfo.environment["STRESS_SEED"].flatMap(UInt64.init).map { [$0] }
        ?? Array(1...(ProcessInfo.processInfo.environment["STRESS_SEEDS"].flatMap(UInt64.init) ?? 8))

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.matches(of: /[mo][0-9]{5}/).map { String($0.output) })
    }

    /// Typing and saves here, and another program that saves with older, newer
    /// and the same dates, deletes and renames. A word may only be gone when
    /// the side that took it out had it before its eyes. All others are in a
    /// file of the vault, on the page, or in Scratch, where a clash is told.
    @Test(arguments: seeds) func noWordOfEitherSideIsLost(_ seed: UInt64) async throws {
        var dice = Dice(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
        let bench = try Bench(), fm = FileManager.default
        defer { bench.close() }
        var number = 0, all = Set<String>(), taken = Set<String>(), log: [String] = []
        func word(_ who: String) -> String {
            number += 1
            let word = who + String(format: "%05d", number)
            all.insert(word)
            return word
        }
        /// One small edit, as a person or a program makes it on what it sees.
        func edited(_ text: String, _ who: String) -> String {
            var lines = text.components(separatedBy: "\n")
            let at = Int.random(in: 0..<lines.count, using: &dice)
            switch Int.random(in: 0..<10, using: &dice) {
            case 0..<4: lines[at] += (lines[at].isEmpty ? "" : " ") + word(who)
            case 4..<7: lines.insert(word(who), at: at)
            case 7: lines[at] = word(who) + " " + lines[at]
            case 8: lines[at] = word(who)
            default: if lines.count > 4 { lines.remove(at: at) } else { lines.append(word(who)) }
            }
            return lines.joined(separator: "\n")
        }
        let start = (0..<8).map { _ in "line " + word("o") }.joined(separator: "\n") + "\n"
        let id = try await bench.open(start), model = try bench.model
        /// Another program's save, in one step. What it never saw and wrote over is its doing.
        func save(_ new: String, seen: String?) throws {
            let draft = bench.folder.appendingPathComponent("draft"), date = (try? fm.attributesOfItem(atPath: bench.plan.path)[.modificationDate]) as? Date
            try Data(new.utf8).write(to: draft)
            let step = [-90_000.0, -60, 0, 0, 60, 9_000].randomElement(using: &dice)!
            try fm.setAttributes([.modificationDate: (date ?? Date()).addingTimeInterval(step)], ofItemAtPath: draft.path)
            if VaultFile.swap(draft, bench.plan) == 0 {
                taken.formUnion(Self.words(bench.text(draft) ?? "").subtracting(Self.words(new)))
                try fm.removeItem(at: draft)
            } else {
                try VaultFile.move(draft, to: bench.plan)
            }
            if let seen { taken.formUnion(Self.words(seen).subtracting(Self.words(new))) }
            log.append("saved elsewhere, \(step)")
        }
        for step in 0..<70 {
            switch Int.random(in: 0..<20, using: &dice) {
            case 0..<7:
                // A page that lost its vault goes on in Scratch; then it is opened again.
                if model.selection != id { model.selection = id }
                let old = model.text, new = edited(old, "m")
                taken.formUnion(Self.words(old).subtracting(Self.words(new)))
                model.textChanged(new)
                log.append("typed")
            case 7..<9: bench.desk.time.pass(0.6); log.append("pause")
            case 9: model.saveNow(); log.append("save")
            case 10..<15:
                if let old = bench.text(bench.plan) { try save(edited(old, "o"), seen: old) } else { try save("line " + word("o") + "\n", seen: nil) }
            case 15:
                // What is deleted there is gone there, and no loss here.
                if let old = bench.text(bench.plan) {
                    let gone = bench.folder.appendingPathComponent("gone")
                    if rename(bench.plan.path, gone.path) == 0 {
                        taken.formUnion(Self.words(old).union(Self.words(bench.text(gone) ?? "")))
                        try fm.removeItem(at: gone)
                    }
                    log.append("deleted")
                }
            case 16: if rename(bench.plan.path, bench.main.appendingPathComponent("Moved \(step).md").path) == 0 { log.append("renamed") }
            case 17:
                model.selection = bench.own
                log.append("left")
            case 18: bench.notes.checkFiles(); log.append("looked")
            default:
                model.selection = id
                model.saveNow()
                try await bench.until { bench.notes.unsavedLinked.isEmpty || model.status != nil }
                log.append("waited")
            }
            for _ in 0..<Int.random(in: 0..<4, using: &dice) { try? await Task.sleep(for: .milliseconds(1)) }
        }
        await model.settleLinked()
        #expect(bench.notes.unsavedLinked.isEmpty)
        let files = try fm.contentsOfDirectory(atPath: bench.main.path)
        let there = files.compactMap { bench.text(bench.main.appendingPathComponent($0)) } + bench.scratch + [model.text]
        let lost = all.subtracting(taken).subtracting(Self.words(there.joined(separator: "\n")))
        #expect(lost.isEmpty, "seed \(seed): \(lost.sorted()), \(log.suffix(40))")
        #expect(files.allSatisfy { $0 == "Plan.md" || $0.hasPrefix("Moved ") }, "\(files)")
    }
}
