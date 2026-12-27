import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing
@testable import ContextAutomation

@Suite(.timeLimit(.minutes(1))) struct PageToolsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var vault: BaseVault { BaseVault(root: root) }

    @Test func pointingNeedsAReceiptAndIsAbsentFromTheToolList() async throws {
        let receipt = UUID(), channel = UUID()
        let api = await connection { request in
            #expect(request.kind == "pointing")
            #expect(request.payload == Data(receipt.uuidString.utf8))
            return Data(channel.uuidString.utf8)
        }
        #expect(!api.registry.names.contains("pointing"))
        func result(_ fields: String) async throws -> String? {
            let call = #"{"jsonrpc":"2.0","method":"experimental/pointing","params":{\#(fields)},"id":1}"#
            let data = await MCP.respond(Data(call.utf8), automation: api)
            let object = try JSONDecoder().decode(JSONValue.self, from: #require(data))
            return object.objectValue?["result"]?.objectValue?["channel"]?.stringValue
        }
        let valid = #""walkthrough":"\#(receipt.uuidString)""#
        #expect(try await result(valid) == channel.uuidString)
        #expect(try await result("") == nil)
        #expect(try await result(valid + #", "words":[]"#) == nil)
    }

    @Test func singleUseVaultScopedAndExpiring() throws {
        let exchange = DisplayExchange(vault)
        let envelope = DisplayEnvelope(agent: "servitor", kind: "look", payload: Data("secret".utf8))
        let link = try #require(envelope.link)
        #expect(!link.absoluteString.contains("secret"))
        #expect(URLScheme.parse(link) == .present(envelope.id))
        #expect(URL(string: link.absoluteString + "&by=other").flatMap(URLScheme.parse) == nil)
        try exchange.send(envelope)
        defer { exchange.discard(envelope.id) }
        #expect(throws: DisplayExchange.Failure.self) { try exchange.send(envelope) }
        #expect(DisplayExchange(BaseVault(root: root.appendingPathComponent("other"))).take(envelope.id) == nil)
        #expect(exchange.take(envelope.id, reply: true) == nil)
        #expect(exchange.take(envelope.id)?.payload == envelope.payload)
        #expect(exchange.take(envelope.id) == nil)
        try exchange.send(envelope, reply: true)
        #expect(exchange.take(envelope.id, reply: true, now: envelope.created.addingTimeInterval(121)) == nil)
    }

    @Test func cancellationDiscardsAnUndeliveredQuestion() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let exchange = DisplayExchange(vault)
        let (stream, announced) = AsyncStream<UUID>.makeStream()
        let context = ToolContext(workspace: Workspace(vault: vault), openLink: { url in
            guard case .present(let id) = URLScheme.parse(url) else { throw DisplayExchange.Failure.unavailable }
            announced.yield(id)
        }, agent: "servitor")
        let task = Task { try await context.response(kind: "look", payload: Data()) }
        var iterator = stream.makeAsyncIterator()
        let id = try #require(await iterator.next())
        #expect(exchange.isWaiting(id))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(exchange.take(id) == nil)
        #expect(!exchange.isWaiting(id))
    }

    private func connection(_ respond: @escaping @Sendable (DisplayEnvelope) throws -> Data) async -> Automation {
        let exchange = DisplayExchange(vault)
        let api = Automation(vault: vault, openLink: { url in
            guard case .present(let id) = URLScheme.parse(url), let item = exchange.take(id) else { throw DisplayExchange.Failure.unavailable }
            #expect(item.agent == "servitor")
            try exchange.send(DisplayEnvelope(id: id, agent: item.agent, kind: item.kind, payload: respond(item)), reply: true)
        }, indexURL: root.appendingPathComponent(".context/index.sqlite"))
        let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"servitor"}}}"#
        _ = await MCP.respond(Data(hello.utf8), automation: api)
        return api
    }

    @Test func confirmedShowDoesNotMistakeWaitingForOpening() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let api = await connection { request in
            #expect(request.kind == "show_note")
            #expect(String(decoding: request.payload, as: UTF8.self).hasPrefix("Scratch/"))
            return Data("waiting".utf8)
        }
        let created = try await api.call("create_note", arguments: ["text": .string("# Demo")])
        let path = try #require(created.structuredContent?.objectValue?["path"])
        let args: [String: JSONValue] = ["path": path, "confirm": .bool(true)]
        let reply = try await api.call("show_note", arguments: args)
        #expect(reply.structuredContent?.objectValue?["waiting"] == .bool(true))
        #expect(reply.structuredContent?.objectValue?["shown"] == .bool(false))
        let confirmed = await connection { _ in Data("presented".utf8) }
        let received = try await confirmed.call("show_note", arguments: args)
        #expect(received.structuredContent?.objectValue?["shown"] == .bool(true))
    }

    @Test func askReturnsOnlyAnOfferedChoice() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let api = await connection { request in
            let q = try JSONDecoder().decode(PageQuestion.self, from: request.payload)
            #expect(request.kind == "ask" && q.choices == ["One", "Two"])
            return Data("1".utf8)
        }
        let created = try await api.call("create_note", arguments: ["text": .string("# Question")])
        let path = try #require(created.structuredContent?.objectValue?["path"])
        let args: [String: JSONValue] = ["path": path, "question": .string("Which?"), "choices": .array([.string("One"), .string("Two")])]
        let reply = try await api.call("ask", arguments: args)
        #expect(reply.structuredContent?.objectValue?["choice"] == .integer(1))
        #expect(reply.plainText.contains("Two"))
        let invalid = await connection { _ in Data("3".utf8) }
        await #expect(throws: ToolError.self) { try await invalid.call("ask", arguments: args) }
        #expect(PageQuestion(question: "Which?", choices: ["A", "A"], path: "Scratch/a.md") == nil)
    }

    @Test func lookRequiresConsentAndRechecksTheFile() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let declined = await connection { _ in Data() }
        await #expect(throws: ToolError.self) { try await declined.call("look", arguments: [:]) }
        let reply = try await declined.call("create_note", arguments: ["text": .string("# Page")])
        let path = try #require(reply.structuredContent?.objectValue?["path"]?.stringValue)
        let url = root.appendingPathComponent(path)
        let hash = try DocumentFile(reading: url).hash
        let api = await connection { request in
            #expect(request.kind == "look" && request.payload.isEmpty)
            return try JSONEncoder().encode(PageReading(path: path, selection: "Page", picture: Data([1, 2]), version: hash))
        }
        let shared = try await api.call("look", arguments: [:])
        #expect(shared.structuredContent?.objectValue?["selection"] == .string("Page"))
        try Data("---\nprivate: true\n---\n# Page".utf8).write(to: url)
        await #expect(throws: ToolError.self) { try await api.call("look", arguments: [:]) }
    }
}
