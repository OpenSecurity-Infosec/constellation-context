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
        case show(path: String, openedBy: String? = nil)
        case present(UUID)
    }

    /// Parses `context://host?params` URLs into intents.
    /// Accepted forms:
    /// - `context://open` — show the overlay
    /// - `context://new?text=...` — create a note, optionally prefilled
    /// - `context://search?query=...` — open search with a query
    /// - `context://append?text=...` — append to the current note
    /// - `context://show?path=...&by=...` — an optional display label, never authority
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
        if action == "present" {
            guard names == ["id"], let raw = items.first?.value, let id = UUID(uuidString: raw) else { return nil }
            return .present(id)
        }
        guard Set(names).count == names.count,
              names.allSatisfy({ ["text", "query", "q", "path", "by"].contains($0) }),
              items.allSatisfy({ $0.value != nil }),
              (components.percentEncodedQuery?.removingPercentEncoding != nil || items.isEmpty) else { return nil }
        let params = queryItems(url)
        // `path` belongs to `show` alone; the older links keep their exact
        // shapes and never carry it.
        guard action == "show" || (params["path"] == nil && params["by"] == nil) else { return nil }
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
            guard names.allSatisfy({ $0 == "path" || $0 == "by" }),
                  let path = params["path"], NotePath.isSafe(path) else { return nil }
            let label = params["by"]
            guard label == AgentName.clean(label) else { return nil }
            return .show(path: path, openedBy: label)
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
    public static func showURL(_ path: String, openedBy: String? = nil) -> URL? {
        guard isSafe(path) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~/"))
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var link = "\(URLScheme.scheme)://show?path=\(encoded)"
        if let openedBy {
            guard AgentName.clean(openedBy) == openedBy,
                  let name = openedBy.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            link += "&by=\(name)"
        }
        return URL(string: link)
    }
}
