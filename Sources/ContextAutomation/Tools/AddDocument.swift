import ContextStore
import Foundation

/// `add_document`: copies a local file into a project's documents.
public struct AddDocumentTool: ContextTool {
    public init() {}

    public let name = "add_document"
    public let title = "Add document"
    public let description = """
        Copy an existing local file into a project's documents. Pass the exact \
        project name, as returned by list_projects, and `file` as the absolute \
        path of an existing regular file on this Mac. This changes the project; \
        it only copies the file in.
        """
    public let readOnlyHint = false

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "project": .object([
                    "type": .string("string"),
                    "description": .string("Exact project name, as returned by list_projects."),
                ]),
                "file": .object([
                    "type": .string("string"),
                    "description": .string("Absolute path to a local regular file to copy into the project."),
                ]),
            ]),
            "required": .array([.string("project"), .string("file")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        try arguments.rejectedUnknownArguments(["project", "file"])
        let project = try arguments.requiredString("project")
        let name = try existingProjectName(project, workspace: context.workspace)
        let file = try arguments.requiredString("file")
        // The message names only the file's last component, never its path.
        let lastComponent = (file as NSString).lastPathComponent
        let fileName = lastComponent.isEmpty ? "the given value" : truncatedForMessage(lastComponent)
        guard file.hasPrefix("/") else {
            throw ToolError.message(
                "Argument `file` must be an absolute path to an existing regular file; "
                + "\(fileName) is not an absolute path.")
        }
        let url = URL(fileURLWithPath: file)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw ToolError.message(
                "Argument `file` must be an absolute path to an existing regular file; "
                + "no regular file named \(fileName) exists there.")
        }
        do {
            try context.workspace.apply(.addDocument(project: name, file: url))
        } catch WorkspaceError.leftOutForAI {
            // As if it weren't there.
            throw ToolError.message(
                "Argument `file` must be an absolute path to an existing regular file; "
                + "no regular file named \(fileName) exists there.")
        } catch WorkspaceError.noSuchProject {
            throw ToolError.unknownProject(name: name, available: context.workspace.projects)
        } catch {
            throw ToolError.message(
                "Document \(fileName) could not be added to project "
                + "\(truncatedForMessage(name)). Check the file is readable and try again.")
        }
        return .text("Document added.")
    }
}
