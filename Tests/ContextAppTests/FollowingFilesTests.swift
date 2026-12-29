import AppKit
import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What a file can go through under an open note without a word getting lost
/// or a private note getting public.
@MainActor
@Suite(.serialized) struct FollowingFilesTests {
    /// The note in the pad, a project document, and a file in no pad.
    enum Kind: CaseIterable { case pad, document, file }

    /// A note of each kind, open in the Library.
    func open(_ kind: Kind, _ text: String, in desk: Desk) throws -> (tv: ContextTextView, url: URL) {
        if kind == .pad {
            try desk.saveOutside(text)
            desk.controller.openNotes.checkFiles()
            return (try desk.libraryView(), desk.url)
        }
        try desk.workspace.apply(.createProject(name: "Apollo"))
        let path = kind == .document ? "Projects/Apollo/docs/Guide.md" : "Guides/Guide.md"
        let url = desk.vault.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try desk.saveOutside(text, to: url)
        return (try desk.libraryView(kind == .document
            ? .doc(project: "Apollo", fileName: "Guide.md")
            : .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path))), url)
    }

    func read(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    /// Every note in the vault marked as a conflict.
    func copies(_ desk: Desk) throws -> [URL] {
        let all = FileManager.default.enumerator(at: desk.vault.root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return (all?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent.contains("(conflict)") }
    }

    func caret(_ tv: ContextTextView, after words: String) {
        tv.setSelectedRange(NSRange(location: NSMaxRange((tv.string as NSString).range(of: words)), length: 0))
    }

    // MARK: - 1. Front matter

    @Test(arguments: Kind.allCases) func aHeaderChangedOutsideSurvivesAClashInTheText(kind: Kind) throws {
        for (header, words) in [
            ("---\nodd :  x\nprivate: true\nnew: 1\n---\n", "changed"),
            ("---\nodd :  x\ntags: [private]\n---\n", "changed"),
            ("---\nodd :  x\n---\n", "#private"),
        ] {
            let desk = try Desk("unrelated")
            defer { desk.close() }
            let (tv, url) = try open(kind, "---\nodd :  x\n---\nalpha bravo\n", in: desk)
            caret(tv, after: "bra")
            desk.type("Z", into: tv)
            try desk.saveOutside(header + "alpha \(words)\n", to: url)
            desk.controller.openNotes.save()
            let saved = try read(url)
            #expect(NotePrivacy.isPrivate(text: saved), "\(kind) \(header)")
            #expect(saved.contains("alpha braZvo\n"))
            #expect(saved.contains("odd :  x\n"))
            #expect(!header.contains("new") || saved.contains("new: 1\n"))
            #expect(tv.string == saved)
            #expect(try copies(desk).count == 1)
            for copy in try copies(desk) { #expect(NotePrivacy.isPrivate(contentsOf: copy)) }
        }
    }

    // MARK: - 2. Undo

    @Test func undoInAFieldAndInTheNoteAreApart() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            let window = try #require(tv.window)
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
            window.contentView?.addSubview(field)
            defer { field.removeFromSuperview() }
            desk.type("1", into: tv)
            window.makeFirstResponder(field)
            let typing = try #require(window.fieldEditor(false, for: field) as? NSTextView)
            let was = tv.string
            typing.insertText("query", replacementRange: NSRange(location: 0, length: 0))
            desk.pump(0.01) // AppKit's own undo ends its group with the event
            // ⌘Z goes along the chain from whoever has the keyboard.
            for _ in 0..<3 { typing.tryToPerform(Selector(("undo:")), with: nil) }
            #expect(tv.string == was)
            #expect(typing.string == "")
            typing.insertText("query", replacementRange: NSRange(location: 0, length: 0))
            desk.pump(0.01)
            window.makeFirstResponder(tv)
            tv.tryToPerform(Selector(("undo:")), with: nil)
            #expect(tv.string == String(was.dropLast()))
            #expect(tv.undoManager?.canUndo == false, "the field's typing is not the note's")
            #expect(field.stringValue == "query")
        }
    }

    @Test func eachEditIsItsOwnStepAlsoInOneTurnOfTheRunLoop() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("1", into: tv)
        desk.controller.appendRecognizedText("seen in a picture")
        let turn = try desk.suggest(find: "alpha", replace: "OMEGA")
        desk.controller.openNotes.beforeChange()
        try desk.workspace.apply(.turn(.keep(turn: turn)))
        desk.controller.openNotes.afterChange()
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        desk.type("2", into: tv)
        #expect(tv.string == "OMEGA1\nseen in a picture2")
        tv.undoManager?.undo()
        #expect(tv.string == "OMEGA1\nseen in a picture")
        tv.undoManager?.undo()
        #expect(tv.string == "alpha1\nseen in a picture")
    }

    @Test func theMenuNamesTheStep() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let tv = try desk.libraryView()
        desk.type("1", into: tv)
        #expect(tv.undoManager?.undoMenuItemTitle == "Undo Typing")
        let board = NSPasteboard(name: .init("context-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString(" pasted", forType: .string)
        tv.paste(from: board)
        #expect(tv.undoManager?.undoMenuItemTitle == "Undo Paste")
        tv.undoManager?.undo()
        #expect(tv.undoManager?.undoMenuItemTitle == "Undo Typing")
        #expect(tv.undoManager?.redoMenuItemTitle == "Redo Paste")
        let menu = EditMenu.make()
        let undo = try #require(menu.item(withTitle: "Undo")), redo = try #require(menu.item(withTitle: "Redo"))
        #expect(tv.validateUserInterfaceItem(undo) && tv.validateUserInterfaceItem(redo))
        #expect([undo.title, redo.title] == ["Undo Typing", "Redo Paste"])
        #expect(tv.string == "alpha1")
        try desk.workspace.apply(.createNote(.scratch, text: "other"))
        desk.model.selection = .note(.scratch, try #require(desk.workspace.store(for: .scratch).liveNotes.first { $0.text == "other" }).id)
        #expect(tv.undoManager?.canUndo == false)
        #expect(tv.undoManager?.canRedo == false)
    }

    // MARK: - 3. Renamed and moved

    @Test(arguments: ["Renamed", "SAMPLE"])
    func typingImmediatelyAfterAPeerSaveAndRenameStaysInOneNote(name: String) throws {
        let desk = try Desk("First")
        defer { desk.close() }
        let view = try desk.overlayView()
        let other = Workspace(vault: desk.vault)
        try other.apply(.setText(.scratch, id: desk.note, text: "Second"))
        // Two moves also work on volumes that refuse a change of case alone.
        try other.apply(.renameNote(.scratch, id: desk.note, name: "Intermediate"))
        try other.apply(.renameNote(.scratch, id: desk.note, name: name))
        let file = try #require(other.store(for: .scratch).fileURL(id: desk.note))
        desk.controller.openNotes.noteFilesChanged(paths: [file.path])
        #expect(view.string == "Second")
        #expect(desk.controller.store.fileURL(id: desk.note)?.path == file.path)
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        desk.type(" edit", into: view)
        desk.controller.flushNow()
        #expect(desk.controller.noteID == desk.note)
        #expect(try read(file) == "Second edit")
        let reopened = Workspace(vault: desk.vault).store(for: .scratch)
        #expect(reopened.liveNotes.map(\.id) == [desk.note])
        #expect(reopened.fileURL(id: desk.note)?.path == file.path)
    }

    @Test(arguments: Kind.allCases) func unsavedTypingGoesWithARenamedFile(kind: Kind) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(kind, "alpha bravo\n\ncharlie\n", in: desk)
        // Two of the same, so that no look at the text can tell which it is.
        try desk.saveOutside("alpha bravo\n\ncharlie\n", to: url.deletingLastPathComponent().appendingPathComponent("Twin.md"))
        caret(tv, after: "charlie")
        desk.type("1", into: tv)
        let renamed = url.deletingLastPathComponent().appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: url, to: renamed)
        // Changed after the rename as well.
        try Data("ALPHA bravo\n\ncharlie\n".utf8).write(to: renamed)
        desk.controller.openNotes.save()
        desk.type("2", into: tv)
        desk.controller.openNotes.checkFiles()
        desk.controller.openNotes.save()
        #expect(tv.string == "ALPHA bravo\n\ncharlie12\n")
        #expect(try read(renamed) == tv.string)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test(arguments: Kind.allCases) func typingGoesWithAFileMovedInTheVault(kind: Kind) throws {
        for folder in ["Elsewhere", "Projects/Apollo/docs/", "Scratch"] {
            let desk = try Desk("unrelated")
            defer { desk.close() }
            let (tv, url) = try open(kind, "alpha", in: desk)
            try? desk.workspace.apply(.createProject(name: "Apollo"))
            let moved = desk.vault.root.appendingPathComponent(folder).appendingPathComponent("Moved.md")
            try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
            desk.type("1", into: tv)
            try FileManager.default.moveItem(at: url, to: moved)
            desk.controller.openNotes.checkFiles()
            desk.type("2", into: tv)
            desk.controller.openNotes.save()
            #expect(tv.string == "alpha12")
            #expect(try read(moved) == "alpha12", "\(kind) \(folder)")
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    // MARK: - 4. Read-only

    @Test(arguments: Kind.allCases) func aLockedFileIsLeftAloneUntilItIsUnlocked(kind: Kind) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(kind, "alpha", in: desk)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        desk.type("1", into: tv)
        desk.controller.openNotes.save()
        #expect(try read(url) == "alpha")
        #expect(tv.string == "alpha1")
        #expect(desk.model.status?.contains("locked") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        desk.controller.openNotes.checkFiles()
        #expect(try read(url) == "alpha1")
        #expect(desk.model.status == nil)
        #expect(try copies(desk).isEmpty)
    }

    @Test func theOverlaySaysThatAFileIsLocked() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let tv = try desk.overlayView()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url.path)
        desk.type("1", into: tv)
        desk.time.pass(0.6)
        #expect(desk.controller.aiState == .failed(OpenNotes.lockedMessage))
        desk.controller.cancelAI() // OK
        desk.type("2", into: tv)
        desk.time.pass(0.6)
        #expect(desk.controller.aiState == .idle, "said once")
        #expect(tv.string == "alpha12")
        // Quitting would take the typing with it.
        desk.controller.openNotes.quitting(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
        #expect(try desk.file() == "alpha")
        #expect(try copies(desk).map(read) == ["alpha12"])
    }

    // MARK: - 5. Files being written

    @Test(arguments: Kind.allCases) func anEmptyOrHalfWrittenFileIsNoChangeYet(kind: Kind) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(kind, "alpha\n\nbravo\n", in: desk)
        let notes = desk.controller.openNotes
        caret(tv, after: "bravo")
        desk.type("1", into: tv)
        notes.save()
        // Empty; half a letter, which is no text; then all of it.
        for half in [Data(), Data([0x61, 0xE2, 0x82])] {
            try half.write(to: url)
            notes.checkFiles()
            #expect(tv.string == "alpha\n\nbravo1\n")
            desk.time.pass(0.4)
            notes.checkFiles()
            #expect(tv.string == "alpha\n\nbravo1\n")
        }
        desk.type("2", into: tv)
        desk.time.pass(0.1)
        notes.save()
        #expect(try Data(contentsOf: url) == Data([0x61, 0xE2, 0x82]), "nothing is saved over it either")
        try Data("ALPHA\n\nbravo1\n".utf8).write(to: url)
        desk.time.pass(1)
        #expect(tv.string == "ALPHA\n\nbravo12\n", "by itself, with nobody asking for another look")
        #expect(try read(url) == tv.string)
        #expect(try copies(desk).isEmpty)
        while tv.undoManager?.canUndo == true { tv.undoManager?.undo() }
        #expect(tv.string == "ALPHA\n\nbravo\n", "every step is still there")
        notes.save()
        // And one that really is empty.
        try Data().write(to: url)
        notes.checkFiles()
        #expect(tv.string == "ALPHA\n\nbravo\n")
        desk.time.pass(1)
        #expect(tv.string == "")
        #expect(try read(url) == "")
    }

    /// Saved as a new file and renamed between two looks: there is nothing
    /// left to know it by. It counts as deleted, and nothing gets lost.
    @Test(arguments: Kind.allCases) func aFileReplacedAndRenamedUnseen(kind: Kind) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(kind, "alpha", in: desk)
        desk.type("1", into: tv)
        try desk.saveOutside("alpha outside", to: url)
        let renamed = url.deletingLastPathComponent().appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: url, to: renamed)
        desk.controller.openNotes.checkFiles()
        desk.controller.openNotes.save()
        #expect(tv.string.hasSuffix("alpha1"))
        #expect(try read(renamed) == "alpha outside")
        let folder = kind == .file ? desk.vault.scratch : url.deletingLastPathComponent()
        #expect(try read(folder.appendingPathComponent(url.lastPathComponent)).hasSuffix("alpha1"))
    }

    @Test func theOverlayStaysWithANoteMovedOutOfThePads() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let moved = desk.vault.root.appendingPathComponent("Moved.md")
        try FileManager.default.moveItem(at: desk.url, to: moved)
        desk.controller.openNotes.checkFiles()
        desk.controller.render()
        desk.type("1", into: tv)
        desk.controller.flushNow()
        #expect(tv.string == "alpha1")
        #expect(try read(moved) == "alpha1")
        desk.controller.newNote()
        #expect(tv.string == "")
    }

    // MARK: - 6. Line endings

    @Test(arguments: Kind.allCases) func onlyTheLineEndingsChangedOutside(kind: Kind) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(kind, "---\nkey: 1\n---\nalpha\nbravo\ncharlie\n", in: desk)
        caret(tv, after: "bravo")
        desk.type("1", into: tv)
        try desk.saveOutside("---\r\nkey: 1\r\n---\r\nalpha\r\nbravo\r\ncharlie\r\n", to: url)
        desk.controller.openNotes.save()
        #expect(try read(url) == "---\r\nkey: 1\r\n---\r\nalpha\r\nbravo1\r\ncharlie\r\n")
        desk.type("\r2", into: tv)
        desk.controller.openNotes.save()
        #expect(try read(url) == "---\r\nkey: 1\r\n---\r\nalpha\r\nbravo1\r\n2\r\ncharlie\r\n")
        #expect(tv.string == "---\nkey: 1\n---\nalpha\nbravo1\n2\ncharlie\n")
        #expect(try copies(desk).isEmpty)
        try desk.saveOutside("---\nkey: 1\n---\nalpha\nbravo1\n2\ncharlie\n", to: url)
        desk.type("3", into: tv)
        desk.controller.openNotes.save()
        #expect(try read(url) == "---\nkey: 1\n---\nalpha\nbravo1\n23\ncharlie\n")
        #expect(try copies(desk).isEmpty)
        for _ in 0..<9 where tv.undoManager?.canUndo == true { tv.undoManager?.undo() }
        #expect(tv.string == "---\nkey: 1\n---\nalpha\nbravo\ncharlie\n", "every step is still there")
    }

    // MARK: - 7. Conflict copies

    @Test(arguments: Kind.allCases) func theSameClashThreeTimesGivesOneCopy(kind: Kind) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(kind, "alpha bravo\n\nlast\n", in: desk)
        for round in 1...3 {
            caret(tv, after: "bra")
            desk.type("Z", into: tv)
            // The other Mac still has its own version, and types on elsewhere.
            try desk.saveOutside("alpha changed\n\nlast\n" + (1...round).map { "far \($0)\n" }.joined(), to: url)
            desk.controller.openNotes.save()
        }
        #expect(tv.string.hasPrefix("alpha braZZZvo\n"))
        #expect(try copies(desk).count == 1, "\(kind)")
        for copy in try copies(desk) { #expect(try read(copy).contains("alpha changed")) }
    }

    @Test(arguments: Kind.allCases) func wordsOnlyTakenOutLeaveNoCopy(kind: Kind) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(kind, "alpha bravo charlie\n", in: desk)
        caret(tv, after: "bra")
        desk.type("Z", into: tv)
        try desk.saveOutside("alpha charlie\n", to: url)
        desk.controller.openNotes.save()
        #expect(tv.string == "alpha braZvo charlie\n")
        #expect(try read(url) == tv.string)
        #expect(try copies(desk).isEmpty)
    }

    // MARK: - 8. Leaving

    @Test func leavingANoteWritesItAtOnce() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        desk.controller.window.orderFront(nil)
        desk.type("1", into: overlay)
        #expect(try desk.file() == "alpha")
        desk.controller.toggle()
        #expect(!desk.controller.window.isVisible)
        #expect(try desk.file() == "alpha1", "hidden")
        library.setSelectedRange(NSRange(location: 6, length: 0))
        desk.type("2", into: library)
        library.window?.close()
        #expect(try desk.file() == "alpha12", "closed")
        desk.type("3", into: library)
        desk.controller.openNotes.left(Notification(name: NSApplication.didHideNotification, object: NSApp))
        #expect(try desk.file() == "alpha123", "the app hidden")
        desk.type("4", into: library)
        desk.model.editor.show(nil)
        #expect(try desk.file() == "alpha1234", "another note")
        desk.type("5", into: overlay)
        desk.controller.openNotes.left(Notification(name: NSApplication.didResignActiveNotification, object: NSApp))
        #expect(try desk.file().contains("5"), "another app")
    }

    // MARK: - 9. Taking back an AI's change to another note

    @Test func undoOfAnAIsChangeElsewhereTakesBackOnlyThat() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.workspace.apply(.createProject(name: "Apollo"))
        let store = desk.workspace.store(for: .project("Apollo"))
        let id = try #require(store.liveNotes.first).id
        func accept(_ proposed: String) throws {
            let original = try #require(store.note(id: id)).text
            desk.controller.aiState = .ready(
                Proposal(action: .tidy, original: original, proposed: proposed),
                AITarget(pad: .project("Apollo"), noteID: id, label: "Apollo's context")
            )
            desk.controller.acceptProposal()
            #expect(store.note(id: id)?.text == proposed)
        }
        try accept("# Apollo\n\nfrom the AI\n")
        try desk.workspace.apply(.setText(.project("Apollo"), id: id, text: "# Apollo\n\nfrom the AI\n\nby hand\n"))
        tv.undoManager?.undo()
        #expect(store.note(id: id)?.text == "# Apollo\n\n\nby hand\n")
        #expect(desk.controller.aiState == .idle)

        try accept("# Apollo\n\nagain by the AI\n\nby hand\n")
        let mixed = "# Apollo\n\nagain by the person\n\nby hand\n"
        try desk.workspace.apply(.setText(.project("Apollo"), id: id, text: mixed))
        tv.undoManager?.undo()
        #expect(store.note(id: id)?.text == mixed, "not at the cost of anyone's words")
        guard case .failed = desk.controller.aiState else { Issue.record("Expected a message"); return }
    }

    // MARK: - 10. The other editor

    @Test func theOtherEditorFollowsOnceTypingPauses() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        for key in "bravo".map(String.init) {
            desk.type(key, into: overlay)
            desk.time.pass(0.05)
            #expect(library.string == "alpha")
        }
        desk.time.pass(0.06)
        #expect(library.string == "alphabravo")
        // Not even that long for one the person turns to.
        desk.type("1", into: overlay)
        desk.type("2", into: library)
        #expect(library.string.contains("1") && library.string.contains("2"))
    }

    // MARK: - 11. A disk that hangs

    @Test func aWriteThatHangsHoldsNobodyUpForLong() async throws {
        final class Gate: @unchecked Sendable {
            let lock = NSLock()
            var isOpen = false, calls = 0
            func call() { lock.withLock { calls += 1 } }
            func open() { lock.withLock { isOpen = true } }
            var state: (isOpen: Bool, calls: Int) { lock.withLock { (isOpen, calls) } }
        }
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let (tv, url) = try open(.file, "alpha", in: desk)
        let notes = desk.controller.openNotes, gate = Gate(), write = notes.write
        notes.patience = 0.05
        notes.write = { workspace, note, base in
            gate.call()
            while !gate.state.isOpen { try? await Task.sleep(for: .milliseconds(5)) }
            return await write(workspace, note, base)
        }
        desk.type("1", into: tv)
        notes.beforeChange() // Returns, or this test never ends.
        desk.type("2", into: tv)
        notes.beforeChange()
        #expect(gate.state.calls == 1, "nobody waits for a second one")
        #expect(try read(url) == "alpha")
        #expect(tv.string == "alpha12")
        gate.open()
        let end = ContinuousClock.now + .seconds(600)
        while try read(url) != "alpha12", ContinuousClock.now < end {
            desk.time.pass(0.6)
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try read(url) == "alpha12")
        #expect(try copies(desk).isEmpty, "its own text is not another version")
    }

    // MARK: - 12. Linked vaults

    @Test func aCopyFromALinkedNoteSaysWhereItIsFrom() throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let registry = try #require(desk.controller.libraryRegistry)
        let folder = desk.vault.root.appendingPathComponent(".far", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try registry.linkObsidian(folder: folder)
        let vault = try #require(registry.load().first)
        let id = LibraryItemID.linked(VaultNoteRef(vaultID: vault.id, noteID: "Trips/Lisbon.md"))
        let tv = try desk.libraryView(id)
        let notes = desk.controller.openNotes
        notes.linkedRead("alpha bravo\n", for: id)
        caret(tv, after: "bra")
        desk.type("Z", into: tv)
        notes.linkedRead("---\nprivate: true\n---\nalpha changed\n", for: id)
        let copy = try read(try #require(try copies(desk).first))
        #expect(MarkdownDocument(parsing: copy).header == "---\nprivate: true\n---\n")
        let first = try #require(MarkdownDocument(parsing: copy).body.components(separatedBy: "\n").first)
        #expect(first.contains("Lisbon") && first.contains(vault.name), "\(first)")
        #expect(copy.hasSuffix("alpha changed\n"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
