import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// The open text follows the note's file: hosted in the real overlay and the
/// real Library, on temp vaults.
@MainActor
@Suite(.serialized) struct OpenNotesTests {
    static let paragraphs = "Sample title\n\nalpha bravo charlie\n\ndelta echo foxtrot\n"

    func caret(_ tv: ContextTextView, after words: String) {
        tv.setSelectedRange(NSRange(location: NSMaxRange((tv.string as NSString).range(of: words)), length: 0))
    }

    /// What is written just before the caret.
    func before(_ tv: ContextTextView, _ count: Int) -> String {
        let caret = tv.selectedRange().location
        return (tv.string as NSString).substring(with: NSRange(location: max(0, caret - count), length: min(count, caret)))
    }

    func undo(_ desk: Desk, _ tv: ContextTextView) throws {
        try #require(tv.undoManager).undo()
        desk.time.pass(0.1) // and the other editor follows
    }

    func redo(_ desk: Desk, _ tv: ContextTextView) throws {
        try #require(tv.undoManager).redo()
        desk.time.pass(0.1) // and the other editor follows
    }

    /// Keeps an AI's edit the way the "What the AIs changed" window does.
    @discardableResult
    func keep(_ desk: Desk, _ turn: String) throws -> TurnReport? {
        desk.controller.openNotes.beforeChange()
        defer { desk.controller.openNotes.afterChange() }
        guard case .turn(let report) = try desk.workspace.apply(.turn(.keep(turn: turn))) else { return nil }
        return report
    }

    // MARK: - Two editors

    @Test func bothEditorsOnOneNoteStayTheSame() throws {
        let desk = try Desk(Self.paragraphs)
        defer { desk.close() }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        caret(overlay, after: "bravo")
        caret(library, after: "echo")
        desk.type("1", into: overlay)
        desk.type("2", into: library)
        try desk.keepAIEdit(find: "Sample", replace: "Better")
        desk.type("3", into: overlay)
        desk.type("4", into: library)
        desk.time.pass(0.1)
        let expected = "Better title\n\nalpha bravo13 charlie\n\ndelta echo24 foxtrot\n"
        #expect(overlay.string == expected)
        #expect(library.string == expected)
        #expect(desk.model.text == expected)
        desk.controller.openNotes.save()
        #expect(try desk.file() == expected)
    }

    // MARK: - Showing a note

    /// Another program changed it since its pad was looked through.
    @Test func aNoteThatIsShownIsReadAgain() throws {
        let desk = try Desk("first\n")
        defer { desk.close() }
        guard case .note(let other) = try desk.workspace.apply(.createNote(.scratch, text: "old\n")) else { return }
        let url = try #require(desk.workspace.store(for: .scratch).fileURL(id: other))
        let tv = try desk.libraryView()
        try desk.saveOutside("new\n", to: url)
        desk.model.selection = .note(.scratch, other)
        #expect(tv.string == "new\n")
        desk.type("1", into: tv)
        desk.controller.openNotes.save()
        #expect(try String(contentsOf: url, encoding: .utf8) == "new\n1")
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.vault.scratch.path).filter { $0.hasSuffix(".md") }.count == 2, "no conflict copy")
        // One that is gone still shows what it last said, and typing brings it back.
        desk.model.selection = .note(.scratch, desk.note)
        try FileManager.default.removeItem(at: url)
        desk.model.selection = .note(.scratch, other)
        #expect(tv.string == "new\n1")
    }

    // MARK: - An AI's change

    @Test func typingInOneParagraphWhileAnotherIsKept() throws {
        let desk = try Desk(Self.paragraphs)
        defer { desk.close() }
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            let turn = try desk.suggest(find: "alpha", replace: "a much longer beginning than alpha")
            caret(tv, after: "echo")
            desk.type(" gol", into: tv)
            try keep(desk, turn)
            #expect(before(tv, 8) == "echo gol")
            desk.type("f", into: tv)
            #expect(tv.string.contains("a much longer beginning than alpha bravo"))
            #expect(tv.string.contains("delta echo golf"))
            desk.controller.openNotes.save()
            #expect(try desk.file() == tv.string)
            // The next round starts from the same text.
            desk.controller.onTextChange(Self.paragraphs)
            desk.controller.flushNow()
        }
    }

    @Test func onTheSameWordsThePersonsStay() throws {
        let desk = try Desk(Self.paragraphs)
        defer { desk.close() }
        let tv = try desk.overlayView()
        let turn = try desk.suggest(find: "bravo", replace: "BRAVO")
        caret(tv, after: "bra")
        desk.type("xx", into: tv)
        let report = try #require(try keep(desk, turn))
        #expect(report.conflicts.count == 1)
        #expect(tv.string.contains("alpha braxxvo charlie"))
        #expect(try desk.file() == tv.string)
        #expect(before(tv, 5) == "braxx")
    }

    @Test func keptThenUndoThenRedo() throws {
        let desk = try Desk(Self.paragraphs)
        defer { desk.close() }
        let tv = try desk.overlayView(), library = try desk.libraryView()
        caret(tv, after: "echo")
        desk.type(" golf", into: tv)
        desk.controller.openNotes.save()
        let typed = tv.string
        let turn = try desk.suggest(find: "alpha", replace: "OMEGA")
        try keep(desk, turn)
        let kept = typed.replacingOccurrences(of: "alpha", with: "OMEGA")
        #expect(tv.string == kept)

        try undo(desk, tv)
        #expect(tv.string == typed, "just the AI's change is taken back")
        #expect(library.string == typed)
        desk.controller.openNotes.save()
        #expect(try desk.file() == typed)
        #expect(try desk.workspace.agentTurn(turn)?.waiting.count == 1, "the engine sees that it waits again")

        try redo(desk, tv)
        #expect(tv.string == kept)
        #expect(library.string == kept)
        desk.controller.openNotes.save()
        #expect(try desk.file() == kept)
        #expect(try desk.workspace.agentTurn(turn)?.canUndo == true)

        try undo(desk, tv)
        try undo(desk, tv)
        #expect(tv.string == Self.paragraphs, "and then the typing")
        #expect(library.string == Self.paragraphs)
    }

    // MARK: - Outside changes

    @Test func undoAfterAnOutsideChangeKeepsTheOutsideChange() throws {
        let desk = try Desk(Self.paragraphs)
        defer { desk.close() }
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            caret(tv, after: "echo")
            desk.type(" golf", into: tv)
            desk.controller.openNotes.save()
            let outside = "New first line\n" + tv.string.replacingOccurrences(of: "bravo", with: "BRAVO")
            try desk.saveOutside(outside)
            desk.controller.openNotes.checkFiles()
            #expect(tv.string == outside)
            #expect(before(tv, 9) == "echo golf")
            try undo(desk, tv)
            #expect(tv.string == outside.replacingOccurrences(of: " golf", with: ""))
            for _ in 0..<5 where tv.undoManager?.canUndo == true { try undo(desk, tv) }
            #expect(tv.string.hasPrefix("New first line\n"))
            #expect(tv.string.contains("BRAVO"))
            for _ in 0..<5 where tv.undoManager?.canRedo == true { try redo(desk, tv) }
            #expect(tv.string == outside)
            desk.controller.onTextChange(Self.paragraphs)
            desk.controller.flushNow()
        }
    }

    @Test func undoGivesWayWhereTheOutsideChangedTheTypedWords() throws {
        let desk = try Desk("alpha ")
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("bravo", into: tv)
        desk.controller.openNotes.save()
        try desk.saveOutside("alpha BRAVO")
        desk.controller.openNotes.checkFiles()
        while tv.undoManager?.canUndo == true { try undo(desk, tv) }
        #expect(tv.string == "alpha BRAVO")
    }

    @Test func aSaveTakesInWhatAnotherAppWroteMeanwhile() throws {
        let desk = try Desk(Self.paragraphs)
        defer { desk.close() }
        let tv = try desk.libraryView()
        caret(tv, after: "echo")
        desk.type("1", into: tv)
        try desk.saveOutside(Self.paragraphs.replacingOccurrences(of: "alpha", with: "ALPHA"))
        desk.model.saveNow()
        #expect(tv.string == "Sample title\n\nALPHA bravo charlie\n\ndelta echo1 foxtrot\n")
        #expect(try desk.file() == tv.string)
        #expect(before(tv, 5) == "echo1")
    }

    @Test func theSameLineChangedOutsideKeepsBoth() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("1", into: tv)
        try desk.saveOutside("alpha outside")
        desk.controller.openNotes.save()
        #expect(tv.string == "alpha bravo1")
        #expect(try desk.file() == "alpha bravo1")
        #expect(try String(contentsOf: desk.vault.scratch.appendingPathComponent("Sample (conflict).md"), encoding: .utf8) == "alpha outside")
    }

    @Test func aWindowComingForwardLooksAtTheFile() throws {
        let desk = try Desk("alpha")
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.saveOutside("alpha outside")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: desk.controller.window)
        #expect(tv.string == "alpha outside")
        try desk.saveOutside("alpha again")
        // Only this desk hears it: posted to the process, every open note of every test would look again.
        desk.controller.openNotes.cameForward(Notification(name: NSApplication.didBecomeActiveNotification, object: NSApp))
        #expect(tv.string == "alpha again")
        try desk.saveOutside("alpha third")
        desk.controller.openNotes.noteFilesChanged(paths: ["Elsewhere/Other.md"])
        #expect(tv.string == "alpha again")
        desk.controller.openNotes.noteFilesChanged(paths: ["Scratch/Sample.md"])
        #expect(tv.string == "alpha third")
        try desk.saveOutside("alpha fourth")
        desk.controller.openNotes.noteFilesChanged(paths: [desk.url.path])
        #expect(tv.string == "alpha fourth")
    }

    @Test func thePageStandsStillWhenLinesArriveAbove() throws {
        let desk = try Desk((1...200).map { "line number \($0)" }.joined(separator: "\n"))
        defer { desk.close() }
        let tv = try desk.overlayView()
        let clip = try #require(tv.enclosingScrollView?.contentView)
        func height(of words: String) -> CGFloat {
            let rect = tv.firstRect(forCharacterRange: (tv.string as NSString).range(of: words), actualRange: nil)
            return rect.minY
        }
        for selected in ["line number 120", "line number 3"] {
            tv.setSelectedRange((tv.string as NSString).range(of: selected))
            tv.scrollRangeToVisible((tv.string as NSString).range(of: "line number 120"))
            tv.window?.displayIfNeeded()
            let was = height(of: "line number 120")
            #expect(clip.bounds.minY > 500)
            try desk.saveOutside((1...30).map { "above \($0)\n" }.joined() + tv.string)
            desk.controller.openNotes.checkFiles()
            tv.window?.displayIfNeeded()
            #expect(abs(height(of: "line number 120") - was) < 2)
            #expect((tv.string as NSString).substring(with: tv.selectedRange()) == selected)
        }
    }

    // MARK: - The mouse

    @Test(arguments: [false, true]) func anOutsideChangeWaitsForTheMouse(isDrag: Bool) throws {
        let desk = try Desk("one\ntwo\nthree\n")
        defer { desk.close() }
        let tv = try desk.overlayView(), notes = desk.controller.openNotes
        func hold(_ on: Bool) { if isDrag { tv.isMouseDragging = on } else { tv.isMouseSelecting = on } }
        hold(true)
        tv.setSelectedRange(NSRange(location: 4, length: 3))
        try desk.saveOutside("zero\none\ntwo\nthree\n")
        notes.checkFiles()
        #expect(tv.string == "one\ntwo\nthree\n")
        #expect(tv.selectedRange() == NSRange(location: 4, length: 3))
        if isDrag {
            // A drop is two edits; nothing may come between them.
            for (range, text) in [(NSRange(location: 4, length: 4), ""), (NSRange(location: 0, length: 0), "two\n")] {
                #expect(tv.shouldChangeText(in: range, replacementString: text))
                tv.textStorage?.replaceCharacters(in: range, with: text)
                tv.didChangeText()
            }
            #expect(tv.string == "two\none\nthree\n")
        }
        hold(false)
        let expected = isDrag ? "zero\ntwo\none\nthree\n" : "zero\none\ntwo\nthree\n"
        #expect(tv.string.split(separator: "\n").sorted() == expected.split(separator: "\n").sorted())
        #expect(tv.string.hasSuffix("one\nthree\n") || !isDrag)
        if !isDrag { #expect(tv.selectedRange() == NSRange(location: 9, length: 3)) }
        notes.save()
        #expect(try desk.file() == tv.string)
        tv.undoManager?.undo()
        #expect(tv.string.contains("zero\n"))
    }

    @Test func aViewThatGoesWithTheMouseDownLosesNothing() throws {
        let desk = try Desk("one\ntwo\n")
        defer { desk.close() }
        let tv = try desk.libraryView(), notes = desk.controller.openNotes
        tv.isMouseDragging = true
        try desk.saveOutside("zero\none\ntwo\n")
        notes.checkFiles()
        #expect(tv.shouldChangeText(in: NSRange(location: 7, length: 0), replacementString: " dropped"))
        tv.textStorage?.replaceCharacters(in: NSRange(location: 7, length: 0), with: " dropped")
        tv.didChangeText()
        desk.model.editor.detach(tv)
        tv.isMouseDragging = false
        notes.save()
        #expect(try desk.file() == "zero\none\ntwo dropped\n")
        #expect(desk.workspace.store(for: .scratch).liveNotes.count == 1)
    }

    // MARK: - Input methods

    @Test func composingIsNotInterrupted() throws {
        let desk = try Desk(Self.paragraphs)
        defer { desk.close() }
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            let turn = try desk.suggest(find: "alpha", replace: "OMEGA")
            caret(tv, after: "echo")
            tv.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
            let provisional = tv.string, marked = tv.markedRange()
            try keep(desk, turn)
            try desk.saveOutside(try desk.file().replacingOccurrences(of: "charlie", with: "CHARLIE"))
            desk.controller.openNotes.checkFiles()
            #expect(tv.string == provisional)
            #expect(tv.markedRange() == marked)
            #expect(!(try desk.file()).contains("にほ"))
            tv.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(tv.hasMarkedText())
            tv.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(tv.string == "Sample title\n\nOMEGA bravo CHARLIE\n\ndelta echo日本 foxtrot\n")
            #expect(before(tv, 6) == "echo日本")
            desk.controller.openNotes.save()
            #expect(try desk.file() == tv.string)
            desk.controller.onTextChange(Self.paragraphs)
            desk.controller.flushNow()
        }
    }

    @Test func composedOverAChangedWordKeepsBoth() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        let tv = try desk.overlayView()
        caret(tv, after: "bra")
        tv.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: tv.selectedRange())
        try desk.saveOutside("alpha changed")
        desk.controller.openNotes.checkFiles()
        tv.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(tv.string == "alpha bra日vo")
        desk.controller.openNotes.save()
        #expect(try desk.file() == "alpha bra日vo")
        #expect(try String(contentsOf: desk.vault.scratch.appendingPathComponent("Sample (conflict).md"), encoding: .utf8) == "alpha changed")
    }

    @Test func aCancelledCompositionLetsTheChangeIn() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: tv.selectedRange())
        try desk.saveOutside("OMEGA bravo")
        desk.controller.openNotes.checkFiles()
        #expect(tv.string == "alpha bravoに")
        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(tv.string == "OMEGA bravo")
    }

    // MARK: - Gone, renamed, moved

    @Test func deletedOutsideStaysOnThePageAndTypingBringsItBack() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        let tv = try desk.overlayView()
        try FileManager.default.removeItem(at: desk.url)
        desk.controller.openNotes.checkFiles()
        #expect(tv.string == "alpha bravo")
        #expect(desk.controller.note.text == "alpha bravo")
        desk.type("1", into: tv)
        desk.type("2", into: tv)
        desk.controller.openNotes.save()
        #expect(tv.string == "alpha bravo12")
        #expect(try desk.file() == "alpha bravo12", "under its own name")
        #expect(desk.controller.noteID != desk.note)
        #expect(desk.controller.store.note(id: desk.controller.noteID)?.text == "alpha bravo12")
    }

    @Test func deletedOutsideAndLeftAloneStaysDeleted() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        _ = try desk.overlayView()
        try FileManager.default.removeItem(at: desk.url)
        desk.controller.openNotes.checkFiles()
        desk.controller.newNote()
        #expect(!FileManager.default.fileExists(atPath: desk.url.path))
    }

    @Test func deletedOutsideWithUnsavedTypingGoesBack() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("1", into: tv)
        try FileManager.default.removeItem(at: desk.url)
        desk.controller.openNotes.checkFiles()
        #expect(tv.string == "alpha bravo1")
        #expect(try desk.file() == "alpha bravo1")
    }

    @Test func renamedOutsideIsFollowed() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        let renamed = desk.vault.scratch.appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: desk.url, to: renamed)
        desk.controller.openNotes.checkFiles()
        desk.type("1", into: overlay)
        desk.type("2", into: library)
        desk.controller.openNotes.save()
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "alpha bravo12")
        #expect(!FileManager.default.fileExists(atPath: desk.url.path))
        #expect(desk.model.selection == .note(.scratch, desk.controller.noteID))
    }

    @Test func trashedInTheLibraryComesBackWhenTypedInto() throws {
        let desk = try Desk("alpha bravo")
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.workspace.apply(.trash(.scratch, id: desk.note))
        desk.type("1", into: tv)
        desk.controller.openNotes.save()
        #expect(desk.workspace.store(for: .scratch).note(id: desk.note)?.isTrashed == false)
        #expect(try desk.file() == "alpha bravo1")
    }

    // MARK: - The Library's other notes

    /// `docs/` files and other base-vault files are in no pad.
    @Test(arguments: [true, false]) func filesOutsideThePadsFollowToo(isDocument: Bool) throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        try desk.workspace.apply(.createProject(name: "Apollo"))
        let path = isDocument ? "Projects/Apollo/docs/Guide.md" : "Guides/Guide.md"
        let url = desk.vault.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try desk.saveOutside(Self.paragraphs, to: url)
        func file() throws -> String { try String(contentsOf: url, encoding: .utf8) }
        let tv = try desk.libraryView(isDocument
            ? .doc(project: "Apollo", fileName: "Guide.md")
            : .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path)))
        #expect(tv.string == Self.paragraphs)
        let turn = try desk.suggest(find: "alpha", replace: "OMEGA", in: path)
        caret(tv, after: "echo")
        desk.type("1", into: tv)
        desk.controller.openNotes.beforeChange()
        #expect(try file() == tv.string, "on disk when it returns")
        try desk.workspace.apply(.turn(.keep(turn: turn)))
        desk.controller.openNotes.afterChange()
        desk.type("2", into: tv)
        let expected = "Sample title\n\nOMEGA bravo charlie\n\ndelta echo12 foxtrot\n"
        #expect(tv.string == expected)
        // Another app, on the same words.
        try desk.saveOutside(try file().replacingOccurrences(of: "echo1", with: "changed"), to: url)
        desk.model.saveNow()
        #expect(tv.string == expected)
        #expect(try file() == expected)
        let copy = isDocument ? url.deletingLastPathComponent() : desk.vault.scratch
        #expect(try String(contentsOf: copy.appendingPathComponent("Guide (conflict).md"), encoding: .utf8).contains("changed"))
        // Deleted, then typed on.
        try FileManager.default.removeItem(at: url)
        desk.controller.openNotes.checkFiles()
        desk.type("3", into: tv)
        desk.model.saveNow()
        let back = isDocument ? url : desk.vault.scratch.appendingPathComponent("Guide.md")
        #expect(try String(contentsOf: back, encoding: .utf8).contains("echo123"))
        #expect(tv.string.contains("echo123"))
    }

    @Test func aLinkedNoteJoinsAnotherAppsChange() async throws {
        let desk = try Desk("unrelated")
        defer { desk.close() }
        let folder = desk.vault.root.appendingPathComponent(".linked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Far.md")
        try desk.saveOutside(Self.paragraphs, to: url)
        let registry = try #require(desk.controller.libraryRegistry)
        try registry.linkObsidian(folder: folder)
        let vault = try #require(registry.load().first)
        let tv = try desk.libraryView(.linked(VaultNoteRef(vaultID: vault.id, noteID: "Far.md")))
        // Slept through, not pumped: the connector answers on the main actor.
        func wait(_ done: () -> Bool) async throws { 
            let end = ContinuousClock.now + .seconds(600)
            while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await wait { tv.string == Self.paragraphs }
        caret(tv, after: "echo")
        desk.type("1", into: tv)
        // Later than what was read, for a file system that counts in seconds.
        try desk.saveOutside(Self.paragraphs.replacingOccurrences(of: "alpha", with: "ALPHA"), to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        desk.model.saveNow()
        let expected = "Sample title\n\nALPHA bravo charlie\n\ndelta echo1 foxtrot\n"
        try await wait { (try? String(contentsOf: url, encoding: .utf8)) == expected }
        #expect(try String(contentsOf: url, encoding: .utf8) == expected)
        #expect(tv.string == expected)
        // Offline: what is typed stays, and gets through later.
        let away = desk.vault.root.appendingPathComponent(".away", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: away)
        desk.type("2", into: tv)
        desk.model.saveNow()
        try await wait { desk.model.status != nil }
        #expect(tv.string.contains("echo12"))
        try FileManager.default.moveItem(at: away, to: folder)
        desk.model.saveNow()
        try await wait { (try? String(contentsOf: url, encoding: .utf8))?.contains("echo12") == true }
        #expect(try String(contentsOf: url, encoding: .utf8) == tv.string)
    }

    // MARK: - Cost of a key

    @MainActor final class Counter: NSObject, NSTextStorageDelegate {
        var longest = 0, edits = 0
        nonisolated func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                edits += 1
                longest = max(longest, range.length)
            }
        }
    }

    @Test func aKeyReadsNoDiskAndReplacesNoText() throws {
        let desk = try Desk((1...300).map { "word \($0) alpha\n" }.joined())
        defer { desk.close() }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        let here = Counter(), there = Counter()
        overlay.textStorage?.delegate = here
        library.textStorage?.delegate = there
        caret(overlay, after: "word 150")
        // Any look at the disk would find this, and show it.
        let outside = "OUTSIDE\n" + overlay.string
        try desk.saveOutside(outside)
        let keys = " typed in one go"
        desk.type(keys, into: overlay)
        #expect(!overlay.string.contains("OUTSIDE"))
        #expect(try desk.file() == outside, "and none wrote it")
        #expect(here.edits == keys.count)
        #expect(here.longest <= 8, "the letter, and what AppKit restyles beside it")
        #expect(there.edits == 0, "the other editor waits for a pause")
        desk.time.pass(0.1)
        #expect(there.edits == 1)
        #expect(there.longest <= keys.count + 8, "and gets only the new words")
        #expect(library.string == overlay.string)
        desk.controller.openNotes.save()
        #expect(overlay.string.contains("OUTSIDE"))
        #expect(overlay.string.contains("word 150 typed in one go"))
    }
}
