import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

@Suite struct WorkspaceTests {
    @Test func openingLegacyModeMetadataNeverRewritesFiles() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        let source = "---\nmode: paste\ncodeLanguage: swift\nautoPaste: true\nunknown: keep\n---\npaste\n[[Other]] ![[image.png]]"
        guard case .note(let id) = try ws.apply(.createNote(.scratch, text: source)),
              let url = ws.store(for: .scratch).fileURL(id: id) else { Issue.record("Expected file"); return }
        let original = try Data(contentsOf: url)
        let reopened = Workspace(vault: vault)
        #expect(reopened.store(for: .scratch).note(id: id)?.kind == .plain)
        reopened.flushAll()
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func bulkRestoreAndDestroyPersistThroughCommands() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        let store = ws.store(for: .clipboard)
        let a = store.create(text: "keep [[link]]")
        let b = store.create(text: "expired")
        try ws.apply(.trash(.clipboard, id: a.id))
        try ws.apply(.trash(.clipboard, id: b.id))
        let now = Date()
        store.setExpiry(id: b.id, at: now.addingTimeInterval(-1))
        #expect(try ws.apply(.restoreMany(.clipboard, ids: [a.id, a.id, b.id, UUID()], now: now)) == .restored(.init(restored: 1, skippedExpired: 1)))
        #expect(store.note(id: b.id)?.isTrashed == true)
        #expect(Workspace(vault: vault).store(for: .clipboard).liveNotes.first?.text == "keep [[link]]")
        try ws.apply(.destroy(.clipboard, id: b.id))
        #expect(Workspace(vault: vault).store(for: .clipboard).note(id: b.id) == nil)
        #expect(throws: WorkspaceError.noSuchNote) { try ws.apply(.destroy(.scratch, id: a.id)) }
    }

    @Test(arguments: ["Second name", "FIRST NAME"])
    func aPeerSavingThenRenamingPreservesTheNoteID(name: String) async throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let writer = Workspace(vault: vault)
        guard case .note(let id) = try writer.apply(.createNote(.scratch, text: "First")) else { Issue.record("No note"); return }
        try writer.apply(.renameNote(.scratch, id: id, name: "First name"))
        let reader = Workspace(vault: vault).store(for: .scratch)
        try #require(reader.note(id: id)?.text == "First")
        reader.hold([id])
        try writer.apply(.setText(.scratch, id: id, text: "Second"))
        try writer.apply(.renameNote(.scratch, id: id, name: "Intermediate"))
        try writer.apply(.renameNote(.scratch, id: id, name: name))
        _ = await reader.reloadInBackground()
        #expect(reader.liveNotes.map(\.text) == ["First"])
        reader.hold([])
        reader.reloadFromDisk()
        for store in [reader, Workspace(vault: vault).store(for: .scratch)] {
            #expect(store.liveNotes.map(\.id) == [id])
            #expect(store.note(id: id)?.text == "Second")
            #expect(store.fileURL(id: id)?.lastPathComponent == name + ".md")
        }
    }

    @Test(arguments: [false, true])
    func aPeerEditingAndRenamingAClipTwiceClearsItsExpiry(editLast: Bool) throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let writer = Workspace(vault: vault)
        guard case .note(let id) = try writer.apply(.captureClip(text: "First")) else { Issue.record("No clip"); return }
        try writer.apply(.renameNote(.clipboard, id: id, name: "Original"))
        let reader = Workspace(vault: vault).store(for: .clipboard)
        let expiry = try #require(reader.note(id: id)?.expiresAt)
        if !editLast { try writer.apply(.setText(.clipboard, id: id, text: "Edited")) }
        try writer.apply(.renameNote(.clipboard, id: id, name: "Intermediate"))
        // Saving an unrelated entry merges the intermediate name into the reader's index.
        reader.create(text: "Unrelated")
        try writer.apply(.renameNote(.clipboard, id: id, name: "Final"))
        if editLast {
            reader.create(text: "Another")
            try writer.apply(.setText(.clipboard, id: id, text: "Edited"))
        }
        try #require(reader.reload(id: id))
        for store in [reader, Workspace(vault: vault).store(for: .clipboard)] {
            let clip = try #require(store.note(id: id))
            #expect(clip.text == "Edited")
            #expect(clip.expiresAt == nil)
            #expect(store.fileURL(id: id)?.lastPathComponent == "Final.md")
            store.collectGarbage(now: expiry.addingTimeInterval(60))
            #expect(store.note(id: id)?.text == "Edited")
        }
    }

    @Test func reusingTheOldNameAfterAPeerEditKeepsBothClips() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let writer = Workspace(vault: vault).store(for: .clipboard)
        let first = writer.create(text: "First").id
        try writer.rename(id: first, name: "Original")
        let reader = Workspace(vault: vault).store(for: .clipboard)
        let second = reader.create(text: "Second").id
        try writer.update(id: first, text: "Edited")
        try writer.rename(id: first, name: "Moved")
        try reader.rename(id: second, name: "Original")
        for store in [reader, Workspace(vault: vault).store(for: .clipboard)] {
            #expect(store.liveNotes.count == 2)
            #expect(store.note(id: first)?.text == "Edited")
            #expect(store.note(id: first)?.expiresAt == nil)
            #expect(store.fileURL(id: first)?.lastPathComponent == "Moved.md")
            #expect(store.note(id: second)?.text == "Second")
            #expect(store.note(id: second)?.expiresAt != nil)
            #expect(store.fileURL(id: second)?.lastPathComponent == "Original.md")
        }
    }

    enum Reuse { case neither, rename, outsideMove }

    @Test(arguments: [Reuse.neither, .rename, .outsideMove])
    func aReusedIntermediateNameDoesNotInheritTheOldClipsExpiry(reuse: Reuse) throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let writer = Workspace(vault: vault).store(for: .clipboard)
        let first = writer.create(text: "First")
        try writer.rename(id: first.id, name: "Original")
        let reader = Workspace(vault: vault).store(for: .clipboard)
        try writer.rename(id: first.id, name: "Intermediate")
        let second = reader.create(text: "Second").id
        try reader.rename(id: second, name: "Other")
        try reader.update(id: second, text: "Keep second")
        writer.destroy(id: first.id)
        let third = writer.create(text: "Third").id
        try writer.update(id: third, text: "Edited")
        try writer.rename(id: third, name: "Intermediate")
        switch reuse {
        case .rename: try reader.rename(id: second, name: "Original")
        case .outsideMove:
            let url = try #require(reader.fileURL(id: second))
            try FileManager.default.moveItem(at: url, to: reader.folder.appendingPathComponent("Original.md"))
            try #require(reader.reload(id: second))
        case .neither: reader.reload(id: first.id)
        }
        #expect(reader.note(id: first.id) == nil)
        reader.reloadFromDisk()
        let expiry = try #require(first.expiresAt)
        for store in [reader, Workspace(vault: vault).store(for: .clipboard)] {
            #expect(store.note(id: first.id) == nil)
            #expect(store.note(id: second)?.text == "Keep second")
            #expect(store.note(id: second)?.expiresAt == nil)
            #expect(store.note(id: third)?.text == "Edited")
            #expect(store.note(id: third)?.expiresAt == nil)
        }
        reader.collectGarbage(now: expiry.addingTimeInterval(60))
        let reopened = Workspace(vault: vault).store(for: .clipboard)
        #expect(Set(reopened.liveNotes.map(\.id)) == [second, third])
        #expect(reopened.note(id: second)?.text == "Keep second")
        #expect(reopened.note(id: third)?.text == "Edited")
    }

    @Test func renamePreservesBytesAndIdentityThenTrashRetainsFile() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        let text = "---\nunknown: yes\n---\n[[Other]] ![[image.png]]"
        guard case .note(let id) = try ws.apply(.createNote(.scratch, text: text)) else { return }
        try ws.apply(.renameNote(.scratch, id: id, name: "Renamed"))
        let url = vault.scratch.appendingPathComponent("Renamed.md")
        #expect(try String(contentsOf: url, encoding: .utf8) == text)
        #expect(Workspace(vault: vault).store(for: .scratch).note(id: id)?.text == text)
        #expect(throws: (any Error).self) {
            try ws.apply(.renameNote(.scratch, id: id, name: "../escape"))
        }
        try ws.apply(.trash(.scratch, id: id))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(ws.store(for: .scratch).voidNotes.contains { $0.id == id })
    }

    @Test func dailyNoteReopensWithoutOverwritingAndSurvivesReindex() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        let date = Date(timeIntervalSince1970: 0)
        let zone = TimeZone(secondsFromGMT: 0) ?? .current
        let command = ContextCommand.openDailyNote(date: date, timeZone: zone)
        guard case .note(let id) = try ws.apply(command) else { Issue.record("Expected note"); return }
        #expect(ws.store(for: .scratch).fileURL(id: id)?.lastPathComponent == "1970-01-01.md")
        try ws.apply(.setText(.scratch, id: id, text: "Edited [[link]]"))
        #expect(try ws.apply(command) == .note(id))
        let again = Workspace(vault: vault)
        guard case .note(let reopened) = try again.apply(command) else { return }
        #expect(again.store(for: .scratch).note(id: reopened)?.text == "Edited [[link]]")
        let west = TimeZone(secondsFromGMT: -3600) ?? .current
        try again.apply(.openDailyNote(date: date, timeZone: west))
        #expect(FileManager.default.fileExists(atPath: vault.scratch.appendingPathComponent("1969-12-31.md").path))
    }

    @Test func templateCreationPreservesMarkdownAndUnknownTokens() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        let template = "---\ncustom: yes\n---\n# {{date}}\n[[link]] ![[image]] {{unknown}}"
        guard case .note(let id) = try ws.apply(.createFromTemplate(template, date: Date(timeIntervalSince1970: 0), timeZone: TimeZone(secondsFromGMT: 0) ?? .current)) else { return }
        #expect(ws.store(for: .scratch).note(id: id)?.text == template.replacingOccurrences(of: "{{date}}", with: "1970-01-01"))
    }

    @Test func padsLiveInTheirOwnFolders() throws {
        let vault = tempVault()
        let ws = Workspace(vault: vault)
        guard case .note(let s) = try ws.apply(.createNote(.scratch, text: "scratch")),
              case .note(let c) = try ws.apply(.captureClip(text: "copied"))
        else { Issue.record("expected notes"); return }
        #expect(ws.store(for: .scratch).fileURL(id: s)?.deletingLastPathComponent().standardizedFileURL == vault.scratch.standardizedFileURL)
        #expect(ws.store(for: .clipboard).fileURL(id: c)?.deletingLastPathComponent().standardizedFileURL == vault.clipboard.standardizedFileURL)
        #expect(ws.store(for: .scratch).liveNotes.map(\.text) == ["scratch"])
        #expect(ws.store(for: .clipboard).liveNotes.map(\.text) == ["copied"])
    }

    @Test func trashAndRestoreReturnToTheRightPad() throws {
        let ws = Workspace(vault: tempVault())
        guard case .note(let c) = try ws.apply(.captureClip(text: "clip")) else { return }
        try ws.apply(.trash(.clipboard, id: c))
        #expect(ws.store(for: .clipboard).voidNotes.count == 1)
        #expect(ws.store(for: .scratch).voidNotes.isEmpty, "Scratch's Void does not show clipboard trash")
        // A fresh workspace (relaunch) still sees it in the right place.
        let again = Workspace(vault: ws.vault)
        #expect(again.store(for: .clipboard).voidNotes.map(\.text) == ["clip"])
        #expect(again.store(for: .scratch).voidNotes.isEmpty)
        try again.apply(.restore(.clipboard, id: c))
        #expect(again.store(for: .clipboard).liveNotes.map(\.text) == ["clip"])
    }

    @Test func clipboardCaptureSkipsRepeatsAndExpiresUnlessEdited() throws {
        let ws = Workspace(vault: tempVault())
        guard case .note(let a) = try ws.apply(.captureClip(text: "one")) else { return }
        #expect(try ws.apply(.captureClip(text: "one")) == CommandResult.none)
        try ws.apply(.captureClip(text: "two"))
        let clips = ws.store(for: .clipboard)
        #expect(clips.liveNotes.count == 2)
        #expect(clips.note(id: a)?.expiresAt != nil)
        try ws.apply(.setText(.clipboard, id: a, text: "one, edited"))
        #expect(clips.note(id: a)?.expiresAt == nil, "editing keeps the entry")
        clips.collectGarbage(now: Date().addingTimeInterval(ClipboardPolicy.lifetime + 60))
        #expect(clips.liveNotes.map(\.text) == ["one, edited"])
    }

    @Test func projectsAreFoldersWithOneContextNote() throws {
        let vault = tempVault()
        let ws = Workspace(vault: vault)
        #expect(try ws.apply(.createProject(name: "Context App")) == .project("Context App"))
        #expect(ws.projects == ["Context App"])
        #expect(ws.pads == [.scratch, .clipboard, .project("Context App")])
        let folder = vault.projects.appendingPathComponent("Context App")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("docs").path))
        let store = ws.store(for: .project("Context App"))
        let context = try #require(store.liveNotes.first)
        #expect(context.text == "# Context App\n\n")
        #expect(store.fileURL(id: context.id)?.lastPathComponent == "context.md")
        // A single-note pad hands back the same note instead of a new one.
        #expect(store.create().id == context.id)
        // Creating again is idempotent and keeps edits.
        try ws.apply(.setText(.project("Context App"), id: context.id, text: "# Context App\n\nUse Swift 6.\n"))
        try ws.apply(.createProject(name: "Context App"))
        #expect(ws.store(for: .project("Context App")).liveNotes.first?.text == "# Context App\n\nUse Swift 6.\n")
    }

    @Test func badProjectNamesAreRefused() {
        let ws = Workspace(vault: tempVault())
        for bad in ["", "   ", "///"] {
            #expect(throws: WorkspaceError.badProjectName) { try ws.apply(.createProject(name: bad)) }
        }
    }

    @Test func replaceAndAppendEditText() throws {
        let ws = Workspace(vault: tempVault())
        guard case .note(let id) = try ws.apply(.createNote(.scratch, text: "hello world")) else { return }
        try ws.apply(.replace(.scratch, id: id, range: NSRange(location: 6, length: 5), with: "there"))
        try ws.apply(.append(.scratch, id: id, text: "bye"))
        #expect(ws.store(for: .scratch).note(id: id)?.text == "hello there\nbye")
        #expect(throws: WorkspaceError.badRange) {
            try ws.apply(.replace(.scratch, id: id, range: NSRange(location: 99, length: 1), with: ""))
        }
        #expect(throws: WorkspaceError.noSuchNote) { try ws.apply(.setText(.clipboard, id: id, text: "x")) }
    }

    @Test func stagedTypingFlushesAcrossPads() throws {
        let ws = Workspace(vault: tempVault())
        guard case .note(let id) = try ws.apply(.createNote(.scratch, text: "a")) else { return }
        try ws.apply(.stageText(.scratch, id: id, text: "typed"))
        let url = ws.store(for: .scratch).fileURL(id: id)
        #expect(read(url) == "a")
        ws.flushAll()
        #expect(read(url) == "typed")
    }
}

@Suite struct ClipboardPolicyTests {
    @Test func skipsSecretsBlanksAndRepeats() {
        #expect(ClipboardPolicy.shouldCapture(text: "hi", types: ["public.utf8-plain-text"], previous: nil))
        #expect(!ClipboardPolicy.shouldCapture(text: "hunter2", types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], previous: nil))
        #expect(!ClipboardPolicy.shouldCapture(text: "otp", types: ["org.nspasteboard.TransientType"], previous: nil))
        #expect(!ClipboardPolicy.shouldCapture(text: "  \n", types: [], previous: nil))
        #expect(!ClipboardPolicy.shouldCapture(text: nil, types: [], previous: nil))
        #expect(!ClipboardPolicy.shouldCapture(text: "same", types: [], previous: "same"))
        #expect(!ClipboardPolicy.shouldCapture(text: String(repeating: "x", count: ClipboardPolicy.maxCharacters + 1), types: [], previous: nil))
    }

    @Test func pasteKeepsMarkdown() {
        let md = "- one\n  - nested\n> quote\n| a | b |\n|---|---|\n```swift\nlet x = 1\n```"
        #expect(PlainText.normalizePaste(md) == md)
        #expect(PlainText.normalizePaste("a\r\nb\u{00A0}c\u{200B}") == "a\nb c")
    }
}
