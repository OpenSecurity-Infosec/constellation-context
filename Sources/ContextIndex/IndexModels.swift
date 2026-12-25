import Foundation

/// One indexed file. `path` is vault-relative, slash-separated.
/// `kind` is a DocumentKind raw value string ("note", "pdf", …);
/// this target deliberately does not define a competing enum.
public struct IndexedItem: Equatable, Sendable {
    public var path: String
    public var kind: String
    public var title: String
    public var modified: Date
    public var opened: Date?
    public var isPrivate: Bool
    public var size: Int64

    public init(path: String, kind: String, title: String, modified: Date,
                opened: Date? = nil, isPrivate: Bool = false, size: Int64 = 0) {
        self.path = path; self.kind = kind; self.title = title
        self.modified = modified; self.opened = opened
        self.isPrivate = isPrivate; self.size = size
    }

    /// Recency key used for ordering: last opened, else modified.
    public var recency: Date { opened ?? modified }
}

/// A character range inside a snippet's text.
public struct SnippetMatch: Equatable, Sendable {
    /// Character offset into the snippet.
    public var location: Int
    public var length: Int
    public init(location: Int, length: Int) {
        self.location = location; self.length = length
    }
}

public struct SearchHit: Equatable, Sendable {
    public var item: IndexedItem
    /// Snippet text with no marker characters in it. Empty when the
    /// hit came from filters only.
    public var snippet: String
    /// Ranges (character offsets) of the matches inside `snippet`.
    public var matches: [SnippetMatch]
    public init(item: IndexedItem, snippet: String = "", matches: [SnippetMatch] = []) {
        self.item = item; self.snippet = snippet; self.matches = matches
    }
    public var path: String { item.path }
    public var title: String { item.title }
}

public struct RecentSection: Equatable, Sendable {
    public var name: String
    public var items: [IndexedItem]
    public init(name: String, items: [IndexedItem]) {
        self.name = name; self.items = items
    }
}

public struct IndexStats: Equatable, Sendable {
    public var scanned = 0
    public var indexed = 0
    public var skippedUnchanged = 0
    public var removed = 0
    public init() {}
}

/// Extracts searchable text for non-note kinds. Card C16's readers
/// plug in here later; until then non-text kinds are indexed by
/// name, size and kind with an empty body.
public protocol TextExtractor: Sendable {
    /// Returns extracted text for `url`, or nil for no text.
    func text(for url: URL, kind: String) async throws -> String?
}

/// Default extractor: no text beyond the file name.
public struct NameOnlyTextExtractor: TextExtractor {
    public init() {}
    public func text(for url: URL, kind: String) async throws -> String? { nil }
}

/// Maps a file name to its DocumentKind raw value string.
public enum IndexFileKind {
    public static func kindString(forPath path: String) -> String {
        kindString(forFileName: (path as NSString).lastPathComponent)
    }

    public static func kindString(forFileName name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "md", "markdown": return "note"
        case "txt", "log": return "text"
        case "pdf": return "pdf"
        case "doc", "docx", "odt", "rtf": return "word"
        case "excalidraw": return "board"
        case "csv", "tsv", "sqlite", "sqlite3", "db": return "table"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg":
            return "image"
        case "swift", "ts", "tsx", "js", "jsx", "py", "json", "yaml", "yml", "sh",
             "rb", "go", "rs", "c", "h", "cpp", "java", "html", "css", "xml", "toml":
            return "code"
        default:
            // `.excalidraw.md` boards and similar compound names.
            if name.lowercased().contains(".excalidraw.") { return "board" }
            return "other"
        }
    }
}

/// Which vault-relative paths the index must never touch.
public enum IndexPathRules {
    /// Components (any level) that exclude a path: dot-folders/files
    /// (`.obsidian`, `.trash`, `.context`, …) and `Clipboard`.
    public static func isExcluded(relativePath: String, databaseURL: URL?) -> Bool {
        if let databaseURL {
            // The managed index file itself (plus its -wal/-shm/-journal
            // sidecars), wherever the caller placed it. Suffix match so
            // this works for a vault-relative or absolute database URL.
            let dbPath = databaseURL.path(percentEncoded: false)
            for suffix in ["", "-wal", "-shm", "-journal"] {
                if ("/" + relativePath).hasSuffix("/" + dbPath + suffix) || dbPath.hasSuffix("/" + relativePath + suffix) || relativePath == dbPath + suffix {
                    return true
                }
            }
            let last = (dbPath as NSString).lastPathComponent
            if last == "index.sqlite" || last.hasPrefix("index.sqlite-") {
                if relativePath == last || relativePath.hasSuffix("/" + last) || relativePath.hasSuffix("/" + last + "-wal") || relativePath.hasSuffix("/" + last + "-shm") || relativePath.hasSuffix("/" + last + "-journal") {
                    return true
                }
            }
        }
        for component in relativePath.split(separator: "/") {
            let part = String(component)
            if part.hasPrefix(".") { return true }
            if part.lowercased() == "clipboard" { return true }
        }
        return false
    }

    public static func isExcluded(components: [String], databaseURL: URL?) -> Bool {
        isExcluded(relativePath: components.joined(separator: "/"), databaseURL: databaseURL)
    }
}
