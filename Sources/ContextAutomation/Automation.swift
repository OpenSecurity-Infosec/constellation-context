import ContextDocuments
import ContextDomain
import ContextIndex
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
    /// Who is asking. One `Automation` serves one connection.
    let session = ClientSession()
    let linkOpener: LinkOpener?
    let clock: (@Sendable () -> Date)?
    let indexURL: URL
    let docRegistry: DocumentRegistry
    let levels: AILevels
    /// One per connection: it numbers that reader's steps.
    let lookups = ToolObserver()

    public init(
        vault: BaseVault,
        openLink: LinkOpener? = nil,
        now: (@Sendable () -> Date)? = nil,
        indexURL: URL = IndexStore.defaultDatabaseURL(),
        registry: DocumentRegistry = .context,
        levels: AILevels = .readsOnly
    ) {
        workspace = Workspace(vault: Self.vault(vault, levels))
        self.registry = .standard
        linkOpener = openLink
        clock = now
        self.indexURL = indexURL
        docRegistry = registry
        self.levels = levels
    }

    /// With an explicit registry (tests register a test-only tool here).
    public init(
        vault: BaseVault,
        tools: ToolRegistry,
        openLink: LinkOpener? = nil,
        now: (@Sendable () -> Date)? = nil,
        indexURL: URL = IndexStore.defaultDatabaseURL(),
        registry: DocumentRegistry = .context,
        levels: AILevels = .readsOnly
    ) {
        workspace = Workspace(vault: Self.vault(vault, levels))
        self.registry = tools
        linkOpener = openLink
        clock = now
        self.indexURL = indexURL
        docRegistry = registry
        self.levels = levels
    }

    /// "No AI ever sees" is the one that the workspace's vault knows.
    public init(
        workspace: Workspace,
        tools: ToolRegistry = .standard,
        openLink: LinkOpener? = nil,
        now: (@Sendable () -> Date)? = nil,
        indexURL: URL = IndexStore.defaultDatabaseURL(),
        registry: DocumentRegistry = .context,
        levels: AILevels = .readsOnly
    ) {
        self.workspace = workspace
        self.registry = tools
        linkOpener = openLink
        clock = now
        self.indexURL = indexURL
        docRegistry = registry
        self.levels = levels
    }

    /// The settings that say what an AI may do also say what it may see.
    private static func vault(_ vault: BaseVault, _ levels: AILevels) -> BaseVault {
        levels.hiddenList.map { BaseVault(root: vault.root, hiddenList: $0) } ?? vault
    }

    public var toolContext: ToolContext {
        ToolContext(workspace: workspace, openLink: linkOpener, now: clock, app: session.app,
                    indexURL: indexURL, registry: docRegistry, agent: session.agent, levels: levels, lookups: lookups)
    }

    /// Opens a link with `/usr/bin/open`, giving up after the timeout so a
    /// hung `open` can never hang the server.
    public static let openWithSystem: LinkOpener = { url in
        // Context decides whether this delivery can safely take focus.
        try await runWithTimeout(executable: "/usr/bin/open", arguments: ["-g", url.absoluteString], timeout: 10)
    }

    static func runWithTimeout(executable: String, arguments: [String], timeout: TimeInterval) async throws {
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
        // Suspends instead of blocking one of Swift's shared threads, and
        // looks at the process before the clock: on a busy Mac this can wake
        // long after the program ended.
        let deadline = ContinuousClock.now + .seconds(timeout)
        while process.isRunning {
            guard ContinuousClock.now < deadline else {
                process.terminate()
                throw AutomationError.openTookTooLong
            }
            do { try await Task.sleep(for: .milliseconds(20)) } catch {
                process.terminate()
                throw error
            }
        }
        guard process.terminationStatus == 0 else { throw AutomationError.couldNotOpen }
    }

    /// Runs a tool with typed arguments and returns its full reply. Throws a
    /// `ToolError` when the tool fails.
    public func call(_ name: String, arguments: [String: JSONValue]) async throws -> CheckedReply {
        let reply = try await registry.call(name, arguments: arguments, context: toolContext)
        guard !reply.isError else { throw ToolError.message(reply.plainText) }
        return reply
    }

    /// Plain-string form used by `contextctl`: the reply's text, or a
    /// thrown `ToolError` when the tool fails or the name is unknown.
    public func execute(_ name: String, arguments: [String: String]) async throws -> String {
        let typed = arguments.mapValues(JSONValue.string)
        return try await call(name, arguments: typed).plainText
    }
}

public enum AutomationError: Error { case invalidFile, unknownOperation, incompleteContext, couldNotOpen, openTookTooLong }

/// The projects an AI may know of. One in a folder that is kept from AIs, or
/// whose own folder is, isn't there.
func projectsForAI(_ workspace: Workspace) -> [String] {
    guard let hidden = try? workspace.vault.hiddenFromAIs() else { return [] }
    return workspace.projects.filter { !hidden.hides(at: workspace.project($0).folder) }
}

/// The exact project name, or a `ToolError` suggesting the closest names.
/// A name with a slash or a leading dot can never be a project, so it gets
/// the same suggestion message instead of a path-shaped answer.
public func existingProjectName(_ name: String, workspace: Workspace) throws -> String {
    let projects = projectsForAI(workspace)
    guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), projects.contains(name) else {
        throw ToolError.unknownProject(name: name, available: projects)
    }
    return name
}
