import ContextDomain
import Foundation

/// What a tool returns: content blocks for the model, optional structured
/// data, and whether the call failed.
///
/// Blocks are encoded as the MCP 2025-11-25 specification says. It also has
/// audio and links to resources. Add those here when a tool makes one.
///
/// It can't be sent as it is: see `CheckedReply`.
public struct ToolReply: Sendable, Equatable {
    public enum ContentBlock: Sendable, Equatable, Codable {
        case text(String)
        /// The bytes of the picture. They are sent as base64.
        case image(data: Data, mimeType: String)

        /// The JSON-RPC object for this block.
        public var jsonValue: JSONValue {
            switch self {
            case .text(let text):
                return .object(["type": .string("text"), "text": .string(text)])
            case .image(let data, let mimeType):
                return .object([
                    "type": .string("image"),
                    "data": .string(data.base64EncodedString()),
                    "mimeType": .string(mimeType),
                ])
            }
        }
    }

    /// Shorter spelling for the block type.
    public typealias Content = ContentBlock

    public var content: [ContentBlock]
    /// Structured result data, sent as `structuredContent` when present.
    /// `CheckedReply` wraps a non-object value in `{"value": ...}` because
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

    /// The `tools/call` result object. `isError` is sent only when true,
    /// matching what this server sent before ToolReply existed.
    var jsonValue: JSONValue {
        var object: [String: JSONValue] = ["content": .array(content.map(\.jsonValue))]
        if let structuredContent {
            if case .object = structuredContent {
                object["structuredContent"] = structuredContent
            } else {
                object["structuredContent"] = .object(["value": structuredContent])
            }
        }
        if isError { object["isError"] = .bool(true) }
        return .object(object)
    }

    /// All text blocks joined in order.
    var plainText: String {
        content.compactMap { block in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n")
    }
}

/// A reply on its way out, and the only kind the server and `contextctl` can
/// send. Making one blacks out passwords, keys and tokens in every text it
/// holds and says how many there were, so a tool can't forget to.
///
/// A tool that cuts a text into pages must also call `BlackOut` on the whole
/// text first and tell `BlackOutTally`: half a key looks like nothing. The
/// same goes for pictures, whose words can't be read here.
public struct CheckedReply: Sendable, Equatable {
    public let content: [ToolReply.ContentBlock]
    public let structuredContent: JSONValue?
    public let isError: Bool

    /// Runs `work` and checks what it returns or throws. A `ToolError`
    /// becomes a reply that says what was wrong. Anything else thrown may
    /// hold a path or a note's words, so only `failure` is said.
    static func make(failure: String, _ work: () async throws -> ToolReply) async -> CheckedReply {
        let tally = BlackOutTally(), names = BlackOutNames()
        return await BlackOutTally.$current.withValue(tally) {
            await BlackOutNames.$current.withValue(names) {
                do { return CheckedReply(try await work(), tally, names) } catch let error as ToolError {
                    return CheckedReply(.error(error.message), tally, names)
                } catch { return CheckedReply(.error(failure), tally, names) }
            }
        }
    }

    private init(_ reply: ToolReply, _ tally: BlackOutTally, _ names: BlackOutNames) {
        // Together: a password that one text names is hidden in all of them, also
        // when a tool covered that text by itself before.
        var texts = reply.content.compactMap { block in if case .text(let text) = block { text } else { nil } }
        if let value = reply.structuredContent { Self.strings(in: value, &texts) }
        let covered = Dictionary(zip(texts, BlackOut.cover(texts, hiding: names.values)), uniquingKeysWith: { first, _ in first })
        func blackedOut(_ text: String) -> String {
            guard let one = covered[text] else { return ContextAutomation.blackedOut(text, tally) }
            tally.add(one.secrets)
            return one.text
        }
        var content = reply.content.map { block -> ToolReply.ContentBlock in
            guard case .text(let text) = block else { return block }
            return .text(blackedOut(text))
        }
        var structured = reply.structuredContent.map { Self.cover($0, label: nil, tally, blackedOut) }
        if let line = BlackOut.line(tally.count) {
            content.append(.text(line))
            // An app may show the model only this.
            if let value = structured {
                var object = value.objectValue ?? ["value": value]
                object["blacked_out"] = .string(line)
                structured = .object(object)
            }
        }
        self.content = content
        structuredContent = structured
        isError = reply.isError
    }

    private static func strings(in value: JSONValue, _ out: inout [String]) {
        switch value {
        case .string(let text): out.append(text)
        case .array(let items): for item in items { strings(in: item, &out) }
        // Where a file is and what a field is called go by themselves: hidden
        // for a word on some page, nobody could open the one or read the other.
        case .object(let object): for (key, item) in object where key != "path" { strings(in: item, &out) }
        default: break
        }
    }

    /// Every string in it, the keys too. A value under a key such as
    /// `password` is judged as if they stood on one line.
    private static func cover(_ value: JSONValue, label: String?, _ tally: BlackOutTally, _ blackedOut: (String) -> String) -> JSONValue {
        func labelled(_ text: String) -> JSONValue? {
            guard let label, let covered = BlackOut.cover(value: text, label: label) else { return nil }
            tally.add(covered.secrets)
            return .string(covered.text)
        }
        switch value {
        case .string(let text): return labelled(text) ?? .string(label == "path" ? ContextAutomation.blackedOut(text, tally) : blackedOut(text))
        case .integer(let number): return labelled(String(number)) ?? value
        case .number(let number): return labelled(Int64(exactly: number).map(String.init) ?? String(number)) ?? value
        case .array(let items): return .array(items.map { cover($0, label: label, tally, blackedOut) })
        case .object(let object):
            // `"pin": {"value": 4821}`
            return .object(Dictionary(object.map { (ContextAutomation.blackedOut($0, tally), cover($1, label: $0.lowercased() == "value" ? label ?? $0 : $0, tally, blackedOut)) }, uniquingKeysWith: { first, _ in first }))
        default: return value
        }
    }

    /// All text blocks joined in order (the CLI's plain-string view).
    public var plainText: String { ToolReply(content: content).plainText }

    /// The `tools/call` result object.
    public var jsonValue: JSONValue { ToolReply(content: content, structuredContent: structuredContent, isError: isError).jsonValue }
}

/// Blacks out one text and counts it for the answer being made.
func blackedOut(_ text: String, _ tally: BlackOutTally? = .current) -> String {
    let covered = BlackOut.cover(text)
    tally?.add(covered.secrets)
    return covered.text
}
