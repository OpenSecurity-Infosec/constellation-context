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
    static var tabViews: [SettingTab: (SettingsPanelModel) -> AnyView] = [.refresh: { AnyView(RefreshTabView(model: $0)) }]

    static var shownIDs: Set<String> { Set(bindings.keys) }

    static func tabView(_ tab: SettingTab, _ model: SettingsPanelModel) -> AnyView? {
        tabViews[tab]?(model)
    }

    static func binding(for id: String) -> Binding? {
        if let own = bindings[id] { return own }
        return writingBinding(id) ?? jobBinding(id) ?? refreshBinding(id)
    }

    // MARK: Writing

    /// The Writing tab's settings. The open pages hear of every change through
    /// `Relayers.writerChanged`, so these need no relay of their own.
    private static func writingBinding(_ id: String) -> Binding? {
        func bool(_ path: WritableKeyPath<WritingSettings, Bool>) -> Binding {
            made({ .bool($0[keyPath: path]) }, { if case .bool(let v) = $1 { $0[keyPath: path] = v } })
        }
        func number(_ path: WritableKeyPath<WritingSettings, Int>) -> Binding {
            made({ .number(Double($0[keyPath: path])) }, {
                if case .number(let v) = $1, v.isFinite { $0[keyPath: path] = Int(min(max(v.rounded(), 0), 60_000)) }
            })
        }
        func choice<C: RawRepresentable<String>>(_ path: WritableKeyPath<WritingSettings, C>) -> Binding {
            made({ .text($0[keyPath: path].rawValue) }, {
                if case .text(let v) = $1, let value = v.flatMap(C.init(rawValue:)) { $0[keyPath: path] = value }
            })
        }
        // One tag on each line.
        func lines(_ path: WritableKeyPath<WritingSettings, [String]>) -> Binding {
            made({ .text($0[keyPath: path].joined(separator: "\n")) }, {
                if case .text(let v) = $1 { $0[keyPath: path] = (v ?? "").split(separator: "\n").map(String.init) }
            })
        }
        func made(_ get: @escaping (WritingSettings) -> Value, _ set: @escaping (inout WritingSettings, Value) -> Void) -> Binding {
            Binding(title: SettingsRegistry.info(id)?.title ?? id, get: { get($0.writing) }, set: { set(&$0.writing, $1) })
        }
        return switch id {
        case "writing.on": bool(\.on)
        case "writing.atSentenceEnd": bool(\.atSentenceEnd)
        case "writing.midSentence": bool(\.midSentence)
        case "writing.onEmptyLine": bool(\.onEmptyLine)
        case "writing.onlyWhenAsked": bool(\.onlyWhenAsked)
        case "writing.waitMS": number(\.waitMS)
        case "writing.quietAfterPasses": number(\.quietAfterPasses)
        case "writing.length": choice(\.length)
        case "writing.askOthers": choice(\.askOthers)
        // One name on each line.
        case "writing.models":
            made({ .text($0.models.joined(separator: "\n")) }, {
                if case .text(let v) = $1 { $0.models = (v ?? "").split(separator: "\n").map(String.init) }
            })
        case "writing.roomTokens": number(\.roomTokens)
        case "writing.learnFrom": lines(\.learnFrom)
        case "writing.neverFrom": lines(\.neverFrom)
        case "writing.instructions":
            made({ .text(WriterSettingsMap.told($0)) }, { if case .text(let v) = $1 { ($0.instructions, $0.toldInFull) = (v, v != nil) } })
        default: nil
        }
    }

    // MARK: Refresh

    static func refreshID(_ job: String, _ field: String) -> String { "refresh.\(job).\(field)" }

    /// `refresh.<job>.<field>`, for any job. What wakes the jobs hears of it.
    private static func refreshBinding(_ id: String) -> Binding? {
        let parts = id.split(separator: ".").map(String.init)
        guard parts.count == 3, parts[0] == "refresh" else { return nil }
        let job = parts[1]
        func made(_ title: String, _ get: @escaping (ResolvedRefresh) -> Value, _ set: @escaping (inout RefreshChoice, Value) -> Void) -> Binding {
            Binding(title: title, get: { get($0.refresh.resolved(job)) }, set: { settings, value in
                var choice = settings.refresh.jobs[job] ?? RefreshChoice()
                set(&choice, value)
                settings.refresh.jobs[job] = choice
            }, relay: { _, _ in RefreshCenter.current?.wake() })
        }
        func bool(_ title: String, _ get: @escaping (ResolvedRefresh) -> Bool, _ path: WritableKeyPath<RefreshChoice, Bool?>) -> Binding {
            made(title, { .bool(get($0)) }, { if case .bool(let v) = $1 { $0[keyPath: path] = v } })
        }
        func number(_ title: String, _ get: @escaping (ResolvedRefresh) -> Int, _ path: WritableKeyPath<RefreshChoice, Int?>) -> Binding {
            made(title, { .number(Double(get($0))) }, { if case .number(let v) = $1 { $0[keyPath: path] = SettingsPanelModel.clampedTokenLimit(double: v) } })
        }
        return switch parts[2] {
        case "paused": bool("Pause a refresh", \.paused, \.paused)
        case "onlyIfChanged": bool("Only if something changed", \.onlyIfChanged, \.onlyIfChanged)
        case "onlyOnPower": bool("Only when plugged in", \.onlyOnPower, \.onlyOnPower)
        case "skipIfEditedWithinMinutes": number("Not right after an edit", \.skipIfEditedWithinMinutes, \.skipIfEditedWithinMinutes)
        case "oldAfterHours": number("Mark it old after", \.oldAfterHours, \.oldAfterHours)
        case "maxTokens": number("Most a refresh may use", \.maxTokens, \.maxTokens)
        // As it is saved, in one line of JSON.
        case "when":
            made("When it refreshes", { .text(RefreshWords.code($0.when)) }, { if case .text(let v) = $1, let when = v.flatMap(RefreshWords.when) { $0.when = when } })
        default: nil
        }
    }

    // MARK: Per-job models

    /// The writer's job. Its model is the first of `writing.models`, which is
    /// what the writer asks first; its thinking is saved like any job's.
    static let suggestJob = "suggest"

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
