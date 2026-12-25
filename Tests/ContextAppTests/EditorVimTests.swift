import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// A text view of the app in an off-screen window, driven with key events.
@MainActor
struct VimPage {
    let tv = ContextTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    let window: NSWindow
    let board = NSPasteboard(name: NSPasteboard.Name("context-vim-\(UUID().uuidString)"))

    init(_ text: String = "", vim: Bool = true) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        tv.font = ContextTheme.bodyFont
        tv.isRichText = false
        tv.textContainerInset = ZenMetrics.textInset
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        scroll.documentView = tv
        window.contentView = scroll
        window.orderBack(nil)
        window.makeFirstResponder(tv)
        tv.setVim(on: vim)
        tv.vim?.pasteboard = board
        tv.load(text)
    }

    func close() {
        window.orderOut(nil)
        board.releaseGlobally()
    }

    static func event(_ key: VimKeyEvent, in window: NSWindow?) -> NSEvent? {
        let codes: [VimKeyEvent.Key: (String, UInt16)] = [
            .escape: ("\u{1B}", 53), .enter: ("\r", 36), .tab: ("\t", 48), .backspace: ("\u{7F}", 51), .deleteForward: ("\u{F728}", 117),
            .leftArrow: ("\u{F702}", 123), .rightArrow: ("\u{F703}", 124), .upArrow: ("\u{F700}", 126), .downArrow: ("\u{F701}", 125),
            .home: ("\u{F729}", 115), .end: ("\u{F72B}", 119), .pageUp: ("\u{F72C}", 116), .pageDown: ("\u{F72D}", 121),
        ]
        var plain = "", code: UInt16 = 0
        if case .character(let character) = key.key { plain = String(character) } else if let known = codes[key.key] { (plain, code) = known }
        var flags: NSEvent.ModifierFlags = [], characters = plain
        if key.command { flags.insert(.command) }
        if key.option { flags.insert(.option) }
        if key.control {
            flags.insert(.control)
            characters = plain.unicodeScalars.first.flatMap { UnicodeScalar($0.value & 0x1F) }.map { String($0) } ?? plain
        }
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code)
    }

    func press(_ key: VimKeyEvent) {
        if let event = Self.event(key, in: window) { tv.keyDown(with: event) }
    }

    func press(_ keys: String) { VimEditor.keys(keys).forEach(press) }

    var mode: VimMode? { tv.vim?.engine.mode }

    /// The text with `|` where the cursor is.
    var marked: String {
        let copy = NSMutableString(string: tv.string)
        copy.insert("|", at: tv.vim?.engine.mode.isVisual == true ? tv.vim?.engine.cursor ?? 0 : tv.selectedRange().location)
        return copy as String
    }
}

extension VimKeyEvent.Key: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine("\(self)") }
}

@MainActor
@Suite(.serialized) struct EditorVimTests {
    /// The page does what the engine and the plain text view of its own tests
    /// do together, after every key.
    func compare(_ marked: String, _ keys: String, on page: VimPage) -> String? {
        let parts = marked.components(separatedBy: "|"), start = (parts[0] as NSString).length
        page.tv.setVim(on: false)
        page.tv.setVim(on: true)
        page.tv.vim?.pasteboard = page.board
        page.tv.load(parts.joined())
        var editor = VimEditor(text: parts.joined(), cursor: (parts.joined() as NSString).length, mode: .insert)
        page.press("<Esc>")
        editor.press("<Esc>")
        page.tv.setSelectedRange(NSRange(location: start, length: 0))
        editor.click(start)
        var pressed = ""
        for key in [nil] + VimEditor.keys(keys).map(Optional.some) {
            if let key {
                pressed += key.macroTextForTests
                editor.visible = page.tv.shownRange
                page.press(key)
                editor.press(key)
            }
            let engine = page.tv.vim?.engine
            func problem(_ what: String, _ mine: Any, _ wanted: Any) -> String {
                "\(marked.debugDescription) \(keys) at \(pressed.debugDescription): \(what) \(mine), engine alone \(wanted)"
            }
            if !(page.tv.string as NSString).isEqual(to: editor.text as String) { return problem("text", page.tv.string.debugDescription, (editor.text as String).debugDescription) }
            if page.tv.selectedRange() != editor.selection { return problem("selection", page.tv.selectedRange(), editor.selection) }
            if engine?.mode != editor.engine.mode { return problem("mode", engine?.mode as Any, editor.engine.mode) }
            if engine?.pendingKeys != editor.engine.pendingKeys { return problem("pending", engine?.pendingKeys as Any, editor.engine.pendingKeys) }
            if engine?.register("\"") != editor.engine.register("\"") { return problem("register", engine?.register("\"") as Any, editor.engine.register("\"") as Any) }
            if page.tv.stepCount != editor.undoCount { return problem("steps", page.tv.stepCount, editor.undoCount) }
        }
        return editor.problem.map { "\(marked) \(keys): \($0)" }
    }

    @Test func thePageDoesWhatTheEngineDoes() async {
        let page = VimPage()
        defer { page.close() }
        var problems: [String] = [], count = 0
        for line in vimGeneratedCases.split(separator: "\n") where !line.hasPrefix("##") {
            let fields = line.replacingOccurrences(of: "⏎", with: "\n").replacingOccurrences(of: "⇥", with: "\u{1}")
                .components(separatedBy: "\t").map { $0.replacingOccurrences(of: "\u{1}", with: "\t") }
            guard fields.count > 1 else { continue }
            count += 1
            if count.isMultiple(of: 20) { await Task.yield() } // other tests need the main thread too
            autoreleasepool {
                if let problem = compare(fields[0], fields[1].replacingOccurrences(of: "¦", with: ""), on: page) { problems.append(problem) }
            }
        }
        #expect(count > 900)
        #expect(problems.isEmpty, "\(problems.count) of \(count):\n\(problems.prefix(12).joined(separator: "\n"))")
    }

    /// Longer stretches of everyday editing, with undo, redo and repeats.
    @Test(arguments: [1, 2, 3] as [UInt64]) func longerSessionsToo(seed: UInt64) async {
        let page = VimPage()
        defer { page.close() }
        var dice = TextEditTests.Dice(state: seed), problems: [String] = []
        for _ in 0..<120 {
            await Task.yield()
            let text = VimKeys.text(&dice)
            let keys = (0..<12).map { _ in VimKeys.command(&dice) }.joined()
            if let problem = compare(text, keys, on: page) { problems.append(problem) }
        }
        #expect(problems.isEmpty, "seed \(seed), \(problems.count):\n\(problems.prefix(6).joined(separator: "\n"))")
    }

    // MARK: - Around the page

    /// The overlay with Vim on, and keys that go through its window.
    func desk(_ text: String) throws -> (desk: Desk, tv: ContextTextView, board: NSPasteboard) {
        let desk = try Desk(text)
        let tv = try desk.overlayView()
        tv.setVim(on: true)
        let board = NSPasteboard(name: NSPasteboard.Name("context-vim-\(UUID().uuidString)"))
        tv.vim?.pasteboard = board
        desk.pump(0.1)
        return (desk, tv, board)
    }

    func send(_ keys: String, to desk: Desk, pause: TimeInterval = 0.02) {
        let window = desk.controller.window
        for key in VimEditor.keys(keys) {
            VimPage.event(key, in: window).map(window.sendEvent)
            desk.pump(pause)
        }
    }

    /// Lines coming or going above the cursor move the block with the text.
    @Test func theBlockStandsOnItsLetter() throws {
        let page = VimPage((1...300).map { "line number \($0)" }.joined(separator: "\n"))
        defer { page.close() }
        let layout = try #require(page.tv.textLayoutManager)
        page.press("<Esc>")
        for keys in ["gg", "yyP", "3dd", "150G", "Oabove<Esc>", "j", "ggdd``", "u", "<C-r>", "G", "<C-u>", "dd", "ggO<CR><CR><CR><Esc>200G", "kddj", ">>", "p", "..", "uu"] {
            page.press(keys)
            page.window.displayIfNeeded()
            let index = page.tv.selectedRange().location
            let height = try #require(page.tv.block(at: index)).frame.minY - page.tv.visibleRect.minY
            #expect(height >= -2 && height < page.tv.visibleRect.height, "\(keys): the cursor is out of sight, \(height) of \(page.tv.visibleRect.height)")
            // Laid out from nothing, the letter is as far below the first one shown.
            let shown = try #require(page.tv.shownRange).location
            let was = try #require(page.tv.block(at: index)).frame.minY - #require(page.tv.block(at: shown)).frame.minY
            layout.invalidateLayout(for: layout.documentRange)
            layout.ensureLayout(for: layout.documentRange)
            let new = try #require(page.tv.block(at: index)).frame.minY - #require(page.tv.block(at: shown)).frame.minY
            #expect(abs(was - new) < 1, "\(keys)")
        }
    }

    @Test func offIsTheEditorAsItWas() throws {
        let desk = try Desk("one two\n")
        defer { desk.close() }
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            #expect(tv.vim == nil && tv.vimStatus.mode == nil)
            #expect(!tv.subviews.contains { $0 is VimCursorView })
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            desk.type("dw", into: tv)
            #expect(tv.string.hasPrefix("dw"))
        }
        send("<Esc>", to: desk)
        #expect(!desk.controller.window.isVisible)
    }

    @Test func escLeavesInsertModeBeforeItLeavesAnythingElse() throws {
        let (desk, tv, _) = try desk("one two")
        defer { desk.close() }
        let controller = desk.controller, window = controller.window
        #expect(tv.vim?.engine.mode == .insert)
        controller.aiState = .failed("Sample")
        controller.render()
        desk.pump(0.2)
        send("!<Esc>", to: desk)
        #expect(tv.string == "one two!" && tv.vim?.engine.mode == .normal)
        #expect(controller.aiState != .idle && window.isVisible)
        // Something half typed goes first as well.
        send("2d<Esc>", to: desk)
        #expect(controller.aiState != .idle && window.isVisible)
        send("<Esc>", to: desk, pause: 0.1)
        #expect(controller.aiState == .idle && window.isVisible)
        send("v<Esc>", to: desk)
        #expect(window.isVisible)
        send("<Esc>", to: desk)
        #expect(!window.isVisible)
        // It opens ready to type.
        #expect(tv.vim?.engine.mode == .insert)
        window.orderFront(nil)
        send("a", to: desk)
        #expect(tv.string == "one twoa!", "\(tv.string)")
    }

    @Test func theSlashListComesBeforeVim() throws {
        let (desk, tv, _) = try desk("one\n")
        defer { desk.close() }
        send("::tod<Esc>", to: desk, pause: 0.05)
        #expect(tv.vim?.engine.mode == .insert, "the list is closed first")
        send("<CR>::tod", to: desk, pause: 0.05)
        #expect(tv.string == "one\n::tod\n::tod")
        send("<CR>", to: desk, pause: 0.05)
        #expect(tv.string.hasPrefix("one\n::tod\n20"), "Return took today's date")
        #expect(tv.vim?.engine.mode == .insert)
        send(" ::to<C-[>", to: desk, pause: 0.05)
        #expect(tv.vim?.engine.mode == .normal)
        // The list went with insert mode, and doesn't open in normal mode.
        let text = tv.string
        send("<CR>", to: desk, pause: 0.05)
        #expect(tv.string == text)
        send("x<CR>", to: desk, pause: 0.05)
        #expect((tv.string as NSString).length == (text as NSString).length - 1)
    }

    @Test func undoIsOneHistory() throws {
        let (desk, tv, _) = try desk("one two three\n")
        defer { desk.close() }
        func type(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: tv.window).map(tv.keyDown) } }
        type("<Esc>ggdwcwnew words<Left><Left>!<CR>x<Esc>")
        #expect(tv.string == "new wor!\nxds three\n" && tv.stepCount == 2)
        tv.undoManager?.undo()
        #expect(tv.string == "two three\n" && tv.selectedRange().location == 0)
        type("u")
        #expect(tv.string == "one two three\n")
        type("<C-r>")
        tv.undoManager?.redo()
        #expect(tv.string == "new wor!\nxds three\n")
        type("9u")
        #expect(tv.string == "one two three\n")

        // What another program writes meanwhile is nobody's step, and one
        // stay in insert mode is still one.
        type("A four")
        try desk.saveOutside("zero\n" + (try desk.file()) + "end\n")
        desk.controller.openNotes.checkFiles()
        type(" five<Esc>")
        #expect(tv.string == "zero\none two three four five\nend\n" && tv.stepCount == 1, "\(tv.string) \(tv.stepCount)")
        type("u")
        #expect(tv.string == "zero\none two three\nend\n")
        type("<C-r>")
        #expect(tv.string == "zero\none two three four five\nend\n")
        type(".")
        #expect(tv.string == "zero\none two three four five four five\nend\n")
        desk.controller.flushNow()
        #expect(try desk.file() == tv.string)
    }

    /// Another program saves the note between two keys of one command.
    @Test func aHalfTypedCommandOutlivesAnOutsideChange() throws {
        func outcome(_ first: String, _ second: String, outside: (String) -> String) throws -> (text: String, engine: VimEngine?, place: Int) {
            let (desk, tv, _) = try desk("alpha beta gamma delta\nsecond line here\nthird\n")
            defer { desk.close() }
            func type(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: tv.window).map(tv.keyDown) } }
            type("<Esc>gg" + first)
            let pending = tv.vim?.engine.pendingKeys, prompt = tv.vim?.engine.prompt
            let text = outside(tv.string)
            try desk.saveOutside(text)
            desk.controller.openNotes.checkFiles()
            #expect(tv.string == text)
            if !text.contains("ALPHA") { #expect(tv.vim?.engine.pendingKeys == pending && tv.vim?.engine.prompt == prompt, "\(first)") }
            type(second)
            return (tv.string, tv.vim?.engine, tv.selectedRange().location)
        }
        let ways: [(String) -> String] = [
            { "above\n" + $0 }, { $0 + "below\n" }, { "above\n" + $0 + "below\n" },
            // As long as before, with the cursor between the two changes.
            { "x\n" + $0.replacingOccurrences(of: "third", with: "thi") },
        ]
        for (index, way) in ways.enumerated() {
            let base = way("alpha beta gamma delta\nsecond line here\nthird\n"), start = (base as NSString).range(of: "alpha").location
            let deleted = base.replacingOccurrences(of: "alpha beta ", with: "")
            #expect(try outcome("2d", "w", outside: way).text == deleted, "\(index)")
            #expect(try outcome("2", "dw", outside: way).text == deleted, "\(index)")
            #expect(try outcome("d", "2w", outside: way).text == deleted, "\(index)")
            let named = try outcome("\"a", "2dw", outside: way)
            #expect(named.text == deleted && named.engine?.register("a")?.text == "alpha beta ", "\(index)")
            #expect(try outcome("f", "g", outside: way).place == start + 11, "\(index)")
            #expect(try outcome("/gam", "ma<CR>", outside: way).place == start + 11, "\(index)")
            let recorded = try outcome("qa2d", "wq", outside: way)
            #expect(recorded.text == deleted && recorded.engine?.register("a")?.text == "2dw", "\(index)")
            #expect(recorded.engine?.recordingRegister == nil)
        }
        // The word the command starts from is another one now.
        let touched = try outcome("qa2d", "wq", outside: { "above\n" + $0.replacingOccurrences(of: "alpha", with: "ALPHA") })
        #expect(touched.text.contains("ALPHA beta gamma"))
        #expect(touched.engine?.register("a")?.text == "2d\u{1B}w")
        // A click still drops it.
        let page = VimPage("one two three")
        defer { page.close() }
        page.press("<Esc>02d")
        page.tv.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(page.tv.vim?.engine.pendingKeys == "")
    }

    /// The finder takes only the keyboard: Vim is where it was, until another
    /// note is opened.
    @Test func theFinderGivesTheCursorBack() async throws {
        let search = try SearchDesk("one two three\nfour\n")
        defer { search.close() }
        let tv = try search.desk.overlayView(), window = search.controller.window
        tv.setVim(on: true)
        await search.start()
        func press(_ keys: String, in window: NSWindow) { for key in VimEditor.keys(keys) { VimPage.event(key, in: window).map(window.sendEvent) } }
        func openFinder() throws -> FinderController {
            search.controller.toggleFinder()
            let finder = try #require(search.controller.finder)
            finder.panel.delegate = nil
            #expect(finder.isOpen)
            return finder
        }
        press("<Esc>gg0w2d", in: window)
        press("<Esc>", in: try openFinder().panel)
        #expect(search.controller.finder?.isOpen == false && window.isVisible && window.firstResponder === tv)
        #expect(tv.vim?.engine.mode == .normal && tv.vim?.engine.pendingKeys == "2d" && tv.selectedRange() == NSRange(location: 4, length: 0))
        press("w", in: window)
        #expect(tv.string == "one \nfour\n")

        // Finder, insert mode, overlay: one Esc each.
        press("A!", in: window)
        press("<Esc>", in: try openFinder().panel)
        #expect(tv.vim?.engine.mode == .insert)
        press("?<Esc>", in: window)
        #expect(tv.string == "one !?\nfour\n" && tv.vim?.engine.mode == .normal && window.isVisible)
        press("<Esc>", in: window)
        #expect(!window.isVisible)
        #expect(try search.desk.file() == "one !?\nfour\n")

        search.controller.toggle()
        #expect(tv.vim?.engine.mode == .insert)
        press("<Esc>2d", in: window)
        try search.write("Scratch/Heron.md", "kingfisher\n")
        search.press(try await search.find("kingfisher", "Scratch/Heron.md"))
        #expect(tv.string == "kingfisher\n" && tv.vim?.engine.mode == .insert && tv.vim?.engine.pendingKeys == "")
    }

    /// Documents and other files of the vault, whose saves take in what
    /// another program wrote meanwhile.
    @Test(arguments: [true, false]) func filesInTheLibraryToo(isDocument: Bool) throws {
        let desk = try Desk("unused")
        defer { desk.close() }
        _ = try desk.workspace.apply(.createProject(name: "Marsh"))
        let folder = isDocument ? desk.workspace.project("Marsh").docs : desk.vault.root.appendingPathComponent("Birds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Guide.md")
        try desk.saveOutside("one two three four\nmiddle\nlast\n", to: url)
        let tv = try desk.libraryView(isDocument
            ? .doc(project: "Marsh", fileName: "Guide.md")
            : .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: "Birds/Guide.md")))
        tv.setVim(on: true)
        func type(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: tv.window).map(tv.keyDown) } }
        func file() throws -> String { try String(contentsOf: url, encoding: .utf8) }
        type("<Esc>ggdw2d")
        #expect(tv.string == "two three four\nmiddle\nlast\n")
        // Nobody looked at the file before it is saved.
        try desk.saveOutside("above\none two three four\nmiddle\nlast\nbelow\n", to: url)
        desk.model.saveNow()
        desk.time.pass(2)
        #expect(try file() == "above\ntwo three four\nmiddle\nlast\nbelow\n")
        #expect(tv.string == (try file()) && tv.vim?.engine.pendingKeys == "2d")
        type("w")
        #expect(tv.string == "above\nfour\nmiddle\nlast\nbelow\n")
        type("ccnew")
        try desk.saveOutside("top\n" + (try file()), to: url)
        desk.model.saveNow()
        desk.time.pass(2)
        type(" line<Esc>")
        #expect(tv.string == "top\nabove\nnew line\nmiddle\nlast\nbelow\n")
        type("j.uu")
        #expect(tv.string == "top\nabove\nfour\nmiddle\nlast\nbelow\n")
        type("uu")
        #expect(tv.string == "top\nabove\none two three four\nmiddle\nlast\nbelow\n")
        desk.model.saveNow()
        desk.time.pass(2)
        #expect(try file() == tv.string)
    }

    @Test func theBlockIsAsWideAsItsLetter() throws {
        let page = VimPage("title\nweb AVA We Wa To fi\n")
        defer { page.close() }
        page.press("<Esc>ggj0")
        for index in 6..<24 {
            let block = try #require(page.tv.block(at: index))
            #expect(block.frame.width >= (block.letter?.size().width ?? 0), "\(index)")
        }
    }

    /// A command and an AI's edit are steps of their own, also while typing.
    @Test func commandsWhileTypingAreTheirOwnStep() throws {
        let (desk, tv, _) = try desk("one\n")
        defer { desk.close() }
        desk.type("before ::today", into: tv)
        desk.controller.runSlashCommand(name: "today", tokenRange: (tv.string as NSString).range(of: "::today"))
        #expect(!tv.string.contains("::"))
        desk.type(" after", into: tv)
        #expect(tv.stepCount == 3)
        tv.undoManager?.undo()
        tv.undoManager?.undo()
        #expect(tv.string == "one\nbefore ::today")
        tv.undoManager?.undo()
        #expect(tv.string == "one\n")
    }

    @Test func onlyTwoRegistersReachTheClipboard() throws {
        let (desk, tv, board) = try desk("one two\nthree\n")
        defer { desk.close(); board.releaseGlobally() }
        func type(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: tv.window).map(tv.keyDown) } }
        board.clearContents()
        let count = board.changeCount
        type("<Esc>ggdwxyyp\"ayw\"addcwx<Esc>u.")
        #expect(board.changeCount == count)
        type("gg\"+yy")
        #expect(board.changeCount != count && board.string(forType: .string) == (tv.string as NSString).substring(with: (tv.string as NSString).lineRange(for: NSRange(location: 0, length: 0))))
        board.clearContents()
        board.setString("from\r\nelsewhere", forType: .string)
        type("G\"+P")
        #expect(tv.string.hasSuffix("from\nelsewhere"))
        type("i<C-r>*")
        #expect(tv.string.components(separatedBy: "elsewhere").count == 3)
    }

    /// An input method has Esc to itself. macOS's own guesses don't.
    @Test func escWhileComposing() throws {
        let (desk, tv, _) = try desk("one ")
        defer { desk.close() }
        let vim = try #require(tv.vim), escape = try #require(VimPage.event(.escape, in: tv.window))
        tv.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
        #expect(!vim.takes(escape))
        tv.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(vim.engine.mode == .insert && tv.string == "one 日本")
        tv.setMarkedText("guess", selectedRange: NSRange(), replacementRange: tv.selectedRange())
        tv.keyDown(with: escape)
        #expect(vim.engine.mode == .normal && tv.string == "one 日本" && !tv.hasMarkedText())
        #expect(desk.controller.openText == "one 日本")
        tv.keyDown(with: try #require(VimPage.event(VimKeyEvent(character: "."), in: tv.window)))
        #expect(tv.string == "one 日日本本")
    }

    /// Without Vim too: the note is left while something is being composed and
    /// another program's change waits.
    @Test func leavingWhileAChangeWaits() throws {
        let desk = try Desk("one\ntwo\n")
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
        try desk.saveOutside("o\n")
        desk.controller.openNotes.checkFiles()
        tv.unmarkText()
        #expect(tv.string == "o\nにほ")
    }

    @Test func theMouseSelects() throws {
        let page = VimPage("one two\nthree")
        defer { page.close() }
        page.press("<Esc>")
        page.tv.setSelectedRange(NSRange(location: 7, length: 0))
        #expect(page.marked == "one tw|o\nthree", "a block sits on a letter")
        page.tv.setSelectedRange(NSRange(location: 4, length: 3))
        #expect(page.mode == .visual)
        page.press("d")
        #expect(page.marked == "one| \nthree" && page.mode == .normal)
        page.press("3<Esc>")
        page.tv.selectAll(nil)
        #expect(page.mode == .visual)
        page.press("y<Esc>P")
        #expect(page.tv.string == "one \nthreeone \nthree")
    }

    @Test func aPageThatTakesNoEditsStaysAsItIs() {
        let page = VimPage("one two")
        defer { page.close() }
        page.press("<Esc>0")
        page.tv.isEditable = false
        page.press("dwxcw")
        #expect(page.marked == "|one two" && page.mode == .normal && page.tv.stepCount == 0)
        page.tv.isEditable = true
        page.press("x")
        #expect(page.marked == "|ne two" && page.tv.stepCount == 1)
    }

    @Test func theLineSaysWhatVimIsDoing() {
        let page = VimPage("one two")
        defer { page.close() }
        let status = page.tv.vimStatus
        #expect(status.word == "INSERT")
        page.press("<Esc>2d")
        #expect(status.word == "NORMAL" && status.pending == "2d")
        page.press("<Esc>V")
        #expect(status.word == "VISUAL LINE" && status.pending.isEmpty)
        page.press("<Esc>/tw")
        #expect(status.pending == "/tw")
        page.press("<CR>qa")
        #expect(status.recording == "a")
        page.tv.setVim(on: false)
        #expect(status.mode == nil && status.pending.isEmpty && status.recording == nil)
        #expect(!page.tv.subviews.contains { $0 is VimCursorView } && page.tv.insertionPointColor != .clear)
    }

    @Test func theSwitchReachesOpenPages() throws {
        let desk = try Desk("one")
        defer { desk.close(); VimSwitch.isOn = false }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        VimSwitch.isOn = true
        #expect(overlay.vim?.engine.mode == .insert && library.vim?.engine.mode == .insert)
        VimSwitch.isOn = false
        #expect(overlay.vim == nil && library.vim == nil)
    }

    /// The editor's older tests again, with Vim on. Its insert mode has to be
    /// the editor they describe.
    @Test func theOlderTestsWithVimOn() async throws {
        VimSwitch.isOn = true
        defer { VimSwitch.isOn = false }
        let typing = EditorTypingTests()
        try typing.typingASentenceReadsBackInOrder()
        try typing.typingSurvivesTimerRendersBetweenKeys()
        try typing.typingInTheMiddleKeepsTheCaretThere()
        try typing.savedFileMatchesWhatWasTyped()
        try typing.markedTextIsNeverCommitted()
        try typing.committedCompositionIsSaved()
        try typing.editsFromElsewhereShowUpAndNoteSwitchesLoadTheRightText()
        try await EverythingAtOnceTests().nothingAnyoneWroteIsEverLost(seed: 4)
    }

    // MARK: - Everything at once

    /// Vim's keys mixed with typing, clicks, drags, an input method, macOS's
    /// predictions, ⌘Z, paste, other programs, an AI and other notes, in both
    /// windows. `CONTEXT_SEEDS=10` runs ten; each is 3,500 events.
    @Test(arguments: EverythingAtOnceTests.seeds) func nothingComesApart(seed: UInt64) async throws {
        var dice = TextEditTests.Dice(state: seed &* 7919)
        func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &dice) == 0 }
        let desk = try Desk("Vim\n" + (0..<6).map { "para \($0) alpha (bravo) \"x y\"\n" }.joined())
        defer { desk.close() }
        let board = NSPasteboard(name: NSPasteboard.Name("context-vim-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let notes = desk.controller.openNotes
        guard case .note(let other)? = desk.controller.apply(.createNote(.scratch, text: "Other\nnote here\n")) else { throw WorkspaceError.noSuchNote }
        let overlay = try desk.overlayView(), library = try desk.libraryView()
        for tv in [overlay, library] {
            tv.setVim(on: true)
            tv.vim?.pasteboard = board
        }
        desk.controller.showForTests(desk.note)

        var log: [String] = [], counts: [String: Int] = [:]
        for step in 0..<3500 {
            let tv = chance(3) ? library : overlay
            var name = "", isShared = true
            let vim = try #require(tv.vim)
            switch Int.random(in: 0..<100, using: &dice) {
            case 0..<62:
                name = VimKeys.key(&dice, in: vim.engine)
                for key in VimEditor.keys(name) { VimPage.event(key, in: tv.window).map(tv.keyDown) }
            case 62..<69:
                name = "click"
                let length = (tv.string as NSString).length, at = Int.random(in: 0...length, using: &dice)
                let end = chance(2) ? at : min(length, at + Int.random(in: 0...9, using: &dice))
                let text = tv.string as NSString
                let start = at < length ? text.rangeOfComposedCharacterSequence(at: at).location : at
                let stop = end < length ? text.rangeOfComposedCharacterSequence(at: end).location : end
                tv.setSelectedRange(NSRange(location: start, length: max(0, stop - start)))
            case 69..<74:
                name = "compose"
                guard vim.engine.mode.isTyping else { break }
                tv.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
                // Esc is the input method's now, and an outside change waits.
                if chance(2) { VimPage.event(.escape, in: tv.window).map { #expect(!vim.takes($0)) } }
                if chance(2) { try desk.saveOutside(try desk.file() + "during \(step)\n") }
                notes.checkFiles()
                switch Int.random(in: 0..<3, using: &dice) {
                case 0: tv.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
                case 1: tv.unmarkText()
                default: tv.setMarkedText("", selectedRange: NSRange(), replacementRange: NSRange(location: NSNotFound, length: 0))
                }
            case 74..<77:
                name = "prediction"
                guard vim.engine.mode.isTyping else { break }
                tv.setMarkedText("guess", selectedRange: NSRange(), replacementRange: tv.selectedRange())
                VimPage.event(chance(2) ? .escape : VimKeyEvent(character: "x"), in: tv.window).map(tv.keyDown)
                if tv.hasMarkedText() { tv.unmarkText() }
            case 77..<83:
                name = "undo"
                chance(3) ? tv.undoManager?.redo() : tv.undoManager?.undo()
            case 83..<85:
                name = "paste"
                board.clearContents()
                board.setString(chance(2) ? "pasted" : "whole line\n", forType: .string)
                tv.paste(from: board)
            case 85..<92:
                name = "outside"
                var text = try desk.file()
                if chance(2), let word = text.range(of: "alpha") { text.replaceSubrange(word, with: "omega") } else { text = "out \(step)\n" + text + "end \(step)\n" }
                try desk.saveOutside(text)
                notes.checkFiles()
            case 92..<94:
                name = "AI"
                notes.beforeChange()
                if try desk.file().components(separatedBy: "para 3").count == 2 {
                    let turn = try desk.suggest(find: "para 3", replace: chance(2) ? "para 3 kept" : "PARA para 3")
                    try desk.workspace.apply(.turn(.keep(turn: turn)))
                }
                notes.afterChange()
            case 94..<96:
                name = "other note"
                desk.controller.showForTests(other)
                if !chance(3) { overlay.keyDown(with: try #require(VimPage.event(VimKeyEvent(character: "o"), in: overlay.window))) }
                #expect(overlay.vim?.engine.mode == .insert)
                desk.controller.showForTests(desk.note)
                #expect(overlay.vim?.engine.mode == .insert)
            case 96:
                name = "off and on"
                tv.setVim(on: false)
                desk.type("off", into: tv)
                tv.setVim(on: true)
                tv.vim?.pasteboard = board
            default:
                name = "save"
                notes.save()
                desk.time.pass(1)
                isShared = false
            }
            counts[name.count > 4 || !isShared ? name : "key", default: 0] += 1
            log.append(name)
            let place = "seed \(seed) step \(step) \(log.suffix(12))"
            for view in [overlay, library] {
                let text = view.string as NSString, selection = view.selectedRange()
                try #require(TextEdit.same(view.page, view.string), "\(place)")
                try #require(NSMaxRange(selection) <= text.length, "\(place)")
                let engine = try #require(view.vim?.engine)
                #expect(!view.hasMarkedText())
                if engine.mode == .normal {
                    #expect(selection.length == 0, "\(place)")
                    // On a character, never behind the last one of its line.
                    if selection.location > 0, selection.location == text.length || text.character(at: selection.location) == 10 {
                        #expect(text.character(at: selection.location - 1) == 10, "\(place)")
                    }
                }
                if engine.mode.isVisual { #expect(NSLocationInRange(engine.cursor, NSRange(location: selection.location, length: selection.length + 1)), "\(place)") }
                if !EditorVimTests.isSplit(text, selection.location) {} else { Issue.record("half a character, \(place)") }
            }
            if step % 50 == 49 {
                notes.followAll(asStep: false)
                try #require(TextEdit.same(overlay.string, library.string), "\(place)")
                #expect(overlay.string == desk.controller.openText)
                expectFullStyling(of: overlay, place)
                await Task.yield()
            }
            if step % 400 == 399 {
                // The page stays small, and every step leads back and forth.
                while overlay.undoManager?.canRedo == true { overlay.undoManager?.redo() }
                let full = overlay.string
                var count = 0
                while overlay.undoManager?.canUndo == true, count < 600 { overlay.undoManager?.undo(); count += 1 }
                while overlay.undoManager?.canRedo == true { overlay.undoManager?.redo() }
                if count < 600 { #expect(TextEdit.same(overlay.string, full), "\(place)") }
                desk.controller.onTextChangeForTests(overlay, "Vim\n" + (0..<6).map { "para \($0) alpha (bravo) \"x y\"\n" }.joined())
            }
        }
        print("Vim on the page, seed \(seed): \(log.count) events, \(counts["key"] ?? 0) keys")
    }

    static func isSplit(_ text: NSString, _ offset: Int) -> Bool {
        guard offset > 0, offset < text.length, text.character(at: offset - 1) != 10 else { return false }
        return text.rangeOfComposedCharacterSequence(at: offset).location != offset
    }

    /// Styling only the lines that changed gives what styling all of them does.
    func expectFullStyling(of tv: ContextTextView, _ place: String) {
        guard let storage = tv.textStorage else { return }
        let mine = NSAttributedString(attributedString: storage)
        tv.refreshStyling()
        for i in 0..<mine.length {
            let a = mine.attributes(at: i, effectiveRange: nil) as NSDictionary, b = storage.attributes(at: i, effectiveRange: nil)
            if !a.isEqual(to: b) {
                Issue.record("styling at \(i) of \(mine.string.debugDescription): \(a) \(b), \(place)")
                break
            }
        }
    }
}

extension ContextWindowController {
    func showForTests(_ id: UUID) {
        guard noteID != id, let url = store.fileURL(id: id), let path = workspace.vault.relativePath(of: url) else { return }
        #expect(showNote(path: path) && noteID == id)
    }

    func onTextChangeForTests(_ tv: ContextTextView, _ text: String) {
        let all = NSRange(location: 0, length: (tv.string as NSString).length)
        guard tv.shouldChangeText(in: all, replacementString: text) else { return }
        tv.replaceCharacters(in: all, with: text)
        tv.didChangeText()
    }
}

/// Keys as people type them, by chance.
enum VimKeys {
    static func pick<T>(_ items: [T], _ dice: inout TextEditTests.Dice) -> T { items[Int.random(in: 0..<items.count, using: &dice)] }

    static func text(_ dice: inout TextEditTests.Dice) -> String {
        let words = ["one", "two", "(a b)", "\"q r\"", "é", "e\u{301}t", "日本", "😀", "x.", "- [ ] do", "**b**", "[x]", "foo_bar", "  ", "`c`"]
        let lines = (0..<Int.random(in: 1...6, using: &dice)).map { _ in
            (0..<Int.random(in: 0...5, using: &dice)).map { _ in pick(words, &dice) }.joined(separator: " ")
        }
        return "|" + lines.joined(separator: "\n")
    }

    static func motion(_ dice: inout TextEditTests.Dice) -> String {
        pick(["", "", "", "2", "3"], &dice) + pick(["h", "j", "k", "l", "w", "b", "e", "W", "0", "$", "^", "gg", "G", "fo", "t ", ";", "}", "{", "%", ")"], &dice)
    }

    static func object(_ dice: inout TextEditTests.Dice) -> String {
        pick(["iw", "aw", "i\"", "a\"", "i(", "a(", "ip", "ap", "is", "il"], &dice)
    }

    static func command(_ dice: inout TextEditTests.Dice) -> String {
        let typed = pick(["new", "a b", "é", "日本", "x<CR>y", "abc<BS>", "one two<C-w>", ""], &dice)
        switch Int.random(in: 0..<20, using: &dice) {
        case 0..<5: return motion(&dice)
        case 5: return pick(["d", "y", "gU", ">"], &dice) + motion(&dice) + "<Esc>"
        case 6: return "d" + object(&dice) + "<Esc>"
        case 7: return "<Esc>c" + object(&dice) + "<Esc>"
        case 8, 9: return pick(["i", "a", "A", "I", "o", "O", "cw", "cc", "s", "C", "3i"], &dice) + typed + "<Esc>"
        case 10: return "<Esc>" + pick(["x", "X", "dd", "D", "J", "~", "rx", "yyp", "P", "p", "2dd"], &dice)
        case 11, 12: return "<Esc>" + pick(["v", "V"], &dice) + motion(&dice) + pick(["d", "y", "u", "~", "c\(typed)<Esc>", "<Esc>", "J", ">", "p"], &dice)
        case 13, 14: return "<Esc>."
        case 15, 16: return "<Esc>" + pick(["u", "u", "2u"], &dice)
        case 17: return "<Esc><C-r>"
        case 18: return "<Esc>" + pick(["ma", "'a", "``", "*", "n", "/o<CR>", "gv<Esc>"], &dice)
        default: return "<Esc>qq" + motion(&dice) + "x<Esc>q@q"
        }
    }

    /// One key or a few: more letters while typing, anything otherwise.
    static func key(_ dice: inout TextEditTests.Dice, in engine: VimEngine) -> String {
        if engine.mode.isTyping {
            return pick(["a", "b", " ", "e", "n", "é", "(", "`", "`", "~", "#", "*", "-", "<CR>", "<BS>", "<BS>", "<Left>", "<Right>", "<C-w>", "<C-u>", "<C-r>", "\"", "<Esc>", "<Esc>", "::to", "😀", "日"], &dice)
        }
        if Int.random(in: 0..<3, using: &dice) > 0 { return command(&dice) }
        return pick(["d", "c", "y", "i", "a", "o", "R", "v", "V", "w", "3", "\"", "+", "*", "p", "P", "x", "u", "g", "G", "@", "q", ".", "f", "/", "<CR>", "<Esc>", "<C-d>", "<C-u>", "\"+yy", "\"+p", "\"*P", "~", ">", "<Left>", "<Down>", "<BS>", "<Tab>"], &dice)
    }
}

extension VimKeyEvent {
    var macroTextForTests: String { if case .character(let character) = key { return (control ? "^" : "") + String(character) }; return "<\(key)>" }
}
