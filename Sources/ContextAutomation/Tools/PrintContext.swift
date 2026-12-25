import ContextHarness
import Foundation

/// `print_context`: a project's full assembled context.
public struct PrintContextTool: ContextTool {
    public init() {}

    public let name = "print_context"
    public let title = "Print project context"
    public let description = """
        Return the full assembled context of one project: its context note and \
        documents, ready to read. Pass the exact project name, as returned by \
        list_projects. If any linked reference cannot be read, this fails \
        instead of returning a partial context. Changes nothing.
        """
    public let readOnlyHint = true

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "project": .object([
                    "type": .string("string"),
                    "description": .string("Exact project name, as returned by list_projects."),
                ])
            ]),
            "required": .array([.string("project")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        let project = try arguments.requiredString("project")
        let name = try existingProjectName(project, workspace: context.workspace)
        let assembled = await ContextAssembler().assemble(context.workspace.project(name))
        // Never silently return an incomplete context pack.
        guard assembled.warnings.isEmpty else {
            throw ToolError.message(
                "Context for project \(truncatedForMessage(name)) could not be completed "
                + "because some linked references are unavailable. Nothing was returned; "
                + "check the project's links and try again.")
        }
        return .text(assembled.text)
    }
}
