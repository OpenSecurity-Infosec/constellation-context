import Foundation

/// Where a skill says it belongs: the part of a skill file that matching
/// needs, and nothing of its text.
public struct SkillRule: Equatable, Hashable, Sendable {
    public var name: String
    /// Lowercase, no `#`.
    public var tags: [String]
    /// No slash at either end.
    public var folders: [String]

    public init(name: String, tags: [String] = [], folders: [String] = []) {
        (self.name, self.tags, self.folders) = (name, tags, folders)
    }
}

/// What matching needs to know about a note.
public struct NoteSkillFacts: Equatable, Sendable {
    /// Vault-relative.
    public var path: String
    public var tags: [String]
    /// Targets of `[[links]]` as written, without alias or heading.
    public var links: [String]
    /// The names saved in the note as `skills-off: [name]`.
    public var skillsOff: [String]

    public init(path: String, tags: [String] = [], links: [String] = [], skillsOff: [String] = []) {
        (self.path, self.tags, self.links, self.skillsOff) = (path, tags, links, skillsOff)
    }
}

/// Why a skill comes with a note.
public enum SkillReason: Equatable, Hashable, Sendable {
    /// A direct `[[link]]` to the skill.
    case link
    /// The skill's tag, as the skill spells it.
    case tag(String)
    /// The skill's folder, as the skill spells it.
    case folder(String)

    var rank: Int {
        switch self {
        case .link: 0
        case .tag: 1
        case .folder: 2
        }
    }
}

public struct SkillMatch: Equatable, Sendable {
    public let name: String
    public let reasons: [SkillReason]
}

public struct SkillMatches: Equatable, Sendable {
    /// The skills that come with the note, a link first, then a tag, then a
    /// folder, and by name within each.
    public let matches: [SkillMatch]
    /// Would match, but the note says `skills-off:` for them.
    public let switchedOff: [SkillMatch]

    public init(matches: [SkillMatch], switchedOff: [SkillMatch]) { (self.matches, self.switchedOff) = (matches, switchedOff) }

    public var names: [String] { matches.map(\.name) }

    /// Only this many skills go out with their text: the rest go out as names.
    public static let mostWithText = 3

    /// The first few names, which go out with their text, and the rest, which
    /// go out as names alone.
    public var offer: (withText: [String], namesOnly: [String]) {
        (Array(names.prefix(Self.mostWithText)), Array(names.dropFirst(Self.mostWithText)))
    }
}

/// Which skills come with a note: the ones that match its tags, its folder or
/// a direct link, less the ones the note switches off. Pure: it reads no file.
public enum SkillMatcher {
    public static func match(_ note: NoteSkillFacts, among rules: [SkillRule]) -> SkillMatches {
        let tags = Set(note.tags.map(SkillFile.cleanTag).filter { !$0.isEmpty })
        let places = note.path.lowercased()
        let links = Set(note.links.map(linkKey))
        let off = Set(note.skillsOff.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        var on: [SkillMatch] = [], muted: [SkillMatch] = []
        var seen = Set<String>()
        for rule in rules where seen.insert(rule.name.lowercased()).inserted {
            var reasons: [SkillReason] = []
            let key = rule.name.lowercased()
            if links.contains(key) || links.contains("skills/" + key) || links.contains("skills/" + key + "/skill") { reasons.append(.link) }
            for tag in rule.tags where holds(tags, tag) { reasons.append(.tag(tag)) }
            for folder in rule.folders where within(places, folder) { reasons.append(.folder(folder)) }
            guard !reasons.isEmpty else { continue }
            let match = SkillMatch(name: rule.name, reasons: reasons)
            if off.contains(key) { muted.append(match) } else { on.append(match) }
        }
        return SkillMatches(matches: order(on), switchedOff: order(muted))
    }

    /// What a tag brings, for before it is picked (screen 43): every skill
    /// that comes with it.
    public static func bringing(tag: String, among rules: [SkillRule]) -> [SkillRule] {
        let wanted = SkillFile.cleanTag(tag)
        guard !wanted.isEmpty else { return [] }
        return rules.filter { rule in rule.tags.contains { holds([wanted], $0) } }.sorted { $0.name < $1.name }
    }

    /// A note carries `tag` when it has it, or a tag under it (`report/q3`
    /// carries `report`).
    private static func holds(_ noteTags: Set<String>, _ tag: String) -> Bool {
        noteTags.contains { $0 == tag || $0.hasPrefix(tag + "/") }
    }

    /// Whether the path is in the folder, at a folder's edge: `Clients` is not
    /// `Clients Old`.
    private static func within(_ path: String, _ folder: String) -> Bool {
        let wanted = folder.lowercased()
        return !wanted.isEmpty && path.hasPrefix(wanted + "/")
    }

    private static func linkKey(_ target: String) -> String {
        var key = target.trimmingCharacters(in: .whitespaces).lowercased()
        if key.hasSuffix(".md") { key.removeLast(3) }
        return key
    }

    private static func order(_ matches: [SkillMatch]) -> [SkillMatch] {
        matches.sorted {
            let (a, b) = ($0.reasons.map(\.rank).min() ?? 9, $1.reasons.map(\.rank).min() ?? 9)
            return a != b ? a < b : $0.name < $1.name
        }
    }
}
