import ContextDomain
import ContextVault
import Foundation
import Testing
@testable import ContextIndex

/// Which skills there are, which come with a note, and what a tag brings, as
/// the index and the files say, for the person and for an AI.
@Suite struct SkillQueriesTests {
    private static func skill(_ name: String, _ description: String = "Does the thing. Use when asked.", tags: String? = nil, folders: String? = nil, body: String = "# Steps\n\nDo it.\n") -> String {
        var metadata = ""
        if tags != nil || folders != nil {
            metadata = "metadata:\n"
            if let tags { metadata += "  context-tags: \"\(tags)\"\n" }
            if let folders { metadata += "  context-folders: \"\(folders)\"\n" }
        }
        return "---\nname: \(name)\ndescription: \(description)\n\(metadata)---\n\n\(body)"
    }

    private func vault() throws -> TempVault {
        let vault = try TempVault()
        try vault.write("Skills/client-report/SKILL.md", Self.skill("client-report", "Write a client report the way we do it.", tags: "report retest", folders: "Clients/"))
        try vault.write("Skills/client-report/report-template.docx", "template")
        try vault.write("Skills/client-report/halden-example.md", "# example")
        try vault.write("Skills/severity-words/SKILL.md", Self.skill("severity-words", "One meaning for each rating.", tags: "finding"))
        try vault.write("Skills/secret-skill/SKILL.md", Self.skill("secret-skill", tags: "finding", body: "#private\n\nhidden steps\n"))
        try vault.write("Skills/wrong-name/SKILL.md", Self.skill("another-name", tags: "finding"))
        try vault.write("Skills/no-front/SKILL.md", "# Just notes, no front matter\n")
        try vault.write("Skills/too-long/SKILL.md", Self.skill("too-long", String(repeating: "d", count: 1_025), tags: "finding"))
        try vault.write("Clients/Halden/report.md", "# Halden report\n\nDraft. #retest\n")
        try vault.write("Scratch/other.md", "# Other\n\nNothing here.\n")
        return vault
    }

    private func names(_ entries: [SkillEntry]) -> [String] { entries.map(\.name) }

    @Test func anAIGetsOnlySkillsThatAreRightAndOpen() async throws {
        let vault = try vault()
        let (_, reader) = try await vault.built()
        #expect(names(try await reader.skills(includePrivate: false)) == ["client-report", "severity-words"])
        let person = try await reader.skills(includePrivate: true)
        #expect(Set(names(person)) == ["client-report", "severity-words", "secret-skill", "another-name", "no-front", "too-long"])
        let byFolder = Dictionary(uniqueKeysWithValues: person.map { ($0.folder, $0) })
        #expect(byFolder["secret-skill"]?.isHiddenFromAI == true)
        #expect(byFolder["wrong-name"]?.problems == [.nameNotFolder])
        #expect(byFolder["no-front"]?.problems == [.noFrontMatter] && byFolder["no-front"]?.file == nil)
        #expect(byFolder["too-long"]?.problems == [.descriptionTooLong])
        #expect(byFolder["client-report"]?.problems == [] && byFolder["client-report"]?.isHiddenFromAI == false)
        #expect(byFolder["client-report"]?.withIt == ["halden-example.md", "report-template.docx"])
        // A skill with a mistake brings nothing to a note.
        #expect(byFolder["wrong-name"]?.rule == nil && byFolder["client-report"]?.rule?.folders == ["Clients"])
    }

    @Test func aSkillMadePrivateSinceTheIndexWasMadeIsLeftOut() async throws {
        let vault = try vault()
        let (_, reader) = try await vault.built()
        #expect(names(try await reader.skills(includePrivate: false)).contains("client-report"))
        try vault.write("Skills/client-report/SKILL.md", Self.skill("client-report", tags: "report", body: "#private\n"))
        #expect(!names(try await reader.skills(includePrivate: false)).contains("client-report"))
        try vault.write("Skills/severity-words/SKILL.md", "not even front matter now")
        #expect(names(try await reader.skills(includePrivate: false)).isEmpty)
    }

    @Test func thePersonsHiddenListKeepsASkillOut() async throws {
        let vault = try vault()
        try vault.write("Skills/severity-words/SKILL.md", Self.skill("severity-words", tags: "finding", body: "Uses #client words.\n"))
        _ = try await vault.built()
        let list = HiddenList(settingsURL: vault.folder.appendingPathComponent("list")) { data in
            guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            return text.components(separatedBy: "\n")
        }
        try Data("#client".utf8).write(to: vault.folder.appendingPathComponent("list"))
        let reader = IndexReader(databaseURL: vault.index, vaultRoot: vault.root, registry: .standard, hiddenList: list, timeLimit: .seconds(3600))
        #expect(names(try await reader.skills(includePrivate: false)) == ["client-report"])
        #expect(names(try await reader.skills(includePrivate: true)).contains("severity-words"))
        // A list nobody can read gives nothing.
        try Data("damaged".utf8).write(to: vault.folder.appendingPathComponent("list"))
        let damaged = HiddenList(settingsURL: vault.folder.appendingPathComponent("list")) { _ in throw CocoaError(.fileReadCorruptFile) }
        let blind = IndexReader(databaseURL: vault.index, vaultRoot: vault.root, registry: .standard, hiddenList: damaged, timeLimit: .seconds(3600))
        await #expect(throws: (any Error).self) { _ = try await blind.skills(includePrivate: false) }
    }

    @Test func noIndexMeansNoSkills() async throws {
        let vault = try vault()
        let reader = vault.reader()
        await #expect(throws: (any Error).self) { _ = try await reader.skills(includePrivate: false) }
        await #expect(throws: (any Error).self) { _ = try await reader.skills(includePrivate: true) }
    }

    @Test func aNotesFactsAreItsTagsLinksAndSkillsOff() {
        let inline = IndexReader.facts(path: "Clients/Halden/a.md", text: """
        ---
        tags: [report, "#Finding"]
        skills-off: [client-report, "severity-words"]
        ---
        Body #retest and a [[client-report|the report skill]] and [[Skills/severity-words/SKILL#Steps]] and ![[diagram.png]].
        """)
        #expect(inline.path == "Clients/Halden/a.md")
        #expect(Set(inline.tags) == ["report", "Finding", "retest"])
        #expect(Set(inline.links) == ["client-report", "Skills/severity-words/SKILL", "diagram.png"])
        #expect(inline.skillsOff == ["client-report", "severity-words"])
        let block = IndexReader.facts(path: "a.md", text: "---\nskills-off:\n  - client-report\n  - '#severity-words'\n---\nBody\n")
        #expect(block.skillsOff == ["client-report", "severity-words"])
        let single = IndexReader.facts(path: "a.md", text: "---\nSkills-Off: client-report\n---\nBody\n")
        #expect(single.skillsOff == ["client-report"])
        let none = IndexReader.facts(path: "a.md", text: "No front matter, nothing.\n")
        #expect(none.tags.isEmpty && none.links.isEmpty && none.skillsOff.isEmpty)
    }

    @Test func aNoteBringsTheSkillsThatMatchIt() async throws {
        let vault = try vault()
        let (_, reader) = try await vault.built()
        let text = "# Halden report\n\nDraft. #retest #finding\n"
        let result = try await reader.skills(forNote: "Clients/Halden/report.md", text: text, includePrivate: false)
        // client-report by tag and folder, severity-words by tag. The private
        // skill and the ones with mistakes are not offered even though they match.
        #expect(result.matches.names == ["client-report", "severity-words"])
        #expect(names(result.entries) == ["client-report", "severity-words"])
        #expect(result.entries.first?.file?.description == "Write a client report the way we do it.")
        let person = try await reader.skills(forNote: "Clients/Halden/report.md", text: text, includePrivate: true)
        #expect(person.matches.names.contains("secret-skill"))
        let off = try await reader.skills(forNote: "Clients/Halden/report.md", text: "---\nskills-off: [client-report]\n---\n" + text, includePrivate: false)
        #expect(off.matches.names == ["severity-words"] && off.matches.switchedOff.map(\.name) == ["client-report"])
        let none = try await reader.skills(forNote: "Scratch/other.md", text: "# Other\n", includePrivate: false)
        #expect(none.entries.isEmpty)
    }

    @Test func aTagShowsWhatItBringsAndHowManyNotesHaveIt() async throws {
        let vault = try vault()
        try vault.write("Birch/retest.md", "# Birch retest\n\n#retest three fixed\n")
        try vault.write("Birch/second.md", "---\ntags: [retest]\n---\nSecond\n")
        try vault.write("Birch/private.md", "# Secret retest\n\n#retest #private\n")
        let (_, reader) = try await vault.built()
        let preview = try await reader.skills(bringingTag: "#retest", includePrivate: false)
        #expect(names(preview.skills) == ["client-report"])
        // Halden, Birch twice; the private one is not counted for an AI.
        #expect(preview.notes == 3)
        let person = try await reader.skills(bringingTag: "retest", includePrivate: true)
        #expect(person.notes == 4)
        let finding = try await reader.skills(bringingTag: "finding", includePrivate: false)
        #expect(names(finding.skills) == ["severity-words"])
        #expect(finding.notes == 0)
        let nothing = try await reader.skills(bringingTag: "nothing-here", includePrivate: true)
        #expect(nothing.skills.isEmpty && nothing.notes == 0)
    }

    @Test func aHugeNumberOfSkillsIsCutAtTheLimit() async throws {
        let vault = try TempVault()
        let count = IndexReader.mostSkills + 5
        for n in 0..<count { try vault.write("Skills/s\(n)/SKILL.md", Self.skill("s\(n)", tags: "all")) }
        let (_, reader) = try await vault.built()
        let some = try await reader.skills(includePrivate: false)
        #expect(some.count == IndexReader.mostSkills)
        #expect(some.allSatisfy { $0.isUsable })
    }
}
