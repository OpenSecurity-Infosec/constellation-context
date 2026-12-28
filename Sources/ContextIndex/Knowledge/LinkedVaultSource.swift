import ContextVault
import Foundation

/// A linked vault as ⌘K asks it. A vault that is a folder is searched by the
/// rules of the Context vault, so the same words find the same things in both;
/// any other is asked through its own search. Nothing is written anywhere: the
/// text of a folder's notes is only in memory, until `forget()`.
public actor LinkedVaultSource: KnowledgeSource {
    public nonisolated let card: SourceCard
    private let base: BaseVault
    private let connect: @Sendable () -> (any VaultConnector)?
    private var notes: NoteFiles?

    static let mostHits = 50

    /// - Parameter connect: asked again each time, because the key to a vault
    ///   can change. It may read the Keychain, so never on the main thread.
    public init(_ card: SourceCard, base: BaseVault, connect: @escaping @Sendable () -> (any VaultConnector)?) {
        (self.card, self.base, self.connect) = (card, base, connect)
    }

    /// Lets go of the notes that were read.
    public func forget() { notes = nil }

    /// For tests.
    var isHolding: Bool { notes != nil }

    public func find(_ text: String) async throws -> SourceAnswer {
        guard let vault = connect() else { throw SourceTrouble("Context can't read this kind of vault yet.") }
        if let folder = vault.folder { return try await find(text, in: folder, of: vault) }
        // Its own search knows words only, and would answer something else.
        let query = IndexQuery.parse(text)
        if let filter = query.filters.first { throw SourceTrouble("It can't look for \(filter.key):\(filter.value).") }
        guard !query.terms.isEmpty else { return SourceAnswer() }
        let words = FoundWords(query.terms), hidden = try? base.hiddenFromAIs()
        let found = try await vault.search(query.terms.joined(separator: " ")).prefix(Self.mostHits)
        return SourceAnswer(hits: found.map { note in
            let snippet = Self.line(note.snippet, without: note.title)
            return SearchHit(
                item: IndexedItem(
                    path: note.ref.noteID, kind: "note", title: note.title, modified: note.modified ?? .distantPast,
                    isHiddenFromAI: hidden?.hides(text: note.header + note.title + "\n" + note.snippet) ?? true),
                snippet: snippet, matches: Self.marks(words, in: snippet))
        }, terms: query.terms)
    }

    private func find(_ text: String, in folder: URL, of vault: any VaultConnector) async throws -> SourceAnswer {
        let files = notes ?? NoteFiles(linked: folder, base: base)
        notes = files
        let (answer, unread): (PersonAnswer, Int)
        do { (answer, unread) = try await files.look(text) } catch IndexError.vaultUnavailable {
            throw SourceTrouble("Its folder isn't there. Check that its drive is connected, or link it again.")
        }
        let hits = answer.hits.filter { vault.file(of: VaultNoteRef(vaultID: card.id, noteID: $0.path)) != nil }.map { hit in
            var hit = hit
            // As the Library calls it. What is for the person's AIs is only
            // that in the Context vault.
            hit.item.title = IndexRecord.plainName(hit.path)
            hit.item.aiKind = nil
            hit.comesWith = []
            return hit
        }
        return SourceAnswer(hits: hits, terms: answer.terms, unread: unread)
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
