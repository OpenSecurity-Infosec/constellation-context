import Foundation

/// `context://` URL scheme router. Lets Raycast/Alfred/scripts drive Context:
/// open, new note, search, and append. Domain-pure for unit tests; the app
/// delegate maps intents to window actions.
public enum URLScheme: Sendable {
    public static let scheme = "context"

    public enum Intent: Equatable, Sendable {
        case open
        case newNote(text: String?)
        case search(query: String)
        case append(text: String)
        /// Show one existing note, named by its path inside the vault.
        case show(path: String)
    }

    /// Parses `context://host?params` URLs into intents.
    /// Accepted forms:
    /// - `context://open` — show the overlay
    /// - `context://new?text=...` — create a note, optionally prefilled
    /// - `context://search?query=...` — open search with a query
    /// - `context://append?text=...` — append to the current note
    /// - `context://show?path=...` — show one existing note by vault-relative path
    public static func parse(_ url: URL) -> Intent? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").lowercased()
        // Support both `context://new?text=` and `context:new?text=` shapes.
        let pathAction = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let action = host.isEmpty ? pathAction : host
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil,
              host.isEmpty || url.path.isEmpty || url.path == "/" else { return nil }
        let items = components.queryItems ?? []
        let names = items.map { $0.name.lowercased() }
        guard Set(names).count == names.count,
              names.allSatisfy({ ["text", "query", "q", "path"].contains($0) }),
              items.allSatisfy({ $0.value != nil }),
              (components.percentEncodedQuery?.removingPercentEncoding != nil || items.isEmpty) else { return nil }
        let params = queryItems(url)
        // `path` belongs to `show` alone; the older links keep their exact
        // shapes and never carry it.
        guard action == "show" || params["path"] == nil else { return nil }
        switch action {
        case "", "open":
            return .open
        case "new", "create", "note":
            return .newNote(text: params["text"])
        case "search", "find":
            guard let q = params["query"] ?? params["q"] else { return nil }
            return .search(query: q)
        case "append":
            guard let t = params["text"], !t.isEmpty else { return nil }
            return .append(text: t)
        case "show":
            guard items.count == 1, let path = params["path"], NotePath.isSafe(path) else { return nil }
            return .show(path: path)
        default:
            return nil
        }
    }

    private static func queryItems(_ url: URL) -> [String: String] {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems
        else { return [:] }
        var out: [String: String] = [:]
        for item in items {
            if let value = item.value { out[item.name.lowercased()] = value }
        }
        return out
    }
}

/// A note's address across apps: its path inside the base vault, such as
/// `Scratch/2026-12-24 142500.md`. Relative, `.md`, and no empty, `.`/`..`
/// or dot-led part, so it cannot name anything outside the vault or in a
/// hidden folder. Whether it names a live note (and not the Clipboard or
/// the trash) is `Workspace.locate`'s call.
public enum NotePath: Sendable {
    public static func isSafe(_ path: String) -> Bool {
        guard path.hasSuffix(".md"), !path.contains("\0") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".")
        }
    }

    /// `context://show?path=...` for a safe path, else nil. Everything but
    /// the path separators is percent-encoded, so spaces, `+`, `&`, `#`,
    /// `%`, emoji and non-Latin names round-trip through `URLScheme.parse`
    /// (URLComponents leaves `+` bare, which form-style decoders read as a
    /// space, so the encoding is done explicitly here).
    public static func showURL(_ path: String) -> URL? {
        guard isSafe(path) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~/"))
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "\(URLScheme.scheme)://show?path=\(encoded)")
    }
}
