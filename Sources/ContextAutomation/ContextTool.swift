import ContextDocuments
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation

/// Opens a `context://show` link. The production opener runs
/// `/usr/bin/open` under a timeout; tests inject a recorder.
public typealias LinkOpener = @Sendable (URL) async throws -> Void

/// What a tool may reach: the shared workspace. Tools go through
/// `Workspace.apply` like every other mutation path. What no AI may see is
/// `BaseVault.hiddenFromAIs()`, asked again for every file.
public struct ToolContext: Sendable {
    public let workspace: Workspace
    public let openLink: LinkOpener
    public let now: @Sendable () -> Date
    /// The app on the other end, which decides whether it gets pictures.
    public let app: ClientApp
    /// The search index to read (never write). Injected so tests use a
    /// temporary index; production uses the app's own folder.
    public let indexURL: URL
    /// The document readers search reads files with.
    public let registry: DocumentRegistry
    /// What the AI calls itself, cleaned. Nil when it gave no name.
    public let agent: String?
    public let levels: AILevels
    /// Where lookups are logged for the map. Nil: nothing is logged.
    public let lookups: ToolObserver?

    public init(
        workspace: Workspace,
        openLink: LinkOpener? = nil,
        now: (@Sendable () -> Date)? = nil,
        app: ClientApp = .unknown,
        indexURL: URL = IndexStore.defaultDatabaseURL(),
        registry: DocumentRegistry = .context,
        agent: String? = nil,
        levels: AILevels = .readsOnly,
        lookups: ToolObserver? = nil
    ) {
        self.lookups = lookups
        self.agent = agent
        self.levels = levels
        self.app = app
        self.workspace = workspace
        self.openLink = openLink ?? Automation.openWithSystem
        self.now = now ?? { Date() }
        self.indexURL = indexURL
        self.registry = registry
    }
}

extension ToolContext {
    /// Attribution follows the first initialize, just like the permission level.
    var displayName: String? {
        guard let agent, !agent.isEmpty, !BlackOut.holdsMark(agent),
              BlackOut.cover(agent).text == agent else { return nil }
        return ClientApp.named(agent).titleForDisplay ?? agent
    }

    /// Which notes beside `file` could be companions, from the index as far as
    /// it knows. For one answer.
    func companionNames(beside file: URL) async -> @Sendable (URL) -> [String]? {
        let names = await CompanionNames.indexed(
            folder: file.deletingLastPathComponent(), vaultRoot: workspace.vault.root, databaseURL: indexURL, registry: registry)
        return { names.names(in: $0) }
    }
}

/// One MCP tool. Adding a tool means adding one file under
/// `Sources/ContextAutomation/Tools/` implementing this protocol and one
/// line in `ToolRegistry.standard`.
public protocol ContextTool: Sendable {
    /// Wire name, e.g. `list_projects`.
    var name: String { get }
    /// Human-readable display name.
    var title: String { get }
    /// What the tool does and when to use it, written for a model.
    var description: String { get }
    /// JSON Schema object for the arguments.
    var inputSchema: JSONValue { get }
    /// True when the tool changes nothing. Sent as `readOnlyHint`.
    var readOnlyHint: Bool { get }
    /// True when the tool changes or removes what was there, and doesn't only
    /// add. Sent as `destructiveHint`.
    var destructiveHint: Bool { get }
    /// Runs the tool. Throw `ToolError` for failures the model can fix.
    /// Never call this directly: `ToolRegistry.call` checks the answer.
    func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply
}

extension ContextTool {
    public var destructiveHint: Bool { false }

    /// The opposite of `readOnlyHint`, spelled the way the card asks.
    public var mutates: Bool { !readOnlyHint }

    /// The `tools/list` entry for this tool.
    public var listEntry: JSONValue {
        .object([
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .object([
                "readOnlyHint": .bool(readOnlyHint),
                "destructiveHint": .bool(destructiveHint),
                "openWorldHint": .bool(false),
            ]),
        ])
    }
}

/// The tools this server offers, in `tools/list` order.
public struct ToolRegistry: Sendable {
    public let tools: [any ContextTool]

    public init(_ tools: [any ContextTool]) {
        self.tools = tools
    }

    /// The production tools. One line per tool.
    public static let standard = ToolRegistry(
        coreTools + PackTools.all + SkillTools.all + ScreenTools.all)

    /// The tools that need no other card.
    static let coreTools: [any ContextTool] = [
        ListProjectsTool(),
        PrintContextTool(),
        AddDocumentTool(),
        CreateNoteTool(),
        ShowNoteTool(),
        ReadNoteTool(),
        ReadFileTool(),
        SearchContextTool(),
        EditTool(),
        UndoTool(),
    ]

    /// A copy with one more tool (used by tests to register a test tool).
    public func adding(_ tool: any ContextTool) -> ToolRegistry {
        ToolRegistry(tools + [tool])
    }

    public var names: [String] { tools.map(\.name) }

    public func tool(named name: String) -> (any ContextTool)? {
        tools.first { $0.name == name }
    }

    /// Runs a named tool, throwing `ToolError.unknownTool` when absent. The
    /// only place a tool is run, so that every answer is checked. A tool's own
    /// failure is a reply with `isError`.
    public func call(_ name: String, arguments: [String: JSONValue],
                     context: ToolContext) async throws -> CheckedReply {
        guard let tool = tool(named: name) else {
            throw ToolError.unknownTool(name: name, available: names)
        }
        let checked = await CheckedReply.make(failure: "Tool \(truncatedForMessage(name)) could not complete. Check the arguments and try again.") {
            // While nobody knows what the person hid, nothing is given out.
            func check() throws {
                do { _ = try context.workspace.vault.hiddenFromAIs() } catch { throw ToolError.message(HiddenListError.message) }
            }
            try check()
            let reply: ToolReply
            do { reply = try await tool.run(arguments: arguments, context: context) } catch {
                // If that changed since, a tool answers as if all were gone.
                try check()
                throw error
            }
            // What was changed stays changed, so that is still said.
            if tool.readOnlyHint { try check() }
            return reply
        }
        if !checked.isError, tool.readOnlyHint, let lookups = context.lookups {
            await lookups.observe(tool: name, arguments: arguments, structured: checked.structuredContent, context: context)
        }
        return checked
    }
}
