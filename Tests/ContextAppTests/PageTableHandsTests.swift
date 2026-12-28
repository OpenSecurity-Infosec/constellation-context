import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import ObjectiveC
import Testing

/// The keys and the mouse on a page with tables: what happens while the page
/// scrolls, before it is laid out, and when AppKit's own way isn't enough.
@MainActor
@Suite(.serialized) struct PageTableHandsTests {
    private let marks = EditorQuietMarksTests()

    private func open(_ text: String, width: CGFloat = 1180) throws -> (desk: Desk, tv: ContextTextView) {
        let desk = try Desk(text)
        desk.controller.window.setContentSize(NSSize(width: width, height: 760))
        let tv = try desk.overlayView()
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        desk.pump(0.2)
        marks.lay(tv)
        return (desk, tv)
    }

    private func line(_ tv: ContextTextView, _ place: Int) -> Int { (tv.string as NSString).substring(to: place).count { $0 == "\n" } }

    // MARK: - The mouse

    /// One of AppKit's methods does this instead for a while.
    private func replacing(_ type: AnyClass, _ name: Selector, with block: Any, _ body: () throws -> Void) throws {
        let method = try #require(class_getInstanceMethod(type, name)), new = imp_implementationWithBlock(block)
        let old = method_setImplementation(method, new)
        defer {
            method_setImplementation(method, old)
            imp_removeBlock(new)
        }
        try body()
    }

    /// `mouseDown` as it is, but for AppKit's own loop, which waits for the
    /// button and can end the test run: `loop` does what that did.
    ///
    /// - Parameter up: where the button comes up, in the window. Nil when
    ///   AppKit doesn't wait for it.
    private func press(_ tv: ContextTextView, at point: NSPoint, count: Int = 1, up: NSPoint?, _ loop: @escaping () -> Void) throws {
        let window = try #require(tv.window)
        func event(_ type: NSEvent.EventType, _ place: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0))
        }
        let down = try event(.leftMouseDown, tv.convert(point, to: nil)), last = try up.map { try event(.leftMouseUp, $0) } ?? down
        let mouse: @convention(block) (NSTextView, NSEvent) -> Void = { _, _ in MainActor.assumeIsolated(loop) }
        let current: @convention(block) (NSApplication) -> NSEvent? = { _ in last }
        try replacing(NSTextView.self, #selector(NSResponder.mouseDown(with:)), with: mouse) {
            try replacing(NSApplication.self, #selector(getter: NSApplication.currentEvent), with: current) { tv.mouseDown(with: down) }
        }
    }

    static let long = "# Larkspur\na blog\n" + (0..<8).map { "Paragraph \($0) which says a thing or two about what was found.\n" }.joined()
        + "\n| Finding | Severity | Evidence |\n| --- | --- | --- |\n" + (0..<14).map { "| Row \($0) says a good deal more than anyone wants to know about it, and then goes on for another while | High | No TTL on the token, and nobody was told of \($0) |\n" }.joined()
        + (0..<30).map { "After \($0) which says a thing.\n" }.joined()

    /// The page scrolls while the button is down. What is taken begins where
    /// that went down, not at what lies there now.
    @Test(arguments: [("Paragraph 3", 330), ("Row 2 ", 330), ("After 9 ", 330), ("Paragraph 3", 740), ("Row 2 ", 790)], [CGFloat(420), 506]) func aDragThatScrollsThePage(drag: (start: String, end: CGFloat), off: CGFloat) throws {
        let (desk, tv) = try open(Self.long, width: 1180)
        defer { desk.close() }
        let (start, foot) = drag, text = tv.string as NSString, from = text.range(of: start).location, clip = try #require(tv.enclosingScrollView?.contentView)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        desk.pump(0.1)
        // Down over the rows for one that starts above them, or up.
        let isUp = start.hasPrefix("After")
        tv.scroll(by: max(0, try #require(tv.top(of: from)) - 300) - clip.bounds.minY)
        desk.pump(0.1)
        marks.lay(tv)
        let row = try #require(tv.textLayoutManager.flatMap { layout in layout.location(layout.documentRange.location, offsetBy: text.lineRange(for: NSRange(location: from, length: 0)).location).flatMap(layout.textLayoutFragment) })
        let cell = (row as? TableFragment)?.line?.cells.first { $0.words != nil }
        #expect((cell != nil) == start.hasPrefix("Row"), "a row of more than one line is drawn by itself")
        let origin = tv.textContainerOrigin, point = NSPoint(x: origin.x + (cell == nil ? 2 : 1), y: origin.y + row.layoutFragmentFrame.minY + (cell.map { $0.frame.minY + 12 } ?? 14))
        let place = tv.quiet.tables.hit(at: point, near: tv.characterIndexForInsertion(at: point))?.index ?? tv.characterIndexForInsertion(at: point)
        #expect(abs(place - from) < 3, "\(place) \(from)")
        // Over a row, or below the window.
        let end = NSPoint(x: tv.convert(NSPoint(x: origin.x + 1, y: 0), to: nil).x, y: clip.convert(NSPoint(x: 0, y: clip.bounds.minY + foot), to: nil).y)
        var to = -1
        try press(tv, at: point, up: end) {
            tv.scroll(by: isUp ? -off : off)
            tv.textLayoutManager?.textViewportLayoutController.layoutViewport()
            var there = tv.convert(end, from: nil)
            there.y = min(there.y, clip.bounds.maxY - 1)
            let near = tv.characterIndexForInsertion(at: there)
            to = tv.quiet.tables.hit(at: there, near: near)?.index ?? near
            tv.setSelectedRange(NSRange(location: min(place, near), length: abs(near - place)))
        }
        #expect((foot > 700 || tv.quiet.tables.table(at: to) != nil) && abs(line(tv, to) - line(tv, place)) > 2, "\(to)")
        #expect(tv.selectedRange() == NSRange(location: min(place, to), length: abs(to - place)))
    }

    /// The same with real events through AppKit's loop. As with real clicks
    /// (`EditorQuietMarksTests.click`), run it alone.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_REAL_CLICKS"] != nil), arguments: ["Paragraph 3", "Row 2 "], [false, true]) func aRealDragThatScrollsThePage(start: String, endsOutside: Bool) throws {
        let (desk, tv) = try open(Self.long, width: 1180)
        defer { desk.close() }
        let text = tv.string as NSString, from = text.range(of: start).location, window = try #require(tv.window), clip = try #require(tv.enclosingScrollView?.contentView)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.scroll(by: max(0, try #require(tv.top(of: from)) - 300) - clip.bounds.minY)
        desk.pump(0.2)
        let page = clip.bounds.minY
        func event(_ type: NSEvent.EventType, _ place: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        let top = try #require(tv.top(of: from)), down = tv.convert(NSPoint(x: tv.textContainerOrigin.x + 1, y: top + 14), to: nil), foot = NSPoint(x: down.x + 20, y: -30), last = endsOutside ? foot : NSPoint(x: foot.x, y: 200)
        nonisolated(unsafe) let first = try #require(event(.leftMouseDown, down))
        var isDone = false, sent = 0
        let timer = Timer(timeInterval: 0.03, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !isDone else { return }
                sent += 1
                let isUp = clip.bounds.minY >= page + 300 || sent > 300
                if let next = event(isUp ? .leftMouseUp : .leftMouseDragged, isUp ? last : foot) { NSApplication.shared.postEvent(next, atStart: false) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.perform { MainActor.assumeIsolated { tv.mouseDown(with: first); isDone = true } }
        let end = Date().addingTimeInterval(30)
        while !isDone, Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        timer.invalidate()
        let taken = tv.selectedRange(), shown = try #require(tv.shownRange), foremost = endsOutside ? NSMaxRange(shown) : tv.characterIndexForInsertion(at: tv.convert(last, from: nil))
        print("real drag from \(start): \(taken), page at \(clip.bounds.minY), \(shown) shows")
        #expect(isDone && clip.bounds.minY >= page + 300 && abs(taken.location - from) < 3, "\(from) \(taken)")
        // The row that was let go on, or the last one that shows.
        #expect(abs(line(tv, NSMaxRange(taken)) - line(tv, foremost)) < 2, "\(taken) \(shown)")
    }

    /// AppKit asks this when a drag of selected words begins, and NSTextView
    /// has nothing of its own to do then.
    @Test func selectedWordsCanBeDragged() throws {
        let (desk, tv) = try open("Title\nsome words\n")
        defer { desk.close() }
        tv.draggingSession(NSDraggingSession(), willBeginAt: .zero)
        #expect(tv.isMouseDragging)
        tv.releaseMouse()
        #expect(!tv.isMouseBusy)
    }

    /// Selected words that are dragged from a row stay selected, or AppKit
    /// could not take them away from there. It says that they are dragged
    /// before the loop is over, or after it.
    @Test(arguments: [false, true]) func wordsThatAreDraggedStaySelected(saysSo: Bool) throws {
        let (desk, tv) = try open(Self.long, width: 640)
        defer { desk.close() }
        let text = tv.string as NSString, whole = NSUnionRange(text.range(of: "Paragraph 7"), text.lineRange(for: text.range(of: "| Row 1 ")))
        tv.scrollRangeToVisible(text.range(of: "Row 1 "))
        tv.setSelectedRange(whole)
        desk.pump(0.1)
        let top = try #require(tv.top(of: text.range(of: "| Row 0 ").location)), point = NSPoint(x: tv.textContainerOrigin.x + 10, y: top + 20)
        #expect(tv.quiet.tables.hit(at: point, near: tv.characterIndexForInsertion(at: point))?.isDrawn == true)
        try press(tv, at: point, up: nil) { tv.isMouseDragging = saysSo }
        #expect(tv.selectedRange() == whole)
        tv.releaseMouse()
        #expect(tv.selectedRange() == whole)
        // Let go without a drag, it is a click.
        try press(tv, at: point, up: tv.convert(point, to: nil)) { tv.setSelectedRange(NSRange(location: tv.characterIndexForInsertion(at: point), length: 0)) }
        #expect(tv.selectedRange().length == 0 && line(tv, tv.selectedRange().location) == line(tv, text.range(of: "| Row 0 ").location))
    }

    /// What opens a link, instead of the browser.
    private func openings(_ body: () throws -> Void) throws -> Int {
        var opened = 0
        let clicked: @convention(block) (NSTextView, Any, Int) -> Void = { _, _, _ in opened += 1 }
        try replacing(NSTextView.self, #selector(NSTextView.clicked(onLink:at:)), with: clicked, body)
        return opened
    }

    /// A click where no words are is none on the link beside them.
    @Test func aClickOnAnEmptyCellStaysInIt() throws {
        let link = "https://example.com/" + String(repeating: "a-long-path/", count: 6)
        let (desk, tv) = try open("Title\n\n| One | Two | Three |\n|---|---|---|\n|  | \(link) | \(String(repeating: "long words ", count: 12)) |\n\nend", width: 480)
        defer { desk.close() }
        let text = tv.string as NSString, row = text.range(of: "|  |").location, end = NSRange(location: text.length, length: 0)
        let layout = try #require(tv.textLayoutManager)
        let fragment = try #require(layout.location(layout.documentRange.location, offsetBy: row).flatMap(layout.textLayoutFragment) as? TableFragment), cells = try #require(fragment.line?.cells)
        #expect(cells.count == 2)
        let y = tv.textContainerOrigin.y + fragment.layoutFragmentFrame.minY + 24, first = NSPoint(x: tv.textContainerOrigin.x + 6, y: y)
        for count in [1, 2] {
            tv.setSelectedRange(end)
            marks.lay(tv)
            let opened = try openings { try press(tv, at: first, count: count, up: tv.convert(first, to: nil)) {} }
            #expect(opened == 0 && tv.selectedRange() == NSRange(location: row + 2, length: 0), "\(count): \(tv.selectedRange())")
        }
        // On its letters it is one.
        tv.setSelectedRange(end)
        marks.lay(tv)
        let there = NSPoint(x: tv.textContainerOrigin.x + cells[0].frame.minX + 8, y: tv.textContainerOrigin.y + fragment.layoutFragmentFrame.minY + cells[0].frame.minY + 12)
        #expect(try openings { try press(tv, at: there, up: tv.convert(there, to: nil)) {} } == 1)
        #expect(NSLocationInRange(tv.selectedRange().location, text.range(of: link)))
    }

    @Test func aClickOnTheNameOfAColumnOpensNothing() throws {
        let names = (1...8).map { "Name\($0)" }
        let (desk, tv) = try open("Title\n\n| " + names.joined(separator: " | ") + " |\n|" + String(repeating: "---|", count: 8) + "\n| https://example.com/a |" + String(repeating: " cell |", count: 7) + "\n\nend", width: 420)
        defer { desk.close() }
        let text = tv.string as NSString, place = text.range(of: "https"), layout = try #require(tv.textLayoutManager)
        let fragment = try #require(layout.location(layout.documentRange.location, offsetBy: text.lineRange(for: place).location).flatMap(layout.textLayoutFragment) as? TableFragment)
        let cells = try #require(fragment.line?.cells), name = try #require(cells.first { $0.text.string == "Name1" }), value = try #require(cells.first { $0.words != nil })
        func click(_ frame: NSRect) throws -> Int {
            tv.setSelectedRange(NSRange(location: text.length, length: 0))
            marks.lay(tv)
            let point = NSPoint(x: tv.textContainerOrigin.x + frame.minX + 6, y: tv.textContainerOrigin.y + fragment.layoutFragmentFrame.minY + frame.midY)
            return try openings { try press(tv, at: point, up: tv.convert(point, to: nil)) {} }
        }
        #expect(try click(name.frame) == 0 && tv.selectedRange() == NSRange(location: place.location, length: 0))
        #expect(try click(value.frame) == 1)
    }

    // MARK: - Keys

    static let lines = "Title\n\nplain line one\na **bold** line and more\n## a heading `x`\nthe *last* one of them\n\n| Host | Port | State |\n|---|---|---|\n| gateway | 443 | open |\n| jump box | 22 | shut |\n| printer | 9100 | open |\n\nend of it"

    /// Keys that come before the line the caret came to is laid out do what
    /// they do after it.
    @Test(arguments: [CGFloat(420), 640, 1180]) func keysRightAfterTheCaretMoved(width: CGFloat) throws {
        let (desk, tv) = try open(Self.lines, width: width)
        defer { desk.close() }
        let base = Self.lines as NSString
        let keys: [(String, () -> Void)] = [
            ("⌫", { tv.deleteBackward(nil) }), ("⌫⌫", { tv.deleteBackward(nil); tv.deleteBackward(nil) }), ("⌦", { tv.deleteForward(nil) }), ("⌥⌫", { tv.deleteWordBackward(nil) }), ("⌥⌦", { tv.deleteWordForward(nil) }),
            ("⌃K", { tv.deleteToEndOfParagraph(nil) }), ("⌘⌫", { tv.deleteToBeginningOfLine(nil) }), ("↩", { tv.insertNewline(nil) }), ("a letter", { desk.type("z", into: tv) }), ("⌃T", { tv.transpose(nil) }), ("nothing", {}),
            ("words", { tv.setSelectedRange(NSRange(location: tv.selectedRange().location, length: 30)); tv.deleteBackward(nil) }), ("over words", { tv.setSelectedRange(NSRange(location: tv.selectedRange().location, length: 30)); desk.type("z", into: tv) }),
        ]
        for (words, offset) in [("plain line", 6), ("a **bold**", 5), ("line and more", 8), ("a heading", 3), ("## a", 0), ("last", 2), ("| Host", 4), ("| --", 2), ("|---", 2), ("gateway", 3), ("jump box", 5), ("9100", 4), ("printer", 0)] {
            guard base.range(of: words).length > 0 else { continue }
            let place = NSRange(location: base.range(of: words).location + offset, length: 0)
            for (name, press) in keys {
                var found: [String] = []
                for isLaidOut in [true, false] {
                    tv.string = Self.lines
                    tv.refreshStyling()
                    tv.setSelectedRange(NSRange(location: base.length, length: 0))
                    marks.lay(tv)
                    tv.setSelectedRange(place)
                    if isLaidOut { marks.lay(tv) }
                    press()
                    if isLaidOut { marks.lay(tv) }
                    desk.type("x", into: tv)
                    if isLaidOut { marks.lay(tv) }
                    desk.type("y", into: tv)
                    found.append(tv.string)
                }
                #expect(found[0] == found[1], "\(name) at \(words)")
                if name == "⌫" { #expect(found[1] == base.replacingCharacters(in: NSRange(location: place.location - 1, length: 1), with: "xy"), "\(words)") }
            }
        }
    }

    /// ⇧↓ after plain moves that showed other lines' marks.
    @Test(arguments: ["| a line | which says | a thing |", "a **line** which says a thing", "a line which says a thing"], [true, false]) func thePageFollowsShiftDown(line: String, down: Bool) throws {
        let isTable = line.hasPrefix("|")
        let (desk, tv) = try open("# Title\n\n" + (isTable ? "| a | b | c |\n|---|---|---|\n" : "") + String(repeating: line + "\n", count: 60) + "end")
        defer { desk.close() }
        let clip = try #require(tv.enclosingScrollView?.contentView)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: line).location + 3, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        desk.pump(0.1)
        for _ in 0..<6 { if down { tv.moveDown(nil) } else { tv.moveUp(nil) } }
        let from = tv.selectedRange().location
        func isInSight(_ place: Int) throws -> Bool { let top = try #require(tv.top(of: place)); return top >= clip.bounds.minY - 1 && top + 20 <= clip.bounds.maxY + 1 }
        for step in 0..<40 {
            let page = clip.bounds.minY
            tv.moveDownAndModifySelection(nil)
            desk.pump(0.01)
            // On plain lines the move is AppKit's, which goes half a page.
            #expect(!line.contains(where: { "|*".contains($0) }) || clip.bounds.minY - page < 80, "a line at a time, \(step): \(page) \(clip.bounds.minY)")
            let range = tv.selectedRange()
            try #require(try range.location == from && isInSight(NSMaxRange(range)), "\(step): \(range) at \(String(describing: tv.top(of: NSMaxRange(range)))), window \(clip.bounds)")
        }
        #expect(self.line(tv, NSMaxRange(tv.selectedRange())) >= self.line(tv, from) + 40 && clip.bounds.minY > 300)
        // And back up, past where it began.
        tv.setSelectedRange(NSRange(location: NSMaxRange(tv.selectedRange()), length: 0))
        tv.moveUp(nil)
        for step in 0..<38 {
            tv.moveUpAndModifySelection(nil)
            desk.pump(0.01)
            try #require(try isInSight(tv.selectedRange().location), "up \(step): \(tv.selectedRange()) at \(String(describing: tv.top(of: tv.selectedRange().location))), window \(clip.bounds)")
        }
    }

    /// j and k by themselves go past the line of dashes, as the arrows do.
    @Test func vimGoesPastTheLineOfDashes() throws {
        let text = PageTableTests.findings
        let (desk, tv) = try open(text)
        defer { desk.close() }
        let window = try #require(tv.window), foot = (text as NSString).range(of: "Tom has").location
        tv.setVim(on: true)
        let board = NSPasteboard(name: .init("context-hands-\(UUID().uuidString)"))
        tv.vim?.pasteboard = board
        defer {
            tv.setVim(on: false)
            board.releaseGlobally()
        }
        func press(_ keys: String) { for key in VimEditor.keys(keys) { VimPage.event(key, in: window).map(tv.keyDown) } }
        func here() -> Int { line(tv, tv.vim?.engine.cursor ?? -1) }
        marks.put(tv, "| Finding", after: 3)
        press("<Esc>")
        marks.lay(tv)
        let before = tv.top(of: foot)
        for (keys, wanted) in [("j", 5), ("j", 6), ("k", 5), ("k", 3), ("k", 2), ("jj", 5), ("<Up>", 3), ("<Down>", 5), ("kV", 3), ("j", 5), ("k", 3), ("<Esc>", 3)] {
            press(keys)
            #expect(here() == wanted, "\(keys)")
            marks.lay(tv)
            #expect(tv.top(of: foot) == before, "\(keys): the words below don't move")
        }
        // A count is one of lines, and an operator takes them.
        press("1j")
        #expect(here() == 4)
        press("j")
        #expect(here() == 5)
        press("2k")
        #expect(here() == 3)
        press("dj")
        #expect(tv.string == text.replacingOccurrences(of: "| Finding | Severity | Evidence |\n| --- | --- | ---: |\n", with: ""))
    }

    // MARK: - Which lines are a table

    /// What is typed over can be more than the difference it makes. The tables
    /// are those of a page opened afresh.
    @Test(arguments: [
        ("|\n-|\n\n-", 4, 3, "\n\n"), ("\n|--|\n|\n|-", 0, 10, "\n|--|\n"),
        ("|a\n|-|\n|b\n\n|c\n|-|\nwords", 10, 9, "\n|c\nwo"), ("a|\n|-|\n1|\n\nb|\n|-|\n2|\n\nend", 0, 24, "a|\n|-|\n1|\n\nb|\n\n2|\n\n"),
    ]) func whatIsWrittenOverATable(text: String, at: Int, length: Int, new: String) throws {
        let tv = marks.page("")
        tv.string = text
        tv.refreshStyling()
        tv.setSelectedRange(NSRange(location: at, length: length))
        tv.insertText(new, replacementRange: tv.selectedRange())
        let now = tv.string as NSString
        #expect(now as String == (text as NSString).replacingCharacters(in: NSRange(location: at, length: length), with: new))
        #expect(tv.quiet.tables.all.map(\.range) == MarkdownTable.tables(in: now, NSRange(location: 0, length: now.length)))
    }

    /// 2,400 tables took nine times as long as 800, more than four seconds.
    @Test func selectingAllOfManyTables() throws {
        let (desk, tv) = try open("Title\n\n" + (0..<2_400).map { "| a | b |\n|---|---|\n| x \($0) | y |\n\nwords \($0)\n\n" }.joined() + "end")
        defer { desk.close() }
        marks.put(tv, "x 1200 ", after: 2)
        tv.scrollRangeToVisible(tv.selectedRange())
        desk.pump(0.2)
        let caret = tv.selectedRange()
        // The quickest of three: the rest is what else the machine does.
        let took = (0..<3).map { _ in
            tv.setSelectedRange(caret)
            return ContinuousClock().measure { tv.selectAll(nil) }
        }.min() ?? .seconds(99)
        print("⌘A with 2400 tables: \(took)")
        #expect(took < .seconds(1), "\(took)")
        #expect(tv.selectedRange().length == (tv.string as NSString).length && marks.width(tv, NSRange(location: 17, length: 1)) < 0.05)
    }
}
