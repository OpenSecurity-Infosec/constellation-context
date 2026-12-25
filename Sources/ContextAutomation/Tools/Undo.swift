import ContextDomain
import ContextStore
import Foundation

/// `undo`: takes back a turn of the AI that asks, and no one else's.
///
/// An AI that may only suggest takes back what still waits. What the person
/// has kept is in the note by their decision, so it stays.
public struct UndoTool: ContextTool {
    public init() {}

    public let name = "undo"
    public let title = "Undo own edits"
    public let description = """
        Take back everything you changed in one turn, in all its notes. Give \
        the `turn` that edit answered with. Only your own turns. What the \
        person has written since stays; where they changed the same words, \
        that note is left as it is and the answer says so.
        """
    public let readOnlyHint = false
    public let destructiveHint = true

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "turn": .object(["type": .string("string"), "description": .string("The `turn` edit answered with.")])
            ]),
            "required": .array([.string("turn")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        let level = context.levels.grant(for: context.agent).level
        guard let agent = context.agent, level != .reads else {
            throw ToolError.message(LevelRefusal.message(for: context.agent))
        }
        try arguments.rejectedUnknownArguments(["turn"])
        let turn = try arguments.requiredString("turn")
        // The level counts again now, in case it was lowered since this call
        // began; a writes undo must not run as one after a drop to suggests.
        let levelNow = context.levels.grant(for: agent).level
        guard levelNow != .reads else {
            throw ToolError.message(LevelRefusal.message(for: context.agent))
        }
        let reply: AgentReply
        do {
            guard case .agent(let answer) = try context.workspace.apply(
                .agent(levelNow == .writes ? .undo(turn: turn, agent: agent) : .withdraw(turn: turn, agent: agent))
            ) else { throw AgentEditError.couldNotSave }
            reply = answer
        } catch AgentEditError.noSuchTurn {
            throw ToolError.message("You have no turn with that id. Use the `turn` that edit answered with.")
        } catch let error as AgentEditError { throw ToolError.message(error.message) }

        guard !reply.notes.isEmpty else {
            return ToolReply(
                content: [.text("There is nothing left to take back in this turn.")],
                structuredContent: .object(["turn": .string(reply.turn), "notes": .array([])])
            )
        }
        var lines: [String] = [], notes: [JSONValue] = []
        for note in reply.notes {
            let (state, words, version) = Self.describe(note.outcome)
            lines.append("\(flattened(note.path)): \(words)")
            var fields: [String: JSONValue] = ["path": .string(note.path), "state": .string(state)]
            if let version { fields["version"] = .string(version) }
            notes.append(.object(fields))
        }
        return ToolReply(
            content: [.text(lines.joined(separator: "\n"))],
            structuredContent: .object(["turn": .string(reply.turn), "notes": .array(notes)])
        )
    }

    private static func describe(_ outcome: AgentReply.Outcome) -> (state: String, words: String, version: String?) {
        switch outcome {
        case .saved(let version): ("undone", "taken back. It is now version \(version).", version)
        case .unchanged: ("nothing_saved", "nothing of yours is in the note. What was waiting is withdrawn.", nil)
        case .needsPerson: ("needs_person", "left as it is. Only the person can decide this one, in Context, under What the AIs changed.", nil)
        case .staysSaved: ("stays_saved", "your saved changes stay. You may suggest and not write, so only the person can undo them, in Context, under What the AIs changed. What was waiting is withdrawn.", nil)
        case .missing: ("missing", "no note there any more, so nothing was taken back.", nil)
        case .readOnly: ("read_only", "the note is read-only, so nothing was taken back.", nil)
        case .notSaved, .waiting: ("not_saved", "could not be saved, so nothing was taken back. Try again.", nil)
        }
    }
}
