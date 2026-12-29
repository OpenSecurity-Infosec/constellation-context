import ContextVault
import Foundation

/// A linked vault as ⌘K asks it. A vault that is a folder is searched by the
/// rules of the Context vault, so the same words find the same things in both;
/// any other is asked through its own search. Nothing is written anywhere: the
/// text of a folder's notes is only in memory, until `forget()`.
///
/// Everything that asks the disk is done on threads of its own: one for where
/// the folder is, one for what is in it, one for its notes and one for showing
/// a note. A drive that is gone can hold a thread for minutes, and then it holds
/// one of these, however often the vault is asked.
public actor LinkedVaultSource: KnowledgeSource {
    public nonisolated let card: SourceCard
    private let base: BaseVault
    private let connect: @Sendable () -> (any VaultConnector)?
    private let resolve: @Sendable (URL) -> String?
    private let disk: NoteDisk
    /// Kept as long as the source: a new one for a folder that hangs would hold
    /// one more thread each time.
    private var notes: (folder: URL, files: NoteFiles)?
    private let showing = OwnThread("context.knowledge.show")

    private let queue = DispatchSerialQueue(label: "context.knowledge.linked", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let mostHits = 50

    /// - Parameter connect: asked again each time, because the key to a vault
    ///   can change. It may read the Keychain, so never on the main thread.
    ///   `resolve` gives the real path of a folder; tests have their own.
    public init(_ card: SourceCard, base: BaseVault, resolve: (@Sendable (URL) -> String?)? = nil, connect: @escaping @Sendable () -> (any VaultConnector)?) {
        self.init(card, base: base, resolve: resolve, disk: NoteDisk(), connect: connect)
    }

    init(_ card: SourceCard, base: BaseVault, resolve: (@Sendable (URL) -> String?)? = nil, disk: NoteDisk, connect: @escaping @Sendable () -> (any VaultConnector)?) {
        (self.card, self.base, self.disk, self.connect) = (card, base, disk, connect)
        self.resolve = resolve ?? { VaultFolder.realPath($0) }
    }

    /// For reading one of its notes, on a thread of the vault's own.
    public nonisolated func read<Answer: Sendable>(_ work: @Sendable ((any VaultConnector)?) async -> Answer) async -> Answer {
        let vault = await vault()
        return await withTaskExecutorPreference(showing) { await work(vault) }
    }

    private func vault() -> (any VaultConnector)? { connect() }

    private func files(in folder: URL) -> NoteFiles {
        if let notes, notes.folder == folder { return notes.files }
        let files = NoteFiles(linked: folder, base: base, disk: disk)
        notes = (folder, files)
        return files
    }

    /// Links followed: is its folder in the Context vault?
    public func isInContext() -> Bool {
        guard card.kind != .anytype, let folder = connect()?.folder else { return false }
        return isInContext(folder)
    }

    private func isInContext(_ folder: URL) -> Bool {
        guard let path = resolve(folder), let base = resolve(base.root) else { return false }
        return path == base || path.hasPrefix(base + "/")
    }

    /// How many notes it has. No note of a folder is opened for it, so one that
    /// can't be read doesn't make the whole vault look silent.
    public func standing() async throws -> SourceStanding {
        guard let vault = connect() else { throw Self.unknown }
        guard let folder = vault.folder else {
            let notes = try await vault.list()
            return SourceStanding(count: notes.count, newest: notes.compactMap(\.modified).max())
        }
        let files = files(in: folder)
        let (paths, unread) = try await Self.found { try await files.list() }
        let own = paths.filter { vault.file(of: VaultNoteRef(vaultID: card.id, noteID: $0.path)) != nil }
        return SourceStanding(count: own.count, newest: own.map(\.modified).max(), unread: unread)
    }

    private static let unknown = SourceTrouble("Context can't read this kind of vault yet.")

    private static func found<Answer>(_ look: () async throws -> Answer) async throws -> Answer {
        do { return try await look() } catch IndexError.vaultUnavailable {
            throw SourceTrouble("Its folder isn't there. Check that its drive is connected, or link it again.")
        }
    }

    /// Lets go of the notes that were read.
    public func forget() async { await notes?.files.forget() }

    /// For tests.
    var isHolding: Bool { get async { await notes?.files.held.isEmpty == false } }

    public func find(_ text: String) async throws -> SourceAnswer {
        guard let vault = connect() else { throw Self.unknown }
        let (text, tags) = card.question(text)
        if let folder = vault.folder {
            return isInContext(folder) ? SourceAnswer(isInContext: true) : try await find(text, tags, in: folder, of: vault)
        }
        // Its own search knows words only, and would answer something else.
        let query = IndexQuery.parse(text)
        if let filter = query.filters.first { throw SourceTrouble("It can't look for \(filter.key):\(filter.value).") }
        // Only its tag: then it is what is newest there.
        guard !query.terms.isEmpty || !tags.isEmpty else { return SourceAnswer() }
        let words = FoundWords(query.terms), hidden = try? base.hiddenFromAIs()
        let all = try await vault.search(query.terms.joined(separator: " "))
        let isTagged = all.map { Self.has(tags, $0) }
        // Those that carry the tag first, and otherwise in its own order.
        let found = (zip(all, isTagged).filter(\.1) + zip(all, isTagged).filter { !$0.1 }).map(\.0).prefix(Self.mostHits)
        return SourceAnswer(hits: found.map { note in
            let snippet = Self.line(note.snippet, without: note.title)
            return SearchHit(
                item: IndexedItem(
                    path: note.ref.noteID, kind: "note", title: note.title, modified: note.modified ?? .distantPast,
                    isHiddenFromAI: hidden?.hides(text: note.header + note.title + "\n" + note.snippet) ?? true),
                snippet: snippet, matches: Self.marks(words, in: snippet))
        }, terms: query.terms)
    }

    private func find(_ text: String, _ tags: [String], in folder: URL, of vault: any VaultConnector) async throws -> SourceAnswer {
        let files = files(in: folder)
        let (answer, unread) = try await Self.found { try await files.look(text, tagged: tags) }
        // Without words it is a list of the newest, which can be longer.
        let hits = answer.hits.filter { vault.file(of: VaultNoteRef(vaultID: card.id, noteID: $0.path)) != nil }.prefix(tags.isEmpty ? answer.hits.count : Self.mostHits).map { hit in
            var hit = hit
            // What is for the person's AIs is only that in the Context vault.
            hit.item.aiKind = nil
            hit.comesWith = []
            return hit
        }
        return SourceAnswer(hits: hits, terms: answer.terms, unread: unread)
    }

    private static func has(_ tags: [String], _ note: VaultNoteSummary) -> Bool {
        guard !tags.isEmpty else { return false }
        let document = MarkdownDocument(parsing: note.header)
        let own = (document.list(for: "tag") + document.list(for: "tags")).map { IndexQuery.fold($0.hasPrefix("#") ? String($0.dropFirst()) : $0) }
        return tags.contains { tag in own.contains { $0 == tag || $0.hasPrefix(tag + "/") } }
    }

    /// Its text in one line. The name is on the row already.
    private static func line(_ text: String, without title: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.hasPrefix(title) else { return words }
        return words.dropFirst(title.count).trimmingCharacters(in: .whitespaces)
    }

    private static func marks(_ words: FoundWords, in text: String) -> [SnippetMatch] {
        words.ranges(in: text, most: 50).compactMap { range in
            Range(range, in: text).map { SnippetMatch(location: text.distance(from: text.startIndex, to: $0.lowerBound), length: text.distance(from: $0.lowerBound, to: $0.upperBound)) }
        }
    }
}
