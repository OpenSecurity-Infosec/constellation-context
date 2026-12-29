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

    @Test func itsOwnTagsAreNotWordsToLookFor() {
        let deals = card(tags: ["#client", "deal", "#client/acme"], only: true)
        for (text, words, tags) in [
            ("#client", "", ["client"]), ("#client larkspur", "larkspur", ["client"]), ("larkspur #Client contract", "larkspur contract", ["client"]),
            ("tag:client VPN", "VPN", ["client"]), ("is this a #deal?", "is this a", ["deal"]), ("#client/larkspur/Report", "larkspur report", ["client/larkspur/report"]),
            ("#client/acme x", "x", ["client/acme"]), ("#other tag:team x", "#other tag:team x", []), ("client deal", "client deal", []),
            (#"#deal "two words" tag:"a b" x"y z""#, #""two words" t"ag:a b" x"y z""#, ["deal"]),
        ] {
            let question = deals.question(text)
            #expect(question.words == words && question.tags == tags, "\(text)")
            // What is left is read as it was typed.
            #expect(IndexQuery.tokenize(question.words).allSatisfy { left in left.text.isEmpty || tags.contains { $0.contains(left.text) } || IndexQuery.tokenize(text).contains { $0 == left } }, "\(text)")
        }
    }

    /// As people write them. In quotes it is the text, as in the other searches.
    @Test func aTagIsSeenInAnyWriting() {
        let deals = card(tags: ["#client", "#c++", "#Ärzte"], only: true)
        let ways: [(String, String, [String])] = [
            ("(#client) larkspur", "larkspur", ["client"]), ("“#client” larkspur", "larkspur", ["client"]), ("‘#Client’, larkspur", "larkspur", ["client"]),
            ("#client's larkspur", "larkspur", ["client"]), ("#client’s larkspur", "larkspur", ["client"]), ("larkspur [#client].", "larkspur", ["client"]),
            ("(tag:client larkspur)", "larkspur)", ["client"]), ("(#client/larkspur)", "larkspur", ["client/larkspur"]), ("(#c++) x", "x", ["c++"]),
            ("#A\u{308}rzte x", "x", ["ärzte"]), ("\"#client\" larkspur", "\"#client\" larkspur", []), ("\"tag:client\" x", "\"tag:client\" x", []),
            ("(#clients) x", "(#clients) x", []), ("-#client x", "-#client x", []), ("(client) x", "(client) x", []),
        ]
        for (text, words, tags) in ways {
            let question = deals.question(text)
            #expect(question.words == words && question.tags == tags, "\(text): \(question)")
            #expect((deals.skip(text) == nil) == !tags.isEmpty, "\(text)")
        }
        // One that is called so is meant first.
        #expect(card(tags: ["#client", "#client's"]).question("#client's x").tags == ["client's"])
    }

    /// Where a folder really is, is asked of the disk, by the vault itself.
    @Test func aLinkedFolderInTheContextVaultIsNotAskedTwice() async throws {
        let vault = try TempVault()
        try vault.write("Main/a.md", "x")
        let beside = vault.folder.appendingPathComponent("vault two")
        try FileManager.default.createDirectory(at: beside, withIntermediateDirectories: true)
        func looks(_ url: URL) -> Bool { SourceCard.looksInside(LinkedVault(kind: .obsidian, name: "x", path: url.path), vault.root) }
        func isIn(_ url: URL) async throws -> Bool {
            let source = LinkedVaultSource(card(), base: BaseVault(root: vault.root, hiddenList: .onlyPrivate)) { ObsidianConnector(id: "main", displayName: "x", root: url) }
            let isIn = await source.isInContext()
            #expect(try await source.find("x").isInContext == isIn, "and it isn't searched")
            return isIn
        }
        #expect(try await isIn(vault.root) && looks(vault.root))
        #expect(try await isIn(vault.url("Main")) && looks(vault.url("Main")) && looks(vault.url("Main/../Other")))
        #expect(try await !isIn(beside) && !looks(beside), "only its name begins the same")
        #expect(try await !isIn(vault.folder) && !looks(vault.folder), "the Context vault is in it, not it in the Context vault")
        let link = vault.folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: vault.url("Main"))
        #expect(try await isIn(link) && !looks(link))
        let space = LinkedVault(kind: .anytype, name: "x", spaceID: "s")
        #expect(!SourceCard.looksInside(space, vault.root))
        #expect(SourceCard(space, isInContext: false).skip("a") == nil && SourceCard(space, isInContext: true).skip("a") == .inContext)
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

    /// Whatever holds up what is less urgent, a late one is named in time.
    @Test func theTimeLimitIsUrgent() async {
        let gate = Gate(), urgency = OSAllocatedUnfairLock(initialState: TaskPriority?.none)
        let asker = SourceAsker(wait: { _ in urgency.withLock { $0 = Task.currentPriority } })
        var events = asker.ask("x", [Self.source("a", gate)]).makeAsyncIterator()
        #expect(await events.next() == .late("a"))
        #expect(urgency.withLock { $0 } ?? .background >= .userInitiated)
        gate.open()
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

    /// "Ask it when a search uses one of those tags": the notes need not have
    /// the tag. Those that do come first.
    @Test func aTagChoosesTheFolderAndIsNotLookedForInIt() async throws {
        var linked = Linked()
        linked.card.tags = ["#client"]
        linked.card.onlyForTags = true
        try linked.main.write("Larkspur Health.md", "The contract is signed.\n")
        try linked.main.write("Halden.md", "Nothing yet.\n")
        let source = linked.source()
        for text in ["#client larkspur", "tag:client larkspur", "larkspur #client contract", "#client/larkspur"] {
            #expect(try await source.find(text).hits.map(\.path) == ["Larkspur Health.md"], "\(text)")
        }
        #expect(try await Set(source.find("#client").hits.map(\.path)) == ["Larkspur Health.md", "Halden.md"], "all there is")
        #expect(try await source.find("#client nowhere").hits.isEmpty)
        try linked.main.write("Old/Larkspur call.md", "---\ntags: [client/health]\n---\nA call\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: linked.main.url("Old/Larkspur call.md").path)
        #expect(try await source.find("#client larkspur").hits.map(\.path) == ["Old/Larkspur call.md", "Larkspur Health.md"])
        #expect(try await source.find("#client").hits.map(\.path).first == "Old/Larkspur call.md")
        // A tag of another vault is looked for, as before.
        #expect(try await source.find("tag:client/health tag:other").hits.isEmpty)
    }

    /// Notes with and without the tag, and the tag typed in any of its ways at
    /// any place: found is what has the other words, those with the tag first.
    @Test(arguments: 0..<12) func anyQuestionWithItsTag(_ seed: UInt64) async throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 99
        func below(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(count))
        }
        let all = ["heron", "ledger", "quartz", "piano"]
        var linked = Linked()
        linked.card.tags = ["#client", "#deal"]
        linked.card.onlyForTags = below(2) == 0
        var notes: [String: (words: Set<String>, isClient: Bool)] = [:]
        for number in 0..<25 {
            let words = all.filter { _ in below(2) == 0 }, isClient = below(4) == 0
            let front = isClient && below(2) == 0
            try linked.main.write("n\(number).md", (front ? "---\ntags: [client]\n---\n" : "") + "Mmm " + words.joined(separator: " ") + (isClient && !front ? " #Client" : "") + "\n")
            notes["n\(number).md"] = (Set(words), isClient)
        }
        let source = linked.source()
        for step in 0..<12 {
            let words = all.filter { _ in below(3) == 0 }
            var typed = words
            typed.insert(["#client", "#Client", "tag:client", "#client,"][below(4)], at: below(typed.count + 1))
            let text = typed.joined(separator: " ")
            #expect(source.card.skip(text) == nil)
            let found = try await source.find(text).hits.map(\.path)
            let full = notes.filter { Set(words).isSubset(of: $0.value.words) }
            let first = Set(full.filter(\.value.isClient).keys)
            #expect(Set(found.prefix(first.count)) == first, "seed \(seed), step \(step), \(text)")
            #expect(Set(found.prefix(full.count)) == Set(full.keys), "seed \(seed), step \(step), \(text)")
        }
    }

    /// No note is opened for it, so an odd one doesn't silence the vault.
    @Test func whatIsInAFolderIsCountedWithoutReadingIt() async throws {
        let linked = Linked()
        try linked.main.write("good.md", "heron")
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: linked.main.url("old.md"))
        try linked.main.write("closed.md", "x")
        try linked.main.write("Room/inside.md", "x")
        try linked.main.write("picture.png", "x")
        try linked.main.write(".obsidian/hidden.md", "x")
        let day = Date(timeIntervalSince1970: 4_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: linked.main.url("old.md").path)
        chmod(linked.main.url("closed.md").path, 0)
        chmod(linked.main.url("Room").path, 0)
        defer { chmod(linked.main.url("Room").path, 0o700) }
        let source = linked.source()
        #expect(try await source.standing() == SourceStanding(count: 3, newest: day, unread: 1))
        #expect(await !source.isHolding, "no text is kept")
        await #expect(throws: SourceTrouble("Its folder isn't there. Check that its drive is connected, or link it again.")) {
            try await linked.source(root: linked.main.folder.appendingPathComponent("away")).standing()
        }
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

    /// It would be so at every question, and nothing went wrong.
    @Test func aNoteThatIsTooLongIsFoundByItsNameAndNotReported() async throws {
        let linked = Linked()
        try linked.main.write("a.md", "heron")
        try linked.main.write("Drawing.excalidraw.md", "---\nexcalidraw-plugin: parsed\n---\n" + String(repeating: "abcdefgh ", count: 700_000))
        try linked.main.write("Long drawing.md", String(repeating: "abcdefgh ", count: 700_000))
        let source = linked.source()
        for _ in 0..<2 { #expect(try await source.find("heron") == source.find("heron")) }
        let found = try await source.find("heron")
        #expect(found.hits.map(\.path) == ["a.md"] && found.unread == 0)
        #expect(try await Set(source.find("drawing").hits.map(\.path)) == ["Drawing.excalidraw.md", "Long drawing.md"])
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
        let error: VaultError?, isPicky: Bool
        init(_ notes: [VaultNoteSummary], error: VaultError? = nil, isPicky: Bool = false) { (self.notes, self.error, self.isPicky) = (notes, error, isPicky) }
        func list() async throws -> [VaultNoteSummary] { notes }
        func search(_ query: String) async throws -> [VaultNoteSummary] {
            asked.withLock { $0.append(query) }
            if let error { throw error }
            // The whole of it, in the name or the text, as the real one's stand-in does.
            guard isPicky else { return notes }
            return notes.filter { query.isEmpty || ($0.title + "\n" + $0.snippet).lowercased().contains(query.lowercased()) }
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

    @Test func aTagChoosesTheSpaceAndIsNotSentToIt() async throws {
        let base = try TempVault()
        let space = Space([
            note("1", "VPN process", "How to get in"), note("2", "Lunch", "Noon"), note("3", "Old VPN", "x", header: "---\ntag:\n  - Team\n---\n"),
        ], isPicky: true)
        let card = SourceCard(id: "space", name: "Space", kind: .anytype, tags: ["#team"], onlyForTags: true)
        let source = LinkedVaultSource(card, base: BaseVault(root: base.root, hiddenList: .onlyPrivate)) { space }
        #expect(card.skip("VPN") == .noTag)
        for text in ["#team VPN", "tag:team VPN", "vpn #team"] {
            #expect(try await source.find(text).hits.map(\.path) == ["3", "1"], "\(text): those with the tag first")
        }
        #expect(try await source.find("#team").hits.map(\.path) == ["3", "1", "2"])
        #expect(space.asked.withLock { Set($0.map { $0.lowercased() }) } == ["vpn", ""])
        await #expect(throws: SourceTrouble("It can't look for tag:other.")) { try await source.find("#team tag:other") }
        #expect(try await source.standing() == SourceStanding(count: 3, newest: nil))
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
