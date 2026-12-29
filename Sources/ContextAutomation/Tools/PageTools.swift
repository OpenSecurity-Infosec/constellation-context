import ContextDomain
import ContextStore
import Foundation

extension ToolContext {
    func present(kind: String, payload: Data, id: UUID = UUID()) async throws -> UUID {
        guard let agent, AgentName.clean(agent) == agent, displayName != nil else {
            throw ToolError.message("Connect with an app name before asking to use the page.")
        }
        let envelope = DisplayEnvelope(id: id, agent: agent, kind: kind, payload: payload)
        let exchange = DisplayExchange(workspace.vault)
        guard let link = envelope.link else { throw ToolError.message("Could not prepare a display link.") }
        do {
            try Task.checkCancellation()
            try exchange.send(envelope)
            try await openLink(link)
            return envelope.id
        } catch {
            exchange.discard(envelope.id)
            try Task.checkCancellation()
            if kind == ShowRequest.kind { throw error }
            throw ToolError.message("Could not reach Context.")
        }
    }

    func response(kind: String, payload: Data, seconds: Int = 90) async throws -> Data {
        let exchange = DisplayExchange(workspace.vault)
        let id = UUID()
        let lease = try exchange.waitForAnswer(id)
        defer { try? lease.close(); exchange.discard(id) }
        _ = try await present(kind: kind, payload: payload, id: id)
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let answer = exchange.take(id, reply: true) {
                guard answer.kind == kind, answer.agent == agent, !answer.payload.isEmpty else { break }
                return answer.payload
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        throw ToolError.message(kind == "show_note" ? "Context could not confirm the note was opened." : "No answer was shared.")
    }
}

public struct AskTool: ContextTool {
    public init() {}
    public let name = "ask"
    public let title = "Ask on this page"
    public let description = "Ask one question on the open note. Give two to six choices. Wait up to 90 seconds for the person's answer."
    public let readOnlyHint = false
    public var inputSchema: JSONValue { .object([
        "type": .string("object"), "additionalProperties": .bool(false),
        "required": .array([.string("path"), .string("question"), .string("choices")]),
        "properties": .object([
            "path": .object(["type": .string("string")]), "question": .object(["type": .string("string")]),
            "choices": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "minItems": .integer(2), "maxItems": .integer(6)]),
        ]),
    ]) }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        try arguments.rejectedUnknownArguments(["path", "question", "choices"])
        let path = try arguments.requiredString("path")
        let values = try arguments.requiredArray("choices")
        let choices = values.compactMap(\.stringValue)
        guard choices.count == values.count, let question = try PageQuestion(question: arguments.requiredString("question"), choices: choices, path: path) else {
            throw ToolError.message("Use one short question and two to six distinct choices.")
        }
        let gate = FileGate(vault: context.workspace.vault, agent: context.agent)
        guard let file = try? gate.open(path), file.marks == .nothing else { throw ToolError.message(NoteNotFound.message(path: path)) }
        let data = try await context.response(kind: name, payload: JSONEncoder().encode(question))
        guard let index = try? JSONDecoder().decode(Int.self, from: data), choices.indices.contains(index),
              (try? gate.confirm(file)) != nil else { throw ToolError.message("No answer was shared.") }
        return ToolReply(content: [.text(choices[index])], structuredContent: .object(["choice": .integer(Int64(index))]))
    }
}

public struct LookTool: ContextTool {
    public init() {}
    public let name = "look"
    public let title = "Look at the open note"
    public let description = "Ask permission once for this look. The person can share the open note's path, selection and a picture of the visible text."
    public let readOnlyHint = false
    public var inputSchema: JSONValue { .object(["type": .string("object"), "properties": .object([:]), "additionalProperties": .bool(false)]) }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        try arguments.rejectedUnknownArguments([])
        let data = try await context.response(kind: name, payload: Data())
        guard let reading = try? JSONDecoder().decode(PageReading.self, from: data),
              let file = try? FileGate(vault: context.workspace.vault, agent: context.agent).open(reading.path),
              file.file.hash == reading.version, !reading.picture.isEmpty, reading.picture.count <= 2_500_000,
              reading.selection.utf16.count <= 10_000, file.marks == .nothing else {
            throw ToolError.message("No answer was shared.")
        }
        return ToolReply(content: [.text("\(reading.path)\nSelection: \(reading.selection)"), .image(data: reading.picture, mimeType: "image/png")],
                         structuredContent: .object(["path": .string(reading.path), "selection": .string(reading.selection)]))
    }
}
