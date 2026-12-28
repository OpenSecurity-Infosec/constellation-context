import ContextIndex
import ContextStore
import ContextVault
import Foundation

/// The vaults linked to the open one, as ⌘K asks them. The list and the keys
/// are read again for every search, away from the main thread, so a vault that
/// was linked, paused or taken out counts from the next one.
@MainActor
final class LinkedSources {
    typealias Connect = @Sendable (LinkedVault) -> (any VaultConnector)?

    private let registry: () -> LinkedVaultRegistry?
    private let base: () -> BaseVault
    private let connect: Connect
    private let asker: SourceAsker
    /// As they were when Context last looked.
    private(set) var cards: [SourceCard] = []
    private var known: [LinkedVault] = []
    private var sources: [String: Kept] = [:]
    private var looking: Task<Void, Never>?
    private var letGo: Task<Void, Never>?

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
        connect: @escaping Connect = { Connectors.make($0, secrets: KeychainSecretStore()) }
    ) {
        (self.registry, self.base, self.asker, self.connect) = (registry, base, asker, connect)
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
            let cards = await Task.detached(priority: .userInitiated) { vaults.map { SourceCard($0, base: base.root) } }.value
            take(vaults, cards, base)
        }
        looking = task
        return task
    }

    private func take(_ vaults: [LinkedVault], _ cards: [SourceCard], _ base: BaseVault) {
        (known, self.cards) = (vaults, cards)
        var next: [String: Kept] = [:]
        for (vault, card) in zip(vaults, cards) {
            if let old = sources[vault.id], old.vault == vault, old.base == base.root, old.source.card == card { next[vault.id] = old; continue }
            next[vault.id] = Kept(vault: vault, base: base.root, source: LinkedVaultSource(card, base: base) { [connect] in connect(vault) })
        }
        sources = next
    }

    /// Those it would ask, as far as it knows without looking.
    func asked(_ text: String) -> [SourceCard] { cards.filter { $0.skip(text) == nil } }

    /// - Parameter others: asked too, whatever is typed.
    func ask(_ text: String, with others: [any KnowledgeSource] = []) async -> (asked: [SourceCard], events: AsyncStream<SourceAsker.Event>) {
        await look().value
        let asked = asked(text)
        return (others.map(\.card) + asked, asker.ask(text, others + asked.compactMap { sources[$0.id]?.source }))
    }

    /// For reading one of its notes. The key to it may be in the Keychain.
    func vault(_ id: String) async -> (any VaultConnector)? {
        guard let vault = known.first(where: { $0.id == id }) else { return nil }
        return await Task.detached(priority: .userInitiated) { [connect] in connect(vault) }.value
    }

    func folder(_ id: String) -> URL? {
        known.first { $0.id == id }?.path.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: - While it is used

    var forFinder: FinderModel.Linked {
        .init(known: { [weak self] in self?.asked($0) ?? [] }, ask: { [weak self] in
            await self?.ask($0) ?? ([], AsyncStream { $0.finish() })
        })
    }

    func opened() {
        letGo?.cancel()
        look()
    }

    func closed() {
        letGo?.cancel()
        letGo = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.kept)) != nil else { return }
            for kept in self?.sources.values.map({ $0 }) ?? [] { await kept.source.forget() }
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
