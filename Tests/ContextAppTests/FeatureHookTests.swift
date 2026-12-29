import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// Switches kept in memory, so no test reads or writes the real settings.
@MainActor
final class MemorySwitches {
    var values: [MoreSwitch: Bool]
    var writes: [(MoreSwitch, Bool)] = []
    init(_ values: [MoreSwitch: Bool] = [.vim: false, .typewriter: false, .spelling: true]) { self.values = values }
    var switches: MoreSwitches {
        MoreSwitches(read: { self.values[$0] ?? false }, write: { self.values[$0] = $1; self.writes.append(($0, $1)) })
    }
}

@MainActor
private enum TestFeature: Feature {
    static func install(_ host: FeatureHost) {
        host.addWindowMenuItem(FeatureMenuItem(id: "test.window", title: "Test Window Item") { _ in })
        host.addNoteMenuItem(FeatureMenuItem(id: "test.note", title: "Test Note Item", places: [.canvas]) { _ in })
        host.addHeaderTile(FeatureTile(id: "test.tile", icon: .share, label: "Test Tile") { _ in })
    }
}

@MainActor
@Suite(.serialized) struct FeatureHookTests {
    func pump(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    func makeController() -> ContextWindowController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-feat-\(UUID().uuidString)", isDirectory: true)
        return ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
    }

    @Test func theFeaturesAddOnlyWhatIsKnown() {
        #expect(FeatureRegistry.all.count == 17)
        let host = FeatureRegistry.makeHost()
        // Ask, the live map and the lens each put one item in the Window menu.
        #expect(host.windowMenuItems.map(\.id).filter { ![AskFeature.menuID, MapFeature.menuID, LensFeature.menuID].contains($0) }.isEmpty)
        // Packs, copies and Fill in put an item in the Note menu, and Stretch its one in Edit.
        #expect(host.noteMenuItems.map(\.id).filter { ![PackFeature.menuID, WriterFeature.menuID, CopyFeature.menuID, FillInFeature.menuID].contains($0) }.isEmpty)
        #expect(host.editMenuItems.map(\.id).filter { $0 != StretchFeature.menuID }.isEmpty)
        #expect(host.headerTiles.isEmpty && host.editorExtensions.isEmpty)
    }

    /// Built and tested, and not in the app yet.
    @Test func fillInIsHeldBack() {
        let host = FeatureRegistry.makeHost()
        #expect(!host.noteMenuItems.contains { $0.id == FillInFeature.menuID } && host.promptCommands.isEmpty)
    }

    @Test func aStubFeatureAddsAWindowItemWhichIsFound() throws {
        let delegate = ContextAppDelegate()
        let menu = delegate.buildMenu()
        let window = menu.items.compactMap(\.submenu).first { $0.title == "Window" }
        let base = window?.items.count ?? 0
        let host = FeatureRegistry.makeHost([TestFeature.self])
        delegate.refreshFeatureItems(in: window!, from: host.windowMenuItems)
        #expect(window?.items.count == base + 1)
        #expect(window?.item(withTitle: "Test Window Item") != nil)
        // Again: replaced, not stacked. And with none, as built.
        delegate.refreshFeatureItems(in: window!, from: host.windowMenuItems)
        #expect(window?.items.count == base + 1)
        delegate.refreshFeatureItems(in: window!, from: [])
        #expect(window?.items.count == base)
    }

    @Test func noteItemsFollowTheirPlacesAndTilesWidenTheHeader() {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        let before = controller.noteMenuItems(for: .menuBar).map(\.title)
        TestFeature.install(controller.features)
        #expect(controller.noteMenuItems(for: .canvas).map(\.title).contains("Test Note Item"))
        #expect(!controller.noteMenuItems(for: .menuBar).map(\.title).contains("Test Note Item"))
        #expect(controller.noteMenuItems(for: .menuBar).map(\.title) == before)
        #expect(controller.features.headerTiles.map(\.id) == ["test.tile"])
    }

    @Test func aWindowOfAFeatureOpensOnceAndIsForgottenWhenClosed() {
        let windows = FeatureWindows()
        var made = 0
        func make() -> NSWindow {
            made += 1
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.titled, .closable], backing: .buffered, defer: true)
            w.isReleasedWhenClosed = false
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            return w
        }
        let first = windows.show(id: "w", make: make)
        defer { first.close() }
        #expect(windows.show(id: "w", make: make) === first && made == 1)
        first.close()
        pump(0.1)
        #expect(!windows.isOpen("w"))
    }

    @Test func theAIGetsKeyIsOptionCommandIAndTheInspectorHasNone() throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        let items = controller.noteMenuItems(for: .menuBar)
        let gets = try #require(items.first { $0.accessibilityIdentifier() == "note.aiGets" })
        #expect(gets.keyEquivalent == "i" && gets.keyEquivalentModifierMask == [.command, .option])
        let inspector = try #require(items.first { $0.accessibilityIdentifier() == "note.inspector" })
        #expect(inspector.keyEquivalent == "")
    }

    @Test func theMorePanelOpensFromTheTileAndKeepsTheHeaderDrawn() {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        #expect(!controller.chrome.morePanel)
        controller.toggleMorePanel()
        #expect(controller.chrome.morePanel && controller.chrome.header)
        controller.chrome.pointer(nil, height: 480)
        #expect(controller.chrome.header, "the tile stays drawn while its panel is open")
        controller.toggleMorePanel()
        #expect(!controller.chrome.morePanel && !controller.chrome.header)
    }

    @Test func theSwitchesReadAndWriteThroughTheirOwnStore() {
        let memory = MemorySwitches()
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        controller.moreSwitches = memory.switches
        controller.moreSwitches.write(.typewriter, true)
        #expect(memory.values[.typewriter] == true && memory.writes.count == 1)
        #expect(MoreSwitch.allCases.map(\.rawValue) == ["general.vimMode", "general.typewriterScroll", "general.spelling"])
    }

    @Test func escClosesTheMorePanelWhileTheEditorHasFocus() throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        controller.window.makeKeyAndOrderFront(nil)
        controller.render()
        pump(0.2)
        controller.toggleMorePanel()
        pump(0.2)
        let text = try #require(controller.window.firstResponder as? ContextTextView)
        let esc = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: controller.window.windowNumber, context: nil,
                                                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                isARepeat: false, keyCode: 53))
        #expect(controller.chrome.morePanel)
        text.keyDown(with: esc)
        #expect(!controller.chrome.morePanel)
    }

    @Test func onlySwitchesThatDoSomethingAreShown() {
        #expect(MoreSwitch.shown == [.vim, .typewriter, .spelling], "all three act: see EditorExtensionTests")
    }

    // MARK: Board 4

    @Test(.enabled(if: boardPicturesEnabled)) func board04Vim() throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme, VimSwitch.isOn)
        defer {
            ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1
            VimSwitch.isOn = saved.2; ContextTheme.themeChanged()
        }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        VimSwitch.isOn = true
        let controller = makeController()
        controller.moreSwitches = MemorySwitches([.vim: true, .typewriter: false, .spelling: true]).switches
        let window = controller.window
        defer { window.orderOut(nil) }
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent("Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\nweb app + VPN portal, not payroll\ntests after 8pm only\nsend the report to \"Priya, not the board\"\nwho owns the jump box? ask Tom")
        controller.render()
        controller.chrome.morePanel = true
        let url = try boardPicture(window, 4)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
