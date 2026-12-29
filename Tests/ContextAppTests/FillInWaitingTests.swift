import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What happens to additions while they wait: the person goes on writing,
/// changes or deletes the line, and the note a sentence is from changes too.
@MainActor
extension FillInTests {
    private func place(_ d: FillDesk, _ words: String) -> NSRange { (d.view.string as NSString).range(of: words) }
    private func chips(_ d: FillDesk) -> [HeldChip] { (d.view.held?.elements ?? []).compactMap { $0 as? HeldChip } }
    /// Where a letter stands, in the page.
    private func frame(_ index: Int, _ d: FillDesk) -> NSRect {
        d.view.convert(d.view.window?.convertFromScreen(d.view.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)) ?? .zero, from: nil)
    }

    // MARK: - A line that is no longer the same

    @Test(arguments: [true, false], ["tests after 9pm only\n", ""])
    func anAdditionWhoseLineChangedIsInNobodysWay(isKept: Bool, changed: String) async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        d.view.insertText(changed, replacementRange: place(d, "tests after 8pm only\n"))
        await d.desk.settleHeld()
        #expect(d.added.count == 3)
        if isKept { d.held.keepTurn() } else { d.held.undoTurn() }
        await d.desk.settleHeld()
        // Nothing waits where nobody can see it.
        let turn = try #require(d.desk.workspace.agentTurns().turns.first)
        #expect(d.held.rows == 0 && turn.waiting.isEmpty)
        #expect(turn.changes.map(\.state).count { $0 == .kept } == (isKept ? 3 : 0))
        try await d.fill()
        #expect(d.failure == nil && !d.added.isEmpty && d.tap.sent.count == 2)
        // And one step still takes back what was kept.
        d.held.undoTurn()
        await d.desk.settleHeld()
        d.view.undoManager?.undo()
        await d.desk.settleHeld()
        #expect(try d.file() == (isKept ? fillInNote.replacingOccurrences(of: "tests after 8pm only\n", with: changed) : fillInNote))
    }

    /// The others were decided one by one, or another AI's words took the line.
    @Test func theNextFillTakesThePlaceOfWhatNoLongerFits() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        try d.desk.ask("t-9", [("tests after 8pm only", "tests after 9pm only")])
        await d.desk.settleHeld()
        d.held.keep(try #require(d.held.marks.first { $0.key.turn == "t-9" }?.key))
        await d.desk.settleHeld()
        while let next = d.held.marks.first { d.held.undo(next.key); await d.desk.settleHeld() }
        let first = try #require(d.desk.workspace.agentTurns().turns.first { $0.id.hasPrefix("fill-") })
        #expect(first.waiting.count == 1 && d.held.rows == 0)
        try await d.fill()
        #expect(d.failure == nil && d.added.count == 4 && d.tap.sent.count == 2)
        #expect(try d.desk.workspace.agentTurn(first.id)?.waiting.isEmpty == true)
    }

    /// What could still be kept is asked about before anything is sent.
    @Test func whatStillFitsIsNotPaidForTwice() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        _ = try d.desk.workspace.apply(.agent(.edit(AgentEditRequest(
            path: "Scratch/Larkspur kickoff.md", base: NoteVersion.of(Data(contentsOf: d.desk.url)),
            changes: [AgentReplacement(find: "tests after 8pm only", replace: "tests after 8pm only\nIt is live until 8.", from: [AgentSource(about: "It is live until 8.", title: "Tom", words: "Nothing before eight.")])],
            turn: "fill-other", agent: "sample-ai"), saving: .hold)))
        // The page hasn't heard of it yet.
        #expect(d.held.marks.isEmpty)
        try await d.fill()
        #expect(d.failure == "Keep or undo what was filled in here first." && d.tap.sent.isEmpty)
    }

    // MARK: - Writing on

    @Test func aTypoTakenBackMovesNothing() async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        func y() -> CGFloat? { d.desk.pump(0.02); return chips(d).first { $0.mark.new.contains("Tom does") }?.frame.minY }
        d.view.setSelectedRange(NSRange(location: NSMaxRange(place(d, "two weeks")), length: 0))
        for letter in ", not three" { d.view.insertText(String(letter), replacementRange: d.view.selectedRange()) }
        await d.desk.settleHeld()
        let before = try #require(y())
        for _ in 0..<4 {
            d.view.deleteBackward(nil)
            #expect(d.held.marks.count == 4 && y() == before)
        }
        d.view.insertText("ee", replacementRange: d.view.selectedRange())
        #expect(d.held.marks.count == 4 && y() == before)
        // Into the words it was for: then it is out of date.
        d.view.insertText("", replacementRange: place(d, "weeks, not"))
        #expect(d.held.marks.count == 3)
    }

    /// Moved to the top and then written in, a line of a word or two keeps what goes
    /// below it, at each letter and after each pause.
    @Test(arguments: ["budget", "ask Tom", "電話は八時"], [("", ", ok"), ("- [ ] ", ""), ("- ", " and more")])
    func aShortLineMovedAndWrittenOnInKeepsItsAddition(line: String, typed: (head: String, tail: String)) async throws {
        for ending in ["\n", "\r\n"] {
            let d = try await FillDesk(fillInNote.replacingOccurrences(of: "tests after 8pm only", with: line).replacingOccurrences(of: "\n", with: ending))
            defer { d.close() }
            try await d.fill()
            #expect(d.held.marks.count == 4)
            d.view.insertText("", replacementRange: place(d, line + "\n"))
            await d.desk.settleHeld()
            d.view.insertText(line + "\n", replacementRange: NSRange(location: place(d, "start Jan").location, length: 0))
            await d.desk.settleHeld()
            #expect(d.held.marks.count == 4)
            let first = place(d, line).location
            for (n, letter) in typed.head.enumerated() {
                d.view.insertText(String(letter), replacementRange: NSRange(location: first + n, length: 0))
                #expect(d.held.marks.count == 4)
                await d.desk.settleHeld()
                #expect(d.held.marks.count == 4, "“\(typed.head.prefix(n + 1))”, after the pause")
            }
            let last = NSMaxRange(place(d, line))
            for (n, letter) in typed.tail.enumerated() {
                d.view.insertText(String(letter), replacementRange: NSRange(location: last + n, length: 0))
                #expect(d.held.marks.count == 4)
                await d.desk.settleHeld()
                #expect(d.held.marks.count == 4, "“\(typed.tail.prefix(n + 1))”, after the pause")
            }
            let now = typed.head + line + typed.tail
            #expect(d.view.string.contains(now + "\nstart Jan"))
            d.held.keepTurn()
            await d.desk.settleHeld()
            #expect(try d.file().contains([now, "The call center is live until 8. Tom will be on call both weeks.", "start Jan"].joined(separator: ending)))
        }
    }

    /// A short line is moved above another one that has its words too, and both are
    /// written in. What is kept of it alone, or after the other's, goes where the
    /// page shows it.
    @Test(arguments: [("Tom", "- ask Tom"), ("ask Tom", "who owns the jump box? ask Tom"), ("予算", "予算の話"), ("budget", "- the budget")], [("waits", false), ("is kept", false), ("is undone", false), ("waits", true), ("is kept", true), ("is undone", true)])
    func whatIsKeptAloneGoesWhereThePageShowsIt(lines: (short: String, other: String), how: (theOther: String, windows: Bool)) async throws {
        let (theOther, windows) = how, short = lines.short, other = lines.other, both = fillInNote.replacingOccurrences(of: "tests after 8pm only\nwho owns the jump box? ask Tom", with: other + "\n" + short)
        let d = try await FillDesk(windows ? both.replacingOccurrences(of: "\n", with: "\r\n") : both, size: NSSize(width: 1180, height: 1000))
        defer { d.close() }
        try await d.fill()
        try #require(d.held.marks.count == 4)
        func put(_ words: String, _ start: Int, _ length: Int = 0) async {
            let range = NSRange(location: start, length: length)
            d.view.setSelectedRange(range)
            d.view.insertText(words, replacementRange: range)
            await d.desk.settleHeld()
        }
        func mark(_ words: String) -> HeldMark? { d.held.marks.first { $0.new.contains(words) } }
        func isShownAtItsLine(_ when: String) {
            let at = mark("Tom does.").map { place in (d.view.string as NSString).lineRange(for: place.whole) }
            #expect(at.map { (d.view.string as NSString).substring(with: $0) } == short + "?!\n", "\(when)")
        }
        await put(" later", NSMaxRange(place(d, other + "\n")) - 1)
        await put("", place(d, "\n" + short + "\n").location + 1, short.utf16.count + 1)
        await put(short + "\n", place(d, other + " later").location)
        await put("?", NSMaxRange(place(d, "\n" + short + "\n")) - 1)
        await put("!", NSMaxRange(place(d, "\n" + short + "?\n")) - 1)
        isShownAtItsLine("typed")
        if theOther != "waits", let key = mark("The call center")?.key {
            if theOther == "is kept" { d.held.keep(key) } else { d.held.undo(key) }
            await d.desk.settleHeld()
            isShownAtItsLine("the other \(theOther)")
        }
        d.held.keep(try #require(mark("Tom does.")).key)
        await d.desk.settleHeld()
        let ending = windows ? "\r\n" : "\n"
        #expect(try d.file().contains([short + "?!", "Tom does. He sends access by Jan 8.", other + " later"].joined(separator: ending)))
    }

    /// The page and the pause after typing say the same of what is typed right
    /// behind the last word or in front of the first, letter by letter, and
    /// nothing below it moves.
    @Test(arguments: [
        ("", "…"), ("", "’s boss"), ("", "s"), ("", " s"), ("", "に"), ("", "?"), ("", "”"), ("", "–"),
        ("a", ""), ("re", ""), ("é", ""), ("に", ""), ("“", ""), ("1", ""), ("(", ""), ("x ", ""), ("load ", ""), ("- ", ""), ("1. ", ""), ("🙂", ""),
        ("load", "s"), ("“", "”"), ("に", "に"), ("no ", " now"),
    ])
    func whatIsTypedRightBesideTheWordsMovesNothing(head: String, tail: String) async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        func y() -> CGFloat? { d.desk.pump(0.02); return chips(d).first { $0.mark.new.contains("Tom does") }?.frame.minY }
        let before = try #require(y()), first = place(d, "tests after").location
        for (n, letter) in head.enumerated() {
            d.view.setSelectedRange(NSRange(location: first + String(head.prefix(n)).utf16.count, length: 0))
            d.view.insertText(String(letter), replacementRange: d.view.selectedRange())
            #expect(d.held.marks.count == 4 && y() == before, "“\(head.prefix(n + 1))”")
            // Someone who types slowly pauses at every letter.
            await d.desk.settleHeld()
            #expect(d.held.marks.count == 4 && y() == before, "“\(head.prefix(n + 1))”, after the pause")
        }
        let last = NSMaxRange(place(d, "8pm only"))
        for (n, letter) in tail.enumerated() {
            d.view.setSelectedRange(NSRange(location: last + String(tail.prefix(n)).utf16.count, length: 0))
            d.view.insertText(String(letter), replacementRange: d.view.selectedRange())
            #expect(d.held.marks.count == 4 && y() == before, "“\(tail.prefix(n + 1))”")
        }
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 4 && y() == before)
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file() == filled.replacingOccurrences(of: "tests after 8pm only", with: "\(head)tests after 8pm only\(tail)"))
    }

    /// An input method shows letters before they are the person's.
    @Test(arguments: [true, false]) func composingMovesNothing(inFront: Bool) async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        func y() -> CGFloat? { d.desk.pump(0.02); return chips(d).first { $0.mark.new.contains("Tom does") }?.frame.minY }
        let before = try #require(y()), words = place(d, "tests after 8pm only"), start = inFront ? words.location : NSMaxRange(words)
        d.view.setSelectedRange(NSRange(location: start, length: 0))
        for part in ["で", "でん", "でんわ"] {
            d.view.setMarkedText(part, selectedRange: NSRange(location: part.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(d.view.hasMarkedText() && d.held.marks.count == 4 && y() == before, "\(part)")
        }
        d.view.insertText("電話", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!d.view.hasMarkedText() && d.held.marks.count == 4 && y() == before)
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 4 && y() == before)
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file() == filled.replacingOccurrences(of: "tests after 8pm only", with: inFront ? "電話tests after 8pm only" : "tests after 8pm only電話"))
    }

    /// "8" that became "80" is another number, at the key and after the pause.
    @Test func anotherNumberIsSeenAtOnce() async throws {
        let d = try await FillDesk(fillInNote.replacingOccurrences(of: "8pm only", with: "8"))
        defer { d.close() }
        try await d.fill()
        try #require(d.held.marks.count == 4)
        let end = NSMaxRange(place(d, "tests after 8"))
        d.view.insertText("0", replacementRange: NSRange(location: end, length: 0))
        #expect(d.held.marks.count == 3)
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 3)
        d.view.insertText("", replacementRange: NSRange(location: end, length: 1))
        await d.desk.settleHeld()
        #expect(d.held.marks.count == 4)
    }

    /// Moved, and written on there. The page looks the same after the pause.
    @Test(arguments: [("re", ""), ("", " and not on Friday"), ("- ", ".")], [false, true])
    func aMovedLineThatIsWrittenOnInKeepsItsAddition(typed: (front: String, behind: String), windows: Bool) async throws {
        let d = try await FillDesk(windows ? fillInNote.replacingOccurrences(of: "\n", with: "\r\n") : fillInNote)
        defer { d.close() }
        try await d.fill()
        let line = "tests after 8pm only"
        d.view.insertText("", replacementRange: place(d, line + "\n"))
        d.view.insertText(line + "\n", replacementRange: NSRange(location: place(d, "start Jan 11").location, length: 0))
        await d.desk.settleHeld()
        #expect(d.added.count == 4)
        d.view.insertText(typed.front, replacementRange: NSRange(location: place(d, line).location, length: 0))
        d.view.insertText(typed.behind, replacementRange: NSRange(location: NSMaxRange(place(d, line)), length: 0))
        #expect(d.added.count == 4)
        await d.desk.settleHeld()
        #expect(d.added.count == 4)
        d.held.keepTurn()
        await d.desk.settleHeld()
        let below = "\nThe call center is live until 8. Tom will be on call both weeks.\n"
        let all = filled.replacingOccurrences(of: line + below, with: "").replacingOccurrences(of: "start Jan 11,", with: typed.front + line + typed.behind + below + "start Jan 11,")
        #expect(try d.file().utf8.elementsEqual((windows ? all.replacingOccurrences(of: "\n", with: "\r\n") : all).utf8))
    }

    @Test func aLineThatIsMovedTakesItsAdditionAlong() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        let line = "tests after 8pm only\n"
        d.view.insertText("", replacementRange: place(d, line))
        await d.desk.settleHeld()
        d.view.insertText(line, replacementRange: NSRange(location: place(d, "start Jan 11").location, length: 0))
        await d.desk.settleHeld()
        #expect(d.added.count == 4)
        d.held.keepTurn()
        await d.desk.settleHeld()
        let both = line + "The call center is live until 8. Tom will be on call both weeks.\n"
        #expect(try d.file() == filled.replacingOccurrences(of: both, with: "").replacingOccurrences(of: "start Jan 11,", with: both + "start Jan 11,"))
    }

    /// ⌘Z after Keep, with a line from another program in between.
    @Test func aKeepTakenBackAfterAnOutsideSaveWaitsAgain() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        try await d.fill()
        d.held.keepTurn()
        await d.desk.settleHeld()
        let outside = "Larkspur kickoff\nfrom outside\n"
        try d.desk.saveOutside(try d.file().replacingOccurrences(of: "Larkspur kickoff\n", with: outside))
        d.desk.controller.openNotes.noteFilesChanged(paths: [])
        await d.desk.settleHeld()
        for _ in 0..<3 where d.view.string.contains("Tom does.") { d.view.undoManager?.undo(); await d.desk.settleHeld() }
        #expect(!d.view.string.contains("Tom does.") && d.held.marks.count == 4)
        #expect(d.desk.workspace.agentTurns().turns.first?.waiting.count == 4)
    }

    /// Letters come and go in front of the lines, behind them and in them at
    /// random, some of them by an input method. The page is looked at after each
    /// key, and again after the pause. The lines are followed in a list that
    /// knows nothing of the page: an addition is there for as long as its line's
    /// own words stand in one piece. Broken, it goes at the key, and it is back
    /// after the pause when they are whole again. A line that is cut and pasted
    /// elsewhere takes it along, and keeps it when it is written on in there.
    @Test(arguments: [8, 60, 512, 4_040, 77_077, 900_001], [false, true])
    func theAdditionsStandBelowTheirLineWithEveryKey(seed: UInt64, windows: Bool) async throws {
        struct Line { var text: String, own = "", below: String? = nil, isGone = false }
        var state = seed
        func dice(_ sides: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(sides))
        }
        func stands(_ line: Line) -> Bool {
            var from = line.text.startIndex
            while let there = line.text.range(of: line.own, options: .literal, range: from..<line.text.endIndex) {
                let isLonger = line.own.last?.isNumber == true && there.upperBound < line.text.endIndex && line.text[there.upperBound].isNumber
                    || line.own.first?.isNumber == true && there.lowerBound > line.text.startIndex && line.text[line.text.index(before: there.lowerBound)].isNumber
                if !isLonger { return true }
                from = line.text.index(after: there.lowerBound)
            }
            return false
        }
        // One of the lines ends in a digit, one begins with one.
        let note = fillInNote.replacingOccurrences(of: "8pm only", with: "8").replacingOccurrences(of: "start Jan 11, two weeks", with: "11 Jan start, two weeks")
        let d = try await FillDesk(windows ? note.replacingOccurrences(of: "\n", with: "\r\n") : note, size: NSSize(width: 1180, height: 1000))
        defer { d.close() }
        try await d.fill()
        let starts = ["11 Jan": 0, "web app": 1, "tests after": 2, "who owns": 3], added = d.added
        try #require(added.count == 4)
        var lines = note.components(separatedBy: "\n").map { line in Line(text: line, own: line, below: starts.first { line.hasPrefix($0.key) }.map { added[$0.value] }) }
        func text() -> String { lines.map(\.text).joined(separator: "\n") }
        func start(_ i: Int) -> Int { lines[..<i].reduce(0) { $0 + $1.text.utf16.count + 1 } }
        var looked = 0, broken = 0
        func look(_ step: String) {
            #expect(d.view.string == text(), "\(step)")
            d.desk.pump(0.01)
            #expect(d.held.marks.count == lines.count { $0.below != nil && !$0.isGone }, "\(step): \(lines.filter { $0.below != nil }.map { ($0.text, $0.isGone) })")
            for i in lines.indices {
                guard let below = lines[i].below, !lines[i].isGone else { continue }
                let own = frame(start(i), d), next = frame(start(i + 1), d), seen = d.view.visibleRect
                // One out of sight is not drawn.
                guard own.minY > seen.minY, next.maxY < seen.maxY else { continue }
                looked += 1
                guard let chip = chips(d).first(where: { $0.mark.new.contains(below) }) else { Issue.record("\(step): \(below) is gone"); return }
                #expect(chip.frame.minY > own.midY && chip.frame.maxY < next.midY, "\(step): \(below) at \(chip.frame), its line at \(own), the next at \(next)")
            }
        }
        func settle(_ step: String) async {
            await d.desk.settleHeld()
            for i in lines.indices { lines[i].isGone = lines[i].below != nil && !stands(lines[i]) }
            look(step + ", after the pause")
        }
        /// Writes `new` for `length` letters of a line, with its list in step.
        func write(_ new: String, _ i: Int, _ at: Int, _ length: Int = 0, composed: String? = nil) {
            let from = lines[i].text.index(lines[i].text.startIndex, offsetBy: at), to = lines[i].text.index(from, offsetBy: length)
            let there = NSRange(location: start(i) + lines[i].text[..<from].utf16.count, length: lines[i].text[from..<to].utf16.count)
            if let composed {
                d.view.setSelectedRange(there)
                d.view.setMarkedText(composed, selectedRange: NSRange(location: composed.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                let before = lines
                lines[i].text.replaceSubrange(from..<to, with: composed)
                // Letters of its own in between are no words of the line's yet.
                if stands(lines[i]) || lines[i].isGone { look("seed \(seed), composing") }
                lines = before
                d.view.insertText(new, replacementRange: NSRange(location: NSNotFound, length: 0))
            } else {
                d.view.setSelectedRange(there)
                d.view.insertText(new, replacementRange: there)
            }
            guard new == "\n" else {
                lines[i].text.replaceSubrange(from..<to, with: new)
                if lines[i].below != nil, !stands(lines[i]) { lines[i].isGone = true }
                return
            }
            // The words take what belongs to them along.
            let head = String(lines[i].text[..<from]), tail = String(lines[i].text[to...])
            var above = lines[i], below = lines[i]
            (above.text, below.text) = (head, tail)
            if stands(above) { below = Line(text: tail) } else if stands(below) { above = Line(text: head) } else { below = Line(text: tail); above.isGone = true }
            lines.replaceSubrange(i...i, with: [above, below])
        }
        /// Cut with its break, and pasted in front of another one of the first lines.
        func move(_ i: Int, _ name: String) async {
            let line = lines[i]
            d.view.insertText("", replacementRange: NSRange(location: start(i), length: line.text.utf16.count + 1))
            lines.remove(at: i)
            if dice(2) == 0 { await d.desk.settleHeld() }
            var to = 1 + dice(6)
            if to == i { to = i == 1 ? 6 : 1 }
            d.view.insertText(line.text + "\n", replacementRange: NSRange(location: start(to), length: 0))
            lines.insert(line, at: to)
            await settle(name + ", moved")
        }
        let letters = ["a", "t", "8", "1", " ", "é", "に", "“", "(", ".", "-", "🙂", ", s", "re"]
        for step in 0..<40 {
            let name = "seed \(seed), step \(step)"
            // Moved, and then written on in front, behind and on both sides.
            let waiting = lines.indices.filter { lines[$0].below != nil && !lines[$0].isGone }
            if step % 8 == 5, !waiting.isEmpty {
                let i = waiting[dice(waiting.count)], line = lines[i], side = step / 8 % 3
                await move(i, name)
                guard let now = lines.firstIndex(where: { $0.below == line.below }) else { return }
                if side != 1 { write(["- ", "re", "に"][dice(3)], now, 0); look(name + ", in front"); await settle(name + ", in front") }
                if side != 0 { write([" and more", ".", "に"][dice(3)], now, lines[now].text.count); look(name + ", behind"); await settle(name + ", behind") }
                continue
            }
            let i = lines.indices.filter { lines[$0].below != nil }[dice(4)], line = lines[i], count = line.text.count
            // How many letters stand in front of its own words, and behind them.
            let there = line.text.range(of: line.own, options: .literal), head = there.map { line.text.distance(from: line.text.startIndex, to: $0.lowerBound) } ?? 0, tail = there.map { line.text.distance(from: $0.upperBound, to: line.text.endIndex) } ?? 0
            let letter = letters[dice(letters.count)], inFront = dice(2) == 0
            switch dice(9) {
            case 0, 1: write(letter, i, inFront ? head : count - tail)
            case 2: write(letter, i, inFront ? 0 : count)
            case 3: write("電話", i, inFront ? head : count - tail, composed: "でんわ")
            case 4, 5:
                // One letter less, in front or behind.
                guard inFront ? head > 0 : tail > 0 else { continue }
                write("", i, inFront ? head - 1 : count - tail, 1)
            case 6: write("\n", i, inFront ? head : count - tail + dice(tail + 1))
            default:
                // Into its own words, and out again.
                let at = head + 1 + dice(line.own.count - 1)
                write("x", i, at)
                broken += 1
                look(name + ", broken")
                if dice(2) == 0 { await settle(name + ", broken") }
                write("", i, at, 1)
                look(name + ", whole")
                await settle(name + ", whole")
            }
            look(name)
            if dice(3) == 0 { await settle(name) }
        }
        #expect(looked > 60 && broken > 2)
        await settle("seed \(seed), at the end")
        d.held.keepTurn()
        await d.desk.settleHeld()
        let ending = windows ? "\r\n" : "\n"
        #expect(try d.file().utf8.elementsEqual(lines.flatMap { [$0.text] + ($0.isGone ? [] : $0.below.map { [$0] } ?? []) }.joined(separator: ending).utf8), "seed \(seed)")
        d.view.undoManager?.undo()
        #expect(try d.file().utf8.elementsEqual(text().replacingOccurrences(of: "\n", with: ending).utf8), "seed \(seed)")
    }

    // MARK: - The note a sentence is from

    private static let badgeNote = "Larkspur kickoff\nask about [[Badges]]\n"
    private static let badgeReply = #"{"items": [{"line": 1, "add": [{"text": "Badges are at the front desk.", "from": [{"id": 1, "words": "at the front desk"}]}]}]}"#

    @Test func aNoteMadePrivateIsGoneFromTheCardToo() async throws {
        let d = try await FillDesk(Self.badgeNote, reply: Self.badgeReply, files: ["Scratch/Badges.md": "# Badges\n\nBadges are at the front desk."])
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        let old = try #require(chips(d).first)
        d.view.held?.point(at: NSPoint(x: old.frame.minX + 8, y: old.frame.midY))
        #expect(d.view.held?.card?.sources.first?.words == "Badges are at the front desk.")
        let y = old.frame.minY
        try SampleFiles.write(Data("# Badges\n\nBadges are at the front desk. #private".utf8), "Scratch/Badges.md", in: d.desk.vault.root)
        // As the watcher tells it: only that note was written.
        d.desk.controller.openNotes.held.hear(["Scratch/Badges.md"])
        await d.desk.settleHeld()
        d.desk.pump(0.05)
        let chip = try #require(chips(d).first), hidden = FilledCard.Source(title: "A note that is hidden now", words: "")
        #expect(chip.filled?.sources(of: nil) == [hidden] && chip.frame.minY == y)
        #expect(chip.accessibilityLabel()?.contains("Badges are at the front desk.”") == false)
        // The card that was open, and the next one.
        #expect(d.view.held?.card.map { $0.sources == [hidden] } ?? true)
        d.view.held?.point(at: nil)
        d.view.held?.point(at: NSPoint(x: chip.frame.minX + 8, y: chip.frame.midY))
        #expect(d.view.held?.card?.sources == [hidden])
    }

    @Test func aNoteThatWasRenamedIsNotCalledHidden() async throws {
        let d = try await FillDesk(Self.badgeNote, reply: Self.badgeReply, files: ["Scratch/Badges.md": "# Badges\n\nBadges are at the front desk."])
        defer { d.close() }
        try await d.fill()
        try FileManager.default.moveItem(at: d.desk.vault.scratch.appendingPathComponent("Badges.md"), to: d.desk.vault.scratch.appendingPathComponent("Door badges.md"))
        d.desk.controller.openNotes.held.hear(["Scratch/Badges.md"])
        await d.desk.settleHeld()
        #expect(d.held.marks.first?.from.first.map { [$0.title, $0.words] } == ["A note that was moved, renamed or deleted since", ""])
    }

    // MARK: - Passwords, and a note out of sight

    @Test func aPasswordBelowItsLabelStaysHiddenAndTheRestIsAdded() async throws {
        let d = try await FillDesk(fillInNote.replacingOccurrences(of: "Priya, Tom and Ada on the call", with: "Password:\nTr0ub4dor&3x"), reply: fillInReply
            .replacingOccurrences(of: #""line": 2"#, with: #""line": 1"#).replacingOccurrences(of: #""line": 3"#, with: #""line": 2"#)
            .replacingOccurrences(of: #""line": 4"#, with: #""line": 3"#).replacingOccurrences(of: #""line": 5"#, with: #""line": 4"#))
        defer { d.close() }
        try await d.fill()
        // The label is no line that something may go below.
        #expect(d.failure == nil && d.added.count == 4)
        #expect(d.tap.sent.allSatisfy { !$0.contains("Tr0ub4dor") && !$0.contains(#"\"line\":5"#) })
        d.held.keepTurn()
        await d.desk.settleHeld()
        #expect(try d.file().contains("Password:\nTr0ub4dor&3x\nstart Jan 11, two weeks\nEnds Jan 22."))
    }

    /// Nobody says "password" beside it, the way people talk. The part around it
    /// isn't sent, and when they say it again long after, it is hidden there. What
    /// goes is looked at, with the app's own rule, and what the card shows of a
    /// source.
    @Test(arguments: [
        "[00:14:05] Ada: What's the wifi password?\n[00:14:09] Tom: One second.\n[00:14:12] Ada: Sure.\n[00:14:15] Tom: Let me look.\n[00:14:20] Tom: The badge desk takes SECRET until Friday.",
        "[00:14:05] Tom: The badge desk takes SECRET until Friday.\n[00:14:09] Ada: Is that the password?\n[00:14:12] Tom: Yes.",
        "[00:14:05] Ada: What is the password for the portal?\n[00:14:09] Tom: It's SECRET.\n[00:14:12] Ada: Too fast, sorry.\n[00:14:15] Tom: Okay.\n[00:44:18] Tom: The badge desk takes secret until Friday.",
        "Ada: And the passcode?\nTom: Wait.\nAda: Sure.\nTom: Now.\nTom: The badge desk takes SECRET until Friday.",
        "Speaker 1 00:12\nWhat is the password?\n\nSpeaker 2 00:20\nThe badge desk takes SECRET until Friday.\n\nSpeaker 1 00:24\nSo SECRET.",
    ])
    func aPasswordSaidOnTheCallIsNowhere(call: String) async throws {
        for (secret, again) in [("Tr0ub4dor&3x", "TR0UB4DOR & 3X"), ("Larkspur-77", "larkspur 77")] {
            let later = ["Good.", "Next one.", "Who writes it down?", "I do.", "Fine.", "When is lunch?", "At noon.", "The usual place?", "Yes.", "Good.", "The badge desk takes SECRET until Friday.", "The badge desk takes secret until Friday."]
            let more = later.enumerated().map { n, words in
                call.hasPrefix("[") ? "\n[00:45:\(n + 10)] Tom: \(words)" : call.hasPrefix("Speaker") ? "\n\nSpeaker 2 45:\(n + 10)\n\(words)" : "\nTom: \(words)"
            }.joined()
            let said = (call + more).replacingOccurrences(of: "SECRET", with: secret).replacingOccurrences(of: "takes secret", with: "takes \(again)")
            // The person has it on a line of their own too, and in another note.
            let note = "Larkspur kickoff\nask about [[Badges]]\n\(secret) for the portal\n\n## Transcript\n" + said
            let reply = #"{"items": [{"line": 1, "add": [\#((1...8).map { #"{"text": "The badge desk takes it until Friday.", "from": [{"id": \#($0), "words": "The badge desk takes \#(secret) until Friday."}]}"# }.joined(separator: ","))]}]}"#
            let d = try await FillDesk(note, reply: reply, files: ["Scratch/Badges.md": "# Badges\n\nThe portal had \(secret) in May."])
            defer { d.close() }
            try await d.fill()
            let sent = d.tap.sent.joined().lowercased()
            #expect(sent.contains("badge desk") && sent.contains("in may") && sent.contains("[blacked out]"))
            for word in ["tr0ub4dor", "larkspur-77", "larkspur 77"] { #expect(!sent.contains(word), "\(word)") }
            // Not a word of the part around it.
            for word in ["one second", "too fast", "is that", "wait.", "so [bl", "the password?", "the passcode?", "for the portal?"] { #expect(!sent.contains(word), "\(word)") }
            // The source that the card shows is what went.
            let sources = d.held.marks.flatMap(\.from)
            #expect(d.failure == nil && sources.contains { $0.words.contains("[blacked out]") } && sources.allSatisfy { !$0.words.contains(secret) && !$0.words.contains(again) })
            #expect(try d.file() == note)
        }
    }

    /// The label became one while the AI was at work.
    @Test func oneAdditionThatWouldShowAPasswordIsLeftOutAlone() async throws {
        let d = try await FillDesk(fillInNote.replacingOccurrences(of: "ask Tom\n", with: "password:\n\n"), reply: fillInReply)
        defer { d.close() }
        d.tap.hold()
        try d.start()
        await d.until("the request") { !d.tap.sent.isEmpty }
        let line = place(d, "password:\n")
        d.view.insertText("Tr0ub4dor&3x", replacementRange: NSRange(location: NSMaxRange(line), length: 0))
        d.tap.release()
        await d.done()
        #expect(d.failure == nil && d.added.count == 3 && !d.added.contains { $0.contains("Tom does") })
    }

    @Test func aNoteOutOfSightIsShownFirst() async throws {
        let d = try await FillDesk()
        defer { d.close() }
        d.desk.controller.window.orderOut(nil)
        d.tap.hold()
        try d.start()
        #expect(d.desk.controller.window.isVisible && d.box.isWorking)
        d.tap.release()
        await d.done()
        #expect(d.added.count == 4)
    }

    // MARK: - How it looks

    @Test func undoAndKeepForOneLineAreInThePagesColorsAndClearOfTheWords() async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        #expect(d.held.room == HeldRow.room(1, isPlain: true) && d.held.room > HeldRow.room(1))
        for chip in chips(d) {
            chip.pressed?()
            await d.until("the choice") { chip.flag?.isOpen == true }
            let flag = try #require(chip.flag), end = try #require(chip.filled?.end)
            #expect(flag.frame.width < HeldFlag.size(chip.mark.agent, open: true).width)
            let buttons = flag.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
            #expect(buttons.map(\.title) == ["Undo", "Keep"])
            for button in buttons { #expect(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == ContextTheme.color(.text)) }
            #expect(flag.frame.minX > chip.frame.minX + end && chip.frame.contains(flag.frame), "\(chip.mark.new)")
        }
    }

    /// The caret is a view of the page, and AppKit puts it on top each time one
    /// is added. A card that went above it again laid the page out without end.
    @Test func theCardLeavesTheCaretWhereItIs() async throws {
        let d = try await FillDesk(size: NSSize(width: 1180, height: 760))
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        let held = try #require(d.view.held), chip = try #require(chips(d).first)
        chip.pressed?()
        await d.until("the card") { held.card != nil }
        let caret = NSView()
        d.view.addSubview(caret)
        // A page with the keyboard has a real one as well.
        let before = d.view.subviews
        for _ in 0..<3 { held.placeChips() }
        #expect(before.last !== held.card && d.view.subviews == before)
        // Above what belongs to a change it goes.
        let bar = HeldBar()
        d.view.addSubview(bar)
        held.placeChips()
        let order = d.view.subviews, at = try #require(held.card.flatMap { order.firstIndex(of: $0) })
        #expect(try at > #require(order.firstIndex(of: bar)) && at < #require(chip.flag.flatMap { order.firstIndex(of: $0) }))
        caret.removeFromSuperview()
        bar.removeFromSuperview()
    }

    /// In a small window the card is not cut off by the row at the bottom.
    @Test func allOfTheCardCanBeRead() async throws {
        let d = try await FillDesk(size: NSSize(width: 420, height: 560))
        defer { d.close() }
        try await d.fill()
        d.desk.pump(0.05)
        for key in d.held.marks.map(\.key) {
            d.held.choose(by: 1)
            await d.until("the card") { d.view.held?.card != nil }
            d.desk.pump(0.05)
            let card = try #require(d.view.held?.card).frame.insetBy(dx: FilledCard.shade, dy: FilledCard.shade), seen = d.view.visibleRect
            // The row hides 110 points of the page.
            #expect(card.maxY <= seen.maxY - 110 && card.minY >= seen.minY, "\(key)")
        }
    }
}
