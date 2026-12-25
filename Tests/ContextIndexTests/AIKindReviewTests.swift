import ContextDomain
import ContextSQLite
import ContextVault
import Foundation
import Testing
@testable import ContextIndex

/// Found in review of the AI kinds: marks, privacy on every path, moves and
/// the plans of the searches.
@Suite struct AIKindReviewTests {
    private func prompt(_ extra: String = "", _ body: String = "keptword body") -> String { "---\ntype: prompt\n\(extra)---\n# Heading\n\n\(body)\n" }

    private func leaveOut(_ vault: TempVault, _ name: String, _ ids: [String]) throws {
        let hash = try DocumentFile(reading: vault.url(name)).hash
        try CompanionStore(base: BaseVault(root: vault.root), linkedFolders: [])
            .save(.leaveOut(ids, fileHash: hash), for: vault.url(name), basedOn: nil)
    }

    private func tool(_ vault: TempVault, marks: [String: LeaveOut] = [:]) -> ToolSearch {
        ToolSearch(vaultRoot: vault.root, databaseURL: vault.index, registry: .standard) { path, _ in
            guard !NotePrivacy.isPrivate(contentsOf: vault.url(path)), let file = try? DocumentFile(reading: vault.url(path)) else { return nil }
            return ToolSearch.Allowed(file: file, path: path, marks: marks[path] ?? .nothing) { true }
        }
    }

    /// Everything an AI could be given, by every way in.
    private func shownToAI(_ reader: IndexReader, _ word: String) async throws -> [String] {
        var out: [String] = []
        out += try await reader.aiItems(includePrivate: false).map { "aiItems \($0.path)" }
        for kind in AIFileKind.allCases {
            out += try await reader.aiItems(includePrivate: false, limit: 1, aiKinds: [kind]).map { "aiItems.\(kind) \($0.path)" }
            out += try await reader.search(query: "", includePrivate: false, limit: 1, aiKinds: [kind]).map { "empty.\(kind) \($0.path)" }
            out += try await reader.search(query: word, includePrivate: false, limit: 1, aiKinds: [kind]).map { "word.\(kind) \($0.path)" }
        }
        out += try await reader.search(query: word, includePrivate: false).map { "word \($0.path)" }
        out += try await reader.search(query: "type:note", includePrivate: false).map { "type \($0.path)" }
        out += try await reader.recentItems(includePrivate: false, calendar: Calendar(identifier: .gregorian)).flatMap(\.items).map { "recent \($0.path)" }
        return out
    }

    @Test(arguments: ["Skills/hush/SKILL.md", "p.md", "v.md", "k.md", "AGENTS.md", "Repo/CLAUDE.md"], 0..<5)
    func aPrivateOneIsNeverGivenToAnAI(_ path: String, _ way: Int) async throws {
        let vault = try TempVault()
        let type = ["p.md": "type: prompt\n", "v.md": "type: voice\n", "k.md": "type: pack\n"][path] ?? ""
        func text(_ extra: String, _ body: String = "") -> String { "---\nname: hush\n\(type)\(extra)---\n# Hushtitle\n\nhushword \(body)\n" }
        try vault.write(path, text(""))
        let (store, reader) = try await vault.built()
        #expect(try await shownToAI(reader, "hushword").count >= 7)

        switch way {
        case 0: try vault.write(path, text("private: true\n"))
        case 1: try vault.write(path, text("tags: [a, private]\n"))
        case 2: try vault.write(path, text("", "#private"))
        case 3: try vault.write(path + ".md", "---\nprivate: true\n---\n")
        default: // A companion with marks for these bytes that is itself private.
            try leaveOut(vault, path, ["t1#2"])
            let companion = vault.url(path + ".md")
            let old = try String(contentsOf: companion, encoding: .utf8)
            try old.replacingOccurrences(of: "---\n", with: "---\nprivate: true\n", range: old.startIndex..<old.index(old.startIndex, offsetBy: 4))
                .write(to: companion, atomically: true, encoding: .utf8)
        }
        // Before the index knows, after it does, and after it is made again.
        for round in 0..<3 {
            let shown = try await shownToAI(reader, "hushword").filter { $0.hasSuffix(" " + path) }
            #expect(shown.isEmpty, "way \(way), round \(round): \(shown)")
            if way < 3 {
                let answer = try await tool(vault).search("hushword", limit: 1, seconds: 3_600)
                #expect(answer.hits.isEmpty && !answer.hasMore)
            }
            if round == 0 { try await store.update([path, path + ".md"]) } else { try await store.rebuild() }
        }
    }

    /// A private one takes no place: with a limit of one, the next is given.
    @Test func aPrivateOneTakesNoPlace() async throws {
        let vault = try TempVault()
        for n in 0..<60 { try vault.write("p\(n).md", prompt(), modified: Date(timeIntervalSince1970: 1_700_000_000 + Double(n))) }
        let (_, reader) = try await vault.built()
        for n in 1..<60 { try vault.write("p\(n).md", prompt("private: true\n")) }
        #expect(try await reader.aiItems(includePrivate: false, limit: 1).map(\.path) == ["p0.md"])
        #expect(try await reader.search(query: "keptword", includePrivate: false, limit: 1, aiKinds: [.prompt]).map(\.path) == ["p0.md"])
    }

    @Test func aRetypedOneIsNotGivenUnderItsOldKind() async throws {
        let vault = try TempVault()
        try vault.write("a.md", prompt())
        let (_, reader) = try await vault.built()
        try vault.write("a.md", "---\ntype: voice\n---\nkeptword\n")
        #expect(try await reader.aiItems(includePrivate: false, aiKinds: [.prompt]).isEmpty)
        #expect(try await reader.search(query: "keptword", includePrivate: false, aiKinds: [.prompt]).isEmpty)
        #expect(try await reader.aiItems(includePrivate: false).map(\.aiKind) == [.voice])
    }

    // MARK: - Parts left out

    /// The folder's name is in the path, so marks don't take it away.
    @Test func aSkillWithPartsLeftOutKeepsItsName() async throws {
        let vault = try TempVault()
        try vault.write("Skills/quokka/SKILL.md", "---\nname: quokka\n---\n\n# Leftword\n\nkeptword\n")
        try leaveOut(vault, "Skills/quokka/SKILL.md", ["t1#2"])
        let (_, reader) = try await vault.built()
        let hits = try await reader.search(query: "keptword", includePrivate: false, aiKinds: [.skill])
        #expect(hits.map(\.title) == ["quokka"])
        #expect(try await reader.search(query: "leftword", includePrivate: false, aiKinds: [.skill]).isEmpty)
    }

    /// The kind is a word of the front matter. Left out means left out.
    @Test func aKindThatWasLeftOutIsNotTold() async throws {
        let vault = try TempVault()
        try vault.write("a.md", prompt())
        try leaveOut(vault, "a.md", ["t1#1"])
        let (_, reader) = try await vault.built()
        #expect(try await reader.aiItems(includePrivate: false).isEmpty)
        #expect(try await reader.search(query: "keptword", includePrivate: false).map(\.aiKind) == [nil])
        let marks = LeaveOut(ids: ["t1#1"], sourceHash: try DocumentFile(reading: vault.url("a.md")).hash)
        let answer = try await tool(vault, marks: ["a.md": marks]).search("keptword", limit: 5, seconds: 3_600)
        #expect(answer.hits.map(\.kind) == ["note"])
        // Another part left out: the kind may be told.
        try vault.write("b.md", prompt("", "leftword\n\notherword"))
        let others = LeaveOut(ids: ["t1#3"], sourceHash: try DocumentFile(reading: vault.url("b.md")).hash)
        let other = try await tool(vault, marks: ["b.md": others]).search("otherword", limit: 5, seconds: 3_600)
        #expect(other.hits.map(\.kind) == ["prompt"])
    }

    // MARK: - The tool's answer

    @Test func aByteOrderMarkDoesNotHideTheKind() async throws {
        let vault = try TempVault()
        try vault.write("a.md", Data([0xEF, 0xBB, 0xBF]) + Data(prompt().utf8))
        let (_, reader) = try await vault.built()
        #expect(try await reader.aiItems(includePrivate: false).map(\.aiKind) == [.prompt])
        #expect(try await tool(vault).search("keptword", limit: 5, seconds: 3_600).hits.map(\.kind) == ["prompt"])
    }

    /// Words are matched after keys are covered, a folder's name included, or
    /// an AI could guess one letter by letter.
    @Test func aKeyInASkillsNameCannotBeGuessed() async throws {
        let vault = try TempVault()
        let key = "ghp_" + "a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8"
        try vault.write("Skills/\(key)/SKILL.md", "---\nname: x\n---\nkeptword\n")
        _ = try await vault.built()
        #expect(try await tool(vault).search("a1B2", limit: 5, seconds: 3_600).hits.isEmpty)
        #expect(try await tool(vault).search("ghp_a1B2", limit: 5, seconds: 3_600).hits.isEmpty)
        let hit = try #require(try await tool(vault).search("keptword", limit: 5, seconds: 3_600).hits.first)
        #expect(!hit.title.contains("a1B2"))
    }

    // MARK: - Odd values

    @Test func oddTypes() async throws {
        let expected: [(String, AIFileKind?)] = [
            ("type: \"prompt\"", .prompt), ("type: 'Voice'", .voice), ("type: [\"pack\"]", .pack), ("type:\n  - prompt", .prompt),
            ("type:\n- prompt", .prompt), ("type: [prompt, voice]", nil), ("type: 5", nil), ("type: true", nil), ("type: null", nil),
            ("type: プロンプト", nil), ("type: prompts", nil), ("type: skill", nil), ("type: rules", nil), ("type: prompt: x", nil), ("type: {a: prompt}", nil),
            ("type: \"\"", nil), ("type: \"", nil), ("type: [", nil), ("type: |\n  prompt", nil), ("types: prompt", nil), ("種類: prompt", nil),
            ("題: 日本語\ntype: prompt", .prompt), ("TYPE: Prompt", .prompt),
        ]
        let vault = try TempVault()
        for (n, (line, _)) in expected.enumerated() {
            try vault.write("\(n).md", "---\n\(line)\n---\nbody\n")
            try vault.write("w\(n).md", "---\n\(line)\n---\nbody\n".replacingOccurrences(of: "\n", with: "\r\n"))
        }
        let (_, reader) = try await vault.built()
        let found = Dictionary(uniqueKeysWithValues: try await reader.aiItems(includePrivate: true).map { ($0.path, $0.aiKind) })
        for (n, (line, kind)) in expected.enumerated() {
            #expect((found["\(n).md"] ?? nil) == kind, "\(line)")
            #expect((found["w\(n).md"] ?? nil) == kind, "\(line), with Windows line ends")
        }
    }

    @Test func pathsThatAreAlmostASkill() async throws {
        let vault = try TempVault()
        for path in ["SKILL.md", "Skills/SKILL.md", "Skills/a/b/SKILL.md", "skills2/a/SKILL.md", "Skills/a/skill.md.md", "Skills/a/other.md", "Skills/SKILL.md.md",
                     "Agents.md", "AGENTS.markdown", "AGENTS.txt"] { try vault.write(path, "body\n") }
        try vault.write("Skills/日本語/SKILL.md", "body\n")
        try vault.write("Skills/big/SKILL.md", "body\n" + String(repeating: "0123456789abcde\n", count: 400_000))
        try vault.write("big.md", prompt("", String(repeating: "0123456789abcde\n", count: 400_000)))
        let (_, reader) = try await vault.built()
        #expect(Set(try await reader.aiItems(includePrivate: true).map(\.path)) == ["Skills/日本語/SKILL.md", "Skills/big/SKILL.md"])
        // Too large to be sure about.
        #expect(try await reader.aiItems(includePrivate: false).map(\.title) == ["日本語"])
    }

    // MARK: - Moves

    /// Every column of every table, but for row numbers and times of opening.
    private func contents(_ url: URL) throws -> [String] {
        let db = try SQLiteDatabase(path: url.path, readOnly: true, busyTimeoutMs: 60_000)
        defer { db.close() }
        func rows(_ sql: String) throws -> [String] { try db.query(sql).map { row in row.values.map { "\($0)" }.joined(separator: "|") } }
        return try rows("SELECT i.path, i.kind, i.title, i.title_fold, i.modified, i.size, i.hidden, i.companion, i.companion_of, i.ai_kind, i.stamp, i.hash, t.title, t.name, t.body FROM item i LEFT JOIN item_text t ON t.id = i.id ORDER BY i.path")
            + rows("SELECT i.path, p.key, p.text, p.fold, p.number FROM prop p JOIN item i ON i.id = p.item ORDER BY 1, 2, 3")
            + rows("SELECT i.path, l.target FROM link l JOIN item i ON i.id = l.source ORDER BY 1, 2")
    }

    @Test func movesLeaveTheSameIndexAsAFreshOne() async throws {
        let vault = try TempVault()
        try vault.write("Skills/one/SKILL.md", "---\nname: one\n---\n# One\n\n[[x]]\n")
        try vault.write("Skills/one/extra.md", prompt())
        try vault.write("Skills/two/SKILL.md", "# Two\n")
        try vault.write("Repo/AGENTS.md", "# Rules\n")
        let (store, _) = try await vault.built()
        let steps: [(String, String)] = [
            ("Skills/one", "Skills/uno"), ("Skills", "Old"), ("Old", "skills"), ("skills", "Skills"), ("Skills/uno", "Skills/Uno"),
            ("Skills/two/SKILL.md", "Skills/two/skill.md"), ("Skills/two/skill.md", "Skills/two/SKILL.md"), ("Skills/two/SKILL.md", "two.md"),
            ("Skills/Uno", "Uno"), ("Uno", "Skills/two/deep"), ("Skills/two/deep/SKILL.md", "Skills/two/SKILL.md"), ("Repo/AGENTS.md", "Repo/agents.md"),
            ("Repo/agents.md", "Repo/CLAUDE.md"), ("Repo", "Skills/repo"), ("Skills/repo/CLAUDE.md", "Skills/repo/SKILL.md"),
        ]
        for (n, (from, to)) in steps.enumerated() {
            try vault.rename(from, to)
            // Reported as the files, or as the folders they are in.
            try await store.update(n % 2 == 0 ? [from, to] : [(from as NSString).deletingLastPathComponent, (to as NSString).deletingLastPathComponent].map { $0.isEmpty ? from : $0 } + [to])
            let fresh = vault.folder.appendingPathComponent("fresh\(n)/index.sqlite")
            let other = IndexStore(databaseURL: fresh, vaultRoot: vault.root, registry: .standard)
            try await other.rebuild()
            #expect(try contents(vault.index) == contents(fresh), "\(from) to \(to)")
            await other.close()
        }
    }

    // MARK: - Two versions of Context

    /// The newer one trusts what is stored, so the older one must stop.
    @Test func anOpenStoreStopsWhenANewerOneTookOver() async throws {
        let vault = try TempVault()
        try vault.write("a.md", prompt())
        let (store, _) = try await vault.built()
        let raw = try SQLiteDatabase(path: vault.index.path, busyTimeoutMs: 60_000)
        defer { raw.close() }
        try raw.setUserVersion(IndexFile.schemaVersion + 1)
        try vault.write("b.md", prompt())
        await #expect(throws: IndexError.newerVersion) { try await store.update(["b.md"]) }
        await #expect(throws: IndexError.newerVersion) { try await store.rebuild() }
        await #expect(throws: IndexError.newerVersion) { try await store.markOpened(path: "a.md") }
        #expect(try raw.query("SELECT path FROM item").count == 1)
    }
}
