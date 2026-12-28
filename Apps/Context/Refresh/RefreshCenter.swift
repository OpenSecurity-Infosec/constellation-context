import AppKit
import ContextAI
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import IOKit.ps

/// Wakes the refresh jobs while the app runs: at their times, when a file they
/// listen to changed, and after the Mac slept. It decides nothing itself; that
/// is `RefreshRunner`, which another scheduler could wake in its place.
@MainActor
final class RefreshCenter {
    /// The app's own. Nil in tests, which make theirs.
    private(set) static var current: RefreshCenter?

    /// Posted when a run began or ended, or when what comes next is another time.
    nonisolated static let changed = Notification.Name("ContextRefreshChanged")

    /// Never sleeps longer than this, for a clock that is set meanwhile.
    static let longestSleep: TimeInterval = 15 * 60

    /// The vault that is open, and what makes its runner.
    private let root: @MainActor () -> URL?
    private let make: @MainActor () -> RefreshRunner?
    private var runner: (root: URL, runner: RefreshRunner)?
    /// The whole vault has been looked through since it was opened.
    private(set) var hasIndex = false
    private var isStarted = false
    private var isRunning = false
    private var again = false
    private var sleep: Task<Void, Never>?
    private var watchers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(root: @escaping @MainActor () -> URL?, make: @escaping @MainActor () -> RefreshRunner?) { (self.root, self.make) = (root, make) }

    // MARK: - Waking

    /// Call it once the window is there.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        func watch(_ center: NotificationCenter, _ name: Notification.Name) {
            watchers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wake() }
            }))
        }
        watch(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        watch(.default, .NSSystemClockDidChange)
        watch(.default, .NSSystemTimeZoneDidChange)
        wake()
    }

    func stop() {
        isStarted = false
        sleep?.cancel()
        watchers.forEach { $0.center.removeObserver($0.token) }
        watchers = []
    }

    /// Runs what is due and sleeps until the next. Cheap when nothing is.
    func wake() {
        guard isStarted else { return }
        guard !isRunning else { return again = true }
        isRunning = true
        sleep?.cancel()
        Task {
            var next: Date?
            repeat {
                again = false
                next = await opened()?.runDue()
                post()
            } while again
            isRunning = false
            guard isStarted else { return }
            let seconds = min(max(1, next?.timeIntervalSinceNow ?? Self.longestSleep), Self.longestSleep)
            sleep = Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                self?.wake()
            }
        }
    }

    /// Files of the open vault changed; none at all stands for any of them,
    /// which is also what the index says once it has seen them all.
    func heard(_ paths: [String]) {
        let runner = opened()
        if paths.isEmpty { hasIndex = true }
        Task {
            if await runner?.heard(paths) == true { wake() }
        }
    }

    /// Another base vault has a runner of its own, and its index is not there yet.
    private func opened() -> RefreshRunner? {
        guard let root = root() else { return nil }
        if runner?.root != root {
            hasIndex = false
            runner = make().map { (root, $0) }
        }
        return runner?.runner
    }

    // MARK: - For Settings

    func states() async -> [RefreshJobState] { await opened()?.states() ?? [] }

    func runNow(_ id: String) async {
        let runner = opened()
        // Before it is done, so that the row says it runs.
        async let run = runner?.run(id)
        await Task.yield()
        post()
        _ = await run
        post()
        wake()
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }

    // MARK: - In the app

    /// The app's jobs on the vault that is open in the window. Everything that
    /// is the person's own (the key, the ledger's file) is reached here.
    static func start(for controller: ContextWindowController) {
        let center = RefreshCenter(root: { [weak controller] in controller?.workspace.vault.root }) { [weak controller] in
            guard let controller else { return nil }
            let vault = controller.workspace.vault, file = RefreshLedger.url(besideIndex: IndexStore.defaultDatabaseURL())
            // Without its file it still works, and forgets when the app ends.
            guard let ledger = (try? RefreshLedger(path: file.path, vaultRoot: vault.root)) ?? (try? RefreshLedger(path: nil, vaultRoot: vault.root)) else { return nil }
            return RefreshRunner(
                jobs: jobs(controller, shelf: { SkillShelves.shelf(for: vault.root) }, hasIndex: { RefreshCenter.current?.hasIndex == true }, client: { AIConfig.client(for: .style) }),
                ledger: ledger, rules: { await MainActor.run { ContextSettings.shared.refresh } }, isOnPower: { Power.isPluggedIn })
        }
        current = center
        center.start()
    }

    static func jobs(
        _ controller: ContextWindowController, shelf: @escaping @MainActor @Sendable () -> SkillShelf?, hasIndex: @escaping @MainActor @Sendable () -> Bool,
        client: @escaping @MainActor @Sendable () -> ModelClient, ledger: WriterLedger = .shared
    ) -> [any RefreshJob] {
        let workspace = controller.workspace
        return [
            VoiceJob(desk: .init(
                places: { [weak controller] in (workspace.vault, hasIndex() ? controller?.index?.reader : nil) },
                writing: { ContextSettings.shared.writing }, client: client, ledger: ledger,
                save: { [weak controller] in controller?.openNotes.beforeChange() },
                hold: { [weak controller] request in
                    // The person went to another vault while it ran.
                    guard let controller, controller.workspace === workspace else { throw RefreshStop.failed(.failed) }
                    _ = try workspace.apply(.agent(.edit(request, saving: .hold)))
                    controller.openNotes.held.refresh()
                })),
            LinkedNotesJob(
                projects: { workspace.projects.map(workspace.project) },
                connectors: { [weak controller] in
                    // The keys are in the Keychain, which may take its time.
                    let registry = controller?.projects.registry()
                    return await Task.detached(priority: .utility) { ProjectContextService.connectors(registry) }.value
                },
                write: { [weak controller] project, connectors in
                    guard let controller else { return false }
                    return try await controller.projects.refreshNow(project, workspace: workspace, connectors: connectors)
                }),
            SkillCopyJob(shelf: shelf),
        ]
    }
}

/// Whether the Mac runs on its battery.
enum Power {
    private static var sources: [[String: Any]] {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        return list.compactMap { IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
    }

    static var isPluggedIn: Bool {
        !sources.contains { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType && $0[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue }
    }

    /// Without one there is nothing to choose about it.
    static var hasBattery: Bool { sources.contains { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType } }
}
