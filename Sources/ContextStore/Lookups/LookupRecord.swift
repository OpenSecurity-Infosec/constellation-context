import Foundation

/// How a reader got from one note to the next.
public struct LookupVia: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case search, tag, link, meaning, folder, pack
    }

    public static let maxValue = 80

    public var kind: Kind
    public var value: String

    public init(kind: Kind, value: String) {
        self.kind = kind
        self.value = String(value.filter { !$0.isNewline }.prefix(Self.maxValue))
    }
}

/// One line of the lookup log: one hop of one reader. Paths are
/// vault-relative; there is never any note text.
public struct LookupRecord: Codable, Equatable, Sendable {
    public static let maxPaths = 50
    public static let maxName = 64

    public var at: Date
    /// Which AI (or person) read.
    public var reader: String
    public var run: String
    public var step: Int
    /// Where the reader came from. Empty for a new entry point.
    public var from: [String]
    public var via: LookupVia?
    public var to: [String]
    /// `read` or `search`.
    public var action: String

    public init(at: Date, reader: String, run: String, step: Int, from: [String] = [], via: LookupVia? = nil,
                to: [String], action: String) {
        self.at = at
        self.reader = String(reader.prefix(Self.maxName))
        self.run = String(run.prefix(Self.maxName))
        self.step = step
        self.from = Array(from.prefix(Self.maxPaths))
        self.via = via
        self.to = Array(to.prefix(Self.maxPaths))
        self.action = String(action.prefix(Self.maxName))
    }
}

extension JSONEncoder {
    static var lookups: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

extension JSONDecoder {
    static var lookups: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
