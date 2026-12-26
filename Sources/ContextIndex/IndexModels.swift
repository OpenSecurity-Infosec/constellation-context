import Foundation

/// What a file is for the person's AIs, decided from its path and front
/// matter alone. The first match wins, in the order `skill`, `prompt`,
/// `voice`, `pack`, `rules`: a `SKILL.md` with `type: prompt` is a skill,
/// and an `AGENTS.md` with `type: voice` is a voice note.
public enum AIFileKind: String, CaseIterable, Equatable, Sendable {
    case skill, prompt, voice, pack, rules

    /// All five, for the finder's "For my AIs" filter.
    public static var all: Set<AIFileKind> { Set(allCases) }
}

/// One indexed file. `path` is vault-relative, slash-separated.
public struct IndexedItem: Equatable, Sendable {
    public var path: String
    /// A `DocumentKind` raw value: "note", "pdf", …
    public var kind: String
    public var title: String
    public var modified: Date
    /// Last time the person opened it.
    public var opened: Date?
    /// Private, or Context couldn't read it well enough to be sure it isn't.
    /// For the person's screen, so without a promise: every way to an AI looks
    /// at the file itself.
    public var isHiddenFromAI = false
    public var size: Int64 = 0
    /// What the file is for the person's AIs, if anything. Set from the
    /// path and front matter when the file is read; `nil` for ordinary files.
    public var aiKind: AIFileKind?

    public init(path: String, kind: String, title: String, modified: Date, opened: Date? = nil, isHiddenFromAI: Bool = false, size: Int64 = 0, aiKind: AIFileKind? = nil) {
        (self.path, self.kind, self.title, self.modified) = (path, kind, title, modified)
        (self.opened, self.isHiddenFromAI, self.size) = (opened, isHiddenFromAI, size)
        self.aiKind = aiKind
    }

    /// Recency key used for ordering: last opened, else modified.
    public var recency: Date { opened ?? modified }
}

/// A range of characters inside a snippet's text.
public struct SnippetMatch: Equatable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) { (self.location, self.length) = (location, length) }
}

public struct SearchHit: Equatable, Sendable {
    public var item: IndexedItem
    /// Empty when the hit came from filters only.
    public var snippet = ""
    public var matches: [SnippetMatch] = []
    /// What brings a skill along, as it is written: `#report`, `Clients/`.
    /// Only the finder's search says it, and only of a skill that is right.
    public var comesWith: [String] = []
    public var path: String { item.path }
    public var title: String { item.title }
    /// What the file is for the person's AIs, if anything.
    public var aiKind: AIFileKind? { item.aiKind }

    public init(item: IndexedItem, snippet: String = "", matches: [SnippetMatch] = []) {
        (self.item, self.snippet, self.matches) = (item, snippet, matches)
    }
}

public struct RecentSection: Equatable, Sendable {
    public var name: String
    public var items: [IndexedItem]
}

public struct IndexStats: Equatable, Sendable {
    /// Files looked at.
    public var scanned = 0
    public var indexed = 0
    public var skippedUnchanged = 0
    public var removed = 0
    /// Files another app kept writing to while they were read. The index
    /// still has their last version; pass them to `update` again.
    public var unsettled: [String] = []
    /// Folders that could not be listed. Their rows were left alone.
    public var unlisted: [String] = []
    /// Files that could not be read, now or lately. They are hidden from an AI
    /// until they can. `update` leaves them alone until `retryIn` has passed;
    /// `rebuild` always tries again.
    public var unread: [String] = []
    public var retryIn: Duration?
    init() {}
}

/// Why the index can't answer or can't be written. Carries no paths and no
/// text, so it is safe to log. A reader that gets one of these searches the
/// files instead.
public enum IndexError: Error, Equatable, Sendable {
    /// There is no index file. Reading never creates one.
    case noIndex
    /// The first full scan has not finished, or it is an older index the app
    /// has not updated yet.
    case notBuilt
    /// It was made from another vault.
    case otherVault
    /// A newer Context made it. It is left as it is.
    case newerVersion
    /// The file is damaged. `IndexStore.rebuild` replaces it.
    case damaged
    /// Another process is using it. Try again.
    case busy
    case notWritable
    /// The vault is missing, not mounted or can't be listed.
    case vaultUnavailable
    case closed

    public var message: String {
        switch self {
        case .noIndex, .notBuilt: "Context hasn't finished reading your notes yet."
        case .otherVault: "The search index belongs to another vault."
        case .newerVersion: "A newer version of Context made the search index, so this one searches without it. Update Context."
        case .damaged: "The search index is damaged. Context will build it again."
        case .busy: "The search index is busy. Try again."
        case .notWritable: "Context can't write its search index. Check the folder's permissions and free space."
        case .vaultUnavailable: "Context can't find your notes folder. Check that its drive is connected."
        case .closed: "The search index is closed."
        }
    }
}
