import ContextDomain
import ContextStore
import ContextVault
import Foundation

/// The one not-found answer the note tools give. A private note, the
/// Clipboard, the trash and a missing note are indistinguishable: the
/// message names only what was asked for, with no suggestions, so it
/// cannot leak that such a note exists or what it is near.
enum NoteNotFound {
    static func message(path: String) -> String {
        "No note called \(truncatedForMessage(path)). Check the path and try again."
    }

    /// The answer of a tool that works only on the notes Context opens in a pad
    /// (`Workspace.locate`) for a path that is none of them. `read_note` gives
    /// notes of other folders too, and there this says what is wrong. Whatever
    /// `read_note` would not give is missing.
    static func elsewhere(_ path: String, _ context: ToolContext, can verb: String) async -> ToolError {
        var gate = FileGate(vault: context.workspace.vault, agent: context.agent)
        guard ["md", "markdown"].contains((path as NSString).pathExtension.lowercased()), let place = gate.locate(path) else {
            return .message(message(path: path))
        }
        gate.companionNames = await context.companionNames(beside: place.url)
        guard let allowed = try? gate.open(path), allowed.marks == .nothing else { return .message(message(path: path)) }
        return .message(
            "\(truncatedForMessage(path)) can be read with read_note, but not \(verb) here. Nothing was done. "
            + "Only notes in Scratch, and the context.md and docs of a project, can be \(verb).")
    }
}

/// `show_note`: opens one note in Context through the injected opener.
/// A private note answers exactly like a missing one and is not
/// opened: saying "shown" would tell the caller it exists.
public struct ShowNoteTool: ContextTool {
    public init() {}

    public let name = "show_note"
    public let title = "Show note"
    public let description = """
        Open one note in Context, named by the vault-relative path that \
        create_note or search returned. Only notes in Scratch and in projects \
        can be opened. Changes nothing in the vault.
        """
    public let readOnlyHint = false

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "path": .object([
                    "type": .string("string"),
                    "description": .string("The vault-relative path of the note, as returned by create_note or search."),
                ]),
                "confirm": .object(["type": .string("boolean"), "description": .string("Wait for the app to confirm it received this note. Requires a named client.")]),
            ]),
            "required": .array([.string("path")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        try arguments.rejectedUnknownArguments(["path", "confirm"])
        let confirm = try arguments["confirm"] == nil ? false : arguments.requiredBool("confirm")
        let path = try arguments.requiredString("path")
        let workspace = context.workspace
        guard let location = workspace.locate(relativePath: path) else {
            throw await NoteNotFound.elsewhere(path, context, can: "opened")
        }
        let file: URL
        switch location {
        case .note(let pad, let id):
            guard let url = workspace.store(for: pad).fileURL(id: id) else {
                throw ToolError.message(NoteNotFound.message(path: path))
            }
            file = url
        case .document(let project, let fileName):
            file = workspace.project(project).docs.appendingPathComponent(fileName)
        }
        // Private (or unreadable) answers exactly like missing, and
        // the opener is never called. With parts left out for AIs it can
        // still be shown: only the person sees it. A Client data pack that does
        // not list this AI is missing here too.
        let companions = CompanionRule(vault: workspace.vault, companionNames: await context.companionNames(beside: file))
        guard FileGate(vault: workspace.vault).locate(path) != nil,
              let data = ReadNoteTool.bytes(of: file), let text = NoteFileText.decode(data),
              !Companion.isCompanion(text), PackManifest.mayOpen(text, ai: context.agent),
              let hidden = try? workspace.vault.hiddenFromAIs(), !hidden.hides(file, data),
              ![.hidden, .unclear].contains(companions.verdict(for: file, bytes: data)) else {
            throw ToolError.message(NoteNotFound.message(path: path))
        }
        let canonical = workspace.vault.relativePath(of: file) ?? path
        if confirm {
            let response = try await context.response(kind: name, payload: Data(canonical.utf8), seconds: 6)
            switch String(decoding: response, as: UTF8.self) {
            case "presented": break
            case "waiting":
                return ToolReply(content: [.text("Waiting for the person to click Open.")],
                                 structuredContent: .object(["shown": .bool(false), "waiting": .bool(true)]))
            default: throw ToolError.message("Context could not confirm the note was opened.")
            }
            return ToolReply(content: [.text("Note opened in Context.")], structuredContent: .object(["shown": .bool(true)]))
        }
        guard let link = NotePath.showURL(canonical, openedBy: context.displayName) else {
            throw ToolError.message(NoteNotFound.message(path: path))
        }
        do {
            try await context.openLink(link)
        } catch AutomationError.openTookTooLong {
            // It may still appear, so don't say that it failed.
            throw ToolError.message(
                "Context has not answered yet. The note may still open. Check before trying show_note again.")
        } catch {
            throw ToolError.message(
                "The note could not be opened in Context. Open Context and try show_note again.")
        }
        return ToolReply(
            content: [.text("Note opened in Context.")],
            structuredContent: .object(["shown": .bool(true)]))
    }
}
