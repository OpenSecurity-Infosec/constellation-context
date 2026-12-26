import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// Board 4: the Vim page. See `BoardPictures.swift`.
@MainActor
@Suite(.serialized) struct EditorBoardPictures {
    @Test(.enabled(if: boardPicturesEnabled)) func board04VimPage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-board-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme, ContextSettings.shared.general.vimMode)
        defer {
            ContextSettings.shared.fontSize = saved.0
            ContextSettings.shared.colorTheme = saved.1
            ContextSettings.shared.general.vimMode = saved.2
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
        let window = controller.window
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent("Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\nweb app + VPN portal, **not** payroll\ntests after 8pm only\nsend the report to “Priya, not the board”\nwho owns the jump box? ask Tom")
        controller.render()
        controller.chrome.pointer(nil, height: boardWindowSize.height)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let tv = try #require(ContextTextView.active)
        window.makeFirstResponder(tv)
        tv.setVim(on: true)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        for key in VimEditor.keys("<Esc>6G0f”hvT“") { VimPage.event(key, in: window).map(tv.keyDown) }
        let url = try boardPicture(window, 4)
        #expect(FileManager.default.fileExists(atPath: url.path))
        window.appearance = nil
    }
}
