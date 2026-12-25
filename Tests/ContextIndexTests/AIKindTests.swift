import ContextDomain
import ContextSQLite
import ContextVault
import Foundation
import Testing
@testable import ContextIndex

/// Files that are for the person's AIs: how the index decides their kind,
/// stores it, filters by it, and keeps it right as files change.
@Suite struct AIKindTests {
    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + n * 86_400) }

    private func typed(_ type: String, _ body: String = "sharedword body") -> String {
        "---\ntype: \(type)\n---\n# Heading\n\n\(body)\n"
    }

    /// "path|document kind|AI kind|title|hidden" for every indexed file.
    private func dump(_ reader: IndexReader) async throws -> [String] {
        let sections = try await reader.recentItems(includePrivate: true, limit: 10_000, calendar: Calendar(identifier: .gregorian))
        return sections.flatMap(\.items).map {
            "\($0.path)|\($0.kind)|\($0.aiKind?.rawValue ?? "-")|\($0.title)|\($0.isHiddenFromAI ? 1 : 0)"
        }.sorted()
    }

    private func kinds(_ reader: IndexReader) async throws -> [String: AIFileKind?] {
        let sections = try await reader.recentItems(includePrivate: true, limit: 10_000, calendar: Calendar(identifier: .gregorian))
        return Dictionary(uniqueKeysWithValues: sections.flatMap(\.items).map { ($0.path, $0.aiKind) })
    }

    @Test func everyKindIsStoredAndReturned() async throws {
        let vault = try TempVault()
        try vault.write("Skills/client-report/SKILL.md", """
        ---
        name: client-report
        description: Write reports about quokkas for clients.
        ---

        # Client report

        zebra instructions sharedword
        """, modified: day(1))
        try vault.write("Notes/prompt1.md", typed("prompt"), modified: day(2))
        try vault.write("Notes/voice1.md", typed("voice"), modified: day(3))
        try vault.write("Notes/pack1.md", typed("pack"), modified: day(4))
        try vault.write("AGENTS.md", "# Rules\n\nsharedword\n", modified: day(5))
        try vault.write("Repo/CLAUDE.md", "# Claude rules\n\nsharedword\n", modified: day(6))
        try vault.write("Notes/plain.md", "# Plain\n\nsharedword\n", modified: day(7))
        let (_, reader) = try await vault.built()

        let found = try await kinds(reader)
        #expect(found["Skills/client-report/SKILL.md"] == .skill)
        #expect(found["Notes/prompt1.md"] == .prompt)
        #expect(found["Notes/voice1.md"] == .voice)
        #expect(found["Notes/pack1.md"] == .pack)
        #expect(found["AGENTS.md"] == .rules)
        #expect(found["Repo/CLAUDE.md"] == .rules)
        #expect(found["Notes/plain.md"] == .some(.none))
        #expect(found["Notes/plain.md"] != nil) // the file is there, kindless

        // All five together, and the document kind is untouched.
        let all = try await reader.aiItems(includePrivate: true, limit: 100)
        #expect(Set(all.map(\.path)) == [
            "Skills/client-report/SKILL.md", "Notes/prompt1.md", "Notes/voice1.md",
            "Notes/pack1.md", "AGENTS.md", "Repo/CLAUDE.md",
        ])
        #expect(all.first { $0.path == "Notes/prompt1.md" }?.kind == "note")
        #expect(all.first { $0.path == "Skills/client-report/SKILL.md" }?.title == "client-report")
    }

    @Test func firstMatchWins() async throws {
        let vault = try TempVault()
        try vault.write("Skills/s1/SKILL.md", "---\nname: s1\ntype: prompt\n---\n# S\n\nbody\n")
        try vault.write("Skills/s2/SKILL.md", "# S2\n\nbody\n")
        try vault.write("AGENTS.md", typed("voice"))
        try vault.write("CLAUDE.md", typed("pack"))
        let (_, reader) = try await vault.built()
        let found = try await kinds(reader)
        #expect(found["Skills/s1/SKILL.md"] == .skill)
        #expect(found["Skills/s2/SKILL.md"] == .skill)
        #expect(found["AGENTS.md"] == .voice)
        #expect(found["CLAUDE.md"] == .pack)
    }

    @Test func filteredSearchIncludingEmptyQueryNewestFirst() async throws {
        let vault = try TempVault()
        try vault.write("old-prompt.md", typed("prompt", "sharedword old"), modified: day(1))
        try vault.write("new-prompt.md", typed("prompt", "sharedword new"), modified: day(9))
        try vault.write("mid-voice.md", typed("voice", "sharedword middle"), modified: day(5))
        try vault.write("plain.md", "# Plain\n\nsharedword\n", modified: day(20))
        let (_, reader) = try await vault.built()

        // Empty query in the reader search.
        let prompts = try await reader.search(query: "", includePrivate: true, limit: 100, aiKinds: [.prompt])
        #expect(prompts.map(\.path) == ["new-prompt.md", "old-prompt.md"])
        #expect(prompts.allSatisfy { $0.aiKind == .prompt })

        // Empty query through aiItems, with a limit.
        let restrained = try await reader.aiItems(includePrivate: true, limit: 1, aiKinds: [.prompt])
        #expect(restrained.map(\.path) == ["new-prompt.md"])

        // Words, filtered to one kind, and to all five.
        let voiced = try await reader.search(query: "sharedword", includePrivate: true, limit: 100, aiKinds: [.voice])
        #expect(voiced.map(\.path) == ["mid-voice.md"])
        let everything = try await reader.search(query: "sharedword", includePrivate: true, limit: 100, aiKinds: AIFileKind.all)
        #expect(Set(everything.map(\.path)) == ["old-prompt.md", "new-prompt.md", "mid-voice.md"])

        // The finder's search, empty and with words.
        let listed = try await reader.find("", aiKinds: [.prompt, .voice])
        #expect(listed.hits.map(\.path) == ["new-prompt.md", "mid-voice.md", "old-prompt.md"])
        let wordy = try await reader.find("sharedword", aiKinds: [.voice])
        #expect(wordy.hits.map(\.path) == ["mid-voice.md"])

        // An empty set of kinds matches nothing, either way.
        #expect(try await reader.search(query: "", includePrivate: true, limit: 100, aiKinds: []).isEmpty)
        #expect(try await reader.aiItems(includePrivate: true, limit: 100, aiKinds: []).isEmpty)
        #expect(try await reader.find("sharedword", aiKinds: []).hits.isEmpty)

        // Without the filter, an empty query answers nothing, as before;
        // a type filter alone lists by recency, newest plain note first.
        #expect(try await reader.search(query: "", includePrivate: true, limit: 3).isEmpty)
        #expect(try await reader.search(query: "type:note", includePrivate: true, limit: 3).map(\.path).first == "plain.md")
    }

    @Test func skillFoundByNameAndDescriptionWords() async throws {
        let vault = try TempVault()
        try vault.write("Skills/client-report/SKILL.md", """
        ---
        name: client-report
        description: Write reports about quokkas and tardigrades.
        ---

        # Client report

        Body words about invoices.
        """)
        try vault.write("Notes/prompt1.md", typed("prompt", "quokka mentioned here too"))
        let (_, reader) = try await vault.built()

        // A word only in the description finds the skill, and no other kind
        // sneaks in unless asked.
        let byDescription = try await reader.search(query: "tardigrades", includePrivate: true, limit: 100, aiKinds: [.skill])
        #expect(byDescription.map(\.path) == ["Skills/client-report/SKILL.md"])
        #expect(byDescription.first?.title == "client-report")

        // By name.
        let byName = try await reader.search(query: "client", includePrivate: true, limit: 100, aiKinds: [.skill])
        #expect(byName.map(\.path) == ["Skills/client-report/SKILL.md"])

        // Both kinds together find both files for a shared word.
        let both = try await reader.search(query: "quokka", includePrivate: true, limit: 100, aiKinds: [.skill, .prompt])
        #expect(Set(both.map(\.path)) == ["Skills/client-report/SKILL.md", "Notes/prompt1.md"])

        // The finder's fallback without an index agrees.
        let files = NoteFiles(vaultRoot: vault.root, databaseURL: vault.index)
        let fallback = try await files.find("tardigrades", aiKinds: [.skill])
        #expect(fallback.hits.map(\.path) == ["Skills/client-report/SKILL.md"])
        #expect(fallback.hits.first?.title == "client-report")
        #expect(fallback.hits.first?.aiKind == .skill)
        let fallbackList = try await files.find("", aiKinds: AIFileKind.all)
        #expect(Set(fallbackList.hits.map(\.path)) == ["Skills/client-report/SKILL.md", "Notes/prompt1.md"])
    }

    @Test func brokenSkillsAreSkillsWithTheFolderName() async throws {
        let vault = try TempVault()
        // No front matter at all.
        try vault.write("Skills/no-front/SKILL.md", "# A Heading\n\nbodytext here\n")
        // A name that is not the folder's name.
        try vault.write("Skills/mismatch/SKILL.md", "---\nname: other-name\ndescription: Something short.\n---\n# Mismatch\n\nbodytext here\n")
        // A description far over the 1,024 character limit.
        let long = String(repeating: "filler ", count: 900) + "extremelylongdescword"
        try vault.write("Skills/longdesc/SKILL.md", "---\nname: longdesc\ndescription: \(long)\n---\n# Long\n\nbodytext here\n")
        // A name far over the 64 character limit.
        try vault.write("Skills/tiny/SKILL.md", "---\nname: \(String(repeating: "a", count: 5_000))\ndescription: Short.\n---\n# Tiny\n\nbodytext here\n")
        let (_, reader) = try await vault.built()

        let found = try await kinds(reader)
        for folder in ["no-front", "mismatch", "longdesc", "tiny"] {
            #expect(found["Skills/\(folder)/SKILL.md"] == .skill)
        }
        let listed = try await reader.aiItems(includePrivate: true, limit: 100, aiKinds: [.skill])
        #expect(Set(listed.map(\.title)) == ["no-front", "mismatch", "longdesc", "tiny"])

        // Still findable: by a body word, and by a word in the long description.
        #expect(try await reader.search(query: "bodytext", includePrivate: true, limit: 100, aiKinds: [.skill]).count == 4)
        #expect(try await reader.search(query: "extremelylongdescword", includePrivate: true, limit: 100, aiKinds: [.skill]).map(\.path) == ["Skills/longdesc/SKILL.md"])
    }

    @Test func hostileFrontMatterDoesNotCrashOrInventKinds() async throws {
        let vault = try TempVault()
        try vault.write("list.md", "---\ntype: [prompt]\n---\nhostileword body\n")
        try vault.write("unclosed.md", "---\ntype: prompt\nhostileword body without a closing fence\n")
        try vault.write("duplicate.md", "---\ntype: voice\ntype: pack\n---\nhostileword body\n")
        try vault.write("caps.md", "---\nType: PROMPT\n---\nhostileword body\n")
        try vault.write("spaced.md", "---\ntype:   pack  \n---\nhostileword body\n")
        try vault.write("empty.md", "---\ntype:\n---\nhostileword body\n")
        try vault.write("nested.md", "---\nmeta:\n  type: prompt\n---\nhostileword body\n")
        try vault.write("binary.md", Data([0xFE, 0xFF]) + Data("type: prompt hostileword".utf8))
        let (_, reader) = try await vault.built()
        let found = try await kinds(reader)
        #expect(found["list.md"] == .prompt)
        #expect(found["unclosed.md"] == .some(.none))
        #expect(found["duplicate.md"] == .voice)
        #expect(found["caps.md"] == .prompt)
        #expect(found["spaced.md"] == .pack)
        #expect(found["empty.md"] == .some(.none))
        #expect(found["nested.md"] == .some(.none))
        #expect(found["binary.md"] == .some(.none))
        // Whatever the kinds, the words are still searched for the person.
        #expect(try await reader.find("hostileword").hits.count >= 7)
    }

    @Test func kindFollowsEditsRenamesAndRemoval() async throws {
        let vault = try TempVault()
        try vault.write("note.md", typed("prompt", "changingword"))
        let (store, reader) = try await vault.built()
        #expect(try await kinds(reader)["note.md"] == .prompt)

        // Retyped.
        try vault.write("note.md", typed("voice", "changingword"))
        try await store.update(["note.md"])
        #expect(try await kinds(reader)["note.md"] == .voice)

        // Type removed.
        try vault.write("note.md", "# Heading\n\nchangingword\n")
        try await store.update(["note.md"])
        #expect(try await kinds(reader)["note.md"] == .some(.none))
        #expect(try await reader.aiItems(includePrivate: true, limit: 100, aiKinds: [.voice]).isEmpty)

        // Renamed into a rules file, then out of it.
        try vault.rename("note.md", "AGENTS.md")
        try await store.update(["note.md", "AGENTS.md"])
        #expect(try await kinds(reader)["AGENTS.md"] == .rules)
        try vault.rename("AGENTS.md", "notes.md")
        try await store.update(["AGENTS.md", "notes.md"])
        #expect(try await kinds(reader)["notes.md"] == .some(.none))

        // Renamed into a skill.
        try FileManager.default.createDirectory(at: vault.url("Skills/moved"), withIntermediateDirectories: true)
        try vault.rename("notes.md", "Skills/moved/SKILL.md")
        try await store.update(["notes.md", "Skills/moved/SKILL.md"])
        #expect(try await kinds(reader)["Skills/moved/SKILL.md"] == .skill)
        #expect(try await reader.aiItems(includePrivate: true, aiKinds: [.skill]).first?.title == "moved")

        // Renamed away from a skill loses the kind; deleted loses the file.
        try vault.rename("Skills/moved/SKILL.md", "notes.md")
        try await store.update(["Skills/moved/SKILL.md", "notes.md"])
        #expect(try await kinds(reader)["notes.md"] == .some(.none))
        try FileManager.default.removeItem(at: vault.url("notes.md"))
        try await store.update(["notes.md"])
        #expect(try await kinds(reader)["notes.md"] == nil)
        #expect(try await kinds(reader).keys.contains("notes.md") == false)
    }

    @Test func privateKindsStayCorrectForThePersonAndVanishForAnAI() async throws {
        let vault = try TempVault()
        try vault.write("secret-prompt.md", "---\ntype: prompt\n---\n# Prompt\n\nsecretpromptword\n", modified: day(1))
        let (store, reader) = try await vault.built()
        #expect(try await reader.search(query: "secretpromptword", includePrivate: false, aiKinds: [.prompt]).count == 1)

        // Turning private, before the next update: an AI search looks again.
        try vault.write("secret-prompt.md", "---\ntype: prompt\nprivate: true\n---\n# Prompt\n\nsecretpromptword\n", modified: day(2))
        #expect(try await reader.search(query: "secretpromptword", includePrivate: false, aiKinds: [.prompt]).isEmpty)
        #expect(try await reader.aiItems(includePrivate: false, aiKinds: [.prompt]).isEmpty)

        // After the update the person still finds it, marked hidden, also under
        // "For my AIs": that is their own view, and no AI gets anything from it.
        try await store.update(["secret-prompt.md"])
        let person = try await reader.find("secretpromptword")
        #expect(person.hits.map(\.path) == ["secret-prompt.md"])
        #expect(person.hits.first?.item.isHiddenFromAI == true)
        #expect(person.hits.first?.item.aiKind == .prompt)
        let own = try await reader.find("secretpromptword", aiKinds: [.prompt])
        #expect(own.hits.map(\.path) == ["secret-prompt.md"])
        #expect(own.hits.first?.item.isHiddenFromAI == true)
        #expect(try await reader.search(query: "secretpromptword", includePrivate: false).isEmpty)

        // Un-privating brings it back for an AI, kind and all.
        try vault.write("secret-prompt.md", typed("prompt", "secretpromptword"), modified: day(3))
        try await store.update(["secret-prompt.md"])
        #expect(try await reader.search(query: "secretpromptword", includePrivate: false, aiKinds: [.prompt]).count == 1)
    }

    @Test func toolSearchUsesTheExistingKindField() async throws {
        let vault = try TempVault()
        try vault.write("plain.md", "# Plain\n\ntoolword\n", modified: day(1))
        try vault.write("prompt.md", typed("prompt", "toolword"), modified: day(2))
        try vault.write("Skills/doer/SKILL.md", "---\nname: doer\ndescription: toolword skill\n---\n# Doer\n\nbody\n", modified: day(3))
        try vault.write("secret.md", "---\ntype: prompt\nprivate: true\n---\ntoolword\n", modified: day(4))
        _ = try await vault.built()
        let search = ToolSearch(vaultRoot: vault.root, databaseURL: vault.index, registry: .standard) { path, _ in
            guard !NotePrivacy.isPrivate(contentsOf: vault.url(path)),
                  let file = try? DocumentFile(reading: vault.url(path)) else { return nil }
            return ToolSearch.Allowed(file: file, path: path, marks: .nothing) { true }
        }
        let answer = try await search.search("toolword", limit: 10, seconds: 60)
        let byPath = Dictionary(uniqueKeysWithValues: answer.hits.map { ($0.path, $0) })
        #expect(byPath["plain.md"]?.kind == "note")
        #expect(byPath["plain.md"]?.aiKind == nil)
        #expect(byPath["prompt.md"]?.kind == "prompt")
        #expect(byPath["prompt.md"]?.aiKind == .prompt)
        #expect(byPath["Skills/doer/SKILL.md"]?.kind == "skill")
        #expect(byPath["Skills/doer/SKILL.md"]?.title == "doer")
        #expect(byPath["secret.md"] == nil)

        // A kind file the index has not seen yet is found from the file
        // itself, with its kind.
        try vault.write("late-voice.md", typed("voice", "toolword"), modified: day(9))
        let later = try await search.search("toolword", limit: 10, seconds: 60)
        #expect(later.hits.first { $0.path == "late-voice.md" }?.kind == "voice")
    }

    @Test func olderIndexRebuildsItself() async throws {
        let vault = try TempVault()
        try vault.write("prompt.md", typed("prompt", "oldindexword"))
        try FileManager.default.createDirectory(at: vault.index.deletingLastPathComponent(), withIntermediateDirectories: true)
        let raw = try SQLiteDatabase(path: vault.index.path, busyTimeoutMs: 500)
        try raw.setUserVersion(5)
        raw.close()

        let reader = vault.reader()
        do {
            _ = try await reader.search(query: "oldindexword", includePrivate: true)
            Issue.record("an older index should say notBuilt, not answer")
        } catch let error as IndexError {
            #expect(error == .notBuilt)
        }

        let store = vault.store()
        try await store.rebuild()
        #expect(try await reader.search(query: "oldindexword", includePrivate: false, aiKinds: [.prompt]).map(\.path) == ["prompt.md"])
        let check = try SQLiteDatabase(path: vault.index.path, busyTimeoutMs: 500)
        #expect(try check.userVersion() == IndexFile.schemaVersion)
        check.close()
    }

    /// A small deterministic generator, so the sequence below is the same
    /// on every run and every Mac.
    private struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &*= 6_364_136_223_846_793_005
            state &+= 1_442_695_040_888_963_407
            return state >> 32
        }
    }

    @Test func randomEditsLeaveTheSameIndexAsAFreshBuild() async throws {
        let vault = try TempVault()
        let (store, reader) = try await vault.built()
        var rng = SeededRandom(state: 0xC0FFEE)
        let pool = ["a.md", "B.md", "Skills/s1/SKILL.md", "Skills/s2/SKILL.md",
                    "AGENTS.md", "sub/CLAUDE.md", "sub/prompt.md", "notes/n1.md"]
        let types: [String?] = [nil, "prompt", "voice", "pack", "note", "PROMPT"]
        let words = ["alpha", "beta", "gamma", "delta"]
        func content(_ n: Int) -> String {
            let type = types[Int(rng.next() % UInt64(types.count))]
            let isPrivate = rng.next() % 5 == 0
            let word = words[Int(rng.next() % UInt64(words.count))]
            var text = ""
            if rng.next() % 4 != 0 {
                text += "---\n"
                if poolPathIsSkill(n) {
                    text += "name: \(["s1", "other"][Int(rng.next() % 2)])\ndescription: \(word) skill words\n"
                }
                if let type { text += "type: \(type)\n" }
                if isPrivate { text += "private: true\n" }
                text += "---\n"
            }
            return text + "# Title \(n % 7)\n\n\(word) body \(n % 11)\n"
        }
        func poolPathIsSkill(_ n: Int) -> Bool { pool[n % pool.count].hasPrefix("Skills/") }

        func freshDump() async throws -> [String] {
            let folder = vault.folder.appendingPathComponent("fresh-\(UUID().uuidString)")
            let url = folder.appendingPathComponent("index.sqlite")
            let fresh = IndexStore(databaseURL: url, vaultRoot: vault.root, registry: .standard)
            try await fresh.rebuild()
            let freshReader = IndexReader(databaseURL: url, vaultRoot: vault.root, registry: .standard)
            let dump = try await dump(freshReader)
            await freshReader.close()
            try? FileManager.default.removeItem(at: folder)
            return dump
        }

        let operations = 3_000
        for n in 0..<operations {
            let path = pool[Int(rng.next() % UInt64(pool.count))]
            let modified = Date(timeIntervalSince1970: 1_800_000_000 + Double(n))
            switch rng.next() % 6 {
            case 0, 1: // create or edit, retype included
                try vault.write(path, content(n), modified: modified)
                try await store.update([path])
            case 2: // delete
                if FileManager.default.fileExists(atPath: vault.url(path).path) {
                    try FileManager.default.removeItem(at: vault.url(path))
                }
                try await store.update([path])
            case 3: // rename
                let target = pool[Int(rng.next() % UInt64(pool.count))]
                if target != path, FileManager.default.fileExists(atPath: vault.url(path).path) {
                    try FileManager.default.createDirectory(at: vault.url(target).deletingLastPathComponent(), withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: vault.url(target).path) {
                        try FileManager.default.removeItem(at: vault.url(target))
                    }
                    try vault.rename(path, target)
                    try await store.update([path, target])
                }
            case 4: // privacy toggle: rewrite with or without the mark
                let word = words[Int(rng.next() % UInt64(words.count))]
                let text = n % 2 == 0
                    ? "---\ntype: prompt\nprivate: true\n---\n# T\n\n\(word) private toggle\n"
                    : "---\ntype: prompt\n---\n# T\n\n\(word) private toggle\n"
                try vault.write(path, text, modified: modified)
                try await store.update([path])
            default: // touch: tell the index about a path it may not know
                try await store.update([path])
            }
            if (n + 1) % 750 == 0 {
                let updatedDump = try await dump(reader)
                let fresh = try await freshDump()
                #expect(updatedDump == fresh, "after \(n + 1) operations")
            }
        }
        let finalUpdated = try await dump(reader)
        let finalFresh = try await freshDump()
        #expect(finalUpdated == finalFresh, "at the end")
        // And the kinds the AI filter would show agree too.
        let updated = try await reader.aiItems(includePrivate: false, limit: 10_000).map(\.path).sorted()
        #expect(updated.allSatisfy { pool.contains($0) })
    }
}
