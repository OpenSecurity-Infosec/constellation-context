import AppKit
import ContextDomain
import ContextHarness
import ContextStore
import ContextVault

/// What the overlay shows about the current project.
struct ProjectInfo: Equatable {
    var name: String
    var documents: [String]
    var references: [ProjectReference]
    var harnesses: [HarnessKind]
    var routerSync: Bool
    var outputPath: String
}

/// Runs tasks on a thread of their own, one after another.
private final class ProjectQueue: TaskExecutor {
    private let queue = DispatchQueue(label: "context.projects", qos: .utility)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

/// Assembles project context and keeps each project's context file
/// current. Connectors come from the linked-vault registry.
@MainActor
final class ProjectContextService {
    /// The linked vaults. The app's own list; tests have theirs.
    var registry: () -> LinkedVaultRegistry? = { nil }
    /// Context files whose notes changed since they were last read.
    private var stale: Set<URL> = []
    private var refreshing: Set<URL> = []
    /// Reads and writes for the context files, one after another, away from
    /// the main thread and from the threads Swift shares.
    private let queue = ProjectQueue()

    func delivery(for workspace: Workspace) -> ContextDelivery {
        ContextDelivery(log: DeliveryLog(fileURL: workspace.vault.state.appendingPathComponent("deliveries.jsonl")))
    }

    nonisolated static func connectors(_ registry: LinkedVaultRegistry?) -> [String: any VaultConnector] {
        let secrets = KeychainSecretStore()
        var out: [String: any VaultConnector] = [:]
        for vault in registry?.load() ?? [] {
            if let c = Connectors.make(vault, secrets: secrets) { out[vault.id] = c }
        }
        return out
    }

    func assemble(_ project: ProjectFiles) async -> AssembledContext {
        await ContextAssembler().assemble(project, connectors: Self.connectors(registry()))
    }

    /// Rewrites the context file in a moment. What changes while it is being
    /// made is in the next one, so the last file never holds older notes.
    func refreshSoon(_ project: ProjectFiles, workspace: Workspace) {
        let file = project.output
        stale.insert(file)
        guard refreshing.insert(file).inserted else { return }
        let delivery = delivery(for: workspace)
        Task {
            while stale.contains(file) {
                try? await Task.sleep(for: .milliseconds(400))
                stale.remove(file)
                let registry = registry()
                await Task(executorPreference: queue, priority: .utility) {
                    // A project that is gone gets no file again.
                    guard FileManager.default.fileExists(atPath: project.folder.path) else { return }
                    let context = await ContextAssembler().assemble(project, connectors: Self.connectors(registry))
                    _ = try? delivery.writeFile(context, for: project)
                }.value
            }
            refreshing.remove(file)
        }
    }

    /// The same at once, for a caller that waits for it. True when the file is
    /// another one now, and throws when it could not be written. `connectors` were
    /// asked for these notes already.
    func refreshNow(_ project: ProjectFiles, workspace: Workspace, connectors: [String: any VaultConnector]) async throws -> Bool {
        let file = project.output
        while refreshing.contains(file) { try? await Task.sleep(for: .milliseconds(100)) }
        refreshing.insert(file)
        let delivery = delivery(for: workspace)
        let isNew = await Task(executorPreference: queue, priority: .utility) { () throws -> Bool in
            guard FileManager.default.fileExists(atPath: project.folder.path) else { return false }
            let context = await ContextAssembler().assemble(project, connectors: connectors)
            return try delivery.writeFile(context, for: project)
        }.result
        refreshing.remove(file)
        // A note changed meanwhile.
        if stale.contains(file) { refreshSoon(project, workspace: workspace) }
        return try isNew.get()
    }
}

extension ContextWindowController {
    var projectName: String? {
        if case .project(let name) = pad { return name }
        return nil
    }

    var cachedProjectInfo: ProjectInfo? {
        if let cache = projectInfoCache, cache.pad == pad { return cache.info }
        let info = projectInfo
        projectInfoCache = (pad, info)
        return info
    }

    /// Re-reads project info and redraws after a project changes.
    func projectChanged() {
        projectInfoCache = nil
        refreshProjectFile()
        render(preservingFocus: true)
    }

    var projectInfo: ProjectInfo? {
        guard let name = projectName else { return nil }
        let p = workspace.project(name)
        let m = p.manifest()
        return ProjectInfo(
            name: name,
            documents: p.documents().map(\.lastPathComponent),
            references: m.references,
            harnesses: m.harnesses,
            routerSync: m.routerSync,
            outputPath: p.output.path
        )
    }

    func refreshProjectFile() {
        guard let name = projectName else { return }
        projects.refreshSoon(workspace.project(name), workspace: workspace)
    }

    func copyProjectContext() {
        guard let name = projectName else { return }
        flushNow()
        let project = workspace.project(name)
        Task { @MainActor in
            let context = await projects.assemble(project)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(context.text, forType: .string)
            projects.delivery(for: workspace).recordClipboard(context)
            if !context.warnings.isEmpty {
                alert("Copied, with notes:\n\n" + context.warnings.joined(separator: "\n"))
            }
        }
    }

    /// `@path` line for a CLAUDE.md or AGENTS.md that imports the file.
    func copyImportLine() {
        guard let name = projectName else { return }
        flushNow()
        let project = workspace.project(name)
        Task { @MainActor in
            let context = await projects.assemble(project)
            do {
                try projects.delivery(for: workspace).writeFile(context, for: project)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ContextDelivery.importLine(for: project), forType: .string)
            } catch { alert("Couldn't prepare the context file.") }
        }
    }

    func revealProjectFile() {
        guard let name = projectName else { return }
        let project = workspace.project(name)
        Task { @MainActor in
            let context = await projects.assemble(project)
            _ = try? projects.delivery(for: workspace).writeFile(context, for: project)
            NSWorkspace.shared.activateFileViewerSelecting([project.output])
        }
    }

    /// A file inside a linked Obsidian vault is attached by reference
    /// (read fresh each time); anything else is copied into `docs/`.
    func addProjectDocument() {
        guard let name = projectName else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Add documents to \(name)"
        guard panel.runModal() == .OK else { return }
        let linked = (LinkedVaultRegistry.standard?.load() ?? []).filter { $0.kind == .obsidian }
        for url in panel.urls {
            if let vault = linked.first(where: { v in v.path.map { url.standardizedFileURL.path.hasPrefix($0 + "/") } ?? false }),
               let root = vault.path, url.pathExtension.lowercased() == "md"
            {
                let rel = String(url.standardizedFileURL.path.dropFirst(root.count + 1))
                apply(.attachReference(project: name, ProjectReference(
                    ref: VaultNoteRef(vaultID: vault.id, noteID: rel),
                    title: url.deletingPathExtension().lastPathComponent
                )))
            } else {
                do { try workspace.apply(.addDocument(project: name, file: url)) } catch WorkspaceError.leftOutForAI {
                    alert("“\(url.lastPathComponent)” was not added. Parts of it, or all of it, are kept from AIs, and a copy would lose that.")
                } catch {}
                openNotes.followAll(asStep: false)
            }
        }
        projectChanged()
    }

    func removeProjectDocument(_ fileName: String) {
        guard let name = projectName else { return }
        apply(.removeDocument(project: name, fileName: fileName))
        projectChanged()
    }

    func detachProjectReference(_ ref: VaultNoteRef) {
        guard let name = projectName else { return }
        apply(.detachReference(project: name, ref))
        projectChanged()
    }

    func toggleHarness(_ kind: HarnessKind) {
        guard let info = projectInfo else { return }
        apply(.setHarness(project: info.name, kind, enabled: !info.harnesses.contains(kind)))
        projectChanged()
    }

    func toggleRouterSync() {
        guard let info = projectInfo else { return }
        apply(.setRouterSync(project: info.name, enabled: !info.routerSync))
        projectChanged()
    }

    /// Sends to every bound harness and the router, then says plainly
    /// what happened (MVP connectors are stubs and say so).
    func deliverNow() {
        guard let name = projectName else { return }
        flushNow()
        let project = workspace.project(name)
        Task { @MainActor in
            let context = await projects.assemble(project)
            let delivery = projects.delivery(for: workspace)
            _ = try? delivery.writeFile(context, for: project)
            let results = await delivery.deliverBound(context, manifest: project.manifest())
            var lines = ["Context file: up to date."]
            for (target, error) in results {
                lines.append("\(target.displayName): \(error?.message ?? "delivered.")")
            }
            if results.isEmpty { lines.append("No tools are bound. Turn one on under Deliver To.") }
            alert(lines.joined(separator: "\n"))
        }
    }

    /// Appends the current Scratch or Clipboard note to a project's
    /// live context.
    func sendToProject(_ name: String) {
        let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        flushNow()
        let from = (pad: pad, id: noteID), workspace = workspace
        Task { @MainActor in
            // The project's context goes to AIs, and there nothing would say
            // any more that these words are private.
            guard await !Self.isPrivateNow(from.pad, from.id, in: workspace) else {
                alert("This note, or a part of it, is kept from AIs. A project's context goes to AIs, so nothing was sent.")
                return
            }
            let store = workspace.store(for: .project(name))
            let contextID = store.liveNotes.first?.id ?? store.create().id
            if apply(.append(.project(name), id: contextID, text: "\n" + text)) == nil {
                apply(.setText(.project(name), id: contextID, text: text))
            }
            projects.refreshSoon(workspace.project(name), workspace: workspace)
        }
    }
}
