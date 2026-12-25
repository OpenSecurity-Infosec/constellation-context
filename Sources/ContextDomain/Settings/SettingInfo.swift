import Foundation

/// The tabs of the settings panel, in order.
public enum SettingTab: String, Codable, CaseIterable, Sendable {
    case general, writing, models, knowledge, refresh, usage, ais
}

/// One setting, described once for the panel, ⌘K and MCP.
public struct SettingInfo: Sendable, Identifiable, Equatable {
    /// Where the value lives in `settings.json`, such as `writing.waitMS`.
    public var id: String
    public var tab: SettingTab
    /// Plain words, as the panel shows it.
    public var title: String
    /// Extra words ⌘K should match.
    public var words: [String]
    /// One sentence that justifies the setting, for reviewers.
    public var why: String
    /// False for limits, access and privacy, and for anything that decides
    /// what text leaves the page or where it goes.
    public var aiMayChange: Bool
}
