import ContextDomain
import SwiftUI

/// Where a later card adds to Settings without editing the panel: a tab's
/// view, and settings that the panel reads, writes and undoes like its own.
/// A tab with no view here and no shown setting stays hidden (D36).
///
/// The per-job model rows (`models.<job>.model|thinking|maxTokens`) are the
/// first contribution: they are built here because they are one family.
@MainActor
enum SettingsContributions {
    typealias Value = SettingsPanelModel.Value

    /// How one contributed setting is read, written and told to the app.
    struct Binding {
        var title: String
        var get: (ContextSettings) -> Value
        var set: (inout ContextSettings, Value) -> Void
        /// Tells the live app after the store holds the new value.
        var relay: ((Value, SettingsPanelModel.Relayers) -> Void)?

        init(
            title: String,
            get: @escaping (ContextSettings) -> Value,
            set: @escaping (inout ContextSettings, Value) -> Void,
            relay: ((Value, SettingsPanelModel.Relayers) -> Void)? = nil
        ) {
            self.title = title
            self.get = get
            self.set = set
            self.relay = relay
        }
    }

    /// Settings other cards add, by id. Their ids are shown in find.
    static var bindings: [String: Binding] = [:]
    /// Tab views other cards add.
    static var tabViews: [SettingTab: (SettingsPanelModel) -> AnyView] = [:]

    static var shownIDs: Set<String> { Set(bindings.keys) }

    static func tabView(_ tab: SettingTab, _ model: SettingsPanelModel) -> AnyView? {
        tabViews[tab]?(model)
    }

    static func binding(for id: String) -> Binding? {
        if let own = bindings[id] { return own }
        return jobBinding(id)
    }

    // MARK: Per-job models

    static func jobID(_ job: String, _ field: String) -> String { "models.\(job).\(field)" }

    private static func jobBinding(_ id: String) -> Binding? {
        let parts = id.split(separator: ".").map(String.init)
        guard parts.count == 3, parts[0] == "models" else { return nil }
        let job = parts[1]
        switch parts[2] {
        case "model":
            return Binding(
                title: "Model for a job",
                get: { .text($0.models.jobs[job]?.model) },
                set: { settings, value in
                    guard case .text(let text) = value else { return }
                    var choice = settings.models.jobs[job] ?? ModelChoice()
                    choice.model = text.flatMap { $0.isEmpty ? nil : $0 }
                    settings.models.jobs[job] = choice
                }
            )
        case "thinking":
            return Binding(
                title: "Thinking for a job",
                get: { .text($0.models.jobs[job]?.thinking?.rawValue) },
                set: { settings, value in
                    guard case .text(let text) = value else { return }
                    var choice = settings.models.jobs[job] ?? ModelChoice()
                    choice.thinking = text.flatMap(Thinking.init(rawValue:))
                    settings.models.jobs[job] = choice
                }
            )
        case "maxTokens":
            return Binding(
                title: "Most a job may use",
                get: { .number($0.models.jobs[job]?.maxTokens.map(Double.init) ?? -1) },
                set: { settings, value in
                    guard case .number(let number) = value else { return }
                    var choice = settings.models.jobs[job] ?? ModelChoice()
                    choice.maxTokens = number < 0 || !number.isFinite
                        ? nil : Int(min(max(number.rounded(), 0), Double(UsageRules.tokenLimitCeiling)))
                    settings.models.jobs[job] = choice
                }
            )
        default:
            return nil
        }
    }
}
