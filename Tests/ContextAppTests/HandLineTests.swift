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
        _ = try desk.overlayView()
        desk.controller.handLineToServitor()
        #expect(records(desk).map(\.agent) == ["servitor"])
        guard case .failed(let message) = desk.controller.aiState else { Issue.record("Nothing was said"); return }
        #expect(message.hasPrefix("Handed to Servitor"))
    }

    @Test func aPrivateNoteStaysHere() throws {
        let desk = try Desk("#private\n- [ ] Find a venue")
        defer { desk.close() }
        _ = try desk.overlayView()
        #expect(desk.controller.handLine(to: "helper") == .refused(.notShared))
        #expect(records(desk).isEmpty)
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
