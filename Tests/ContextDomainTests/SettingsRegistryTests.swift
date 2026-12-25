@testable import ContextDomain
import Foundation
import Testing

@Suite struct SettingsRegistryTests {
    @Test func everyIdIsUniqueAndMapsToARealField() {
        let ids = SettingsRegistry.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        // Both ways: no made-up ids, and no undescribed settings.
        #expect(Set(ids) == Set(ContextSettings.fieldIDs))
        #expect(ContextSettings.fieldIDs.count == ids.count)
    }

    /// A property left out of `fields` would never be saved.
    @Test func everyStoredPropertyIsListedAsAField() {
        func check<G: SettingsGroup>(_ group: G) {
            let stored = Mirror(reflecting: group).children.compactMap(\.label).filter { $0 != "leftovers" }
            #expect(Set(stored) == Set(G.fields.map(\.key)), "\(G.self)")
        }
        check(ContextSettings())
        check(GeneralSettings())
        check(WritingSettings())
        check(ModelsSettings())
        check(ModelChoice())
        check(UsageRules())
        check(RefreshSettings())
        check(RefreshChoice())
        check(AIsSettings())
        check(AIAccess())
    }

    @Test func everySettingIsExplained() {
        for info in SettingsRegistry.all {
            #expect(!info.title.isEmpty, "\(info.id)")
            #expect(!info.words.isEmpty, "\(info.id)")
            #expect(info.why.hasSuffix("."), "\(info.id)")
            #expect(info.why.filter { $0 == "." }.count == 1, "\(info.id) needs one sentence")
        }
    }

    @Test func limitsAccessAndPrivacyAreNeverChangeableByAnAI() throws {
        for info in SettingsRegistry.all where [.usage, .ais, .models, .refresh, .knowledge].contains(info.tab) {
            #expect(!info.aiMayChange, "\(info.id)")
        }
        for id in ["baseVaultPath", "clipboardHistory", "general.notesTaken", "writing.on", "writing.models",
                   "writing.askOthers", "writing.instructions", "writing.roomTokens", "writing.learnFrom",
                   "writing.neverFrom"] {
            #expect(try #require(SettingsRegistry.info(id)).aiMayChange == false, "\(id)")
        }
        #expect(SettingsRegistry.info("fontSize")?.aiMayChange == true)
    }

    @Test func whatAnAIMayDo() throws {
        func grant(_ ais: String, _ name: String? = "helper") throws -> AIGrant {
            try JSONDecoder().decode(AIsSettings.self, from: Data(ais.utf8)).grant(for: name)
        }
        #expect(try grant(#"{"known": {"helper": {"may": "writes"}}}"#) == AIGrant(level: .writes, savesRightAway: true))
        #expect(try grant(#"{"known": {"helper": {"may": "writes"}}, "trustedEditsSaveRightAway": false}"#) == AIGrant(level: .writes))
        #expect(try grant(#"{"known": {"helper": {"may": "writes"}}, "trustedEditsSaveRightAway": 7}"#) == AIGrant(level: .writes))
        #expect(try grant(#"{"known": {"helper": {"may": "suggests"}}}"#) == AIGrant(level: .suggests))
        for doubt in [#"{}"#, #"{"known": {"helper": {"may": "all"}}}"#, #"{"known": {"helper": {"may": "writes", "folders": []}}}"#, #"{"new": 1, "known": {"helper": {"may": "writes"}}}"#] {
            #expect(try grant(doubt) == AIGrant(level: .reads), "\(doubt)")
        }
        #expect(try grant(#"{"known": {"helper": {"may": "writes"}, "": {"may": "writes"}}}"#, nil) == AIGrant(level: .reads))
    }

    @Test func noFieldLooksLikeASecret() {
        for id in ContextSettings.fieldIDs.map({ $0.lowercased() }) {
            for word in ["apikey", "secret", "password", "credential"] { #expect(!id.contains(word)) }
        }
    }

    @Test func defaultsMatchTheScreens() {
        let settings = ContextSettings()
        #expect(!settings.general.vimMode)
        #expect(settings.general.notesTaken == .fillInUnder)
        #expect(settings.general.key(for: .nextModel) == "control+tab")
        #expect(settings.writing.askOthers == .whenPressed)
        #expect(settings.writing.waitMS == 700)
        #expect(settings.usage.atLimit == .pauseBackground)
        #expect(settings.ais.noAIEverSees == ["#private"])
        #expect(settings.ais.trustedEditsSaveRightAway)
        #expect(settings.ais.level(of: "someone-new") == .reads)
        #expect(settings.models.resolved("suggest")?.thinking == .instant)
        #expect(settings.models.resolved("no-such-job") == nil)
        #expect(settings.refresh.resolved("embed").when == .daily(hour: 23, weekdaysOnly: false))
        #expect(settings.refresh.resolved("any-note").skipIfEditedWithinMinutes == 60)
    }

    @Test func aChoiceOverridesOnlyItsOwnPart() {
        var models = ModelsSettings()
        models.jobs["livingNote"] = ModelChoice(fallback: "")
        #expect(models.resolved("livingNote")?.fallback == nil)
        #expect(models.resolved("livingNote")?.model == ModelsSettings.defaultJobs["livingNote"]?.model)
        var refresh = RefreshSettings()
        var choice = RefreshChoice()
        choice.paused = true
        refresh.jobs["voice"] = choice
        #expect(refresh.resolved("voice").paused)
        #expect(refresh.resolved("voice").when == .weekly(weekday: 1, hour: 21))
    }

    // MARK: - ⌘K

    @Test func typingDelayFindsWaitThisLongFirst() {
        #expect(SettingsRegistry.find("delay").first?.title == "Wait this long first")
        #expect(SettingsRegistry.find("  DELAY ").first?.id == "writing.waitMS")
        #expect(SettingsRegistry.find("del").first?.id == "writing.waitMS")
    }

    @Test func titlesOutrankWordsAndWordsOutrankIds() {
        #expect(SettingsRegistry.find("vault").first?.id == "baseVaultPath")
        #expect(SettingsRegistry.find("daily limit").first?.id == "usage.dailyLimit")
        #expect(SettingsRegistry.find("writing.waitMS").first?.id == "writing.waitMS")
        #expect(SettingsRegistry.find("its told").first?.id == "writing.instructions")
        #expect(SettingsRegistry.find("what it’s told").first?.id == "writing.instructions")
    }

    @Test func everySettingIsFoundByItsTitleAndItsId() {
        for info in SettingsRegistry.all {
            #expect(SettingsRegistry.find(info.title).first?.id == info.id, "\(info.title)")
            #expect(SettingsRegistry.find(info.id).contains { $0.id == info.id }, "\(info.id)")
        }
    }

    @Test func nothingTypedOrNothingMatchingFindsNothing() {
        #expect(SettingsRegistry.find("").isEmpty)
        #expect(SettingsRegistry.find(" ⌘, ").isEmpty)
        #expect(SettingsRegistry.find("delay zebra").isEmpty)
    }
}
