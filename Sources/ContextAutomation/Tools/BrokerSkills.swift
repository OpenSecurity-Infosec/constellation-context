import ContextStore
import Foundation

extension ToolRegistry {
    /// Only for a broker explicitly given this folder. Do not add these to
    /// standard: a normal AI session has no authority to publish instructions.
    public static func skills(_ library: SkillLibrary) -> ToolRegistry {
        ToolRegistry(BrokerAction.allCases.map { BrokerTool(action: $0, library: library) })
    }
}

private enum BrokerAction: String, CaseIterable {
    case list, read, add, update, remove

    var parameters: [String] {
        switch self {
        case .list: []
        case .read: ["slug"]
        case .add: ["slug", "source"]
        case .update: ["slug", "source", "expected"]
        case .remove: ["slug", "expected"]
        }
    }
}

private struct BrokerTool: ContextTool {
    let action: BrokerAction
    let library: SkillLibrary
    var name: String { "skills_" + action.rawValue }
    var title: String { action.rawValue.capitalized + (action == .list ? " skills" : " skill") }
    var description: String {
        switch action {
        case .list: "List skill metadata, revisions and invalid entries without instructions."
        case .read: "Read exact SKILL.md source and revision by slug."
        case .add: "Create a new skill from complete SKILL.md source without secrets."
        case .update: "Replace complete source, keeping extensions. Supply the expected SHA-256 revision."
        case .remove: "Remove the skill at the expected SHA-256 revision."
        }
    }
    var readOnlyHint: Bool { action == .list || action == .read }
    var destructiveHint: Bool { action == .update || action == .remove }
    var inputSchema: JSONValue {
        let fields = action.parameters.map { ($0, JSONValue.object(["type": .string("string")])) }
        return .object([
            "type": .string("object"), "properties": .object(Dictionary(uniqueKeysWithValues: fields)),
            "required": .array(action.parameters.map(JSONValue.string)), "additionalProperties": .bool(false),
        ])
    }

    func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        guard Set(arguments.keys) == Set(action.parameters), arguments.values.allSatisfy({ $0.stringValue != nil })
        else { throw ToolError.message("Invalid skill arguments.") }
        let slug = arguments["slug"]?.stringValue ?? ""
        let expected = arguments["expected"]?.stringValue ?? ""
        let source = Data((arguments["source"]?.stringValue ?? "").utf8)
        let operation: SkillOperation = switch action {
        case .list: .list
        case .read: .read(slug)
        case .add: .add(slug, source)
        case .update: .update(slug, source, expected: expected)
        case .remove: .remove(slug, expected: expected)
        }
        do {
            let result: Data
            let encoder = JSONEncoder()
            switch try await library.apply(operation) {
            case .list(let items): result = try encoder.encode(items)
            case .document(let skill):
                struct Reply: Encodable {
                    let skill: BrokerSkill.Summary
                    let source: String?
                }
                result = try encoder.encode(Reply(skill: skill.summary, source: action == .read ? skill.source : nil))
            case .removed: result = try encoder.encode(["removed": true])
            }
            return ToolReply(content: [.text(String(decoding: result, as: UTF8.self))],
                             structuredContent: try JSONDecoder().decode(JSONValue.self, from: result))
        } catch let error as SkillError {
            throw ToolError.message(error.rawValue)
        } catch {
            throw ToolError.message(SkillError.unavailable.rawValue)
        }
    }
}
