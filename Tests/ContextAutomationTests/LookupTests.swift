@testable import ContextAutomation
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Testing

/// What an AI reads is logged for the map, hop by hop, and a private note
/// leaves no trace.
@Suite struct LookupTests {
    private final class Desk: Sendable {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("lookups-\(UUID().uuidString)")
        var root: URL { temp.appendingPathComponent("vault") }
        var index: URL { temp.appendingPathComponent("support/index.sqlite") }
        var vault: BaseVault { BaseVault(root: root) }

        init() throws {
            _ = Workspace(vault: vault)
            try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: temp) }

        func put(_ text: String, _ path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func buildIndex() async throws {
            let store = IndexStore(databaseURL: index, vaultRoot: root, registry: .context)
            _ = try await store.rebuild()
            await store.close()
        }

        func ai(name: String = "servitor") async -> Automation {
            let api = Automation(vault: vault, indexURL: index)
            let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"\#(name)","version":"1"}}}"#
            _ = await MCP.respond(Data(hello.utf8), automation: api)
            return api
        }
    }

    private func call(_ api: Automation, _ tool: String, _ arguments: [String: JSONValue]) async throws -> CheckedReply {
        try await api.call(tool, arguments: arguments)
    }

    private func hops(_ desk: Desk) -> [LookupRecord] { LookupLog(vault: desk.vault).records() }

    /// The pack's screen says who opened it last.
    @Test func openingAPackIsLoggedAndBeingTurnedAwayIsNot() async throws {
        let desk = try Desk()
        try desk.put("# Findings\n\nOpen port.\n", "Files/findings.md")
        try desk.put("---\ntype: pack\nclient_data: true\nallowed_ais: [\"servitor\"]\nitems:\n  - {\"note\": \"Files/findings.md\"}\n---\n# Larkspur\n", "Files/Larkspur.md")
        let listed = await desk.ai(), other = await desk.ai(name: "someone-else")
        _ = try? await call(other, "read_pack", ["path": .string("Files/Larkspur.md")])
        #expect(hops(desk).isEmpty)
        _ = try await call(listed, "read_pack", ["path": .string("Files/Larkspur.md")])
        #expect(hops(desk).map(\.to) == [["Files/Larkspur.md"]])
        #expect(hops(desk).map(\.reader) == ["servitor"])
    }

    @Test func scriptedSessionGivesTheExactHops() async throws {
        let desk = try Desk()
        try desk.put("# Jump box\n\nThe jump box takes #vpn users. See [[F-01]].\n", "Projects/Larkspur/docs/Jump box.md")
        try desk.put("# F-01\n\nOpen port. #finding\n", "Projects/Larkspur/docs/F-01.md")
        try desk.put("# F-02\n\nWeak cipher. #finding\n", "Projects/Larkspur/docs/F-02.md")
        try desk.put("# Elsewhere\n\nUnrelated.\n", "Scratch/Elsewhere.md")
        try await desk.buildIndex()
        let api = await desk.ai()

        _ = try await call(api, "search_context", ["query": .string("jump box")])
        _ = try await call(api, "read_note", ["path": .string("Projects/Larkspur/docs/Jump box.md")])
        _ = try await call(api, "read_note", ["path": .string("Projects/Larkspur/docs/F-01.md")])
        _ = try await call(api, "read_note", ["path": .string("Projects/Larkspur/docs/F-02.md")])
        _ = try await call(api, "read_note", ["path": .string("Scratch/Elsewhere.md")])

        let log = hops(desk)
        let summary = log.map { "\($0.step) \($0.action) \($0.from) \($0.via.map { "\($0.kind.rawValue):\($0.value)" } ?? "-") \($0.to)" }
        #expect(summary == [
            "1 search [] search:jump box [\"Projects/Larkspur/docs/Jump box.md\"]",
            "2 read [] search:jump box [\"Projects/Larkspur/docs/Jump box.md\"]",
            "3 read [\"Projects/Larkspur/docs/Jump box.md\"] link:F-01 [\"Projects/Larkspur/docs/F-01.md\"]",
            "4 read [\"Projects/Larkspur/docs/F-01.md\"] tag:finding [\"Projects/Larkspur/docs/F-02.md\"]",
            "5 read [] - [\"Scratch/Elsewhere.md\"]",
        ])
        #expect(Set(log.map(\.reader)) == ["servitor"])
        #expect(Set(log.map(\.run)).count == 1)
    }

    @Test func linesHoldPathsAndNoText() async throws {
        let desk = try Desk()
        try desk.put("# Gateway\n\nThe admin password is hunter2-zebra.\n", "Scratch/Gateway.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        _ = try await call(api, "search_context", ["query": .string("gateway")])
        _ = try await call(api, "read_note", ["path": .string("Scratch/Gateway.md")])
        let raw = try String(contentsOf: LookupLog(vault: desk.vault).file, encoding: .utf8)
        #expect(!raw.isEmpty)
        #expect(!raw.contains("hunter2"))
        #expect(!raw.contains("admin"))
        #expect(!raw.contains(desk.root.path))
    }

    @Test func privateNoteLeavesNoLineBesideAPublicOne() async throws {
        let desk = try Desk()
        try desk.put("# Plans\n\nvpn rollout. #private\n", "Scratch/Plans.md")
        try desk.put("# Plans too\n\nvpn rollout, public.\n", "Scratch/Open.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        _ = try await call(api, "search_context", ["query": .string("rollout")])
        // Reading the private one fails, and fails quietly.
        _ = try? await call(api, "read_note", ["path": .string("Scratch/Plans.md")])
        _ = try await call(api, "read_note", ["path": .string("Scratch/Open.md")])
        let raw = try String(contentsOf: LookupLog(vault: desk.vault).file, encoding: .utf8)
        #expect(!raw.contains("Plans.md"))
        #expect(raw.contains("Open.md"))
        #expect(hops(desk).count == 2)
    }

    @Test func noteHiddenAfterBeingReadIsGoneFromTheReader() async throws {
        let desk = try Desk()
        try desk.put("# One\n\nbody\n", "Scratch/One.md")
        let api = await desk.ai()
        _ = try await call(api, "read_note", ["path": .string("Scratch/One.md")])
        #expect(hops(desk).count == 1)
        try desk.put("# One\n\nbody #private\n", "Scratch/One.md")
        #expect(hops(desk).isEmpty)
    }

    @Test func errorsAndWritesAreNotLookups() async throws {
        let desk = try Desk()
        let api = await desk.ai()
        _ = try? await call(api, "read_note", ["path": .string("Scratch/none.md")])
        _ = try await call(api, "create_note", ["text": .string("# New\n")])
        #expect(!FileManager.default.fileExists(atPath: LookupLog(vault: desk.vault).file.path))
    }

    @Test func standardRegistryListsTheCoreToolsThenPacksAndSkills() {
        #expect(ToolRegistry.standard.names == [
            "list_projects", "print_context", "add_document", "create_note", "show_note",
            "read_note", "read_file", "search_context", "edit", "undo", "read_pack", "read_skill", "ask", "look", "show", "take", "report",
        ])
        #expect(PackTools.all.map(\.name) == ["read_pack"] && SkillTools.all.map(\.name) == ["read_skill"])
        #expect(ScreenTools.all.map(\.name) == ["ask", "look", "show", "take", "report"])
    }

    // MARK: - create_note: Made from, Opened by

    @Test func createNoteRecordsSourcesAndWhoOpenedIt() async throws {
        let desk = try Desk()
        try desk.put("# Kickoff\n\nnotes\n", "Projects/Larkspur/docs/Larkspur kickoff.md")
        try desk.put("png", "Projects/Larkspur/docs/VPN portal.png")
        let api = await desk.ai(name: "servitor")
        let reply = try await call(api, "create_note", [
            "text": .string("# Larkspur VPN\n\nWrite-up.\n"),
            "sources": .array([.string("Projects/Larkspur/docs/Larkspur kickoff.md"), .string("Projects/Larkspur/docs/VPN portal.png")]),
        ])
        let path = try #require(reply.structuredContent?.objectValue?["path"]?.stringValue)
        let text = try String(contentsOf: desk.root.appendingPathComponent(path), encoding: .utf8)
        #expect(text == """
            ---
            made_from:
              - "[[Projects/Larkspur/docs/Larkspur kickoff]]"
              - "[[Projects/Larkspur/docs/VPN portal.png]]"
            opened_by: Servitor
            ---
            # Larkspur VPN

            Write-up.

            """)
        let document = MarkdownDocument(parsing: text)
        #expect(document.list(for: "made_from").count == 2)
        #expect(document.title == "Larkspur VPN")
        let read = try await call(api, "read_note", ["path": .string(path)])
        #expect(read.structuredContent?.objectValue?["title"]?.stringValue == "Larkspur VPN")
    }

    @Test func createNoteKeepsItsOwnFrontMatterAndStaysPlainWithoutSourcesOrName() async throws {
        let desk = try Desk()
        try desk.put("x", "Scratch/src.md")
        let api = await desk.ai(name: "helper")
        let reply = try await call(api, "create_note", [
            "text": .string("---\ntags: [a]\ncustom: 1\n---\n# Mine\n"), "sources": .array([.string("Scratch/src.md")]),
        ])
        let path = try #require(reply.structuredContent?.objectValue?["path"]?.stringValue)
        let text = try String(contentsOf: desk.root.appendingPathComponent(path), encoding: .utf8)
        #expect(text.hasPrefix("---\ntags: [a]\ncustom: 1\nmade_from:\n  - \"[[Scratch/src]]\"\nopened_by: helper\n---\n# Mine"))
        // A call with no sources and an unknown app and name writes the text as given.
        let plain = Automation(vault: desk.vault, indexURL: desk.index)
        let second = try await plain.call("create_note", arguments: ["text": .string("# Plain\n")])
        let plainPath = try #require(second.structuredContent?.objectValue?["path"]?.stringValue)
        #expect(try String(contentsOf: desk.root.appendingPathComponent(plainPath), encoding: .utf8) == "# Plain\n")
    }

    @Test func aPrivateSourceIsRefusedLikeAMissingOne() async throws {
        let desk = try Desk()
        try desk.put("# Secret #private\n", "Scratch/Secret.md")
        let api = await desk.ai()
        func message(_ path: String) async -> String {
            do {
                _ = try await api.call("create_note", arguments: ["text": .string("# T\n"), "sources": .array([.string(path)])])
                return "created"
            } catch let error as ToolError { return error.message } catch { return "other" }
        }
        let privateAnswer = await message("Scratch/Secret.md")
        #expect(privateAnswer == NoteNotFound.message(path: "Scratch/Secret.md"))
        #expect(await message("Scratch/Nothing.md") == NoteNotFound.message(path: "Scratch/Nothing.md"))
        #expect(await message("../escape.md") == NoteNotFound.message(path: "../escape.md"))
        let scratch = try FileManager.default.contentsOfDirectory(atPath: desk.root.appendingPathComponent("Scratch").path)
        #expect(scratch == ["Secret.md"])
    }

    @Test func sameKeyAndSourcesMakeOneNote() async throws {
        let desk = try Desk()
        try desk.put("x", "Scratch/src.md")
        let api = await desk.ai()
        let arguments: [String: JSONValue] = ["text": .string("# K\n"), "key": .string("k1"), "sources": .array([.string("Scratch/src.md")])]
        let first = try await call(api, "create_note", arguments)
        let second = try await call(api, "create_note", arguments)
        #expect(first.structuredContent?.objectValue?["path"] == second.structuredContent?.objectValue?["path"])
        #expect(second.structuredContent?.objectValue?["created"] == .bool(false))
    }
}
