import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// A Markdown table in the text is drawn as a table, and the text stays what
/// it is. What is asked here is what TextKit was given to draw and where it
/// put it.
@MainActor
@Suite(.serialized) struct PageTableTests {
    static let findings = """
    # Larkspur findings
    What we found.

    | Finding | Severity | Evidence |
    | --- | --- | ---: |
    | Password **reset** link never expires | High | No TTL on token |
    | VPN portal shows its version | Medium | Banner on `/remote/login` |
    | Session survives sign-out | Low | |

    Tom has the rest.

    """

    private let marks = EditorQuietMarksTests()

    private func open(_ text: String = findings, width: CGFloat = 1180) throws -> (desk: Desk, tv: ContextTextView) {
        let desk = try Desk(text)
        desk.controller.window.setContentSize(NSSize(width: width, height: 760))
        let tv = try desk.overlayView()
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        desk.pump(0.2)
        marks.lay(tv)
        return (desk, tv)
    }

    private func left(_ tv: ContextTextView, _ words: String) throws -> CGFloat {
        try #require(tv.rect(forCharacterRange: (tv.string as NSString).range(of: words))).minX
    }

    private func right(_ tv: ContextTextView, _ words: String) throws -> CGFloat {
        try #require(tv.rect(forCharacterRange: (tv.string as NSString).range(of: words))).maxX
    }

    private func line(_ tv: ContextTextView, _ words: String) throws -> TableFragment {
        let layout = try #require(tv.textLayoutManager), text = tv.string as NSString
        marks.lay(tv)
        let start = try #require(layout.location(layout.documentRange.location, offsetBy: text.lineRange(for: text.range(of: words)).location))
        return try #require(layout.textLayoutFragment(for: start) as? TableFragment)
    }

    // MARK: - How it looks

    @Test func barsAndDashesAreNotDrawn() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        #expect((3...7).map { marks.drawn(tv, $0).filter { $0 != "|" } } == [
            "FindingSeverityEvidence", "", "Password reset link never expiresHighNo TTL on token", "VPN portal shows its versionMediumBanner on /remote/login", "Session survives sign-outLow",
        ])
        #expect(marks.drawn(tv, 4) == "")
        #expect(tv.string == Self.findings)
    }

    @Test func theColumnsStandUnderOneAnother() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        let edge = tv.textContainerOrigin.x, width = try #require(tv.textContainer).size.width
        for words in ["Finding", "Password", "VPN", "Session"] { #expect(abs(try left(tv, words) - edge) < 1.5, "\(words)") }
        let high = try left(tv, "High")
        #expect(high > edge + 200)
        for words in ["Medium", "Low"] { #expect(abs(try left(tv, words) - high) < 1.5, "\(words)") }
        // The dot is where the head's words begin.
        #expect(abs(try left(tv, "Severity") + 16 * ContextSettings.shared.fontSize / 18 - high) < 1.5)
        for words in ["Evidence", "No TTL on token", "`/remote/login`"] { #expect(abs(try right(tv, words) - edge - width) < 2, "\(words)") }
        #expect(try line(tv, "Password").line?.dots.map { $0.color } == [.bad])
        #expect(try line(tv, "VPN").line?.dots.map { $0.color } == [.live])
        #expect(try line(tv, "Finding").line?.dots.isEmpty == true)
        #expect(try [line(tv, "Finding"), line(tv, "Password"), line(tv, "Session")].map { $0.line?.hasLine } == [false, true, true])
    }

    @Test func rowsAreAsTallAsOnTheBoard() throws {
        try marks.sized(18) {
            let (desk, tv) = try open()
            defer { desk.close() }
            let frames = marks.frames(tv)
            #expect(frames[4].height < 0.5, "the line of dashes has no room")
            for row in 5...7 { #expect(abs(frames[row].height - 46) < 0.6, "\(frames[row])") }
            // The caret's own line shows its Markdown and is as tall.
            for (row, words) in [(5, "Password"), (6, "VPN"), (7, "Session")] {
                marks.put(tv, words, after: 2)
                #expect(marks.drawn(tv, row) == Self.findings.components(separatedBy: "\n")[row])
                #expect(marks.frames(tv) == frames, "\(words)")
                #expect(try line(tv, words).line?.hasLine == true)
            }
            marks.put(tv, "| --- |")
            #expect(marks.drawn(tv, 4) == "| --- | --- | ---: |")
        }
    }

    @Test func aTableOfOtherShapes() throws {
        let (desk, tv) = try open("Title\nwords | with a bar\n\nHost | Port\n:-- | :-:\n[[Gateway\\|the box]] | 443\n| only one\n| a | b | and one more |\n\n```\n| a | b |\n|---|---|\n```\nend")
        defer { desk.close() }
        #expect(marks.drawn(tv, 1) == "words | with a bar")
        #expect(marks.drawn(tv, 3).filter { $0 != "|" } == "HostPort")
        #expect(marks.drawn(tv, 5).filter { $0 != "|" } == "the box443")
        #expect(marks.drawn(tv, 6) == "only one")
        #expect(marks.drawn(tv, 7).contains("and one more"))
        #expect((10...11).map { marks.drawn(tv, $0) } == ["| a | b |", "|---|---|"], "code stays code")
    }

    @Test(arguments: [360, 480, 640]) func aNarrowWindowCutsNothing(width: CGFloat) throws {
        let text = Self.findings.replacingOccurrences(of: "No TTL on token", with: "No TTL on the token, see https://example.com/a/long/address/that/goes/on")
        let (desk, tv) = try open(text, width: width)
        defer { desk.close() }
        let room = try #require(tv.textContainer).size.width
        for words in ["Password", "VPN", "Session"] {
            let fragment = try line(tv, words), row = try #require(fragment.line)
            for cell in row.cells {
                #expect(cell.frame.minX >= 0 && cell.frame.maxX <= room + 1, "\(cell.frame) \(room)")
                #expect(cell.frame.maxY <= fragment.layoutFragmentFrame.height, "\(cell.frame) \(fragment.layoutFragmentFrame)")
                let needs = cell.text.boundingRect(with: NSSize(width: cell.frame.width, height: 10_000), options: [.usesLineFragmentOrigin])
                #expect(needs.height <= cell.frame.height + 1 && needs.width <= cell.frame.width + 1)
            }
            if words == "Password" { #expect(!row.cells.isEmpty && row.rows > 1) }
        }
        #expect(tv.string == text)
    }

    @Test func manyColumnsInANarrowWindowStandUnderOneAnother() throws {
        let names = ["Host", "Port", "Service", "Version", "Owner", "Severity", "State", "Since"]
        let text = "Title\n\n| " + names.joined(separator: " | ") + " |\n|" + String(repeating: "---|", count: 8) + "\n| gateway | 443 | https | 9.1.4 | Priya | High | open | March |\n\nend"
        let (desk, tv) = try open(text, width: 420)
        defer { desk.close() }
        let row = try #require(try line(tv, "gateway").line)
        #expect(row.cells.count == 16 && row.dots.count == 1)
        #expect(Set(row.cells.filter { $0.words == nil }.map(\.text.string)) == Set(names))
        let tops = row.cells.filter { $0.words != nil }.map(\.frame.minY)
        #expect(tops == tops.sorted() && Set(tops).count == 8)
        #expect(try line(tv, "Host").line?.cells.count == 8)
        // Wide again, it is a table again.
        desk.controller.window.setContentSize(NSSize(width: 1180, height: 760))
        desk.pump(0.3)
        #expect(try line(tv, "gateway").line?.cells.isEmpty == true)
        #expect(try left(tv, "443") > left(tv, "gateway") + 40)
    }

    @Test(arguments: ColorTheme.allCases) func everyThemeHasItsColours(theme: ColorTheme) throws {
        let was = ContextSettings.shared.colorTheme
        defer { ContextSettings.shared.colorTheme = was; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = theme
        ContextTheme.themeChanged()
        let (desk, tv) = try open()
        defer { desk.close() }
        let storage = try #require(tv.textStorage), text = tv.string as NSString
        #expect(storage.attribute(.foregroundColor, at: text.range(of: "Severity").location, effectiveRange: nil) as? NSColor == ContextTheme.color(.secondary, in: theme))
        #expect(storage.attribute(.foregroundColor, at: text.range(of: "High").location, effectiveRange: nil) as? NSColor == ContextTheme.color(.text, in: theme))
    }

    // MARK: - Working on it

    @Test func typingATable() throws {
        let (desk, tv) = try open("Title\n\n")
        defer { desk.close() }
        desk.type("| Host | Port |", into: tv)
        #expect(tv.quiet.tables.all.isEmpty && marks.drawn(tv, 2) == "| Host | Port |")
        tv.insertNewline(nil)
        desk.type("| --- | ---: |", into: tv)
        #expect(marks.drawn(tv, 2).filter { $0 != "|" } == "HostPort")
        tv.insertNewline(nil)
        desk.type("| the gateway of the whole company | 443 |", into: tv)
        tv.insertNewline(nil)
        #expect(marks.drawn(tv, 3) == "" && marks.drawn(tv, 4).filter { $0 != "|" } == "the gateway of the whole company443")
        #expect(try line(tv, "gateway").line?.cells.isEmpty == true, "the columns have room for the words that came")
        let port = try right(tv, "Port")
        #expect(abs(try right(tv, "443") - port) < 1.5)
        // The dashes gone, it is only lines again.
        let written = tv.string
        tv.setSelectedRange((written as NSString).range(of: "| --- | ---: |\n"))
        tv.deleteBackward(nil)
        #expect(tv.quiet.tables.all.isEmpty && marks.drawn(tv, 2) == "| Host | Port |" && marks.drawn(tv, 3) == "| the gateway of the whole company | 443 |")
        tv.stepThroughHistory(undo: true)
        #expect(tv.string == written)
        tv.setSelectedRange(NSRange(location: (written as NSString).length, length: 0))
        #expect(marks.drawn(tv, 4).filter { $0 != "|" } == "the gateway of the whole company443")
    }

    /// The other rows wait for the end of the word, and then make room for it.
    @Test func theColumnsStandStillWhileARowIsWritten() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        marks.put(tv, "High", after: 4)
        marks.lay(tv)
        let before = try left(tv, "Medium"), columns = try #require(tv.quiet.tables.all.first).columns
        desk.type(" and stays", into: tv)
        marks.lay(tv)
        let after = try left(tv, "Medium")
        #expect(abs(after - before) < 0.1, "\(before) \(after) \(String(describing: columns)) \(String(describing: tv.quiet.tables.all.first?.columns))")
        marks.put(tv, "Tom has")
        marks.lay(tv)
        #expect(try left(tv, "Medium") < before - 20, "it is a column of words now, and wider")
        #expect(try line(tv, "Password").line?.cells.isEmpty == true)
        #expect(try line(tv, "VPN").line?.dots.isEmpty == true)
    }

    @Test func aRowThatIsWorkedOnCostsItsLine() throws {
        let rows = (0..<400).map { "| row \($0) | High | words |" }
        let (desk, tv) = try open("Title\n\n| a | b | c |\n|---|---|---|\n" + rows.joined(separator: "\n") + "\n\nend")
        defer { desk.close() }
        final class Seen: @unchecked Sendable { var letters = 0 }
        let seen = Seen(), storage = try #require(tv.textStorage)
        let token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { note in
            seen.letters = max(seen.letters, (note.object as? NSTextStorage)?.editedRange.length ?? 0)
        }
        defer { NotificationCenter.default.removeObserver(token) }
        for words in ["row 200 ", "row 399 ", "a | b"] {
            marks.put(tv, words, after: 1)
            seen.letters = 0
            desk.type("x", into: tv)
            #expect(seen.letters < 120, "\(words): \(seen.letters)")
        }
    }

    @Test func theTextIsNeverTouched() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        tv.setSelectedRange((tv.string as NSString).range(of: "VPN portal shows its version | Medium"))
        #expect(tv.string == Self.findings)
        #expect(tv.accessibilityValue() as? String == Self.findings)
        #expect(tv.attributedSubstring(forProposedRange: tv.selectedRange(), actualRange: nil)?.string == "VPN portal shows its version | Medium")
        #expect(tv.stepCount == 0)
        let board = NSPasteboard(name: .init("context-tables-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        tv.writeSelection(to: board, types: tv.writablePasteboardTypes)
        #expect(board.string(forType: .string) == "VPN portal shows its version | Medium")
    }

    // MARK: - Keys and the mouse

    @Test func tabGoesFromCellToCell() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        let text = tv.string as NSString
        func behind(_ words: String) -> Int { NSMaxRange(text.range(of: words)) }
        marks.put(tv, "Finding", after: 2)
        let places = [behind("| Severity"), behind("| Evidence"), behind("never expires"), behind("| High"), behind("TTL on token"), behind("its version"), behind("| Medium"), behind("remote/login`"), behind("sign-out"), behind("| Low"), behind("| Low | ")]
        for place in places {
            tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
            #expect(tv.selectedRange() == NSRange(location: place, length: 0))
        }
        tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(tv.selectedRange().location == places.last, "there is no next cell")
        for place in Array(places.reversed().dropFirst()) + [behind("| Finding")] {
            tv.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
            #expect(tv.selectedRange() == NSRange(location: place, length: 0))
        }
        #expect(tv.string == Self.findings && tv.stepCount == 0)
        // Anywhere else Tab is what it was.
        marks.put(tv, "Tom has")
        tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(tv.string.contains("\tTom has"))
    }

    @Test func aClickInACellGoesToItsLetter() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        let text = tv.string as NSString, end = NSRange(location: text.length, length: 0)
        for words in ["Severity", "reset", "link never", "High", "No TTL on token", "/remote/login", "Session"] {
            let place = text.range(of: words)
            for index in place.location..<NSMaxRange(place) {
                for isLeft in [true, false] {
                    tv.setSelectedRange(end)
                    marks.lay(tv)
                    let letter = try #require(tv.rect(forCharacterRange: NSRange(location: index, length: 1)))
                    try marks.click(tv, at: NSPoint(x: isLeft ? letter.minX + letter.width * 0.2 : letter.maxX - letter.width * 0.2, y: letter.midY))
                    #expect(tv.selectedRange() == NSRange(location: isLeft ? index : index + 1, length: 0), "\(words), letter \(index - place.location)")
                }
            }
        }
        // Beside the words it is the end of them, or the start.
        tv.setSelectedRange(end)
        marks.lay(tv)
        let high = try #require(tv.rect(forCharacterRange: text.range(of: "High")))
        try marks.click(tv, at: NSPoint(x: high.maxX + 25, y: high.midY))
        #expect(tv.selectedRange().location == NSMaxRange(text.range(of: "High")))
        tv.setSelectedRange(end)
        marks.lay(tv)
        try marks.click(tv, at: NSPoint(x: high.minX - 12, y: high.midY))
        #expect(tv.selectedRange().location == text.range(of: "High").location)
        // An empty cell.
        tv.setSelectedRange(end)
        marks.lay(tv)
        let low = try #require(tv.rect(forCharacterRange: text.range(of: "Low")))
        try marks.click(tv, at: NSPoint(x: tv.textContainerOrigin.x + (try #require(tv.textContainer)).size.width - 5, y: low.midY))
        #expect(tv.selectedRange().location == NSMaxRange(text.range(of: "| Low | ")))
    }

    /// Of a cell that needs more rows than one, AppKit knows no letters.
    @Test func aClickInACellOfManyRows() throws {
        let long = "one two three four five six seven eight nine ten eleven twelve"
        let (desk, tv) = try open("Title\n\n| Words | More |\n|---|---|\n| \(long) | \(long.uppercased()) |\n\nend", width: 480)
        defer { desk.close() }
        let text = tv.string as NSString, end = NSRange(location: text.length, length: 0)
        let fragment = try line(tv, "one two"), row = try #require(fragment.line)
        #expect(row.cells.count == 2 && row.rows > 1)
        for (cell, words) in zip(row.cells, [long, long.uppercased()]) {
            let first = text.range(of: words).location, storage = NSTextStorage(attributedString: cell.text), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: cell.frame.width, height: 0))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            for index in stride(from: 0, to: (words as NSString).length, by: 5) {
                let letter = layout.boundingRect(forGlyphRange: NSRange(location: index, length: 1), in: container)
                tv.setSelectedRange(end)
                marks.lay(tv)
                let point = NSPoint(x: tv.textContainerOrigin.x + cell.frame.minX + letter.minX + letter.width * 0.2, y: tv.textContainerOrigin.y + fragment.layoutFragmentFrame.minY + cell.frame.minY + letter.midY)
                try marks.click(tv, at: point)
                #expect(tv.selectedRange() == NSRange(location: first + index, length: 0), "\(index)")
            }
        }
    }

    @Test func upAndDownGoThroughATable() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        let text = tv.string as NSString
        tv.setSelectedRange(NSRange(location: (Self.findings as NSString).range(of: "\n\n|").location + 1, length: 0))
        var lines: [Int] = []
        func number() -> Int { text.substring(to: tv.selectedRange().location).components(separatedBy: "\n").count - 1 }
        let foot = text.range(of: "Tom has").location, before = try #require(tv.top(of: foot))
        for _ in 0..<6 {
            tv.moveDown(nil)
            lines.append(number())
            marks.lay(tv)
            #expect(tv.top(of: foot) == before, "the words below don't move: \(lines)")
        }
        // Not to the line of dashes, which isn't there to be seen.
        #expect(lines == [3, 5, 6, 7, 8, 9], "\(lines)")
        lines = []
        for _ in 0..<7 { tv.moveUp(nil); lines.append(number()) }
        #expect(lines == [8, 7, 6, 5, 3, 2, 1], "\(lines)")
        // The same with Shift.
        tv.setSelectedRange(NSRange(location: text.range(of: "| Finding").location + 4, length: 0))
        let start = tv.selectedRange().location
        lines = []
        for _ in 0..<3 {
            tv.moveDownAndModifySelection(nil)
            #expect(tv.selectedRange().location == start)
            lines.append(text.substring(to: NSMaxRange(tv.selectedRange())).components(separatedBy: "\n").count - 1)
            marks.lay(tv)
            #expect(tv.top(of: foot) == before)
        }
        #expect(lines == [5, 6, 7], "\(lines)")
        // Sideways it can be reached, to be changed.
        tv.setSelectedRange(NSRange(location: text.range(of: "| Password").location, length: 0))
        tv.moveLeft(nil)
        #expect(marks.drawn(tv, 4) == "| --- | --- | ---: |")
        tv.moveDown(nil)
        #expect(number() == 5 && marks.drawn(tv, 4) == "")
    }

    /// With the dashes as the last line there is nowhere else to go.
    @Test func downInATableWithoutRows() throws {
        let (desk, tv) = try open("Title\n\n| a | b |\n|---|---|")
        defer { desk.close() }
        marks.put(tv, "a |")
        for _ in 0..<2 { tv.moveDown(nil) }
        #expect(tv.selectedRange().location > (tv.string as NSString).range(of: "|---").location)
        #expect(marks.drawn(tv, 3) == "|---|---|")
        tv.moveUp(nil)
        #expect(marks.drawn(tv, 3) == "")
    }

    // MARK: - The page stands still

    static let twoTables = "# Larkspur\n#blog\nWhat we found.\n\n| Finding | Severity | Evidence |\n| --- | --- | --- |\n| Password reset link never expires, and that is only the first of all the things that are wrong with it | High | No TTL on the token, and nobody was told |\n| VPN | Low | Banner |\n\nThe words between the two.\n\n| Host | Port |\n|---|---|\n| the gateway of the whole company, which stands in the cellar behind two doors | 443 |\n| jump box | 22 |\n\nTom has the rest.\n"

    /// Selecting everything on a page at its top, and letting go again. Every
    /// line stays where it is, whichever one the caret is on.
    @Test(arguments: [CGFloat(420), 640, 1180], [false, true]) func selectingAllLeavesTheTablesAsTheyAre(width: CGFloat, isWriting: Bool) throws {
        let (desk, tv) = try open(isWriting ? Self.twoTables : Self.twoTables.replacingOccurrences(of: "#blog", with: "a blog"), width: width)
        defer { desk.close() }
        #expect(tv.look.isWriting == isWriting && tv.quiet.tables.all.count == 2)
        let text = tv.string as NSString
        for words in ["Tom has", "What we", "words between", "VPN", "reset link", "gateway", "Finding |", "| --- |"] {
            marks.put(tv, words, after: 2)
            desk.pump(0.05)
            let caret = tv.selectedRange(), before = marks.frames(tv), place = tv.enclosingScrollView?.contentView.bounds.minY
            for selection in [NSRange(location: 0, length: text.length), caret, NSRange(location: 2, length: text.length - 4), caret] {
                tv.setSelectedRange(selection)
                desk.pump(0.02)
                #expect(marks.frames(tv) == before, "\(words) \(selection)")
                #expect(tv.enclosingScrollView?.contentView.bounds.minY == place)
            }
        }
        // The rows are still a table, and all of the text is taken.
        marks.put(tv, "Tom has")
        tv.setSelectedRange(NSRange(location: 0, length: text.length))
        #expect(marks.drawn(tv, 5) == "" && marks.drawn(tv, 12) == "")
        #expect(tv.attributedSubstring(forProposedRange: tv.selectedRange(), actualRange: nil)?.string == tv.string)
        // One row by itself shows its Markdown.
        tv.setSelectedRange(text.lineRange(for: text.range(of: "| VPN")))
        #expect(marks.drawn(tv, 7) == "| VPN | Low | Banner |")
    }

    /// The caret is out of sight, and the first line that shows is a row that
    /// is partly scrolled away.
    @Test(arguments: [false, true], [CGFloat(20), 45, 70]) func selectingAllInTheMiddleOfATable(isWriting: Bool, off: CGFloat) throws {
        let rows = (0..<40).map { "| Row \($0) says a good deal more than anyone wants to know about it | High | No TTL on the token, and nobody was told of it |" }
        let (desk, tv) = try open("# Title\n\(isWriting ? "#blog" : "blog")\n\n| Finding | Severity | Evidence |\n|---|---|---|\n" + rows.joined(separator: "\n") + "\n\n" + String(repeating: "words\n", count: 40) + "end", width: 420)
        defer { desk.close() }
        let clip = try #require(tv.enclosingScrollView?.contentView), text = tv.string as NSString
        for caret in [NSRange(location: 3, length: 0), text.range(of: "Row 3 "), text.range(of: "Row 35 "), NSRange(location: text.length, length: 0)] {
            tv.setSelectedRange(NSRange(location: caret.location, length: 0))
            desk.pump(0.05)
            marks.lay(tv)
            tv.scroll(by: try #require(tv.top(of: text.range(of: "| Row 15 ").location)) + off - clip.bounds.minY)
            desk.pump(0.1)
            let middle = text.range(of: "| Row 18 ").location
            func top() throws -> CGFloat { try #require(tv.top(of: middle)) - clip.bounds.minY }
            let before = try top()
            try #require(before > 0 && before < clip.bounds.height)
            for selection in [NSRange(location: 0, length: text.length), NSRange(location: caret.location, length: 0), NSRange(location: 1, length: text.length - 2), NSRange(location: 3, length: 0)] {
                tv.setSelectedRange(selection)
                desk.pump(0.1)
                let after = try top()
                #expect(abs(after - before) < 2, "\(caret) \(selection): \(before) \(after)")
            }
        }
    }

    /// The caret leaves a row that is partly scrolled away, and comes to one.
    /// Its height changes, and the lines below it stay.
    @Test(arguments: [CGFloat(20), 45, 60]) func aRowThatIsHalfInSight(off: CGFloat) throws {
        let rows = (0..<40).map { "| Row \($0) says a good deal more than anyone wants to know about it, and then some more | High | No |" }
        let (desk, tv) = try open("# Title\n\n| Finding | Severity | Evidence |\n|---|---|---|\n" + rows.joined(separator: "\n") + "\n\nend", width: 420)
        defer { desk.close() }
        let clip = try #require(tv.enclosingScrollView?.contentView), text = tv.string as NSString
        let row = text.range(of: "| Row 15 "), middle = text.range(of: "| Row 18 ").location, far = NSRange(location: 3, length: 0)
        for (from, to) in [(NSRange(location: row.location + 3, length: 0), far), (far, NSRange(location: row.location + 3, length: 0))] {
            tv.setSelectedRange(from)
            desk.pump(0.05)
            marks.lay(tv)
            tv.scroll(by: try #require(tv.top(of: row.location)) + off - clip.bounds.minY)
            desk.pump(0.1)
            func top() throws -> CGFloat { try #require(tv.top(of: middle)) - clip.bounds.minY }
            let before = try top(), tall = try line(tv, "| Row 15 ").layoutFragmentFrame.height
            tv.setSelectedRange(to)
            desk.pump(0.1)
            let after = try top()
            #expect(try line(tv, "| Row 15 ").layoutFragmentFrame.height != tall)
            #expect(abs(after - before) < 2, "\(from): \(before) \(after)")
        }
    }

    /// A row that joins two tables: the lower one's lines are rows of the
    /// upper one now, and no table of their own.
    @Test func aTableThatIsSwallowedIsGone() throws {
        let (desk, tv) = try open("Title\n\n| a | b |\n|---|---|\n| one | two |\n\n|\n| x | y |\n| c | d |\n|---|---|\n| three | four |\n\nend")
        defer { desk.close() }
        #expect(tv.quiet.tables.all.count == 2)
        let written = tv.string
        tv.setSelectedRange(NSRange(location: (written as NSString).range(of: "\n\n|\n").location + 1, length: 0))
        tv.deleteForward(nil)
        let text = tv.string as NSString
        #expect(text.contains("| one | two |\n|\n| x | y |\n| c | d |"))
        #expect(tv.quiet.tables.all.map(\.range) == MarkdownTable.tables(in: text, NSRange(location: 0, length: text.length)))
        #expect(tv.quiet.tables.all.count == 1)
        // What was its head is set as a row.
        #expect(tv.textStorage?.attribute(.font, at: text.range(of: "c | d").location, effectiveRange: nil) as? NSFont == ContextTheme.tableFont())
        tv.stepThroughHistory(undo: true)
        #expect(tv.string == written && tv.quiet.tables.all.count == 2)
    }

    /// With ⇧ a click makes the selection longer, also into a cell that is
    /// drawn by itself.
    @Test(arguments: [CGFloat(480), 1180]) func aClickWithShiftGoesOnWithTheSelection(width: CGFloat) throws {
        let long = String(repeating: "many words that go on ", count: 14) + "to the end"
        let (desk, tv) = try open("Title\nabove the table\n\n| Words | More |\n|---|---|\n| \(long) | see https://example.com/a |\n| short | cell |\n\nbelow it", width: width)
        defer { desk.close() }
        let text = tv.string as NSString, above = text.range(of: "the table").location, below = text.range(of: "low it").location, letter = text.range(of: "go on").location
        var opened = 0
        tv.onOpenURL = { _ in opened += 1 }
        func point() throws -> NSPoint {
            let fragment = try line(tv, "many words"), cell = try #require(fragment.line?.cells.first { $0.words != nil }), words = text.range(of: long).location
            #expect((fragment.line?.rows ?? 0) > 1)
            let storage = NSTextStorage(attributedString: cell.text), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: cell.frame.width, height: 0))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            let box = layout.boundingRect(forGlyphRange: NSRange(location: letter - words, length: 1), in: container)
            return NSPoint(x: tv.textContainerOrigin.x + cell.frame.minX + box.minX + box.width * 0.2, y: tv.textContainerOrigin.y + fragment.layoutFragmentFrame.minY + cell.frame.minY + box.midY)
        }
        for (start, wanted) in [
            (NSRange(location: above, length: 0), NSRange(location: above, length: letter - above)), (NSRange(location: below, length: 0), NSRange(location: letter, length: below - letter)),
            (NSRange(location: above, length: 5), NSRange(location: above, length: letter - above)), (NSRange(location: below - 2, length: 4), NSRange(location: letter, length: below + 2 - letter)),
        ] {
            tv.setSelectedRange(NSRange(location: text.length, length: 0))
            marks.lay(tv)
            tv.setSelectedRange(start)
            marks.lay(tv)
            try marks.click(tv, at: point(), flags: .shift)
            #expect(tv.selectedRange() == wanted, "\(start)")
        }
        // Without it, it is a click.
        tv.setSelectedRange(NSRange(location: above, length: 5))
        marks.lay(tv)
        try marks.click(tv, at: point())
        #expect(tv.selectedRange() == NSRange(location: letter, length: 0) && opened == 0)
    }

    @Test func vimIsOnTheTextItself() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        tv.setVim(on: true)
        defer { tv.setVim(on: false) }
        marks.put(tv, "VPN")
        tv.vim?.refresh()
        #expect(marks.drawn(tv, 6) == "| VPN portal shows its version | Medium | Banner on `/remote/login` |")
        #expect(tv.string == Self.findings)
    }

    // MARK: - Pictures

    /// The table with the caret below it and in a row (625, 626), and in
    /// narrow windows, where the words wrap or the columns stand in a stack.
    @Test(.enabled(if: boardPicturesEnabled)) func pictures() throws {
        try marks.sized(18) {
            let (desk, tv) = try open()
            defer { desk.close() }
            try boardPicture(desk.controller.window, 625)
            marks.put(tv, "VPN", after: 3)
            desk.pump(0.2)
            try boardPicture(desk.controller.window, 626)
        }
        let many = "# Hosts\n\n| Host | Port | Service | Version | Owner | Severity | State | Since |\n|" + String(repeating: "---|", count: 8)
            + "\n| gateway | 443 | https | 9.1.4 build 2207 | Priya | High | open | March |\n| jump box | 22 | ssh | 9.6 | Tom | Low | closed | |\n\nend"
        for (name, text, width) in [("table-narrow", Self.findings, CGFloat(480)), ("table-stack", many, 420), ("table-all", Self.findings, 480)] {
            let (desk, tv) = try open(text, width: width)
            defer { desk.close() }
            if name == "table-all" {
                tv.selectAll(nil)
                desk.pump(0.2)
            }
            guard let folder = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] else { return }
            try windowPicture(desk.controller.window).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }

    // MARK: - With what AIs would change

    @Test func aRowAnAIWouldChangeShowsItsMarkdown() async throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        try desk.ask("t-a", [("shows its version", "tells its version")])
        await desk.settleHeld()
        #expect(tv.held?.marks.count == 1)
        #expect(marks.drawn(tv, 6).hasPrefix("| VPN portal"))
        #expect(marks.drawn(tv, 5).filter { $0 != "|" } == "Password reset link never expiresHighNo TTL on token")
        #expect(tv.string == Self.findings)
        tv.heldPage?.keep()
        await desk.settleHeld()
        #expect(tv.string == Self.findings.replacingOccurrences(of: "shows its version", with: "tells its version"))
        #expect(marks.drawn(tv, 6).filter { $0 != "|" } == "VPN portal tells its versionMediumBanner on /remote/login")
    }
}
