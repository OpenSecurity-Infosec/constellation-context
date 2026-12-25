import ContextStore
import ContextVault
import Foundation

/// Opens a `context://show` link. The production opener runs
/// `/usr/bin/open` under a timeout; tests inject a recorder.
public typealias LinkOpener = @Sendable (URL) throws -> Void

/// True when note bytes must be treated as private (D27). Anything the
/// check cannot read counts as private. Callers check the very bytes
/// they read, once. Tests may inject a fake.
public typealias NotePrivacyChecker = @Sendable (Data) -> Bool

/// What a tool may reach: the shared workspace. Tools go through
/// `Workspace.apply` like every other mutation path.
public struct ToolContext: Sendable {
    public let workspace: Workspace
    public let openLink: LinkOpener
    public let isPrivate: NotePrivacyChecker
    public let now: @Sendable () -> Date

    public init(
        workspace: Workspace,
        openLink: LinkOpener? = nil,
        isPrivate: NotePrivacyChecker? = nil,
        now: (@Sendable () -> Date)? = nil
    ) {
        self.workspace = workspace
        self.openLink = openLink ?? Automation.openWithSystem
        self.isPrivate = isPrivate ?? NotePrivacy.isPrivate(data:)
        self.now = now ?? { Date() }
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
    /// Runs the tool. Throw `ToolError` for failures the model can fix.
    func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply
}

extension ContextTool {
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
                "destructiveHint": .bool(false),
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
    public static let standard = ToolRegistry([
        ListProjectsTool(),
        PrintContextTool(),
        AddDocumentTool(),
        CreateNoteTool(),
        ShowNoteTool(),
        ReadNoteTool(),
    ])

    /// A copy with one more tool (used by tests to register a test tool).
    public func adding(_ tool: any ContextTool) -> ToolRegistry {
        ToolRegistry(tools + [tool])
    }

    public var names: [String] { tools.map(\.name) }

    public func tool(named name: String) -> (any ContextTool)? {
        tools.first { $0.name == name }
    }

    /// Runs a named tool, throwing `ToolError.unknownTool` when absent.
    public func call(_ name: String, arguments: [String: JSONValue],
                     context: ToolContext) async throws -> ToolReply {
        guard let tool = tool(named: name) else {
            throw ToolError.unknownTool(name: name, available: names)
        }
        return try await tool.run(arguments: arguments, context: context)
    }
}
