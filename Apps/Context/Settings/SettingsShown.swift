import ContextDomain

/// The settings the app really acts on today (D36: never show a switch that
/// does nothing). Later cards add one id here, or register it in
/// `SettingsContributions`, when their feature lands.
@MainActor
enum SettingsShown {
    static let base: Set<String> = [
        "general.vimMode",
        "general.theme",
        "general.keys",
        "hotKeyCode",
        "fontSize",
        "showMenuBarExtra",
        "baseVaultPath",
        "clipboardHistory",
        "writing.on",
        "writing.atSentenceEnd",
        "writing.midSentence",
        "writing.onEmptyLine",
        "writing.onlyWhenAsked",
        "writing.waitMS",
        "writing.quietAfterPasses",
        "writing.length",
        "writing.models",
        "writing.askOthers",
        "writing.instructions",
        "writing.roomTokens",
        "writing.learnFrom",
        "writing.neverFrom",
        "aiModel",
        "aiBaseURL",
        "models.jobs",
        "refresh.jobs",
        "usage.dailyLimit",
        "usage.askOver",
        "usage.atLimit",
        "usage.paused",
        "ais.known",
        "ais.trustedEditsSaveRightAway",
        "ais.noAIEverSees",
    ]

    /// Everything shown: the base and what cards contributed.
    static var ids: Set<String> { base.union(SettingsContributions.shownIDs) }

    /// Linked vaults live outside `ContextSettings`, so they are a custom
    /// section on Knowledge rather than a registry row. `SettingInfo`'s
    /// initializer is internal to ContextDomain, so this section carries
    /// its own title and find words instead of a registry entry.
    static let linkedVaultsID = "linkedVaults"
    static let linkedVaultsTitle = "Linked vaults"
    static let linkedVaultsWords = ["vault", "obsidian", "anytype", "linked", "sources"]
    static let customIDs: Set<String> = [linkedVaultsID]
}
