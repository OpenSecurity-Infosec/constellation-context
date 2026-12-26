import ContextDomain
import ContextVault
import Foundation

/// One skill in the vault, as the index and the file say.
public struct SkillEntry: Equatable, Sendable {
    /// Vault-relative, `Skills/<folder>/SKILL.md`.
    public let path: String
    /// The folder's name, which is the skill's name when the file is right.
    public let folder: String
    /// Nil when the file has no front matter.
    public let file: SkillFile?
    public let problems: [SkillFile.Problem]
    /// Private, or hidden by the person's list. Only the person's own screen
    /// ever gets such an entry.
    public let isHiddenFromAI: Bool
    public let modified: Date
    /// Other files in the skill's folder (templates, examples), by name.
    public let withIt: [String]

    /// The name the skill goes by.
    public var name: String { file?.name ?? folder }
    public var rule: SkillRule? { isUsable ? file?.rule : nil }
    /// Nothing in the file blocks an AI from using it.
    public var isUsable: Bool { file != nil && !problems.contains { $0.isBlocking } }
}

/// What a tag brings, before it is picked.
public struct SkillTagPreview: Equatable, Sendable {
    public let skills: [SkillEntry]
    /// How many notes carry the tag.
    public let notes: Int
}

extension IndexReader {
    /// The most skills looked at in one call.
    static let mostSkills = 500

    /// Every skill the index knows, by name. With `includePrivate: false`
    /// (for an AI) a skill that is private now, cannot be read, or whose file
    /// is not right by the format is left out. With `true`, for the person's
    /// own screen, a skill with a mistake is there and its `problems` say what.
    public func skills(includePrivate: Bool) async throws -> [SkillEntry] {
        let items = try await aiItems(includePrivate: includePrivate, limit: Self.mostSkills, aiKinds: [.skill])
        let hidden = includePrivate ? nil : try vault.hiddenFromAIs()
        var entries: [SkillEntry] = []
        for item in items {
            try Task.checkCancellation()
            guard let folder = IndexExtractor.skillFolder(item.path) else { continue }
            let url = vault.url(forRelativePath: item.path)
            guard let data = try? Data(contentsOf: url) else { continue }
            if let hidden, hidden.hides(url, data) { continue }
            guard let text = String(data: data, encoding: .utf8) else { continue }
            let file = SkillFile(parsing: text)
            let problems = file?.problems(folder: folder) ?? [.noFrontMatter]
            if !includePrivate, problems.contains(where: \.isBlocking) { continue }
            entries.append(SkillEntry(
                path: item.path, folder: folder, file: file, problems: problems, isHiddenFromAI: item.isHiddenFromAI,
                modified: item.modified, withIt: includePrivate ? Self.beside(url) : []))
        }
        return entries.sorted { $0.name < $1.name }
    }

    /// The skills a note brings along. `text` is the note as it is on disk;
    /// the answer holds names and descriptions, never anything of the note.
    /// A note an AI may not see brings nothing.
    public func skills(forNote path: String, text: String, includePrivate: Bool) async throws -> (entries: [SkillEntry], matches: SkillMatches) {
        let all = try await skills(includePrivate: includePrivate)
        let matches = SkillMatcher.match(Self.facts(path: path, text: text), among: all.compactMap(\.rule))
        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return (matches.matches.compactMap { byName[$0.name] }, matches)
    }

    /// Typing a tag shows what it brings, and in how many notes.
    public func skills(bringingTag tag: String, includePrivate: Bool) async throws -> SkillTagPreview {
        let all = try await skills(includePrivate: includePrivate)
        let names = Set(SkillMatcher.bringing(tag: tag, among: all.compactMap(\.rule)).map(\.name))
        let notes = try await items(property: "tag", equals: SkillFile.cleanTag(tag), includePrivate: includePrivate, limit: 5_000)
            .filter { $0.aiKind == nil }.count
        return SkillTagPreview(skills: all.filter { names.contains($0.name) }, notes: notes)
    }

    /// A note's tags (front matter and inline), `[[links]]` and `skills-off:`.
    public static func facts(path: String, text: String) -> NoteSkillFacts {
        let document = MarkdownDocument(parsing: text)
        var off: [String] = []
        for key in document.keys where key.lowercased() == "skills-off" { off += document.list(for: key) }
        var tags = document.tags
        for key in document.keys where key.lowercased() == "tag" { tags += document.list(for: key) }
        return NoteSkillFacts(
            path: path, tags: tags, links: IndexExtractor.links(in: document.body),
            skillsOff: off.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "[]# ")) }.filter { !$0.isEmpty })
    }

    private static func beside(_ skill: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: skill.deletingLastPathComponent().path)) ?? []
        return names.filter { $0 != "SKILL.md" && !$0.hasPrefix(".") }.sorted()
    }
}
