import Foundation

/// What a tool returns: content blocks for the model, optional structured
/// data, and whether the call failed.
///
/// Only `.text` blocks exist today. Card A1 adds image, audio and link
/// blocks as new cases here; the wire encoding and MCP layer stay put.
public struct ToolReply: Sendable, Equatable {
    public enum ContentBlock: Sendable, Equatable, Codable {
        // A1 adds: case image(data: String, mimeType: String)
        //          case audio(data: String, mimeType: String)
        //          case resourceLink(uri: String, name: String, mimeType: String?)
        case text(String)

        /// The JSON-RPC object for this block.
        public var jsonValue: JSONValue {
            switch self {
            case .text(let text):
                return .object(["type": .string("text"), "text": .string(text)])
            }
        }
    }

    /// Shorter spelling for the block type.
    public typealias Content = ContentBlock

    public var content: [ContentBlock]
    /// Structured result data, sent as `structuredContent` when present.
    /// The MCP layer wraps a non-object value in `{"value": ...}` because
    /// the specification requires an object there.
    public var structuredContent: JSONValue?
    public var isError: Bool

    public init(content: [ContentBlock], structuredContent: JSONValue? = nil, isError: Bool = false) {
        self.content = content
        self.structuredContent = structuredContent
        self.isError = isError
    }

    /// A single text block, the reply every current tool makes.
    public static func text(_ text: String) -> ToolReply {
        ToolReply(content: [.text(text)])
    }

    /// A failed call the model can act on: sent with `isError: true`.
    public static func error(_ message: String) -> ToolReply {
        ToolReply(content: [.text(message)], isError: true)
    }

    /// All text blocks joined in order (the CLI's plain-string view).
    public var plainText: String {
        content.compactMap { block in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n")
    }

    /// The `tools/call` result object. `isError` is sent only when true,
    /// matching what this server sent before ToolReply existed.
    public var jsonValue: JSONValue {
        var object: [String: JSONValue] = [
            "content": .array(content.map(\.jsonValue))
        ]
        if let structuredContent {
            if case .object = structuredContent {
                object["structuredContent"] = structuredContent
            } else {
                object["structuredContent"] = .object(["value": structuredContent])
            }
        }
        if isError {
            object["isError"] = .bool(true)
        }
        return .object(object)
    }
}
