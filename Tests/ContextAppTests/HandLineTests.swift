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
