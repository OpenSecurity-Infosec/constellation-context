import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// Markdown marks are drawn only on the lines the caret or the selection is
/// on. What is asked here is what TextKit was given to draw and where it put
/// it, never what `QuietMarks` thinks it did.
@MainActor
@Suite(.serialized) struct EditorQuietMarksTests {
    // MARK: - What is on screen

    /// A line as it is drawn: every letter that has a width.
    func drawn(_ tv: ContextTextView, _ line: Int) -> String {
        let text = tv.string as NSString
        var at = 0
        for _ in 0..<line { at = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0))) }
        let range = text.paragraphRange(for: NSRange(location: at, length: 0))
        var out = ""
        for index in range.location..<NSMaxRange(range) where text.character(at: index) != 0x0A {
            if width(tv, NSRange(location: index, length: 1)) > 0.05 { out += text.substring(with: NSRange(location: index, length: 1)) }
        }
        return out
    }

    func width(_ tv: ContextTextView, _ range: NSRange) -> CGFloat {
        lay(tv)
        return tv.rect(forCharacterRange: range)?.width ?? -1
    }

    func lay(_ tv: ContextTextView) {
        if let layout = tv.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
    }

    /// Top and height of every paragraph.
    func frames(_ tv: ContextTextView) -> [NSRect] {
        lay(tv)
        var out: [NSRect] = []
        tv.textLayoutManager?.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
            func round(_ value: CGFloat) -> CGFloat { (value * 1000).rounded() / 1000 }
            out.append(NSRect(x: 0, y: round(fragment.layoutFragmentFrame.minY), width: 0, height: round(fragment.layoutFragmentFrame.height)))
            return true
        }
        return out
    }

    func put(_ tv: ContextTextView, _ words: String, after offset: Int = 0) {
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: words).location + offset, length: 0))
    }

    /// A page by itself, with `text` and the caret on an empty last line.
    func page(_ text: String) -> ContextTextView {
        let tv = ContextTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        tv.string = text + "\n"
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.refreshStyling()
        return tv
    }

    func sized(_ size: CGFloat, _ body: () throws -> Void) rethrows {
        let was = ContextSettings.shared.fontSize
        defer { ContextSettings.shared.fontSize = was }
        ContextSettings.shared.fontSize = size
        try body()
    }

    static let obsidian = """
    # Larkspur kickoff
    Priya, Tom and Ada on the call
    web app + VPN portal, **not** payroll
    ## Scope and *dates*
    - [ ] ask **Tom** for the `jump box` name
    see [the statement of work](https://example.com/files/a_long_name_(v2)) and [[Rules of engagement|the rules]]
    > quoted _words_ stay quoted
    ### Later
    one more line

    """

    // MARK: - Type

    @Test func theTitleOfANoteTheAppMakesIsSetAsATitle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-quiet-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(vault: BaseVault(root: root))
        guard case .note(let id) = try workspace.apply(.openDailyNote(date: Date(timeIntervalSince1970: 1_798_200_000), timeZone: .gmt)) else { throw WorkspaceError.noSuchNote }
        let text = try #require(workspace.store(for: .scratch).liveNotes.first { $0.id == id }).text
        #expect(text.hasPrefix("# 20"))
        for size in [18.0, 22] {
            sized(size) {
                let tv = page(text)
                for index in 0..<12 { #expect(tv.textStorage?.attribute(.font, at: index, effectiveRange: nil) as? NSFont == ContextTheme.titleFont) }
                #expect(drawn(tv, 0) == String(text.prefix(12).dropFirst(2)))
                let quiet = frames(tv)
                tv.setSelectedRange(NSRange(location: 4, length: 0))
                #expect(drawn(tv, 0) == String(text.prefix(12)))
                #expect(tv.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == ContextTheme.color(.tertiary))
                #expect(frames(tv) == quiet)
            }
        }
    }

    @Test func boldKeepsTheTypeOfItsLine() throws {
        let tv = page("# A **strong** title\n## A **strong** heading\na **strong** word\n# Another")
        let text = tv.string as NSString, storage = try #require(tv.textStorage)
        func font(_ words: String, _ line: Int) -> NSFont? {
            var at = 0
            for _ in 0..<line { at = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0))) }
            return storage.attribute(.font, at: text.range(of: words, range: text.lineRange(for: NSRange(location: at, length: 0))).location, effectiveRange: nil) as? NSFont
        }
        #expect(font("title", 0) == ContextTheme.titleFont)
        #expect(font("strong", 0)?.pointSize == ContextTheme.titleFont.pointSize)
        #expect(font("strong", 0)?.familyName == ContextTheme.titleFont.familyName && font("strong", 0) != ContextTheme.titleFont)
        #expect(font("heading", 1) == ContextTheme.headingFont(2))
        #expect(font("strong", 1)?.pointSize == ContextTheme.headingFont(2).pointSize)
        #expect(font("word", 2) == ContextTheme.bodyFont && font("strong", 2)?.pointSize == ContextTheme.bodyFont.pointSize && font("strong", 2) != ContextTheme.bodyFont)
        #expect(font("Another", 3) == ContextTheme.headingFont(1))
    }

    @Test func propertiesAtTheTopAreNoTitle() throws {
        let tv = page("---\ntags: [a, b]\nname: __x__\n---\n\n# Larkspur\nbody")
        let storage = try #require(tv.textStorage), text = tv.string as NSString
        func font(_ words: String) -> NSFont? { storage.attribute(.font, at: text.range(of: words).location, effectiveRange: nil) as? NSFont }
        #expect(font("---") == ContextTheme.bodyFont && font("Larkspur") == ContextTheme.titleFont && font("body") == ContextTheme.bodyFont)
        #expect(drawn(tv, 0) == "---" && drawn(tv, 2) == "name: __x__" && drawn(tv, 5) == "Larkspur")
        // Without the last rule there are none, and the first line is the title.
        tv.insertText("x", replacementRange: NSRange(location: text.range(of: "---\n\n").location, length: 0))
        #expect(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == ContextTheme.titleFont)
        #expect(storage.attribute(.font, at: (tv.string as NSString).range(of: "Larkspur").location, effectiveRange: nil) as? NSFont == ContextTheme.headingFont(1))
    }

    @Test func emphasisLooksDifferentWithoutItsMarks() throws {
        let tv = page("# A *slanted* title\n*one* __two__ ***three*** _four **five**_ **six *seven***")
        let storage = try #require(tv.textStorage), text = tv.string as NSString
        func traits(_ word: String) -> NSFontDescriptor.SymbolicTraits { (storage.attribute(.font, at: text.range(of: word).location, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.intersection([.bold, .italic]) ?? [] }
        #expect(traits("slanted") == .italic && traits("title") == [] && traits("one") == .italic && traits("two") == .bold)
        #expect(traits("three") == [.bold, .italic] && traits("four") == .italic && traits("five") == [.bold, .italic])
        #expect((storage.attribute(.font, at: text.range(of: "slanted").location, effectiveRange: nil) as? NSFont)?.familyName == ContextTheme.titleFont.familyName)
    }

    // MARK: - Which marks

    @Test(arguments: [
        ("**not** payroll", "not payroll"), ("__not__ payroll", "not payroll"), ("*it* and _it_", "it and it"), ("***both***", "both"), ("**_both_**", "both"),
        ("**bold *and slanted* words**", "bold and slanted words"), ("`code` and ``co`de``", "code and co`de"), ("**the `x` flag**", "the x flag"),
        ("## Heading", "Heading"), ("###### Six", "Six"), ("####### Seven", "####### Seven"), ("#tag", "#tag"), ("## ", "## "), ("#  ", "#  "),
        ("[[Note]] and [[Folder/Note|this]]", "Note and this"), ("[words](https://example.com/a_(b)) end", "words end"), ("[**bold**](x.md)", "bold"),
        ("![[picture.png]] ![alt](a.png)", "![[picture.png]] ![alt](a.png)"), ("[ ](x)", "[ ](x)"), ("- [x] done **now**", "- [x] done now"), ("* one *two*", "* one two"),
        ("1. **one**", "1. one"), ("> **said**", "> said"), ("***", "***"), ("---", "---"), ("****", "****"),
        // No marks at all.
        ("2 * 3 * 4", "2 * 3 * 4"), ("2*(a+b)*c", "2*(a+b)*c"), ("a_snake_name and b_c", "a_snake_name and b_c"), (#"\*not\* so \`this\`"#, #"\*not\* so \`this\`"#),
        ("** no ** and * no *", "** no ** and * no *"), ("price* and cost*", "price* and cost*"), ("https://example.com/_a_/b", "https://example.com/_a_/b"),
        // Words in brackets, code and shell scripts are no links.
        ("the [SOW] [v2](not signed yet)", "the [SOW] [v2](not signed yet)"), ("- [Tom](owns the jump box)", "- [Tom](owns the jump box)"),
        ("see [draft](maybe later, ask Tom) first", "see [draft](maybe later, ask Tom) first"), ("foo[0](a, b) + 1", "foo[0](a, b) + 1"),
        ("if [[ -f key.pem ]]; then", "if [[ -f key.pem ]]; then"), ("[a]()", "[a]()"),
        ("[a](<b c.md>) [d](e.md \"the title\") [f](g.md 'h')", "a d f"), (#"{"_index": "a_b", "_id": 1, _really_}"#, #"{"_index": "a_b", "_id": 1, really}"#), ("_a_b_", "a_b"),
        // A tab after the # has no width either.
        ("#\tTabbed", "Tabbed"),
        ("`**code**` ` `", "**code** ` `"), ("[[_private_ list]]", "_private_ list"), ("**open", "**open"), ("[a] (b) [c]", "[a] (b) [c]"),
        // Beyond ASCII, where a letter can be more than one unit.
        ("**größe** 👩‍👩‍👧 *é*", "größe 👩‍👩‍👧 é"),
    ])
    func marksThatAreLeftOut(line: String, expected: String) throws {
        let tv = page("Title\n" + line + "\nend")
        let storage = try #require(tv.textStorage), content = try #require(tv.textContentStorage)
        let range = (tv.string as NSString).lineRange(for: NSRange(location: 6, length: 0))
        let paragraph = content.delegate?.textContentStorage?(content, textParagraphWith: range)?.attributedString ?? storage.attributedSubstring(from: range)
        #expect(paragraph.length == range.length, "of the same length, or the caret would count wrong")
        let out = NSMutableString()
        paragraph.enumerateAttribute(.font, in: NSRange(location: 0, length: paragraph.length)) { font, part, _ in
            if (font as? NSFont)?.pointSize ?? 18 > 1 { out.append((paragraph.string as NSString).substring(with: part)) }
        }
        #expect((out as String).trimmingCharacters(in: .newlines) == expected)
        // And with the caret there all of it is back.
        tv.setSelectedRange(NSRange(location: 6, length: 0))
        #expect(content.delegate?.textContentStorage?(content, textParagraphWith: (tv.string as NSString).lineRange(for: NSRange(location: 6, length: 0))) == nil)
    }

    @Test func fencesStayAsTheyAre() {
        let tv = page("Title\n```sh\n# a comment\n**x** `y`\n```\n# Heading")
        #expect((1...5).map { drawn(tv, $0) } == ["```sh", "# a comment", "**x** `y`", "```", "Heading"])
    }

    // MARK: - Coming and going

    @Test(arguments: [18.0, 22]) func onlyTheCaretsLineShowsItsMarksAndNothingMoves(size: Double) throws {
        let was = ContextSettings.shared.fontSize
        defer { ContextSettings.shared.fontSize = was }
        ContextSettings.shared.fontSize = size
        let desk = try Desk(Self.obsidian)
        defer { desk.close() }
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            let lines = Self.obsidian.components(separatedBy: "\n")
            let quiet = ["Larkspur kickoff", lines[1], "web app + VPN portal, not payroll", "Scope and dates", "- [ ] ask Tom for the jump box name",
                         "see the statement of work and the rules", "> quoted words stay quoted", "Later", "one more line"]
            #expect((0..<9).map { drawn(tv, $0) } == quiet)
            let before = frames(tv)
            var at = 0
            for line in 0..<9 {
                tv.setSelectedRange(NSRange(location: at + 2, length: 0))
                #expect((0..<9).map { drawn(tv, $0) } == quiet.enumerated().map { $0.offset == line ? lines[line] : $0.element })
                // The long link needs a second line on a narrow page.
                if line != 5 { #expect(frames(tv) == before, "line \(line)") }
                at += (lines[line] as NSString).length + 1
            }
            // A selection shows every line it is on, and no other.
            tv.setSelectedRange(NSRange(location: 3, length: (Self.obsidian as NSString).range(of: "## Scope").location - 3 + 1))
            #expect((0..<9).map { drawn(tv, $0) } == Array(lines[0...3]) + Array(quiet[4...]))
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            #expect(frames(tv) == before)
        }
    }

    @Test func theLineBeingTypedOnKeepsItsMarks() throws {
        let desk = try Desk("# 2026-12-25\n\n")
        defer { desk.close() }
        let tv = try desk.overlayView()
        desk.type("## A **bold** word", into: tv)
        #expect(drawn(tv, 2) == "## A **bold** word" && drawn(tv, 0) == "2026-12-25")
        tv.insertNewline(nil)
        #expect(drawn(tv, 2) == "A bold word")
        desk.type("- `x` and _y_", into: tv)
        #expect(drawn(tv, 3) == "- `x` and _y_")
        tv.moveUp(nil)
        #expect(drawn(tv, 2) == "## A **bold** word" && drawn(tv, 3) == "- x and y")
        // Joining two lines, and taking it back.
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "- `x`").location, length: 0))
        tv.deleteBackward(nil)
        #expect(drawn(tv, 2) == "## A **bold** word- `x` and _y_")
        tv.stepThroughHistory(undo: true)
        #expect(tv.string == "# 2026-12-25\n\n## A **bold** word\n- `x` and _y_")
        #expect(drawn(tv, 2) == "A bold word" && drawn(tv, 3) == "- `x` and _y_")
        // Text from elsewhere above it moves the caret's line, which still shows.
        tv.show("# 2026-12-25\n\n**new**\n## A **bold** word\n- `x` and _y_", asStep: false)
        #expect((2...4).map { drawn(tv, $0) } == ["new", "A bold word", "- `x` and _y_"])
    }

    /// Whatever is done to a page, what is on it is what a page opened afresh
    /// with the same text and the same selection has. Asked of the paragraphs
    /// TextKit laid out, not made again for the question.
    @Test(arguments: [1, 2, 3, 4]) func aPageThatIsWorkedOnLooksLikeAFreshOne(seed: UInt64) throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        func random(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(1, limit)))
        }
        func laidOut(_ tv: ContextTextView) -> [String] {
            lay(tv)
            var out: [String] = []
            tv.textLayoutManager?.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
                guard let paragraph = (fragment.textElement as? NSTextParagraph)?.attributedString else { return true }
                var line = ""
                paragraph.enumerateAttribute(.font, in: NSRange(location: 0, length: paragraph.length)) { font, part, _ in
                    let words = (paragraph.string as NSString).substring(with: part)
                    line += (font as? NSFont)?.pointSize ?? 18 < 1 ? "<\(words)>" : words
                }
                out.append(line)
                return true
            }
            return out
        }
        let desk = try Desk(Self.obsidian)
        defer { desk.close() }
        let tv = try desk.overlayView()
        let pieces = ["**", "*", "_", "`", "# ", "\n", "\n\n", "a", " word ", "[[", "]]", "[x](y)", "```\n", "---\n", "**b**", "é", "👩‍👩‍👧"]
        var leftOut = 0
        for step in 0..<150 {
            let length = (tv.string as NSString).length
            var done = ""
            switch random(9) {
            case 0, 1, 2:
                done = pieces[random(pieces.count)]
                tv.insertText(done, replacementRange: tv.selectedRange())
            case 3: done = "delete"; tv.deleteBackward(nil)
            case 4: done = "undo"; tv.stepThroughHistory(undo: true)
            case 5: done = "redo"; tv.stepThroughHistory(undo: false)
            case 6:
                done = "outside"
                let at = (tv.string as NSString).lineRange(for: NSRange(location: random(length), length: 0)).location
                tv.show((tv.string as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "from **elsewhere**\n"), asStep: false)
            case 7:
                done = "select"
                let at = (tv.string as NSString).rangeOfComposedCharacterSequence(at: random(max(1, length - 1))).location
                tv.setSelectedRange((tv.string as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: at, length: min(random(60), length - at))))
            default:
                done = "caret"
                tv.setSelectedRange(NSRange(location: length == 0 ? 0 : (tv.string as NSString).rangeOfComposedCharacterSequence(at: random(max(1, length - 1))).location, length: 0))
            }
            let fresh = ContextTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
            fresh.string = tv.string
            fresh.setSelectedRange(tv.selectedRange())
            fresh.refreshStyling()
            let now = laidOut(tv), wanted = laidOut(fresh)
            #expect(now == wanted, "seed \(seed), step \(step): \(done), \(tv.selectedRange())")
            guard now == wanted else { return }
            leftOut += wanted.count { $0.contains("<") }
        }
        #expect(leftOut > 150, "\(leftOut) lines without their marks")
    }

    @Test func everythingElseSeesTheWholeText() throws {
        let desk = try Desk(Self.obsidian)
        defer { desk.close() }
        let tv = try desk.overlayView()
        let steps = tv.stepCount
        for at in stride(from: 0, to: (Self.obsidian as NSString).length, by: 7) { tv.setSelectedRange(NSRange(location: at, length: at % 3)) }
        #expect(tv.string == Self.obsidian && tv.accessibilityValue() as? String == Self.obsidian && tv.stepCount == steps)
        #expect(try desk.file() == Self.obsidian)
        let board = NSPasteboard(name: .init("context-quiet-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        tv.setSelectedRange(NSRange(location: 0, length: (Self.obsidian as NSString).length))
        tv.writeSelection(to: board, types: tv.writablePasteboardTypes)
        #expect(board.string(forType: .string) == Self.obsidian)
        // Nothing small or clear is in the text to be typed on with.
        tv.textStorage?.enumerateAttributes(in: NSRange(location: 0, length: (Self.obsidian as NSString).length)) { attributes, _, _ in
            #expect((attributes[.font] as? NSFont)?.pointSize ?? 0 > 10 && attributes[.foregroundColor] as? NSColor != .clear)
        }
    }

    @Test func anInputMethodIsLeftAlone() throws {
        let desk = try Desk("# Title\n**one** two\n**three** ")
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
        #expect(drawn(tv, 2) == "**three** ni" && drawn(tv, 1) == "one two" && tv.hasMarkedText())
        tv.insertText("你", replacementRange: tv.markedRange())
        #expect(tv.string.hasSuffix("**three** 你") && drawn(tv, 2) == "**three** 你" && drawn(tv, 1) == "one two")
    }

    @Test func vimMovesThroughTheWholeText() throws {
        let desk = try Desk(Self.obsidian)
        defer { desk.close() }
        let tv = try desk.overlayView(), window = try #require(tv.window)
        tv.setVim(on: true)
        defer { tv.setVim(on: false) }
        for key in VimEditor.keys("<Esc>3G0") { VimPage.event(key, in: window).map(tv.keyDown) }
        #expect(drawn(tv, 2) == "web app + VPN portal, **not** payroll" && drawn(tv, 3) == "Scope and dates")
        for key in VimEditor.keys("f*") { VimPage.event(key, in: window).map(tv.keyDown) }
        #expect(tv.selectedRange().location == (tv.string as NSString).range(of: "**not").location)
        for key in VimEditor.keys("lllj") { VimPage.event(key, in: window).map(tv.keyDown) }
        // The column counts letters of the text, 25 of them, and that line has 20.
        #expect(tv.selectedRange().location == (tv.string as NSString).range(of: "*dates*").location + 6)
        #expect(drawn(tv, 2) == "web app + VPN portal, not payroll" && drawn(tv, 3) == "## Scope and *dates*")
        for key in VimEditor.keys("Vj") { VimPage.event(key, in: window).map(tv.keyDown) }
        #expect(drawn(tv, 4) == "- [ ] ask **Tom** for the `jump box` name")
    }

    @Test func marksAnAIWouldChangeAreDrawn() async throws {
        let desk = try Desk("# Title\nthe **link never** expires, _or_ so\n**other** words\nlast\n")
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.ask("t-a", [("**link never**", "**link always**"), ("last", "**last**")])
        await desk.settleHeld()
        #expect(tv.held?.marks.count == 2)
        #expect(drawn(tv, 0) == "Title" && drawn(tv, 2) == "other words")
        #expect(!drawn(tv, 1).contains("_"))
        #expect(tv.string.contains("the **link never** expires"))
        // The change kept, the page is an ordinary one again.
        tv.heldPage?.keep()
        await desk.settleHeld()
        #expect(tv.string.contains("**link always**"))
        #expect(drawn(tv, 1) == "the link always expires, or so")
    }

    // MARK: - The mouse

    /// What `mouseDown` does, without AppKit's own loop that waits for the
    /// button: that can stop the main run loop, and then the whole test run
    /// ends early. With CONTEXT_REAL_CLICKS=1 real events go through it; do
    /// that with this suite alone.
    func click(_ tv: ContextTextView, at point: NSPoint, count: Int = 1) throws {
        guard ProcessInfo.processInfo.environment["CONTEXT_REAL_CLICKS"] == nil else { return try reallyClick(tv, at: point, count: count) }
        tv.quiet.willClick(count)
        tv.isMouseSelecting = true
        let caret = NSRange(location: tv.characterIndexForInsertion(at: point), length: 0)
        tv.setSelectedRange(count == 1 ? caret : tv.selectionRange(forProposedRange: caret, granularity: .selectByWord))
        if count == 1 { tv.quiet.didClick(at: point) }
        tv.isMouseSelecting = false
    }

    func reallyClick(_ tv: ContextTextView, at point: NSPoint, count: Int) throws {
        let window = try #require(tv.window)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: tv.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0))
        }
        nonisolated(unsafe) let down = try event(.leftMouseDown), up = try event(.leftMouseUp)
        var isDone = false
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                NSApplication.shared.postEvent(up, atStart: true)
                tv.mouseDown(with: down)
                isDone = true
            }
        }
        while !isDone { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
    }

    @Test(arguments: [18.0, 22]) func aClickGoesToTheLetterThatWasClicked(size: Double) throws {
        let was = ContextSettings.shared.fontSize
        defer { ContextSettings.shared.fontSize = was }
        ContextSettings.shared.fontSize = size
        let desk = try Desk(Self.obsidian)
        defer { desk.close() }
        let tv = try desk.overlayView(), text = tv.string as NSString
        let end = NSRange(location: text.length, length: 0)
        desk.pump(0.2)
        for (words, line) in [("Larkspur kickoff", 0), ("not", 2), ("payroll", 2), ("Scope and", 3), ("dates", 3), ("Tom", 4), ("jump box", 4), ("name", 4), ("the statement of work", 5), ("Later", 7)] {
            let place = text.range(of: words, range: text.range(of: Self.obsidian.components(separatedBy: "\n")[line]))
            for index in place.location..<NSMaxRange(place) {
                for isLeft in [true, false] {
                    tv.setSelectedRange(end)
                    tv.scrollRangeToVisible(place)
                    lay(tv)
                    let letter = try #require(tv.rect(forCharacterRange: NSRange(location: index, length: 1)))
                    try click(tv, at: NSPoint(x: isLeft ? letter.minX + letter.width * 0.2 : letter.maxX - letter.width * 0.2, y: letter.midY))
                    #expect(tv.selectedRange() == NSRange(location: isLeft ? index : index + 1, length: 0), "\(words), letter \(index - place.location), \(isLeft ? "left" : "right") half")
                    #expect(drawn(tv, line) == Self.obsidian.components(separatedBy: "\n")[line])
                }
            }
        }
    }

    @Test func aDoubleClickTakesTheWordThatWasClicked() throws {
        let desk = try Desk(Self.obsidian)
        defer { desk.close() }
        let tv = try desk.overlayView(), text = tv.string as NSString
        desk.pump(0.2)
        for words in ["kickoff", "not", "payroll", "dates", "rules"] {
            tv.setSelectedRange(NSRange(location: text.length, length: 0))
            tv.scrollRangeToVisible(text.range(of: words, options: .backwards))
            lay(tv)
            let place = text.range(of: words, options: .backwards), letter = try #require(tv.rect(forCharacterRange: NSRange(location: place.location + 1, length: 1)))
            let point = NSPoint(x: letter.midX, y: letter.midY)
            try click(tv, at: point)
            try click(tv, at: point, count: 2)
            #expect(tv.selectedRange() == place, "\(words)")
        }
    }

    /// A tab goes to its stop whatever its size.
    @Test func aHeadingWrittenWithATabStartsAtTheEdge() throws {
        let tv = page("Title\n#\tTabbed\nplain")
        lay(tv)
        let text = tv.string as NSString
        let heading = try #require(tv.rect(forCharacterRange: NSRange(location: text.range(of: "Tabbed").location, length: 1)))
        let plain = try #require(tv.rect(forCharacterRange: NSRange(location: text.range(of: "plain").location, length: 1)))
        #expect(abs(heading.minX - plain.minX) < 1, "\(heading.minX) \(plain.minX)")
        #expect(tv.string.contains("#\tTabbed"))
    }

    /// Both marks of a pair or neither, or deleting the words would leave a
    /// mark behind that nobody saw.
    @Test func aDragTakesBothMarksOfAPairOrNeither() throws {
        let desk = try Desk("Title\nweb portal, **not** payroll\n## Scope and *dates*\n**_both_** ways\nend")
        defer { desk.close() }
        let tv = try desk.overlayView(), text = tv.string as NSString
        func x(_ index: Int, atEnd: Bool) throws -> NSPoint {
            let letter = try #require(tv.rect(forCharacterRange: NSRange(location: index, length: 1)))
            return NSPoint(x: atEnd ? letter.maxX : letter.minX, y: letter.midY)
        }
        // From a letter to a letter, each end a little to either side.
        for (from, to, taken) in [
            ("not", "not", "**not**"), ("ot", "ot", "ot"), ("no", "no", "no"), ("portal", "not", "portal, **not**"), ("not", "payroll", "**not** payroll"),
            ("Scope", "dates", "## Scope and *dates*"), ("Scope", "Scope", "Scope"), ("both", "both", "**_both_**"), ("bot", "bot", "bot"), ("both", "ways", "**_both_** ways"),
        ] {
            for (left, right) in [(-1.0, -1.0), (-1, 1), (1, -1), (1, 1)] {
                tv.setSelectedRange(NSRange(location: text.length, length: 0))
                lay(tv)
                var start = try x(text.range(of: from).location, atEnd: false), end = try x(NSMaxRange(text.range(of: to)) - 1, atEnd: true)
                start.x += left
                end.x += right
                tv.quiet.willClick(1)
                tv.isMouseSelecting = true
                let first = tv.characterIndexForInsertion(at: start), last = tv.characterIndexForInsertion(at: end)
                tv.setSelectedRange(NSRange(location: first, length: last - first))
                tv.quiet.didClick(at: start)
                tv.isMouseSelecting = false
                #expect(text.substring(with: tv.selectedRange()) == taken, "\(from) to \(to), \(left) \(right)")
            }
        }
    }

    // MARK: - The arrow keys

    static let formatted = ["a line of plain words that is long enough for this", "", "more plain words that go on for quite some way here", "a **bold** and `code` line with **more bold** in it here", "a line of plain words that is long enough for this",
                            "read [the words](https://example.com/a) and more", "a line of plain words that is long enough for this", "## a heading with *some* words in it for this", "a line of plain words that is long enough for this"].joined(separator: "\n")

    /// The marks that appear where the caret comes to don't push it aside.
    @Test func upAndDownKeepTheirColumn() throws {
        let desk = try Desk(Self.formatted)
        defer { desk.close() }
        let tv = try desk.overlayView(), text = tv.string as NSString
        func line(_ place: Int) -> Int { text.substring(to: place).count { $0 == "\n" } }
        func x(_ place: Int) -> CGFloat { lay(tv); return tv.rect(forCharacterRange: NSRange(location: place, length: 1))?.minX ?? -1 }
        for start in [text.range(of: "more plain").location + 20, text.range(of: "read").location + 9] {
            tv.setSelectedRange(NSRange(location: start, length: 0))
            let column = x(start), first = line(start)
            for (n, down) in [(1, true), (2, true), (3, true), (2, false), (1, false), (0, false), (1, true), (0, false)] {
                lay(tv)
                if down { tv.moveDown(nil) } else { tv.moveUp(nil) }
                let place = tv.selectedRange().location
                #expect(line(place) == first + n && abs(x(place) - column) < 9, "from \(start) \(down ? "down" : "up") to \(n): \(tv.selectedRange()) at \(x(place)), \(column)")
            }
            #expect(tv.selectedRange() == NSRange(location: start, length: 0))
            // The same with Shift, and one end of the selection stays.
            for (n, down) in [(1, true), (2, true), (3, true), (2, false), (1, false), (0, false), (-1, false), (0, true), (1, true)] {
                lay(tv)
                if down { tv.moveDownAndModifySelection(nil) } else { tv.moveUpAndModifySelection(nil) }
                let range = tv.selectedRange(), head = range.location == start ? NSMaxRange(range) : range.location
                #expect(range.location == start || NSMaxRange(range) == start)
                #expect(line(head) == first + n && (abs(x(head) - column) < 9 || first + n == 1), "from \(start) shift \(down ? "down" : "up") to \(n): \(range) at \(x(head)), \(column)")
            }
            // Then sideways, from the end that moved.
            let range = tv.selectedRange()
            tv.moveLeftAndModifySelection(nil)
            #expect(tv.selectedRange() == NSRange(location: start, length: range.length - 1), "\(range) \(tv.selectedRange())")
        }
    }

    /// A line of several rows is entered at its first from above, and at its
    /// last from below, and the ends of the page stop the caret.
    @Test func upAndDownThroughRowsAndToTheEnds() throws {
        let long = "**One** paragraph with [a link](https://example.com/" + String(repeating: "a-long-path/", count: 9) + ") and " + String(repeating: "many `more` words ", count: 12)
        let desk = try Desk("first line of it\n" + long + "\nand the **last** line")
        defer { desk.close() }
        let tv = try desk.overlayView(), text = tv.string as NSString
        tv.setSelectedRange(NSRange(location: 8, length: 0))
        var seen: [NSRange] = [tv.selectedRange()]
        repeat { lay(tv); tv.moveDown(nil); seen.append(tv.selectedRange()) } while seen.last != seen.dropLast().last && seen.count < 40
        #expect(seen.last == NSRange(location: text.length, length: 0) || NSLocationInRange(seen.last?.location ?? 0, text.range(of: "and the **last** line")))
        #expect(seen.count > 7 && seen.count < 20, "\(seen)")
        let places = seen.map(\.location)
        #expect(places == places.sorted(), "\(places)")
        // The way back goes through the same places.
        seen = [tv.selectedRange()]
        repeat { lay(tv); tv.moveUp(nil); seen.append(tv.selectedRange()) } while seen.last != seen.dropLast().last && seen.count < 40
        #expect(seen.last?.location ?? 99 <= 8 && Set(places.filter { $0 < text.range(of: "\nand the").location }).isSubset(of: Set(seen.map(\.location))), "\(places) \(seen)")
    }

    @Test func theAddressOpensFromTheWords() throws {
        let tv = page(Self.obsidian)
        var opened: [String] = []
        tv.onOpenURL = { opened.append($0.absoluteString) }
        put(tv, "statement of work")
        #expect(tv.openURLAtCaret())
        #expect(opened == ["https://example.com/files/a_long_name_(v2)"])
        put(tv, "payroll")
        #expect(!tv.openURLAtCaret())
    }

    // MARK: - Long notes

    /// One line of an API's answer, or of a program's output. Patterns that
    /// look over the same letters again and again took minutes for this much.
    @Test(arguments: [#"{"_index": "logs", "_id": "a_b", "_score": 1.0, "_source": {"at": "x"}}, "#, "**bold** *slanted* `code` [a](b) [[c]] _d_ ", "[ ", "[a ", "](", "**", "* a*b ", "__a_b ", "` a ``", "_", "[[a|", "https://a_b_", "abcdefgh", "a_"])
    func aVeryLongLineIsStyledInAMoment(piece: String) {
        let storage = NSTextStorage(string: "Title\nhttps://example.com \"" + String(repeating: piece, count: (piece.count(where: { $0 == "*" }) > 4 ? 150_000 : 600_000) / piece.count))
        let started = Date()
        MarkdownStyling.apply(to: storage)
        let took = Date().timeIntervalSince(started)
        print("styled \(piece.prefix(12)) in \(took)")
        #expect(took < 30, "\(piece) \(took)")
    }

    /// The page stands still when everything is selected and let go again.
    @Test(arguments: [1_500, 12_000]) func selectingAllMovesNothing(count: Int) throws {
        let lines = (0..<count).map { $0 % 3 == 0 ? "\($0) a line with **bold** words " + String(repeating: "and more of them ", count: 6) : "\($0) a line with **bold** words" }
        let desk = try Desk("# Title\n" + lines.joined(separator: "\n"))
        defer { desk.close() }
        let tv = try desk.overlayView(), clip = try #require(tv.enclosingScrollView?.contentView), text = tv.string as NSString
        let caret = text.range(of: "\n\(count / 2 + 1) ").location + 5
        tv.setSelectedRange(NSRange(location: caret, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        desk.pump(0.3)
        func top() throws -> CGFloat { try #require(tv.top(of: caret)) - clip.bounds.minY }
        func shows() -> Bool { tv.shownRange.map { NSLocationInRange(caret, $0) } ?? false }
        let before = try top()
        try #require(before > 0 && before < clip.bounds.height, "\(before)")
        for selection in [NSRange(location: 0, length: text.length), NSRange(location: caret, length: 0), NSRange(location: 40, length: text.length - 80), NSRange(location: caret + 1, length: 0)] {
            let started = Date()
            tv.setSelectedRange(selection)
            print("select \(count) \(selection) \(Date().timeIntervalSince(started))")
            desk.pump(0.2)
            let after = try top()
            // With the marks of its line in front of it the caret can be one row down.
            #expect(abs(after - before) < 30 && shows(), "\(selection): \(before) \(after)")
        }
        // Lines far away have what they should have when they come into sight.
        for (selection, isShown) in [(NSRange(location: 0, length: text.length), true), (NSRange(location: caret, length: 0), false)] {
            tv.setSelectedRange(selection)
            for part in [0.1, 0.9, 0.5] {
                tv.scrollRangeToVisible(NSRange(location: Int(Double(text.length) * part), length: 0))
                desk.pump(0.1)
                var seen = 0
                let shown = try #require(tv.shownRange), layout = try #require(tv.textLayoutManager)
                layout.enumerateTextLayoutFragments(from: layout.location(layout.documentRange.location, offsetBy: shown.location)) { fragment in
                    let at = layout.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
                    guard at < NSMaxRange(shown), let words = (fragment.textElement as? NSTextParagraph)?.attributedString else { return false }
                    let mark = (words.string as NSString).range(of: "**")
                    if mark.length > 0, !NSLocationInRange(caret, NSRange(location: at, length: words.length)) {
                        seen += 1
                        #expect(((words.attribute(.font, at: mark.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 > 1) == isShown, "\(part) \(at)")
                    }
                    return true
                }
                #expect(seen > 5, "\(seen)")
            }
        }
        tv.scrollRangeToVisible(tv.selectedRange())
        #expect(shows())
    }

    /// A key in the properties styles its own line, not all of the note.
    @Test func typingInThePropertiesCostsALine() throws {
        let desk = try Desk("---\ntags: a\n---\n\n# Title\n" + String(repeating: "a line with **bold** words\n", count: 400) + "end")
        defer { desk.close() }
        let tv = try desk.overlayView(), storage = try #require(tv.textStorage)
        final class Seen: @unchecked Sendable { var letters = 0 }
        let seen = Seen()
        let token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { note in
            let storage = note.object as? NSTextStorage
            seen.letters = max(seen.letters, storage?.editedRange.length ?? 0)
        }
        defer { NotificationCenter.default.removeObserver(token) }
        func font(_ words: String) -> NSFont? { storage.attribute(.font, at: storage.mutableString.range(of: words).location, effectiveRange: nil) as? NSFont }
        for words in ["tags: a", "Title"] {
            put(tv, words, after: 2)
            seen.letters = 0
            desk.type("x", into: tv)
            #expect(seen.letters < 60, "\(words): \(seen.letters)")
            #expect(font("le") == ContextTheme.titleFont && font("gs: a") == ContextTheme.bodyFont)
        }
        // The rule that ends them gone, all of it is styled again.
        tv.insertText("x", replacementRange: NSRange(location: storage.mutableString.range(of: "---\n\n").location, length: 0))
        #expect(font("---") == ContextTheme.titleFont && font("Tixtle") == ContextTheme.headingFont(1))
    }

    /// An empty line under the title is most of the space under it, and a
    /// word typed there doesn't move.
    @Test func theSpaceUnderTheTitle() throws {
        func body(_ text: String, _ words: String) throws -> CGFloat {
            let tv = page(text)
            lay(tv)
            return try #require(tv.top(of: (text as NSString).range(of: words).location))
        }
        let size = ContextSettings.shared.fontSize
        let close = try body("# Title\nbody", "body"), apart = try body("# Title\n\nbody", "body")
        #expect(abs(apart - close - size) < 2, "\(close) \(apart)")
        let desk = try Desk("# Title\n\nbody")
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setSelectedRange(NSRange(location: 8, length: 0))
        lay(tv)
        let before = frames(tv)
        desk.type("x", into: tv)
        #expect(frames(tv) == before)
    }

    /// Only the line the caret left and the one it came to are laid out anew.
    @Test func aBigNoteCostsTwoLines() throws {
        let line = "a line with **bold** words and `code`\n", plain = "a line with plain words and not code \n", count = 100_000
        let desk = try Desk("# Title\n" + String(repeating: line + plain + plain + plain, count: count / 4) + "end")
        defer { desk.close() }
        let tv = try desk.overlayView(), storage = try #require(tv.textStorage)
        final class Seen: @unchecked Sendable { var letters = 0, edits = 0 }
        let seen = Seen()
        let token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { note in
            let storage = note.object as? NSTextStorage
            seen.letters += storage?.editedRange.length ?? 0
            seen.edits += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let size = (line as NSString).length
        for place in [count / 2, count / 2 + 1, 4, count - 4] {
            seen.letters = 0
            seen.edits = 0
            tv.setSelectedRange(NSRange(location: 8 + place * size + 5, length: 0))
            #expect(seen.letters <= 2 * size && seen.edits <= 2)
        }
    }

    /// Above the caret a long address goes away and its line gets shorter:
    /// the caret's line stays where it is on the screen.
    @Test func theCaretsLineStandsStillInTheMiddleOfALongNote() throws {
        let filler = String(repeating: "a line of plain words\n", count: 60)
        let link = "read [the words](https://example.com/" + String(repeating: "a-long-path/", count: 12) + ") now"
        let desk = try Desk("# Title\n" + filler + link + "\nbelow it\n" + filler)
        defer { desk.close() }
        let tv = try desk.overlayView(), clip = try #require(tv.enclosingScrollView?.contentView)
        put(tv, "below it")
        let below = tv.selectedRange().location
        put(tv, "the words")
        lay(tv)
        clip.scroll(to: NSPoint(x: 0, y: try #require(tv.top(of: tv.selectedRange().location)) - 150))
        desk.pump(0.2)
        func top() throws -> CGFloat { try #require(tv.top(of: below)) - clip.bounds.minY }
        let before = try top()
        try #require(before > 150 && before < clip.bounds.height, "\(before)")
        put(tv, "below it")
        desk.pump(0.1)
        let after = try top()
        #expect(abs(after - before) < 1.5, "\(before) \(after)")
        #expect(drawn(tv, 61) == "read the words now")
    }
}
