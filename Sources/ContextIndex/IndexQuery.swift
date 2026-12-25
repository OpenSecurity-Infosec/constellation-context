import Foundation

/// A parsed finder query: free-text terms plus typed filters
/// (`type:`, `project:`, `person:`, `status:`, `tag:`). Filter names
/// are the note property names, case-insensitive.
public struct IndexQuery: Equatable, Sendable {
    /// Free-text terms (quoted phrases become single terms).
    public var terms: [String]
    public struct Filter: Equatable, Sendable {
        public var key: String
        public var value: String
        public init(key: String, value: String) { self.key = key; self.value = value }
    }

    /// Lower-cased filter key to value, in order typed.
    public var filters: [Filter]
    /// The raw query text, trimmed (used for exact/prefix title order).
    public var raw: String

    public init(terms: [String], filters: [Filter], raw: String) {
        self.terms = terms; self.filters = filters; self.raw = raw
    }

    public static func parse(_ text: String) -> IndexQuery {
        var terms: [String] = []
        var filters: [Filter] = []
        for token in tokenize(text) {
            if let colon = token.firstIndex(of: ":") {
                let key = token[..<colon].lowercased()
                let value = String(token[token.index(after: colon)...])
                if Self.filterKeys.contains(key), !value.isEmpty {
                    filters.append(Filter(key: key, value: value))
                    continue
                }
            }
            if !token.isEmpty { terms.append(token) }
        }
        return IndexQuery(terms: terms, filters: filters, raw: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static let filterKeys: Set<String> = ["type", "project", "person", "status", "tag"]

    /// Splits on whitespace, keeping double-quoted spans together.
    /// An unterminated quote keeps the rest as one token; nothing
    /// here can fail, whatever the person typed.
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var started = false
        for ch in text {
            if ch == "\"" {
                inQuotes.toggle()
                started = true
                continue
            }
            if ch.isWhitespace, !inQuotes {
                if started || !current.isEmpty { tokens.append(current); current = ""; started = false }
                continue
            }
            current.append(ch)
            started = true
        }
        if started || !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// The FTS5 MATCH expression: every term double-quoted (embedded
    /// quotes doubled) with a `*` prefix marker, space-joined (AND).
    /// Hostile input therefore reads as literal words, never syntax.
    public var ftsMatchExpression: String? {
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
            .joined(separator: " ")
    }
}
