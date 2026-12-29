import ContextDomain
import ContextIndex
import ContextVault
import Observation
import SwiftUI

/// Settings, where knowledge lives: links Anytype spaces and Obsidian folders
/// as sources, says how each of them stands, and tries a question on them.
/// Context never writes its own files into them.
@MainActor
@Observable
final class LinkedVaultsModel {
    enum Step: Equatable {
        case idle
        case needsCode(challengeID: String)
        case pickSpace([AnytypeSpace])
    }

    /// Whether a vault answers, and what is in it.
    enum Health: Equatable {
        case checking
        /// Still checking, for longer than a search would wait.
        case slow
        /// `unread`: folders in it that couldn't be looked into.
        case ready(count: Int, newest: Date?, at: Date, unread: Int)
        case failed(String)
    }

    /// What came of the question in "Try it".
    struct Tried: Equatable, Identifiable {
        enum Outcome: Equatable {
            case waiting
            case found(count: Int, isMore: Bool, first: String?, unread: Int, took: Duration)
            case failed(String)
            case late
        }

        let card: SourceCard
        var outcome = Outcome.waiting
        var id: String { card.id }
    }

    /// The Context vault itself: how it stands, and how it is asked.
    struct Context {
        var standing: () -> AppIndex.Standing = { .reading }
        var source: (any KnowledgeSource)?
    }

    private(set) var vaults: [LinkedVault] = []
    private(set) var health: [String: Health] = [:]
    /// As ⌘K sees them, in the same order.
    var cards: [SourceCard] { sources.cards }
    /// Why the list can't be shown.
    private(set) var listTrouble: String?
    private(set) var standing = AppIndex.Standing.reading
    var step: Step = .idle
    var code = ""
    var pastedKey = ""
    var message: String?
    var busy = false
    var question = "" {
        didSet { if question != oldValue { stopTrying() } }
    }
    private(set) var tried: [Tried] = []

    private let registry: LinkedVaultRegistry?
    private let secrets: SecretStore
    private let context: Context
    private let sources: LinkedSources
    private let patience: @Sendable () async throws -> Void
    @ObservationIgnored private weak var undo: UndoManager?
    /// An answer to an earlier check, or an earlier question, is dropped.
    @ObservationIgnored private var checks: [String: Int] = [:]
    @ObservationIgnored private var lastCheck = 0
    @ObservationIgnored private var trying: Task<Void, Never>?

    /// Tests hand over a temp registry, a memory store and vaults of their
    /// own. The app uses `live`.
    init(
        registry: LinkedVaultRegistry?, secrets: SecretStore, context: Context = Context(), undo: UndoManager? = nil,
        sources: LinkedSources? = nil, connect: LinkedSources.Connect? = nil, base: @escaping () -> BaseVault,
        patience: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: SourceAsker.standardLimit) }
    ) {
        (self.registry, self.secrets, self.context, self.undo, self.patience) = (registry, secrets, context, undo, patience)
        self.sources = sources ?? LinkedSources(registry: { registry }, base: base, connect: connect ?? { Connectors.make($0, secrets: secrets) })
    }

    static func live(undo: UndoManager, base: @escaping () -> BaseVault) -> LinkedVaultsModel {
        let secrets = KeychainSecretStore(), controller = WritingHooks.controller
        return LinkedVaultsModel(
            registry: .standard, secrets: secrets,
            context: Context(
                standing: { WritingHooks.controller?.index?.standing ?? .reading },
                source: ContextVaultSource {
                    guard let index = WritingHooks.controller?.index else { throw IndexError.notBuilt }
                    return try await index.find($0, inProject: nil).answer
                }),
            // The same as ⌘K's, so notes that were read once are not read twice.
            undo: undo, sources: controller?.linkedSources, base: base)
    }

    // MARK: - How they stand

    func opened() {
        sources.opened()
        reload()
    }

    func closed() {
        stopTrying()
        sources.closed()
    }

    func reload() {
        do { (vaults, listTrouble) = (try registry?.read() ?? [], nil) } catch {
            (vaults, listTrouble) = ([], "Context can’t read its list of linked vaults. It is left as it is, and nothing can be linked until it can be read again.")
        }
        health = health.filter { id, _ in vaults.contains { $0.id == id } }
        sources.look()
        for vault in vaults { check(vault) }
        standing = context.standing()
    }

    func card(_ id: String) -> SourceCard? { id == SourceCard.contextID ? .context : cards.first { $0.id == id } }

    func check(_ vault: LinkedVault) {
        lastCheck += 1
        let number = lastCheck
        checks[vault.id] = number
        if case .ready? = health[vault.id] {} else { health[vault.id] = .checking }
        let slow = Task {
            guard (try? await patience()) != nil, checks[vault.id] == number, health[vault.id] == .checking else { return }
            health[vault.id] = .slow
        }
        Task {
            let found: Health
            do {
                let now = try await sources.standing(vault)
                found = .ready(count: now.count, newest: now.newest, at: Date(), unread: now.unread)
            } catch {
                found = .failed(SourceTrouble.words(for: error))
            }
            slow.cancel()
            guard checks[vault.id] == number else { return }
            health[vault.id] = found
        }
    }

    /// The Context vault's, until it is ready.
    func followStanding() async {
        while true {
            let now = context.standing()
            if now != standing { standing = now }
            guard now != .ready, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
        }
    }

    // MARK: - When they are asked

    func setPaused(_ id: String, _ on: Bool) { change(id, on ? "Pause" : "Resume") { $0.isPaused = on ? true : nil } }

    func setOnlyForTags(_ id: String, _ on: Bool) {
        change(id, "Change When It Is Asked") { $0.onlyForTags = on && $0.tags?.isEmpty == false ? true : nil }
    }

    func addTag(_ raw: String, to id: String) -> Bool {
        guard let tag = SettingsPanelModel.plainTag(raw) else { return false }
        let old = vaults.first { $0.id == id }?.tags ?? []
        guard !old.contains(where: { SettingsPanelModel.plainTag($0) == tag }) else { return true }
        change(id, "Add Tag") { $0.tags = ($0.tags ?? []) + ["#" + tag] }
        return true
    }

    func removeTag(_ tag: String, from id: String) {
        change(id, "Remove Tag") {
            let left = ($0.tags ?? []).filter { $0 != tag }
            $0.tags = left.isEmpty ? nil : left
            // Without a tag it would never be asked again.
            if left.isEmpty { $0.onlyForTags = nil }
        }
    }

    /// Only these are changed and brought back. Its name and place are what the
    /// file says by then.
    private struct Rules: Equatable {
        var tags: [String]?, onlyForTags: Bool?, isPaused: Bool?
        init(_ vault: LinkedVault) { (tags, onlyForTags, isPaused) = (vault.tags, vault.onlyForTags, vault.isPaused) }
        func put(in vault: inout LinkedVault) { (vault.tags, vault.onlyForTags, vault.isPaused) = (tags, onlyForTags, isPaused) }
    }

    private func change(_ id: String, _ name: String, _ edit: (inout LinkedVault) -> Void) {
        save { registry in
            guard var vault = try registry.read().first(where: { $0.id == id }) else { return }
            let old = Rules(vault)
            edit(&vault)
            guard Rules(vault) != old else { return }
            try registry.put(vault, at: nil)
            undo?.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.change(id, name) { old.put(in: &$0) } } }
            undo?.setActionName(name)
        }
        if let vault = vaults.first(where: { $0.id == id }), health[id] == nil { check(vault) }
    }

    /// The list is read again from the file for every change, so nothing that
    /// was saved elsewhere is lost.
    private func save(_ work: (LinkedVaultRegistry) throws -> Void) {
        guard let registry else { return }
        do {
            try work(registry)
            message = nil
        } catch {
            message = (error as? VaultError)?.message ?? "This couldn’t be saved. Nothing was changed."
        }
        vaults = registry.load()
        stopTrying()
        sources.look()
    }

    func unlink(_ vault: LinkedVault) {
        save { registry in
            let all = try registry.read()
            guard let place = all.firstIndex(where: { $0.id == vault.id }) else { return }
            let old = all[place]
            try registry.remove(id: vault.id)
            undo?.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.linkAgain(old, at: place) } }
            undo?.setActionName("Disconnect \(old.name)")
        }
        health = health.filter { id, _ in vaults.contains { $0.id == id } }
    }

    private func linkAgain(_ vault: LinkedVault, at place: Int) {
        save { registry in
            var all = try registry.read()
            // The same folder or space was linked again since. This one takes its
            // place, because projects know their notes by it.
            if let now = all.firstIndex(where: { $0.id != vault.id && $0.isSamePlace(as: vault) }) {
                let other = all[now]
                all[now] = vault
                try registry.save(all)
                undo?.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.linkAgain(other, at: now) } }
                undo?.setActionName("Disconnect \(vault.name)")
                return
            }
            try registry.put(vault, at: place)
            undo?.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.unlink(vault) } }
            undo?.setActionName("Disconnect \(vault.name)")
        }
        health = health.filter { id, _ in vaults.contains { $0.id == id } }
        if let now = vaults.first(where: { $0.id == vault.id }) { check(now) }
    }

    // MARK: - Trying a question

    /// Where a search stops: for words, and for a filter alone.
    private static let mostHits: Set = [50, 200]

    /// The Context vault is always asked; the others by their own rules.
    var wouldAsk: [SourceCard] { [.context] + cards.filter { $0.skip(question) == nil } }
    var wouldSkip: [SourceCard] { cards.filter { $0.skip(question) != nil } }

    func tryIt() {
        stopTrying()
        let text = question
        guard !text.allSatisfy(\.isWhitespace) else { return }
        tried = wouldAsk.map { Tried(card: $0) }
        trying = Task {
            let (asked, events) = await sources.ask(text, with: [context.source].compactMap { $0 })
            guard !Task.isCancelled else { return }
            tried = asked.map { Tried(card: $0) }
            for await event in events {
                guard !Task.isCancelled else { return }
                guard let row = tried.firstIndex(where: { $0.id == event.source }) else { continue }
                // Not asked after all: it stands with those that are skipped.
                if case .answered(_, let answer, _) = event, answer.isInContext { tried.remove(at: row); continue }
                tried[row].outcome = switch event {
                case .answered(_, let answer, let took):
                    .found(count: answer.hits.count, isMore: Self.mostHits.contains(answer.hits.count), first: answer.hits.first?.title, unread: answer.unread, took: took)
                case .failed(_, let why): .failed(why)
                case .late: .late
                }
            }
        }
    }

    private func stopTrying() {
        trying?.cancel()
        (trying, tried) = (nil, [])
    }

    // MARK: - Linking

    /// Starts Anytype linking. Reuses a saved key when it still works.
    func linkAnytype() {
        message = nil
        run {
            if let key = self.secrets.secret(for: Connectors.anytypeKeyAccount),
               let spaces = try? await AnytypeClient(apiKey: key).spaces()
            {
                self.step = .pickSpace(spaces)
                return
            }
            let challenge = try await AnytypeClient(apiKey: nil).startChallenge(appName: "Context")
            self.code = ""
            self.step = .needsCode(challengeID: challenge)
        }
    }

    func submitCode() {
        guard case .needsCode(let challenge) = step else { return }
        let code = code.trimmingCharacters(in: .whitespaces)
        run {
            let key = try await AnytypeClient(apiKey: nil).exchange(challengeID: challenge, code: code)
            try await self.useKey(key)
        }
    }

    func submitPastedKey() {
        let key = pastedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        run { try await self.useKey(key) }
    }

    private func useKey(_ key: String) async throws {
        let spaces = try await AnytypeClient(apiKey: key).spaces()
        try secrets.setSecret(key, for: Connectors.anytypeKeyAccount)
        pastedKey = ""
        step = .pickSpace(spaces)
    }

    func linkObsidian() {
        message = nil
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Choose your Obsidian vault folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try registry?.linkObsidian(folder: url)
        } catch {
            message = (error as? VaultError)?.message ?? "Couldn’t save the linked vault."
        }
        reload()
    }

    func link(space: AnytypeSpace) {
        let vault = LinkedVault(kind: .anytype, name: space.name, spaceID: space.id)
        save { try $0.add(vault) }
        step = .idle
        reload()
    }

    func cancel() {
        step = .idle
        message = nil
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await work()
            } catch let error as VaultError {
                message = error.message
            } catch {
                message = "Something went wrong talking to Anytype."
            }
        }
    }
}

/// The steps of linking an Anytype space, and the line saying what went
/// wrong. Shown in the Knowledge page's right column while a link is being
/// made. The key goes to the Keychain through `LinkedVaultsModel`.
struct LinkedVaultsFlow: View {
    @Bindable var model: LinkedVaultsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.step {
            case .idle:
                EmptyView()
            case .needsCode:
                Text("Enter the 4-digit code Anytype is showing.").ctxLine(15)
                HStack {
                    TextField("Code", text: $model.code)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .onSubmit { model.submitCode() }
                        .accessibilityIdentifier("settings.linked.anytype.code")
                        .accessibilityLabel("Anytype linking code")
                    Button("Link") { model.submitCode() }
                        .buttonStyle(.ctxPrimary)
                        .disabled(model.busy || model.code.count < 4)
                        .accessibilityLabel("Link with this code")
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(.ctxOutline)
                        .accessibilityLabel("Cancel linking")
                }
                HStack {
                    SecureField("Or paste an API key from Anytype → Settings → API Keys", text: $model.pastedKey)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.submitPastedKey() }
                        .accessibilityLabel("Anytype API key")
                    Button("Use Key") { model.submitPastedKey() }
                        .buttonStyle(.ctxOutline)
                        .disabled(model.pastedKey.isEmpty)
                        .accessibilityLabel("Use this Anytype API key")
                }
            case .pickSpace(let spaces):
                Text("Choose a space to link.").ctxLine(15)
                ForEach(spaces, id: \.id) { space in
                    Button(space.name) { model.link(space: space) }
                        .buttonStyle(.ctxOutline)
                        .disabled(model.vaults.contains { $0.spaceID == space.id })
                        .accessibilityLabel("Link \(space.name)")
                }
                Button("Cancel") { model.cancel() }
                    .buttonStyle(.ctxOutline)
                    .accessibilityLabel("Cancel linking")
            }
            if let message = model.message {
                Text(message).ctxLine(14, .warn).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
