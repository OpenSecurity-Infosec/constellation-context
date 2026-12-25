import AppKit
import ContextAI
import ContextDomain
import Foundation
import Observation

/// The one place the panel reads and changes settings. The real store
/// works on `ContextSettings.shared` and changes a single field at a time,
/// so a value saved elsewhere since the panel opened is never overwritten.
@MainActor
protocol SettingsStore {
    func get() -> ContextSettings
    func update(_ mutate: (inout ContextSettings) -> Void)
    func write()
}

/// The live store: `ContextSettings.shared` is the single source of truth.
@MainActor
final class SharedSettingsStore: SettingsStore {
    func get() -> ContextSettings { ContextSettings.shared }

    func update(_ mutate: (inout ContextSettings) -> Void) {
        var current = ContextSettings.shared
        mutate(&current)
        ContextSettings.shared = current
    }

    func write() { ContextSettings.shared.save() }
}

/// A store kept in a box, for callers that still hand over a value and a
/// save closure. `write` passes the box's current value to the closure.
@MainActor
final class BoxSettingsStore: SettingsStore {
    var value: ContextSettings
    private let onWrite: (ContextSettings) -> Void

    init(value: ContextSettings, onWrite: @escaping (ContextSettings) -> Void) {
        self.value = value
        self.onWrite = onWrite
    }

    func get() -> ContextSettings { value }
    func update(_ mutate: (inout ContextSettings) -> Void) { mutate(&value) }
    func write() { onWrite(value) }
}

/// The settings panel's logic, apart from its views. Given a store, so
/// tests never touch the real settings file. Every change updates the
/// store first, then fires the live-app relayers (which read the store),
/// then writes the file.
@MainActor
@Observable
final class SettingsPanelModel {
    enum Value: Equatable {
        case bool(Bool)
        case number(Double)
        case text(String?)
    }

    /// Live-app relays, called after the store holds the new value.
    struct Relayers {
        var dockChanged: () -> Void = { PlacementRelayer.dockChanged() }
        var menuBarChanged: () -> Void = { PlacementRelayer.menuBarChanged() }
        var pinChanged: (Bool) -> Void = { PinRelayer.pinOnTop = $0 }
        var lookChanged: () -> Void = { ThemeRelayer.lookChanged() }
        var clipboardChanged: () -> Void = { ClipboardRelayer.changed() }
        var vaultChanged: (URL) -> Void = { VaultRelayer.baseVaultChanged($0) }
        var vimChanged: @MainActor (Bool) -> Void = { VimSwitch.isOn = $0 }
        /// Hands the new usage rules to the meter as a value, so the
        /// meter never reads the shared settings off the main actor.
        var usageChanged: () -> Void = { UsageMetering.refreshRules() }
    }

    /// What the panel shows. A cache of the store, refreshed on every
    /// change and whenever the panel comes to the front.
    var settings: ContextSettings
    var selectedTab: SettingTab = .general
    var query = ""
    var highlightedID: String?
    /// Text typed into the endpoint and model fields, committed on Return,
    /// on losing focus, and when the window closes.
    var endpointText: String
    var modelNameText: String
    /// One plain line when a typed endpoint is refused.
    var endpointError: String?
    /// N1 does not expose whether the saved file could be read; pass true
    /// here once it does, and General shows one quiet line about it.
    let settingsFileUnreadable: Bool

    @ObservationIgnored let store: any SettingsStore
    /// The panel's one undo manager, handed to the window by its delegate.
    /// Text fields being edited keep their own typing undo.
    @ObservationIgnored let undoManager: UndoManager

    private let relayers: Relayers
    private var sliderStart: (id: String, before: Value)?

    init(
        store: any SettingsStore,
        relayers: Relayers = Relayers(),
        undoManager: UndoManager = UndoManager(),
        settingsFileUnreadable: Bool = false
    ) {
        self.store = store
        self.relayers = relayers
        self.undoManager = undoManager
        self.settingsFileUnreadable = settingsFileUnreadable
        let current = store.get()
        settings = current
        endpointText = Self.effectiveEndpoint(current)
        modelNameText = Self.effectiveModel(current)
    }

    /// Compatibility: a settings value plus a save closure, kept in a box.
    convenience init(
        settings: ContextSettings,
        save: @escaping @MainActor (ContextSettings) -> Void,
        relayers: Relayers = Relayers(),
        settingsFileUnreadable: Bool = false
    ) {
        self.init(
            store: BoxSettingsStore(value: settings, onWrite: save),
            relayers: relayers,
            settingsFileUnreadable: settingsFileUnreadable
        )
    }

    var canUndo: Bool { undoManager.canUndo }
    var canRedo: Bool { undoManager.canRedo }

    static func title(for id: String) -> String {
        SettingsRegistry.info(id)?.title ?? id
    }

    static func effectiveEndpoint(_ settings: ContextSettings) -> String {
        settings.aiBaseURL ?? ModelConfig.defaultBaseURL
    }

    static func effectiveModel(_ settings: ContextSettings) -> String {
        settings.aiModel ?? ModelConfig.defaultModel
    }

    /// Re-reads the store, for when the panel comes to the front after a
    /// value was saved elsewhere (the Inspector, a vault switch).
    func refreshFromStore() {
        settings = store.get()
        endpointText = Self.effectiveEndpoint(settings)
        modelNameText = Self.effectiveModel(settings)
        endpointError = nil
    }

    // MARK: - Tabs and find

    /// Tabs with at least one shown setting.
    var visibleTabs: [SettingTab] {
        SettingTab.allCases.filter { tab in
            shownInfos.contains { $0.tab == tab }
                || (tab == .knowledge && SettingsShown.customIDs.contains(SettingsShown.linkedVaultsID))
        }
    }

    var shownInfos: [SettingInfo] {
        SettingsRegistry.all.filter { SettingsShown.ids.contains($0.id) }
    }

    /// Registry matches filtered to shown ids. The linked-vaults section
    /// is reported separately by `matchesLinkedVaultsFind`.
    var results: [SettingInfo] {
        SettingsRegistry.find(query).filter { SettingsShown.ids.contains($0.id) }
    }

    var matchesLinkedVaultsFind: Bool {
        let typed = query.lowercased().split(separator: " ").map(String.init)
        guard !typed.isEmpty else { return false }
        let words = [SettingsShown.linkedVaultsTitle.lowercased()] + SettingsShown.linkedVaultsWords
        return typed.allSatisfy { word in words.contains { $0.hasPrefix(word) || $0.contains(word) } }
    }

    /// Goes to the tab holding `id` and marks it. False when it is not shown.
    @discardableResult
    func reveal(_ id: String) -> Bool {
        let tab: SettingTab?
        if id == SettingsShown.linkedVaultsID {
            tab = .knowledge
        } else if SettingsShown.ids.contains(id) {
            tab = SettingsRegistry.info(id)?.tab
        } else {
            tab = nil
        }
        guard let tab else { return false }
        selectedTab = tab
        highlightedID = id
        query = ""
        return true
    }

    // MARK: - Changes

    func setBool(_ id: String, _ value: Bool) { commit(id, .bool(value)) }

    func setNumber(_ id: String, _ value: Double) { commit(id, .number(value)) }

    func setText(_ id: String, _ value: String?) { commit(id, .text(value)) }

    // MARK: - Usage limits

    /// One step of the daily-limit line: 10,000 tokens. 0 is "No limit".
    static let dailyLimitStep = 10_000

    func setDailyLimit(_ tokens: Int) {
        commit("usage.dailyLimit", .number(Double(Self.snappedDailyLimit(tokens))))
    }

    /// The largest daily limit or ask-before value the panel holds:
    /// both clamp into `0...1,000,000,000` when typed, dragged or
    /// loaded, so no arithmetic downstream can overflow on them.
    static let tokenLimitCeiling = UsageRules.tokenLimitCeiling

    /// Any token limit clamped into range, safe for `Int.max` and
    /// negatives alike (the clamp happens before any arithmetic).
    static func clampedTokenLimit(_ tokens: Int) -> Int {
        min(max(tokens, 0), tokenLimitCeiling)
    }

    /// A slider/typed double clamped into range before it ever
    /// becomes an `Int` (`Int(9.3e18)` would trap).
    static func clampedTokenLimit(double value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value.rounded(), 0), Double(tokenLimitCeiling)))
    }

    func adjustDailyLimit(bySteps steps: Int) {
        // Double arithmetic, clamped after: `limit + steps * step`
        // in `Int` could overflow for an extreme step count.
        let moved = Double(Self.clampedTokenLimit(settings.usage.dailyLimit))
            + Double(steps) * Double(Self.dailyLimitStep)
        setDailyLimit(Self.clampedTokenLimit(double: moved))
    }

    static func snappedDailyLimit(_ tokens: Int) -> Int {
        let clamped = clampedTokenLimit(tokens)
        return Int((Double(clamped) / Double(dailyLimitStep)).rounded()) * dailyLimitStep
    }

    /// 0 is "Never ask".
    func setAskOver(_ tokens: Int) {
        commit("usage.askOver", .number(Double(Self.clampedTokenLimit(tokens))))
    }

    func setAtLimit(_ choice: AtLimit) {
        commit("usage.atLimit", .text(choice.rawValue))
    }

    func setPaused(_ paused: Bool) {
        commit("usage.paused", .bool(paused))
    }

    func setAIModel(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        commit("aiModel", .text(trimmed == ModelConfig.defaultModel || trimmed.isEmpty ? nil : trimmed))
    }

    /// An endpoint that is not an http(s) URL is refused: the saved value
    /// stays, the field goes back to it, and one plain line says so.
    func setAIBaseURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == ModelConfig.defaultBaseURL {
            endpointError = nil
            commit("aiBaseURL", .text(nil))
            return
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else {
            endpointError = "That isn't an http(s) address, so the saved endpoint stays."
            endpointText = Self.effectiveEndpoint(store.get())
            return
        }
        endpointError = nil
        commit("aiBaseURL", .text(trimmed))
    }

    /// Commits both AI fields, for focus loss and window close.
    func commitAIFields() {
        setAIBaseURL(endpointText)
        setAIModel(modelNameText)
    }

    /// One slider drag is one undo step. Updates reach the store and the
    /// relayers on every step; the file is written once, when it ends.
    func beginSlider(_ id: String) {
        sliderStart = (id, currentValue(store.get(), id))
    }

    func updateSlider(_ id: String, _ value: Double) {
        applyValue(id, .number(value), write: false)
    }

    func endSlider(_ id: String) {
        guard let start = sliderStart, start.id == id else { return }
        sliderStart = nil
        let after = currentValue(store.get(), id)
        guard after != start.before else { return }
        store.write()
        registerUndo(id: id, before: start.before, after: after)
    }

    /// The vault folder moves the live store; not undoable. The change
    /// handler (`VaultRelayer`) saves the file itself.
    func setBaseVault(_ url: URL) {
        store.update { $0.baseVaultPath = url.path }
        settings = store.get()
        relayers.vaultChanged(url)
    }

    // MARK: - Applying values

    private func commit(_ id: String, _ value: Value) {
        let before = currentValue(store.get(), id)
        guard before != value else { return }
        applyValue(id, value, write: true)
        registerUndo(id: id, before: before, after: value)
    }

    /// Store first, then the relayers that read it, then the file.
    private func applyValue(_ id: String, _ value: Value, write: Bool) {
        store.update { current in
            switch (id, value) {
            case ("general.vimMode", .bool(let v)): current.general.vimMode = v
            case ("fontSize", .number(let v)): current.fontSize = CGFloat(v)
            case ("pinOnTop", .bool(let v)): current.pinOnTop = v
            case ("showMenuBarExtra", .bool(let v)): current.showMenuBarExtra = v
            case ("showInDock", .bool(let v)): current.showInDock = v
            case ("clipboardHistory", .bool(let v)): current.clipboardHistory = v
            case ("baseVaultPath", .text(let v)): current.baseVaultPath = v
            case ("aiModel", .text(let v)): current.aiModel = v
            case ("aiBaseURL", .text(let v)): current.aiBaseURL = v
            case ("usage.dailyLimit", .number(let v)): current.usage.dailyLimit = Self.clampedTokenLimit(double: v)
            case ("usage.askOver", .number(let v)): current.usage.askOver = Self.clampedTokenLimit(double: v)
            case ("usage.atLimit", .text(let v)): current.usage.atLimit = v.flatMap(AtLimit.init(rawValue:)) ?? .pauseBackground
            case ("usage.paused", .bool(let v)): current.usage.paused = v
            default: break
            }
        }
        settings = store.get()
        if id == "aiBaseURL" { endpointText = Self.effectiveEndpoint(settings) }
        if id == "aiModel" { modelNameText = Self.effectiveModel(settings) }
        relay(id, value)
        if write { store.write() }
    }

    private func relay(_ id: String, _ value: Value) {
        if id.hasPrefix("usage.") {
            relayers.usageChanged()
            return
        }
        switch (id, value) {
        case ("general.vimMode", .bool(let v)): relayers.vimChanged(v)
        case ("fontSize", .number): relayers.lookChanged()
        case ("pinOnTop", .bool(let v)): relayers.pinChanged(v)
        case ("showMenuBarExtra", .bool): relayers.menuBarChanged()
        case ("showInDock", .bool): relayers.dockChanged()
        case ("clipboardHistory", .bool): relayers.clipboardChanged()
        default: break
        }
    }

    private func currentValue(_ settings: ContextSettings, _ id: String) -> Value {
        switch id {
        case "general.vimMode": .bool(settings.general.vimMode)
        case "fontSize": .number(Double(settings.fontSize))
        case "pinOnTop": .bool(settings.pinOnTop)
        case "showMenuBarExtra": .bool(settings.showMenuBarExtra)
        case "showInDock": .bool(settings.showInDock)
        case "clipboardHistory": .bool(settings.clipboardHistory)
        case "baseVaultPath": .text(settings.baseVaultPath)
        case "aiModel": .text(settings.aiModel)
        case "aiBaseURL": .text(settings.aiBaseURL)
        case "usage.dailyLimit": .number(Double(settings.usage.dailyLimit))
        case "usage.askOver": .number(Double(settings.usage.askOver))
        case "usage.atLimit": .text(settings.usage.atLimit.rawValue)
        case "usage.paused": .bool(settings.usage.paused)
        default: .bool(false)
        }
    }

    // MARK: - Undo

    /// One step back. Registered again the other way round when it runs,
    /// which `UndoManager` files as the redo (and then the undo) of it.
    private func registerUndo(id: String, before: Value, after: Value) {
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.applyValue(id, before, write: true)
                model.registerUndo(id: id, before: after, after: before)
            }
        }
        undoManager.setActionName(Self.title(for: id))
    }
}
