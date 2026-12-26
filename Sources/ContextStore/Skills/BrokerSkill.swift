import ContextDomain
import CryptoKit
import Foundation
import Yams

public enum SkillError: String, Error, Sendable {
    case invalidSlug, invalidDocument, tooLarge, secret, conflict, missing, unavailable, missingExtension
}

/// A broker skill has a stricter contract than a note's Agent Skills attachment.
/// Parse for validation and discovery only. The source is the wire representation.
public struct BrokerSkill: Sendable {
    public static let limit = 32 * 1024
    public struct Summary: Encodable, Sendable {
        public let name, title, description, revision: String
        public let connection: String?
        public let tools: [String]
    }
    public let summary: Summary
    public let source: String
    let extensions: Set<String>

    static func check(_ slug: String) throws {
        guard (1...60).contains(slug.utf8.count), slug.utf8.allSatisfy({
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        }) else { throw SkillError.invalidSlug }
    }

    public init(slug: String, data: Data) throws {
        try Self.check(slug)
        guard data.count <= Self.limit else { throw SkillError.tooLarge }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw SkillError.invalidDocument
        }
        source = text
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.indices.dropFirst().first(where: { lines[$0] == "---" }),
              !lines.dropFirst(end + 1).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw SkillError.invalidDocument }
        let yaml = lines[1..<end].joined(separator: "\n")
        // Bound pathological nesting before entering the recursive YAML composer.
        guard yaml.utf8.filter({ $0 == 91 || $0 == 123 }).count <= 128,
              !yaml.contains(/(?:^|\n)[ -]{256}/),
              let root = try? compose(yaml: yaml), let map = root.mapping else { throw SkillError.invalidDocument }
        var fields = [String: Node]()
        for (key, value) in map {
            let name = try Self.string(key)
            guard name != "<<", fields.updateValue(value, forKey: name) == nil else {
                throw SkillError.invalidDocument
            }
        }
        let name = try Self.string(fields["name"])
        let title = try Self.string(fields["title"])
        let description = try Self.string(fields["description"])
        var sentences = 0
        description.enumerateSubstrings(in: description.startIndex..., options: [.bySentences, .substringNotRequired]) {
            _, _, _, stop in
            sentences += 1
            if sentences > 2 { stop = true }
        }
        guard name == slug, (1...2).contains(sentences) else { throw SkillError.invalidDocument }
        let connection = try fields["connection"].map(Self.identifier)
        var tools = [String]()
        if let node = fields["tools"] {
            guard let sequence = node.sequence else { throw SkillError.invalidDocument }
            tools = try sequence.map(Self.identifier)
            guard Set(tools).count == tools.count else { throw SkillError.invalidDocument }
        }
        guard BlackOut.cover(text).spots.isEmpty,
              text.range(of: #"(?im)^\s*['"]?(?:password|secret|token|api[_-]?key|access[_-]?token|authorization|private[_-]?key)['"]?\s*[:=]|://[^/\s]+:[^/\s]+@"#,
                         options: .regularExpression) == nil else { throw SkillError.secret }
        extensions = Set(fields.keys).subtracting(["name", "title", "description", "connection", "tools"])
        let revision = Self.revision(data)
        summary = Summary(name: name, title: title, description: description, revision: revision,
                          connection: connection, tools: tools)
    }

    fileprivate static func revision(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func string(_ node: Node?) throws -> String {
        guard let node, node.tag == Tag(.str), let value = node.scalar?.string,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SkillError.invalidDocument
        }
        return value
    }

    private static func identifier(_ node: Node) throws -> String {
        let value = try string(node)
        guard value.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_. -]*/) != nil,
              value.wholeMatch(of: /[0-9.]+/) == nil else { throw SkillError.invalidDocument }
        return value
    }
}

public enum SkillOperation: Sendable {
    case list, read(String), add(String, Data), update(String, Data, expected: String), remove(String, expected: String)
}

public enum SkillResult: Sendable {
    case list([BrokerSkill.Summary]), document(BrokerSkill), removed
}

/// The backend checks the snapshot again at commit time.
struct SkillSnapshot: Sendable {
    let data: Data
    var id: String?
    var etag: String?
}

protocol SkillFolder: Sendable {
    func names() async throws -> [String]
    func load(_ slug: String) async throws -> SkillSnapshot?
    func commit(_ slug: String, replacing: SkillSnapshot?, with data: Data?) async throws
}

public struct SkillLibrary: Sendable {
    let folder: any SkillFolder

    public init(root: URL) { folder = LocalSkillFolder(root: root.appendingPathComponent("skills")) }

    public func apply(_ operation: SkillOperation) async throws -> SkillResult {
        switch operation {
        case .list:
            var items = [BrokerSkill.Summary]()
            for slug in try await folder.names().sorted() {
                try BrokerSkill.check(slug)
                if let file = try await folder.load(slug) {
                    items.append(try BrokerSkill(slug: slug, data: file.data).summary)
                }
            }
            return .list(items)
        case .read(let slug):
            return .document(try await current(slug).1)
        case .add(let slug, let data):
            let skill = try BrokerSkill(slug: slug, data: data)
            try await folder.commit(slug, replacing: nil, with: data)
            return .document(skill)
        case .update(let slug, let data, let expected):
            let (file, old) = try await current(slug, expected: expected)
            let skill = try BrokerSkill(slug: slug, data: data)
            guard old.extensions.isSubset(of: skill.extensions) else { throw SkillError.missingExtension }
            try await folder.commit(slug, replacing: file, with: data)
            return .document(skill)
        case .remove(let slug, let expected):
            let (file, _) = try await current(slug, expected: expected)
            try await folder.commit(slug, replacing: file, with: nil)
            return .removed
        }
    }

    private func current(_ slug: String, expected: String? = nil) async throws -> (SkillSnapshot, BrokerSkill) {
        try BrokerSkill.check(slug)
        guard let file = try await folder.load(slug) else {
            throw expected == nil ? SkillError.missing : SkillError.conflict
        }
        if let expected, expected != BrokerSkill.revision(file.data) { throw SkillError.conflict }
        return (file, try BrokerSkill(slug: slug, data: file.data))
    }
}
