import ContextDomain
import ContextStore
import ContextVault
import CryptoKit
import Foundation
import os
import Testing
@testable import ContextAutomation

/// `show`, in made-up vaults. What the app gets is checked as `ShowRequest`;
/// how it travels has its own tests.
private final class Made {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("show-tool-\(UUID().uuidString)")
    let settings = FileManager.default.temporaryDirectory.appendingPathComponent("show-tool-\(UUID().uuidString).json")
    let opened = OSAllocatedUnfairLock<[URL]>(initialState: [])
    let api: Automation

    init(opener: LinkOpener? = nil) throws {
        let opened = opened
        api = Automation(
            vault: BaseVault(root: root), tools: ToolRegistry([ShowTool()]),
            openLink: opener ?? { url in opened.withLock { $0.append(url) } },
            indexURL: root.appendingPathComponent(".context/none.sqlite"), levels: AILevels(settingsURL: settings))
        for folder in ["Scratch", "Clipboard", "Files", "Clients/Acme", ".hidden", ".trash"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try put(Self.png, "Files/portal.png")
        try put(Self.board, "Files/network.excalidraw")
        try put(Data("name,address,ports\nlk-vpn-01,10.0.0.2,\"443, 8443\"\nlk-admin-01,10.0.0.7,443\n".utf8), "Files/hosts.csv")
        try put(Data("# Plan\n\nBody\n".utf8), "Scratch/Plan.md")
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: settings)
    }

    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==") ?? Data()
    static let board = Data(#"{"type":"excalidraw","version":2,"elements":[],"appState":{},"files":{}}"#.utf8)

    func put(_ data: Data, _ path: String) throws { try data.write(to: root.appendingPathComponent(path)) }

    func hide(_ list: [String]) throws {
        try JSONSerialization.data(withJSONObject: ["ais": ["noAIEverSees": list]]).write(to: settings)
    }

    /// The error's text, or nil when it was sent.
    func refusal(_ arguments: [String: JSONValue]) async throws -> String? {
        let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"example"}}}"#
        _ = await MCP.respond(Data(hello.utf8), automation: api)
        do { _ = try await api.call("show", arguments: arguments) } catch let error as ToolError { return error.message }
        return nil
    }

    func request(_ arguments: [String: JSONValue]) async throws -> ShowRequest { try await ShowTool.checked(arguments, api.toolContext) }
}

private func pane(_ path: String, _ more: [String: JSONValue] = [:]) -> JSONValue {
    .object(["path": .string(path)].merging(more) { $1 })
}

private func steps(_ panes: [JSONValue], caption: String = "Look here.") -> [String: JSONValue] {
    ["title": .string("How it works"), "steps": .array([.object(["caption": .string(caption), "panes": .array(panes)])])]
}

private func point(_ name: String, _ value: JSONValue) -> [String: JSONValue] { ["point": .object([name: value])] }

@Suite struct ShowToolTests {
    @Test func aWalkthroughIsSentTyped() async throws {
        let made = try Made()
        let region: JSONValue = .array([.number(0.02), .number(0.88), .number(0.38), .number(0.1)])
        let call = steps([
            pane("Files/portal.png", point("region", region).merging(["zoom": .integer(2)]) { $1 }),
            pane("Files/network.excalidraw", point("shape", .string("s3"))),
            pane("Files/hosts.csv", point("row", .string("lk-admin-01")).merging(["filter": .string("ports contains 443")]) { $1 }),
        ])
        #expect(try await made.request(call) == .walkthrough(Walkthrough(title: "How it works", steps: [.init(caption: "Look here.", panes: [
            .init(path: "Files/portal.png", point: .region(.init(x: 0.02, y: 0.88, width: 0.38, height: 0.1)), zoom: 2),
            .init(path: "Files/network.excalidraw", point: .shape("s3")),
            .init(path: "Files/hosts.csv", point: .row("lk-admin-01"), filter: .init(column: "ports", comparison: .contains, value: "443")),
        ])])))
        #expect(try await made.refusal(call) == nil)
        // One link, and nothing of the request in it.
        let links = made.opened.withLock { $0 }.map(\.absoluteString)
        #expect(links.count == 1)
        for word in ["portal", "hosts", "admin", "Look", "works", "443"] { #expect(links.allSatisfy { !$0.contains(word) }) }
    }

    @Test func anOriginalOfAnyKind() async throws {
        let made = try Made()
        try made.put(Data([0, 1, 2, 3, 255]), "Files/tool.bin")
        for path in ["Files/portal.png", "Files/tool.bin", "Files/hosts.csv", "Scratch/Plan.md"] {
            #expect(try await made.request(["path": .string(path)]) == .original(path: path))
        }
        #expect(try await made.refusal(["path": .string("Files/portal.png"), "title": .string("x")])?.contains("not both") == true)
        #expect(try await made.refusal([:])?.contains("Give `path`") == true)
    }

    /// Missing, private, hidden, in the trash, in Clipboard, in a hidden
    /// folder, or a link out: one answer, and Context is never opened.
    @Test func whatIsPrivateLooksMissing() async throws {
        let made = try Made()
        try made.put(Data("# Secret\n#private\n".utf8), "Scratch/Private.md")
        try made.put(Data("---\ntags: [private]\n---\n".utf8), "Files/portal2.png.md")
        for path in ["Files/portal2.png", "Clipboard/a.png", ".trash/a.png", ".hidden/a.png", "Clients/Acme/a.png"] { try made.put(Made.png, path) }
        try made.put(Data("name\n#private\n".utf8), "Files/list.csv")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("show-outside-\(UUID().uuidString).png")
        try Made.png.write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: made.root.appendingPathComponent("Files/link.png"), withDestinationURL: outside)
        try made.hide(["Clients/Acme/"])
        for path in [
            "Files/none.png", "Scratch/Private.md", "Files/portal2.png", "Files/portal2.png.md", "Files/list.csv", "Clipboard/a.png",
            ".trash/a.png", ".hidden/a.png", "Clients/Acme/a.png", "Files/link.png", "../a.png", outside.path,
        ] {
            let expected = NoteNotFound.message(path: path)
            #expect(try await made.refusal(["path": .string(path)]) == expected, "\(path)")
            // Also as one pane among good ones, whatever is asked of it.
            let more: [String: JSONValue] = ["filter": .string("nowhere = 1"), "point": .object(["row": .string("x")])]
            #expect(try await made.refusal(steps([pane("Files/portal.png"), pane(path, more)])) == expected, "\(path)")
        }
        #expect(made.opened.withLock { $0.isEmpty })
    }

    @Test func aClientPackIsThereOnlyForTheAIsItLists() async throws {
        let made = try Made()
        try made.put(Data("---\ntype: pack\nclient_data: true\nallowed_ais: [Servitor]\n---\n# Larkspur\n".utf8), "Scratch/Pack.md")
        let text = try String(contentsOf: made.root.appendingPathComponent("Scratch/Pack.md"), encoding: .utf8)
        try #require(PackManifest(parsing: text)?.clientData == true, "the made-up pack is one")
        #expect(try await made.refusal(["path": .string("Scratch/Pack.md")]) == NoteNotFound.message(path: "Scratch/Pack.md"))
    }

    @Test func mistakesAreNamedBeforeAnyFileIsLookedFor() async throws {
        let made = try Made()
        let gone = "Files/none.png"
        func says(_ call: [String: JSONValue], _ words: String, _ line: Int = #line) async throws {
            let text = try await made.refusal(call)
            #expect(text?.contains(words) == true, "line \(line): \(text ?? "sent")")
        }
        try await says(steps([pane(gone, point("region", .array([.integer(0), .integer(0), .integer(2), .integer(1)])))]), "`region`")
        try await says(steps([pane(gone, point("region", .array([.integer(0), .string("0"), .integer(1), .integer(1)])))]), "four numbers")
        try await says(steps([pane(gone, ["point": .object([:])])]), "one of region")
        try await says(steps([pane(gone, ["point": .object(["row": .string("a"), "shape": .string("b")])])]), "one of region")
        try await says(steps([pane(gone, ["filter": .string("SELECT * FROM hosts")])]), "one comparison")
        try await says(steps([pane(gone, ["sql": .string("x")])]), "Unknown argument")
        try await says(steps([pane(gone, ["page": .integer(0)])]), "`page`")
        try await says(steps([pane(gone, ["zoom": .integer(50)])]), "`zoom`")
        try await says(steps([]), "`panes`")
        try await says(steps(Array(repeating: pane(gone), count: 4)), "`panes`")
        try await says(steps([pane(gone)], caption: "  "), "`caption`")
        try await says(["title": .string("x"), "steps": .array([])], "`steps`")
        #expect(made.opened.withLock { $0.isEmpty })
    }

    @Test func whatIsAskedMustFitTheFile() async throws {
        let made = try Made()
        #expect(try await made.refusal(steps([pane("Files/portal.png", point("row", .string("a")))]))?.contains("`row` works on a table") == true)
        #expect(try await made.refusal(steps([pane("Files/hosts.csv", ["page": .integer(2)])]))?.contains("`page` works on a PDF") == true)
        let column = try await made.refusal(steps([pane("Files/hosts.csv", ["filter": .string("prots = 443")])]))
        #expect(column?.contains("prots") == true && column?.contains("ports") == true)
    }

    /// With parts of a file left out for AIs, nothing is said of what is in it.
    @Test func leftOutPartsAreNotGivenAway() async throws {
        let made = try Made()
        let data = try Data(contentsOf: made.root.appendingPathComponent("Files/hosts.csv"))
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try made.put(Data("---\nsource: hosts.csv\nsource_hash: \(hash)\nleave_out:\n  - \"r1#1\"\n---\n".utf8), "Files/hosts.csv.md")
        #expect(try await made.refusal(steps([pane("Files/hosts.csv", ["filter": .string("prots = 443")])])) == nil)
    }

    @Test func aFailedOpenIsSaid() async throws {
        let slow = try Made(opener: { _ in throw AutomationError.openTookTooLong })
        #expect(try await slow.refusal(["path": .string("Files/portal.png")])?.contains("may still open") == true)
        let broken = try Made(opener: { _ in throw AutomationError.couldNotOpen })
        #expect(try await broken.refusal(["path": .string("Files/portal.png")])?.contains("could not be opened") == true)
    }
}
