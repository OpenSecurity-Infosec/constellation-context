import ContextAutomation
import ContextStore
import ContextVault
import CryptoKit
import Foundation
import Testing

struct BrokerSkillTests {
    private let slug = "den-lights"
    private let source = """
    ---
    name: den-lights
    title: Morning lights
    description: "Use for morning light in the den."
    connection: den
    tools: [turn_on, set_level]
    extra:
      future: [one, two]
    ---
    # Morning
    Use the named scene.
    """

    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test func exactBytesAndConflicts() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SkillLibrary(root: root)
        let bytes = Data(source.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        guard case .document(let added) = try await library.apply(.add(slug, bytes)) else {
            Issue.record("Missing document"); return
        }
        let revision = added.summary.revision
        #expect(revision == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        #expect(added.summary.tools == ["turn_on", "set_level"])
        #expect(added.summary.connection == "den")
        await #expect(throws: SkillError.conflict) { try await library.apply(.add(slug, bytes)) }
        await #expect(throws: SkillError.conflict) { try await library.apply(.update(slug, bytes, expected: "old")) }
        let dropped = Data(source.replacingOccurrences(of: "extra:\n  future: [one, two]\n", with: "").utf8)
        await #expect(throws: SkillError.missingExtension) {
            try await library.apply(.update(slug, dropped, expected: revision))
        }
        let changed = bytes + Data(" Now.".utf8)
        _ = try await library.apply(.update(slug, changed, expected: revision))
        await #expect(throws: SkillError.conflict) { try await library.apply(.remove(slug, expected: revision)) }
        guard case .document(let read) = try await library.apply(.read(slug)),
              case .list(let items) = try await library.apply(.list) else { Issue.record("Missing result"); return }
        #expect(items.skills.map(\.name) == [slug])
        #expect(Data(read.source.utf8) == changed)
        _ = try await library.apply(.remove(slug, expected: read.summary.revision))
        await #expect(throws: SkillError.missing) { try await library.apply(.read(slug)) }
    }

    @Test func validation() throws {
        for value in ["", ".", "-a", "a-", "a--b", "../escape", "a/b", "a\\b", "A", "é", String(repeating: "x", count: 61)] {
            #expect(throws: SkillError.invalidSlug) { try BrokerSkill(slug: value, data: Data(source.utf8)) }
        }
        for bad in ["", "---\nname: den-lights", source.replacingOccurrences(of: "den-lights", with: "other"),
                    source.replacingOccurrences(of: "title:", with: "name: duplicate\ntitle:"),
                    source.replacingOccurrences(of: "Morning lights", with: "null"),
                    source.replacingOccurrences(of: "Use for morning light in the den.", with: "One. Two. Three."),
                    source.replacingOccurrences(of: "description:", with: "summary:"),
                    source.replacingOccurrences(of: "[turn_on, set_level]", with: "oops"),
                    source.replacingOccurrences(of: "connection: den", with: "connection: https://example.org"),
                    source.replacingOccurrences(of: "extra:", with: "extra: ["),
                    source.components(separatedBy: "# Morning")[0]] {
            #expect(throws: SkillError.invalidDocument) { try BrokerSkill(slug: slug, data: Data(bad.utf8)) }
        }
        #expect(throws: SkillError.secret) { try BrokerSkill(slug: slug, data: Data((source + "\ntoken: example").utf8)) }
        #expect(throws: SkillError.invalidDocument) { try BrokerSkill(slug: slug, data: Data([0xff])) }
        let max = Data(source.utf8) + Data(repeating: 65, count: BrokerSkill.limit - source.utf8.count)
        _ = try BrokerSkill(slug: slug, data: max)
        #expect(throws: SkillError.tooLarge) { try BrokerSkill(slug: slug, data: max + Data([65])) }
    }

    @Test func malformedNeighborsDoNotHideSkills() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SkillLibrary(root: root)
        _ = try await library.apply(.add(slug, Data(source.utf8)))
        let skills = root.appendingPathComponent("skills")
        try Data().write(to: skills.appendingPathComponent("stray"))
        for name in ["My notes", "bad", "large"] {
            let dir = skills.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            try Data(repeating: 65, count: name == "large" ? BrokerSkill.limit + 1 : 1)
                .write(to: dir.appendingPathComponent("SKILL.md"))
        }
        guard case .list(let result) = try await library.apply(.list) else {
            Issue.record("Missing catalog"); return
        }
        #expect(result.skills.map(\.name) == [slug])
        #expect(result.invalid.map(\.name) == ["My notes", "bad", "large"])
        #expect(result.invalid.map(\.error) == ["invalidSlug", "invalidDocument", "tooLarge"])
    }

    @Test func noSymlinkEscape() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("skills"), withDestinationURL: root)
        let library = SkillLibrary(root: root)
        await #expect(throws: SkillError.unavailable) { try await library.apply(.add(slug, Data(source.utf8))) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(slug).path))
    }

    @Test func concurrentReplacements() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SkillLibrary(root: root)
        let data = Data(source.utf8)
        let revision = try BrokerSkill(slug: slug, data: data).summary.revision
        _ = try await library.apply(.add(slug, data))
        let successes = try await withThrowingTaskGroup(of: Int.self) { group in
            for suffix in [" A", " B"] {
                group.addTask {
                    do {
                        _ = try await SkillLibrary(root: root).apply(.update(slug, data + Data(suffix.utf8), expected: revision))
                        return 1
                    } catch SkillError.conflict { return 0 }
                }
            }
            var count = 0
            for try await success in group { count += success }
            return count
        }
        #expect(successes == 1)
    }

    @Test func brokerOnly() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let automation = Automation(vault: BaseVault(root: root.appendingPathComponent("scratch")),
                                    tools: .skills(SkillLibrary(root: root)))
        #expect(automation.registry.names == ["skills_list", "skills_read", "skills_add", "skills_update", "skills_remove"])
        #expect(ToolRegistry.standard.tool(named: "skills_add") == nil)
        _ = try await automation.execute("skills_add", arguments: ["slug": slug, "source": source])
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"skills_read","arguments":{"slug":"den-lights"}}}"#
        let data = await MCP.respond(Data(request.utf8), automation: automation)
        let reply = try JSONDecoder().decode(JSONValue.self, from: #require(data))
        let result = reply.objectValue?["result"]?.objectValue?["structuredContent"]?.objectValue
        #expect(result?["source"]?.stringValue == source)
        #expect(result?["skill"]?.objectValue?["revision"]?.stringValue?.count == 64)
    }
}
