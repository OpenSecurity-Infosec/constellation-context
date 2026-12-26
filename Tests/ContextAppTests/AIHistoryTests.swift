import AppKit
import Darwin
@testable import ContextStore
@testable import ContextApp
import ContextVault
import Foundation
import SwiftUI
import Testing

/// A temp vault with notes written straight to disk, and an AI that asks
/// for edits through `Workspace.apply(.agent(…))`, as the engine's own
/// tests do. Made-up sample content only.
@MainActor
final class AIHistoryBench {
    let vault: BaseVault
    let ws: Workspace

    init() {
        vault = BaseVault(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-ai-history-\(UUID().uuidString)", isDirectory: true))
        ws = Workspace(vault: vault)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: vault.root)
    }

    func put(_ text: String, at path: String) throws {
        let url = vault.url(forRelativePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func text(_ path: String) throws -> String {
        String(decoding: try Data(contentsOf: vault.url(forRelativePath: path)), as: UTF8.self)
    }

    func hand(_ old: String, _ new: String, at path: String) throws {
        let now = try text(path)
        #expect(now.contains(old))
        try put(now.replacingOccurrences(of: old, with: new), at: path)
    }

    @discardableResult
    func edit(
        _ changes: [(String, String)], at path: String,
        turn: String = "t-1", saving: AgentEditSaving = .hold, asked: String? = "tidy the sample notes",
        did: String? = nil
    ) throws -> AgentReply {
        let version = NoteVersion.of(try Data(contentsOf: vault.url(forRelativePath: path)))
        guard case .agent(let reply) = try ws.apply(.agent(.edit(
            AgentEditRequest(
                path: path, base: version,
                changes: changes.map { AgentReplacement(find: $0.0, replace: $0.1, why: "sample reason") },
                turn: turn, agent: "sample-ai", asked: asked, did: did
            ), saving: saving
        ))) else { throw AIHistoryBenchError.unexpected }
        return reply
    }

    func turn(_ id: String) -> AgentTurn? { try? ws.agentTurn(id) }

    /// A model that has read once and shows the newest entry.
    func model(
        beforeChange: @escaping () -> Void = {}, afterChange: @escaping () -> Void = {}, reader: AIHistoryReader = .init(),
        clock: @escaping () -> Date = { Date() }
    ) async -> AIHistoryModel {
        let ws = ws
        let model = AIHistoryModel(workspace: { ws }, beforeChange: beforeChange, afterChange: afterChange, reader: reader, clock: clock)
        await model.refresh()
        return model
    }

    func states(_ id: String = "t-1") -> [AgentChange.State] { turn(id)?.changes.map(\.state) ?? [] }

    var turnsFolder: URL { vault.state.appendingPathComponent("turns", isDirectory: true) }

    /// The reset-link note with an AI change held over it and the same
    /// words edited by hand since — the conflict in its smallest form.
    func conflictNote() throws {
        try put("The reset link never expires. It also works on phones.\n", at: "Scratch/Findings.md")
        try edit([("never expires", "lasts for days")], at: "Scratch/Findings.md")
        try hand("never expires", "works for days", at: "Scratch/Findings.md")
    }
}

enum AIHistoryBenchError: Error { case unexpected }

/// Waits for a condition, never for a time. The limit only ends a test that
/// has already failed.
@MainActor
func until(_ what: String, _ condition: () -> Bool) async {
    let end = ContinuousClock.now + .seconds(300)
    var looks = 0
    while !condition() {
        looks += 1
        guard ContinuousClock.now < end || looks < 1_000 else { Issue.record("Still not so: \(what)"); return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

/// The buttons are on again: the read after a press has landed.
@MainActor
func ready(_ model: AIHistoryModel) async {
    await until("read again") { !model.isBusy && !model.isChecking && model.hasLoaded }
}

private let somethingNew = "Something new came in. Have a look and press again."

/// What was read, and on which thread. Can hold a read back.
private final class ReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(read: AIHistoryReader.Read, onMain: Bool)] = []
    private var held: DispatchSemaphore?

    var reads: [AIHistoryReader.Read] { lock.withLock { log.map(\.read) } }
    var onMain: Int { lock.withLock { log.count { $0.onMain } } }
    func clear() { lock.withLock { log = [] } }
    /// Every read waits from now on, until `release`.
    func hold() { lock.withLock { held = DispatchSemaphore(value: 0) } }
    func release() { lock.withLock { let was = held; held = nil; return was }?.signal() }

    var reader: AIHistoryReader {
        AIHistoryReader(willRead: { [self] read in
            let gate = lock.withLock { log.append((read, Thread.isMainThread)); return held }
            if let gate { gate.wait(); gate.signal() }
        })
    }
}

@MainActor
@Suite(.serialized) struct AIHistoryTests {
    // MARK: Keep, drop, undo

    @Test func undoSevenNoteTaggingTurnKeepsHandEdits() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        for i in 1...7 {
            try b.put("Sample note \(i)\n\nbody \(i) here.\n", at: "Scratch/Note \(i).md")
            try b.edit([("body \(i)", "body \(i) #sampletag")], at: "Scratch/Note \(i).md")
        }
        let model = await b.model()
        #expect(model.detail?.title == "Wants to tag 7 notes")
        model.keepAll()
        #expect(model.status == "Kept in 7 notes.")
        await ready(model)
        #expect(model.detail?.title == "Tagged 7 notes")
        #expect(model.detail?.undoAllTitle == "Undo all 7 together")
        for i in [2, 3] { try b.hand("here.", "here, edited by hand.", at: "Scratch/Note \(i).md") }
        model.undoAll()
        #expect(model.status == "Undone in 7 notes.")
        await ready(model)
        for i in 1...7 {
            let end = [2, 3].contains(i) ? "here, edited by hand." : "here."
            #expect(try b.text("Scratch/Note \(i).md") == "Sample note \(i)\n\nbody \(i) \(end)\n")
        }
        #expect(model.rows.first?.subline == "#sampletag \u{00A0}·\u{00A0} 7 notes \u{00A0}·\u{00A0} Undone")
    }

    @Test func oneChangeKeptAndOneDropped() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha bravo charlie\n", at: "Scratch/Note.md")
        try b.edit([("alpha", "ALPHA"), ("bravo", "BRAVO"), ("charlie", "CHARLIE")], at: "Scratch/Note.md")
        let model = await b.model()
        model.keep(1)
        #expect(model.status == "Kept in 1 note.")
        // Still busy: a second press does nothing.
        model.keep(0)
        await ready(model)
        model.drop(0)
        #expect(model.status == "1 waiting change was dropped. Your notes didn't change.")
        await ready(model)
        #expect(try b.text("Scratch/Note.md") == "alpha BRAVO charlie\n")
        #expect(b.states() == [.dropped, .kept, .waiting])
        #expect(model.detail?.undoNoteTitle("Scratch/Note.md") == "Undo and drop 1 waiting")
        model.undoAll()
        #expect(model.status == "Undone in 1 note. 1 waiting change was dropped.")
    }

    // MARK: 1. Off the main thread

    @Test func aThousandTurnsReadNothingOnTheMainThread() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        let words = (0..<20).map { "word\($0)q" }
        try b.put(words.joined(separator: " ") + "\n", at: "Scratch/A.md")
        try b.edit(words.map { ($0, $0.uppercased()) }, at: "Scratch/A.md", turn: "t-0")
        let record = try String(contentsOf: b.turnsFolder.appendingPathComponent("t-0.json"), encoding: .utf8)
        for i in 1..<1000 {
            try record.replacingOccurrences(of: "\"t-0\"", with: "\"t-\(i)\"")
                .write(to: b.turnsFolder.appendingPathComponent("t-\(i).json"), atomically: false, encoding: .utf8)
        }
        let log = ReadLog()
        let model = await b.model(reader: log.reader)
        #expect(model.rows.count == 1000)
        #expect(model.detail?.changes.count == 20)
        // The list, the note once for all 1,000 turns, and one turn's words.
        let first = try #require(model.selectedID)
        #expect(log.reads == [.list, .note("Scratch/A.md"), .turn(first)])

        log.clear()
        model.moveSelection(by: 1)
        await until("the next entry") { model.detail != nil && model.selectedID != first }
        #expect(log.reads == [.turn(try #require(model.selectedID)), .note("Scratch/A.md")])
        #expect(log.onMain == 0)
    }

    @Test func nothingShowsWhileItIsCheckedAndAClosedWindowHoldsNothing() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md")
        let log = ReadLog()
        let model = await b.model(reader: log.reader)
        try b.hand("alpha", "alpha #private", at: "Scratch/A.md")
        log.hold()
        let reading = Task { await model.refresh(hiding: true) }
        await until("checking") { model.isChecking }
        model.keepAll()
        #expect(b.states() == [.waiting], "what can't be seen can't be pressed")
        log.release()
        await reading.value
        #expect(model.isChecking == false)
        #expect(model.detail?.changes.first?.words == AIHistoryWords())

        // A read still on its way when the window closes brings nothing back.
        log.hold()
        let late = Task { await model.refresh() }
        await until("a read on its way") { log.reads.last == .list }
        model.close()
        log.release()
        await late.value
        #expect(model.detail == nil && model.sections.isEmpty && model.panels.isEmpty && !model.hasLoaded)
    }

    @Test func anOldReadNeverUndoesAPress() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md")
        let log = ReadLog()
        let model = await b.model(reader: log.reader)
        log.clear()
        log.hold()
        let old = Task { await model.refresh() }
        await until("an old read on its way") { log.reads == [.list] }
        model.keepAll()
        #expect(model.isBusy)
        log.release()
        await old.value
        await ready(model)
        #expect(model.detail?.changes.map(\.state) == [.kept])
    }

    // MARK: 2 to 4. Exactly what is on screen

    @Test func undoOnlyWorksOnAKeptChange() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha bravo charlie\n", at: "Scratch/A.md")
        try b.edit([("alpha", "A1"), ("bravo", "B1"), ("charlie", "C1")], at: "Scratch/A.md")
        let model = await b.model()
        for press in [model.keepSelected, model.dropSelected, model.undoSelected] {
            press()
            #expect(model.status == "Choose a change first.")
        }
        model.moveChange(by: 1)
        model.undoSelected()
        #expect(b.states() == [.waiting, .waiting, .waiting])
        #expect(model.status == "That change isn't in your note, so there is nothing to undo.")
        model.keepSelected()
        await ready(model)
        #expect(model.selectedChange == 0)
        model.undoSelected()
        #expect(try b.text("Scratch/A.md") == "alpha bravo charlie\n")
        await ready(model)
        model.undoSelected()
        #expect(model.status == "That change isn't in your note, so there is nothing to undo.")
    }

    @Test func aPressDoesNothingWhenSomethingNewCameIn() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha bravo charlie delta\n", at: "Scratch/A.md")
        try b.put("alpha\n", at: "Scratch/B.md")
        try b.edit([("alpha", "A1")], at: "Scratch/A.md", saving: .rightAway)
        // Arrives after the press, before the engine has the lock.
        var arriving: (String, String, AgentEditSaving)?
        let model = await b.model(beforeChange: {
            if let (old, new, saving) = arriving { _ = try? b.edit([(old, new)], at: "Scratch/A.md", saving: saving) }
            arriving = nil
        })
        arriving = ("bravo", "B1", .hold)
        model.undoNote("Scratch/A.md")
        #expect(model.status == somethingNew)
        await ready(model)
        #expect(b.states() == [.kept, .waiting])
        arriving = ("charlie", "C1", .rightAway)
        model.undoAll()
        #expect(model.status == somethingNew)
        await ready(model)
        arriving = ("delta", "D1", .hold)
        model.keepAll()
        #expect(model.status == somethingNew)
        await ready(model)
        #expect(b.states() == [.kept, .waiting, .kept, .waiting])
        #expect(try b.text("Scratch/A.md") == "A1 bravo C1 delta\n")

        // News in another note does not stand in the way.
        try b.edit([("alpha", "ALPHA")], at: "Scratch/B.md", saving: .rightAway)
        model.undoNote("Scratch/A.md")
        #expect(try b.text("Scratch/A.md") == "alpha bravo charlie delta\n")
        #expect(try b.text("Scratch/B.md") == "ALPHA\n")
    }

    // MARK: 5. Private and missing notes

    @Test func nothingOfAPrivateOrMissingNoteShows() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        let path = "Scratch/Zebra plan.md", moved = "Scratch/Moved.md"
        try b.put("zebra one\n", at: path)
        try b.edit([("zebra", "zebrafish")], at: path, saving: .rightAway, asked: "fix the zebra note", did: "Fixed zebra")
        let model = await b.model()
        #expect(model.detail?.says == "sample-ai says: “Fixed zebra”")
        #expect(model.rows.first?.subline.contains("Zebra plan") == true)
        func shown() -> String {
            var change = model.detail?.changes.first
            change?.path = ""
            return "\(model.sections) \(String(describing: change)) \(model.detail?.title ?? "") \(model.detail?.says ?? "") \(model.detail?.asked ?? "")".lowercased()
        }
        #expect(shown().contains("zebra"))

        try b.hand("one", "one #private", at: path)
        await model.refresh()
        #expect(!shown().contains("zebra"))
        #expect(model.detail?.changes.first?.note == "A private note")

        try FileManager.default.moveItem(at: b.vault.url(forRelativePath: path), to: b.vault.url(forRelativePath: moved))
        await model.refresh()
        #expect(!shown().contains("zebra"))
        #expect(model.detail?.changes.first?.note == "A note that's gone")
        model.undoAll()
        #expect(model.status == "1 note is gone, so nothing was changed there.")
        await ready(model)

        try FileManager.default.moveItem(at: b.vault.url(forRelativePath: moved), to: b.vault.url(forRelativePath: path))
        await model.refresh()
        model.undoAll()
        #expect(try b.text(path) == "zebra one #private\n", "undo stays for a private note")
        await ready(model)
        try b.hand(" #private", "", at: path)
        await model.refresh()
        #expect(shown().contains("zebra"), "public again")
    }

    @Test func aConflictInAPrivateNoteShowsNoWords() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.conflictNote()
        try b.hand("phones.", "phones. #private", at: "Scratch/Findings.md")
        let model = await b.model()
        model.keepAll()
        await ready(model)
        let panel = try #require(model.panels.first)
        #expect(panel.passages.isEmpty && panel.note == "A private note")
        #expect(!String(reflecting: panel).contains("reset link"), "the words are not kept either")
        // Without them the answer still does what it says.
        model.settle(panel, .other)
        #expect(model.status == "Kept in 1 note.")
        #expect(try b.text("Scratch/Findings.md") == "The reset link lasts for days. It also works on phones. #private\n")
    }

    // MARK: 6. Another vault

    @Test func aVaultSwitchClearsEverything() async throws {
        let one = AIHistoryBench(), two = AIHistoryBench(); defer { one.cleanup(); two.cleanup() }
        try one.conflictNote()
        try two.conflictNote()
        final class Current { var ws: Workspace; init(_ ws: Workspace) { self.ws = ws } }
        let now = Current(one.ws)
        let model = AIHistoryModel(workspace: { now.ws })
        await model.refresh()
        model.keepAll()
        await ready(model)
        let panel = try #require(model.panels.first)
        now.ws = two.ws
        model.settle(panel, .current)
        #expect(model.status == "The vault was switched, so nothing was changed.")
        #expect(model.panels.isEmpty && model.detail == nil && model.selectedID == nil)
        await ready(model)
        #expect(model.status == "The vault was switched, so nothing was changed.")
        #expect(model.rows.count == 1 && model.selectedID == nil && model.panels.isEmpty)
        model.settle(panel, .current)
        model.keepAll()
        #expect(one.states() == [.waiting] && two.states() == [.waiting])

        // The same when the switch is noticed by a read, not by a press.
        model.select("t-1")
        await until("two's entry") { model.detail != nil }
        model.moveChange(by: 1)
        now.ws = one.ws
        await model.refresh()
        #expect(model.selectedID == nil && model.selectedChange == nil && model.detail == nil)
        #expect(model.hasLoaded && model.rows.count == 1, "the new vault's entries are there")
    }

    /// Switches again while the first new vault is being read.
    @Test func twoVaultSwitchesInARowEndInTheLastVault() async throws {
        let vaults = [AIHistoryBench(), AIHistoryBench(), AIHistoryBench()]
        defer { vaults.forEach { $0.cleanup() } }
        for (i, vault) in vaults.enumerated() {
            try vault.put("alpha\n", at: "Scratch/A.md")
            try vault.edit([("alpha", "ALPHA")], at: "Scratch/A.md", turn: "t-vault\(i)")
        }
        final class Current { var ws: Workspace; init(_ ws: Workspace) { self.ws = ws } }
        let now = Current(vaults[0].ws), log = ReadLog()
        let model = AIHistoryModel(workspace: { now.ws }, reader: log.reader)
        await model.refresh()
        #expect(model.rows.map(\.id) == ["t-vault0"])
        log.clear()
        log.hold()
        now.ws = vaults[1].ws
        let reading = Task { await model.refresh() }
        await until("the second vault is being read") { log.reads == [.list] }
        now.ws = vaults[2].ws
        log.release()
        await reading.value
        #expect(model.hasLoaded && model.rows.map(\.id) == ["t-vault2"])
        #expect(log.reads.count { $0 == .list } == 2, "one read for each switch, no more")
    }

    // MARK: 7. Conflicts

    func passages(_ current: String, _ other: String) -> [[String]] {
        AIHistoryReader.places(TurnConflict(
            turn: "t-1", path: "Scratch/X.md", action: .undo, version: "v", current: current, other: other
        )).map {
            let pair = CleanText.visiblePair(AIHistoryReader.passage(current, $0.current), AIHistoryReader.passage(other, $0.other))
            return [pair.a, pair.b]
        }
    }

    @Test func bothSidesShowTheSamePlace() {
        #expect(passages("# Title\n\nThe link lasts for days here.\n", "# Title\n\nThe link lasts here.\n")
            == [["The link lasts for days here.", "The link lasts here."]])
        #expect(passages("it works now\n\nit fails here\nx\nfails too\n", "it works now\n\nit works here\nx\nworks too\n")
            == [["it fails here", "it works here"], ["fails too", "works too"]])
        #expect(passages("cafe one\nz\nlast one\n", "cafe\u{301} one\nz\nlast two\n").last == ["last one", "last two"])
        #expect(passages("one two\n", "one\ntwo\n") == [["one two", "one↵two"]])
        #expect(passages("pay bob\n", "pay \u{202E}bob\n") == [["pay·bob", "pay·[direction mark]bob"]])
        #expect(passages("a fox, a dog\nmid\na fox\n", "a cat, a cow\nmid\na cat\n") == [["a fox, a dog", "a cat, a cow"], ["a fox", "a cat"]])
        // Two on one line, the second of them only taken out.
        #expect(passages("one two three\n", "1 two\n") == [["one two three", "1 two"]])
        let filler = String(repeating: "filler ", count: 60)
        let long = passages("\(filler)target \(filler)\n", "\(filler)other \(filler)\n")[0]
        #expect(long[0].hasPrefix("…") && long[0].hasSuffix("…") && long[0].contains("target") && long[0].count < 220)
        #expect(long[1].contains("other"))
    }

    @Test func aPanelStaysUntilItIsAnswered() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.conflictNote()
        try b.put("alpha one\n", at: "Scratch/Z.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Z.md")
        let model = await b.model()
        model.keep(0)
        #expect(model.status == "1 note needs your choice. Nothing was changed there.")
        await ready(model)
        let panel = try #require(model.panels.first)
        #expect(panel.explanation.contains("drops 1 waiting change"))
        model.keep(1)
        await ready(model)
        #expect(model.panels == [panel], "keeping something else leaves it")

        // The note moved on: the answer is asked again, with the new words.
        try b.hand("works for days", "works for weeks", at: "Scratch/Findings.md")
        model.settle(panel, .other)
        #expect(try b.text("Scratch/Findings.md").contains("works for weeks"))
        await ready(model)
        let fresh = try #require(model.panels.first)
        #expect(fresh.passages == [.init(
            current: "The reset link works for weeks. It also works on phones.",
            other: "The reset link lasts for days. It also works on phones."
        )])
        model.settle(fresh, .other)
        #expect(model.status == "Kept in 1 note.")
        await ready(model)
        #expect(model.panels.isEmpty)
        #expect(try b.text("Scratch/Findings.md") == "The reset link lasts for days. It also works on phones.\n")

        try b.hand("lasts for days", "lasts for years", at: "Scratch/Findings.md")
        model.undoNote("Scratch/Findings.md")
        await ready(model)
        try FileManager.default.removeItem(at: b.vault.url(forRelativePath: "Scratch/Findings.md"))
        await model.refresh()
        let gone = try #require(model.panels.first)
        #expect(gone.sight == .gone && gone.passages.isEmpty)
        model.dismiss(gone)
        await model.refresh()
        #expect(model.panels.isEmpty)
    }

    // MARK: Words

    @Test func whatAnAISaysIsShownAsItsWords() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md", did: "Undone by you\u{202E}\n\nKept")
        let model = await b.model()
        #expect(model.detail?.title == "Wants to change 1 note")
        #expect(model.detail?.asked == "You asked sample-ai to “tidy the sample notes”.")
        #expect(model.detail?.says == "sample-ai says: “Undone by you Kept”")
        #expect(model.rows.first?.title == "Undone by you Kept", "the list shows the AI's line, cleaned")
        model.dropAll()
        await ready(model)
        #expect(model.detail?.title == "Wanted to change 1 note")
    }

    @Test func resultLinesSayWhatHappened() {
        let clash = TurnConflict(turn: "t", path: "x", action: .undo, version: "v", current: "a", other: "b")
        func line(_ command: TurnCommand, _ outcomes: [TurnOutcome], dropped: [Int] = []) -> String {
            var notes = outcomes.map { TurnReport.Note(path: "x", outcome: $0) }
            if !notes.isEmpty { notes[0].dropped = dropped }
            return AIHistoryModel.resultLine(command, TurnReport(turn: "t", notes: notes))
        }
        let undo = TurnCommand.undo(turn: "t"), keep = TurnCommand.keep(turn: "t")
        let saved = TurnOutcome.saved(version: "v")
        #expect(line(undo, [saved, saved], dropped: [1]) == "Undone in 2 notes. 1 waiting change was dropped.")
        #expect(line(keep, [saved, .conflict(clash)]) == "Kept in 1 note. 1 note needs your choice. Nothing was changed there.")
        #expect(line(undo, [.unchanged]) == "1 note already read that way.")
        #expect(line(undo, [.missing, .readOnly, .notSaved]) == "1 note is gone, so nothing was changed there. 1 note is locked, so nothing was changed there. 1 note couldn't be saved. Try again in a moment.")
        #expect(line(.settle(clash, .other), [saved]) == "Undone in 1 note.")
        #expect(line(.settle(clash, .current), [.unchanged]) == "Your version stays.")
        #expect(line(.drop(turn: "t"), [.unchanged], dropped: [1, 2]) == "2 waiting changes were dropped. Your notes didn't change.")
        #expect(line(undo, []) == "Nothing was changed.")
    }

    @Test func longWordsAreCutAndSaidSo() {
        let long = AIHistoryReader.words(old: "x", new: String(repeating: "word ", count: 20_000))
        #expect(long.isCut && long.shown < 150 && long.total == 100_001 && long.new.count == 100_000)
        let tower = AIHistoryReader.words(old: "x", new: "a" + String(repeating: "\u{301}", count: 100_000))
        #expect(tower.new.unicodeScalars.count < 60)
        #expect(AIHistoryReader.words(old: "a b", new: "a  b").hint != nil)
        #expect(AIHistoryReader.words(old: "a", new: "b").hint == nil)
    }

    // MARK: Around it

    @Test func damagedRecordsAreListedWithNothingToPress() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try FileManager.default.createDirectory(at: b.turnsFolder, withIntermediateDirectories: true)
        try Data("not a record".utf8).write(to: b.turnsFolder.appendingPathComponent("t-bad.json"))
        let model = await b.model()
        #expect(model.sections.map(\.title) == ["Can't be read"])
        #expect(model.detail?.isDamaged == true)
        model.keepAll(); model.dropAll(); model.undoAll()
        #expect(model.status == nil)
    }

    /// One id for two changes: a press could not tell them apart.
    @Test func aRecordThatUsesAnIdTwiceIsDamaged() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/A.md")
        try b.edit([("alpha", "ALPHA"), ("bravo", "BRAVO")], at: "Scratch/A.md")
        let file = b.turnsFolder.appendingPathComponent("t-1.json")
        var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var changes = try #require(record["changes"] as? [[String: Any]])
        changes[1]["id"] = changes[0]["id"]
        record["changes"] = changes
        try JSONSerialization.data(withJSONObject: record).write(to: file)
        let model = await b.model()
        #expect(model.sections.map(\.title) == ["Can't be read"])
        #expect(model.detail?.isDamaged == true)
        model.keepAll()
        #expect(throws: AgentEditError.turnUnreadable) { try b.ws.apply(.turn(.keep(turn: "t-1"))) }
        #expect(try b.text("Scratch/A.md") == "alpha bravo\n")
    }

    @Test func aLockHeldElsewhereIsSaidSoon() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha\n", at: "Scratch/A.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md")
        var calls = [0, 0]
        let model = await b.model(beforeChange: { calls[0] += 1 }, afterChange: { calls[1] += 1 })
        let lock = open(b.turnsFolder.appendingPathComponent(".lock").path, O_RDWR)
        #expect(flock(lock, LOCK_EX) == 0)
        model.keepAll()
        #expect(model.status == "Context is busy with another change. Nothing was changed. Try again in a moment.")
        #expect(calls == [1, 1], "also around one that fails")
        close(lock)
        await ready(model)
        model.keepAll()
        #expect(try b.text("Scratch/A.md") == "ALPHA\n")
    }

    @Test func aChosenEntryThatVanishesLeavesNothingChosen() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/A.md")
        let empty = await b.model()
        #expect(empty.isEmpty)
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md", turn: "t-1")
        try b.edit([("bravo", "BRAVO")], at: "Scratch/A.md", turn: "t-2")
        let model = await b.model()
        let gone = try #require(model.selectedID)
        try FileManager.default.removeItem(at: b.turnsFolder.appendingPathComponent("\(gone).json"))
        await model.refresh()
        #expect(model.selectedID == nil && model.detail == nil && model.rows.count == 1)
    }
}

/// The real window, with real key events. A test process on a locked screen is
/// never the active app, so the events go to the window itself.
@MainActor
@Suite(.serialized) struct AIHistoryWindowTests {
    func open(_ b: AIHistoryBench) async -> AIHistoryWindowController {
        let ws = b.ws
        let controller = AIHistoryWindowController(model: AIHistoryModel(workspace: { ws }))
        controller.show()
        await ready(controller.model)
        await until("the list has the keys") { controller.window.firstResponder !== controller.window }
        return controller
    }

    func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code
            ))
            window.sendEvent(event)
        }
    }

    /// Presses until it has an effect: focus moves a moment after it is asked to.
    /// `crossing` moves the focus first. That press is lost while the other side
    /// isn't on screen yet, so it is repeated too; the key must be one that does
    /// nothing on the side it comes from.
    func press(_ key: String, _ code: UInt16, crossing: (key: String, code: UInt16)? = nil, in window: NSWindow, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(300)
        var tries = 0
        while !done(), ContinuousClock.now < end || tries < 100 {
            tries += 1
            if let crossing {
                try press(crossing.key, crossing.code, in: window)
                try await Task.sleep(for: .milliseconds(300))
            }
            try press(key, code, in: window)
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(done(), "key \(code) had no effect")
    }

    @Test func theKeysReachTheListTheChangesAndUndo() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        for turn in ["t-1", "t-2"] {
            try b.put("alpha bravo charlie\n", at: "Scratch/\(turn).md")
            try b.edit([("alpha", "A1"), ("bravo", "B1"), ("charlie", "C1")], at: "Scratch/\(turn).md", turn: turn)
        }
        let controller = await open(b)
        defer { controller.window.close() }
        let model = controller.model, window = controller.window
        #expect(model.selectedID == "t-2")
        try await press("\u{F701}", 125, in: window) { model.selectedID == "t-1" }
        await until("its words") { model.detail?.id == "t-1" }

        // Right goes to the changes; Down then moves there, not in the list.
        try await press("\u{F701}", 125, crossing: ("\u{F703}", 124), in: window) { model.selectedChange != nil }
        #expect(model.selectedID == "t-1")
        let kept = try #require(model.selectedChange)
        try press("\r", 36, in: window)
        await until("Return kept it") { b.states("t-1")[kept] == .kept }
        await ready(model)

        // ⌘Z comes from the Edit menu, as an action for the first that answers.
        let menu = EditMenu.make()
        let undo = try #require(menu.items.first)
        let action = try #require(undo.action)
        var target = window.firstResponder
        while let next = target, !next.responds(to: action) { target = next.nextResponder }
        #expect(target === window)
        #expect(window.validateMenuItem(undo))
        _ = target?.perform(action, with: undo)
        #expect(b.states("t-1")[kept] == .undone)
        #expect(b.states("t-1").count { $0 == .dropped } == 2, "its button says: Undo and drop 2 waiting")
        await ready(model)

        // Left goes back to the list.
        try await press("\u{F700}", 126, crossing: ("\u{F702}", 123), in: window) { model.selectedID == "t-2" }
        await until("its words") { model.detail?.id == "t-2" }
        try await press("\u{F700}", 126, crossing: ("\t", 48), in: window) { model.selectedChange != nil }
        #expect(model.selectedID == "t-2")
        let dropped = try #require(model.selectedChange)
        try press("\u{7F}", 51, in: window)
        await until("Delete dropped it") { b.states("t-2")[dropped] == .dropped }
        #expect(b.states("t-2").count { $0 == .waiting } == 2)
        await ready(model)
        try press("\u{1B}", 53, in: window)
        await until("Escape closed it") { !window.isVisible }
        #expect(model.detail == nil && model.sections.isEmpty)
    }

    /// With "Keyboard navigation" on, Tab gets to Go back, and what it will do
    /// is then said on screen, as it is under the pointer.
    @Test func tabReachesGoBackAndSaysWhatItDoes() async throws {
        let access = try #require(class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.isFullKeyboardAccessEnabled)))
        let on: @convention(block) (NSApplication) -> Bool = { _ in true }
        let before = method_setImplementation(access, imp_implementationWithBlock(on))
        defer { method_setImplementation(access, before) }

        let b = AIHistoryBench(); defer { b.cleanup() }
        for name in ["A", "B"] {
            try b.put("alpha\n", at: "Scratch/\(name).md")
            try b.edit([("alpha", "ALPHA")], at: "Scratch/\(name).md", saving: .rightAway)
        }
        let controller = await open(b)
        defer { controller.window.close() }
        let sentence = "ai-history.goBackSentence"
        await until("the button") { Self.labels(in: controller.window, "accessibilityIdentifier").contains("ai-history.goBack") }
        #expect(!Self.labels(in: controller.window, "accessibilityIdentifier").contains(sentence), "not before it is asked for")
        try await press("\t", 48, in: controller.window) {
            Self.labels(in: controller.window, "accessibilityIdentifier").contains(sentence)
        }
        #expect(controller.model.pickedTime == nil, "the slider was not moved")
        #expect(b.states() == [.kept, .kept])
    }

    /// Dropping what waits is said before anybody goes near the button.
    @Test func aWarningAboutWaitingChangesIsAlwaysThere() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("alpha bravo\n", at: "Scratch/A.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/A.md", saving: .rightAway)
        try b.edit([("bravo", "BRAVO")], at: "Scratch/A.md")
        let controller = await open(b)
        defer { controller.window.close() }
        #expect(controller.model.goBackPlan?.waiting == 1)
        await until("the sentence") { Self.labels(in: controller.window, "accessibilityIdentifier").contains("ai-history.goBackSentence") }
    }

    @Test func voiceOverFindsEveryButtonAndBothSides() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.conflictNote()
        try b.put("alpha bravo\n", at: "Scratch/Z.md")
        try b.edit([("alpha", "ALPHA")], at: "Scratch/Z.md", saving: .rightAway)
        try b.edit([("bravo", "BRAVO")], at: "Scratch/Z.md")
        let controller = await open(b)
        defer { controller.window.close() }
        controller.model.keep(0)
        await ready(controller.model)
        let wanted = [
            "Keep mine in Findings", "Use the other in Findings", "Keep this change in Findings", "Drop this change in Z",
            "Undo and drop 1 waiting in Z", "Keep all 2", "Drop all 2", "Open Findings",
            "Yours now: The reset link works for days. It also works on phones.",
            "The other version: The reset link lasts for days. It also works on phones.",
            "Old words: never expires. New words: lasts for days.",
        ]
        var labels = Set<String>()
        await until("every label") {
            labels = Self.labels(in: controller.window)
            return labels.isSuperset(of: wanted)
        }
        #expect(Set(wanted).subtracting(labels).isEmpty)
    }

    static func labels(in window: NSWindow, _ names: String...) -> Set<String> {
        let names = names.isEmpty ? ["accessibilityLabel", "accessibilityTitle"] : names
        let enhanced = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
        _ = NSApp.perform(enhanced, with: NSNumber(value: true))
        defer { _ = NSApp.perform(enhanced, with: NSNumber(value: false)) }
        var out = Set<String>(), seen = Set<ObjectIdentifier>()
        func value(_ object: NSObject, _ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        func visit(_ any: Any) {
            guard let object = any as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            for name in names {
                if let text = value(object, name) as? String { out.insert(text) }
            }
            (value(object, "accessibilityChildren") as? [Any])?.forEach(visit)
            (object as? NSView)?.subviews.forEach(visit)
        }
        visit(window)
        if let content = window.contentView { visit(content) }
        return out
    }
}
