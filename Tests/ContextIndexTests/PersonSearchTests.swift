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

    /// The words in a title, then a note that begins with them, then the rest.
    /// What has only some of the words is last.
    @Test func thePhraseInATitleOrTheFirstLinesWins() async throws {
        let vault = try TempVault()
        func write(_ path: String, _ text: String, _ days: Double) throws { try vault.write(path, text, modified: Self.day.addingTimeInterval(days * 86_400)) }
        let filler = (1...20).map { "Line \($0).\n" }.joined()
        try write("a.md", "# The jump box list\n\nnothing\n", 1)
        try write("b.md", "# Box for a jump\n\nnothing\n", 2)
        try write("c.md", "# Kickoff\n\nwho owns the jump box?\n", 3)
        try write("d.md", "# Long\n\n\(filler)the jump box is here\n", 9)
        try write("e.md", "# Hosts\n\nlk-jump-01\n", 20)
        try write("f.md", "# Nothing\n\nof it\n", 30)
        try write("g.md", "# Jump box\n", 0)
        let (_, reader) = try await vault.built()
        let files = NoteFiles(vaultRoot: vault.root, databaseURL: vault.index)
        for find in [{ try await reader.find($0) }, { try await files.find($0) }] as [(String) async throws -> PersonAnswer] {
            let hits = try await find("jump box").hits
            #expect(hits.map(\.path) == ["g.md", "a.md", "b.md", "c.md", "d.md", "e.md"])
            #expect(hits.last?.snippet == "lk-jump-01" && hits.last?.matches == [SnippetMatch(location: 3, length: 4)])
            // One word says it all or nothing.
            #expect(try await find("boxes").hits.isEmpty)
        }
        // An AI's search still needs every word.
        #expect(try await !reader.search(query: "jump box", includePrivate: true).contains { $0.path == "e.md" })
    }

    /// The name first; on equal terms skills, voices, prompts, rules, packs.
    @Test func forTheAIsTheBestNameIsFirstAndSkillsGoBeforePacks() async throws {
        let vault = try TempVault()
        func write(_ path: String, _ text: String, _ days: Double) throws { try vault.write(path, text, modified: Self.day.addingTimeInterval(days * 86_400)) }
        func skill(_ name: String, _ more: String = "") -> String { "---\nname: \(name)\ndescription: For the report.\n\(more)---\n# \(name)\n" }
        try write("Skills/client-report/SKILL.md", skill("client-report", "metadata:\n  context-tags: report, retest\n  context-folders: Clients\n"), 1)
        try write("Skills/severity-words/SKILL.md", skill("severity-words"), 2)
        try write("Skills/broken/SKILL.md", "---\nname: another\ndescription: For the report.\nmetadata:\n  context-tags: report\n---\n", 0)
        try write("v.md", "---\ntype: voice\n---\n# How I write\n\nFor the report.\n", 3)
        try write("p.md", "---\ntype: prompt\n---\n# Ask\n\nFor the report.\n", 4)
        try write("AGENTS.md", "# Rules\n\nFor the report.\n", 5)
        try write("k.md", "---\ntype: pack\n---\n# Larkspur\n\nFor the report.\n", 6)
        let (_, reader) = try await vault.built()
        let files = NoteFiles(vaultRoot: vault.root, databaseURL: vault.index)
        for answer in [try await reader.find("report", aiKinds: AIFileKind.all), try await files.find("report", aiKinds: AIFileKind.all)] {
            #expect(answer.hits.map(\.path) == ["Skills/client-report/SKILL.md", "Skills/severity-words/SKILL.md", "Skills/broken/SKILL.md", "v.md", "p.md", "AGENTS.md", "k.md"])
            #expect(answer.hits.map(\.comesWith) == [["#report", "#retest", "Clients/"], [], [], [], [], [], []], "one that is not right comes with nothing")
        }
        let listed = try await reader.find("", aiKinds: [.skill])
        #expect(listed.hits.first { $0.path == "Skills/client-report/SKILL.md" }?.comesWith.count == 3)
    }

    private struct Paged: DocumentReader {
        var formats: Set<DocumentFormat> { [.pdf, .sqlite] }
        func passages(of file: DocumentFile) async throws -> [Passage] {
            func made(_ parts: [(String, String)]) -> [Passage] {
                parts.enumerated().map { Passage(id: Passage.id("p", 1, $0 + 1), text: $1.1, place: $1.0) }
            }
            // "e" and an accent of its own: stored as one character.
            return file.format == .pdf
                ? made([("Page 1", "Cafe\u{301} Larkspur"), ("Page 2", "a box"), ("Page 3", "3. Access"), ("Page 3, part 2", "It has one jump box in the DMZ.\n"), ("Page 4", "A jump box again")])
                : made([("hosts", "hosts has 2 rows"), ("hosts, sample rows", "Sample rows from hosts:\nname: lk-web-01; notes: web\nname: lk-jump-01; notes: DMZ")])
        }
    }

    @Test func aPageOrATableSaysWhereTheWordsAre() async throws {
        let vault = try TempVault()
        try vault.write("Offer.pdf", "%PDF-1.4\n")
        try vault.write("hosts.sqlite", Data("SQLite format 3\0".utf8) + Data(repeating: 0, count: 100))
        let registry = DocumentRegistry.standard.adding(Paged())
        let store = vault.store(registry: registry)
        try await store.rebuild()
        let reader = vault.reader(registry: registry)
        func rows(_ text: String) async throws -> [String: String] {
            Dictionary(try await reader.find(text).hits.map { hit in
                for match in hit.matches {
                    let from = hit.snippet.index(hit.snippet.startIndex, offsetBy: match.location)
                    let word = hit.snippet[from..<hit.snippet.index(from, offsetBy: match.length)]
                    #expect(["jump box", "jump", "box", "Larkspur"].contains(String(word)), "\(word)")
                }
                #expect(!hit.matches.isEmpty)
                return (hit.path, hit.snippet)
            }, uniquingKeysWith: { first, _ in first })
        }
        // The page with both words together, not the first with one of them.
        #expect(try await rows("jump box") == ["Offer.pdf": "Page 3: one jump box in the DMZ.", "hosts.sqlite": "hosts: lk-jump-01"])
        #expect(try await rows("larkspur") == ["Offer.pdf": "Page 1: Café Larkspur"])
        // Read again and gone again: nothing old is left behind.
        try await store.rebuild()
        #expect(try await rows("jump") == ["Offer.pdf": "Page 3: one jump box in the DMZ.", "hosts.sqlite": "hosts: lk-jump-01"])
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
