import Foundation
import ContextStore
import ContextVault
import ContextHarness

/// Shared operations for the command line and local stdio MCP transport.
/// Every tool runs through the registry in `Tools/`; this type only holds
/// the workspace and the registry.
public struct Automation: Sendable {
    public let workspace: Workspace
    public let registry: ToolRegistry
    let linkOpener: LinkOpener?
    let privacyChecker: NotePrivacyChecker?
    let clock: (@Sendable () -> Date)?

    public init(
        vault: BaseVault,
        openLink: LinkOpener? = nil,
        isPrivate: NotePrivacyChecker? = nil,
        now: (@Sendable () -> Date)? = nil
    ) {
        workspace = Workspace(vault: vault)
        registry = .standard
        linkOpener = openLink
        privacyChecker = isPrivate
        clock = now
    }

    /// With an explicit registry (tests register a test-only tool here).
    public init(
        vault: BaseVault,
        tools: ToolRegistry,
        openLink: LinkOpener? = nil,
        isPrivate: NotePrivacyChecker? = nil,
        now: (@Sendable () -> Date)? = nil
    ) {
        workspace = Workspace(vault: vault)
        registry = tools
        linkOpener = openLink
        privacyChecker = isPrivate
        clock = now
    }

    public init(
        workspace: Workspace,
        tools: ToolRegistry = .standard,
        openLink: LinkOpener? = nil,
        isPrivate: NotePrivacyChecker? = nil,
        now: (@Sendable () -> Date)? = nil
    ) {
        self.workspace = workspace
        self.registry = tools
        linkOpener = openLink
        privacyChecker = isPrivate
        clock = now
    }

    public var toolContext: ToolContext {
        ToolContext(workspace: workspace, openLink: linkOpener, isPrivate: privacyChecker, now: clock)
    }

    /// Opens a link with `/usr/bin/open`, giving up after the timeout so a
    /// hung `open` can never hang the server.
    public static let openWithSystem: LinkOpener = { url in
        try runWithTimeout(executable: "/usr/bin/open", arguments: [url.absoluteString], timeout: 10)
    }

    static func runWithTimeout(executable: String, arguments: [String], timeout: TimeInterval) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AutomationError.couldNotOpen
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            process.waitUntilExit()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw AutomationError.couldNotOpen
        }
        guard process.terminationStatus == 0 else { throw AutomationError.couldNotOpen }
    }

    /// Runs a tool with typed arguments and returns its full reply.
    public func call(_ name: String, arguments: [String: JSONValue]) async throws -> ToolReply {
        try await registry.call(name, arguments: arguments, context: toolContext)
    }

    /// Plain-string form used by `contextctl`: the reply's text, or a
    /// thrown `ToolError` when the tool fails or the name is unknown.
    public func execute(_ name: String, arguments: [String: String]) async throws -> String {
        let typed = arguments.mapValues(JSONValue.string)
        let reply = try await call(name, arguments: typed)
        guard !reply.isError else { throw ToolError.message(reply.plainText) }
        return reply.plainText
    }
}

public enum AutomationError: Error { case invalidFile, unknownOperation, incompleteContext, couldNotOpen }

/// The exact project name, or a `ToolError` suggesting the closest names.
/// A name with a slash or a leading dot can never be a project, so it gets
/// the same suggestion message instead of a path-shaped answer.
public func existingProjectName(_ name: String, workspace: Workspace) throws -> String {
    let projects = workspace.projects
    guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), projects.contains(name) else {
        throw ToolError.unknownProject(name: name, available: projects)
    }
    return name
}
