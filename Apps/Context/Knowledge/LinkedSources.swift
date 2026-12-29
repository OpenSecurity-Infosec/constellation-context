import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Observation

/// The vaults linked to the open one, as ⌘K asks them. The list and the keys
/// are read again for every search, away from the main thread, so a vault that
/// was linked, paused or taken out counts from the next one.
///
/// Nothing here waits for a linked vault itself, not even to learn where its
/// folder is: that is done behind the question, under the vault's own limit.
@MainActor
@Observable
final class LinkedSources {
    typealias Connect = @Sendable (LinkedVault) -> (any VaultConnector)?

    private let registry: () -> LinkedVaultRegistry?
    private let base: () -> BaseVault
    private let connect: Connect
    private let asker: SourceAsker
    private let resolve: (@Sendable (URL) -> String?)?
    /// As they were when Context last looked.
    private(set) var cards: [SourceCard] = []
    @ObservationIgnored private var known: [LinkedVault] = []
    @ObservationIgnored private var sources: [String: Kept] = [:]
    /// Those that are finding out whether they are in the Context vault.
    @ObservationIgnored private var findingOut: [String: LinkedVaultSource] = [:]
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var letGo: Task<Void, Never>?

    private struct Kept {
        let vault: LinkedVault
        let base: URL
        let source: LinkedVaultSource
    }

    /// How long the text of linked notes stays in memory after ⌘K closes. The
    /// next ⌘K is then quick, and most often it comes soon.
    private static let kept = Duration.seconds(300)

    init(
        registry: @escaping () -> LinkedVaultRegistry?, base: @escaping () -> BaseVault, asker: SourceAsker = SourceAsker(),
        resolve: (@Sendable (URL) -> String?)? = nil,
        connect: @escaping Connect = { Connectors.make($0, secrets: KeychainSecretStore()) }
    ) {
        (self.registry, self.base, self.asker, self.resolve, self.connect) = (registry, base, asker, resolve, connect)
    }

    /// Reads the list again.
    @discardableResult
    func look() -> Task<Void, Never> {
        let (registry, base) = (registry(), base())
        let before = looking
        let task = Task {
            // The last look wins, whichever is quicker.
            await before?.value
            let vaults = await Task.detached(priority: .userInitiated) { registry?.load() ?? [] }.value
            take(vaults, base)
        }
        looking = task
        return task
    }

    private func take(_ vaults: [LinkedVault], _ base: BaseVault) {
        var next: [String: Kept] = [:], cards: [SourceCard] = []
        for vault in vaults {
            let old = sources[vault.id].flatMap { $0.base == base.root ? $0 : nil }
            // What it was found to be last time, until that is known again.
            let last = old?.vault.path == vault.path ? self.cards.first { $0.id == vault.id }?.isInContext : nil
            let card = SourceCard(vault, isInContext: last ?? SourceCard.looksInside(vault, base.root))
            cards.append(card)
            next[vault.id] = old?.vault == vault ? old : Kept(
                vault: vault, base: base.root, source: LinkedVaultSource(card, base: base, resolve: resolve) { [connect] in connect(vault) })
        }
        (known, sources) = (vaults, next)
        if self.cards != cards { self.cards = cards }
        for (id, kept) in next where kept.vault.kind != .anytype { findOut(id, kept.source) }
    }

    /// One look at a time: a drive that is gone doesn't answer the next one
    /// either.
    private func findOut(_ id: String, _ source: LinkedVaultSource) {
        guard findingOut[id] !== source else { return }
        findingOut[id] = source
        Task {
            let isInContext = await source.isInContext()
            if findingOut[id] === source { findingOut[id] = nil }
            guard sources[id]?.source === source, let at = cards.firstIndex(where: { $0.id == id }), cards[at].isInContext != isInContext else { return }
            cards[at].isInContext = isInContext
        }
    }

    /// Those it would ask, as far as it knows without looking.
    func asked(_ text: String) -> [SourceCard] { cards.filter { $0.skip(text) == nil } }

    /// Those it leaves out because of what the person chose.
    func skipped(_ text: String) -> [SourceCard] { cards.filter { [.paused, .noTag].contains($0.skip(text)) } }

    /// Whether it answers, and what is in it.
    func standing(_ vault: LinkedVault) async throws -> SourceStanding {
        await looking?.value
        guard let source = sources[vault.id]?.source else { throw SourceTrouble("This vault isn’t linked anymore.") }
        return try await source.standing()
    }

    /// - Parameter others: asked too, whatever is typed.
    func ask(_ text: String, with others: [any KnowledgeSource] = []) async -> (asked: [SourceCard], events: AsyncStream<SourceAsker.Event>) {
        await look().value
        let asked = asked(text)
        return (others.map(\.card) + asked, asker.ask(text, others + asked.compactMap { sources[$0.id]?.source }))
    }

    /// For reading one of its notes, away from what everything else needs. The
    /// key to it may be in the Keychain. No vault: it isn't linked anymore.
    func read<Answer: Sendable>(_ id: String, _ work: @Sendable ((any VaultConnector)?) async -> Answer) async -> Answer {
        guard let source = sources[id]?.source else { return await work(nil) }
        return await source.read(work)
    }

    func folder(_ id: String) -> URL? {
        known.first { $0.id == id }?.path.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: - While it is used

    var forFinder: FinderModel.Linked {
        .init(known: { [weak self] in self?.asked($0) ?? [] }, ask: { [weak self] in
            await self?.ask($0) ?? ([], AsyncStream { $0.finish() })
        }, skipped: { [weak self] in self?.skipped($0) ?? [] })
    }

    func opened() {
        letGo?.cancel()
        look()
    }

    func closed() {
        letGo?.cancel()
        letGo = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.kept)) != nil else { return }
            // None waits for another here either.
            for kept in self?.sources.values.map({ $0 }) ?? [] { Task { await kept.source.forget() } }
        }
    }
}

extension ContextWindowController {
    private static let linkedSourcesID = "knowledge.linked"

    /// One for the window, whichever vault is open in it.
    var linkedSources: LinkedSources {
        if let made = features.store[Self.linkedSourcesID] as? LinkedSources { return made }
        let made = LinkedSources(registry: { [weak self] in self?.libraryRegistry }, base: { [weak self, workspace] in (self?.workspace ?? workspace).vault })
        features.store[Self.linkedSourcesID] = made
        return made
    }

    /// For tests: vaults with a memory for their keys.
    func use(_ sources: LinkedSources) { features.store[Self.linkedSourcesID] = sources }
}
