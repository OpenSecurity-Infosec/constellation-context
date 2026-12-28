import AppKit
@testable import ContextApp
@testable import ContextAutomation
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// An AI at the real edit tool, as another program on the same temp vault:
/// what it sends goes through `MCP.respond` and its own `Workspace`.
struct ToolAI: Sendable {
    struct Answer: Sendable {
        var text: String
        var turn: String?
        var failed: Bool
    }

    let api: Automation
    let root: URL

    /// `may` is a level as the settings write it.
    init(_ root: URL, name: String = "claude-code", may: String = "suggests") async throws {
        self.root = root
        let settings = root.appendingPathComponent(".context/test-settings-\(name).json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"ais\": {\"known\": {\"\(name)\": {\"may\": \"\(may)\"}}, \"trustedEditsSaveRightAway\": true}}".utf8).write(to: settings)
        api = Automation(vault: BaseVault(root: root), openLink: { _ in }, indexURL: root.appendingPathComponent(".context/none.sqlite"), levels: AILevels(settingsURL: settings))
        let hello = JSONValue.object(["jsonrpc": .string("2.0"), "id": .integer(0), "method": .string("initialize"),
                                      "params": .object(["clientInfo": .object(["name": .string(name), "version": .string("1")])])])
        _ = await MCP.respond(try JSONEncoder().encode(hello), automation: api)
    }

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Answer {
        let line = JSONValue.object(["jsonrpc": .string("2.0"), "id": .integer(1), "method": .string("tools/call"),
                                     "params": .object(["name": .string(tool), "arguments": .object(arguments)])])
        let message = try #require(await MCP.respond(try JSONEncoder().encode(line), automation: api))
        let result = try #require(JSONDecoder().decode(JSONValue.self, from: message).objectValue?["result"]?.objectValue)
        return Answer(
            text: (result["content"]?.arrayValue ?? []).compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n"),
            turn: result["structuredContent"]?.objectValue?["turn"]?.stringValue, failed: result["isError"]?.boolValue ?? false
        )
    }

    func edit(_ path: String, _ find: String, _ replace: String, why: String? = nil, turn: String? = nil, more: Bool? = nil) async throws -> Answer {
        var change: [String: JSONValue] = ["find": .string(find), "replace": .string(replace)]
        if let why { change["why"] = .string(why) }
        var arguments: [String: JSONValue] = [
            "path": .string(path), "base": .string(NoteVersion.of(try Data(contentsOf: root.appendingPathComponent(path)))), "changes": .array([.object(change)]),
        ]
        if let turn { arguments["turn"] = .string(turn) }
        if let more { arguments["more"] = .bool(more) }
        return try await call("edit", arguments)
    }
}

extension Desk {
    /// As the watcher would tell of it.
    func hear(_ turn: String?) async {
        controller.openNotes.held.hear([".context/turns/\(turn ?? "").json"])
        await settleHeld()
    }

    var path: String { vault.relativePath(of: url) ?? "" }
}

/// An AI writing in the person's page while the person writes too (board 16).
@MainActor
@Suite(.serialized) struct CoworkTests {
    static let page = "# Plan\n\nTwo of these chain together, and the reset link never expires. Say so first.\n\nMy own words: \n\nRetest needs a second account.\n"

    private func chips(_ tv: ContextTextView) -> [HeldChip] { tv.subviews.compactMap { $0 as? HeldChip }.filter { !$0.isHidden } }
    private func flags(_ tv: ContextTextView) -> [HeldFlag] { tv.subviews.compactMap { $0 as? HeldFlag }.filter { !$0.isHidden } }
    private func cards(_ tv: ContextTextView) -> [HeldCard] { tv.subviews.compactMap { $0 as? HeldCard } }
    private func lines(_ tv: ContextTextView) -> [HeldReason] { tv.subviews.compactMap { $0 as? HeldReason } }
    private func row(_ tv: ContextTextView) -> String? { tv.heldPage?.waiting.map(HeldRow.count) }
    /// Where the caret is in the window.
    private func caret(_ tv: ContextTextView) -> NSRect {
        tv.window?.convertFromScreen(tv.firstRect(forCharacterRange: NSRange(location: tv.selectedRange().location, length: 0), actualRange: nil)) ?? .zero
    }

    /// Runs `work` off the main thread and types a letter on each turn of the
    /// run loop until it is done.
    private func typing(_ letters: inout [Character], into tv: ContextTextView, _ desk: Desk, during work: @escaping @Sendable () async throws -> ToolAI.Answer) async throws -> (answer: ToolAI.Answer, typed: String) {
        final class Box { var result: Result<ToolAI.Answer, any Error>? }
        let box = Box()
        Task { @MainActor in
            do { box.result = .success(try await Task.detached(operation: work).value) } catch { box.result = .failure(error) }
        }
        var typed = ""
        while box.result == nil || typed.isEmpty {
            if !letters.isEmpty {
                let letter = String(letters.removeFirst())
                desk.type(letter, into: tv)
                typed += letter
            }
            desk.pump(0.001)
            try? await Task.sleep(for: .milliseconds(1))
        }
        return (try #require(box.result).get(), typed)
    }

    // MARK: - Writing at the same time

    /// The person types in one paragraph while the AI sends edit after edit
    /// for others: every letter arrives, in order, where the caret is, and the
    /// line being typed stays where it is on the screen.
    @Test(arguments: ["suggests", "writes"]) func typingWhileAnAIEdits(may: String) async throws {
        let count = 12
        let above = (0..<count).map { "Line \($0) says word\($0)x here." }.joined(separator: "\n\n"), below = (0..<30).map { "Below \($0)." }.joined(separator: "\n\n")
        let text = "# Plan\n\n" + above + "\n\nMine: \n\nRight behind it.\n\n" + below + "\n"
        let desk = try Desk(text)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root, may: may), path = desk.path
        let at = (text as NSString).range(of: "Mine: ")
        tv.setSelectedRange(NSRange(location: NSMaxRange(at), length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        desk.pump(0.05)
        var letters = Array(String(repeating: "abcdefghijklmnopqrstuvwxyz ", count: 400)), mine = "", turn: String?
        for i in 0..<count {
            let now = turn
            let (answer, typed) = try await typing(&letters, into: tv, desk) { try await ai.edit(path, "word\(i)x", "done\(i)y", turn: now, more: i < count - 1) }
            #expect(!answer.failed, "\(answer.text)")
            turn = answer.turn ?? turn
            mine += typed
            #expect(tv.selectedRange() == NSRange(location: at.location + 6 + mine.utf16.count, length: 0) || may == "writes")
            // What is typed can scroll the page. What the AI sends can't.
            for _ in 0..<3 { desk.pump(0.01) }
            let before = caret(tv)
            if may == "writes" { desk.controller.openNotes.checkFiles() }
            for _ in 0..<3 { desk.pump(0.01) }
            await desk.hear(turn)
            for _ in 0..<3 { desk.pump(0.01) }
            #expect(abs(caret(tv).minY - before.minY) < 1 && abs(caret(tv).minX - before.minX) < 1, "\(i): \(before) \(caret(tv))")
            // And between two of them.
            desk.type("-", into: tv)
            mine += "-"
            if may == "suggests" { #expect(tv.string == text.replacingOccurrences(of: "Mine: ", with: "Mine: " + mine)) }
        }
        desk.controller.openNotes.checkFiles()
        desk.controller.openNotes.save()
        await desk.settleHeld()
        let typedPage = text.replacingOccurrences(of: "Mine: ", with: "Mine: " + mine)
        var done = typedPage
        for i in 0..<count { done = done.replacingOccurrences(of: "word\(i)x", with: "done\(i)y") }
        // No letter lost, none twice.
        #expect(tv.string == (may == "writes" ? done : typedPage))
        let place = (tv.string as NSString).range(of: "Mine: " + mine)
        #expect(tv.selectedRange() == NSRange(location: NSMaxRange(place), length: 0))
        #expect(try desk.file() == tv.string)
        if may == "suggests" {
            #expect(tv.held?.marks.count == count)
            tv.heldPage?.keepTurn()
            await desk.settleHeld()
            #expect(tv.string == done)
            #expect(try desk.file() == done)
            #expect(tv.selectedRange().location == NSMaxRange((done as NSString).range(of: "Mine: " + mine)))
        } else {
            // Undo takes back the AI's words and nothing else.
            tv.heldPage?.undoSaved()
            desk.controller.openNotes.checkFiles()
            await desk.settleHeld()
            #expect(tv.string == typedPage)
            #expect(try desk.file() == typedPage)
        }
    }

    /// Nothing on the page moves while the edits come in: not the scroll
    /// position, not the line with the caret.
    @Test func aLongPageStandsStill() async throws {
        let text = "# Plan\n\n" + (0..<120).map { "Paragraph \($0) with a word\($0)x in it, and enough behind that to go on for a while longer than one line." }.joined(separator: "\n\n") + "\n"
        let desk = try Desk(text)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), path = desk.path
        let place = NSMaxRange((text as NSString).range(of: "word60x in"))
        tv.setSelectedRange(NSRange(location: place, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        for _ in 0..<5 { desk.pump(0.02) }
        desk.type("mine", into: tv)
        desk.pump(0.05)
        let before = caret(tv)
        var turn: String?
        for i in [2, 30, 57, 58, 59, 61, 62, 119] {
            let answer = try await ai.edit(path, "word\(i)x", "a good deal more than there was \(i)", why: i % 2 == 0 ? "Because of \(i)" : nil, turn: turn, more: true)
            #expect(!answer.failed, "\(answer.text)")
            turn = answer.turn ?? turn
            await desk.hear(turn)
            for _ in 0..<3 { desk.pump(0.02) }
            #expect(abs(caret(tv).minY - before.minY) < 1 && abs(caret(tv).minX - before.minX) < 1, "\(i): \(caret(tv)) \(before)")
        }
        #expect(tv.selectedRange() == NSRange(location: place + 4, length: 0))
        #expect(tv.held?.marks.count == 8)
    }

    /// Both change the same words: the person's stay.
    @Test func theSameWordsAreThePersons() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true)
        _ = try await ai.edit(desk.path, "a second account", "two accounts", turn: first.turn, more: true)
        await desk.hear(first.turn)
        #expect(chips(tv).count == 2)
        // In the words the AI would change.
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "never expires").location + 5, length: 0))
        desk.type(" ever", into: tv)
        await desk.settleHeld()
        let mine = Self.page.replacingOccurrences(of: "never expires", with: "never ever expires")
        #expect(tv.string == mine)
        #expect(tv.held?.marks.map(\.new) == ["two accounts"] && tv.heldPage?.waiting?.changes == 1)
        desk.controller.openNotes.save()
        // Asked for again by the words that were there, it is refused.
        #expect(try await ai.edit(desk.path, "never expires", "is good for a week", turn: first.turn).failed)
        tv.heldPage?.keepTurn()
        await desk.settleHeld()
        #expect(tv.string == mine.replacingOccurrences(of: "a second account", with: "two accounts"))
        #expect(try desk.file() == tv.string)
    }

    /// A trusted AI's edit meets words typed and not saved yet.
    @Test func aSavedEditOnWordsBeingTypedLeavesThePersons() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root, may: "writes")
        tv.setSelectedRange(NSRange(location: NSMaxRange((tv.string as NSString).range(of: "never expires")), length: 0))
        desk.type(" at all", into: tv)
        let caret = tv.selectedRange()
        let answer = try await ai.edit(desk.path, "never expires.", "works for days.")
        desk.controller.openNotes.checkFiles()
        await desk.hear(answer.turn)
        #expect(tv.string.contains("never expires at all."))
        #expect(!tv.string.contains("works for days"))
        #expect(tv.selectedRange() == caret)
        desk.controller.openNotes.save()
        #expect(try desk.file().contains("never expires at all."))
    }

    /// Undo in the row, with words typed since around and between the AI's.
    @Test func undoTakesOnlyTheAIsWords() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(desk.path, "the reset link never expires", "a stolen reset link works for days", more: true)
        _ = try await ai.edit(desk.path, "second account.", "second account. Ada can lend theirs.", turn: first.turn)
        await desk.hear(first.turn)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "My own words: ").upperBound, length: 0))
        desk.type("here", into: tv)
        tv.heldPage?.undoTurn()
        await desk.settleHeld()
        #expect(tv.held == nil && tv.heldPage?.waiting == nil)
        #expect(tv.string == Self.page.replacingOccurrences(of: "words: ", with: "words: here"))
        desk.controller.openNotes.save()
        #expect(try desk.file() == tv.string)
        // ⌘Z is still the person's own step.
        tv.undo(nil)
        #expect(tv.string == Self.page)
    }

    // MARK: - Still writing, and Stop

    @Test func theBarSaysItIsStillWritingAndStopTellsTheAI() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true)
        await desk.hear(first.turn)
        #expect(row(tv) == "1 change, still writing")
        #expect(page.waiting?.agent == "Claude Code")
        _ = try await ai.edit(desk.path, "second account.", "second account. Ada can lend theirs.", turn: first.turn, more: true)
        await desk.hear(first.turn)
        #expect(row(tv) == "2 changes, still writing")
        // Its name is at the newest change only, and so is its caret.
        #expect(chips(tv).filter(\.isAtCaret).map(\.mark.new) == [" Ada can lend theirs."])
        #expect(flags(tv).count == 1)

        page.stop()
        #expect(row(tv) == "2 changes")
        await desk.settleHeld()
        #expect(row(tv) == "2 changes" && chips(tv).filter(\.isAtCaret).isEmpty)
        let refused = try await ai.edit(desk.path, "Say so first.", "Say so last.", turn: first.turn, more: true)
        #expect(refused.failed && refused.text.contains("pressed Stop"))
        await desk.hear(first.turn)
        #expect(row(tv) == "2 changes" && tv.string == Self.page)
        // What it sent before is there to keep.
        page.keepTurn()
        await desk.settleHeld()
        #expect(tv.string.contains("reset link works for days.") && tv.string.contains("Ada can lend theirs."))
        #expect(page.waiting == nil)
        // Another AI's turn isn't stopped by that.
        let other = try await ToolAI(desk.vault.root, name: "codex")
        let others = try await other.edit(desk.path, "Say so first.", "Say so last.", more: true)
        #expect(!others.failed, "\(others.text)")
    }

    @Test func theLastEditEndsIt() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true)
        _ = try await ai.edit(desk.path, "Say so first.", "Say so last.", turn: first.turn)
        await desk.hear(first.turn)
        #expect(row(tv) == "2 changes")
        // An AI that never says whether more follows is never said to be writing.
        let other = try await ToolAI(desk.vault.root, name: "codex").edit(desk.path, "second", "third")
        await desk.hear(other.turn)
        #expect(tv.heldPage?.waiting?.isWriting == false)
    }

    /// An AI that died writes nothing more, and the page finds out by itself.
    @Test func anAIThatDiedIsNotStillWriting() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true)
        await desk.hear(first.turn)
        #expect(row(tv) == "1 change, still writing")
        desk.time.pass(TurnProgress.quiet - 30)
        await desk.settleHeld()
        #expect(row(tv) == "1 change, still writing")
        desk.time.pass(40)
        await desk.settleHeld()
        #expect(row(tv) == "1 change")
        #expect(chips(tv).filter(\.isAtCaret).isEmpty)
        // Still there to keep, and gone after that.
        tv.heldPage?.keepTurn()
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting == nil)
    }

    /// All kept while it goes on: Stop has to be there still.
    @Test func stopIsThereWithNothingWaiting() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true)
        await desk.hear(first.turn)
        page.keepTurn()
        await desk.settleHeld()
        #expect(row(tv) == "Still writing")
        page.stop()
        await desk.settleHeld()
        #expect(page.waiting == nil && page.said == nil)
        #expect(try await ai.edit(desk.path, "Say so first.", "Say so last.", turn: first.turn).failed)

        // Saved at once: the row that says so has the Stop.
        let trusted = try await ToolAI(desk.vault.root, name: "codex", may: "writes"), saved = try await trusted.edit(desk.path, "second", "third", more: true)
        desk.controller.openNotes.checkFiles()
        await desk.hear(saved.turn)
        #expect(page.savedBy != nil && page.savedIsWriting && page.waiting == nil)
        page.stop()
        await desk.settleHeld()
        #expect(!page.savedIsWriting && page.waiting == nil)
        #expect(try await trusted.edit(desk.path, "Say so first.", "Say so last.", turn: saved.turn).failed)
    }

    /// A change of another AI that waits here, for days maybe, doesn't take
    /// the Stop away from the one that is writing.
    @Test func stopIsThereWhileAnotherAIsChangeWaits() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), page = try #require(tv.heldPage)
        let helper = try await ToolAI(desk.vault.root, name: "helper"), trusted = try await ToolAI(desk.vault.root, may: "writes")
        let old = try await helper.edit(desk.path, "second", "third")
        await desk.hear(old.turn)
        let saved = try await trusted.edit(desk.path, "never expires", "works for days", more: true)
        desk.controller.openNotes.checkFiles()
        await desk.hear(saved.turn)
        #expect(page.waiting == .init(agent: "helper", changes: 1, notes: 1))
        #expect(page.savedBy == "Claude Code" && page.savedIsWriting && page.writers.isEmpty)
        // The pill about what it saved is there for a moment only.
        desk.time.pass(HeldPage.savedTime + 1)
        await desk.settleHeld()
        #expect(page.savedBy == nil && page.waiting?.agent == "helper")
        #expect(page.writers.map(\.agent) == ["Claude Code"] && page.rows == 2)
        page.stop(page.writers.first?.id)
        await desk.settleHeld()
        #expect(page.writers.isEmpty && page.waiting == .init(agent: "helper", changes: 1, notes: 1))
        let refused = try await trusted.edit(desk.path, "Say so first.", "Say so last.", turn: saved.turn)
        #expect(refused.failed && refused.text.contains("pressed Stop"))

        // The same on the pill that says it saved something.
        let again = try await trusted.edit(desk.path, "Say so first.", "Say so last.", more: true)
        desk.controller.openNotes.checkFiles()
        await desk.hear(again.turn)
        #expect(page.savedIsWriting && page.waiting?.agent == "helper")
        page.stopSaved()
        await desk.settleHeld()
        #expect(!page.savedIsWriting && page.writers.isEmpty)
        #expect(try await trusted.edit(desk.path, "My own", "Our own", turn: again.turn).failed)
    }

    /// The same with an older piece of work of the AI itself.
    @Test func stopIsThereWhileItsOlderChangeWaits() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let old = try await ai.edit(desk.path, "second", "third")
        let now = try await ai.edit(desk.path, "never expires", "works for days", more: true)
        await desk.hear(now.turn)
        #expect(old.turn != now.turn && row(tv) == "1 change, still writing" && page.writers.isEmpty)
        page.keepTurn()
        await desk.settleHeld()
        // One row for one AI.
        #expect(row(tv) == "1 change, still writing" && page.writers.isEmpty)
        page.stop()
        await desk.settleHeld()
        #expect(page.writers.isEmpty && row(tv) == "1 change")
        #expect(try await ai.edit(desk.path, "Say so first.", "Say so last.", turn: now.turn).failed)
    }

    /// Each edit may be a turn of its own. The AI is one all the same.
    @Test func anAIHasOnePillAndOneStop() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), page = try #require(tv.heldPage)
        let ai = try await ToolAI(desk.vault.root, may: "writes"), other = try await ToolAI(desk.vault.root, name: "codex", may: "writes")
        var turns: [String?] = []
        for (find, replace) in [("chain", "go"), ("never", "seldom"), ("second", "third"), ("words", "lines")] {
            turns.append(try await ai.edit(desk.path, find, replace, more: true).turn)
        }
        let others = try await other.edit(desk.path, "Retest", "A retest", more: true)
        desk.controller.openNotes.checkFiles()
        await desk.hear(turns.last ?? nil)
        #expect(Set(turns).count == 4 && page.rows == 2)
        desk.time.pass(HeldPage.savedTime + 1)
        await desk.settleHeld()
        #expect(page.writers.count == 1 && page.rows == 2 && row(tv) == "Still writing")
        page.stop("Claude Code")
        await desk.settleHeld()
        #expect(page.rows == 1)
        for turn in turns { #expect(try await ai.edit(desk.path, "Say so first.", "Say so last.", turn: turn).failed) }
        #expect(try await !other.edit(desk.path, "Say so first.", "Say so last.", turn: others.turn).failed)
    }

    /// The suggestion ⌘Z brings back stays when the person writes on, and
    /// ⇧⌘Z keeps it again.
    @Test func aKeepTakenBackHoldsWhileTyping() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let kept = Self.page.replacingOccurrences(of: "never expires", with: "works for days")
        let first = try await ai.edit(desk.path, "never expires", "works for days"), id = try #require(first.turn)
        func state() throws -> AgentChange.State? { try desk.workspace.agentTurn(id)?.changes.first?.state }
        await desk.hear(id)
        page.keepTurn()
        await desk.settleHeld()
        desk.type("mine", into: tv)
        #expect(tv.string == kept + "mine")
        tv.undo(nil)
        tv.undo(nil)
        await desk.settleHeld()
        #expect(tv.string == Self.page && tv.held?.marks.count == 1)
        // Both again, one by one.
        tv.redo(nil)
        #expect(try tv.string == kept && desk.file() == kept && state() == .kept)
        tv.redo(nil)
        #expect(tv.string == kept + "mine")
        tv.undo(nil)
        tv.undo(nil)
        await desk.settleHeld()
        #expect(try tv.string == Self.page && state() == .waiting)

        desk.type("x", into: tv)
        desk.controller.openNotes.save()
        await desk.hear(id)
        #expect(try tv.held?.marks.count == 1 && state() == .waiting)
        page.keepTurn()
        await desk.settleHeld()
        #expect(tv.string == kept + "x")
        #expect(try desk.file() == tv.string)
    }

    /// Another program saved the note, and nobody has told of it when ⇧⌘Z is
    /// pressed. What was typed goes back to its own place.
    @Test(arguments: [false, true]) func aKeepDoneAgainAfterAnUnseenSave(vim: Bool) async throws {
        VimSwitch.isOn = vim
        defer { VimSwitch.isOn = false }
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        func longer(_ text: String) -> String { text.replacingOccurrences(of: "# Plan\n", with: "# Plan\n\nA line from another program.\n") }
        let kept = Self.page.replacingOccurrences(of: "never expires", with: "works for days")
        let first = try await ai.edit(desk.path, "never expires", "works for days"), id = try #require(first.turn)
        await desk.hear(id)
        page.keepTurn()
        await desk.settleHeld()
        tv.insertText("mine", replacementRange: NSRange(location: (tv.string as NSString).range(of: "words: ").upperBound, length: 0))
        let typed = tv.string
        tv.undo(nil)
        tv.undo(nil)
        await desk.settleHeld()
        #expect(tv.string == Self.page)
        try desk.saveOutside(longer(Self.page))
        tv.redo(nil)
        #expect(try tv.string == longer(kept) && desk.file() == longer(kept))
        #expect(try desk.workspace.agentTurn(id)?.changes.first?.state == .kept)
        tv.redo(nil)
        #expect(tv.string == longer(typed) && tv.undoManager?.canRedo == false)
        tv.undo(nil)
        tv.undo(nil)
        #expect(tv.string == longer(Self.page))
    }

    /// The same when the words are gone from the note.
    @Test func aKeepIsNotDoneAgainInANoteThatGotShort() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let first = try await ai.edit(desk.path, "never expires", "works for days")
        await desk.hear(first.turn)
        page.keepTurn()
        await desk.settleHeld()
        tv.insertText("mine", replacementRange: NSRange(location: (tv.string as NSString).length, length: 0))
        tv.undo(nil)
        tv.undo(nil)
        await desk.settleHeld()
        let short = "# Plan\n\nShort.\n"
        try desk.saveOutside(short)
        tv.redo(nil)
        #expect(try tv.string == short && desk.file() == short)
        // What was typed was no part of it.
        while tv.undoManager?.canRedo == true { tv.redo(nil) }
        #expect(tv.string.replacingOccurrences(of: "mine", with: "") == short)
    }

    /// Kept in one window and taken back in the other: the change waits again,
    /// also when the person writes on there.
    @Test func aKeepTakenBackInTheOtherWindow() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let a = try desk.overlayView(), b = try desk.libraryView(), page = try #require(a.heldPage), ai = try await ToolAI(desk.vault.root)
        let kept = Self.page.replacingOccurrences(of: "never expires", with: "works for days")
        let first = try await ai.edit(desk.path, "never expires", "works for days"), id = try #require(first.turn)
        func state() throws -> AgentChange.State? { try desk.workspace.agentTurn(id)?.changes.first?.state }
        await desk.hear(id)
        page.keepTurn()
        await desk.settleHeld()
        #expect(b.string == kept)
        b.undo(nil)
        #expect(b.string == Self.page)
        b.insertText("x", replacementRange: NSRange(location: (b.string as NSString).length, length: 0))
        desk.controller.openNotes.save()
        await desk.hear(id)
        #expect(try state() == .waiting && a.string == Self.page + "x")
        #expect(a.held?.marks.count == 1 && b.held?.marks.count == 1)
        // The same when it was ⇧⌘Z that kept it.
        page.keepTurn()
        await desk.settleHeld()
        a.undo(nil)
        a.redo(nil)
        await desk.settleHeld()
        #expect(try state() == .kept && a.string == kept + "x" && b.string == kept + "x")
        b.undo(nil)
        await desk.settleHeld()
        #expect(try state() == .waiting && a.string == Self.page + "x" && desk.file() == Self.page + "x")
    }

    /// Thrown away after ⌘Z, it stays away. What was typed after it doesn't.
    @Test func aKeepThatWasThrownAwayIsNotDoneAgain() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), page = try #require(tv.heldPage), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(desk.path, "never expires", "is good for days"), id = try #require(first.turn)
        await desk.hear(id)
        page.keepTurn()
        await desk.settleHeld()
        desk.type("mine", into: tv)
        tv.undo(nil)
        tv.undo(nil)
        await desk.settleHeld()
        page.undoTurn()
        await desk.settleHeld()
        tv.redo(nil)
        #expect(tv.string == Self.page)
        #expect(try desk.workspace.agentTurn(id)?.changes.first?.state == .dropped)
        tv.redo(nil)
        #expect(tv.string == Self.page + "mine" && tv.undoManager?.canRedo == false)
        tv.undo(nil)
        #expect(tv.string == Self.page)
    }

    /// Two kept one by one, ⌘Z, and then Stop.
    @Test func stopAfterTheNewestKeepIsTakenBack() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true), id = try #require(first.turn)
        _ = try await ai.edit(desk.path, "second", "third", turn: id, more: true)
        await desk.hear(id)
        for change in [0, 1] {
            page.keep(HeldKey(turn: id, change: change))
            await desk.settleHeld()
        }
        tv.undo(nil)
        await desk.settleHeld()
        #expect(row(tv) == "1 change, still writing")
        page.stop()
        await desk.settleHeld()
        #expect(row(tv) == "1 change" && desk.workspace.agentTurns().damaged.isEmpty)
        tv.undo(nil)
        await desk.settleHeld()
        #expect(row(tv) == "2 changes" && tv.string == Self.page)
    }

    /// Nothing of it is on this page any more: then it isn't counted as a note
    /// with changes, and nothing is kept that isn't in sight.
    @Test func whatWaitsElsewhereIsSaidToBeThere() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "Other\n\none and two\n")) else { return }
        desk.workspace.store(for: .scratch).flush()
        let url = try #require(desk.workspace.store(for: .scratch).file(id: id)?.url), other = try #require(desk.vault.relativePath(of: url))
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true)
        for (find, replace) in [("one", "four"), ("two", "five")] { _ = try await ai.edit(other, find, replace, turn: first.turn, more: true) }
        await desk.hear(first.turn)
        #expect(row(tv) == "3 changes in 2 notes, still writing")
        page.undo(HeldKey(turn: try #require(first.turn), change: 0))
        await desk.settleHeld()
        #expect(row(tv) == "2 changes in another note, still writing" && page.waiting?.isElsewhere == true)
        page.keepTurn()
        await desk.settleHeld()
        #expect(try String(contentsOf: url, encoding: .utf8) == "Other\n\none and two\n")
        var shown: String?
        desk.controller.openNotes.held.showHistory = { shown = $0 }
        page.showElsewhere()
        #expect(shown == first.turn)
    }

    /// Typing in a long note doesn't look for the name's place with each key.
    @Test func aNameIsNotLookedForWithEachKey() async throws {
        let text = "# Plan\n\n" + (0..<200).map { "Paragraph \($0) with a word\($0)x in it." }.joined(separator: "\n\n") + "\n"
        let desk = try Desk(text)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        tv.window?.setContentSize(NSSize(width: 1000, height: 600))
        tv.setSelectedRange(NSRange(location: (text as NSString).range(of: "Paragraph 1 with").location, length: 0))
        let answer = try await ai.edit(desk.path, "word5x", "done", more: true)
        await desk.hear(answer.turn)
        for _ in 0..<5 { desk.pump(0.02) }
        #expect(flags(tv).count == 1)
        let held = try #require(tv.held), before = held.looks, place = try #require(flags(tv).first).frame
        for _ in 0..<20 {
            desk.type("a", into: tv)
            desk.pump(0.005)
        }
        #expect(held.looks == before && flags(tv).first?.frame == place)
        // Words that come to stand there send the name away.
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "word5x").location - 17, length: 0))
        for _ in 0..<2 { tv.moveUp(nil) }
        #expect((tv.string as NSString).substring(with: (tv.string as NSString).lineRange(for: tv.selectedRange())).hasPrefix("Paragraph 4"))
        tv.moveDown(nil)
        desk.type(String(repeating: "words all the way ", count: 5), into: tv)
        for _ in 0..<5 { desk.pump(0.02) }
        #expect(held.looks > before)
        #expect(!flags(tv).contains { $0.frame.intersects(tv.convert(tv.window?.convertFromScreen(tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil)) ?? .zero, from: nil).insetBy(dx: -20, dy: 6)) })
    }

    /// Which size a pill has is worked out from its words, so it has to be right.
    @Test func thePillHasRoomForItsWords() {
        let all = ["Stop", "Undo", "Keep"], words = "3 changes, still writing"
        #expect(HeldRow.need(words, all, isSmall: false) <= 488)
        #expect(HeldRow.need(words, all, isSmall: true) > 380 - 24 - 32 && HeldRow.need("3 changes", all, isSmall: true) <= 380 - 24 - 32)
        #expect(HeldRow.need("12 changes in another note, still writing", ["Stop", "Show"], isSmall: false) <= 488)
    }

    // MARK: - Why

    /// The line is there when the AI sent a reason, and never otherwise.
    @Test func theReasonOnlyWhenThereIsOne() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), window = try #require(tv.window), ai = try await ToolAI(desk.vault.root)
        window.setContentSize(NSSize(width: 1180, height: 700))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let first = try await ai.edit(desk.path, "never expires", "works for days")
        _ = try await ai.edit(desk.path, "Say so first.", "Say so last.", why: "   ", turn: first.turn)
        await desk.hear(first.turn)
        desk.pump(0.05)
        #expect(chips(tv).count == 2)
        #expect(cards(tv).isEmpty && lines(tv).isEmpty)

        _ = try await ai.edit(desk.path, "second", "third", why: "Two are taken.", turn: first.turn)
        await desk.hear(first.turn)
        desk.pump(0.05)
        #expect(cards(tv).map(\.why) == ["Two are taken."] && lines(tv).isEmpty)
        let card = try #require(cards(tv).first), chip = try #require(chips(tv).first { $0.mark.new.contains("third") })
        #expect(card.frame.minX > tv.textContainerOrigin.x + (tv.textContainer?.size.width ?? 0) && card.frame.maxX <= tv.bounds.maxX)
        #expect(card.frame.minY < chip.frame.maxY && card.frame.maxY > chip.frame.minY)

        // No margin: the same on a line below, with room for it.
        for width in [700.0, 420] {
            window.setContentSize(NSSize(width: width, height: 700))
            #expect(await waitInTurns("a line", pump: { desk.pump(0.02) }) { lines(tv).count == 1 && cards(tv).isEmpty }, "\(width)")
            for _ in 0..<5 { desk.pump(0.02) }
            let line = try #require(lines(tv).first), chip = try #require(chips(tv).first { $0.mark.new.contains("third") })
            #expect(line.why == "Two are taken." && line.frame.minY >= chip.frame.maxY - 3)
            HeldEditsTests().expectRoom(tv, "\(width)")
        }
        window.setContentSize(NSSize(width: 1180, height: 700))
        #expect(await waitInTurns("a card", pump: { desk.pump(0.02) }) { lines(tv).isEmpty && cards(tv).count == 1 })
        // It goes with its change.
        tv.heldPage?.keepTurn()
        await desk.settleHeld()
        #expect(cards(tv).isEmpty && lines(tv).isEmpty && flags(tv).isEmpty)
        #expect(!tv.string.contains("Two are taken"))
        let file = try desk.file()
        #expect(!file.contains("Two are taken"))
    }

    /// Two reasons near each other don't cover each other.
    @Test func reasonsMakeRoomForEachOther() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        tv.window?.setContentSize(NSSize(width: 1180, height: 700))
        var turn: String?
        for (find, replace) in [("chain", "go"), ("never expires", "works for days"), ("Say so first", "Say so last"), ("second", "third")] {
            turn = try await ai.edit(desk.path, find, replace, why: "A reason for \(find) that takes more than one line of a card.", turn: turn).turn ?? turn
        }
        await desk.hear(turn)
        desk.pump(0.05)
        let frames = cards(tv).map(\.frame).sorted { $0.minY < $1.minY }
        #expect(frames.count == 4)
        let gaps = zip(frames, frames.dropFirst()).map { $1.minY - $0.maxY }
        #expect((gaps.min() ?? -1) >= 0)
    }

    // MARK: - Names

    @Test func aNameCoversNoWords() async throws {
        let text = "# Plan\n" + (0..<8).map { "Line \($0) goes all the way to the right edge of the page with word\($0)x and some more words behind it so that the line above is full, and then on." }.joined(separator: " ") + "\n"
        let desk = try Desk(text)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        var turn: String?
        for i in [1, 5, 3] {
            turn = try await ai.edit(desk.path, "word\(i)x", "done\(i)", turn: turn, more: true).turn ?? turn
            await desk.hear(turn)
            for _ in 0..<5 { desk.pump(0.02) }
            #expect(chips(tv).filter(\.isAtCaret).map(\.mark.new) == ["done\(i)"])
            // In the middle of a full paragraph there is no room above, so the
            // name is in the line, at the newest change.
            #expect(chips(tv).first { $0.isAtCaret }?.hasNameInLine == true && flags(tv).isEmpty)
            HeldEditsTests().expectRoom(tv, "\(i)")
        }
        #expect(tv.string == text)
    }

    /// A name in the line goes on to the next change, but for the line the
    /// person is writing in, behind it.
    @Test func aNameLeavesTheLineItIsIn() {
        let line = NSRange(location: 10, length: 50), old = NSRange(location: 30, length: 5)
        #expect(!EditorHeld.isBeingWritten(old, caret: nil, line: nil))
        #expect(!EditorHeld.isBeingWritten(old, caret: 10, line: line))
        #expect(EditorHeld.isBeingWritten(old, caret: 30, line: line) && EditorHeld.isBeingWritten(old, caret: 45, line: line))
        #expect(!EditorHeld.isBeingWritten(old, caret: 80, line: NSRange(location: 60, length: 30)))
    }

    /// An AI's save is the record first and the note a moment later. A look at
    /// the turns between the two must not cost the page its "changed this note".
    @Test func aSaveSeenHalfwayIsStillSaid() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root, may: "writes"), before = try Data(contentsOf: desk.url)
        await desk.hear(nil)
        let first = try await ai.edit(desk.path, "never expires", "works for days", more: true), after = try Data(contentsOf: desk.url)
        #expect(!first.failed, "\(first.text)")
        // As it is on disk in the middle: the AI has the lock, and the note is still the old one.
        let lock = open(desk.vault.state.appendingPathComponent("turns/.lock").path, O_RDWR)
        defer { close(lock) }
        #expect(flock(lock, LOCK_EX | LOCK_NB) == 0)
        try before.write(to: desk.url, options: .atomic)
        desk.controller.openNotes.held.hear([".context/turns"])
        // Time enough for a look that doesn't wait.
        for _ in 0..<100 where desk.controller.openNotes.held.isReading { try await Task.sleep(for: .milliseconds(5)) }
        try after.write(to: desk.url, options: .atomic)
        #expect(flock(lock, LOCK_UN) == 0)
        await desk.hear(first.turn)
        #expect(tv.heldPage?.savedBy == "Claude Code" && tv.heldPage?.savedIsWriting == true)
    }

    // MARK: - Two AIs, private notes

    @Test func twoAIsHaveTheirOwnNamesAndColors() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), one = try await ToolAI(desk.vault.root), two = try await ToolAI(desk.vault.root, name: "helper")
        let first = try await one.edit(desk.path, "never expires", "works for days", more: true), second = try await two.edit(desk.path, "second", "third", more: true)
        await desk.hear(first.turn)
        await desk.hear(second.turn)
        #expect(Set(chips(tv).map(\.mark.agent)) == ["Claude Code", "helper"])
        #expect(HeldAgent.token("Claude Code") == .warn && HeldAgent.token("helper") != .warn)
        #expect(chips(tv).filter(\.isAtCaret).count == 2)
        // Stop is for the one the row is about.
        let agent = try #require(tv.heldPage?.waiting?.agent)
        tv.heldPage?.stop()
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting?.agent != agent && tv.heldPage?.waiting?.isWriting == true)
        let answers = [try await one.edit(desk.path, "Say", "Tell", turn: first.turn), try await two.edit(desk.path, "Say", "Tell", turn: second.turn)]
        #expect(answers.map(\.failed) == (agent == "helper" ? [false, true] : [true, false]))
    }

    /// A note turned private in the middle shows nothing of an AI any more.
    @Test func aPrivateNoteShowsNothing() async throws {
        let desk = try Desk(Self.page)
        defer { desk.close() }
        let tv = try desk.overlayView(), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(desk.path, "never expires", "works for days", why: "Because", more: true)
        await desk.hear(first.turn)
        #expect(chips(tv).count == 1)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        desk.type("#private", into: tv)
        desk.controller.openNotes.save()
        await desk.hear(first.turn)
        #expect(chips(tv).isEmpty && cards(tv).isEmpty && flags(tv).isEmpty)
        #expect(tv.heldPage?.waiting == nil && tv.heldPage?.savedBy == nil)
    }
}

/// The project of board 16, with findings an AI may edit.
@MainActor
final class CoworkTableDesk {
    let table: TableDesk
    var desk: Desk { table.search.desk }
    static let findings = "Projects/Larkspur/docs"
    static let page = TableDesk.page + "\nRetest needs a second account.\n"
    static let vpn = findings + "/VPN portal shows its version.md"

    init() throws {
        table = try TableDesk(Self.page)
        for (index, finding) in TableDesk.findings.dropLast().enumerated() {
            try table.search.write("\(Self.findings)/\(finding.0).md", "---\nnumber: \(index + 1)\nseverity: \(finding.1)\nstatus: \(finding.2)\n---\n# \(finding.0)\n\nSteps\n")
        }
        try table.search.write("Findings/Findings.base", TableDesk.base.replacingOccurrences(of: "inFolder(\"Findings\")", with: "inFolder(\"\(Self.findings)\")").replacingOccurrences(of: "      - owner\n", with: ""))
    }
}

@MainActor
@Suite(.serialized) struct CoworkTableTests {
    private func cards(_ tv: ContextTextView) -> [HeldCard] { tv.subviews.compactMap { $0 as? HeldCard } }

    @Test func aChangeToARowShowsInItsCell() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), part = try cowork.table.part(tv), model = try await cowork.table.table(tv)
        tv.window?.setContentSize(NSSize(width: 1180, height: 760))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let ai = try await ToolAI(desk.vault.root), before = try cowork.table.read(CoworkTableDesk.vpn)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", why: "That build has a known hole now, so this moves up.", more: true)
        #expect(!first.failed, "\(first.text)")
        // Nothing of the page itself: then it has nothing to say either.
        await desk.hear(first.turn)
        #expect(model.held.count == 1)
        _ = try await ai.edit(TableDesk.note, "a second account.", "a second account. Ada can lend theirs.", turn: first.turn, more: true)
        await desk.hear(first.turn)
        let cell = NoteTableModel.Cell(path: CoworkTableDesk.vpn, column: "severity")
        #expect(model.held[cell]?.new == ["High"] && model.held[cell]?.agent == "Claude Code" && model.held.count == 1)
        // The table has it on this page, so it is no other note.
        #expect(tv.heldPage?.waiting.map(HeldRow.count) == "2 changes, still writing")
        #expect(await cowork.table.search.eventually { desk.pump(0.01); return cards(tv).count == 1 })
        let metrics = NoteTableMetrics(scale: ContextSettings.shared.fontSize / CanvasTypography.referenceSize, width: tv.textContainer?.size.width ?? 0)
        let place = metrics.frame(of: cell, in: model), frame = try #require(place), host = try #require(part.tables.first?.host)
        #expect(abs((cards(tv).first?.frame.midY ?? 0) - host.frame.minY - frame.midY) < 2)
        #expect(tv.string == CoworkTableDesk.page)
        #expect(try cowork.table.read(CoworkTableDesk.vpn) == before)

        // Without a margin the reason is below its row, and the table has the room.
        let height = host.frame.height
        tv.window?.setContentSize(NSSize(width: 760, height: 760))
        #expect(await cowork.table.search.eventually { desk.pump(0.01); return cards(tv).isEmpty && host.frame.height > height + 10 })

        // Undo in the row of the table is that change only.
        model.decide?(try #require(model.held[cell]?.key), false)
        await desk.settleHeld()
        #expect(model.held.isEmpty && tv.heldPage?.waiting?.changes == 1)
        #expect(try cowork.table.read(CoworkTableDesk.vpn) == before)
    }

    @Test func keepWritesTheRowAndTheCellDoesNotJumpBack() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High")
        _ = try await ai.edit(TableDesk.note, "a second account.", "a third account.", turn: first.turn)
        await desk.hear(first.turn)
        let cell = NoteTableModel.Cell(path: CoworkTableDesk.vpn, column: "severity")
        #expect(model.held[cell] != nil)
        tv.heldPage?.keepTurn()
        #expect(model.held.isEmpty && model.rows.first { $0.path == cell.path }?.values["severity"] == ["High"])
        await desk.settleHeld()
        #expect(try cowork.table.read(CoworkTableDesk.vpn).contains("severity: High"))
        #expect(tv.string.contains("a third account."))
        #expect(tv.heldPage?.waiting == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.rows.first { $0.path == cell.path }?.values["severity"] == ["High"])
    }

    /// The person changes the same cell: theirs stays, and the AI's goes.
    @Test func thePersonsCellStays() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", more: true)
        await desk.hear(first.turn)
        let cell = NoteTableModel.Cell(path: CoworkTableDesk.vpn, column: "severity")
        #expect(model.set("Low", cell))
        await desk.hear(first.turn)
        #expect(model.held.isEmpty)
        #expect(try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", turn: first.turn).failed)
        #expect(try cowork.table.read(CoworkTableDesk.vpn).contains("severity: Low"))
        _ = tv
    }

    /// A change that also does something the table can't show counts as one in
    /// another note.
    @Test func wordsBesideThePropertiesAreSaidToBeElsewhere() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium\nstatus: Open\n---\n# VPN portal shows its version\n\nSteps", "severity: High\nstatus: Open\n---\n# VPN portal shows its version\n\nMore steps")
        #expect(!first.failed, "\(first.text)")
        _ = try await ai.edit(TableDesk.note, "a second account.", "a third account.", turn: first.turn)
        await desk.hear(first.turn)
        #expect(model.held.count == 1)
        #expect(tv.heldPage?.waiting.map(HeldRow.count) == "2 changes in 2 notes")
        #expect(model.heldPartly == Set(model.held.values.map(\.key)))
    }

    /// Alone it is no less there: the bar leads to it, and nothing on this page
    /// keeps the words that don't show here.
    @Test func aChangeShownInPartIsNotKeptFromHere() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root), before = try cowork.table.read(CoworkTableDesk.vpn)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium\nstatus: Open\n---\n# VPN portal shows its version\n\nSteps", "severity: High\nstatus: Open\n---\n# VPN portal shows its version\n\nMore steps", more: true)
        await desk.hear(first.turn)
        #expect(model.held.count == 1 && model.heldPartly.count == 1)
        #expect(tv.heldPage?.waiting.map(HeldRow.count) == "1 change in another note, still writing")
        tv.heldPage?.keepTurn()
        await desk.settleHeld()
        #expect(try cowork.table.read(CoworkTableDesk.vpn) == before && model.held.count == 1)
    }

    /// The AI goes on to the next row after the person kept this one.
    @Test func stopIsThereAfterACellIsKept() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", more: true)
        await desk.hear(first.turn)
        #expect(tv.heldPage?.waiting.map(HeldRow.count) == "1 change, still writing")
        model.decide?(try #require(model.held.values.first?.key), true)
        await desk.settleHeld()
        #expect(tv.heldPage?.waiting.map(HeldRow.count) == "Still writing")
        tv.heldPage?.stop()
        await desk.settleHeld()
        #expect(tv.heldPage?.rows == 0)
        #expect(try await ai.edit(CoworkTableDesk.vpn, "status: Open", "status: Fixed", turn: first.turn).failed)
    }

    /// Also on a page that was opened after the cell was kept.
    @Test func stopIsThereOnAPageOpenedAgain() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root), page = try #require(tv.heldPage)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", more: true)
        await desk.hear(first.turn)
        model.decide?(try #require(model.held.values.first?.key), true)
        await desk.settleHeld()
        #expect(page.waiting.map(HeldRow.count) == "Still writing")
        page.noteChanged()
        #expect(page.rows == 0)
        await desk.settleHeld()
        #expect(page.waiting.map(HeldRow.count) == "Still writing")
        page.stop()
        await desk.settleHeld()
        #expect(page.rows == 0)
        #expect(try await ai.edit(CoworkTableDesk.vpn, "status: Open", "status: Fixed", turn: first.turn).failed)
    }

    /// Saved at once in a row: the page says who did it, with Undo and Stop.
    @Test func aSaveInARowIsSaid() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), ai = try await ToolAI(desk.vault.root, may: "writes"), page = try #require(tv.heldPage), before = try cowork.table.read(CoworkTableDesk.vpn)
        _ = try await cowork.table.table(tv)
        // What was there before the first look is no news.
        await desk.hear(nil)
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", more: true)
        await desk.hear(first.turn)
        #expect(page.savedBy == "Claude Code")
        #expect(page.savedInRow && page.savedIsWriting && page.rows == 1)
        desk.time.pass(HeldPage.savedTime + 1)
        await desk.settleHeld()
        #expect(page.waiting.map(HeldRow.count) == "Still writing" && page.rows == 1)
        _ = try await ai.edit(CoworkTableDesk.vpn, "status: Open", "status: Fixed", turn: first.turn, more: true)
        await desk.hear(first.turn)
        page.stopSaved()
        await desk.settleHeld()
        #expect(page.savedBy != nil && !page.savedIsWriting)
        page.undoSaved()
        await desk.settleHeld()
        #expect(page.rows == 0)
        #expect(try cowork.table.read(CoworkTableDesk.vpn) == before)
        // In a note this page has nothing of, it is no news here.
        try cowork.table.search.write("Scratch/Else.md", "Else one\n")
        let elsewhere = try await ai.edit("Scratch/Else.md", "one", "two", more: true)
        await desk.hear(elsewhere.turn)
        #expect(!elsewhere.failed && page.rows == 0)
    }

    /// What the AI saved brings the note into a table that didn't have it. The
    /// table hears of that after the page does.
    @Test func aSaveThatBringsARowIsSaid() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk, search = cowork.table.search
        defer { cowork.table.close() }
        try search.write("Findings/Findings.base", search.read("Findings/Findings.base").replacingOccurrences(of: "/docs\")\n", with: "/docs\")\n    - status == \"Open\"\n"))
        await search.start()
        let tv = try cowork.table.open(), ai = try await ToolAI(desk.vault.root, may: "writes"), page = try #require(tv.heldPage), model = try await cowork.table.table(tv)
        let path = CoworkTableDesk.findings + "/Admin page reachable from guest Wi-Fi.md"
        #expect(model.rows.count == 3 && !model.rows.contains { $0.path == path })
        await desk.hear(nil)
        // Notes no table here has: not said, and not kept for longer than a save is said.
        for i in 0..<3 {
            try search.write("Scratch/Else \(i).md", "Else one\n")
            let elsewhere = try await ai.edit("Scratch/Else \(i).md", "one", "two")
            await desk.hear(elsewhere.turn)
            #expect(!elsewhere.failed && page.rows == 0)
        }
        #expect(page.missed.count == 3)
        desk.time.pass(HeldPage.savedTime + 1)

        let first = try await ai.edit(path, "status: Retest", "status: Open", more: true)
        #expect(!first.failed, "\(first.text)")
        await desk.hear(first.turn)
        #expect(page.missed.count <= 1)
        #expect(await search.eventually { desk.pump(0.01); return model.rows.contains { $0.path == path } })
        await cowork.table.settle()
        await desk.settleHeld()
        #expect(page.savedBy == "Claude Code" && page.savedInRow && page.rows == 1)
        #expect(page.missed.isEmpty)
        desk.time.pass(HeldPage.savedTime + 1)
        await desk.settleHeld()
        #expect(page.savedBy == nil)
    }

    /// Two cells of one row, kept one by one, and one ⌘Z.
    @Test func undoTakesOneOfTwoKeptCellsBack() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root)
        let severity = NoteTableModel.Cell(path: CoworkTableDesk.vpn, column: "severity"), status = NoteTableModel.Cell(path: CoworkTableDesk.vpn, column: "status")
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", more: true)
        _ = try await ai.edit(CoworkTableDesk.vpn, "status: Open", "status: Fixed", turn: first.turn, more: true)
        _ = try await ai.edit(TableDesk.note, "a second account.", "a third account.", turn: first.turn, more: true)
        await desk.hear(first.turn)
        for cell in [severity, status] {
            model.decide?(try #require(model.held[cell]?.key), true)
            await desk.settleHeld()
        }
        #expect(tv.heldPage?.waiting.map(HeldRow.count) == "1 change, still writing")
        tv.undo(nil)
        await desk.settleHeld()
        #expect(desk.workspace.agentTurns().damaged.isEmpty)
        #expect(tv.heldPage?.waiting.map(HeldRow.count) == "2 changes, still writing")
        #expect(model.held[status]?.new == ["Fixed"] && model.held[severity] == nil && tv.held?.marks.count == 1)
        let file = try cowork.table.read(CoworkTableDesk.vpn)
        #expect(file.contains("severity: High") && file.contains("status: Open"))
        #expect(try await !ai.edit(CoworkTableDesk.vpn, "Steps", "More steps", turn: first.turn).failed)
    }

    /// ⌘Z after Keep in a cell: the old word is back, and the change waits again.
    @Test func undoTakesAKeptCellBack() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root), before = try cowork.table.read(CoworkTableDesk.vpn)
        let cell = NoteTableModel.Cell(path: CoworkTableDesk.vpn, column: "severity")
        func value() -> [String]? { model.rows.first { $0.path == cell.path }?.values["severity"] }
        let first = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High")
        await desk.hear(first.turn)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        desk.type("mine", into: tv)
        await desk.settleHeld()
        let typed = tv.string
        model.decide?(try #require(model.held[cell]?.key), true)
        await desk.settleHeld()
        #expect(try cowork.table.read(CoworkTableDesk.vpn).contains("severity: High") && value() == ["High"])
        tv.undo(nil)
        await desk.settleHeld()
        #expect(tv.string == typed && value() == ["Medium"])
        #expect(try cowork.table.read(CoworkTableDesk.vpn) == before)
        #expect(await cowork.table.search.eventually { desk.pump(0.01); return model.held[cell]?.new == ["High"] })
        // Kept again, and the note is changed in the same place since: then it stays.
        model.decide?(try #require(model.held[cell]?.key), true)
        await desk.settleHeld()
        let since = try cowork.table.read(CoworkTableDesk.vpn).replacingOccurrences(of: "severity: High", with: "severity: Low")
        try cowork.table.search.write(CoworkTableDesk.vpn, since)
        tv.undo(nil)
        await desk.settleHeld()
        #expect(try cowork.table.read(CoworkTableDesk.vpn) == since && model.notice != nil && tv.string == typed)
        tv.undo(nil)
        #expect(!tv.string.hasSuffix("mine"))
    }

    /// The words of a table are not measured again for keys typed beside it.
    @Test func typingDoesNotMeasureTheTable() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        let count = 24
        for i in 0..<count { try cowork.table.search.write("\(CoworkTableDesk.findings)/Finding \(i).md", "---\nnumber: \(i + 10)\nseverity: Medium\nstatus: Open\n---\n# Finding \(i)\n\nSteps\n") }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), model = try await cowork.table.table(tv), ai = try await ToolAI(desk.vault.root)
        #expect(await cowork.table.search.eventually { desk.pump(0.01); return model.rows.count >= count })
        var turn: String?
        for i in 0..<count { turn = try await ai.edit("\(CoworkTableDesk.findings)/Finding \(i).md", "severity: Medium", "severity: High", why: "Reason \(i)", turn: turn, more: true).turn ?? turn }
        await desk.hear(turn)
        #expect(model.held.count == count)
        for width in [1180.0, 700] {
            tv.window?.setContentSize(NSSize(width: width, height: 760))
            await cowork.table.settle()
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "Two of").location, length: 0))
            desk.type("a", into: tv)
            await cowork.table.settle()
            let before = model.measures
            for _ in 0..<20 {
                desk.type("a", into: tv)
                tv.window?.layoutIfNeeded()
                desk.pump(0.005)
            }
            #expect(model.measures == before, "\(width)")
        }
    }

    /// What links here is not half under the pills, and is there when the page
    /// is scrolled on or the pills are gone.
    @Test func thePillsDoNotLieOnTheLinks() async throws {
        let cowork = try CoworkTableDesk(), desk = cowork.desk
        defer { cowork.table.close() }
        await cowork.table.search.start()
        let tv = try cowork.table.open(), part = try cowork.table.part(tv)
        _ = try await cowork.table.table(tv)
        #expect(await cowork.table.search.eventually { desk.pump(0.01); return !part.links.isEmpty && !part.linked.isHidden })
        let window = try #require(tv.window), scroll = try #require(tv.enclosingScrollView)
        window.setContentSize(NSSize(width: 1180, height: 760))
        await cowork.table.settle()
        // As high as the page needs without the pills.
        window.setContentSize(NSSize(width: 1180, height: 760 - scroll.contentView.bounds.height + part.linked.frame.maxY + 30))
        await cowork.table.settle()
        #expect(part.linked.alphaValue == 1)
        let ai = try await ToolAI(desk.vault.root), first = try await ai.edit(TableDesk.note, "a second account.", "a third account.")
        await desk.hear(first.turn)
        #expect(await cowork.table.search.eventually { desk.pump(0.01); return part.linked.alphaValue == 0 })
        scroll.contentView.scroll(to: NSPoint(x: 0, y: tv.frame.height + HeldRow.room(1) - scroll.contentView.bounds.height))
        #expect(part.linked.alphaValue == 1)
        scroll.contentView.scroll(to: .zero)
        #expect(part.linked.alphaValue == 0)
        tv.heldPage?.undoTurn()
        await desk.settleHeld()
        #expect(await cowork.table.search.eventually { desk.pump(0.01); return part.linked.alphaValue == 1 })
    }

    /// Board 16. See `BoardPictures.swift`. Once more narrow, and in a light look.
    @Test(.enabled(if: boardPicturesEnabled)) func board16Cowork() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.fontSize = 18
        for (number, width, theme) in [(16, boardWindowSize.width, ColorTheme.navy), (916, 520, .navy), (926, boardWindowSize.width, .paper), (936, boardWindowSize.width, .navy), (946, 380, .navy)] {
            ContextSettings.shared.colorTheme = theme
            ContextTheme.themeChanged()
            let cowork = try CoworkTableDesk(), desk = cowork.desk
            defer { cowork.table.close() }
            let window = desk.controller.window
            window.appearance = NSAppearance(named: theme == .paper ? .aqua : .darkAqua)
            defer { window.appearance = nil }
            window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: NSSize(width: width, height: boardWindowSize.height)), display: true)
            await cowork.table.search.start()
            let tv = try cowork.table.open()
            _ = try await cowork.table.table(tv)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "Two of").location, length: 0))
            let ai = try await ToolAI(desk.vault.root)
            let first = try await ai.edit(TableDesk.note, "the reset link never expires", "a stolen reset link works for days", more: true)
            _ = try await ai.edit(CoworkTableDesk.vpn, "severity: Medium", "severity: High", why: "That build has a known hole now, so this moves up.", turn: first.turn, more: true)
            _ = try await ai.edit(TableDesk.note, "Retest needs a second account.", "Retest needs a second account. Ada can lend theirs from Monday", turn: first.turn, more: true)
            await desk.hear(first.turn)
            #expect(tv.heldPage?.waiting.map(HeldRow.count) == "3 changes, still writing")
            if number == 936 { tv.heldPage?.choose(by: 1) }
            if number == 916 || number == 946 { tv.scrollRangeToVisible(NSRange(location: (tv.string as NSString).length, length: 0)) }
            desk.controller.chrome.pointer(CGPoint(x: width / 2, y: 20), height: boardWindowSize.height)
            await cowork.table.settle()
            if width == boardWindowSize.width, theme == .navy {
                let picture = try boardPicture(window, number)
                #expect(FileManager.default.fileExists(atPath: picture.path))
            } else if let folder = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] {
                // `boardPicture` is always as wide as a board, and navy.
                let png = try #require(try windowPicture(window).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("board-\(number).png"))
            }
        }
    }
}
