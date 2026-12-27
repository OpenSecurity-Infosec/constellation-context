import AppKit
import ContextAI
import ContextDomain
import ContextStore
import Foundation
import Testing

@testable import ContextApp

/// What the review found in the prompt box: an answer that follows the person
/// to another note, an answer that stays over the page, and keys that lead nowhere.
@MainActor
@Suite(.serialized) struct PromptBoxFixTests {
    static let text = "Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\n"

    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<3_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("never happened: \(what)")
    }

    private func make(reply: String = "ANSWER\nSTRAY ANSWER") throws -> (Desk, ContextTextView) {
        let desk = try Desk(Self.text)
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: AskTap(reply: reply)) }
        return (desk, try desk.overlayView())
    }

    private func answered(_ desk: Desk) async {
        let box = desk.controller.prompt
        box.open()
        box.words = "who?"
        box.field.string = "who?"
        box.send()
        await until("answered") { if case .answer(_, false) = box.outcome { true } else { false } }
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ chars: String = "", in desk: Desk) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: desk.controller.window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: code))
    }

    @Test func anAnswerIsNeverInsertedIntoAnotherNote() async throws {
        let (desk, _) = try make()
        defer { desk.close() }
        let box = desk.controller.prompt
        await answered(desk)
        desk.controller.switchPad(.clipboard)
        box.insertAnswer()
        #expect(!desk.controller.editor.text.contains("STRAY ANSWER"))
        #expect(try desk.file() == Self.text)
        if case .answer = box.outcome { Issue.record("the answer for another note is still offered") }
    }

    @Test func aFollowUpInAnotherNoteForgetsTheExchange() async throws {
        let (desk, _) = try make()
        defer { desk.close() }
        let box = desk.controller.prompt
        await answered(desk)
        // A note with words of its own: about an empty one nothing is sent.
        desk.controller.newNoteWithText("Ashgrove notes\nthe portal moves in March\n")
        _ = box.dropIfNoteMoved()
        let tap = AskTap(reply: "ANSWER\nSecond.")
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: tap) }
        box.open()
        box.words = "again"
        box.field.string = "again"
        box.send()
        await until("sent") { !tap.sent.isEmpty }
        let sent = try #require(tap.sent.first)
        #expect(sent.contains("the portal moves in March"), "it is about the note that is open now")
        #expect(!sent.contains("STRAY ANSWER") && !sent.contains("who?"), "the other note's exchange stays out")
        #expect(!sent.contains("Priya"), "and so do its words")
    }

    @Test func typingInTheNoteTakesTheAnswerAway() async throws {
        let (desk, view) = try make()
        defer { desk.close() }
        let box = desk.controller.prompt
        await answered(desk)
        desk.controller.window.makeFirstResponder(view)
        desk.type("abc", into: view)
        #expect(box.outcome == .idle)
        #expect(box.phase == .hidden)
    }

    @Test func escapeInTheNoteClosesTheAnswer() async throws {
        let (desk, view) = try make()
        defer { desk.close() }
        let box = desk.controller.prompt
        await answered(desk)
        desk.controller.window.makeFirstResponder(view)
        // Clicking back into the note is not typing: the answer is still there.
        if case .answer = box.outcome {} else { Issue.record("answer should wait") }
        let esc = try key(53, [], "\u{1b}", in: desk)
        #expect(box.noteEscape(esc))
        #expect(box.outcome == .idle)
        #expect(!box.noteEscape(esc), "with nothing showing, Esc is the note's")
    }

    @Test func tabLeavesTheFieldWhenThereIsOneModel() throws {
        let (desk, _) = try make()
        defer { desk.close() }
        let box = desk.controller.prompt
        box.open()
        #expect(box.field.onTab?() == false)
        box.field.keyDown(with: try key(48, [], "\t", in: desk))
        #expect(desk.controller.window.firstResponder !== box.field)
    }

    @Test func insertAndCopyHaveKeys() async throws {
        let (desk, view) = try make()
        defer { desk.close() }
        let box = desk.controller.prompt
        var copied: String?
        var env = try #require(box.env)
        env.copy = { copied = $0 }
        box.install(in: try #require(desk.controller.window.contentView), environment: env)
        await answered(desk)
        let copy = try key(8, [.command, .shift], "c", in: desk)
        #expect(box.field.performKeyEquivalent(with: copy))
        #expect(copied == "STRAY ANSWER")
        let insert = try key(36, .command, "\r", in: desk)
        #expect(box.field.performKeyEquivalent(with: insert))
        #expect(view.string.contains("STRAY ANSWER"))
        #expect(box.outcome == .idle)
        view.undoManager?.undo()
        #expect(!view.string.contains("STRAY ANSWER"))
    }

    @Test func aRepeatedPhraseIsNotCalledANoteChange() {
        let said = PromptBox.sentence(.foundSeveral(change: 0, count: 2))
        #expect(!said.contains("changed while"))
        #expect(said.contains("more than once"))
    }

    @Test func aSelectedPhraseThatRepeatsElsewhereIsToldPlainly() async throws {
        let text = "Larkspur kickoff\nstart Jan 11, two weeks\nreview in two weeks\n"
        let json = #"{"summary":"x","changes":[{"find":"two weeks","replace":"three weeks"}]}"#
        let desk = try Desk(text)
        defer { desk.close() }
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: AskTap(reply: "CHANGE\n" + json)) }
        let view = try desk.overlayView()
        view.setSelectedRange((view.string as NSString).range(of: "start Jan 11, two weeks"))
        let box = desk.controller.prompt
        box.open()
        box.words = "three weeks"
        box.field.string = "three weeks"
        box.send()
        await until("done") { !box.isWorking }
        guard case .failed(let message, _) = box.outcome else {
            Issue.record("expected a plain sentence, got \(box.outcome)")
            return
        }
        #expect(message.contains("elsewhere in the note"))
        #expect(!message.contains("changed while"))
        #expect(try desk.file() == text)
        #expect(desk.workspace.agentTurns().turns.isEmpty)
    }
}
