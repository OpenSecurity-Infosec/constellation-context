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

    static var client: ModelClient {
        ModelClient(config: model, apiKey: KeychainSecretStore().secret(for: keyAccount))
    }
}

/// Endpoint, model and API key rows. Endpoint and model save at once through
/// the panel model; the key stays in the Keychain, saved on Return.
struct AISettingsRow: View {
    var model: SettingsPanelModel
    private let loadKey: () -> String?
    private let storeKey: (String) throws -> Void

    @State private var baseURL: String
    @State private var modelName: String
    @State private var key = ""
    @State private var hasKey: Bool
    @State private var status: String?

    init(
        model: SettingsPanelModel,
        loadKey: (() -> String?)? = nil,
        storeKey: ((String) throws -> Void)? = nil
    ) {
        let effectiveLoadKey: () -> String? = loadKey ?? { KeychainSecretStore().secret(for: AIConfig.keyAccount) }
        self.model = model
        self.loadKey = effectiveLoadKey
        self.storeKey = storeKey ?? { try KeychainSecretStore().setSecret($0, for: AIConfig.keyAccount) }
        _baseURL = State(initialValue: model.settings.aiBaseURL ?? ModelConfig.defaultBaseURL)
        _modelName = State(initialValue: model.settings.aiModel ?? ModelConfig.defaultModel)
        _hasKey = State(initialValue: effectiveLoadKey() != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            highlighted("aiBaseURL") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Where models are reached")
                    TextField("Endpoint", text: $baseURL)
                        .onSubmit { model.setAIBaseURL(baseURL) }
                        .accessibilityIdentifier("settings.ai.endpoint")
                        .accessibilityLabel("Endpoint URL")
                }
            }
            highlighted("aiModel") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Model for AI actions")
                    TextField("Model", text: $modelName)
                        .onSubmit { model.setAIModel(modelName) }
                        .accessibilityIdentifier("settings.ai.model")
                        .accessibilityLabel("Model name")
                }
            }
            HStack {
                SecureField(hasKey ? "API key saved in Keychain" : "API key", text: $key)
                    .onSubmit(saveKey)
                    .accessibilityIdentifier("settings.ai.key")
                    .accessibilityLabel("API key, saved in the Keychain")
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
        .onChange(of: model.settings.aiBaseURL) { _, value in
            let effective = value ?? ModelConfig.defaultBaseURL
            if effective != baseURL { baseURL = effective }
        }
        .onChange(of: model.settings.aiModel) { _, value in
            let effective = value ?? ModelConfig.defaultModel
            if effective != modelName { modelName = effective }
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
        if let url = provider.baseURL { baseURL = url }
        model.setAIBaseURL(baseURL)
        model.setAIModel(modelName)
        key = apiKey
        saveKey()
        status = "Using opencode's CXN router endpoint and key."
    }

    private func test() {
        model.setAIBaseURL(baseURL)
        model.setAIModel(modelName)
        status = "Testing \(AIConfig.model.model)…"
        Task {
            do {
                _ = try await AIConfig.client.complete(job: .ask, system: "Reply with the single word: ok", user: "ping", timeout: 30)
                status = "\(AIConfig.model.model) answered."
            } catch let error as ModelError {
                status = error.message
            } catch {
                status = "The test request failed."
            }
        }
    }
}
