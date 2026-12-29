import Foundation

/// An opaque identifier is the only value passed through Launch Services.
public struct DisplayEnvelope: Codable, Sendable {
    public let id: UUID
    public let agent: String
    public let kind: String
    public let payload: Data
    public let created: Date

    public init(id: UUID = UUID(), agent: String, kind: String, payload: Data, created: Date = Date()) {
        self.id = id
        self.agent = agent
        self.kind = kind
        self.payload = payload
        self.created = created
    }

    public var link: URL? { URL(string: "\(URLScheme.scheme)://present?id=\(id.uuidString)") }
}

public struct PageQuestion: Codable, Sendable {
    public let question: String
    public let choices: [String]
    public let path: String

    public init?(question: String, choices: [String], path: String) {
        let words = choices + [question]
        guard NotePath.isSafe(path), (2...6).contains(choices.count), Set(choices).count == choices.count,
              question.unicodeScalars.count <= 240, choices.allSatisfy({ $0.unicodeScalars.count <= 64 }),
              words.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.rangeOfCharacter(from: .controlCharacters) == nil && BlackOut.cover($0).text == $0 }) else { return nil }
        self.question = question
        self.choices = choices
        self.path = path
    }
}

public struct PageReading: Codable, Sendable {
    public let path: String
    public let selection: String
    public let picture: Data
    public let version: String
    public init(path: String, selection: String, picture: Data, version: String) {
        self.path = path
        self.selection = selection
        self.picture = picture
        self.version = version
    }
}
