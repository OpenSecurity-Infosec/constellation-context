import Foundation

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
    public var isHiddenFromAI: Bool
    public var size: Int64

    public init(path: String, kind: String, title: String, modified: Date,
                opened: Date? = nil, isHiddenFromAI: Bool = false, size: Int64 = 0) {
        self.path = path
        self.kind = kind
        self.title = title
        self.modified = modified
        self.opened = opened
        self.isHiddenFromAI = isHiddenFromAI
        self.size = size
    }

    /// Recency key used for ordering: last opened, else modified.
    public var recency: Date { opened ?? modified }
}

/// A range of characters inside a snippet's text.
public struct SnippetMatch: Equatable, Sendable {
    public var location: Int
    public var length: Int
    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

public struct SearchHit: Equatable, Sendable {
    public var item: IndexedItem
    /// Empty when the hit came from filters only.
    public var snippet: String
    public var matches: [SnippetMatch]
    public init(item: IndexedItem, snippet: String = "", matches: [SnippetMatch] = []) {
        self.item = item
        self.snippet = snippet
        self.matches = matches
    }
    public var path: String { item.path }
    public var title: String { item.title }
}

public struct RecentSection: Equatable, Sendable {
    public var name: String
    public var items: [IndexedItem]
    public init(name: String, items: [IndexedItem]) {
        self.name = name
        self.items = items
    }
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
