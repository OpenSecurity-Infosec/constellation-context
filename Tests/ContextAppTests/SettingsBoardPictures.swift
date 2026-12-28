import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import Foundation
import Testing

/// Pictures of the settings window for `Scripts/compare-boards.py`: boards 33
/// (General), 34 (Models), 35 (Refresh), 40 (Writing) and 44 (AIs). Opt-in with CONTEXT_BOARD_DIR. Text
/// size and theme are set in memory and put back; nothing is saved.
@MainActor
@Suite(.serialized) struct SettingsBoardPictures {
    private func picture(_ number: Int, tab: SettingTab, settings: ContextSettings, prepare: (SettingsPanelModel) -> Void = { _ in }) throws {
        let savedSize = ContextSettings.shared.fontSize
        let savedTheme = ContextSettings.shared.colorTheme
        let savedStore = ThemeStore.shared.theme
        let savedAppearance = NSApp?.appearance
        defer {
            ContextSettings.shared.fontSize = savedSize
            ContextSettings.shared.colorTheme = savedTheme
            ThemeStore.shared.theme = savedStore
            NSApp?.appearance = savedAppearance
        }
        _ = NSApplication.shared
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ThemeStore.shared.theme = .navy
        NSApp.appearance = NSAppearance(named: .darkAqua)

        var settings = settings
        settings.fontSize = 18
        settings.general.theme = .navy
        let model = SettingsPanelModel(
            store: BoxSettingsStore(value: settings) { _ in },
            relayers: SettingsPanelModel.Relayers(
                dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in }, lookChanged: {},
                clipboardChanged: {}, vaultChanged: { _ in }, vimChanged: { _ in },
                usageChanged: {}, hiddenListChanged: {}, keysChanged: {}
            )
        )
        model.selectedTab = tab
        prepare(model)
        let controller = SettingsWindowController(model: model)
        let window = controller.window
        defer { window.orderOut(nil) }
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        window.makeKeyAndOrderFront(nil)
        let url = try boardPicture(window, number)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board33General() throws {
        var settings = ContextSettings()
        settings.general.vimMode = true
        try picture(33, tab: .general, settings: settings)
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board34Models() throws {
        var settings = ContextSettings()
        settings.models.jobs["ask"] = ModelChoice(model: "claude-opus-5-6", thinking: .medium)
        try picture(34, tab: .models, settings: settings) { $0.selectedJob = "fillIn" }
    }

    /// The board's own jobs, made up, and beside them (335 and on) those the
    /// app has: as they come, with something to look at, and one without a model.
    @Test(.enabled(if: boardPicturesEnabled)) func board35Refresh() throws {
        func show(_ jobs: [RefreshJobState], _ chosen: String) -> (SettingsPanelModel) -> Void {
            { model in
                model.now = { RefreshBoard.now }
                (model.refreshJobs, model.selectedRefresh) = (jobs, chosen)
                model.refresh.states = { jobs }
                model.refresh.hasBattery = true
            }
        }
        try picture(35, tab: .refresh, settings: RefreshBoard.settings, prepare: show(RefreshBoard.jobs, "living"))
        try picture(335, tab: .refresh, settings: ContextSettings(), prepare: show(RefreshBoard.real(hasNote: false), "voice"))
        try picture(336, tab: .refresh, settings: RefreshBoard.settings, prepare: show(RefreshBoard.real(held: 2), "voice"))
        try picture(337, tab: .refresh, settings: RefreshBoard.settings, prepare: show(RefreshBoard.real(), "skills"))
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board40Writing() throws {
        var settings = ContextSettings()
        settings.writing.toldInFull = true
        settings.writing.instructions = "Continue the page in Sam\u{2019}s own voice. Match the samples for word choice, sentence length and tone. Stay with the point he\u{2019}s making. Never add a fact that isn\u{2019}t in the page or the notes. If you aren\u{2019}t sure where he\u{2019}s going, send nothing."
        try picture(40, tab: .writing, settings: settings) { model in
            var record = WriterRecord(kept: 0.8)
            record.models = [.init(id: "muse-ember-1.1", taken: 93, shown: 300), .init(id: "claude-opus-5-6", taken: 48, shown: 200), .init(id: "gpt-6.1-terra", taken: 6, shown: 40)]
            model.writerRecord = record
            model.writing.record = { record }
            model.writing.tryIt = { nil }
        }
        // As it comes, with the original text and nothing counted.
        try picture(340, tab: .writing, settings: ContextSettings()) {
            $0.writerRecord = WriterRecord()
            $0.writing.tryIt = { nil }
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board44Ais() throws {
        var settings = ContextSettings()
        settings.ais.known["Servitor"] = AIAccess(may: .writes)
        settings.ais.known["Claude Code"] = AIAccess(may: .writes)
        settings.ais.known["OS Chat"] = AIAccess(may: .suggests)
        settings.ais.known["Codex"] = AIAccess(may: .reads)
        settings.ais.noAIEverSees = ["#private", "Personal/"]
        try picture(44, tab: .ais, settings: settings) { model in
            let now = Date()
            model.now = { now }
            model.agentActivity = [
                "Servitor": .init(first: now.addingTimeInterval(-30 * 86_400), last: now, weekNotes: 6, weekUndone: 1),
                "Claude Code": .init(first: now.addingTimeInterval(-13 * 86_400), last: now.addingTimeInterval(-3_600), weekNotes: 6, weekUndone: 1),
                "OS Chat": .init(first: now.addingTimeInterval(-20 * 86_400), last: now.addingTimeInterval(-90_000), weekNotes: 0, weekUndone: 0),
                "Codex": .init(first: now.addingTimeInterval(-9 * 86_400), last: now.addingTimeInterval(-4 * 86_400), weekNotes: 0, weekUndone: 0),
            ]
            model.selectedAI = "Claude Code"
        }
    }

    /// A small window in paper light, for looking: not a board.
    @Test(.enabled(if: boardPicturesEnabled)) func smallWindowInPaperLight() throws {
        let savedStore = ThemeStore.shared.theme
        let savedAppearance = NSApp?.appearance
        defer { ThemeStore.shared.theme = savedStore; NSApp?.appearance = savedAppearance }
        _ = NSApplication.shared
        ThemeStore.shared.theme = .paper
        NSApp.appearance = NSAppearance(named: .aqua)
        var settings = ContextSettings()
        settings.general.theme = .paper
        settings.ais.known["Claude Code"] = AIAccess(may: .writes)
        for tab in [SettingTab.general, .writing, .models, .refresh, .ais] {
            let model = SettingsPanelModel(
                store: BoxSettingsStore(value: settings) { _ in },
                relayers: SettingsPanelModel.Relayers(
                    dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in }, lookChanged: {},
                    clipboardChanged: {}, vaultChanged: { _ in }, vimChanged: { _ in },
                    usageChanged: {}, hiddenListChanged: {}, keysChanged: {}
                )
            )
            model.selectedTab = tab
            model.now = { RefreshBoard.now }
            (model.refreshJobs, model.selectedRefresh) = (RefreshBoard.real(held: 2), "voice")
            model.refresh.states = { RefreshBoard.real(held: 2) }
            let controller = SettingsWindowController(model: model)
            let window = controller.window
            defer { window.orderOut(nil) }
            window.setFrame(NSRect(x: 80, y: 80, width: 900, height: 560), display: true)
            window.makeKeyAndOrderFront(nil)
            let png = try #require(try windowPicture(window).representation(using: .png, properties: [:]))
            let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"]))
            try png.write(to: dir.appendingPathComponent("small-paper-\(tab.rawValue).png"))
        }
    }
}
