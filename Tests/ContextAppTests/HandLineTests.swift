import AppKit
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

@MainActor @Suite(.serialized) struct HandLineTests {
    private func records(_ desk: Desk) -> [HandedLine] { HandedLineFiles(vault: desk.vault).all() }

    @Test func theMenuHandsTheSelectedLineToTheNamedClient() throws {
        let desk = try Desk("- [ ] Call the bank")
        defer { desk.close() }
        let tv = try desk.overlayView()
        let selection = tv.selectedRange()
        let item = try #require(desk.controller.noteMenuItems(for: .menuBar).first { $0.accessibilityIdentifier() == "note.handLine" })
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
        #expect(records(desk).map(\.agent) == ["servitor"])
        #expect(tv.selectedRange() == selection)
    }

    @Test func handsOverTheLineAtTheCursorWithWhatWasJustTyped() throws {
        let desk = try Desk("Sample\n- [ ] Find a venue\n- [ ] Call the bank")
        defer { desk.close() }
        let view = try desk.overlayView()
        desk.type(" today", into: view)
        guard case .handed = desk.controller.handLine(to: "helper") else { Issue.record("Not handed over"); return }
        #expect(desk.controller.handLine(to: "helper") == .alreadyHanded)
        #expect(records(desk).map(\.line) == [2])
        #expect(try desk.file().hasSuffix("- [ ] Call the bank today"))
        let place = try #require(desk.workspace.handedLines(for: "helper", key: "k", at: Date()).first)
        guard case .handedLine(.taken(let line)) = try desk.workspace.apply(.handedLine(.take(id: place.id, agent: "helper", key: "k", at: Date()))) else { return }
        #expect(line.text == "Call the bank today")
    }

    @Test func otherLinesAndSeveralLinesAreRefused() throws {
        let desk = try Desk("Sample\n- [ ] Find a venue\n- [x] Call the bank\n")
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(desk.controller.handLine(to: "helper") == .refused(.notCheckbox))
        view.setSelectedRange(NSRange(location: 10, length: 25))
        #expect(desk.controller.handLine(to: "helper") == .refused(.notCheckbox))
        view.setSelectedRange(NSRange(location: 30, length: 0))
        #expect(desk.controller.handLine(to: "helper") == .refused(.ticked))
        #expect(records(desk).isEmpty)
    }

    @Test func theMenuActionHandsToServitorAndSaysSo() throws {
        let desk = try Desk("Sample\n- [ ] Find a venue")
        defer { desk.close() }
        let view = try desk.overlayView()
        desk.controller.handLineToServitor()
        #expect(records(desk).map(\.agent) == ["servitor"])
        let message = try #require(desk.controller.handoffNotice)
        #expect(message.hasPrefix("Handed to Servitor"))
        desk.type(" today", into: view)
        #expect(desk.controller.aiState == .idle && desk.controller.handoffNotice == nil)
        #expect(view.string.hasSuffix("Find a venue today"))
    }

    @Test func recallConfirmationStaysWithItsPage() throws {
        let desk = try Desk("- [ ] Find a venue")
        defer { desk.close() }
        let view = try desk.overlayView()
        desk.controller.aiState = .thinking("Working")
        desk.controller.handLineToServitor()
        let item = try #require(desk.controller.noteMenuItems(for: .menuBar).first { $0.accessibilityIdentifier() == "note.recallLine" })
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
        let message = try #require(desk.controller.handoffNotice)
        #expect(message.contains("Took the checkbox back"))
        #expect(desk.controller.aiState == .thinking("Working"))
        #expect(view.window?.firstResponder === view)
        desk.controller.newNoteWithText("A different note")
        #expect(desk.controller.handoffNotice == nil)
    }

    @Test func draftsNeedTheDraftMenuAndADraftTopic() throws {
        let desk = try Desk("- [ ] Plan: Party\n  - [ ] Draft: Invitation")
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 7, length: 0))
        let item = try #require(desk.controller.noteMenuItems(for: .menuBar).first { $0.accessibilityIdentifier() == "note.handDrafts" })
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(records(desk).first?.drafts == true)
        #expect(view.selectedRange().location == 7 && view.window?.firstResponder === view)
        #expect(desk.controller.handLine(to: "servitor", recalling: true) == .recalled)
        view.setSelectedRange((view.string as NSString).range(of: "Draft: Invitation"))
        desk.type("Send invitation", into: view)
        view.setSelectedRange(NSRange(location: 7, length: 0))
        #expect(desk.controller.handLine(to: "servitor", plan: true, drafts: true) == .refused(.permission))
    }

    @Test func aPlanRequiresItsOwnMenuAction() throws {
        let desk = try Desk("- [ ] Plan: Check the venue\n  - [ ] Access")
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 7, length: 0))
        let item = try #require(desk.controller.noteMenuItems(for: .menuBar).first { $0.accessibilityIdentifier() == "note.handPlan" })
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(records(desk).first?.plan == true)
        #expect(view.selectedRange().location == 7)
        let id = try #require(records(desk).first?.id)
        let take = HandedLineCommand.take(id: id, agent: "servitor", key: "first", at: Date(), plan: true)
        try desk.workspace.apply(.handedLine(take))
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(desk.controller.handoffNotice?.contains("Ready to continue") == true)
        #expect(records(desk).first?.claim == nil)
        #expect(view.selectedRange().location == 7)
        #expect(desk.controller.handLine(to: "servitor", recalling: true) == .recalled)
        desk.controller.handLineToServitor()
        #expect(records(desk).first { $0.closed == nil }?.plan == false)
    }

    @Test(arguments: [false, true])
    func aCrossedOutStepIsOffLimitsEvenBeforeAutosave(drafts: Bool) throws {
        let prefix = drafts ? "Draft: " : ""
        let original = "- [ ] Plan: Venue\n  - [ ] \(prefix)Capacity\n  - [ ] \(prefix)Price\n  - [ ] \(prefix)Access"
        let desk = try Desk(original)
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 7, length: 0))
        guard case .handed = desk.controller.handLine(to: "servitor", plan: true, drafts: drafts) else {
            Issue.record("No handoff"); return
        }
        let other = Workspace(vault: desk.vault)
        let id = try #require(records(desk).first?.id)
        let take = HandedLineCommand.take(id: id, agent: "servitor", key: "session", at: Date(), plan: true, drafts: drafts)
        guard case .handedLine(.taken(let first)) = try other.apply(.handedLine(take)) else { Issue.record("No claim"); return }
        #expect(first.stepText == prefix + "Capacity")
        var reply = HandedLineReport(claim: first.claim, agent: "servitor", label: "Servitor", key: "one", progress: .working, text: "Room for ten")
        reply.step = try #require(first.step)
        let report = HandedLineCommand.report(reply, saving: .rightAway, at: Date())

        view.setSelectedRange((view.string as NSString).range(of: prefix + "Price"))
        desk.type("~~\(prefix)Price~~", into: view)
        let cursor = view.selectedRange()
        try #require(try desk.file() == original)
        #expect(throws: HandedLineError.editing) { try other.apply(.handedLine(report)) }
        #expect(throws: HandedLineError.editing) { try other.apply(.handedLine(take)) }
        #expect(records(desk).first?.reports.isEmpty == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url.path)
        desk.time.pass(0.7)
        #expect(try desk.file() == original)
        #expect(throws: HandedLineError.editing) { try Workspace(vault: desk.vault).apply(.handedLine(take)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: desk.url.path)
        desk.controller.flushNow()
        try #require(try desk.file().contains("~~\(prefix)Price~~"))
        try other.apply(.handedLine(report))
        guard case .handedLine(.taken(let next)) = try other.apply(.handedLine(take)) else { Issue.record("No next step"); return }
        #expect(next.stepText == prefix + "Access")
        #expect(view.selectedRange() == cursor)
        #expect(try desk.file().components(separatedBy: "Room for ten").count == 2)
    }

    @Test func composingDraggingAndQuittingWithALockedPlan() throws {
        let original = "- [ ] Plan: Venue\n  - [ ] Price\n  - [ ] Access"
        let desk = try Desk(original)
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 7, length: 0))
        guard case .handed = desk.controller.handLine(to: "servitor", plan: true) else { Issue.record("No plan"); return }
        let other = Workspace(vault: desk.vault)
        let id = try #require(records(desk).first?.id)
        let take = HandedLineCommand.take(id: id, agent: "servitor", key: "original", at: Date(), plan: true)
        let range = (original as NSString).range(of: "Price")
        view.setMarkedText("~~Price~~", selectedRange: NSRange(location: 9, length: 0), replacementRange: range)
        try #require(view.hasMarkedText())
        #expect(throws: HandedLineError.editing) { try other.apply(.handedLine(take)) }
        view.discardComposition()
        try other.apply(.handedLine(take))
        view.isMouseDragging = true
        view.textStorage?.replaceCharacters(in: range, with: "~~Price~~")
        view.didChangeText()
        #expect(throws: HandedLineError.editing) { try other.apply(.handedLine(take)) }
        view.isMouseDragging = false
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url.path)
        desk.controller.openNotes.quitting(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
        #expect(try desk.file() == original)
        #expect(records(desk).first?.paused == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: desk.url.path)
        desk.controller.flushNow()
        let later = HandedLineCommand.take(id: id, agent: "servitor", key: "later", at: Date(), plan: true)
        #expect(throws: HandedLineError.noSuchLine) { try other.apply(.handedLine(later)) }
        view.setSelectedRange(NSRange(location: 7, length: 0))
        #expect(desk.controller.handLine(to: "servitor", plan: true) == .resumed)
        #expect(throws: HandedLineError.noSuchLine) { try other.apply(.handedLine(take)) }
        guard case .handedLine(.taken(let next)) = try other.apply(.handedLine(later)) else { Issue.record("No claim"); return }
        #expect(next.stepText == "Access")
    }

    @Test(arguments: [false, true])
    func switchingVaultFinishesLibraryCompositionInTheOldVault(locked: Bool) throws {
        let original = "- [ ] Plan: Venue\n  - [ ] Price\n  - [ ] Access"
        let desk = try Desk(original), next = try Desk("Unrelated")
        defer { desk.close(); next.close() }
        let overlay = try desk.overlayView()
        overlay.setSelectedRange(NSRange(location: 7, length: 0))
        guard case .handed = desk.controller.handLine(to: "servitor", plan: true) else { Issue.record("No plan"); return }
        let library = desk.controller.library
        library.show(selecting: .note(.scratch, desk.note))
        defer { library.window?.orderOut(nil) }
        let model = try #require(library.model)
        model.editing = true
        desk.pump(0.15)
        let view = try #require(model.editor.view)
        if locked { try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url.path) }
        view.setMarkedText("~~Price~~", selectedRange: NSRange(location: 9, length: 0),
                           replacementRange: (view.string as NSString).range(of: "Price"))
        try #require(view.hasMarkedText())
        let retained = desk.workspace.store(for: .scratch)
        try #require(desk.controller.use(next.workspace))
        #expect(model.selection == nil)
        #expect(!view.hasMarkedText())
        #expect(next.workspace.store(for: .scratch).liveNotes.map(\.text) == ["Unrelated"])
        let record = try #require(records(desk).first)
        let other = Workspace(vault: desk.vault)
        let take = HandedLineCommand.take(id: record.id, agent: "servitor", key: "after", at: Date(), plan: true)
        if locked {
            #expect(record.paused == true)
            #expect(try desk.file() == original)
            #expect(!retained.isUnsaved(id: desk.note))
            #expect(PlanEdits(desk.vault).isClear(desk.note), "The old workspace is still retained by the desk")
            #expect(other.store(for: .scratch).liveNotes.contains { $0.text.contains("~~Price~~") })
            #expect(throws: HandedLineError.noSuchLine) { try other.apply(.handedLine(take)) }
        } else {
            #expect(try desk.file().contains("~~Price~~"))
            guard case .handedLine(.taken(let step)) = try other.apply(.handedLine(take)) else { Issue.record("No plan"); return }
            #expect(step.stepText == "Access")
        }
    }

    @Test func aReopenedVaultCanResumeAfterRepairingTheLockedPlan() async throws {
        let vault = BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-reopen-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let next = try Desk("Elsewhere")
        defer { next.close() }
        let controller = ContextWindowController(workspace: Workspace(vault: vault), live: false)
        controller.libraryRegistry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))
        defer { controller.window.orderOut(nil) }
        let ask = controller.askEnvironment()
        let note = controller.noteID
        let title = "- [ ] Plan: Venue"
        let original = title + "\n  - [ ] Price\n  - [ ] Access"
        let changed = original.replacingOccurrences(of: "Price", with: "~~Price~~")
        try controller.workspace.apply(.setText(.scratch, id: note, text: original))
        let hand = HandedLineCommand.hand(.scratch, note: note, line: 0, text: title, to: "servitor", at: Date(), plan: true)
        try controller.workspace.apply(.handedLine(hand))
        let url = try #require(controller.store.fileURL(id: note))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        controller.openNotes.accept(changed, for: .note(.scratch, note))
        weak var old = controller.workspace
        try #require(controller.use(next.workspace))
        #expect(ask.workspace() === next.workspace)
        try #require(await waitInTurns("old editors to release the vault", pump: {}) { old == nil })
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try #require(controller.use(Workspace(vault: vault)))
        try controller.workspace.apply(.setText(.scratch, id: note, text: changed))
        guard case .handedLine(.resumed) = try controller.workspace.apply(.handedLine(hand)) else { Issue.record("No resume"); return }
        let id = try #require(HandedLineFiles(vault: vault).all().first?.id)
        let take = HandedLineCommand.take(id: id, agent: "servitor", key: "new", at: Date(), plan: true)
        guard case .handedLine(.taken(let step)) = try Workspace(vault: vault).apply(.handedLine(take)) else { Issue.record("No step"); return }
        #expect(step.stepText == "Access")
    }

    @Test func noVaultSwitchUntilTheRecoveryCopyIsOnDisk() throws {
        let original = "- [ ] Plan: Venue\n  - [ ] Price"
        let desk = try Desk(original), next = try Desk("Unrelated")
        defer { desk.close(); next.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 7, length: 0))
        guard case .handed = desk.controller.handLine(to: "servitor", plan: true) else { Issue.record("No plan"); return }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url.path)
        let folder = desk.vault.scratch.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        view.setSelectedRange((original as NSString).range(of: "Price"))
        desk.type("~~Price~~", into: view)
        #expect(!desk.controller.use(next.workspace))
        #expect(desk.controller.workspace === desk.workspace)
        #expect(view.string.contains("~~Price~~"))
        #expect(!PlanEdits(desk.vault).isClear(desk.note))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        try #require(desk.controller.use(next.workspace))
        #expect(try desk.file() == original)
        #expect(Workspace(vault: desk.vault).store(for: .scratch).liveNotes.contains { $0.text.contains("~~Price~~") })
    }

    @Test(arguments: [false, true])
    func aLockedPlanInTheVoidKeepsItsEditsThere(moveFails: Bool) throws {
        let original = "- [ ] Plan: Venue\n  - [ ] Price\n  - [ ] Access"
        let changed = original.replacingOccurrences(of: "Price", with: "~~Price~~") + "\nOne\nTwo\nOne"
        let desk = try Desk(original), next = try Desk("Elsewhere")
        defer { desk.close(); next.close() }
        let store = desk.workspace.store(for: .scratch)
        let hand = HandedLineCommand.hand(.scratch, note: desk.note, line: 0, text: "- [ ] Plan: Venue", to: "servitor", at: Date(), plan: true)
        try desk.workspace.apply(.handedLine(hand))
        desk.controller.newNote()
        let fm = FileManager.default, trash = store.trashFolder.path
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url.path)
        try desk.workspace.apply(.stageText(.scratch, id: desk.note, text: changed))
        if moveFails { try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: trash) }
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trash) }
        try desk.workspace.apply(.trash(.scratch, id: desk.note))
        let file = try #require(store.fileURL(id: desk.note))
        try #require(store.note(id: desk.note)?.isTrashed == true && store.isUnsaved(id: desk.note))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: trash)
        #expect(!desk.controller.use(next.workspace))
        #expect(desk.controller.workspace === desk.workspace)
        #expect(records(desk).first?.paused == true)
        #expect(!PlanEdits(desk.vault).isClear(desk.note))
        #expect(store.note(id: desk.note)?.text == changed)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trash)
        if moveFails {
            #expect(file.path == desk.url.path)
            #expect(!desk.controller.use(next.workspace))
            #expect(try desk.file() == original)
        } else {
            #expect(file.deletingLastPathComponent().path == trash)
            try #require(desk.controller.openNotes.finishEditingVault())
            try #require(desk.controller.use(next.workspace))
            #expect(PlanEdits(desk.vault).isClear(desk.note))
            #expect(try Data(contentsOf: file) == Data(original.utf8))
            let fresh = Workspace(vault: desk.vault)
            let reopened = fresh.store(for: .scratch)
            #expect(reopened.voidNotes.map(\.text).sorted() == [original, changed].sorted())
            let copy = try #require(reopened.voidNotes.first { $0.text == changed })
            let url = try #require(reopened.fileURL(id: copy.id))
            #expect(url.deletingLastPathComponent().path == trash)
            #expect(try Data(contentsOf: url) == Data(changed.utf8))
            #expect(fresh.handedLines(for: "servitor", key: "again", at: Date()).isEmpty)
        }
        #expect(!Workspace(vault: desk.vault).store(for: .scratch).liveNotes.contains { $0.text == changed })
        #expect(next.workspace.store(for: .scratch).liveNotes.map(\.text) == ["Elsewhere"])
    }

    @Test func anOutsideLinkInTheVoidKeepsTypingWithoutWritingThroughIt() throws {
        let desk = try Desk("Here"), next = try Desk("Elsewhere")
        defer { desk.close(); next.close() }
        let link = desk.vault.scratch.appendingPathComponent("Link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: next.url)
        let store = desk.workspace.store(for: .scratch)
        let id = try #require(store.reload(at: link))
        try desk.workspace.apply(.stageText(.scratch, id: id, text: "Private changes"))
        try desk.workspace.apply(.trash(.scratch, id: id))
        try #require(desk.controller.openNotes.finishEditingVault())
        try #require(desk.controller.use(next.workspace))
        #expect(try next.file() == "Elsewhere")
        let fresh = Workspace(vault: desk.vault).store(for: .scratch)
        #expect(fresh.liveNotes.map(\.text) == ["Here"])
        let copies = fresh.voidNotes.filter { $0.text == "Private changes" }
        #expect(copies.count == 1)
        let file = try #require(copies.first.flatMap { fresh.fileURL(id: $0.id) })
        #expect(FileIdentity(of: file) != nil)
        #expect(file.deletingLastPathComponent().path == store.trashFolder.path)
        #expect(try String(contentsOf: file, encoding: .utf8) == "Private changes")
    }

    @Test func failedPauseKeepsTheVaultAndClosedNotesHaveARecoveryCopy() throws {
        let original = "- [ ] Plan: Venue\n  - [ ] Price"
        let desk = try Desk(original), next = try Desk("Unrelated")
        defer { desk.close(); next.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 7, length: 0))
        guard case .handed = desk.controller.handLine(to: "servitor", plan: true) else { Issue.record("No plan"); return }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url.path)
        view.setSelectedRange((original as NSString).range(of: "Price"))
        desk.type("~~Price~~", into: view)
        desk.controller.newNote()
        try #require(desk.controller.noteID != desk.note)
        let files = HandedLineFiles(vault: desk.vault)
        try files.locked {
            #expect(!desk.controller.use(next.workspace))
            #expect(desk.controller.workspace === desk.workspace)
            #expect(desk.workspace.store(for: .scratch).isUnsaved(id: desk.note))
            var asked = false
            desk.controller.quitDespiteUnsavedNotes = { asked = true; return false }
            #expect(desk.controller.shouldQuit { _ in Issue.record("Unexpected board") } == .terminateCancel)
            #expect(asked)
        }
        let other = Workspace(vault: desk.vault)
        let id = try #require(records(desk).first?.id)
        let take = HandedLineCommand.take(id: id, agent: "servitor", key: "another", at: Date(), plan: true)
        #expect(throws: HandedLineError.editing) { try other.apply(.handedLine(take)) }
        try #require(desk.controller.use(next.workspace))
        #expect(records(desk).first?.paused == true)
        #expect(try desk.file() == original)
        let recovered = Workspace(vault: desk.vault).store(for: .scratch).liveNotes
        #expect(recovered.filter { $0.text.contains("~~Price~~") }.count == 1)
        #expect(next.workspace.store(for: .scratch).liveNotes.map(\.text) == ["Unrelated"])
    }

    @Test func aPrivateNoteStaysHere() throws {
        let desk = try Desk("#private\n- [ ] Find a venue")
        defer { desk.close() }
        _ = try desk.overlayView()
        #expect(desk.controller.handLine(to: "helper") == .refused(.notShared))
        #expect(records(desk).isEmpty)
    }

    @Test(arguments: [false, true])
    func undoingASavedAnswerKeepsThePersonsLaterTypingAndStopsReplay(refresh: Bool) async throws {
        let original = "---\nopened_by: show-note-check\n---\n# Shared\n\n- [ ] Find a venue\nMy notes"
        let desk = try Desk(original)
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: (original as NSString).range(of: "venue").location, length: 0))
        guard case .handed = desk.controller.handLine(to: "servitor") else { Issue.record("Not handed over"); return }
        view.setSelectedRange(NSRange(location: (original as NSString).length, length: 0))
        let notes = desk.controller.openNotes
        notes.held.refresh()
        await desk.settleHeld()
        let other = Workspace(vault: desk.vault)
        let place = try #require(other.handedLines(for: "servitor", key: "task", at: Date()).first)
        let take = HandedLineCommand.take(id: place.id, agent: "servitor", key: "task", at: Date())
        guard case .handedLine(.taken(let line)) = try other.apply(.handedLine(take)) else { Issue.record("No claim"); return }
        let report = HandedLineReport(claim: line.claim, agent: "servitor", label: "Servitor", key: "answer", progress: .done, text: "The old mill")
        try other.apply(.handedLine(.report(report, saving: .rightAway, at: Date())))
        notes.checkFiles()
        notes.held.refresh()
        await desk.settleHeld()
        let held = try #require(view.heldPage)
        try #require(held.savedBy != nil && view.string.contains("  - Servitor: The old mill"))
        #expect(view.selectedRange() == NSRange(location: (view.string as NSString).length, length: 0))
        desk.type(" today", into: view)
        if refresh {
            // The watcher can report the person's own save between typing
            // and pressing Undo, including after it already saw the answer.
            desk.time.pass(0.7)
            notes.held.hear([try #require(desk.vault.relativePath(of: desk.url))])
            await desk.settleHeld()
        }
        #expect(held.savedBy == "servitor")
        held.undoSaved()
        #expect(held.said == nil && held.savedBy == nil)
        #expect(view.window?.firstResponder === view)
        #expect(view.string == original + " today")
        #expect(try desk.file() == original + " today")
        #expect(view.selectedRange() == NSRange(location: (view.string as NSString).length, length: 0))
        guard case .handedLine(.reported(let retry)) = try other.apply(.handedLine(.report(report, saving: .rightAway, at: Date()))) else {
            Issue.record("No answer on replay"); return
        }
        #expect(retry.state == .withdrawn)
        #expect(try desk.file() == original + " today")
        view.undo(nil)
        #expect(view.string == original)
    }

    /// The answer comes from another process while the person is typing.
    @Test func typingWhileTheAnswerComesIn() throws {
        let desk = try Desk("Sample\n- [ ] Find a venue\nlast")
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 12, length: 0))
        guard case .handed = desk.controller.handLine(to: "helper") else { Issue.record("Not handed over"); return }
        let other = Workspace(vault: desk.vault)
        let place = try #require(other.handedLines(for: "helper", key: "k", at: Date()).first)
        guard case .handedLine(.taken(let line)) = try other.apply(.handedLine(.take(id: place.id, agent: "helper", key: "k", at: Date()))) else { return }
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        desk.type(" words", into: view)
        let report = HandedLineReport(claim: line.claim, agent: "helper", label: "Helper", key: "r", progress: .done, text: "The old mill")
        try other.apply(.handedLine(.report(report, saving: .rightAway, at: Date())))
        desk.controller.flushNow()
        desk.controller.openNotes.checkFiles()
        #expect(try desk.file() == "Sample\n- [ ] Find a venue\n  - Helper: The old mill\nlast words")
        #expect(view.string == (try desk.file()))
    }
}
