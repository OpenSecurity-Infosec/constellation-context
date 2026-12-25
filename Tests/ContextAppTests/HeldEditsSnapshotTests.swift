import AppKit
@testable import ContextApp
import ContextStore
import Foundation
import Testing

/// Pictures of held edits, for a look by eye. Opt-in like `SnapshotTests`.
@MainActor
@Suite(.serialized) struct HeldEditsSnapshotTests {
    static let sample = """
    Sample findings
    Two of these chain together: the old build leaks its version, and the reset link never expires. Lead the report with that.
    - ask the team about scope
    - book the small room
    Write the summary last.

    Next steps
    The draft goes to the group on Friday.
    """

    @Test(.enabled(if: SnapshotTests.dir != nil)) func heldEdits() async throws {
        let desk = try Desk(Self.sample)
        defer { desk.close() }
        let tv = try desk.overlayView(), window = desk.controller.window
        window.setFrame(NSRect(x: 80, y: 80, width: 700, height: 620), display: true)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let path = try #require(desk.vault.relativePath(of: desk.url))
        try desk.ask("t-a", agent: "Claude Code", in: path, [
            ("the reset link never expires", "the reset link stays valid"), ("about scope", "about scope and dates"),
            ("Write the summary last.", "Write the summary first.\nKeep it to one page, with the two findings that matter and what to do about them.\nAsk for a review."),
        ])
        try desk.ask("t-b", agent: "Sample Agent", in: path, [("the small room", "a room"), ("on Friday", "on Monday morning")])
        await desk.settleHeld()
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: look)
            try SnapshotTests().snap(window, "40-held-\(name)")
            tv.heldPage?.choose(by: 1)
            try SnapshotTests().snap(window, "41-held-chosen-\(name)")
            tv.setVim(on: true)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            for key in VimEditor.keys("<Esc>3G$") { VimPage.event(key, in: window).map(tv.keyDown) }
            try SnapshotTests().snap(window, "42-held-vim-\(name)")
            tv.setVim(on: false)
        }
        window.setFrame(NSRect(x: 80, y: 80, width: 400, height: 620), display: true)
        try SnapshotTests().snap(window, "43-held-narrow")
        window.setFrame(NSRect(x: 80, y: 80, width: 700, height: 620), display: true)
        tv.heldPage?.keepTurn()
        await desk.settleHeld()
        try SnapshotTests().snap(window, "44-held-one-turn-kept")
        try desk.ask("t-c", agent: "Claude Code", in: path, [("Next steps", "Next steps for the group")], saving: .rightAway)
        desk.controller.openNotes.checkFiles()
        await desk.settleHeld()
        try SnapshotTests().snap(window, "45-held-saved")
    }
}
