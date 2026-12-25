import ContextDomain
import Foundation
import Synchronization
import Testing
@testable import ContextIndex

/// The finder's search, with the index and without it. Both must agree.
@Suite struct PersonSearchTests {
    private static let day = Date(timeIntervalSince1970: 1_750_000_000)

    private func vault() throws -> TempVault {
        let vault = try TempVault()
        func write(_ path: String, _ text: String, _ days: Double) throws {
            try vault.write(path, text, modified: Self.day.addingTimeInterval(days * 86_400))
        }
        try write("Scratch/a.md", "# Heron\n\nold and exact\n", 1)
        try write("Scratch/b.md", "# Heron\n\nnew and exact\n", 5)
        try write("Scratch/c.md", "# Heron survey\n\nstarts\n", 9)
        try write("Scratch/d.md", "# Other\n\none heron among many words here\n", 20)
        try write("Scratch/e.md", "---\nstatus: open\npriority: high\nproject: Marsh Walk\n---\n# Plan\n\nwalk at 10:30 #wet\n", 3)
        try write("Projects/Marsh Walk/context.md", "# Marsh\n\nheron\n", 2)
        try write("Projects/Marsh Walk/docs/f.md", "# Secret\n\n#private heron\n", 4)
        try write("Clipboard/g.md", "heron clip\n", 30)
        return vault
    }

    private func both(_ body: (_ find: (String, String?) async throws -> PersonAnswer) async throws -> Void) async throws {
        let vault = try vault()
        let (_, reader) = try await vault.built()
        try await body { try await reader.find($0, inProject: $1) }
        let files = NoteFiles(vaultRoot: vault.root, databaseURL: vault.index)
        try await body { try await files.find($0, inProject: $1) }
    }

    @Test func exactThenStartsThenTextAndRecentWinsTies() async throws {
        try await both { find in
            let answer = try await find("heron", nil)
            #expect(answer.hits.prefix(3).map(\.path) == ["Scratch/b.md", "Scratch/a.md", "Scratch/c.md"])
            #expect(answer.hits.count == 6 && !answer.hits.contains { $0.path.hasPrefix("Clipboard") })
            #expect(answer.hits.first { $0.path.hasSuffix("f.md") }?.item.isHiddenFromAI == true)
            #expect(answer.hits.allSatisfy { !$0.matches.isEmpty })
        }
    }

    @Test func nothingTypedIsEverythingLately() async throws {
        try await both { find in
            let paths = try await find("  ", nil).hits.map(\.path)
            #expect(paths.count == 7)
            #expect(paths.prefix(2) == ["Scratch/d.md", "Scratch/c.md"])
        }
    }

    @Test func filters() async throws {
        try await both { find in
            func paths(_ text: String, _ project: String? = nil) async throws -> [String] { try await find(text, project).hits.map(\.path).sorted() }
            #expect(try await paths("status:OPEN") == ["Scratch/e.md"])
            #expect(try await paths("priority:high walk") == ["Scratch/e.md"])
            #expect(try await paths("tag:wet") == ["Scratch/e.md"])
            let walk = ["Projects/Marsh Walk/context.md", "Projects/Marsh Walk/docs/f.md", "Scratch/e.md"]
            #expect(try await paths("project:\"marsh walk\"") == walk)
            #expect(try await paths("", "Marsh Walk") == walk)
            #expect(try await paths("heron", "Marsh Walk") == Array(walk.prefix(2)))
            #expect(try await paths("project:marsh_walk").isEmpty)
            // Not a property, so these are words.
            #expect(try await paths("10:30") == ["Scratch/e.md"])
            #expect(try await find("\"status:open\"", nil).terms == ["status:open"])
            // Still being typed.
            #expect(try await paths("status:").count == 7)

            let unknown = try await find("status:opne", nil)
            #expect(unknown.hits.isEmpty && unknown.unknownFilter == "status “opne”")
            let known = try await find("status:open zebra", nil)
            #expect(known.hits.isEmpty && known.unknownFilter == nil)
            for text in ["\"", ":", "a:", "%", "\\", "type:", "'); --", "* OR NEAR(", ".", "...", "\"\"\""] { _ = try await find(text, nil) }
        }
    }

    @Test func anEmojiOnItsOwn() async throws {
        let vault = try vault()
        try vault.write("Scratch/h.md", "# Trip 🐦\n\nnothing\n", modified: Self.day)
        try vault.write("Scratch/i.md", "# Later\n\nI ❤️ this 🐦 and 👍🏽\n", modified: Self.day.addingTimeInterval(90 * 86_400))
        try vault.write("Scratch/🦉.md", "# Owl\n", modified: Self.day)
        try vault.write("Clipboard/j.md", "🐦\n")
        let (_, reader) = try await vault.built()
        let files = NoteFiles(vaultRoot: vault.root, databaseURL: vault.index)
        for find in [{ try await reader.find($0) }, { try await files.find($0) }] as [(String) async throws -> PersonAnswer] {
            #expect(try await find("🐦").hits.map(\.path) == ["Scratch/h.md", "Scratch/i.md"], "the title first")
            let heart = try await find("❤").hits
            #expect(heart.map(\.path) == ["Scratch/i.md"] && heart.first?.matches.isEmpty == false)
            #expect(try await find("❤️").hits.map(\.path) == ["Scratch/i.md"])
            #expect(try await find("🐦 👍").hits.map(\.path) == ["Scratch/i.md"])
            #expect(try await find("🦉").hits.map(\.path) == ["Scratch/🦉.md"])
            #expect(try await find("🚲").hits.isEmpty)
        }
        // An AI's search is as it was.
        for includePrivate in [true, false] { #expect(try await reader.search(query: "🐦", includePrivate: includePrivate).isEmpty) }
        let text = "a 🐦 b 🐦"
        #expect(FoundWords(["🐦"]).ranges(in: text).map { (text as NSString).substring(with: $0) } == ["🐦", "🐦"])
    }

    @Test func aFileByItsWholeName() async throws {
        let vault = try vault()
        try vault.write("Papers/River map.png", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]))
        let (_, reader) = try await vault.built()
        #expect(try await reader.find("river map.png").hits.map(\.path) == ["Papers/River map.png"])
        #expect(try await reader.find("river type:image").hits.map(\.path) == ["Papers/River map.png"])
    }

    /// Opened long ago and written to today: that is today.
    @Test func whatWasTouchedLastIsFirst() async throws {
        let vault = try vault()
        let (store, reader) = try await vault.built()
        try await store.markOpened(path: "Scratch/d.md", at: Self.day)
        try await store.markOpened(path: "Scratch/a.md", at: Self.day.addingTimeInterval(40 * 86_400))
        #expect(try await reader.find("").hits.prefix(2).map(\.path) == ["Scratch/a.md", "Scratch/d.md"])
    }

    /// The files fall back to what they say now, changed or gone.
    @Test func filesAreReadAgainWhenTheyChange() async throws {
        let vault = try vault()
        let files = NoteFiles(vaultRoot: vault.root, databaseURL: vault.index)
        #expect(try await files.find("osprey").hits.isEmpty)
        try vault.write("Scratch/a.md", "# Osprey\n")
        try FileManager.default.removeItem(at: vault.url("Scratch/b.md"))
        #expect(try await files.find("osprey").hits.map(\.path) == ["Scratch/a.md"])
        #expect(try await files.find("heron").hits.count == 4)
        let held = await files.held
        #expect(!held.contains("Scratch/b.md") && held.count == 6)
        #expect(!FileManager.default.fileExists(atPath: vault.index.path))
    }

    @Test func foundWordsAreWhereTheyAre() {
        let text = "Blåbær 🐦 jump box, JUMP-BOX and jumper"
        let found = FoundWords(["jump"]).ranges(in: text).map { (text as NSString).substring(with: $0) }
        #expect(found == ["jump", "JUMP", "jumper"])
        #expect(FoundWords(["\"jump box\""]).ranges(in: text).count == 2)
        #expect(FoundWords([]).ranges(in: text).isEmpty)
    }

    @Test func theWatcherHandsOnWhatChanged() async throws {
        let vault = try vault()
        let seen = Mutex<Set<String>>([])
        let watcher = IndexWatcher(store: vault.store(), vaultRoot: vault.root) { _ in } onPaths: { paths in seen.withLock { $0.formUnion(paths) } }
        watcher.start()
        // It starts listening some time after `start`.
        #expect(try await eventually {
            try vault.write("Scratch/new.md", UUID().uuidString)
            return seen.withLock { $0.contains("Scratch/new.md") }
        })
        await watcher.stop()
    }
}
