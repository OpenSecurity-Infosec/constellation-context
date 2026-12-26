import ContextStore
import Foundation

/// An app that keeps skills as folders. Each says where, from its own
/// documentation. Context only ever touches `<root>/<skill name>/`.
public protocol SkillTarget: Sendable {
    /// Stable key in the ledger, such as `claude-code`.
    var id: String { get }
    var displayName: String { get }
    /// The folder that holds one folder per skill.
    var skillsRoot: URL { get }
}

extension SkillTarget {
    /// Nil for a name that is not one plain folder name.
    public func folder(for skill: String) -> URL? {
        isSafeSkillName(skill) ? skillsRoot.appendingPathComponent(skill, isDirectory: true) : nil
    }
}

/// Claude Code reads `~/.claude/skills/<name>/SKILL.md`.
/// It is a `HarnessConnector` so it sits with the others, but project context
/// still goes through its own delivery, not through here.
public struct ClaudeCodeSkillTarget: SkillTarget, HarnessConnector {
    public let id = "claude-code"
    public let displayName = HarnessKind.claudeCode.displayName
    public let skillsRoot: URL
    public var kind: HarnessKind { .claudeCode }

    /// Tests pass a temp folder. Only the app uses `defaultRoot`.
    public init(skillsRoot: URL) { self.skillsRoot = skillsRoot }

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills", isDirectory: true)
    }

    public func deliver(_ context: AssembledContext) async throws {
        throw DeliveryError.notConnected("Skills reach \(displayName) as copies. Project context goes by the context file.")
    }
}

/// Any other app that keeps skills in a folder: one line each once its folder
/// is known from its own documentation.
public struct FolderSkillTarget: SkillTarget {
    public let id: String
    public let displayName: String
    public let skillsRoot: URL

    public init(id: String, displayName: String, skillsRoot: URL) {
        self.id = id
        self.displayName = displayName
        self.skillsRoot = skillsRoot
    }
}
