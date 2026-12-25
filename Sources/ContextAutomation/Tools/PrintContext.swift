import ContextHarness
import ContextStore
import ContextVault
import Foundation

/// `print_context`: a project's full assembled context.
///
/// Private sources are left out (D27): the assembler includes the
/// project `context.md` and each document body verbatim, so a private
/// one would otherwise be handed over whole. Sections are removed by
/// reconstructing the assembler's exact block for each private file;
/// references never reach here (no connectors are passed, so any
/// reference makes assembly warn and the call fail with nothing).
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
        try arguments.rejectedUnknownArguments(["project"])
        let project = try arguments.requiredString("project")
        let name = try existingProjectName(project, workspace: context.workspace)
        let files = context.workspace.project(name)
        let assembled = await ContextAssembler().assemble(files)
        // Never silently return an incomplete context pack.
        guard assembled.warnings.isEmpty else {
            throw ToolError.message(
                "Context for project \(truncatedForMessage(name)) could not be completed "
                + "because some linked references are unavailable. Nothing was returned; "
                + "check the project's links and try again.")
        }
        return .text(Self.withoutPrivateSections(assembled.text, project: files, isPrivate: context.isPrivate))
    }

    /// The assembled text with every private source's section removed:
    /// the live context first (it sits between the `# name` heading and
    /// the first section), then each private document's block, built the
    /// same way the assembler builds it.
    static func withoutPrivateSections(
        _ text: String, project: ProjectFiles, isPrivate: (URL) -> Bool
    ) -> String {
        var result = text
        if isPrivate(project.contextFile),
           let raw = try? String(contentsOf: project.contextFile, encoding: .utf8) {
            let live = MarkdownDocument(parsing: raw).body
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !live.isEmpty {
                let headed = "# \(project.name)\n\n\(live)\n"
                if result.hasPrefix(headed) {
                    result = "# \(project.name)\n\n" + result.dropFirst(headed.count)
                } else if let range = result.range(of: live) {
                    result.removeSubrange(range)
                }
            }
        }
        for url in project.documents() where isPrivate(url) {
            let title = url.deletingPathExtension().lastPathComponent
            let body: String
            // Mirrors the assembler's text extensions.
            if ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()),
               let raw = try? String(contentsOf: url, encoding: .utf8) {
                body = MarkdownDocument(parsing: raw).body
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                body = "_Attached file: \(url.lastPathComponent) (not text, not included)._"
            }
            let block = "\n---\n\n## \(title)\n\n\(body)\n"
            if let range = result.range(of: block) {
                result.removeSubrange(range)
            }
        }
        return result
    }
}
