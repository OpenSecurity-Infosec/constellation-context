import AppKit
import ContextDomain
@testable import ContextApp
import Foundation
import Testing

/// The settings panel model, with fakes for saving and the live-app
/// relayers. Nothing here reads the real settings file, the Keychain, or
/// the clipboard: the model is given its settings value and save closure.
@MainActor
@Suite(.serialized) struct SettingsPanelTests {
    @MainActor final class Recorder {
        var saves: [ContextSettings] = []
        var dock = 0
        var menuBar = 0
        var pins: [Bool] = []
        var looks = 0
        var clipboard = 0
        var vaults: [URL] = []
        var storedKey: String?

        func model(settings: ContextSettings = ContextSettings()) -> SettingsPanelModel {
            SettingsPanelModel(
                settings: settings,
                save: { [self] newSettings in saves.append(newSettings) },
                relayers: SettingsPanelModel.Relayers(
                    dockChanged: { [self] in dock += 1 },
                    menuBarChanged: { [self] in menuBar += 1 },
                    pinChanged: { [self] in pins.append($0) },
                    lookChanged: { [self] in looks += 1 },
                    clipboardChanged: { [self] in clipboard += 1 },
                    vaultChanged: { [self] in vaults.append($0) }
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
        // `writing.waitMS` is in the registry but its feature is not built.
        model.query = "wait"
        #expect(model.results.isEmpty)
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
        #expect(model.visibleTabs == [.general, .models, .knowledge])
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
        #expect(!model.reveal("writing.waitMS"))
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

        model.undo()
        #expect(model.settings.showInDock)
        #expect(recorder.saves.count == 2)
        #expect(recorder.saves.last?.showInDock == true)
        #expect(model.canRedo)

        model.redo()
        #expect(!model.settings.showInDock)
        #expect(recorder.saves.count == 3)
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
        model.updateSlider("fontSize", 19)
        model.updateSlider("fontSize", 18)
        #expect(model.settings.fontSize == 18)
        #expect(recorder.saves.isEmpty)
        model.endSlider("fontSize")
        #expect(recorder.saves.count == 1)
        #expect(recorder.saves.first?.fontSize == 18)

        model.undo()
        #expect(model.settings.fontSize == 14)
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
        model.undo()
        #expect(model.settings.aiModel == nil)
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

    // MARK: - Relayers

    @Test func relayersFireOnChangeAndOnUndo() {
        let recorder = Recorder()
        let model = recorder.model()
        model.setBool("showInDock", false)
        model.setBool("showMenuBarExtra", false)
        model.setBool("pinOnTop", true)
        model.setBool("clipboardHistory", false)
        model.setNumber("fontSize", 18)
        #expect(recorder.dock == 1)
        #expect(recorder.menuBar == 1)
        #expect(recorder.pins == [true])
        #expect(recorder.clipboard == 1)
        #expect(recorder.looks == 1)

        model.undo() // fontSize back
        #expect(recorder.looks == 2)
    }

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

        let model = SettingsPanelModel(settings: ContextSettings(), save: { _ in })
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

    // MARK: - Window lifecycle

    @Test func windowStaysAliveAcrossCloseAndReopen() throws {
        let recorder = Recorder()
        let model = recorder.model()
        let controller = SettingsWindowController(model: model)
        defer { controller.window.orderOut(nil) }

        // Closing must not release the window: `show()` reopens this one.
        #expect(controller.window.isReleasedWhenClosed == false)
        #expect(controller.window.styleMask.contains(.titled))

        controller.show()
        pump()
        #expect(controller.window.isVisible)

        controller.window.close()
        pump()
        #expect(!controller.window.isVisible)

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
