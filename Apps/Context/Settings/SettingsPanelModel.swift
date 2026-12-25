import ContextAI
import ContextDomain
import Foundation
import Observation

/// The settings panel's logic, apart from its views. Given the settings value
/// and a save closure, so tests never touch the real settings file.
@MainActor
@Observable
final class SettingsPanelModel {
    enum Value: Equatable {
        case bool(Bool)
        case number(Double)
        case text(String?)
    }

    struct Change {
        var id: String
        var before: Value
        var after: Value
    }

    /// Live-app relays, called after a value changes. Defaults reach the
    /// existing relayers other files use.
    struct Relayers {
        var dockChanged: () -> Void = { PlacementRelayer.dockChanged() }
        var menuBarChanged: () -> Void = { PlacementRelayer.menuBarChanged() }
        var pinChanged: (Bool) -> Void = { PinRelayer.pinOnTop = $0 }
        var lookChanged: () -> Void = { ThemeRelayer.lookChanged() }
        var clipboardChanged: () -> Void = { ClipboardRelayer.changed() }
        var vaultChanged: (URL) -> Void = { VaultRelayer.baseVaultChanged($0) }
    }

    var settings: ContextSettings
    var selectedTab: SettingTab = .general
    var query = ""
    var highlightedID: String?
    /// N1 does not expose whether the saved file could be read; pass true
    /// here once it does, and General shows one quiet line about it.
    let settingsFileUnreadable: Bool

    private let save: @MainActor (ContextSettings) -> Void
    private let relayers: Relayers
    private var undoStack: [Change] = []
    private var redoStack: [Change] = []
    private var sliderStart: (id: String, before: Value)?

    init(
        settings: ContextSettings,
        save: @escaping @MainActor (ContextSettings) -> Void,
        relayers: Relayers = Relayers(),
        settingsFileUnreadable: Bool = false
    ) {
        self.settings = settings
        self.save = save
        self.relayers = relayers
        self.settingsFileUnreadable = settingsFileUnreadable
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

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

    func setAIModel(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        setText("aiModel", trimmed == ModelConfig.defaultModel || trimmed.isEmpty ? nil : trimmed)
    }

    func setAIBaseURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        setText("aiBaseURL", trimmed == ModelConfig.defaultBaseURL || trimmed.isEmpty ? nil : trimmed)
    }

    /// One slider drag is one undo step: updates apply live, and the step
    /// (and the one save) happen when the drag ends.
    func beginSlider(_ id: String) {
        sliderStart = (id, currentValue(id))
    }

    func updateSlider(_ id: String, _ value: Double) {
        apply(id, .number(value))
    }

    func endSlider(_ id: String) {
        guard let start = sliderStart, start.id == id else { return }
        sliderStart = nil
        let after = currentValue(id)
        guard after != start.before else { return }
        undoStack.append(Change(id: id, before: start.before, after: after))
        redoStack.removeAll()
        save(settings)
    }

    /// The vault folder moves the live store; not undoable.
    func setBaseVault(_ url: URL) {
        settings.baseVaultPath = url.path
        relayers.vaultChanged(url)
    }

    func undo() {
        guard let change = undoStack.popLast() else { return }
        apply(change.id, change.before)
        redoStack.append(change)
        save(settings)
    }

    func redo() {
        guard let change = redoStack.popLast() else { return }
        apply(change.id, change.after)
        undoStack.append(change)
        save(settings)
    }

    private func commit(_ id: String, _ value: Value) {
        let before = currentValue(id)
        guard before != value else { return }
        apply(id, value)
        undoStack.append(Change(id: id, before: before, after: value))
        redoStack.removeAll()
        save(settings)
    }

    private func currentValue(_ id: String) -> Value {
        switch id {
        case "fontSize": .number(Double(settings.fontSize))
        case "pinOnTop": .bool(settings.pinOnTop)
        case "showMenuBarExtra": .bool(settings.showMenuBarExtra)
        case "showInDock": .bool(settings.showInDock)
        case "clipboardHistory": .bool(settings.clipboardHistory)
        case "baseVaultPath": .text(settings.baseVaultPath)
        case "aiModel": .text(settings.aiModel)
        case "aiBaseURL": .text(settings.aiBaseURL)
        default: .bool(false)
        }
    }

    private func apply(_ id: String, _ value: Value) {
        switch (id, value) {
        case ("fontSize", .number(let v)):
            settings.fontSize = CGFloat(v)
            relayers.lookChanged()
        case ("pinOnTop", .bool(let v)):
            settings.pinOnTop = v
            relayers.pinChanged(v)
        case ("showMenuBarExtra", .bool(let v)):
            settings.showMenuBarExtra = v
            relayers.menuBarChanged()
        case ("showInDock", .bool(let v)):
            settings.showInDock = v
            relayers.dockChanged()
        case ("clipboardHistory", .bool(let v)):
            settings.clipboardHistory = v
            relayers.clipboardChanged()
        case ("baseVaultPath", .text(let v)):
            settings.baseVaultPath = v
        case ("aiModel", .text(let v)):
            settings.aiModel = v
        case ("aiBaseURL", .text(let v)):
            settings.aiBaseURL = v
        default:
            break
        }
    }
}
