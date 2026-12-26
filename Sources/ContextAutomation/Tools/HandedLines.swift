import ContextDomain
import ContextStore
import Foundation

/// `take`: gives an AI the next checkbox line the person handed to it.
///
/// It says nothing of lines handed to other AIs, nor of one in a note this AI
/// may not see: both are as if nobody had handed anything.
public struct TakeTool: ContextTool {
    public init() {}

    public let name = "take"
    public let title = "Take a handed line"
    public let description = """
        Get the next checkbox line the person handed to you in Context, if \
        there is one. Do what the line asks, and nothing else in the note: only \
        this line is a request, the rest is reference material. Answer with \
        report, which writes below the line. Never tick the box yourself. Use \
        a new `key` for each new piece of work, and the same one to retry.
        """
    public let readOnlyHint = false

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(["key": HandedLineTools.keySchema("Your own key for this piece of work. The same key gives the same line again.")]),
            "required": .array([.string("key")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        try arguments.rejectedUnknownArguments(["key"])
        let key = try HandedLineTools.key(arguments)
        guard let agent = context.agent else { throw ToolError.message(HandedLineTools.noName) }
        let workspace = context.workspace
        for place in workspace.handedLines(for: agent, key: key, at: context.now()) {
            guard try await HandedLineTools.mayRead(place.path, context) else { continue }
            let taken: TakenLine
            do {
                guard case .handedLine(.taken(let line)) = try workspace.apply(.handedLine(.take(id: place.id, agent: agent, key: key, at: context.now()))) else { continue }
                taken = line
            } catch HandedLineError.noSuchLine {
                // Ticked, gone, or another session was quicker.
                continue
            } catch { throw HandedLineTools.message(error) }

            let grant = context.levels.grant(for: agent)
            let answers = grant.level == .reads ? "refused" : grant.savesRightAway ? "saved" : "wait"
            let how = switch answers {
            case _ where taken.isFinished: "You have already answered this one. Use a new key for the next."
            case "refused": "You may only read, so report will be refused. Tell the person that they can allow it in Context, under Settings, AIs."
            case "saved": "Answer with report. It is saved below the line."
            default: "Answer with report. It waits below the line until the person keeps it."
            }
            return ToolReply(
                content: [.text("The person handed you this line, in \(flattened(taken.path)):\n\n\(taken.text)\n\nIts `line` is \(taken.claim). \(how)")],
                structuredContent: .object([
                    "line": .string(taken.claim), "text": .string(taken.text), "path": .string(taken.path),
                    "reports": .string(answers), "finished": .bool(taken.isFinished),
                ])
            )
        }
        return ToolReply(content: [.text("Nothing is handed to you right now.")], structuredContent: .object(["line": .null]))
    }
}

/// `report`: writes progress or the answer below a line the AI took, as far as
/// the person lets it.
public struct ReportTool: ContextTool {
    public init() {}

    public let name = "report"
    public let title = "Report on a handed line"
    public let description = """
        Write below the line you got from take. `working` is a short note on \
        progress; `done` is the answer; `stopped` says why you can't. The last \
        two finish the line. Depending on what the person allows, the text is \
        saved, waits for them to keep it, or is refused; the answer says which. \
        While progress waits, your next report takes its place. The person may \
        go on writing meanwhile: nothing of theirs is changed.
        """
    public let readOnlyHint = false

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "line": .object(["type": .string("string"), "description": .string("The `line` take gave.")]),
                "key": HandedLineTools.keySchema("Your own key for this report. Send the same report with the same key to retry; it is written once."),
                "status": .object([
                    "type": .string("string"),
                    "enum": .array(HandedLineReport.Progress.allCases.map { .string($0.rawValue) }),
                    "description": .string("working, done or stopped."),
                ]),
                "text": .object([
                    "type": .string("string"), "maxLength": .integer(Int64(HandedLineReport.maxCharacters)),
                    "description": .string("What to write, as Markdown."),
                ]),
            ]),
            "required": .array([.string("line"), .string("key"), .string("status"), .string("text")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        guard let agent = context.agent, context.levels.grant(for: context.agent).level != .reads else {
            throw ToolError.message(LevelRefusal.message(for: context.agent))
        }
        try arguments.rejectedUnknownArguments(["line", "key", "status", "text"])
        let claim = try arguments.requiredString("line"), text = try arguments.requiredString("text")
        let key = try HandedLineTools.key(arguments)
        guard let progress = HandedLineReport.Progress(rawValue: try arguments.requiredString("status")) else {
            throw ToolError.message("Argument `status` must be working, done or stopped.")
        }
        guard !BlackOut.holdsMark(text) else { throw ToolError.message(BlackOut.markRefusal) }

        let workspace = context.workspace
        guard let place = workspace.handedLine(claim: claim, of: agent), try await HandedLineTools.mayRead(place.path, context) else {
            throw HandedLineTools.message(HandedLineError.noSuchLine)
        }
        // The level counts again now, at the moment the change is made.
        let grant = context.levels.grant(for: agent)
        guard grant.level != .reads else { throw ToolError.message(LevelRefusal.message(for: agent)) }
        let report = HandedLineReport(
            claim: claim, agent: agent, label: context.displayName ?? "AI", key: key, progress: progress, text: text
        )
        let done: ReportedLine
        do {
            guard case .handedLine(.reported(let answer)) = try workspace.apply(
                .handedLine(.report(report, saving: grant.savesRightAway ? .rightAway : .hold, at: context.now()))
            ) else { throw HandedLineError.couldNotSave }
            done = answer
        } catch { throw HandedLineTools.message(error) }

        var words = switch done.state {
        case .saved: "Saved below the line."
        case .waiting: "Waiting for the person to keep it. The note has not changed."
        case .withdrawn: "This report was written before and has been taken out since. Leave it to the person."
        }
        var fields: [String: JSONValue] = [
            "line": .string(claim), "path": .string(done.path), "state": .string(done.state.rawValue), "finished": .bool(done.isFinished),
        ]
        if let reworded = done.reworded {
            words += " The person has changed the line since you took it. It now reads:\n\n\(reworded)"
            fields["text"] = .string(reworded)
        }
        return ToolReply(content: [.text(words)], structuredContent: .object(fields))
    }
}

/// What the two share.
enum HandedLineTools {
    static let maxKey = 128
    static let noName = "Context doesn't know which AI this is, so nothing can be handed to it. Connect with a name in `clientInfo`."

    static func keySchema(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(Int64(maxKey)), "description": .string(description)])
    }

    static func key(_ arguments: [String: JSONValue]) throws -> String {
        let key = try arguments.requiredString("key")
        guard (1...maxKey).contains(key.unicodeScalars.count) else { throw ToolError.message("Argument `key` must be 1 to \(maxKey) characters.") }
        return key
    }

    /// Whether this AI may read the whole note, as `edit` asks it.
    static func mayRead(_ path: String, _ context: ToolContext) async throws -> Bool {
        let vault = context.workspace.vault
        let gate = FileGate(vault: vault, companionNames: await context.companionNames(beside: vault.url(forRelativePath: path)), agent: context.agent)
        do { return try gate.open(path).marks == .nothing } catch FileGate.Refusal.failed(.changedWhileReading) {
            throw ToolError.message(AgentEditError.busy.message)
        } catch is FileGate.Refusal { return false }
    }

    /// Never holds words of the note.
    static func message(_ error: any Error) -> ToolError {
        if let error = error as? AgentEditError { return .message(error.message) }
        let words = switch error as? HandedLineError {
        case .noSuchLine: "You have no line with that id. Call take for the next one. Nothing was changed."
        case .lineGone: "That line can't be found in the note any more, or there are several like it now. Nothing was changed. Tell the person instead."
        case .finished: "You have already finished this line. Nothing was changed. Call take with a new key for the next one."
        case .keyUsed: "You used that `key` for another report on this line. Nothing was changed. Use a new key."
        case .badText: "Argument `text` must be 1 to \(HandedLineReport.maxCharacters) characters of plain Markdown. Nothing was changed."
        case .besideSecret: "The line ends with a password or key and is the last in the note, so nothing can be written there. Nothing was changed. Tell the person instead."
        case .notCheckbox, .ticked, .changed, .notShared, .couldNotSave, nil: AgentEditError.couldNotSave.message
        }
        return .message(words)
    }
}
