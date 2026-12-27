import Foundation
import Testing
import ContextAutomation
import ContextStore
import ContextVault

/// Test-only tool proving a call can carry a number, a list and a nested
/// object. Registered only here, never in `ToolRegistry.standard`.
struct EchoArgsTool: ContextTool {
    let name = "echo_test_args"
    let title = "Echo test arguments"
    let description = "Test-only tool that echoes typed arguments back."
    let readOnlyHint = true

    var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "count": .object(["type": .string("integer")]),
                "ratio": .object(["type": .string("number")]),
                "flag": .object(["type": .string("boolean")]),
                "items": .object(["type": .string("array")]),
                "nested": .object(["type": .string("object")]),
            ]),
            "required": .array([.string("count"), .string("items"), .string("nested")]),
            "additionalProperties": .bool(false),
        ])
    }

    func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        let count = try arguments.requiredInteger("count")
        let items = try arguments.requiredArray("items")
        let nested = try arguments.requiredObject("nested")
        let ratio = arguments["ratio"] == nil ? "none" : "\(try arguments.requiredNumber("ratio"))"
        let flag = arguments["flag"] == nil ? "none" : "\(try arguments.requiredBool("flag"))"
        let text = "count=\(count) ratio=\(ratio) flag=\(flag) items=\(items.count) "
            + "nestedKeys=\(nested.keys.sorted().joined(separator: ","))"
        return ToolReply(
            content: [.text(text)],
            structuredContent: .object([
                "count": .integer(count), "items": .array(items), "nested": .object(nested),
            ]))
    }
}

private func makeAutomation(projects: [String] = [], tools: ToolRegistry = .standard) throws -> (Automation, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let api = Automation(vault: BaseVault(root: root), tools: tools)
    for project in projects { try api.workspace.apply(.createProject(name: project)) }
    return (api, root)
}

private func replyObject(_ data: Data?) throws -> [String: JSONValue] {
    let value = try JSONDecoder().decode(JSONValue.self, from: #require(data))
    return try #require(value.objectValue)
}

private func callResult(_ data: Data?) throws -> [String: JSONValue] {
    let reply = try replyObject(data)
    let result = try #require(reply["result"]?.objectValue)
    return result
}

private func resultText(_ data: Data?) throws -> String {
    let result = try callResult(data)
    let content = try #require(result["content"]?.arrayValue)
    return content.compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n")
}

private func call(_ json: String, _ api: Automation) async -> Data? {
    await MCP.respond(Data(json.utf8), automation: api)
}

@Test func workspaceScopeIsStableAndDoesNotDiscloseTheVaultPath() async throws {
    let (api, root) = try makeAutomation(), (other, second) = try makeAutomation()
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: second) }
    func scope(_ client: Automation) async throws -> String {
        let result = try callResult(await call(#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#, client))
        let capability = result["capabilities"]?.objectValue?["experimental"]?.objectValue?["workspaceScope"]?.objectValue
        return try #require(capability?["id"]?.stringValue)
    }
    let first = try await scope(api)
    #expect(first.count == 64 && !first.contains(root.lastPathComponent))
    #expect(try await scope(Automation(vault: BaseVault(root: root))) == first)
    #expect(try await scope(other) != first)
}

@Test func versionNegotiationEchoesSupportedOrFallsBackToNewest() async throws {
    let (api, root) = try makeAutomation()
    defer { try? FileManager.default.removeItem(at: root) }
    for version in MCP.supportedProtocolVersions {
        let reply = await call(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":""# + version + #"","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#,
            api)
        let result = try #require(try replyObject(reply)["result"]?.objectValue)
        #expect(result["protocolVersion"] == .string(version))
    }
    for request in [
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#,
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":42}}"#,
        #"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#,
    ] {
        let reply = await call(request, api)
        let result = try #require(try replyObject(reply)["result"]?.objectValue)
        #expect(result["protocolVersion"] == .string(MCP.latestProtocolVersion))
        #expect(MCP.latestProtocolVersion == "2025-11-25")
    }
}

@Test func testOnlyToolAcceptsNumberListAndNestedObject() async throws {
    let (api, root) = try makeAutomation(tools: .standard.adding(EchoArgsTool()))
    defer { try? FileManager.default.removeItem(at: root) }

    let list = await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#, api)
    let listResult = try callResult(list)
    let tools = try #require(listResult["tools"]?.arrayValue)
    let listedNames = tools.compactMap { $0.objectValue?["name"]?.stringValue }
    #expect(listedNames.contains("echo_test_args"))

    let reply = await call(
        #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo_test_args","arguments":{"count":3,"ratio":1.5,"flag":true,"items":[1,"two",false],"nested":{"a":{"b":2},"list":[]}}}}"#,
        api)
    #expect(try resultText(reply) == "count=3 ratio=1.5 flag=true items=3 nestedKeys=a,list")
    let result = try callResult(reply)
    #expect(result["isError"] == nil)
    let structured = try #require(result["structuredContent"]?.objectValue)
    #expect(structured["count"] == .integer(3))
    #expect(structured["items"] == .array([.integer(1), .string("two"), .bool(false)]))
    #expect(structured["nested"] == .object(["a": .object(["b": .integer(2)]), "list": .array([])]))

    // Direct typed call through the registry API too.
    let direct = try await api.call("echo_test_args", arguments: [
        "count": .integer(1), "items": .array([]), "nested": .object([:]),
    ])
    #expect(direct.plainText == "count=1 ratio=none flag=none items=0 nestedKeys=")

    // Missing arguments object means empty arguments: the tool then
    // reports its first missing argument as an isError result.
    let missing = await call(
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo_test_args"}}"#, api)
    #expect(try callResult(missing)["isError"] == .bool(true))
    #expect(try resultText(missing) == "Missing required argument `count`: expected an integer.")
}

@Test func unknownProjectReturnsClosestNames() async throws {
    let (api, root) = try makeAutomation(projects: ["Alpha", "Alpine", "Beta"])
    defer { try? FileManager.default.removeItem(at: root) }
    let reply = await call(
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"print_context","arguments":{"project":"Alph"}}}"#,
        api)
    #expect(try callResult(reply)["isError"] == .bool(true))
    #expect(try resultText(reply) == "No project called Alph. Closest: Alpha, Alpine, Beta.")
    #expect(!String(decoding: try #require(reply), as: UTF8.self).contains(root.path))
}

@Test func argumentErrorsNameArgumentAndExpectedType() async throws {
    let (api, root) = try makeAutomation(projects: ["Alpha"])
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = await call(
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"print_context","arguments":{}}}"#, api)
    #expect(try resultText(missing) == "Missing required argument `project`: expected a string.")
    let wrongType = await call(
        #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"print_context","arguments":{"project":42}}}"#, api)
    #expect(try resultText(wrongType) == "Argument `project` must be a string, got integer.")
    let wrongFile = await call(
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"add_document","arguments":{"project":"Alpha","file":true}}}"#, api)
    #expect(try resultText(wrongFile) == "Argument `file` must be a string, got boolean.")
}

@Test func unknownToolAndMethodAreProtocolErrors() async throws {
    let (api, root) = try makeAutomation()
    defer { try? FileManager.default.removeItem(at: root) }
    let unknownTool = await call(
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_project","arguments":{}}}"#, api)
    let toolError = try #require(try replyObject(unknownTool)["error"]?.objectValue)
    #expect(toolError["code"] == .integer(-32602))
    #expect(toolError["message"]?.stringValue?.contains("Closest: list_projects") == true)

    let unknownMethod = await call(#"{"jsonrpc":"2.0","id":2,"method":"bogus"}"#, api)
    let methodError = try #require(try replyObject(unknownMethod)["error"]?.objectValue)
    #expect(methodError["code"] == .integer(-32601))

    let badArguments = await call(
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_projects","arguments":[1,2]}}"#, api)
    let argError = try #require(try replyObject(badArguments)["error"]?.objectValue)
    #expect(argError["code"] == .integer(-32602))
    #expect(argError["message"]?.stringValue?.contains("`arguments` must be an object") == true)
}

@Test func toolsListHasRightHintsTitlesAndDescriptions() async throws {
    let (api, root) = try makeAutomation()
    defer { try? FileManager.default.removeItem(at: root) }
    let reply = await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#, api)
    let tools = try #require(try callResult(reply)["tools"]?.arrayValue)
    #expect(tools.count == 17)
    for entry in tools {
        let tool = try #require(entry.objectValue)
        #expect(tool["title"]?.stringValue?.isEmpty == false)
        #expect(tool["description"]?.stringValue?.isEmpty == false)
        #expect(tool["inputSchema"]?.objectValue?["type"] == .string("object"))
    }
    func hint(_ name: String) -> Bool? {
        for entry in tools where entry.objectValue?["name"]?.stringValue == name {
            return entry.objectValue?["annotations"]?.objectValue?["readOnlyHint"]?.boolValue
        }
        return nil
    }
    #expect(hint("list_projects") == true)
    #expect(hint("print_context") == true)
    #expect(hint("add_document") == false)
    #expect(hint("create_note") == false)
    #expect(hint("show_note") == false)
    #expect(hint("read_note") == true)
    #expect(hint("read_file") == true)
    #expect(hint("search_context") == true)
    #expect(hint("edit") == false)
    #expect(hint("undo") == false)
    #expect(hint("read_pack") == true)
    #expect(hint("read_skill") == true)
    #expect(hint("ask") == false && hint("look") == false)
    #expect(hint("show") == false && hint("take") == false && hint("report") == false)
    #expect(api.registry.names == ["list_projects", "print_context", "add_document", "create_note", "show_note", "read_note", "read_file", "search_context", "edit", "undo", "read_pack", "read_skill", "ask", "look", "show", "take", "report"])
}

@Test func malformedEmptyBatchNotificationAndIdShapesSurvive() async throws {
    let (api, root) = try makeAutomation(projects: ["Alpha"])
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(await call("", api) == nil)
    #expect(await call("   ", api) == nil)

    let malformed = await call("{not json", api)
    let parse = try replyObject(malformed)
    #expect(parse["id"] == .null)
    #expect(parse["error"]?.objectValue?["code"] == .integer(-32700))

    let emptyBatch = await call("[]", api)
    #expect(try replyObject(emptyBatch)["error"]?.objectValue?["code"] == .integer(-32600))

    let batch = await call(
        #"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","id":"two","method":"tools/list"},{"jsonrpc":"2.0","method":"notifications/initialized"}]"#,
        api)
    let batchValue = try JSONDecoder().decode(JSONValue.self, from: #require(batch))
    let items = try #require(batchValue.arrayValue)
    try #require(items.count == 2)
    #expect(items[0].objectValue?["id"] == .integer(1))
    #expect(items[1].objectValue?["id"] == .string("two"))

    #expect(await call(#"[{"jsonrpc":"2.0","method":"notifications/initialized"}]"#, api) == nil)
    #expect(await call(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, api) == nil)
    #expect(await call(#"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"add_document","arguments":{"project":"Alpha","file":"/etc/hosts"}}}"#, api) == nil)

    let stringId = await call(#"{"jsonrpc":"2.0","id":"abc","method":"ping"}"#, api)
    #expect(try replyObject(stringId)["id"] == .string("abc"))
    let numberId = await call(#"{"jsonrpc":"2.0","id":2.5,"method":"ping"}"#, api)
    #expect(try replyObject(numberId)["id"] == .number(2.5))
    let nullId = await call(#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#, api)
    #expect(try replyObject(nullId)["id"] == .null)
    let boolId = await call(#"{"jsonrpc":"2.0","id":true,"method":"ping"}"#, api)
    let boolReply = try replyObject(boolId)
    #expect(boolReply["id"] == .null)
    #expect(boolReply["error"]?.objectValue?["code"] == .integer(-32600))

    let scalar = await call(#""hello""#, api)
    #expect(try replyObject(scalar)["error"]?.objectValue?["code"] == .integer(-32600))
    #expect(await call(#"{"jsonrpc":"2.0","id":9,"result":{}}"#, api) == nil)
}

@Test func fileErrorsNeverEchoAFullPath() async throws {
    let (api, root) = try makeAutomation(projects: ["Alpha"])
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("secret-dir/nope.md").path
    let reply = await call(
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_document","arguments":{"project":"Alpha","file":""# + missing + #""}}}"#,
        api)
    let text = try resultText(reply)
    #expect(text.contains("nope.md"))
    #expect(!text.contains(root.path))
    #expect(!String(decoding: try #require(reply), as: UTF8.self).contains(root.path))

    let relative = await call(
        #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"add_document","arguments":{"project":"Alpha","file":"nope.md"}}}"#,
        api)
    #expect(try resultText(relative).contains("not an absolute path"))
}
