import ContextDomain
import ContextStore
import Foundation

/// `edit`: replaces words in one note, as far as the person lets this AI.
///
/// No answer holds words of the note. A private note, a companion, the
/// Clipboard, the trash and a missing note all answer as `read_note` does.
public struct EditTool: ContextTool {
    public init() {}

    public let name = "edit"
    public let title = "Edit note"
    public let description = """
        Replace words in one note. Read it with read_note first and send its \
        `version` as `base`. Each `find` must be in the note exactly once. All \
        changes are made, or none. Depending on what the person allows, the \
        edit is saved, waits for them to keep it, or is refused; the answer \
        says which. Only notes in Scratch and in projects can be edited; \
        read_note reads others too. The person may press Stop, which ends \
        the turn.
        """
    public let readOnlyHint = false
    public let destructiveHint = true

    public var inputSchema: JSONValue {
        func text(_ description: String) -> JSONValue {
            .object(["type": .string("string"), "description": .string(description)])
        }
        return .object([
            "type": .string("object"),
            "properties": .object([
                "path": text("The vault-relative path of the note, as read_note gave it."),
                "base": text("The `version` read_note gave."),
                "changes": .object([
                    "type": .string("array"),
                    "minItems": .integer(1),
                    "maxItems": .integer(Int64(AgentEditRequest.maxChanges)),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "find": text("The exact words to replace, with enough around them to be in the note only once."),
                            "replace": text("The new words. Empty to delete."),
                            "why": text("The reason, in one short line for the person, who sees it beside the change. Leave it out when the new words say enough."),
                        ]),
                        "required": .array([.string("find"), .string("replace")]),
                        "additionalProperties": .bool(false),
                    ]),
                ]),
                "turn": text("The `turn` of an earlier edit, when this one is part of the same piece of work. They are then undone together. Leave out to start a new one."),
                "did": text("What this piece of work does, in one short line for the person."),
                "more": .object([
                    "type": .string("boolean"),
                    "description": .string("True when more edits of this turn follow. The person then sees that you are still writing. Leave out with the last one."),
                ]),
            ]),
            "required": .array([.string("path"), .string("base"), .string("changes")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        // Everything up to `FileGate` is the same for a note that is there
        // and one that isn't.
        let grant = context.levels.grant(for: context.agent)
        guard let agent = context.agent, grant.level != .reads else {
            throw ToolError.message(LevelRefusal.message(for: context.agent))
        }
        try arguments.rejectedUnknownArguments(["path", "base", "changes", "turn", "did", "more"])
        let path = try arguments.requiredString("path"), base = try arguments.requiredString("base")
        let changes = try arguments.requiredArray("changes").enumerated().map(Self.change)
        guard !changes.contains(where: { BlackOut.holdsMark($0.find) || BlackOut.holdsMark($0.replace) }) else {
            throw ToolError.message(BlackOut.markRefusal)
        }
        let more: Bool? = if let value = arguments["more"], !value.isNull { try arguments.requiredBool("more") } else { nil }
        let request = AgentEditRequest(
            path: path, base: base, changes: changes,
            turn: try arguments.optionalString("turn") ?? Self.newTurn(), agent: agent,
            did: try arguments.optionalString("did"), more: more
        )

        // Notes of pads and projects' documents, less those with parts left
        // out for AIs. `read_note` reads notes in other folders too.
        let vault = context.workspace.vault
        guard context.workspace.locate(relativePath: path) != nil else {
            throw await NoteNotFound.elsewhere(path, context, can: "edited")
        }
        let gate = FileGate(vault: vault, companionNames: await context.companionNames(beside: vault.url(forRelativePath: path)), agent: context.agent)
        do {
            guard try gate.open(path).marks == .nothing else { throw Self.notFound(path) }
        } catch FileGate.Refusal.failed(.changedWhileReading) {
            throw ToolError.message(AgentEditError.busy.message)
        } catch is FileGate.Refusal { throw Self.notFound(path) }

        // The gate may have taken a while on a large note: the level counts
        // again now, at the moment the change is made.
        let now = context.levels.grant(for: agent)
        guard now.level != .reads else {
            throw ToolError.message(LevelRefusal.message(for: context.agent))
        }

        let reply: AgentReply
        do {
            guard case .agent(let answer) = try context.workspace.apply(
                .agent(.edit(request, saving: now.savesRightAway ? .rightAway : .hold))
            ) else { throw AgentEditError.couldNotSave }
            reply = answer
        } catch let error as AgentEditError { throw ToolError.message(Self.message(error, path: path)) }

        guard let note = reply.notes.first else { throw ToolError.message(AgentEditError.couldNotSave.message) }
        let state: String, version: String, line: String
        switch note.outcome {
        case .saved(let now):
            (state, version) = ("saved", now)
            line = "Saved. The note is now version \(now)."
        case .waiting(let now):
            (state, version) = ("waiting", now)
            line = "Waiting for the person to keep it. The note has not changed: it is still version \(now)."
        case .unchanged, .needsPerson, .missing, .readOnly, .notSaved, .staysSaved:
            throw ToolError.message(AgentEditError.couldNotSave.message)
        }
        return ToolReply(
            content: [.text("\(line) This is turn \(reply.turn). Send that as `turn` with more edits of the same work, or to undo to take it back.")],
            structuredContent: .object([
                "path": .string(note.path), "state": .string(state), "version": .string(version), "turn": .string(reply.turn),
            ])
        )
    }

    static func newTurn() -> String {
        "t-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    }

    private static func notFound(_ path: String) -> ToolError { .message(NoteNotFound.message(path: path)) }

    private static func change(_ index: Int, _ value: JSONValue) throws -> AgentReplacement {
        guard let fields = value.objectValue else {
            throw ToolError.wrongType(argument: "changes[\(index)]", expected: "an object with `find` and `replace`", actual: value.typeName)
        }
        do {
            try fields.rejectedUnknownArguments(["find", "replace", "why"])
            return AgentReplacement(
                find: try fields.requiredString("find"), replace: try fields.requiredString("replace"),
                why: try fields.optionalString("why") ?? ""
            )
        } catch let error as ToolError { throw ToolError.message("Change \(index + 1): \(error.message)") }
    }

    /// The engine's own words, except where those hold a passage of the note:
    /// the AI gets that from `read_note`, which hides what has to be hidden.
    static func message(_ error: AgentEditError, path: String) -> String {
        switch error {
        case .noSuchNote:
            NoteNotFound.message(path: path)
        case .notFound(let change, _):
            "Change \(change + 1): those words are not in the note. Nothing was changed. Read it with read_note and copy them exactly, spaces and line ends too. Words that are blacked out can't be found."
        case .foundSeveral(let change, let count):
            "Change \(change + 1): those words are in the note \(count) times. Nothing was changed. Include more of the text around the one you mean."
        case .stale(let change, _, _):
            "Change \(change + 1): the note has changed since you read it, and those words are gone. Nothing was changed. Read it again with read_note and edit that version."
        case .alreadyWaiting(let change, _):
            "Change \(change + 1): you already have a change waiting on those words. Nothing was changed. Leave it to the person, or take that turn back with undo first."
        default:
            error.message
        }
    }
}

/// What an AI that may only read is told by `edit` and `undo`.
enum LevelRefusal {
    static func message(for agent: String?) -> String {
        guard let agent else {
            return "Context doesn't know which AI this is, so it may only read. Nothing was changed. "
                + "Connect with a name in `clientInfo`, and the person can then allow it more in Context, under Settings, AIs."
        }
        return "This AI (\(truncatedForMessage(agent, limit: 64))) may read notes but not change them. Nothing was changed. "
            + "Only the person can change that, in Context, under Settings, AIs."
    }
}
