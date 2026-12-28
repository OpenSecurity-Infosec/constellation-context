import ContextAI
import ContextDomain
import ContextVault
import SwiftUI

/// Where AI settings live: endpoint and model in settings.json, the key
/// in the Keychain.
enum AIConfig {
    static let keyAccount = "ai.apiKey"

    static var model: ModelConfig {
        let s = ContextSettings.shared
        let base = s.aiBaseURL.flatMap(URL.init(string:)) ?? ModelConfig.standard.baseURL
        let model = s.aiModel.flatMap { $0.isEmpty ? nil : $0 } ?? ModelConfig.defaultModel
        return ModelConfig(baseURL: base, model: model)
    }

    /// The model, thinking level and fallback for one job, from the
    /// given settings. Order of winning: a model typed in Settings → AI
    /// pins every job to it (and drops the fallback); a custom endpoint
    /// without a typed model keeps the old single default, because the
    /// per-job names belong to the router, unless that job was set by
    /// hand; otherwise the job's own choice, then its default. The writer's
    /// models are kept under Writing and it puts them in itself, so for its
    /// job the thinking level chosen on the Models tab is what is set by hand.
    static func jobConfig(for job: ModelJob, settings s: ContextSettings) -> (config: ModelConfig, fallback: String?) {
        let customModel = s.aiModel.flatMap { $0.isEmpty ? nil : $0 }
        let customBase = s.aiBaseURL.flatMap(URL.init(string:))
        var config = ModelConfig(baseURL: customBase ?? ModelConfig.standard.baseURL, model: customModel ?? ModelConfig.defaultModel)
        guard let resolved = s.models.resolved(job.rawValue) else { return (config, nil) }
        // A typed model or a custom endpoint's single default sends no
        // thinking field: a plain OpenAI-compatible server may reject it.
        if customModel != nil { return (config, nil) }
        if customBase != nil, s.models.jobs[job.rawValue]?.model == nil {
            if job == .suggest, resolved.thinking != .instant { config.reasoningEffort = resolved.thinking.rawValue }
            return (config, nil)
        }
        if resolved.thinking != .instant { config.reasoningEffort = resolved.thinking.rawValue }
        config.model = resolved.model
        return (config, resolved.fallback)
    }

    /// A client for one job, using that job's model and thinking level.
    static func client(for job: ModelJob) -> ModelClient {
        let (config, fallback) = jobConfig(for: job, settings: ContextSettings.shared)
        return makeClient(config: config, fallback: fallback)
    }

    static var client: ModelClient { makeClient(config: model, fallback: nil) }

    /// The one place the app builds a `ModelClient`.
    private static func makeClient(config: ModelConfig, fallback: String?) -> ModelClient {
        // Hand the meter the current usage rules as a value (on the
        // thread that made this client -- the main thread for AI
        // actions), so a limit changed in Settings applies to the
        // next call without the meter reading shared settings.
        UsageMetering.refreshRules()
        return ModelClient(
            config: config,
            apiKey: KeychainSecretStore().secret(for: keyAccount),
            usageSink: UsageMetering.sink,
            gate: UsageMetering.gate,
            fallbackModel: fallback
        )
    }
}

/// Endpoint, model and API key rows. Endpoint and model commit through the
/// panel model on Return, on losing focus, and when the window closes; a
/// value that is not an http(s) URL is refused with one plain line. The key
/// stays in the Keychain, with a Save button only while something is typed.
struct AISettingsRow: View {
    @Bindable var model: SettingsPanelModel
    private let loadKey: () -> String?
    private let storeKey: (String) throws -> Void

    @State private var key = ""
    @State private var hasKey: Bool
    @State private var status: String?
    @FocusState private var focused: Field?

    private enum Field { case endpoint, model, key }

    init(
        model: SettingsPanelModel,
        loadKey: (() -> String?)? = nil,
        storeKey: ((String) throws -> Void)? = nil
    ) {
        self.model = model
        let effectiveLoadKey: () -> String? = loadKey ?? { KeychainSecretStore().secret(for: AIConfig.keyAccount) }
        self.loadKey = effectiveLoadKey
        self.storeKey = storeKey ?? { try KeychainSecretStore().setSecret($0, for: AIConfig.keyAccount) }
        _hasKey = State(initialValue: effectiveLoadKey() != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Constellation Router · \(hostLabel)")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)

            highlighted("aiBaseURL") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(SettingsPanelModel.title(for: "aiBaseURL"))
                        .font(.system(size: 16))
                    TextField("Endpoint", text: $model.endpointText)
                        .focused($focused, equals: .endpoint)
                        .onSubmit { model.setAIBaseURL(model.endpointText) }
                        .accessibilityIdentifier("settings.ai.endpoint")
                        .accessibilityLabel("Endpoint URL")
                    if let endpointError = model.endpointError {
                        Text(endpointError)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            highlighted("aiModel") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(SettingsPanelModel.title(for: "aiModel"))
                        .font(.system(size: 16))
                    TextField("Model", text: $model.modelNameText)
                        .focused($focused, equals: .model)
                        .onSubmit { model.setAIModel(model.modelNameText) }
                        .accessibilityIdentifier("settings.ai.model")
                        .accessibilityLabel("Model name")
                }
            }
            HStack {
                SecureField(hasKey ? "API key saved in Keychain" : "API key", text: $key)
                    .focused($focused, equals: .key)
                    .onSubmit(saveKey)
                    .accessibilityIdentifier("settings.ai.key")
                    .accessibilityLabel("API key, saved in the Keychain")
                if !key.isEmpty {
                    Button("Save") { saveKey() }
                        .accessibilityIdentifier("settings.ai.key.save")
                        .accessibilityLabel("Save the API key in the Keychain")
                }
            }
            HStack {
                Button("Use opencode's CXN key") { importOpencode() }
                    .accessibilityIdentifier("settings.ai.importOpencode")
                    .accessibilityLabel("Use opencode's CXN key")
                Button("Test") { test() }
                    .accessibilityIdentifier("settings.ai.test")
                    .accessibilityLabel("Test the model")
                Spacer()
            }
            .font(.caption)
            Text(status ?? "AI actions send the current note to \(hostLabel). Nothing is sent until you run one.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: focused) { _, newValue in
            if newValue != .endpoint { model.setAIBaseURL(model.endpointText) }
            if newValue != .model { model.setAIModel(model.modelNameText) }
        }
    }

    private var hostLabel: String {
        let base = model.settings.aiBaseURL.flatMap(URL.init(string:)) ?? ModelConfig.standard.baseURL
        return base.host ?? base.absoluteString
    }

    private func highlighted<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, model.highlightedID == id ? 8 : 0)
            .padding(.vertical, model.highlightedID == id ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.ctxAccent.opacity(model.highlightedID == id ? 0.18 : 0))
            )
    }

    private func saveKey() {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try storeKey(trimmed)
            key = ""
            hasKey = true
            status = "Key saved in the Keychain."
        } catch {
            status = "Couldn't save the key to the Keychain."
        }
    }

    private func importOpencode() {
        guard let provider = OpencodeConfig.provider(), let apiKey = provider.apiKey, !apiKey.isEmpty else {
            status = "No cxn-router key found in ~/.config/opencode/opencode.json."
            return
        }
        if let url = provider.baseURL { model.endpointText = url }
        model.commitAIFields()
        key = apiKey
        saveKey()
        status = "Using opencode's CXN router endpoint and key."
    }

    private func test() {
        model.commitAIFields()
        status = "Testing \(AIConfig.model.model)…"
        Task {
            do {
                _ = try await AIConfig.client(for: .ask).complete(job: .ask, system: "Reply with the single word: ok", user: "ping", timeout: 30)
                status = "\(AIConfig.model.model) answered."
            } catch let error as ModelError {
                status = error.message
            } catch {
                status = "The test request failed."
            }
        }
    }
}
