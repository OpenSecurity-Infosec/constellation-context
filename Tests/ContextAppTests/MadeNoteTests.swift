import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// Board 13: a note an AI made, on the overlay's page.
@MainActor
@Suite(.serialized) struct MadeNoteTests {
    static let header = """
    ---
    tags: [vpn]
    custom:   "kept as it is"
    made_from:
      - "[[Files/VPN portal.png]]"
      - "[[Boards/Larkspur network.excalidraw]]"
      - "[[Scratch/Larkspur kickoff]]"
    opened_by: Servitor
    request: Write up the Larkspur VPN and open it.
    ---

    """
    static let body = """
    Larkspur VPN
    Gateway 9.1.4, build 2207. The version shows on the sign-in page.
    Reached from guest Wi-Fi. The admin page answers there too.
    Tom owns the jump box and sends access by Jan 8.
    Not checked yet: whether build 2207 is still supported.

    """
    static var length: Int { (header as NSString).length }

    func desk(_ text: String = header + body) throws -> Desk {
        let desk = try Desk(text, named: "Larkspur VPN")
        let vault = desk.vault
        for folder in ["Files", "Boards", ".hidden"] {
            try FileManager.default.createDirectory(at: vault.root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: vault.root.appendingPathComponent("Files/VPN portal.png"))
        try Data(#"{"type":"excalidraw","version":2,"elements":[]}"#.utf8).write(to: vault.root.appendingPathComponent("Boards/Larkspur network.excalidraw"))
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "kickoff")) else { throw WorkspaceError.noSuchNote }
        try desk.workspace.apply(.renameNote(.scratch, id: id, name: "Larkspur kickoff"))
        return desk
    }

    func open(_ desk: Desk, by name: String? = "Servitor") throws -> ContextTextView {
        #expect(desk.controller.showNote(path: "Scratch/Larkspur VPN.md", openedBy: name))
        let tv = try desk.overlayView()
        desk.pump(0.2)
        return tv
    }

    // MARK: - Reading the front matter

    @Test func originIsReadFromTheFrontMatter() throws {
        let origin = try #require(NoteOrigin((Self.header + Self.body) as NSString))
        #expect(origin.maker == "Servitor")
        #expect(origin.request == "Write up the Larkspur VPN and open it.")
        #expect(origin.sources == ["Files/VPN portal.png", "Boards/Larkspur network.excalidraw", "Scratch/Larkspur kickoff"])
        #expect(origin.headerLength == Self.length)
        #expect(NoteOrigin("---\nmade_from: [[Scratch/a]]\n---\nx" as NSString)?.sources == ["Scratch/a"])
        #expect(NoteOrigin("---\nmade_from: \"[[Scratch/a]]\"\n---\nx" as NSString)?.sources == ["Scratch/a"])
    }

    @Test(arguments: [
        "", "plain", "---\ntags: [a]\n---\nbody", "opened_by: Servitor", "---\nopened_by: Servitor\nno end",
        "---\nopened_by: Servitor\n---", "---\nopened_by:\n---\nbody", "---\nrequest: mine\n---\nbody", "\n---\nopened_by: x\n---\n",
    ]) func ordinaryNotesHideNothing(_ text: String) {
        #expect(NoteOrigin.hiddenLength(in: text as NSString) == 0)
    }

    // MARK: - The page

    @Test func lookingAtThePageExcludesCollapsedMetadata() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        let range = NSRange(location: 0, length: (tv.string as NSString).length)
        tv.setSelectedRange(NSRange(location: Self.length, length: 8))
        let text = try #require(PageRequests.shareableText(tv, visible: range))
        #expect(text.shown == Self.body && text.selection == "Larkspur")
        let layout = try #require(tv.textLayoutManager)
        let reading = try #require(PageRequests.picture(desk.controller, "Scratch/Larkspur VPN.md", "test"))
        #expect(reading.selection == "Larkspur" && !reading.picture.isEmpty && tv.textLayoutManager === layout)
        #expect(PageRequests.shareableText(tv, visible: NSRange(location: 0, length: Self.length)) == nil)
    }

    /// Nothing can be blacked out on a picture, so none goes.
    @Test func aPageWithAPasswordIsNotShared() throws {
        for text in ["Larkspur\n\nThe wifi password is sunflower.\n", "Larkspur\n\nThe wifi password is **sunflower**.\n"] {
            let desk = try Desk(text)
            defer { desk.close() }
            let tv = try desk.overlayView()
            #expect(PageRequests.shareableText(tv, visible: NSRange(location: 0, length: (text as NSString).length)) == nil)
            #expect(PageRequests.shareableText(tv, visible: NSRange(location: 0, length: 9))?.shown == "Larkspur\n")
        }
    }

    @Test func frontMatterTakesNoRoomAndTheTextIsWhole() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        #expect(tv.string == Self.header + Self.body)
        #expect(tv.collapsedHeader == Self.length)
        #expect(tv.selectedRange() == NSRange(location: (tv.string as NSString).length, length: 0))
        let title = try #require(tv.rect(forCharacterRange: NSRange(location: Self.length, length: 8)))
        let font = tv.textStorage?.attribute(.font, at: Self.length, effectiveRange: nil) as? NSFont
        #expect(font?.pointSize == ContextTheme.titleFont.pointSize)
        // As high as on a page that has no front matter.
        let plain = try Desk(Self.body)
        defer { plain.close() }
        plain.controller.window.setFrame(desk.controller.window.frame, display: true)
        let other = try plain.overlayView()
        plain.pump(0.2)
        let same = try #require(other.rect(forCharacterRange: NSRange(location: 0, length: 8)))
        #expect(abs(title.minY - same.minY) < 1, "\(title) \(same) \(tv.headerRoom)")
        #expect(try desk.file() == Self.header + Self.body)
    }

    @Test func onlyOneHeaderAndTheTitleKeepsItsMarkdown() async throws {
        let text = Self.header + "\n# A **strong** title\n\nBody\n"
        let desk = try desk(text)
        defer { desk.close() }
        let tv = try open(desk), storage = try #require(tv.textStorage)
        let tables = try #require(tv.extensions.compactMap { $0 as? NoteTableExtension }.first)
        let title = Self.length + 1, strong = (text as NSString).range(of: "strong").location
        func checkType() throws {
            let font = try #require(storage.attribute(.font, at: strong, effectiveRange: nil) as? NSFont)
            #expect(font.pointSize == ContextTheme.titleFont.pointSize && font != ContextTheme.titleFont)
            #expect(storage.attribute(.quietMark, at: title, effectiveRange: nil) != nil)
            #expect(storage.attribute(.quietMark, at: strong - 1, effectiveRange: nil) != nil)
        }
        #expect(tables.properties.isHidden && tables.parts.properties.isEmpty)
        #expect(tv.sourcesRow?.buttons.count == 3 && tv.quiet.hides(title))
        try checkType()
        tv.setSelectedRange(NSRange(location: strong, length: 0))
        desk.pump(0.1)
        #expect(!tv.quiet.hides(title))
        try desk.ask("t-1", [(find: "tags: [vpn]", replace: "tags: [vpn, new]")])
        await desk.settleHeld()
        #expect(tv.collapsedHeader == 0)
        try checkType()
        tv.heldPage?.undoTurn()
        await desk.settleHeld()
        #expect(tv.collapsedHeader == Self.length && tables.properties.isHidden)
        try checkType()
        #expect(tv.string == text)
        #expect(try desk.file() == text)
        desk.type("very ", into: tv)
        #expect(tv.string.contains("**very strong**"))
        try checkType()
    }

    @Test func aHeldHeaderKeepsTheVisibleBodyInPlace() async throws {
        let text = Self.header + (1...120).map { "Line \($0)\n" }.joined()
        let desk = try desk(text)
        defer { desk.close() }
        let tv = try open(desk), clip = try #require(tv.enclosingScrollView?.contentView)
        let index = (text as NSString).range(of: "Line 60").location
        tv.setSelectedRange(NSRange(location: index, length: 0))
        tv.scroll(index, to: 110)
        desk.pump(0.15)
        func y() throws -> CGFloat { try #require(tv.top(of: index)) - clip.bounds.minY }
        let initial = try y()
        try #require(clip.bounds.minY > 0 && (0..<clip.bounds.height).contains(initial))
        try desk.ask("t-1", [(find: "tags: [vpn]", replace: "tags: [vpn, new]")])
        await desk.settleHeld()
        #expect(tv.collapsedHeader == 0)
        #expect(abs(try y() - initial) <= 1)
        tv.heldPage?.undoTurn()
        await desk.settleHeld()
        #expect(tv.collapsedHeader == Self.length)
        #expect(abs(try y() - initial) <= 1)
        #expect(tv.selectedRange().location == index)
    }

    @Test func vimCannotDeleteCollapsedOrdinaryPropertiesFromTheBody() throws {
        let text = "---\nprivate: true\n---\nTitle\nBody"
        let desk = try desk(text)
        defer { desk.close() }
        let tv = try open(desk, by: nil)
        tv.setVim(on: true)
        let board = NSPasteboard(name: NSPasteboard.Name("context-properties-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        tv.vim?.pasteboard = board
        try #require(tv.textStorage?.attribute(.collapsedSource, at: 0, effectiveRange: nil) != nil)
        for key in VimEditor.keys("<Esc>dgg") { VimPage.event(key, in: desk.controller.window).map(tv.keyDown) }
        #expect(tv.string == text && tv.stepCount == 0)
        for key in VimEditor.keys("gg") { VimPage.event(key, in: desk.controller.window).map(tv.keyDown) }
        desk.pump(0.1)
        #expect(tv.selectedRange().location == 0)
        #expect(tv.textStorage?.attribute(.collapsedSource, at: 0, effectiveRange: nil) == nil)
        #expect(try desk.file() == text)
    }

    @Test(arguments: ["\n\nA **strong** title", "\n\n**strong** title", "# A **strong** title\n---"])
    func revealingAnAttributedHeaderKeepsTheTitle(title: String) throws {
        let text = "---\nopened_by: A\n...\n" + title + "\nBody"
        let desk = try desk(text)
        defer { desk.close() }
        let tv = try open(desk), storage = try #require(tv.textStorage)
        let strong = (text as NSString).range(of: "strong").location
        let body = (text as NSString).range(of: "Body").location
        tv.setVim(on: true)
        for position in [body, 0, body] {
            tv.setSelectedRange(NSRange(location: position, length: 0))
            desk.pump(0.1)
            #expect((tv.collapsedHeader == 0) == (position == 0))
            let font = try #require(storage.attribute(.font, at: strong, effectiveRange: nil) as? NSFont)
            #expect(font.pointSize == ContextTheme.titleFont.pointSize && font != ContextTheme.titleFont)
            #expect(storage.attribute(.quietMark, at: strong - 1, effectiveRange: nil) != nil)
            #expect(storage.attribute(.font, at: body, effectiveRange: nil) as? NSFont == ContextTheme.bodyFont)
        }
    }

    @Test func ordinaryFrontMatterStaysOnThePage() throws {
        let text = "---\ntags: [a]\n---\nBody\n"
        let desk = try desk(text)
        defer { desk.close() }
        let tv = try open(desk, by: nil)
        #expect(tv.collapsedHeader == 0 && tv.sourcesRow == nil)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(tv.selectedRange().location == 0)
        tv.selectAll(nil)
        #expect(tv.selectedRange().length == (text as NSString).length)
    }

    @Test func typingAndUndoKeepTheFrontMatter() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        desk.type("More", into: tv)
        #expect(tv.string == Self.header + Self.body + "More")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(tv.selectedRange().location == Self.length)
        for step in [#selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)), #selector(NSResponder.deleteToBeginningOfParagraph(_:))] {
            tv.doCommand(by: step)
            #expect(tv.string == Self.header + Self.body + "More")
        }
        for step in [#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveToBeginningOfDocument(_:))] {
            tv.doCommand(by: step)
            #expect(tv.selectedRange() == NSRange(location: Self.length, length: 0))
        }
        desk.type("A ", into: tv)
        #expect(tv.string == Self.header + "A " + Self.body + "More")
        tv.selectAll(nil)
        #expect(tv.selectedRange().location == Self.length)
        tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(tv.string == Self.header)
        desk.type("New", into: tv)
        #expect(tv.string == Self.header + "New")
        #expect(tv.collapsedHeader == Self.length)
        for _ in 0..<20 where tv.undoManager?.canUndo == true { tv.undoManager?.undo() }
        #expect(tv.string == Self.header + Self.body)
        desk.controller.flushNow()
        desk.time.pass(5)
        #expect(try desk.file() == Self.header + Self.body)
    }

    @Test func commandsWorkOnTheBodyOnly() throws {
        let desk = try desk(Self.header + "one\ntwo\n::list")
        defer { desk.close() }
        let tv = try open(desk)
        let end = (tv.string as NSString).length
        desk.controller.runSlashCommand(name: "list", tokenRange: NSRange(location: end - 6, length: 6))
        #expect(tv.string.hasPrefix(Self.header))
        #expect(tv.string != Self.header + "one\ntwo\n::list")
        #expect(!tv.string.dropFirst(Self.header.count).contains("opened_by"))
    }

    @Test func changesFromElsewhereKeepTheCaretInTheBody() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        tv.setSelectedRange(NSRange(location: Self.length + 3, length: 0))
        let next = Self.header.replacingOccurrences(of: "tags: [vpn]", with: "tags: [vpn, more, words]\nextra: 1")
        tv.show(next + Self.body, asStep: false)
        #expect(tv.string == next + Self.body)
        #expect(tv.selectedRange().location == (next as NSString).length + 3)
        #expect(tv.collapsedHeader == (next as NSString).length)
    }

    @Test func vimShowsTheFrontMatterWhenTheCaretGoesThere() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        tv.setVim(on: true)
        let board = NSPasteboard(name: NSPasteboard.Name("context-made-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        tv.vim?.pasteboard = board
        for key in VimEditor.keys("<Esc>dgg") { VimPage.event(key, in: desk.controller.window).map(tv.keyDown) }
        #expect(tv.string == Self.header + Self.body, "what isn't shown can't be deleted")
        for key in VimEditor.keys("ggdd") { VimPage.event(key, in: desk.controller.window).map(tv.keyDown) }
        #expect(tv.string == Self.header + Self.body && tv.stepCount == 0)
        desk.pump(0.1)
        #expect(tv.selectedRange().location == 0 && tv.collapsedHeader == 0)
        for key in VimEditor.keys("G") { VimPage.event(key, in: desk.controller.window).map(tv.keyDown) }
        desk.pump(0.1)
        #expect(tv.collapsedHeader == Self.length)
        tv.setVim(on: false)
        #expect(tv.string == Self.header + Self.body)
    }

    @Test func aHeldChangeInTheFrontMatterIsSeen() async throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        try desk.ask("t-1", [(find: "tags: [vpn]", replace: "tags: [vpn, new]")])
        await desk.settleHeld()
        #expect(tv.held?.marks.count == 1)
        #expect(tv.collapsedHeader == 0)
        tv.selectAll(nil)
        try #require(tv.selectedRange().location == 0)
        tv.heldPage?.undoTurn()
        await desk.settleHeld()
        #expect(tv.collapsedHeader == Self.length)
        #expect(tv.selectedRange() == NSRange(location: Self.length, length: (Self.body as NSString).length))
        #expect(try desk.file() == Self.header + Self.body)
    }

    // MARK: - Made from

    @Test func sourcesLieBelowTheTextAndAreLinks() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        tv.layoutSubtreeIfNeeded()
        let row = try #require(tv.sourcesRow)
        #expect(row.buttons.map(\.link.name) == ["VPN portal.png", "Larkspur network", "Larkspur kickoff"])
        #expect(row.buttons.map(\.link.kind) == [.image, .board, .note])
        #expect(row.buttons.allSatisfy { $0.isEnabled })
        func last() -> CGFloat { tv.top(of: (tv.string as NSString).length) ?? .infinity }
        #expect(row.frame.minY > last() + 20)
        #expect(tv.frame.height >= row.frame.maxY)
        // It goes down as the note grows, also past the window's bottom.
        for _ in 0..<40 { tv.insertText("line\n", replacementRange: tv.selectedRange()) }
        desk.pump(0.1)
        #expect(row.frame.minY > last() + 20)
        #expect(tv.frame.height >= row.frame.maxY)
        // Every link is inside a narrow page.
        desk.controller.window.setFrame(NSRect(x: 80, y: 80, width: 380, height: 400), display: true)
        desk.pump(0.2)
        #expect(row.buttons.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= row.bounds.width && $0.frame.maxY <= row.bounds.height })
        for (a, b) in zip(row.buttons, row.buttons.dropFirst()) { #expect(!a.frame.intersects(b.frame)) }
        #expect(!tv.string.contains("Made from"))
    }

    // Exercise target/action directly. performClick spins a nested AppKit
    // event loop while unrelated window tests are using the same process.
    private func press(_ button: SourceButton) throws {
        try #require(button.isEnabled)
        let target = try #require(button.target)
        let action = try #require(button.action)
        try #require(button.sendAction(action, to: target))
    }

    @Test func pressingASourceOpensIt() throws {
        let desk = try desk()
        defer { desk.close(); desk.controller.library.window?.orderOut(nil) }
        let tv = try open(desk)
        let row = try #require(tv.sourcesRow)
        try press(row.buttons[0])
        #expect(desk.controller.library.model?.selection == .file("Files/VPN portal.png"))
        try press(row.buttons[1])
        #expect(desk.controller.library.model?.selection == .file("Boards/Larkspur network.excalidraw"))
        #expect(desk.controller.opener != nil, "the note is still on the page")
        try press(row.buttons[2])
        #expect(desk.controller.note.text == "kickoff")
        #expect(desk.controller.opener == nil)
        desk.pump(0.1)
        #expect(tv.sourcesRow == nil)
    }

    @Test func aSourceThatIsGoneIsSaidToBe() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        var said: String?
        desk.controller.missingNoteAlert = { said = $0 }
        try FileManager.default.removeItem(at: desk.vault.root.appendingPathComponent("Files/VPN portal.png"))
        try press(#require(tv.sourcesRow?.buttons.first))
        #expect(said == "That file isn't in Context anymore.")
    }

    @Test func linksNeverLeadOutOfTheVault() throws {
        let desk = try desk()
        defer { desk.close() }
        let vault = desk.vault, files = FileManager.default
        let outside = files.temporaryDirectory.appendingPathComponent("ctx-outside-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: outside) }
        try "secret".write(to: outside.appendingPathComponent("secret.md"), atomically: true, encoding: .utf8)
        try "hidden".write(to: vault.root.appendingPathComponent(".hidden/a.md"), atomically: true, encoding: .utf8)
        try files.createSymbolicLink(at: vault.root.appendingPathComponent("Files/way out.md"), withDestinationURL: outside.appendingPathComponent("secret.md"))
        try files.createSymbolicLink(at: vault.root.appendingPathComponent("Files/folder"), withDestinationURL: outside)
        try files.createSymbolicLink(at: vault.root.appendingPathComponent("Files/inner.md"), withDestinationURL: vault.root.appendingPathComponent(".hidden/a.md"))
        for bad in [outside.path + "/secret.md", "../" + outside.lastPathComponent + "/secret.md", "Files/../../x", "Files/way out", "Files/folder/secret",
                    "Files/inner", ".hidden/a", "Clipboard/x", "Files", "https://example.com", "file:///etc/hosts", "Files/none.png", ""] {
            #expect(SourceLink.find(bad, in: vault).path == nil, "\(bad)")
        }
        #expect(SourceLink.find("Scratch/Larkspur kickoff|the call", in: vault).path == "Scratch/Larkspur kickoff.md")
        #expect(SourceLink.find("Scratch/Larkspur kickoff#start", in: vault).path == "Scratch/Larkspur kickoff.md")
    }

    // MARK: - Opened by

    @Test func theOpenerIsOnlyWhoAskedAndGoesWithTheNote() throws {
        let desk = try desk()
        defer { desk.close() }
        let controller = desk.controller
        _ = try open(desk, by: nil)
        #expect(controller.opener == nil, "made by Servitor, but not opened by it")
        #expect(controller.showNote(path: "Scratch/Larkspur VPN.md", openedBy: " \n "))
        #expect(controller.opener == nil)
        #expect(controller.showNote(path: "Scratch/Larkspur VPN.md", openedBy: "Other\nApp"))
        #expect(controller.opener?.name == "Other App")
        controller.missingNoteAlert = { _ in }
        #expect(!controller.showNote(path: "Scratch/None.md", openedBy: "X"))
        #expect(controller.opener?.name == "Other App", "the note on the page is still the same")
        controller.show()
        #expect(controller.opener != nil)
        controller.newNote()
        #expect(controller.opener == nil)
        #expect(controller.openNote(path: "Scratch/Larkspur VPN.md"))
        #expect(controller.opener == nil, "coming back is not being opened by it")
    }

    @Test func thePageEndsAboveThePill() throws {
        let desk = try desk()
        defer { desk.close() }
        let tv = try open(desk)
        let scroll = try #require(tv.enclosingScrollView), window = desk.controller.window
        let room = try #require(desk.controller.openerRoom)
        #expect(abs(scroll.convert(scroll.bounds, to: nil).minY - room) < 1)
        desk.controller.showNote(path: "Scratch/Larkspur VPN.md")
        desk.pump(0.2)
        #expect(scroll.convert(scroll.bounds, to: nil).minY < 1)
        #expect(window.isVisible)
    }

    @Test func thePromptClearsBothTheOpenerAndHeldChanges() async throws {
        let desk = try desk()
        defer { desk.close() }
        _ = try open(desk)
        let box = desk.controller.prompt, held = desk.controller.editor.held
        let room = try #require(desk.controller.openerRoom)
        box.open()
        func bottom() throws -> CGFloat {
            let overlay = try #require(box.overlay)
            overlay.layoutSubtreeIfNeeded()
            return try #require(overlay.hosting).frame.minY + PromptBox.bleed
        }
        #expect(try abs(bottom() - room) < 1)
        try desk.ask("t-1", [(find: "guest Wi-Fi", replace: "the guest network")])
        await desk.settleHeld()
        #expect(held.rows == 1)
        #expect(try bottom() >= room + HeldRow.room(1))
        held.keepTurn()
        await desk.settleHeld()
        #expect(held.rows == 0)
        #expect(try abs(bottom() - room) < 1)
    }

    // MARK: - The board

    @Test(.enabled(if: boardPicturesEnabled)) func board13MadeNote() throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let desk = try desk()
        defer { desk.close() }
        let window = desk.controller.window
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        _ = try open(desk)
        // The board shows the tiles, as with the pointer at the top.
        desk.controller.chrome.pointer(CGPoint(x: 600, y: 10), height: boardWindowSize.height)
        try boardPicture(window, 13)
    }
}
