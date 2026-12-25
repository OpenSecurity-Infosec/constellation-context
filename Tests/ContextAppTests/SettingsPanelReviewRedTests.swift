import ContextDomain
@testable import ContextApp
import Foundation
import Testing

/// Temporary red tests for the N2 review, written against the old model
/// API. Replaced by store-based tests in SettingsPanelTests after the fix.
@MainActor
@Suite(.serialized) struct SettingsPanelReviewRedTests {
    final class Box {
        var current = ContextSettings()
    }

    @Test func relayerSeesTheNewValue() {
        let box = Box()
        var seen: [Bool] = []
        let model = SettingsPanelModel(
            settings: box.current,
            save: { box.current = $0 },
            relayers: SettingsPanelModel.Relayers(
                dockChanged: { seen.append(box.current.showInDock) },
                menuBarChanged: {},
                pinChanged: { _ in },
                lookChanged: {},
                clipboardChanged: {},
                vaultChanged: { _ in }
            )
        )
        model.setBool("showInDock", false)
        #expect(seen == [false])
    }

    @Test func externalFieldSurvivesBetweenPanelChanges() {
        let box = Box()
        let model = SettingsPanelModel(
            settings: box.current,
            save: { box.current = $0 }
        )
        model.setBool("showInDock", false)
        // Inspector / switchVault lands a change in the shared store.
        box.current.lastExportDirectory = "/tmp/elsewhere"
        box.current.baseVaultPath = "/tmp/other-vault"
        model.setBool("pinOnTop", true)
        #expect(box.current.lastExportDirectory == "/tmp/elsewhere")
        #expect(box.current.baseVaultPath == "/tmp/other-vault")
    }

    @Test func nonHTTPSEndpointIsRefused() {
        let box = Box()
        let model = SettingsPanelModel(settings: box.current, save: { box.current = $0 })
        model.setAIBaseURL("not a url at all")
        #expect(box.current.aiBaseURL == nil)
    }
}
