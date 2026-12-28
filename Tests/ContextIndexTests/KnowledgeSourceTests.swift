import ContextDomain
import ContextVault
import Foundation
import os
import Testing
@testable import ContextIndex

private func card(_ id: String = "main", tags: [String] = [], only: Bool = false, paused: Bool = false) -> SourceCard {
    SourceCard(id: id, name: id.capitalized, kind: .obsidian, tags: tags, onlyForTags: only, isPaused: paused)
}

/// Whom ⌘K asks.
@Suite struct SourceCardTests {
    @Test func aSourceForItsTagsIsAskedOnlyWithOne() {
        let deals = card(tags: ["#client", "deal"], only: true)
        for text in ["#client", "how is #Client", "larkspur #deal", "#client/larkspur", "tag:client", "TAG:deal larkspur", "is this a #deal?"] {
            #expect(deals.skip(text) == nil, "\(text)")
        }
        for text in ["", "client", "#clients", "#dealer", "the deal", "#other", "tagged:client", "#"] {
            #expect(deals.skip(text) == .noTag, "\(text)")
        }
        // With the tags only as a note to oneself, it is always asked.
        #expect(card(tags: ["#client"]).skip("anything") == nil)
        // Nothing can fit no tag at all.
        #expect(card(only: true).skip("#client") == .noTag)
    }

    @Test func aPausedOneIsNotAskedWhateverIsTyped() {
        #expect(card(tags: ["#client"], only: true, paused: true).skip("#client") == .paused)
    }

    @Test func aLinkedFolderInTheContextVaultIsNotAskedTwice() throws {
        let vault = try TempVault()
        try vault.write("Main/a.md", "x")
        let beside = vault.folder.appendingPathComponent("vault two")
        try FileManager.default.createDirectory(at: beside, withIntermediateDirectories: true)
        func skip(_ url: URL) -> SourceCard.Skip? { SourceCard(LinkedVault(kind: .obsidian, name: "x", path: url.path), base: vault.root).skip("a") }
        #expect(skip(vault.root) == .inContext)
        #expect(skip(vault.url("Main")) == .inContext)
        #expect(skip(beside) == nil, "only its name begins the same")
        #expect(skip(vault.folder) == nil, "the Context vault is in it, not it in the Context vault")
        let link = vault.folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: vault.url("Main"))
        #expect(skip(link) == .inContext)
        #expect(SourceCard(LinkedVault(kind: .anytype, name: "x", spaceID: "s"), base: vault.root).skip("a") == nil)
    }
}

/// Lets go when the test says so, and stops when its task is stopped.
private final class Gate: Sendable {
    private struct State { var isOpen = false; var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]; var stopped = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func pass() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                let now: Result<Void, any Error>? = state.withLock {
                    if $0.isOpen { return .success(()) }
                    if Task.isCancelled { $0.stopped += 1; return .failure(CancellationError()) }
                    $0.waiting[id] = next
                    return nil
                }
                if let now { next.resume(with: now) }
            }
        } onCancel: {
            state.withLock { state in
                if state.waiting[id] != nil { state.stopped += 1 }
                return state.waiting.removeValue(forKey: id)
            }?.resume(throwing: CancellationError())
        }
    }

    func open() {
        let waiting = state.withLock { state in
            defer { (state.isOpen, state.waiting) = (true, [:]) }
            return Array(state.waiting.values)
        }
        waiting.forEach { $0.resume() }
    }

    var isWaitedFor: Bool { state.withLock { !$0.waiting.isEmpty } }
    var stopped: Int { state.withLock { $0.stopped } }
}

private struct Told: KnowledgeSource {
    let card: SourceCard
    let gate: Gate
    let answer: Result<SourceAnswer, SourceTrouble>

    func find(_ text: String) async throws -> SourceAnswer {
        try await gate.pass()
        return try answer.get()
    }
}

@Suite struct SourceAskerTests {
    private static func answer(_ path: String) -> SourceAnswer { SourceAnswer(hits: [SearchHit(item: IndexedItem(path: path, kind: "note", title: path, modified: .now))]) }

    private static func source(_ id: String, _ gate: Gate, _ answer: Result<SourceAnswer, SourceTrouble>? = nil) -> Told {
        Told(card: card(id), gate: gate, answer: answer ?? .success(Self.answer(id + ".md")))
    }

    /// Time passes only when its gate opens.
    private static func asker(_ time: Gate) -> SourceAsker { SourceAsker(wait: { _ in try await time.pass() }) }

    @Test func eachIsHeardAsSoonAsItAnswers() async {
        let (a, b, c) = (Gate(), Gate(), Gate())
        var events = Self.asker(Gate()).ask("x", [Self.source("a", a), Self.source("b", b, .failure(SourceTrouble("Not today."))), Self.source("c", c, .success(SourceAnswer()))]).makeAsyncIterator()
        b.open()
        #expect(await events.next() == .failed("b", "Not today."))
        a.open()
        guard case .answered("a", let answer, _)? = await events.next() else { Issue.record("no answer from a"); return }
        #expect(answer.hits.map(\.path) == ["a.md"])
        c.open()
        // Nothing found is an answer too.
        guard case .answered("c", SourceAnswer(), _)? = await events.next() else { Issue.record("no answer from c"); return }
        #expect(await events.next() == nil)
    }

    @Test func aLateOneIsSaidToBeLateAndCanStillAnswer() async {
        let (time, slow, quick) = (Gate(), Gate(), Gate())
        var events = Self.asker(time).ask("x", [Self.source("slow", slow), Self.source("quick", quick)]).makeAsyncIterator()
        quick.open()
        guard case .answered("quick", _, _)? = await events.next() else { Issue.record("quick waits for slow"); return }
        time.open()
        #expect(await events.next() == .late("slow"))
        slow.open()
        guard case .answered("slow", _, _)? = await events.next() else { Issue.record("no late answer"); return }
        #expect(await events.next() == nil, "an answer isn't late afterwards")
    }

    @Test func lettingGoStopsThemAll() async throws {
        let gate = Gate(), time = Gate()
        let listening = Task { for await _ in Self.asker(time).ask("x", [Self.source("a", gate), Self.source("b", gate)]) {} }
        #expect(try await eventually { gate.isWaitedFor && time.isWaitedFor })
        listening.cancel()
        #expect(try await eventually { gate.stopped == 2 && time.stopped == 2 })
    }

    @Test func anUnknownErrorSaysNothingOfItsInside() async {
        struct Leaky: KnowledgeSource {
            let card = SourceCard(id: "a", name: "A", kind: .obsidian)
            func find(_ text: String) async throws -> SourceAnswer { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "/Users/someone/secret.md"]) }
        }
        var events = SourceAsker().ask("x", [Leaky()]).makeAsyncIterator()
        #expect(await events.next() == .failed("a", "Something went wrong there."))
    }
}

/// A linked folder, and a Context vault beside it.
private struct Linked {
    let base = try! TempVault()
    let main = try! TempVault()
    var card = SourceCard(id: "main", name: "Main", kind: .obsidian)

    var context: BaseVault { BaseVault(root: base.root, hiddenList: .onlyPrivate) }
    func source(root: URL? = nil, base other: BaseVault? = nil) -> LinkedVaultSource {
        let folder = root ?? main.root
        return LinkedVaultSource(card, base: other ?? context) { ObsidianConnector(id: "main", displayName: "Main", root: folder) }
    }
}

/// Every file and folder with its bytes and its date: what "left alone" means.
private func everything(in root: URL) throws -> [String: String] {
    var out: [String: String] = [:]
    for name in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
        let url = root.appendingPathComponent(name), facts = try FileManager.default.attributesOfItem(atPath: url.path)
        let data = facts[.type] as? FileAttributeType == .typeRegular ? try Data(contentsOf: url).base64EncodedString() : ""
        out[name] = "\(facts[.modificationDate] ?? "") \(data)"
    }
    return out
}

@Suite struct LinkedVaultSourceTests {
    @Test func aFolderIsSearchedLikeTheContextVaultAndLeftAlone() async throws {
        let linked = Linked()
        try linked.main.write("Clients/Larkspur.md", "---\ntags: [client]\n---\n# Larkspur Health\n\nThe contract is signed.\n")
        try linked.main.write("Clipboard/Kept words.md", "# Kept words\n\nof a contract\n")
        try linked.main.write("Contract Larkspur.md", "in the name\n")
        try linked.main.write("Other.md", "nothing\n")
        try linked.main.write(".obsidian/contract.md", "contract\n")
        try linked.main.write(".trash/contract.md", "contract\n")
        let before = try everything(in: linked.main.root), base = try everything(in: linked.base.root)
        let source = linked.source()
        let found = try await source.find("contract")
        #expect(Set(found.hits.map(\.path)) == ["Clients/Larkspur.md", "Contract Larkspur.md", "Clipboard/Kept words.md"])
        #expect(found.hits.first?.path == "Contract Larkspur.md", "a name counts more")
        #expect(found.unread == 0 && found.terms == ["contract"])
        let note = try #require(found.hits.first { $0.path == "Clients/Larkspur.md" })
        #expect(note.title == "Larkspur", "as the Library calls it")
        #expect(note.snippet.contains("contract is signed") && !note.matches.isEmpty)
        // Its first line isn't its name, so it is shown.
        try linked.main.write("Larkspur invoice.md", "Sent Dec 18, not paid yet\n")
        #expect(try await source.find("invoice").hits.map(\.snippet) == ["Sent Dec 18, not paid yet"])
        try FileManager.default.removeItem(at: linked.main.url("Larkspur invoice.md"))
        #expect(try await source.find("tag:client contract").hits.map(\.path) == ["Clients/Larkspur.md"])
        #expect(try everything(in: linked.main.root) == before)
        #expect(try everything(in: linked.base.root) == base, "nothing is copied")
    }

    @Test func theTextIsLetGoOf() async throws {
        let linked = Linked()
        try linked.main.write("a.md", "heron")
        let source = linked.source()
        #expect(await !source.isHolding)
        _ = try await source.find("heron")
        #expect(await source.isHolding)
        await source.forget()
        #expect(await !source.isHolding)
        #expect(try await source.find("heron").hits.count == 1)
    }

    @Test func theContextVaultInsideALinkedFolderIsLeftOut() async throws {
        let linked = Linked()
        try linked.main.write("mine.md", "heron")
        try linked.main.write("Context/Scratch/note.md", "heron")
        try linked.main.write("Context/Clipboard/copied.md", "heron")
        let source = linked.source(base: BaseVault(root: linked.main.url("Context"), hiddenList: .onlyPrivate))
        #expect(try await source.find("heron").hits.map(\.path) == ["mine.md"])
    }

    /// A folder that was a Context vault once keeps its clipboard to itself.
    @Test func anOldContextVaultKeepsItsClipboard() async throws {
        let linked = Linked()
        try linked.main.write(".context/x", "")
        try linked.main.write("Clipboard/copied.md", "heron")
        try linked.main.write("Scratch/a.md", "heron")
        #expect(try await linked.source().find("heron").hits.map(\.path) == ["Scratch/a.md"])
    }

    @Test func aMissingFolderIsNotAnEmptyOne() async throws {
        let linked = Linked()
        let source = linked.source()
        #expect(try await source.find("heron") == SourceAnswer(terms: ["heron"]))
        try FileManager.default.moveItem(at: linked.main.root, to: linked.main.folder.appendingPathComponent("away"))
        await #expect(throws: SourceTrouble("Its folder isn't there. Check that its drive is connected, or link it again.")) { try await source.find("heron") }
        try FileManager.default.moveItem(at: linked.main.folder.appendingPathComponent("away"), to: linked.main.root)
        try linked.main.write("a.md", "heron")
        #expect(try await source.find("heron").hits.count == 1)
    }

    @Test func whatCantBeReadIsCountedAndReadLater() async throws {
        let linked = Linked()
        try linked.main.write("open.md", "heron")
        try linked.main.write("closed.md", "heron")
        try linked.main.write("Room/inside.md", "heron")
        let closed = linked.main.url("closed.md").path, room = linked.main.url("Room").path
        chmod(closed, 0)
        chmod(room, 0)
        let source = linked.source()
        let part = try await source.find("heron")
        #expect(part.hits.map(\.path) == ["open.md"] && part.unread == 2)
        chmod(closed, 0o600)
        chmod(room, 0o700)
        let all = try await source.find("heron")
        #expect(Set(all.hits.map(\.path)) == ["open.md", "closed.md", "Room/inside.md"] && all.unread == 0)
    }

    @Test func theLockIsByTheListOfTheContextVault() async throws {
        let linked = Linked()
        let settings = linked.base.folder.appendingPathComponent("list")
        try Data("#client\nClients/".utf8).write(to: settings)
        try linked.base.write("Clients/x.md", "x")
        let list = HiddenList(settingsURL: settings) { String(decoding: $0, as: UTF8.self).components(separatedBy: "\n") }
        try linked.main.write("open.md", "heron")
        try linked.main.write("private.md", "heron #private")
        try linked.main.write("client.md", "heron #client")
        let source = linked.source(base: BaseVault(root: linked.base.root, hiddenList: list))
        func locked() async throws -> Set<String> { Set(try await source.find("heron").hits.filter(\.item.isHiddenFromAI).map(\.path)) }
        #expect(try await locked() == ["private.md", "client.md"])
        // Nobody can tell any more, so nothing looks open.
        try FileManager.default.removeItem(at: linked.base.url("Clients"))
        #expect(try await locked() == ["open.md", "private.md", "client.md"])
    }

    /// Notes and questions by chance. What must come: every note with all the
    /// typed words in its name or text, first; nothing with none of them; and
    /// not one byte of the vault changed. The words have no letters in common,
    /// so the test needs no rules of the search.
    @Test(arguments: 0..<12) func anyFolderIsSearchedWholeAndLeftAlone(_ seed: UInt64) async throws {
        struct Chance: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var chance = Chance(state: seed &+ 40)
        let words = ["heron", "ledger", "quartz", "piano", "summit", "wolf", "bridge", "zebra"]
        let linked = Linked(), source = linked.source()
        /// Path and the words of its name and text.
        var notes: [String: Set<String>] = [:]
        func put(_ path: String) throws {
            let text = (0..<Int.random(in: 0...3, using: &chance)).map { _ in words.randomElement(using: &chance)! }
            let filler = (0..<Int.random(in: 0...4, using: &chance)).map { _ in "Mmm." }
            try linked.main.write(path, (Bool.random(using: &chance) ? "# \(text.first ?? "Mmm")\n\n" : "") + (text + filler).shuffled(using: &chance).joined(separator: " ") + "\n")
            notes[path] = Set(text + words.filter { path.contains($0) })
        }
        for step in 0..<40 {
            switch Int.random(in: 0..<10, using: &chance) {
            case 0..<5:
                let folder = ["", "Work/", "Work/Deep/", "Clipboard/", "Äpfel/"].randomElement(using: &chance)!
                try put(folder + (Bool.random(using: &chance) ? words.randomElement(using: &chance)! + " " : "") + "n\(step).md")
            case 5: if let path = notes.keys.sorted().randomElement(using: &chance) { try put(path) }
            case 6: if let path = notes.keys.sorted().randomElement(using: &chance) { try FileManager.default.removeItem(at: linked.main.url(path)); notes[path] = nil }
            case 7:
                if let path = notes.keys.sorted().randomElement(using: &chance), let had = notes.removeValue(forKey: path) {
                    let next = "moved\(step).md"
                    try linked.main.rename(path, next)
                    notes[next] = had.subtracting(words.filter { path.contains($0) })
                    // A word can have been in the text too.
                    let text = try String(contentsOf: linked.main.url(next), encoding: .utf8)
                    notes[next]?.formUnion(words.filter(text.contains))
                }
            default: break
            }
            guard step % 4 == 3 else { continue }
            let typed = Set((0..<Int.random(in: 1...3, using: &chance)).map { _ in words.randomElement(using: &chance)! })
            let before = try everything(in: linked.main.root)
            let found = try await source.find(typed.sorted().joined(separator: " ")).hits.map(\.path)
            let full = Set(notes.filter { typed.isSubset(of: $0.value) }.keys)
            #expect(Set(found.prefix(full.count)) == full, "seed \(seed), step \(step), \(typed)")
            #expect(full.isEmpty ? found.isEmpty : found.allSatisfy { !(notes[$0] ?? []).isDisjoint(with: typed) }, "seed \(seed), step \(step), \(typed)")
            #expect(Set(found).count == found.count)
            #expect(try everything(in: linked.main.root) == before)
        }
    }

    // MARK: - A vault that is no folder

    private final class Space: VaultConnector {
        let id = "space", displayName = "Space", kind = VaultKind.anytype
        let notes: [VaultNoteSummary]
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let error: VaultError?
        init(_ notes: [VaultNoteSummary], error: VaultError? = nil) { (self.notes, self.error) = (notes, error) }
        func list() async throws -> [VaultNoteSummary] { notes }
        func search(_ query: String) async throws -> [VaultNoteSummary] {
            asked.withLock { $0.append(query) }
            if let error { throw error }
            return notes
        }
        func read(_ ref: VaultNoteRef) async throws -> VaultNote { throw VaultError.notFound }
        func write(_ note: VaultNote) async throws -> VaultNote { throw VaultError.notFound }
        func create(title: String, body: String) async throws -> VaultNote { throw VaultError.notFound }
    }

    private func note(_ id: String, _ title: String, _ snippet: String, header: String = "") -> VaultNoteSummary {
        VaultNoteSummary(ref: VaultNoteRef(vaultID: "space", noteID: id), title: title, snippet: snippet, header: header)
    }

    @Test func aSpaceIsAskedThroughItsOwnSearch() async throws {
        let base = try TempVault()
        let space = Space([
            note("1", "Kickoff", "Kickoff\nHerons, and   more herons"), note("2", "Plan", "calm"),
            note("3", "Kept", "x", header: "---\ntags: [private]\n---\n"), note("4", "Also kept", "a #private line"),
        ])
        let source = LinkedVaultSource(SourceCard(id: "space", name: "Space", kind: .anytype), base: BaseVault(root: base.root, hiddenList: .onlyPrivate)) { space }
        let found = try await source.find("  herons ")
        #expect(space.asked.withLock { $0 } == ["herons"])
        #expect(found.hits.map(\.path) == ["1", "2", "3", "4"], "its own order")
        #expect(found.hits.map(\.item.isHiddenFromAI) == [false, false, true, true])
        #expect(found.hits[0].snippet == "Herons, and more herons")
        #expect(found.hits[0].matches == [SnippetMatch(location: 0, length: 6), SnippetMatch(location: 17, length: 6)])
        #expect(await !source.isHolding)
        // It would look for the words "tag" and "client", which is not the question.
        await #expect(throws: SourceTrouble("It can't look for tag:client.")) { try await source.find("tag:client") }
        #expect(space.asked.withLock { $0.count } == 1)
    }

    @Test func whatItSaysIsPassedOn() async throws {
        let base = try TempVault(), context = BaseVault(root: base.root, hiddenList: .onlyPrivate), card = SourceCard(id: "space", name: "Space", kind: .anytype)
        let source = LinkedVaultSource(card, base: context) { Space([], error: .unavailable("Anytype isn't running.")) }
        var events = SourceAsker().ask("x", [source, LinkedVaultSource(SourceCard(id: "none", name: "None", kind: nil), base: context) { nil }]).makeAsyncIterator()
        var heard: Set<String> = []
        while let event = await events.next() { if case .failed(let id, let why) = event { heard.insert(id + ": " + why) } }
        #expect(heard == ["space: Anytype isn't running.", "none: Context can't read this kind of vault yet."])
    }
}
