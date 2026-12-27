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

/// Board 1 with notes as they really are: marks in them, and made by the app.
/// Numbers from 101 are more pictures of board 1.
@MainActor
@Suite(.serialized) struct EditorNotePictures {
    static let kickoff = "# Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\nweb app + VPN portal, **not** payroll\ntests after 8pm only\nreport to Priya, not the board\nwho owns the jump box? ask To"
    static let obsidian = """
    # Larkspur findings

    Two of these chain together: the old VPN build **leaks its version**, and the reset link *never expires*. See [the statement of work](https://example.com/files/statement) and [[Rules of engagement|the rules]].

    ## Findings
    - [ ] Password reset link never expires
    - [x] Verbose error on `/login`
    1. Session survives sign-out

    ### Always check
    > Every finding has __evidence__

    ```sh
    # not a heading
    curl -I portal.example
    ```
    last line
    """

    func take(_ number: Int, size: CGFloat = 18, dark: Bool = true, open: (ContextWindowController) throws -> Void, then: (ContextTextView) -> Void = { _ in }) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-board-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            ContextSettings.shared.fontSize = saved.0
            ContextSettings.shared.colorTheme = saved.1
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.fontSize = size
        ContextSettings.shared.colorTheme = dark ? .navy : .paper
        ContextTheme.themeChanged()
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
        let window = controller.window
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        window.makeKeyAndOrderFront(nil)
        try open(controller)
        controller.render()
        controller.chrome.pointer(nil, height: boardWindowSize.height)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let tv = try #require(ContextTextView.active)
        window.makeFirstResponder(tv)
        then(tv)
        if dark {
            #expect(FileManager.default.fileExists(atPath: try boardPicture(window, number).path))
        } else {
            let folder = try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"])
            try windowPicture(window).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("board-\(number).png"))
        }
        window.appearance = nil
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board1WithMarks() throws {
        try take(101) { $0.newNoteWithText(Self.kickoff) }
    }

    /// Today's note, exactly as the app makes it.
    @Test(.enabled(if: boardPicturesEnabled)) func board1AsTheAppMakesIt() throws {
        for (number, size) in [(102, 18.0), (103, 22)] {
            try take(number, size: size) { $0.openDailyNote() }
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func aNoteFromObsidian() throws {
        try take(104) { $0.newNoteWithText(Self.obsidian) }
        try take(105, size: 22) { $0.newNoteWithText(Self.obsidian) }
        try take(106, dark: false) { $0.newNoteWithText(Self.obsidian) }
        // With the caret on the line with the links, which shows its marks.
        try take(107, open: { $0.newNoteWithText(Self.obsidian) }) { $0.setSelectedRange(NSRange(location: 60, length: 0)) }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func aTitleBeingTyped() throws {
        try take(109, open: { $0.newNote() }) { $0.insertText("# Larkspur kick", replacementRange: $0.selectedRange()) }
    }

    private func onTheBoard(_ body: () async throws -> Void) async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        useBoardLook()
        try await body()
    }

    /// Again just before a picture: another test can have changed the look.
    private func useBoardLook() {
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (18, .navy)
        ContextTheme.themeChanged()
    }

    /// The Library as it opens, which is for reading, and after ⌘E.
    @Test(.enabled(if: boardPicturesEnabled)) func theLibraryReadsAndEditsAlike() async throws {
        try await onTheBoard {
            let today = "# 2026-12-26\n\n" + Self.kickoff.split(separator: "\n").dropFirst().joined(separator: "\n")
            for (number, text) in [(110, Self.obsidian), (112, today), (114, "---\ntags: client\n---\n\n" + Self.kickoff)] {
                let desk = try Desk(text)
                defer { desk.close() }
                let tv = try desk.libraryView(), window = try #require(tv.window)
                window.styleMask.insert(.fullSizeContentView)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.appearance = NSAppearance(named: .darkAqua)
                window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
                for (offset, isEditing) in [(0, false), (1, true)] {
                    desk.model.editing = isEditing
                    desk.pump(0.4)
                    useBoardLook()
                    #expect(FileManager.default.fileExists(atPath: try boardPicture(window, number + offset).path))
                }
            }
        }
    }

    /// What an AI would change in lines with marks in them.
    @Test(.enabled(if: boardPicturesEnabled)) func heldEditsAmongMarks() async throws {
        try await onTheBoard {
            let desk = try Desk(Self.obsidian)
            defer { desk.close() }
            let tv = try desk.overlayView(), window = desk.controller.window
            window.appearance = NSAppearance(named: .darkAqua)
            window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
            desk.controller.chrome.pointer(nil, height: boardWindowSize.height)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            try desk.ask("t-a", agent: "Claude Code", [("the reset link *never expires*", "the reset link **stays valid**"), ("- [ ] Password reset link never expires", "- [ ] The password reset link never expires"), ("Always check", "Always check this")])
            await desk.settleHeld()
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "1. Session").location, length: 0))
            tv.scrollToBeginningOfDocument(nil)
            desk.pump(0.3)
            useBoardLook()
            #expect(FileManager.default.fileExists(atPath: try boardPicture(window, 116).path))
        }
    }
}
