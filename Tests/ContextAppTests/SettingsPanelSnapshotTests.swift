import AppKit
import ContextDomain
@testable import ContextApp
import Foundation
import SwiftUI
import Testing

/// Renders the settings panel's General and Models tabs to PNGs in light
/// and dark, offscreen. Opt-in: set CONTEXT_SNAPSHOT_DIR (as the overlay
/// snapshots do); skipped otherwise. Uses a fake save closure and fake
/// API-key storage, so nothing touches the real settings file or Keychain.
@MainActor
@Suite(.serialized) struct SettingsPanelSnapshotTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func snap(_ window: NSWindow, _ name: String) throws {
        guard let dir = Self.dir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pump(0.4)
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func makeWindow(tab: SettingTab) -> (NSWindow, SettingsPanelModel) {
        var settings = ContextSettings()
        settings.fontSize = 18
        settings.clipboardHistory = true
        let model = SettingsPanelModel(
            settings: settings,
            save: { _ in },
            relayers: SettingsPanelModel.Relayers(
                dockChanged: {},
                menuBarChanged: {},
                pinChanged: { _ in },
                lookChanged: {},
                clipboardChanged: {},
                vaultChanged: { _ in }
            )
        )
        model.selectedTab = tab
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 640, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        window.contentView = NSHostingView(rootView: SettingsPanelView(
            model: model,
            aiLoadKey: { nil },
            aiStoreKey: { _ in }
        ))
        return (window, model)
    }

    @Test(.enabled(if: dir != nil)) func generalAndModelsLightAndDark() throws {
        for (tab, tabName) in [(SettingTab.general, "general"), (SettingTab.models, "models")] {
            let (window, _) = makeWindow(tab: tab)
            defer { window.orderOut(nil) }
            window.makeKeyAndOrderFront(nil)

            window.appearance = NSAppearance(named: .aqua)
            try snap(window, "settings-\(tabName)-light")

            window.appearance = NSAppearance(named: .darkAqua)
            try snap(window, "settings-\(tabName)-dark")
        }
    }
}
