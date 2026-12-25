import Foundation

/// `list_projects`: the names of every project in the vault.
public struct ListProjectsTool: ContextTool {
    public init() {}

    public let name = "list_projects"
    public let title = "List projects"
    public let description = """
        List the names of all projects in the Context vault. Use this first to \
        find the exact project name to pass to print_context or add_document. \
        Takes no arguments and changes nothing.
        """
    public let readOnlyHint = true

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([:]),
            "required": .array([]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        try arguments.rejectedUnknownArguments([])
        // One name at a time: across names, a quote or comma could be lost.
        let projects = projectsForAI(context.workspace).map { blackedOut($0) }
        // Same plain text the CLI has always printed: a JSON array of names.
        let data = try JSONSerialization.data(withJSONObject: projects)
        return .text(String(decoding: data, as: UTF8.self))
    }
}
