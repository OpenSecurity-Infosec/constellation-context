import ContextAI
import ContextDomain
@testable import ContextApp
import Testing

/// Card H2: the model for a job, from made-up settings values only.
@Suite struct AIDoorTests {
    @Test func everyJobHasADefaultModel() {
        for job in ModelJob.allCases {
            #expect(ModelsSettings.defaultJobs[job.rawValue] != nil, "no default for \(job.rawValue)")
        }
    }

    @Test func aJobUsesItsOwnModelThinkingAndFallback() {
        let settings = ContextSettings()
        let (config, fallback) = AIConfig.jobConfig(for: .livingNote, settings: settings)
        #expect(config.model == "claude-sonnet-5-6")
        #expect(config.reasoningEffort == "low")
        #expect(fallback == "claude-opus-5-6")
        let suggest = AIConfig.jobConfig(for: .suggest, settings: settings)
        #expect(suggest.config.model == "muse-ember-1.1")
        #expect(suggest.config.reasoningEffort == nil)
    }

    @Test func aChoiceMadeInSettingsIsUsed() {
        var settings = ContextSettings()
        settings.models.jobs["ask"] = ModelChoice(model: "my-model", thinking: .high, fallback: "")
        let (config, fallback) = AIConfig.jobConfig(for: .ask, settings: settings)
        #expect(config.model == "my-model")
        #expect(config.reasoningEffort == "high")
        #expect(fallback == nil)
    }

    @Test func aModelTypedInSettingsWinsForEveryJob() {
        var settings = ContextSettings()
        settings.aiModel = "typed-model"
        let (config, fallback) = AIConfig.jobConfig(for: .livingNote, settings: settings)
        #expect(config.model == "typed-model")
        #expect(fallback == nil)
        #expect(config.reasoningEffort == nil)
    }

    @Test func aCustomEndpointKeepsTheOldSingleModel() {
        var settings = ContextSettings()
        settings.aiBaseURL = "https://example.test/v1"
        let (config, fallback) = AIConfig.jobConfig(for: .ask, settings: settings)
        #expect(config.baseURL.host == "example.test")
        #expect(config.model == ModelConfig.defaultModel)
        #expect(fallback == nil)
        #expect(config.reasoningEffort == nil)
    }

    @Test func aCustomEndpointWithAJobSetByHandKeepsThatThinking() {
        var settings = ContextSettings()
        settings.aiBaseURL = "https://example.test/v1"
        settings.models.jobs["ask"] = ModelChoice(model: "my-model", thinking: .high, fallback: "")
        let (config, _) = AIConfig.jobConfig(for: .ask, settings: settings)
        #expect(config.model == "my-model")
        #expect(config.reasoningEffort == "high")
    }

    /// The writer's model is saved under Writing, not with its job.
    @Test func aCustomEndpointGetsTheWritersThinkingOnlyWhenItWasChosen() {
        var settings = ContextSettings()
        settings.aiBaseURL = "https://example.test/v1"
        #expect(AIConfig.jobConfig(for: .suggest, settings: settings).config.reasoningEffort == nil)
        settings.models.jobs["suggest"] = ModelChoice(thinking: .high)
        let (config, fallback) = AIConfig.jobConfig(for: .suggest, settings: settings)
        #expect(config.reasoningEffort == "high" && config.baseURL.host == "example.test")
        #expect(fallback == nil)
        settings.aiModel = "typed-model"
        #expect(AIConfig.jobConfig(for: .suggest, settings: settings).config.reasoningEffort == nil)
    }
}
