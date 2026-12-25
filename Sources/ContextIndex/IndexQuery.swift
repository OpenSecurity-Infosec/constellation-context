import Foundation

/// A parsed finder query: free words plus typed filters (`type:`,
/// `project:`, `person:`, `status:`, `tag:`). Nothing typed here can fail.
struct IndexQuery: Equatable, Sendable {
    struct Filter: Equatable, Sendable {
        /// A lowercased property name, or `type`.
        var key: String
        var value: String
    }

    /// Words to look for. A quoted phrase is one term.
    var terms: [String]
    var filters: [Filter]

    static let filterKeys: Set<String> = ["type", "project", "person", "status", "tag"]
    /// More words than anyone types. Keeps a pasted page from becoming a
    /// query SQLite refuses.
    static let mostTokens = 32

    static func parse(_ text: String) -> IndexQuery {
        var query = IndexQuery(terms: [], filters: [])
        for token in tokenize(text).map(\.text) where !token.isEmpty {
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
    static func tokenize(_ text: String) -> [(text: String, isQuoted: Bool)] {
        var tokens = [(text: "", isQuoted: false)]
        var inQuotes = false
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
                if tokens[tokens.count - 1].text.isEmpty { tokens[tokens.count - 1].isQuoted = true }
            } else if character.isWhitespace, !inQuotes {
                tokens.append(("", false))
            } else {
                tokens[tokens.count - 1].text.append(character)
            }
        }
        return tokens
    }

    /// How property and tag values are compared: letter case doesn't count.
    static func fold(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces).lowercased().precomposedStringWithCanonicalMapping
    }
}
