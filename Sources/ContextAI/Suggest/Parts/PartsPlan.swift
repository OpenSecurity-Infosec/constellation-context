import Foundation

/// Something the writer could write from: a page, a note with facts, the note
/// on how the person writes, or a skill. Whoever makes one has already asked
/// whether an AI may see it: what may not be seen has `blocked` and no text.
public struct PartsSource: Equatable, Sendable, Identifiable {
    public enum Kind: String, Equatable, Sendable { case page, fact, voice, skill }

    /// The note's path in the vault, or the skill's.
    public var id: String
    public var kind: Kind
    public var title: String
    /// What of it may go, without front matter.
    public var text: String
    /// Everything that is looked through for the name of another client: the
    /// path, the front matter and the text.
    public var about: String
    public var tags: [String] = []
    /// `type` in its front matter.
    public var type: String?
    public var modified: Date?
    /// The clients its front matter or its folder says it is for.
    public var clients: [String] = []
    /// An AI that made the note, by name.
    public var madeBy: String?
    /// Why it never goes, in words that follow "because".
    public var blocked: String?
    /// Why it is here: "linked from this page". A page's reason is worked out.
    public var why = ""
    /// The person asked for it on this page.
    public var isAdded = false
    /// The rows of a table, when it is one. Each is checked by itself.
    public var rows: [PartsSource]?
    /// A row with all of its text, for when there is room for more than `text`.
    public var whole: String?
    /// What `PartsReading` found in the text.
    var read = Read()

    struct Read: Equatable, Sendable {
        /// The clients it names.
        var named = Set<String>()
        var aiShare = 0.0
        var words = 0
    }

    public init(id: String, kind: Kind, title: String, text: String, about: String? = nil) {
        (self.id, self.kind, self.title, self.text) = (id, kind, title, text)
        self.about = about ?? text
    }
}

/// The page that is being written.
public struct PartsPage: Equatable, Sendable {
    public var id: String
    public var title: String
    /// Without front matter.
    public var text: String
    public var tags: [String] = []
    public var type: String?
    public var clients: [String] = []

    public init(id: String, title: String, text: String) { (self.id, self.title, self.text) = (id, title, text) }
}

public struct PartsRules: Equatable, Sendable {
    /// More than this and a page is not the person's own voice.
    public static let mostAIShare = 0.2

    /// Tags, with or without `#`.
    public var learnFrom: [String] = []
    public var neverFrom: [String] = []
    public var roomTokens = 4_000
    /// The person's words in place of the original. Empty for the original.
    public var told = ""

    public init() {}
}

/// One thing that goes along.
public struct PartsPick: Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: PartsSource.Kind
    public var title: String
    public var why: String
    /// What of it is in the request, word for word.
    public var text: String
    /// About how many tokens it adds to the request.
    public var tokens: Int
    /// The files its text came from: itself, or the rows of a table.
    public var files: [String]
}

public struct PartsLeftOut: Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: PartsSource.Kind
    public var title: String
    /// Follows "because".
    public var why: String
    /// The person took it out here, so it can be put back.
    public var isByHand = false
}

public struct PartsPlan: Equatable, Sendable {
    public var picks: [PartsPick] = []
    public var leftOut: [PartsLeftOut] = []
    public var parts = SuggestParts()

    public init() {}

    /// About how many tokens a request with this page is.
    public static func tokens(system: String, page: String) -> Int { (system.count + page.count + 3) / 4 }
}
