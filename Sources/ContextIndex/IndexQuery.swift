import Foundation

/// A parsed finder query: free words plus typed filters (`type:`,
/// `project:`, `person:`, `status:`, `tag:`). Nothing typed here can fail.
public struct IndexQuery: Equatable, Sendable {
    public struct Filter: Equatable, Sendable {
        /// A lowercased property name, or `type`.
        public var key: String
        public var value: String
        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    /// Words to look for. A quoted phrase is one term.
    public var terms: [String]
    public var filters: [Filter]

    public init(terms: [String], filters: [Filter]) {
        self.terms = terms
        self.filters = filters
    }

    public static let filterKeys: Set<String> = ["type", "project", "person", "status", "tag"]
    /// More words than anyone types. Keeps a pasted page from becoming a
    /// query SQLite refuses.
    static let mostTokens = 32

    public static func parse(_ text: String) -> IndexQuery {
        var query = IndexQuery(terms: [], filters: [])
        for token in tokenize(text) where !token.isEmpty {
            if let colon = token.firstIndex(of: ":") {
                let key = token[..<colon].lowercased()
                let value = String(token[token.index(after: colon)...])
                if filterKeys.contains(key), !value.isEmpty {
                    query.filters.append(Filter(key: key, value: value))
                    continue
                }
            }
            query.terms.append(token)
        }
        return query
    }

    /// Splits on whitespace and keeps double-quoted spans together. A quote
    /// that never ends keeps the rest as one token.
    private static func tokenize(_ text: String) -> [String] {
        var tokens = [""]
        var inQuotes = false
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
            } else if character.isWhitespace, !inQuotes {
                tokens.append("")
            } else {
                tokens[tokens.count - 1].append(character)
            }
        }
        return tokens
    }

    /// How property and tag values are compared: letter case doesn't count.
    static func fold(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces).lowercased().precomposedStringWithCanonicalMapping
    }
}
