import AppKit
import ContextDomain
@testable import ContextApp
import Foundation
import Testing

/// The settings panel model, with a fake store and fake live-app relayers.
/// Nothing here reads the real settings file, the Keychain, or the
/// clipboard: the model is given its store, whose `write` is a recorder.
@MainActor
@Suite(.serialized) struct SettingsPanelTests {
    @MainActor final class Recorder {
        var saves: [ContextSettings] = []
        /// Values the relayers saw by reading the store, as the real
        /// listeners (applyPlacement, updatePin, ...) do.
        var seenDock: [Bool] = []
        var seenMenuBar: [Bool] = []
        var seenPins: [Bool] = []
        var seenVim: [Bool] = []
        var seenLooks: [CGFloat] = []
        var seenClipboard: [Bool] = []
        var vaults: [URL] = []
        var storedKey: String?
        private(set) var store: BoxSettingsStore!

        func model(settings: ContextSettings = ContextSettings()) -> SettingsPanelModel {
            let store = BoxSettingsStore(value: settings) { [self] newSettings in
                saves.append(newSettings)
            }
            self.store = store
            return SettingsPanelModel(
                store: store,
                relayers: SettingsPanelModel.Relayers(
                    dockChanged: { [self] in seenDock.append(store.get().showInDock) },
                    menuBarChanged: { [self] in seenMenuBar.append(store.get().showMenuBarExtra) },
                    pinChanged: { [self] _ in seenPins.append(store.get().pinOnTop) },
                    lookChanged: { [self] in seenLooks.append(store.get().fontSize) },
                    clipboardChanged: { [self] in seenClipboard.append(store.get().clipboardHistory) },
                    vaultChanged: { [self] url in
                        vaults.append(url)
                        store.update { $0.baseVaultPath = url.path }
                    },
                    vimChanged: { [self] in seenVim.append($0) }
                )
            )
        }
    }

    // MARK: - Find and shown ids

    @Test func textSizeFindsByNameAndBySynonym() {
        let recorder = Recorder()
        let model = recorder.model()
        model.query = "text size"
        #expect(model.results.map(\.id) == ["fontSize"])
        model.query = "bigger"
        #expect(model.results.map(\.id) == ["fontSize"])
    }

    @Test func everyShownIDIsInTheRegistry() {
        for id in SettingsShown.ids {
            #expect(SettingsRegistry.info(id) != nil, "\(id) is shown but missing from the registry")
        }
        // The linked-vaults section is the one custom id, on Knowledge.
        #expect(SettingsShown.customIDs == [SettingsShown.linkedVaultsID])
    }

    @Test func findIsFilteredToShownIDs() {
        let model = Recorder().model()
        model.query = "learn how"
        #expect(model.results.map(\.id) == ["writing.learnFrom"])
        // `refresh.jobs` is in the registry but its feature is not built.
        #expect(SettingsRegistry.info("refresh.jobs") != nil && !SettingsShown.ids.contains("refresh.jobs"))
        #expect(!model.matchesLinkedVaultsFind)
        // The linked-vaults section is found as a custom result.
        model.query = "obsidian"
        #expect(model.matchesLinkedVaultsFind)
        #expect(!model.results.contains { $0.id == "obsidianVaultPath" })
        // `Vault` is a shown registry row.
        model.query = "vault"
        #expect(model.results.map(\.id).contains("baseVaultPath"))
    }

    @Test func hiddenTabsDoNotAppear() {
        let model = Recorder().model()
        // Usage appears since card M3: the meter really uses its settings.
        // Writing appears with the writer. Refresh waits for its feature.
        #expect(model.visibleTabs == [.general, .writing, .models, .knowledge, .usage, .ais])
    }

    @Test func revealGoesToTheTabAndMarksTheRow() {
        let model = Recorder().model()
        model.query = "model"
        #expect(model.reveal("aiModel"))
        #expect(model.selectedTab == .models)
        #expect(model.highlightedID == "aiModel")
        #expect(model.query.isEmpty)
        #expect(model.reveal(SettingsShown.linkedVaultsID))
        #expect(model.selectedTab == .knowledge)
        // A registry id that is not shown cannot be revealed.
        #expect(!model.reveal("refresh.jobs"))
        #expect(model.highlightedID == SettingsShown.linkedVaultsID)
    }

    // MARK: - Changes, saves, undo

    @Test func changeSavesOnceAndUndoRestoresAndSaves() {
        let recorder = Recorder()
        let model = recorder.model()
        #expect(model.settings.showInDock)
        model.setBool("showInDock", false)
        #expect(!model.settings.showInDock)
        #expect(recorder.saves.count == 1)
        #expect(recorder.saves.first?.showInDock == false)
        #expect(model.canUndo)
        #expect(model.undoManager.undoActionName == "Show in the Dock")

        model.undoManager.undo()
        #expect(model.settings.showInDock)
        #expect(recorder.saves.count == 2)
        #expect(recorder.saves.last?.showInDock == true)
        #expect(model.canRedo)

        model.undoManager.redo()
        #expect(!model.settings.showInDock)
        #expect(recorder.saves.count == 3)
    }

    @Test func theThemeIsAGeneralRowThatTellsEveryWindowAndCanBeUndone() {
        let recorder = Recorder()
        let model = recorder.model()
        #expect(model.settings.general.theme == .navy, "navy is the default")
        model.query = "mocha"
        #expect(model.results.map(\.id) == ["general.theme"], "findable by a theme's name")
        model.setText("general.theme", "mocha")
        #expect(recorder.saves.map(\.general.theme) == [.mocha])
        #expect(recorder.saves.first?.colorTheme == .mocha)
        #expect(recorder.seenLooks.count == 1, "the look relay ran, which restyles every window")
        model.undoManager.undo()
        #expect(model.settings.general.theme == .navy)
        #expect(recorder.seenLooks.count == 2)
    }

    @Test func vimModeIsOffAndTellsTheOpenPages() {
        let recorder = Recorder()
        let model = recorder.model()
        #expect(!model.settings.general.vimMode)
        model.query = "vim"
        #expect(model.results.map(\.id) == ["general.vimMode"])
        model.setBool("general.vimMode", true)
        #expect(recorder.saves.map(\.general.vimMode) == [true])
        model.undoManager.undo()
        #expect(recorder.saves.map(\.general.vimMode) == [true, false])
        #expect(recorder.seenVim == [true, false])
    }

    @Test func unchangedValueDoesNotSaveOrPushUndo() {
        let recorder = Recorder()
        let model = recorder.model()
        model.setBool("showInDock", true)
        #expect(recorder.saves.isEmpty)
        #expect(!model.canUndo)
    }

    @Test func sliderDragIsOneUndoStepAndOneSave() {
        let recorder = Recorder()
        let model = recorder.model()
        model.beginSlider("fontSize")
        model.updateSlider("fontSize", 16)
        model.updateSlider("fontSize", 21)
        model.updateSlider("fontSize", 20)
        #expect(model.settings.fontSize == 20)
        // The relayer saw every step; the file was written none yet.
        #expect(recorder.seenLooks == [16, 21, 20])
        #expect(recorder.saves.isEmpty)
        model.endSlider("fontSize")
        #expect(recorder.saves.count == 1)
        #expect(recorder.saves.first?.fontSize == 20)

        model.undoManager.undo()
        #expect(model.settings.fontSize == 18)
        #expect(recorder.saves.count == 2)
        #expect(!model.canUndo)
    }

    @Test func textChangesNormalizeDefaultsAndAreUndoable() {
        let recorder = Recorder()
        let model = recorder.model()
        model.setAIModel("gpt-6.1-terra")
        #expect(model.settings.aiModel == nil)
        #expect(recorder.saves.isEmpty)
        model.setAIModel("some-other-model")
        #expect(model.settings.aiModel == "some-other-model")
        #expect(recorder.saves.count == 1)
        model.undoManager.undo()
        #expect(model.settings.aiModel == nil)
    }

    @Test func pendingOrRefusedVaultChangesKeepTheOriginalFolder() {
        let store = BoxSettingsStore(value: ContextSettings()) { _ in Issue.record("Unexpected save") }
        store.update { $0.baseVaultPath = "/tmp/original" }
        let model = SettingsPanelModel(store: store, relayers: .init(vaultChanged: { _ in }))
        model.setBaseVault(URL(fileURLWithPath: "/tmp/next"))
        #expect(model.settings.baseVaultPath == "/tmp/original")
        #expect(store.get().baseVaultPath == "/tmp/original")
        store.update { $0.baseVaultPath = "/tmp/next" }
        model.refreshVaultPath()
        #expect(model.settings.baseVaultPath == "/tmp/next")
    }

    @Test func vaultChangeIsNotUndoable() {
        let recorder = Recorder()
        let model = recorder.model()
        let url = URL(fileURLWithPath: "/tmp/some-vault", isDirectory: true)
        model.setBaseVault(url)
        #expect(model.settings.baseVaultPath == url.path)
        #expect(recorder.vaults == [url])
        #expect(recorder.saves.isEmpty)
        #expect(!model.canUndo)
    }

    // MARK: - Review 1 and 2: relayers see the new value; external saves survive

    @Test func relayersReadTheNewValueFromTheStore() {
        let recorder = Recorder()
        let model = recorder.model()
        model.setBool("showInDock", false)
        model.setBool("showMenuBarExtra", false)
        model.setBool("pinOnTop", true)
        model.setBool("clipboardHistory", false)
        model.setNumber("fontSize", 20)
        #expect(recorder.seenDock == [false])
        #expect(recorder.seenMenuBar == [false])
        #expect(recorder.seenPins == [true])
        #expect(recorder.seenClipboard == [false])
        #expect(recorder.seenLooks == [20])

        // Undo fires them too, again with the restored value in the store.
        model.undoManager.undo() // fontSize back to 18
        #expect(recorder.seenLooks == [20, 18])
        model.undoManager.redo()
        #expect(recorder.seenLooks == [20, 18, 20])
    }

    @Test func externalChangeSurvivesBetweenPanelChanges() {
        let recorder = Recorder()
        let model = recorder.model()
        model.setBool("showInDock", false)

        // Saved elsewhere meanwhile: Inspector's text size, an export
        // folder, a vault switch.
        recorder.store.update { current in
            current.lastExportDirectory = "/tmp/elsewhere"
            current.baseVaultPath = "/tmp/other-vault"
            current.fontSize = 20
        }

        model.setBool("pinOnTop", true)
        let saved = recorder.store.get()
        #expect(saved.pinOnTop)
        #expect(!saved.showInDock)
        #expect(saved.lastExportDirectory == "/tmp/elsewhere")
        #expect(saved.baseVaultPath == "/tmp/other-vault")
        #expect(saved.fontSize == 20)
        #expect(recorder.saves.last?.lastExportDirectory == "/tmp/elsewhere")

        // And the panel refreshes what it shows when it comes to the front.
        model.refreshFromStore()
        #expect(model.settings.fontSize == 20)
        #expect(model.settings.lastExportDirectory == "/tmp/elsewhere")
    }

    // MARK: - Review 4: endpoint validation and commit paths

    @Test func nonHTTPSEndpointIsRefusedAndOldValueStays() {
        let recorder = Recorder()
        let model = recorder.model()
        model.setAIBaseURL("not a url at all")
        #expect(model.settings.aiBaseURL == nil)
        #expect(model.endpointError != nil)
        #expect(model.endpointText == "https://infer.cxn.sh/v1")
        #expect(recorder.saves.isEmpty)

        model.setAIBaseURL("ftp://example.com/v1")
        #expect(model.settings.aiBaseURL == nil)
        #expect(recorder.saves.isEmpty)

        model.setAIBaseURL("https://example.com/v1")
        #expect(model.settings.aiBaseURL == "https://example.com/v1")
        #expect(model.endpointError == nil)
        #expect(recorder.saves.count == 1)
    }

    @Test func commitAIFieldsSavesTypedEndpointAndModel() {
        let recorder = Recorder()
        let model = recorder.model()
        model.endpointText = "https://example.com/v1"
        model.modelNameText = "some-other-model"
        model.commitAIFields()
        #expect(model.settings.aiBaseURL == "https://example.com/v1")
        #expect(model.settings.aiModel == "some-other-model")
        #expect(recorder.saves.count == 2)
    }

    // MARK: - Relayers (default routing to the existing enums)

    @Test func defaultRelayersReachTheExistingRelayEnums() {
        var dock = 0
        var menuBar = 0
        var look = 0
        var clipboard = 0
        var pinValues: [Bool] = []
        let oldDock = PlacementRelayer.dockChanged
        let oldMenuBar = PlacementRelayer.menuBarChanged
        let oldLook = ThemeRelayer.lookChanged
        let oldClipboard = ClipboardRelayer.changed
        let oldPinOnChange = PinRelayer.onChange
        let oldPin = PinRelayer.pinOnTop
        defer {
            PlacementRelayer.dockChanged = oldDock
            PlacementRelayer.menuBarChanged = oldMenuBar
            ThemeRelayer.lookChanged = oldLook
            ClipboardRelayer.changed = oldClipboard
            PinRelayer.onChange = oldPinOnChange
            PinRelayer.pinOnTop = oldPin
        }
        PlacementRelayer.dockChanged = { dock += 1 }
        PlacementRelayer.menuBarChanged = { menuBar += 1 }
        ThemeRelayer.lookChanged = { look += 1 }
        ClipboardRelayer.changed = { clipboard += 1 }
        PinRelayer.onChange = { pinValues.append($0) }

        let model = SettingsPanelModel(store: BoxSettingsStore(value: ContextSettings()) { _ in })
        model.setBool("showInDock", false)
        model.setBool("showMenuBarExtra", false)
        model.setBool("pinOnTop", true)
        model.setBool("clipboardHistory", false)
        model.setNumber("fontSize", 20)
        #expect(dock == 1)
        #expect(menuBar == 1)
        #expect(pinValues == [true])
        #expect(clipboard == 1)
        #expect(look == 1)
    }

    // MARK: - AI row uses injected key storage, never the Keychain here

    @Test func aiRowLoadsAndStoresTheKeyThroughInjectedClosures() {
        let recorder = Recorder()
        let model = recorder.model()
        let row = AISettingsRow(
            model: model,
            loadKey: { recorder.storedKey },
            storeKey: { recorder.storedKey = $0 }
        )
        #expect(row.model === model)
        #expect(recorder.storedKey == nil)
    }

    // MARK: - Window lifecycle, undo manager, close commits typed fields

    @Test func windowStaysAliveAcrossCloseAndReopen() throws {
        let recorder = Recorder()
        let model = recorder.model()
        let controller = SettingsWindowController(model: model)
        defer { controller.window.orderOut(nil) }

        // Closing must not release the window: `show()` reopens this one.
        #expect(controller.window.isReleasedWhenClosed == false)
        #expect(controller.window.styleMask.contains(.titled))
        // The window hands the Edit menu the model's undo manager.
        #expect(controller.window.undoManager === model.undoManager)

        controller.show()
        pump()
        #expect(controller.window.isVisible)

        // Typed AI fields commit when the window closes.
        model.endpointText = "https://example.com/v1"
        model.modelNameText = "typed-model"
        controller.window.close()
        pump()
        #expect(!controller.window.isVisible)
        #expect(model.settings.aiBaseURL == "https://example.com/v1")
        #expect(model.settings.aiModel == "typed-model")

        controller.show(settingID: "aiModel")
        pump()
        #expect(controller.window.isVisible)
        #expect(model.selectedTab == .models)
        #expect(model.highlightedID == "aiModel")
    }

    private func pump() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    }
}
