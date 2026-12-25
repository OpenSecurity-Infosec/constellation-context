import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// Renders the real overlay and Library into PNGs for a visual check,
/// without Screen Recording permission (the windows belong to this
/// process). Opt-in: set CONTEXT_SNAPSHOT_DIR to a folder; skipped otherwise.
/// Uses a temp vault and a temp linked-vault registry.
@MainActor
@Suite(.serialized) struct SnapshotTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// Draws the whole window, title bar included, to `<dir>/<name>.png`.
    func snap(_ window: NSWindow, _ name: String) throws {
        guard let dir = Self.dir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pump(0.4)
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // In sRGB, so a color in a picture is the color in the design.
        let srgb = rep.converting(to: .sRGB, renderingIntent: .perceptual) ?? rep
        let png = try #require(srgb.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func tempWorkspace() -> Workspace {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-snap-\(UUID().uuidString)", isDirectory: true)
        return Workspace(vault: BaseVault(root: root))
    }

    @Test(.enabled(if: dir != nil)) func overlayStates() throws {
        let workspace = tempWorkspace()
        let controller = ContextWindowController(workspace: workspace, live: false)
        defer { controller.window.orderOut(nil) }
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 640, height: 460), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent("Weekly sync\nconfirm scope with design\ndeal stalls: get sales input\n\nmessaging rollout, are teams ready?")
        controller.render()
        try snap(controller.window, "01-overlay-rest")

        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        try snap(controller.window, "02-overlay-header")
        controller.chrome.pointer(nil, height: 460)

        _ = try workspace.apply(.createProject(name: "Launch"))
        controller.switchPad(.project("Launch"))
        controller.appendToCurrent("Launch\nship the zen canvas\nkeep files plain Markdown")
        controller.toggleInspector()
        try snap(controller.window, "03-overlay-inspector")
        controller.toggleInspector()
    }

    /// A page scrolled part of a line must not show through the header row.
    @Test func scrolledTextStaysBelowTheHeader() throws {
        let controller = ContextWindowController(workspace: tempWorkspace(), live: false)
        defer { controller.window.orderOut(nil) }
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 640, height: 460), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent((["Scratch"] + (1...60).map { "line number \($0)" }).joined(separator: "\n"))
        controller.render()
        pump(0.3)
        let tv = try #require(ContextTextView.active)
        let scroll = try #require(tv.enclosingScrollView)
        scroll.contentView.scroll(to: .zero)
        pump(0.1)
        let root = try #require(controller.window.contentView)
        func fromTop(_ view: NSView) -> CGFloat {
            let frame = view.convert(view.bounds, to: nil)
            return root.bounds.height - frame.maxY
        }
        #expect(abs(fromTop(scroll) - ZenMetrics.headerHeight) < 1)
        #expect(tv.textContainerOrigin.y >= ZenMetrics.headerFade)
        try snap(controller.window, "30-header-page-at-top")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 30))
        scroll.reflectScrolledClipView(scroll.contentView)
        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 460)
        try snap(controller.window, "31-header-page-scrolled")
        #expect(abs(fromTop(scroll) - ZenMetrics.headerHeight) < 1)

        // The last line still clears the note-position dots.
        func line(_ index: Int) throws -> NSRect {
            let onScreen = tv.firstRect(forCharacterRange: NSRange(location: index, length: 1), actualRange: nil)
            let window = try #require(tv.window)
            return tv.convert(window.convertFromScreen(onScreen), from: nil)
        }
        let text = tv.string as NSString
        tv.scrollToEndOfDocument(nil)
        pump(0.3)
        try snap(controller.window, "32-header-page-end")
        #expect(try tv.visibleRect.maxY - line(text.length - 1).maxY >= ZenMetrics.textBottomExtra)

        // Going up line by line, the caret's line never stops in the fade.
        tv.setSelectedRange(NSRange(location: text.length, length: 0))
        for _ in 0..<30 { tv.moveUp(nil) }
        pump(0.1)
        try snap(controller.window, "33-header-caret-up")
        #expect(try line(tv.selectedRange().location).minY - tv.visibleRect.minY >= ZenMetrics.headerFade - 1)
    }

    /// The header at rest, hovering on Scratch, hovering on a project, and the
    /// "What the AI gets" popover content, in light and dark.
    @Test(.enabled(if: dir != nil)) func headerTiles() throws {
        let workspace = tempWorkspace()
        let controller = ContextWindowController(workspace: workspace, live: false)
        defer { controller.window.orderOut(nil) }
        let window = controller.window
        window.setFrame(NSRect(x: 80, y: 80, width: 720, height: 480), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent("Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\nvendor portal login: password: hunter2-correct-horse")
        controller.render()
        _ = try workspace.apply(.createProject(name: "Larkspur"))
        let gets = AIGets(text: controller.note.text, textGuard: ContextWindowController.textGuard(workspace.vault))
        let popover = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 320, height: 240), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { popover.orderOut(nil) }
        popover.contentView = NSHostingView(rootView: AIGetsView(gets: gets).background(Color(nsColor: .windowBackgroundColor)))
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            popover.appearance = window.appearance
            controller.switchPad(.scratch)
            controller.chrome.pointer(nil, height: 480)
            try snap(window, "40-scratch-rest-\(look)")
            controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 480)
            try snap(window, "41-scratch-hover-\(look)")
            controller.switchPad(.project("Larkspur"))
            if !dark { controller.appendToCurrent("Rules of engagement\nweb app and VPN portal, not payroll\ntests after 8pm only") }
            controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 480)
            try snap(window, "42-project-hover-\(look)")
            controller.chrome.pointer(nil, height: 480)
            try snap(popover, "43-ai-gets-\(look)")
        }
        window.appearance = nil
    }

    @Test(.enabled(if: dir != nil)) func overlayMarkdown() throws {
        let controller = ContextWindowController(workspace: tempWorkspace(), live: false)
        defer { controller.window.orderOut(nil) }
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 640, height: 560), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent("""
        Scratch

        ### What
        A **bold** idea, an *aside*, some `code`, and ~~a dropped plan~~.

        ## Next
        - ask [[Design Review]] about scope
        - [ ] draft the brief
        - [x] book the room
        > Less is more.
        """)
        controller.render()
        try snap(controller.window, "07-overlay-markdown")
    }

    @Test(.enabled(if: dir != nil)) func vimModes() throws {
        let controller = ContextWindowController(workspace: tempWorkspace(), live: false)
        let window = controller.window
        defer { window.orderOut(nil) }
        window.setFrame(NSRect(x: 80, y: 80, width: 640, height: 460), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent("Sample kickoff\nthree of us on the call\nweb app and portal, **not** payroll\nsend the report to “Robin, not the board”\n\nwho owns the build box? 👍 ask")
        controller.render()
        pump(0.2)
        let tv = try #require(ContextTextView.active)
        window.makeFirstResponder(tv)
        tv.setVim(on: true)
        // A window of a test never gets the keyboard, so say that it did.
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        func press(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: window).map(tv.keyDown) } }
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: look)
            press("<Esc>gg0i")
            try snap(window, "20-vim-insert-\(name)")
            press("<Esc>3G0ci")
            try snap(window, "21-vim-normal-\(name)")
            press("<Esc>gg04l")
            try snap(window, "22-vim-normal-title-\(name)")
            press("4G0fRvt”o")
            try snap(window, "23-vim-visual-\(name)")
            press("<Esc>3GVj")
            try snap(window, "24-vim-visual-line-\(name)")
            press("<Esc>5G")
            try snap(window, "25-vim-empty-line-\(name)")
            press("Go<CR><Esc>")
            try snap(window, "29-vim-end-\(name)")
            press("uggP3G$")
            try snap(window, "30-vim-line-end-\(name)")
            press("uG$F👍qa/build")
            try snap(window, "26-vim-search-recording-\(name)")
            press("<Esc>qR")
            try snap(window, "27-vim-replace-\(name)")
            press("<Esc>")
            tv.vimStatus.message = "The macro took too long and was stopped"
            controller.aiState = .failed("Sample answer")
            controller.render()
            try snap(window, "28-vim-message-and-card-\(name)")
            controller.aiState = .idle
            controller.render()
        }
    }

    @Test(.enabled(if: dir != nil)) func libraryStates() throws {
        let workspace = tempWorkspace()
        _ = try workspace.apply(.createNote(.scratch, text: "Q4 planning notes\nconfirm scope\nrisks and owners"))
        _ = try workspace.apply(.createNote(.scratch, text: "Launch brief\nwho, what, when"))
        let registry = LinkedVaultRegistry(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("vaults-\(UUID().uuidString).json"))
        let model = LibraryModel(workspace: { workspace }, registry: registry)
        model.selection = model.items.first?.id
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        defer { window.orderOut(nil) }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = ContextTheme.editorBackground
        window.contentView = NSHostingView(rootView: LibraryView(model: model))
        window.makeKeyAndOrderFront(nil)
        try snap(window, "04-library-rest")

        model.pointer(CGPoint(x: 4, y: 300))
        try snap(window, "05-library-edge")

        model.reveal.openedNote()
        try snap(window, "06-library-note-opened")
    }

    // MARK: The canvas boards

    /// The window at the design's size and text size 18, with the board's own text.
    func boardWindow(text: String, theme: ColorTheme = .navy) -> ContextWindowController {
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = theme
        ContextTheme.themeChanged()
        let controller = ContextWindowController(workspace: tempWorkspace(), live: false)
        let window = controller.window
        window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 760), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent(text)
        controller.render()
        pump(0.5)
        return controller
    }

    static let board1 = """
    Larkspur kickoff
    Priya, Tom and Ada on the call
    start Jan 11, two weeks
    web app + VPN portal, not payroll
    tests after 8pm only
    report to Priya, not the board
    who owns the jump box? ask To
    """

    /// Board 1: where the title and each line sit, in points from the window's top left.
    @Test func pageSitsWhereBoardOneDrawsIt() throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        let controller = boardWindow(text: Self.board1)
        defer { controller.window.orderOut(nil) }
        let window = controller.window
        let content = try #require(window.contentView)
        #expect(abs(content.bounds.width - 1180) < 1.5 && abs(content.bounds.height - 760) < 1.5, "window is \(content.bounds.size)")
        let tv = try #require(ContextTextView.active)
        // The ink rows of the drawn window against the rows measured on the board
        // (the first row of ink of the title and of each body line, in points).
        let frame = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / Double(frame.bounds.width)
        func isInk(_ x: Int, _ y: Int, _ bg: NSColor) -> Bool {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
            return abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent) > 0.5
        }
        let bg = try #require(rep.colorAt(x: Int(100 * scale), y: Int(600 * scale))?.usingColorSpace(.deviceRGB))
        var starts: [Int] = []
        var inside = false
        for y in Int(40 * scale)..<Int(420 * scale) {
            let hit = (Int(260 * scale)..<Int(700 * scale)).contains { isInk($0, y, bg) }
            if hit && !inside { starts.append(Int((Double(y) / scale).rounded())) }
            inside = hit
        }
        let board = [102, 179, 217, 255, 293, 331]
        #expect(starts.count >= 6, "rows \(starts)")
        for (row, expected) in zip(starts, board) {
            #expect(abs(row - expected) <= 2, "ink starts at \(row), the board has \(expected); rows \(starts)")
        }
        let inset = tv.textContainerInset.width + tv.textContainerOrigin.x - tv.textContainerInset.width
        #expect(abs(tv.convert(NSPoint(x: tv.textContainerOrigin.x, y: 0), to: nil).x - 270) <= 2, "the column starts at 270; \(inset)")
        #expect(tv.insertionPointColor == ContextTheme.color(.accent))
    }

    /// The column is 640 wide at 18, grows with the text, and keeps 32 from the sides.
    @Test func columnScalesAndKeepsItsMargins() throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        let controller = boardWindow(text: Self.board1)
        defer { controller.window.orderOut(nil) }
        let tv = try #require(ContextTextView.active)
        func column() -> CGFloat { tv.bounds.width - 2 * tv.textContainerInset.width }
        #expect(abs(column() - 640) < 2)
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 500, height: 600), display: true)
        pump(0.3)
        tv.placePage()
        #expect(abs(tv.textContainerInset.width - 32) < 1.5, "never closer than 32: \(tv.textContainerInset.width)")
    }

    @Test(.enabled(if: dir != nil)) func boardsAndThemes() throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        do {
            let controller = boardWindow(text: Self.board1)
            defer { controller.window.orderOut(nil) }
            try snap(controller.window, "board1-scratch-navy")
        }
        do {
            let controller = boardWindow(text: """
            Larkspur kickoff
            Priya, Tom and Ada on the call
            start Jan 11, two weeks
            web app + VPN portal, not payroll
            tests after 8pm only
            send the report to “Priya, not the board”
            who owns the jump box? ask Tom
            """)
            defer { controller.window.orderOut(nil) }
            let window = controller.window
            let tv = try #require(ContextTextView.active)
            window.makeFirstResponder(tv)
            tv.setVim(on: true)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            for key in VimEditor.keys("<Esc>") { VimPage.event(key, in: window).map(tv.keyDown) }
            controller.chrome.pointer(CGPoint(x: 900, y: 10), height: 760)
            try snap(window, "board4-vim-navy")
        }
        for theme in ColorTheme.allCases {
            for dark in theme.followsSystem ? [false, true] : [true] {
                let controller = boardWindow(text: Self.board1, theme: theme)
                defer { controller.window.orderOut(nil) }
                controller.window.appearance = theme.followsSystem ? NSAppearance(named: dark ? .darkAqua : .aqua) : nil
                controller.chrome.pointer(CGPoint(x: 900, y: 10), height: 760)
                try snap(controller.window, "theme-\(theme.rawValue)-\(dark ? "dark" : "light")")
            }
        }
    }
}
