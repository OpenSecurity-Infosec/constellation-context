import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import ContextVault
import Foundation
import os
import SwiftUI
import Testing

/// A vault that lists what it is given, when it is let.
final class ListedVault: VaultConnector {
    let id: String, displayName: String, kind: VaultKind
    let answer: @Sendable () async throws -> [VaultNoteSummary]
    init(_ vault: LinkedVault, _ answer: @escaping @Sendable () async throws -> [VaultNoteSummary]) { (id, displayName, kind, self.answer) = (vault.id, vault.name, vault.kind, answer) }
    func list() async throws -> [VaultNoteSummary] { try await answer() }
    func search(_ query: String) async throws -> [VaultNoteSummary] { try await answer() }
    func read(_ ref: VaultNoteRef) async throws -> VaultNote { throw VaultError.notFound }
    func write(_ note: VaultNote) async throws -> VaultNote { throw VaultError.notFound }
    func create(title: String, body: String) async throws -> VaultNote { throw VaultError.notFound }
}

func listedNote(_ vault: String, _ id: String, _ title: String? = nil, daysAgo: Double = 0, _ snippet: String = "") -> VaultNoteSummary {
    VaultNoteSummary(ref: VaultNoteRef(vaultID: vault, noteID: id), title: title ?? id, snippet: snippet, modified: Date().addingTimeInterval(-daysAgo * 86_400))
}

@MainActor
@Suite(.serialized) struct KnowledgeTabTests {
    @MainActor private final class Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-knowledge-\(UUID().uuidString)", isDirectory: true)
        let undo = UndoManager()
        let registry: LinkedVaultRegistry
        let model: LinkedVaultsModel
        /// What each vault does, by its id.
        let answers = OSAllocatedUnfairLock<[String: @Sendable () async throws -> [VaultNoteSummary]]>(initialState: [:])
        var standing = AppIndex.Standing.ready

        init(_ vaults: [LinkedVault], patience: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(3600)) }) throws {
            registry = LinkedVaultRegistry(fileURL: folder.appendingPathComponent("vaults.json"))
            try registry.save(vaults)
            let base = BaseVault(root: folder.appendingPathComponent("Context"), hiddenList: .onlyPrivate), answers = answers
            undo.groupsByEvent = false
            var stands: () -> AppIndex.Standing = { .ready }
            model = LinkedVaultsModel(
                registry: registry, secrets: MemorySecretStore(),
                context: .init(standing: { stands() }, source: ContextVaultSource { text in
                    if text == "broken" { throw IndexError.busy }
                    return PersonAnswer(hits: [finderHit("a.md", title: "Mine")], terms: [text])
                }),
                undo: undo,
                connect: { vault in answers.withLock { $0[vault.id] }.map { ListedVault(vault, $0) } },
                base: { base }, patience: patience)
            stands = { [weak self] in self?.standing ?? .ready }
        }

        func answer(_ id: String, _ work: @escaping @Sendable () async throws -> [VaultNoteSummary]) { answers.withLock { $0[id] = work } }

        /// One thing the person does, and one step of undo.
        func step(_ work: () -> Void) {
            undo.beginUndoGrouping()
            work()
            undo.endUndoGrouping()
        }

        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    private static let main = LinkedVault(id: "main", kind: .obsidian, name: "Main", path: "/nowhere/Main")
    private static let team = LinkedVault(id: "team", kind: .anytype, name: "Team notes", spaceID: "s")

    @Test func eachSaysWhetherItAnswersAndHowNewItIs() async throws {
        let bench = try Bench([Self.main, Self.team, LinkedVault(id: "odd", kind: .obsidian, name: "Odd")])
        bench.answer("main") { [listedNote("main", "a", daysAgo: 1), listedNote("main", "b", daysAgo: 30)] }
        bench.answer("team") { throw VaultError.unavailable("Anytype isn't running.") }
        bench.model.reload()
        #expect(bench.model.health.values.allSatisfy { $0 == .checking })
        #expect(await finderWait { !bench.model.health.values.contains(.checking) && bench.model.cards.count == 3 })
        let main = bench.model.health["main"]
        guard case .ready(2, _, _, _)? = main else { Issue.record("Main doesn't answer"); return }
        #expect(KnowledgeWords.detail(Self.main, nil, main) == "Obsidian · 2 notes, newest from yesterday")
        #expect(KnowledgeWords.state(Self.main, nil, main).text == "ready")
        #expect(KnowledgeWords.detail(Self.team, nil, bench.model.health["team"]) == "Anytype · Anytype isn't running.")
        #expect(KnowledgeWords.state(Self.team, nil, bench.model.health["team"]) == .init(text: "no answer", tint: .warn))
        #expect(bench.model.health["odd"] == .failed("Context can't read this kind of vault yet."))
        #expect(bench.model.standing == .ready)
        bench.standing = .trouble("Context can't read its search index.")
        bench.model.reload()
        #expect(KnowledgeWords.state(bench.model.standing).text == "no index")
        // Nothing is said of a vault that nobody looked at.
        #expect(KnowledgeWords.detail(Self.main, nil, nil) == "Obsidian")
    }

    @Test func aSlowVaultIsSaidToBeSlowAndAnOldCheckIsDropped() async throws {
        let bench = try Bench([Self.main], patience: {})
        let (gate, open) = AsyncStream<Void>.makeStream(), isAsked = OSAllocatedUnfairLock(initialState: false)
        bench.answer("main") { isAsked.withLock { $0 = true }; for await _ in gate { break }; return [listedNote("main", "old")] }
        bench.model.reload()
        #expect(await finderWait { bench.model.health["main"] == .slow && isAsked.withLock { $0 } })
        bench.answer("main") { (0..<3).map { listedNote("main", "\($0)") } }
        bench.model.reload()
        func count() -> Int? { if case .ready(let count, _, _, _)? = bench.model.health["main"] { count } else { nil } }
        #expect(await finderWait { count() == 3 })
        open.yield()
        for _ in 0..<200 { await Task.yield() }
        #expect(count() == 3)
    }

    @Test func tagsAndPauseAreSavedAndUndone() async throws {
        let bench = try Bench([Self.main, Self.team]), model = bench.model
        model.reload()
        func vault() throws -> LinkedVault { try #require(try bench.registry.read().first { $0.id == "team" }) }
        #expect(!model.addTag("two words", to: "team") && !model.addTag("#", to: "team") && !model.addTag("12", to: "team"))
        #expect(try vault().tags == nil && !bench.undo.canUndo)
        bench.step { #expect(model.addTag("Client", to: "team")) }
        #expect(model.addTag("#client", to: "team"), "it has it")
        bench.step { #expect(model.addTag("#deal", to: "team")) }
        bench.step { model.setOnlyForTags("team", true) }
        #expect(try vault().tags?.count == 2 && vault().onlyForTags == true)
        #expect(model.vaults[1] == (try vault()))
        #expect(await finderWait { model.cards.last?.onlyForTags == true })
        model.question = "herons"
        #expect(model.wouldAsk.map(\.name) == ["Context vault", "Main"] && model.wouldSkip.map(\.name) == ["Team notes"])
        #expect(KnowledgeWords.plan(ask: model.wouldAsk, skip: model.wouldSkip) == "It would ask: Context vault and Main. It would skip: Team notes.")
        model.question = "herons #client"
        #expect(model.wouldSkip.isEmpty)
        // With the last tag gone it would never be asked again.
        for tag in try vault().tags ?? [] { bench.step { model.removeTag(tag, from: "team") } }
        #expect(try vault().tags == nil && vault().onlyForTags == nil)
        bench.undo.undo()
        #expect(try vault().tags == ["#deal"] && vault().onlyForTags == true)
        bench.step { model.setPaused("team", true) }
        #expect(try vault().isPaused == true)
        bench.undo.undo()
        #expect(try vault().isPaused == nil)
        bench.undo.redo()
        #expect(try vault().isPaused == true)
        #expect(try bench.registry.read().first == Self.main, "the other one is as it was")
    }

    @Test func disconnectingIsUndoneInItsPlace() async throws {
        var first = Self.main
        first.tags = ["#client"]
        let bench = try Bench([first, Self.team])
        bench.model.reload()
        bench.step { bench.model.unlink(first) }
        #expect(try bench.registry.read() == [Self.team] && bench.model.vaults == [Self.team] && bench.model.health["main"] == nil)
        bench.undo.undo()
        #expect(try bench.registry.read() == [first, Self.team], "the same vault, so projects find their notes again")
        #expect(bench.model.health["main"] != nil)
        bench.undo.redo()
        #expect(try bench.registry.read() == [Self.team])
    }

    /// Nothing is there twice, and the old link is the one that stays, because
    /// projects know their notes by it.
    @Test func linkedAgainAndThenUndone() async throws {
        var first = Self.main
        first.tags = ["#client"]
        let bench = try Bench([first, Self.team]), model = bench.model
        model.reload()
        bench.step { model.unlink(first) }
        // What the button does with the folder that was chosen.
        let again = try bench.registry.linkObsidian(folder: URL(fileURLWithPath: "/nowhere/Main"))
        model.reload()
        bench.undo.undo()
        #expect(try bench.registry.read() == [Self.team, first])
        #expect(model.vaults == [Self.team, first] && Set(model.health.keys) == ["team", "main"])
        bench.undo.redo()
        #expect(try bench.registry.read() == [Self.team, again], "as it was before ⌘Z")
        bench.undo.undo()
        #expect(try bench.registry.read() == [Self.team, first])

        bench.step { model.unlink(Self.team) }
        model.link(space: AnytypeSpace(id: "s", name: "Team"))
        #expect(model.vaults.count == 2)
        bench.undo.undo()
        #expect(try bench.registry.read() == [first, Self.team])
        // Another space is another vault.
        bench.step { model.unlink(Self.team) }
        model.link(space: AnytypeSpace(id: "other", name: "Team"))
        bench.undo.undo()
        #expect(model.vaults.count == 3)
    }

    @Test func aListThatCantBeReadIsSaidAndNotOverwritten() async throws {
        let bench = try Bench([Self.main])
        bench.model.reload()
        try Data("{broken".utf8).write(to: bench.registry.fileURL)
        bench.model.setPaused("main", true)
        #expect(bench.model.message?.contains("nothing was changed") == true)
        bench.model.link(space: AnytypeSpace(id: "s", name: "Team"))
        bench.model.unlink(Self.main)
        #expect(try String(contentsOf: bench.registry.fileURL, encoding: .utf8) == "{broken")
        bench.model.reload()
        #expect(bench.model.vaults.isEmpty && bench.model.listTrouble != nil, "not “nothing linked”")
        #expect(!bench.undo.canUndo)
    }

    /// The tab and the answers agree: a folder that ⌘K finds notes in answers,
    /// whatever one of its notes is made of.
    @Test func aFolderWithAnOddNoteAnswers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-odd-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("Main"), base = folder.appendingPathComponent("Context")
        for url in [main, base] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try Data("a heron".utf8).write(to: main.appendingPathComponent("good.md"))
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: main.appendingPathComponent("old.md"))
        // It is in the Context vault, but only the disk knows that.
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Clients"), withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appendingPathComponent("Clients"))
        let registry = LinkedVaultRegistry(fileURL: folder.appendingPathComponent("vaults.json"))
        try registry.save([LinkedVault(id: "main", kind: .obsidian, name: "Main", path: main.path), LinkedVault(id: "link", kind: .obsidian, name: "Link", path: link.path)])
        let model = LinkedVaultsModel(registry: registry, secrets: MemorySecretStore(), base: { BaseVault(root: base, hiddenList: .onlyPrivate) })
        model.reload()
        #expect(await finderWait { if case .ready? = model.health["main"] { true } else { false } })
        guard case .ready(2, _, _, 0)? = model.health["main"] else { Issue.record("\(String(describing: model.health["main"]))"); return }
        #expect(await finderWait { model.cards.last?.isInContext == true })
        model.question = "heron"
        #expect(model.wouldSkip.map(\.name) == ["Link"])
        model.tryIt()
        #expect(await finderWait { if case .found(1, _, "good", 0, _)? = model.tried.first(where: { $0.id == "main" })?.outcome { true } else { false } })
        #expect(!model.tried.contains { $0.id == "link" })
    }

    /// What two windows and another program do to the same list, in any order,
    /// and all of it undone: every rule of a vault is as it was, and its name is
    /// what the other program made of it.
    @Test(arguments: 1...25) func anyChangesAndUndo(seed: UInt64) async throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        func below(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(count))
        }
        let bench = try Bench([Self.main, Self.team, LinkedVault(id: "third", kind: .obsidian, name: "Third", path: "/nowhere/3", tags: ["#x"], onlyForTags: true)])
        let model = bench.model
        model.reload()
        let before = try bench.registry.read()
        var names = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0.name) })
        for step in 0..<25 {
            let id = ["main", "team", "third"][below(3)], tag = ["#x", "#deal", "#client/a"][below(3)]
            let old = try bench.registry.read()
            let what = below(6), isUndo = what == 4
            switch what {
            case 0: bench.step { _ = model.addTag(tag, to: id) }
            case 1: bench.step { model.removeTag(tag, from: id) }
            case 2: bench.step { model.setOnlyForTags(id, below(2) == 0) }
            case 3: bench.step { model.setPaused(id, below(2) == 0) }
            case 4: if bench.undo.canUndo { bench.undo.undo() }
            default:
                // Not through this model.
                guard var other = old.first(where: { $0.id == id }) else { continue }
                other.name = "Name \(step)"
                names[id] = other.name
                try bench.registry.put(other, at: nil)
            }
            let now = try bench.registry.read()
            #expect(now.map(\.id) == before.map(\.id), "seed \(seed), step \(step)")
            #expect(Dictionary(uniqueKeysWithValues: now.map { ($0.id, $0.name) }) == names, "seed \(seed), step \(step)")
            if !isUndo { #expect(zip(now, old).allSatisfy { $0.id == id || $0 == $1 }, "only one is changed: seed \(seed), step \(step)") }
            #expect(now.allSatisfy { $0.onlyForTags != true || $0.tags?.isEmpty == false }, "never one that nothing can reach: seed \(seed), step \(step)")
        }
        while bench.undo.canUndo { bench.undo.undo() }
        for (vault, old) in zip(try bench.registry.read(), before) {
            #expect((vault.tags ?? [], vault.onlyForTags ?? false, vault.isPaused ?? false) == (old.tags ?? [], old.onlyForTags ?? false, old.isPaused ?? false), "seed \(seed)")
        }
    }

    @Test func tryingAQuestionShowsWhoAnsweredAndHowFast() async throws {
        var paused = LinkedVault(id: "old", kind: .obsidian, name: "Old", path: "/nowhere/Old")
        paused.isPaused = true
        let bench = try Bench([LinkedVault(id: "main", kind: .anytype, name: "Main", spaceID: "a"), Self.team, paused]), model = bench.model
        bench.answer("main") { [listedNote("main", "1", "Larkspur Health"), listedNote("main", "2")] }
        bench.answer("team") { throw VaultError.unavailable("Anytype isn't running.") }
        model.reload()
        #expect(await finderWait { model.cards.count == 3 })
        model.tryIt()
        #expect(model.tried.isEmpty, "nothing was typed")
        model.question = "larkspur"
        model.tryIt()
        #expect(model.tried.map(\.id) == ["context", "main", "team"] && model.tried.allSatisfy { $0.outcome == .waiting })
        #expect(await finderWait { model.tried.count == 3 && model.tried.allSatisfy { $0.outcome != .waiting } })
        let lines = model.tried.map { KnowledgeWords.result($0.outcome) }
        #expect(lines[0].result.hasPrefix("1 note in ") && lines[0].first == "Mine")
        #expect(lines[1].result.hasPrefix("2 notes in ") && lines[1].result.hasSuffix(" s") && lines[1].first == "Larkspur Health")
        #expect(lines[2] == ("no answer", nil, "Anytype isn't running.", true))
        #expect(KnowledgeWords.skipped(model.wouldSkip) == "Not asked: Old.")
        // Another question: the answers to the old one are gone.
        model.question = "larkspur h"
        #expect(model.tried.isEmpty)
        model.question = "broken"
        model.tryIt()
        #expect(await finderWait { if case .failed? = model.tried.first?.outcome { true } else { false } })
        // Only the list was read; nothing of a vault was saved beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: bench.folder.path) == ["vaults.json"])
    }

    @Test func theWordsAreShortAndTrue() {
        #expect(KnowledgeWords.seconds(.milliseconds(3)) == "under 0.01 s")
        #expect(KnowledgeWords.seconds(.milliseconds(1_250)) == "1.25 s" || KnowledgeWords.seconds(.milliseconds(1_250)) == "1.24 s")
        #expect(KnowledgeWords.result(.found(count: 50, isMore: true, first: "A", unread: 2, took: .milliseconds(500))) == ("50 notes or more in 0.50 s", "A", "2 notes or folders couldn’t be read.", true))
        #expect(KnowledgeWords.result(.found(count: 0, isMore: false, first: nil, unread: 0, took: .milliseconds(500))) == ("nothing in 0.50 s", nil, nil, false))
        #expect(KnowledgeWords.result(.late).result == "no answer yet")
        var vault = Self.main
        (vault.tags, vault.onlyForTags) = (["#client", "#deal"], true)
        #expect(KnowledgeWords.detail(vault, nil, .checking) == "Obsidian · #client and #deal only")
        vault.isPaused = true
        #expect(KnowledgeWords.state(vault, nil, .failed("x")).text == "paused")
        #expect(KnowledgeWords.now(vault, nil, .checking).last?.hasPrefix("Paused: ") == true)
        let inside = SourceCard(id: "main", name: "Main", kind: .obsidian, isInContext: true)
        #expect(KnowledgeWords.detail(Self.main, inside, .checking) == "Obsidian · in the Context vault")
        for standing in [AppIndex.Standing.ready, .reading, .trouble("The index is busy.")] { #expect(!KnowledgeWords.now(standing).isEmpty) }
    }

    /// Tests, and a panel without a window of the app, link nothing real.
    @Test func aPanelOfItsOwnKnowsNoRealVault() {
        let panel = SettingsPanelModel(settings: ContextSettings(), save: { _ in })
        panel.linkedVaults.reload()
        #expect(panel.linkedVaults.vaults.isEmpty && panel.linkedVaults.listTrouble == nil)
    }
}
