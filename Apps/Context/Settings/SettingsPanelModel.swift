import AppKit
import ContextAI
import ContextDomain
import ContextStore
import ContextVault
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
        /// Asks for the projects' context files again. Called when the file is
        /// written, unlike the others, because that is what they read.
        var hiddenListChanged: @MainActor () -> Void = { HiddenListRelayer.changed() }
        /// Puts the changed keys on the menu and the global hotkey.
        var keysChanged: @MainActor () -> Void = { KeyBindings.applyLive() }
        /// Told of every change; the writer on each open page finds out by
        /// itself whether it is one of its own.
        var writerChanged: @MainActor () -> Void = {
            NotificationCenter.default.post(name: WriterExtension.settingsChanged, object: nil)
        }
    }

    /// What the panel shows. A cache of the store, refreshed on every
    /// change and whenever the panel comes to the front.
    var settings: ContextSettings
    var selectedTab: SettingTab = .general
    var query = ""
    /// Whether the find field is drawn in the title row. Closed at rest.
    var finding = false
    /// The key chip being changed, and the sentence when a key is refused.
    var recordingSlot: KeySlot?
    /// The listener for a key being changed. Owned here so the window can stop it.
    let keyRecorder = KeyRecorder()
    var keyError: String?
    /// The key it is about: the sentence stands under its row.
    var keyErrorSlot: KeySlot?
    /// The job chosen on the Models tab, and the AI chosen on the AIs tab.
    var selectedJob = "fillIn"
    var selectedAI: String?
    /// The Refresh tab: the job on the right, and all there are.
    var selectedRefresh: String?
    var refreshJobs: [RefreshJobState] = []
    var highlightedID: String?
    /// Text typed into the endpoint and model fields, committed on Return,
    /// on losing focus, and when the window closes.
    var endpointText: String
    var modelNameText: String
    /// One plain line when a typed endpoint is refused.
    var endpointError: String?
    /// "What it's told" on the Writing tab while it is being changed.
    var instructionsDraft: String?
    /// "Last 30 days" on the Writing tab, once it has been counted.
    var writerRecord: WriterRecord?
    /// Text typed into the add-an-AI field on the AIs tab.
    var aiNameDraft = ""
    /// One plain line when a typed AI name is refused.
    var aiNameError: String?
    /// Names of AIs that have made a turn in this vault, as they call
    /// themselves. Refreshed from `turnAgentNamesProvider` when the panel
    /// comes to the front; tests inject made-up names.
    var turnAgentNames: [String] = []
    /// When each AI first and last made a turn here, and what it did this
    /// week, by name. Empty unless `turnsProvider` is set.
    var agentActivity: [String: AIActivity] = [:]
    /// "No AI ever sees", in HiddenListModel.swift.
    var isAddingHiddenTag = false
    var hiddenTagDraft = ""
    /// One plain line when a tag or folder is refused.
    var hiddenError: String?
    /// Listed folders that aren't in the vault, as they are stored.
    var missingHiddenFolders: Set<String> = []
    /// The list as the person puts it together while the saved one can't be read.
    var unsavedHiddenLines: [String]?
    /// N1 does not expose whether the saved file could be read; pass true
    /// here once it does, and General shows one quiet line about it.
    let settingsFileUnreadable: Bool

    @ObservationIgnored let store: any SettingsStore
    @ObservationIgnored let hiddenPlace: HiddenListPlace
    /// Where the names of AIs that have made a turn in this vault come
    /// from. Empty in tests unless injected; production passes a reader
    /// over the live workspace.
    @ObservationIgnored let turnAgentNamesProvider: @MainActor () -> [String]
    /// The menu's keys, for clash checks. Tests inject a fixed list.
    @ObservationIgnored var menuKeysProvider: () -> [MenuKey] = { KeyBindings.liveMenuKeys() }
    /// Every turn on record, for "Last here" and "This week". Set by the
    /// window; when nil, only `turnAgentNamesProvider` is asked.
    @ObservationIgnored var turnsProvider: (@MainActor () -> [AgentTurn])?
    /// What the Writing tab asks of the rest of the app.
    @ObservationIgnored var writing = WritingHooks()
    /// The linked vaults, for the Knowledge tab. Kept as long as the panel, so
    /// that an undo finds them. Links nothing until the window sets the real ones.
    @ObservationIgnored lazy var linkedVaults = LinkedVaultsModel(registry: nil, secrets: MemorySecretStore()) { BaseVault(root: BaseVault.defaultRoot) }
    /// The source chosen on the Knowledge tab.
    var knowledgeSelection = KnowledgeTabView.contextID
    /// What the Refresh tab asks of the rest of the app.
    @ObservationIgnored var refresh = RefreshHooks()
    /// The clock, so a test can say what day it is.
    @ObservationIgnored var now: () -> Date = { Date() }
    /// The panel's one undo manager, handed to the window by its delegate.
    /// Text fields being edited keep their own typing undo.
    @ObservationIgnored let undoManager: UndoManager

    let relayers: Relayers
    private var sliderStart: (id: String, before: Value)?

    init(
        store: any SettingsStore,
        relayers: Relayers = Relayers(),
        undoManager: UndoManager = UndoManager(),
        settingsFileUnreadable: Bool = false,
        hiddenPlace: HiddenListPlace = HiddenListPlace(),
        turnAgentNamesProvider: @escaping @MainActor () -> [String] = { [] }
    ) {
        self.store = store
        self.hiddenPlace = hiddenPlace
        self.turnAgentNamesProvider = turnAgentNamesProvider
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
        settingsFileUnreadable: Bool = false,
        hiddenPlace: HiddenListPlace = HiddenListPlace(),
        turnAgentNamesProvider: @escaping @MainActor () -> [String] = { [] }
    ) {
        self.init(
            store: BoxSettingsStore(value: settings, onWrite: save),
            relayers: relayers,
            settingsFileUnreadable: settingsFileUnreadable,
            hiddenPlace: hiddenPlace,
            turnAgentNamesProvider: turnAgentNamesProvider
        )
    }

    var canUndo: Bool { undoManager.canUndo }
    var canRedo: Bool { undoManager.canRedo }

    static func title(for id: String) -> String {
        SettingsRegistry.info(id)?.title ?? SettingsContributions.binding(for: id)?.title ?? id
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
        refreshTurnAgentNames()
        refreshHiddenList()
    }

    /// Re-reads which AIs have made a turn in this vault. Their names are
    /// what they call themselves, already cleaned when the turn began;
    /// they are cleaned again here and never taken from note text.
    func refreshTurnAgentNames() {
        if let turnsProvider {
            let turns = turnsProvider()
            turnAgentNames = turns.map(\.agent)
            agentActivity = AIActivity.make(from: turns, now: now())
        } else {
            turnAgentNames = turnAgentNamesProvider()
        }
    }

    // MARK: - Tabs and find

    /// Tabs with at least one shown setting.
    var visibleTabs: [SettingTab] {
        SettingTab.allCases.filter { tab in
            shownInfos.contains { $0.tab == tab }
                || (tab == .knowledge && SettingsShown.customIDs.contains(SettingsShown.linkedVaultsID))
                || SettingsContributions.tabViews[tab] != nil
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
        highlightedID = id == "general.keys" ? KeySlot.found(by: query)?.rowID ?? id : id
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

    /// Commits what is typed and not saved yet, for focus loss, window close
    /// and quitting. A field nobody typed in is left alone, so a value saved
    /// elsewhere since the panel last showed stays.
    func commitAIFields() {
        commitInstructions()
        if endpointText != Self.effectiveEndpoint(settings) { setAIBaseURL(endpointText) }
        if modelNameText != Self.effectiveModel(settings) { setAIModel(modelNameText) }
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

    /// The old folder stays current until the live store finishes switching.
    /// A board may still need a decision, or a final save may fail.
    func setBaseVault(_ url: URL) {
        relayers.vaultChanged(url)
        refreshVaultPath()
    }

    func refreshVaultPath() { settings.baseVaultPath = store.get().baseVaultPath }

    // MARK: - AIs: who may read, suggest or write

    /// What one AI has done here: dates and this week's counts. Numbers
    /// only; no note names or text are kept.
    struct AIActivity: Equatable, Sendable {
        var first: Date
        var last: Date
        var weekNotes: Int
        var weekUndone: Int

        static func make(from turns: [AgentTurn], now: Date) -> [String: AIActivity] {
            let weekAgo = now.addingTimeInterval(-7 * 24 * 3600)
            var found: [String: AIActivity] = [:]
            var notes: [String: Set<String>] = [:]
            for turn in turns {
                guard let name = AgentName.clean(turn.agent) else { continue }
                var entry = found[name] ?? AIActivity(first: turn.started, last: turn.started, weekNotes: 0, weekUndone: 0)
                entry.first = min(entry.first, turn.started)
                entry.last = max(entry.last, turn.started)
                if turn.started >= weekAgo {
                    for change in turn.changes where change.state != .dropped {
                        notes[name, default: []].insert(change.path)
                    }
                    entry.weekUndone += turn.changes.filter { $0.state == .undone }.count
                }
                found[name] = entry
            }
            for (name, paths) in notes { found[name]?.weekNotes = paths.count }
            return found
        }
    }

    /// One row of the AIs tab: an AI the person has decided about, or one
    /// that has made a turn in this vault and so is on Reads until decided.
    /// `level` is what the server really grants (`grant(for:)`), which is
    /// what the picker shows; `storedLevel` is what the file says. Beside
    /// a key this version does not know the grant falls back to Reads, so
    /// the two differ and the row says why.
    struct AIRow: Identifiable, Equatable, Sendable {
        var name: String
        var level: AILevel
        var storedLevel: AILevel
        var isKnown: Bool
        var id: String { name }

        /// The file promises more than the grant gives.
        var isHeldBack: Bool {
            SettingsPanelModel.rank(storedLevel) > SettingsPanelModel.rank(level)
        }
    }

    nonisolated static func rank(_ level: AILevel) -> Int {
        AILevel.allCases.firstIndex(of: level) ?? 0
    }

    /// Every row, in name order, so the order stays still as rows come and
    /// go. A turn-only AI sits at the new-AI level (Reads).
    var aiRows: [AIRow] {
        var byName: [String: AIRow] = [:]
        for name in settings.ais.known.names {
            byName[name] = AIRow(
                name: name,
                level: settings.ais.grant(for: name).level,
                storedLevel: settings.ais.level(of: name),
                isKnown: true
            )
        }
        for raw in turnAgentNames {
            guard let name = AgentName.clean(raw), byName[name] == nil else { continue }
            byName[name] = AIRow(name: name, level: .forNewAI, storedLevel: .forNewAI, isKnown: false)
        }
        return byName.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order != .orderedSame ? order == .orderedAscending : $0.name < $1.name
        }
    }

    static func aiLevelTitle(_ level: AILevel) -> String {
        switch level {
        case .reads: "Reads"
        case .suggests: "Suggests"
        case .writes: "Writes"
        }
    }

    /// What the choice means, in one short line. A writing AI follows the
    /// `trustedEditsSaveRightAway` switch below its rows.
    static func aiLevelMeaning(_ level: AILevel, trustedEditsSaveRightAway: Bool) -> String {
        switch level {
        case .reads: "Reads your notes"
        case .suggests: "Its changes wait for your OK"
        case .writes: trustedEditsSaveRightAway ? "Saves right away, with one undo" : "Its changes wait for your OK"
        }
    }

    /// The line under a row whose stored level the grant holds back.
    static let heldBackMeaning = "Only reads: this setting comes from a newer version of Context"

    /// The line under a row: the granted level's meaning, or the
    /// held-back line when the file promises more than the grant gives.
    static func aiRowMeaning(_ row: AIRow, trustedEditsSaveRightAway: Bool) -> String {
        row.isHeldBack
            ? heldBackMeaning
            : aiLevelMeaning(row.level, trustedEditsSaveRightAway: trustedEditsSaveRightAway)
    }

    /// The trusted switch as the grant reads it: off when the saved
    /// value cannot be read, whatever stand-in the file loaded with.
    var effectiveTrustedEditsSaveRightAway: Bool {
        settings.ais.effectiveTrustedEditsSaveRightAway
    }

    /// Sets one AI's stored level, keeping any fields of its entry this
    /// version does not know. Saved at once; the AI's next call reads the
    /// file again, so it counts from there. Choosing a level while the
    /// grant is held back by an unknown key changes only `may`: the
    /// unknown keys stay, and the grant stays held until a version that
    /// knows them reads the file.
    func setAILevel(_ name: String, _ level: AILevel) {
        let current = store.get().ais
        let existing = current.known[name]?.may
        // No change: the same level already stored, or a turn-only AI
        // still on Reads, which needs no entry yet. Compared against the
        // stored level, not the granted one the picker shows, so picking
        // the shown Reads while held back still stores Reads.
        guard existing != level || (existing == nil && level != AILevel.forNewAI) else { return }
        mutateAIs(actionName: "\(name): \(Self.aiLevelTitle(level))", name: name) { ais in
            var access = ais.known[name] ?? AIAccess()
            access.may = level
            ais.known[name] = access
        }
    }

    /// Adds an AI by the name it calls itself, before it has connected.
    /// The name goes through the same cleaning as a name heard over MCP.
    /// False, with one plain line, when nothing is left of it or when that
    /// AI is already listed. A new AI is on Reads.
    @discardableResult
    func addAI(_ raw: String) -> Bool {
        guard let name = AgentName.clean(raw) else {
            aiNameError = "That name is empty once cleaned, so it wasn't added."
            return false
        }
        guard !aiRows.contains(where: { $0.name == name }) else {
            aiNameError = "That AI is already listed."
            return false
        }
        aiNameError = nil
        aiNameDraft = ""
        mutateAIs(actionName: "Add \(name)", name: name) { ais in
            ais.known[name] = AIAccess(may: .forNewAI)
        }
        return true
    }

    /// Removes the person's decision about an AI, which puts that AI back
    /// on Reads. An AI known only from its turns has no decision to remove
    /// and keeps its row.
    func removeAI(_ name: String) {
        guard store.get().ais.known[name] != nil else { return }
        mutateAIs(actionName: "Remove \(name)", name: name) { ais in
            ais.known[name] = nil
        }
    }

    /// The one trusted-edits switch, saved like every other switch.
    func setTrustedEditsSaveRightAway(_ value: Bool) {
        commit("ais.trustedEditsSaveRightAway", .bool(value))
    }

    /// Changes only the AIs group in the store's current value, then
    /// writes the file. Other settings saved meanwhile survive, exactly
    /// as in `applyValue`, and unknown keys survive through both.
    /// Undo restores only this AI's entry, so a setting saved since
    /// (another AI's level, the trusted switch, `noAIEverSees`) is
    /// never put back by undoing one AI.
    private func mutateAIs(actionName: String, name: String, _ mutate: (inout AIsSettings) -> Void) {
        let before = store.get().ais
        let beforeEntry = before.known[name]
        store.update { current in
            var ais = current.ais
            mutate(&ais)
            current.ais = ais
        }
        settings = store.get()
        let after = settings.ais
        guard after != before else { return }
        store.write()
        registerAIsUndo(name: name, before: beforeEntry, after: after.known[name], actionName: actionName)
    }

    private func applyAIEntry(_ name: String, _ entry: AIAccess?) {
        store.update { current in
            var ais = current.ais
            ais.known[name] = entry
            current.ais = ais
        }
        settings = store.get()
        store.write()
    }

    private func registerAIsUndo(name: String, before: AIAccess?, after: AIAccess?, actionName: String) {
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.applyAIEntry(name, before)
                model.registerAIsUndo(name: name, before: after, after: before, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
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
            case ("general.theme", .text(let v)): current.general.theme = v.flatMap(ColorTheme.init(rawValue:)) ?? .navy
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
            case ("ais.trustedEditsSaveRightAway", .bool(let v)): current.ais.trustedEditsSaveRightAway = v
            default: SettingsContributions.binding(for: id)?.set(&current, value)
            }
        }
        settings = store.get()
        if id == "aiBaseURL" { endpointText = Self.effectiveEndpoint(settings) }
        if id == "aiModel" { modelNameText = Self.effectiveModel(settings) }
        relay(id, value)
        relayers.writerChanged()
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
        case ("general.theme", .text): relayers.lookChanged()
        case ("pinOnTop", .bool(let v)): relayers.pinChanged(v)
        case ("showMenuBarExtra", .bool): relayers.menuBarChanged()
        case ("showInDock", .bool): relayers.dockChanged()
        case ("clipboardHistory", .bool): relayers.clipboardChanged()
        default: SettingsContributions.binding(for: id)?.relay?(value, relayers)
        }
    }

    private func currentValue(_ settings: ContextSettings, _ id: String) -> Value {
        switch id {
        case "general.vimMode": .bool(settings.general.vimMode)
        case "general.theme": .text(settings.general.theme.rawValue)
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
        case "ais.trustedEditsSaveRightAway": .bool(settings.ais.effectiveTrustedEditsSaveRightAway)
        default: SettingsContributions.binding(for: id)?.get(settings) ?? .bool(false)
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
