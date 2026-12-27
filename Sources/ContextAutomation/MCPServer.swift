import ContextDomain
import CryptoKit
import Foundation

/// The stdio MCP server: one JSON-RPC message per line in, one per line out.
///
/// Behaviour, chosen against the 2025-11-25 specification and kept valid
/// for the older versions below (same stdio framing, `tools/list` and
/// `tools/call` shapes):
/// - `initialize` answers with the client's requested protocol version
///   when supported, otherwise our newest.
/// - A notification (no `id`) never gets a reply and never runs a tool.
/// - String, number and null ids are preserved exactly in replies.
/// - Unknown tools and malformed requests are JSON-RPC protocol errors;
///   tool failures are `isError` results a model can act on.
/// - A batch array is answered element by element (one JSON array line),
///   an empty batch is a single invalid-request error, and an empty or
///   malformed line never stops the loop.
public enum MCP {
    /// Newest first. The last entry is the version this server first spoke.
    public static let supportedProtocolVersions = [
        "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05",
    ]

    public static var latestProtocolVersion: String {
        supportedProtocolVersions.first ?? "2025-11-25"
    }

    // JSON-RPC error codes.
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602

    /// One line of input, or `nil` for "say nothing" (empty lines and
    /// notifications). The CLI writes the returned data plus a newline;
    /// nothing else may reach stdout.
    public static func respond(_ data: Data, automation: Automation) async -> Data? {
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        guard let value = decoded else {
            return encode(errorObject(id: .null, code: parseError, message: "Parse error: not valid JSON."))
        }

        switch value {
        case .array(let batch):
            guard !batch.isEmpty else {
                return encode(errorObject(id: .null, code: invalidRequest, message: "Invalid request: empty batch."))
            }
            var replies: [JSONValue] = []
            for element in batch {
                if case .object(let object) = element,
                   let reply = await respondToObject(object, automation: automation) {
                    replies.append(reply)
                } else if case .object = element {
                    continue // a notification inside a batch says nothing
                } else {
                    replies.append(errorObject(id: .null, code: invalidRequest,
                                               message: "Invalid request: batch items must be objects."))
                }
            }
            guard !replies.isEmpty else { return nil }
            return encode(.array(replies))
        case .object(let object):
            guard let reply = await respondToObject(object, automation: automation) else { return nil }
            return encode(reply)
        default:
            return encode(errorObject(id: .null, code: invalidRequest,
                                      message: "Invalid request: expected a JSON-RPC object."))
        }
    }
}

// MARK: - One request object

extension MCP {
    static func respondToObject(_ object: [String: JSONValue], automation: Automation) async -> JSONValue? {
        let isNotification = object["id"] == nil
        let id = validId(object["id"]) ?? .null

        func fail(_ code: Int, _ message: String) -> JSONValue? {
            isNotification ? nil : errorObject(id: id, code: code, message: message)
        }

        // A result/error with no method is a reply to a request we sent.
        // We never send requests, so there is nothing to do with it.
        if object["method"] == nil, object["result"] != nil || object["error"] != nil {
            return nil
        }

        guard object["jsonrpc"]?.stringValue == "2.0" else {
            if isNotification { return nil }
            return errorObject(id: id, code: invalidRequest,
                               message: "Invalid request: jsonrpc must be \"2.0\".")
        }
        guard let method = object["method"]?.stringValue, !method.isEmpty else {
            if isNotification { return nil }
            return errorObject(id: id, code: invalidRequest,
                               message: "Invalid request: method must be a non-empty string.")
        }
        // Notifications are answered with silence and never acted on.
        if isNotification { return nil }
        if object["id"] != nil, validId(object["id"]) == nil {
            return errorObject(id: .null, code: invalidRequest,
                               message: "Invalid request: id must be a string, number or null.")
        }

        let params: [String: JSONValue]?
        switch object["params"] {
        case nil, .null: params = nil
        case .object(let value): params = value
        default:
            return fail(invalidParams, "Invalid params: params must be an object.")
        }

        switch method {
        case "initialize":
            let name = params?["clientInfo"]?.objectValue?["name"]?.stringValue
            automation.session.app = ClientApp.named(name)
            automation.session.agent = AgentName.clean(name)
            let root = automation.workspace.vault.root.resolvingSymlinksInPath().standardizedFileURL
            let scope = SHA256.hash(data: Data(root.path.utf8)).map { String(format: "%02x", $0) }.joined()
            return resultObject(id: id, value: initializeResult(params: params, scope: scope))
        case "ping":
            return resultObject(id: id, value: .object([:]))
        case "experimental/pointing":
            // A local UI request, deliberately absent from the model's tools.
            guard automation.toolContext.agent == "servitor", params?.count == 1,
                  let receipt = params?["walkthrough"]?.stringValue.flatMap(UUID.init(uuidString:)) else {
                return fail(invalidParams, "Expected a walkthrough receipt.")
            }
            guard let data = try? await automation.toolContext.response(kind: "pointing", payload: Data(receipt.uuidString.utf8), seconds: 25),
                  let channel = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
                return fail(-32000, "Pointing unavailable.")
            }
            return resultObject(id: id, value: .object(["channel": .string(channel.uuidString)]))
        case "tools/list":
            let tools = automation.registry.tools.map(\.listEntry)
            return resultObject(id: id, value: .object(["tools": .array(tools)]))
        case "tools/call":
            return await callTool(params: params, id: id, automation: automation)
        default:
            return fail(methodNotFound, "Method not found: \(truncatedForMessage(method)).")
        }
    }

    static func initializeResult(params: [String: JSONValue]?, scope: String) -> JSONValue {
        let requested = params?["protocolVersion"]?.stringValue
        let version = requested.flatMap { supportedProtocolVersions.contains($0) ? $0 : nil }
            ?? latestProtocolVersion
        return .object([
            "protocolVersion": .string(version),
            "capabilities": .object([
                "tools": .object(["listChanged": .bool(false)]),
                "experimental": .object(["workspaceScope": .object(["id": .string(scope)]), "pointing": .integer(1)]),
            ]),
            "serverInfo": .object(["name": .string("contextctl"), "version": .string("1.0")]),
        ])
    }

    static func callTool(params: [String: JSONValue]?, id: JSONValue, automation: Automation) async -> JSONValue {
        guard let params else {
            return errorObject(id: id, code: invalidParams,
                               message: "Invalid params: params must be an object with name and optional arguments.")
        }
        guard let name = params["name"]?.stringValue, !name.isEmpty else {
            return errorObject(id: id, code: invalidParams,
                               message: "Invalid params: `name` must be a non-empty string.")
        }
        let arguments: [String: JSONValue]
        switch params["arguments"] {
        case nil, .null:
            arguments = [:] // a missing arguments object means no arguments
        case .object(let value):
            arguments = value
        default:
            return errorObject(id: id, code: invalidParams,
                               message: "Invalid params: `arguments` must be an object.")
        }
        do {
            return toolResult(id: id, try await automation.registry.call(name, arguments: arguments, context: automation.toolContext))
        } catch {
            // Only an unknown name is thrown. The rest is in the reply.
            let message = (error as? ToolError)?.message ?? "Unknown tool."
            return errorObject(id: id, code: invalidParams, message: message)
        }
    }
}

// MARK: - JSON-RPC envelopes

extension MCP {
    /// String, number and null ids are valid and preserved; anything else
    /// (boolean, array, object) is not an id.
    static func validId(_ value: JSONValue?) -> JSONValue? {
        switch value {
        case .string, .integer, .number, .null: return value
        default: return nil
        }
    }

    /// The one way a tool's answer is sent, so it must be a checked one.
    static func toolResult(id: JSONValue, _ reply: CheckedReply) -> JSONValue { resultObject(id: id, value: reply.jsonValue) }

    static func resultObject(id: JSONValue, value: JSONValue) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": value])
    }

    static func errorObject(id: JSONValue, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object(["code": .integer(Int64(code)), "message": .string(BlackOut.cover(message).text)]),
        ])
    }

    static func encode(_ value: JSONValue) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(value)
    }
}
