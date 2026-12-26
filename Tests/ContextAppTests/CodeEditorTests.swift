import AppKit
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import Foundation
import SwiftUI
import Testing

/// The code page in the real Library, opened through the maker table, on a
/// temp vault, in a window outside the screen.
@MainActor
@Suite(.serialized) struct CodeEditorTests {
    /// One object a line, so line N of the file is object N - 2.
    static func hosts(_ count: Int, withoutCommaAfter missing: Int? = nil) -> String {
        let rows = (0..<count).map { index in
            "  {\"host\": \"lk-\(index)\", \"ports\": [22, 443], \"seen\": \(index), \"note\": \"jump box number \(index)\"}"
                + (index < count - 1 && index != missing ? "," : "")
        }
        return "[\n" + rows.joined(separator: "\n") + "\n]\n"
    }

    func desk(_ files: [String: String]) throws -> FileDesk {
        // It stays in the app's table: tests of other suites that install the
        // app's features run at the same time.
        CodeFilePane.install()
        return try FileDesk { root in
            for (path, text) in files { try SampleFiles.write(Data(text.utf8), path, in: root) }
        }
    }

    func end(_ desk: FileDesk) { desk.end() }

    /// The color of a kind of token, in whichever theme: a test that takes a
    /// picture can have changed the theme after the page was painted.
    func isColored(_ color: Any?, as kind: CodeTokenKind) -> Bool {
        ColorTheme.allCases.contains { ContextTheme.color(CodeLook.token(for: kind), in: $0) == color as? NSColor }
    }

    /// The page of the file with this name; one that was just closed may still
    /// be in the window. The Library has a pane before SwiftUI has put its view
    /// in the window, so this waits for the view.
    func page(_ desk: FileDesk, _ name: String) async throws -> (tv: ContextTextView, code: CodeExtension) {
        func find() -> (ContextTextView, CodeExtension)? {
            desk.views(ContextTextView.self)
                .compactMap { view in (view.extensions.first as? CodeExtension).map { (view, $0) } }
                .first { $0.1.model.name == name && $0.0.window != nil }
        }
        try await codeUntil("the page of \(name)") { find() != nil }
        return try #require(find())
    }

    func key(_ code: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code))
    }

    // MARK: - Opening

    @Test func aCodeFileOpensInTheEditorInCodeMode() async throws {
        let text = Self.hosts(20)
        let desk = try desk(["Work/hosts.json": text])
        defer { end(desk) }
        try await desk.open("Work/hosts.json")
        let (tv, code) = try await page(desk, "hosts.json")
        #expect(tv.string == text && tv.stylesAsMarkdown == false && tv.titlesFirstLine == false)
        #expect(tv.isEditable && tv.font?.isFixedPitch == true)
        // Not a Markdown page: no title, no ::-list, no shortened links.
        #expect(tv.onSlash == nil)
        #expect(code.lineCount == 23)
        #expect(tv.enclosingScrollView?.verticalRulerView is LineRuler && tv.enclosingScrollView?.rulersVisible == true)
        #expect(tv.accessibilityLabel() == "hosts.json, code")
    }

    @Test func anOtherKindOfFileIsLeftToItsOwnPane() async throws {
        let desk = try desk(["Work/a.csv": "a,b\n1,2\n", "Work/notes.txt": "hello"])
        defer { end(desk) }
        try await desk.open("Work/a.csv")
        #expect(desk.views(ContextTextView.self).allSatisfy { $0.extensions.first as? CodeExtension == nil })
    }

    @Test func aMegabyteOpensWithBoundedWork() async throws {
        let text = Self.hosts(12_000)
        #expect(text.utf8.count > 1_000_000)
        let desk = try desk(["Work/big.json": text])
        defer { end(desk) }
        try await desk.open("Work/big.json")
        let (tv, code) = try await page(desk, "big.json")
        #expect(tv.string == text)
        // Only the screen and its margin were colored on opening, not the file.
        let storage = try #require(tv.textStorage)
        var painted = 0, index = 0
        while index < storage.length {
            var range = NSRange()
            let color = storage.attribute(.foregroundColor, at: index, effectiveRange: &range) as? NSColor
            if color != nil, !isColored(color, as: .plain) { painted += range.length }
            index = NSMaxRange(range)
        }
        #expect(painted < 2 * CodeExtension.margin + 20_000, "painted \(painted) of \(storage.length)")
        // The reader finishes the rest a step at a time and the text never changes.
        try await codeUntil("the reader is done") { code.isFinished }
        #expect(tv.string == text)
        // Measuring the page changes its height, which asks for another look.
        // That comes to an end, at the top and far down in the file.
        for place in [0, storage.length / 2, storage.length] {
            tv.scrollRangeToVisible(NSRange(location: place, length: 0))
            var looks = -1, quiet = 0
            try await codeUntil("the page is at rest") {
                quiet = looks == code.looks ? quiet + 1 : 0
                looks = code.looks
                return quiet >= 5
            }
            #expect(!code.visibleLines().isEmpty)
        }
    }

    @Test func theTextIsNeverChangedByColoringOrScrolling() async throws {
        let text = Self.hosts(3000)
        let desk = try desk(["Work/hosts.json": text])
        defer { end(desk) }
        try await desk.open("Work/hosts.json")
        let (tv, code) = try await page(desk, "hosts.json")
        let clip = try #require(tv.enclosingScrollView?.contentView)
        for step in 0..<20 {
            clip.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 4000))
            tv.enclosingScrollView?.reflectScrolledClipView(clip)
            code.paint()
        }
        #expect(tv.string == text)
        #expect(code.highlighter.lines.utf16Length == (tv.string as NSString).length)
    }

    /// The first lines have their numbers and colors at rest, and lines far
    /// down have theirs once they are scrolled to.
    @Test func whatIsOnScreenHasItsNumbersAndColors() async throws {
        let text = Self.hosts(3000)
        let desk = try desk(["Work/hosts.json": text])
        defer { end(desk) }
        try await desk.open("Work/hosts.json")
        let (tv, code) = try await page(desk, "hosts.json")
        let storage = try #require(tv.textStorage), clip = try #require(tv.enclosingScrollView?.contentView)
        try await codeUntil("laid out") { clip.bounds.height > 300 }
        func check(_ from: Int) {
            let rows = code.visibleLines()
            #expect(rows.count > 5 && rows.map(\.line) == Array(rows[0].line..<(rows[0].line + rows.count)))
            #expect(rows.first.map { $0.line >= from && $0.line < from + 5 } == true, "\(rows.map(\.line))")
            #expect(zip(rows, rows.dropFirst()).allSatisfy { $1.top - $0.top >= CodeLook.lineHeight - 1 })
            for row in rows where row.line > 0 && row.line <= 3000 {
                let key = (text as NSString).range(of: "\"lk-\(row.line - 1)\"").location
                #expect(isColored(storage.attribute(.foregroundColor, at: key, effectiveRange: nil), as: .string))
            }
        }
        check(0)
        code.go(to: .init(problem: CodeProblem(line: 2001, range: (text as NSString).range(of: "\"lk-1999\""), message: ""), isError: true))
        try await codeUntil("scrolled there") { code.visibleLines().contains { $0.line == 2000 } }
        check(try #require(code.visibleLines().first).line)
    }

    /// An empty line has its number as far from its neighbors as any other.
    @Test(arguments: ["a = 1\n\nb = 2\n\n\nc = 3\n\n", "a = 1\n\nb = 2\n", "\n\na = 1\r\nb = 2\r\n", "\n"])
    func theNumbersOfEmptyLinesStandAtTheirLines(text: String) async throws {
        let desk = try desk(["Work/a.py": text])
        defer { end(desk) }
        try await desk.open("Work/a.py")
        let (tv, code) = try await page(desk, "a.py")
        let count = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").count
        try await codeUntil("laid out") { (tv.enclosingScrollView?.contentView.bounds.height ?? 0) > 300 && code.visibleLines().count == count }
        let tops = code.visibleLines().map(\.top)
        #expect(zip(tops, tops.dropFirst()).allSatisfy { abs($1 - $0 - CodeLook.lineHeight) < 1.5 }, "\(tops)")
    }

    // MARK: - Colors

    @Test func tokensTakeTheirColorsFromTheTheme() async throws {
        let desk = try desk(["Work/hosts.json": "{\n  \"name\": \"lk-dc-01\",\n  \"open\": 18,\n  \"on\": true\n}\n"])
        defer { end(desk) }
        try await desk.open("Work/hosts.json")
        let (tv, _) = try await page(desk, "hosts.json")
        let storage = try #require(tv.textStorage)
        let text = tv.string as NSString
        func color(of word: String) -> NSColor? {
            let at = text.range(of: word).location
            return storage.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor
        }
        #expect(isColored(color(of: "\"name\""), as: .key))
        #expect(isColored(color(of: "\"lk-dc-01\""), as: .string))
        #expect(isColored(color(of: "18"), as: .number))
        #expect(isColored(color(of: "true"), as: .keyword))
        let font = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.isFixedPitch && font == tv.font)
        // No link, no Markdown heading size, whatever the text says.
        #expect(storage.attribute(.link, at: 0, effectiveRange: nil) == nil)
    }

    @Test func everyKindOfTokenHasAThemeToken() {
        for kind in CodeTokenKind.allCases {
            #expect(CodeLook.color(kind) == ContextTheme.color(CodeLook.token(for: kind)))
        }
        #expect(Set(CodeTokenKind.allCases.map(CodeLook.token(for:))).count >= 6)
    }

    // MARK: - Problems

    @Test func aMissingCommaIsMarkedOnTheRightLineOfAMegabyte() async throws {
        let missing = 6000
        let text = Self.hosts(12_000, withoutCommaAfter: missing)
        #expect(text.utf8.count > 1_000_000)
        let desk = try desk(["Work/big.json": text])
        defer { end(desk) }
        try await desk.open("Work/big.json")
        let (tv, code) = try await page(desk, "big.json")
        try await codeUntil("the check") { code.model.report.error != nil }
        // Object N is on line N + 2 (line 1 is the bracket).
        let error = try #require(code.model.report.error)
        #expect(error.line == missing + 2)
        #expect(code.model.report.summary == "1 problem")
        // The file's own line, by counting.
        let line = text.split(separator: "\n", omittingEmptySubsequences: false)[error.line - 1]
        #expect(line.contains("\"lk-\(missing)\""))
        // Going there puts the caret on the line, underlines it and marks it in the ruler.
        code.go(to: .init(problem: error, isError: true))
        #expect(code.caretLine == error.line - 1)
        let storage = try #require(tv.textStorage)
        let under = try #require(CodeLook.underline(error.range, textLength: storage.length))
        try await codeUntil("the mark is drawn") {
            code.paint()
            return storage.attribute(.underlineStyle, at: under.location, effectiveRange: nil) != nil
        }
        let ruler = try #require(tv.enclosingScrollView?.verticalRulerView as? LineRuler)
        ruler.refresh()
        let marks = ruler.subviews.compactMap { $0 as? ProblemMarkView }
        #expect(marks.count == 1)
        #expect(marks.first?.accessibilityRole() == .button)
        #expect(marks.first?.accessibilityLabel()?.contains("line \(error.line)") == true)
        #expect(tv.string == text)
    }

    @Test func typingTheCommaBackClearsTheMark() async throws {
        let text = Self.hosts(40, withoutCommaAfter: 10)
        let desk = try desk(["Work/hosts.json": text])
        defer { end(desk) }
        try await desk.open("Work/hosts.json")
        let (tv, code) = try await page(desk, "hosts.json")
        try await codeUntil("the check") { code.model.report.error != nil }
        let error = try #require(code.model.report.error)
        tv.setSelectedRange(NSRange(location: NSMaxRange(error.range), length: 0))
        tv.insertText(",", replacementRange: tv.selectedRange())
        #expect(code.model.report.isEmpty) // forgotten at once
        try await codeUntil("the check clears") { code.model.report.isEmpty && code.model.text == tv.string }
        await code.model.saveNow()
        let saved = try String(contentsOf: desk.url("Work/hosts.json"), encoding: .utf8)
        #expect(saved == Self.hosts(40))
        let storage = try #require(tv.textStorage)
        #expect(storage.attribute(.underlineStyle, at: error.range.location, effectiveRange: nil) == nil)
    }

    @Test func f8ShowsTheProblemsAndAFileWithNoneBeepsNowhere() async throws {
        let desk = try desk(["Work/bad.json": "{\n  \"a\": 1\n  \"b\": 2\n}\n", "Work/good.json": "{\"a\": 1}\n"])
        defer { end(desk) }
        try await desk.open("Work/bad.json")
        var (tv, code) = try await page(desk, "bad.json")
        try await codeUntil("the check") { code.model.report.error != nil }
        let f8 = try key(100, String(UnicodeScalar(NSF8FunctionKey) ?? " "), in: desk.window)
        #expect(code.keyDown(f8))
        #expect(code.isShowingProblems && code.caretLine == 1)
        code.close()
        try await desk.open("Work/good.json")
        (tv, code) = try await page(desk, "good.json")
        await code.model.checkNow()
        #expect(code.keyDown(f8) == false && code.isShowingProblems == false)
        // The page's other keys are not taken.
        #expect(code.keyDown(try key(0, "a", in: desk.window)) == false)
        #expect(tv.string == "{\"a\": 1}\n")
    }

    @Test func theProblemListSaysWhatVoiceOverSays() throws {
        // A half character on line 1 is a warning; a missing comma on line 2 is the error.
        let check = JSONCheck("[\"\\ud800\",\n1\n2]")
        let error = try #require(check.error), warning = try #require(check.warnings.first)
        #expect(error.line == 2 && warning.line == 1)
        #expect(ProblemPopover.spoken(.init(problem: error, isError: true)) == "Problem on line 2: \(error.message)")
        #expect(ProblemPopover.spoken(.init(problem: warning, isError: false)) == "Warning on line 1: \(warning.message)")
        let report = CodeReport.check("[\"\\ud800\",\n1\n2]", language: .json, fileName: "a.json")
        #expect(report.marks.map(\.isError) == [false, true] && report.summary == "1 problem · 1 warning")
    }

    // MARK: - Format

    @Test func formatIsOneStepThatCommandZTakesBack() async throws {
        let compact = "{\"hosts\":[\"lk-dc-01\",\"lk-print-01\"],\"open\":18}"
        let desk = try desk(["Work/a.json": compact])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        let steps = tv.stepCount
        #expect(code.format())
        #expect(tv.string == (try JSONFormat.format(compact)) && tv.string != compact)
        #expect(tv.stepCount == steps + 1)
        #expect(tv.nextStep(undo: true) == "Format")
        tv.undo(nil)
        #expect(tv.string == compact)
        tv.redo(nil)
        #expect(tv.string == (try JSONFormat.format(compact)))
        // Typing alone never lays it out: the file says what was typed.
        await code.model.saveNow()
        #expect(try String(contentsOf: desk.url("Work/a.json"), encoding: .utf8) == tv.string)
    }

    @Test func formatOnABrokenFileChangesNothingAndShowsWhy() async throws {
        let broken = "{\"a\":1 \"b\":2}"
        let desk = try desk(["Work/a.json": broken])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        #expect(code.format())
        #expect(tv.string == broken && code.isShowingProblems)
        code.close()
    }

    @Test func formatShortcutIsShiftOptionF() async throws {
        let desk = try desk(["Work/a.json": "[1,2]"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        #expect(code.keyDown(try key(3, "f", flags: [.command], in: desk.window)) == false)
        #expect(tv.string == "[1,2]")
        #expect(code.keyDown(try key(3, "Ï", flags: [.shift, .option], in: desk.window)))
        #expect(tv.string == (try JSONFormat.format("[1,2]")))
    }

    // MARK: - Editing

    @Test func typingKeepsTheReaderTheRulerAndTheFileInStep() async throws {
        let desk = try desk(["Work/a.json": "{\n  \"a\": 1\n}\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        #expect(code.lineCount == 4)
        tv.setSelectedRange(NSRange(location: 1, length: 0))
        tv.insertText("\n  \"z\": 0,", replacementRange: tv.selectedRange())
        #expect(code.lineCount == 5 && code.highlighter.lines.utf16Length == (tv.string as NSString).length)
        #expect(code.model.text == tv.string)
        // Many edits in a row, some of them far apart: the reader and the page agree.
        for round in 0..<60 {
            let at = (round * 7) % max(1, (tv.string as NSString).length)
            tv.insertText(round % 3 == 0 ? "\n" : "x", replacementRange: NSRange(location: at, length: 0))
        }
        #expect(code.highlighter.lines == LineIndex(text: tv.string))
        try await codeUntil("the file has it") {
            (try? String(contentsOf: desk.url("Work/a.json"), encoding: .utf8)) == tv.string
        }
    }

    // MARK: - Review fixes

    @Test func typingInALargeFileNeverRebuildsTheReader() async throws {
        let desk = try desk(["Work/big.json": Self.hosts(12_000)])
        defer { end(desk) }
        try await desk.open("Work/big.json")
        let (tv, code) = try await page(desk, "big.json")
        let before = code.rebuilds
        tv.setSelectedRange(NSRange(location: 40, length: 0))
        for round in 0..<30 {
            tv.insertText(round % 4 == 0 ? "\n" : "x", replacementRange: tv.selectedRange())
        }
        tv.deleteBackward(nil)
        #expect(code.rebuilds == before, "rebuilt \(code.rebuilds - before) times")
        #expect(code.highlighter.lines.utf16Length == (tv.string as NSString).length)
        #expect(code.model.text == tv.string)
    }

    @Test func tabIsATabAtTheCaretEvenOnALineThatLooksLikeAListItem() async throws {
        let desk = try desk(["Work/a.json": "[\n  \"a\"\n]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, _) = try await page(desk, "a.json")
        tv.insertText("- a\n * @param x", replacementRange: NSRange(location: 0, length: 0))
        let end = (tv.string as NSString).length
        tv.setSelectedRange(NSRange(location: end, length: 0))
        let before = tv.string
        tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(tv.string == before + "\t")
        #expect(tv.selectedRange().location == end + 1)
        // Shift-Tab takes one tab or up to four spaces off the line start.
        tv.insertText("", replacementRange: NSRange(location: end, length: 1))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertText("    ", replacementRange: NSRange(location: 0, length: 0))
        tv.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        #expect(tv.string == before)
    }

    @Test func pasteIntoCodeKeepsEveryByte() async throws {
        let desk = try desk(["Work/a.json": "{}\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, _) = try await page(desk, "a.json")
        let board = NSPasteboard(name: NSPasteboard.Name("ctx-code-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        let data = "\"a\u{00A0}b\u{200D}c\u{FEFF}\""
        board.setString(data, forType: .string)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.paste(from: board)
        #expect(tv.string == data + "{}\n")
    }

    @Test func theRulerGrowsWithTheNumberOfLines() {
        #expect(LineRuler.thickness(lines: 9) == LineRuler.thickness(lines: 99))
        #expect(LineRuler.thickness(lines: 1_000_000) > LineRuler.thickness(lines: 999))
    }

    @Test func anOutsideChangeShowsInThePageAndKeepsTheCaretOnItsWords() async throws {
        let desk = try desk(["Work/a.json": "{\n  \"a\": 1,\n  \"b\": 2\n}\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, _) = try await page(desk, "a.json")
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "\"b\"").location, length: 0))
        try SampleFiles.write(Data("{\n  \"first\": 0,\n  \"a\": 1,\n  \"b\": 2\n}\n".utf8), "Work/a.json", in: desk.vault.root)
        desk.model.file.check()
        try await codeUntil("the page follows") { tv.string.contains("\"first\"") }
        #expect((tv.string as NSString).substring(from: tv.selectedRange().location).hasPrefix("\"b\""))
    }

    /// ⌘Z changes the text without a key: the reader and the numbers follow.
    @Test func undoKeepsTheReaderInStep() async throws {
        let desk = try desk(["Work/a.json": "{\n  \"a\": 1\n}\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        tv.insertText("\n\n\n\"text\"", replacementRange: NSRange(location: 1, length: 0))
        let after = tv.string
        tv.undo(nil)
        #expect(code.highlighter.lines == LineIndex(text: tv.string) && code.lineCount == 4)
        tv.redo(nil)
        #expect(tv.string == after && code.highlighter.lines == LineIndex(text: after))
        let storage = try #require(tv.textStorage), at = (after as NSString).range(of: "\"text\"").location
        #expect(isColored(storage.attribute(.foregroundColor, at: at, effectiveRange: nil), as: .string))
    }

    /// An input method is composing when the file changes outside.
    @Test func aChangeOutsideDuringCompositionLosesNeitherSide() async throws {
        let desk = try desk(["Work/a.json": "[\"a\"]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        tv.setSelectedRange(NSRange(location: 3, length: 0))
        tv.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(tv.hasMarkedText())
        let theirs = "[\"theirs\"]\n"
        try SampleFiles.write(Data(theirs.utf8), "Work/a.json", in: desk.vault.root)
        await code.model.refresh()
        #expect(tv.string == "[\"aか\"]\n" && tv.hasMarkedText())
        tv.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await codeUntil("their version shows") { tv.string == theirs }
        #expect(try String(contentsOf: desk.url("Work/a.json"), encoding: .utf8) == theirs)
        let folder = try FileManager.default.contentsOfDirectory(atPath: desk.url("Work").path).filter { $0 != "a.json" && !$0.hasPrefix(".") }
        #expect(folder.count == 1)
        #expect(try String(contentsOf: desk.url("Work").appendingPathComponent(folder.first ?? ""), encoding: .utf8) == "[\"aか\"]\n")
    }

    /// The file is deleted under someone's typing: the page stays, with the
    /// copy that has the words, and typing goes on in it.
    @Test func typingGoesOnInTheCopyWhenTheFileIsDeleted() async throws {
        let desk = try desk(["Work/a.json": "[1]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        tv.insertText("2, ", replacementRange: NSRange(location: 1, length: 0))
        try FileManager.default.removeItem(at: desk.url("Work/a.json"))
        try await codeUntil("the copy is the open file") { desk.model.selection == .file("Work/a (copy).json") }
        #expect(desk.model.file.name == "a (copy).json" && tv.window != nil && tv.string == "[2, 1]\n")
        #expect(code.model.status?.contains("typing goes on there") == true)
        tv.insertText("3, ", replacementRange: NSRange(location: 1, length: 0))
        try await codeUntil("the copy has it") {
            (try? String(contentsOf: desk.url("Work/a (copy).json"), encoding: .utf8)) == "[3, 2, 1]\n"
        }
        // With nothing typed there is no copy, and the page says what happened.
        desk.model.selection = nil
        try SampleFiles.write(Data("[1]\n".utf8), "Work/b.json", in: desk.vault.root)
        try await desk.open("Work/b.json")
        _ = try await page(desk, "b.json")
        try FileManager.default.removeItem(at: desk.url("Work/b.json"))
        try await codeUntil("said") { desk.model.file.message == "This file was deleted or moved out of your vault." }
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.url("Work").path).filter { $0.hasPrefix("b") }.isEmpty)
    }

    /// The file becomes something the code page can't show, under someone's
    /// typing: the page stays with the copy that has the words, and says so.
    /// Damage past the first bytes leaves it a code file by its looks.
    /// So do two of the first bytes of a text in UTF-16.
    @Test(arguments: [Data([0x00, 0x01, 0xFF, 0x80]), Data([0xFF, 0xFE, 0x00, 0x80]), Data(#"{"type": "excalidraw", "elements": []}"#.utf8),
                      Data("[1]\n".utf8) + Data(repeating: 0x20, count: 9000) + Data([0xFF, 0xFE])])
    func typingGoesOnInTheCopyWhenTheFileBecomesAnotherKind(theirs: Data) async throws {
        let desk = try desk(["Work/a.json": "[1]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        tv.insertText("2, ", replacementRange: NSRange(location: 1, length: 0))
        try SampleFiles.write(theirs, "Work/a.json", in: desk.vault.root)
        try await codeUntil("the copy is the open file") { desk.model.selection == .file("Work/a (copy).json") }
        #expect(desk.model.file.name == "a (copy).json" && desk.model.file.message == nil && tv.window != nil && tv.string == "[2, 1]\n")
        #expect(code.model.status?.contains("Your text is saved as “a (copy).json”, and typing goes on there.") == true)
        tv.insertText("3, ", replacementRange: NSRange(location: 1, length: 0))
        try await codeUntil("the copy has it") {
            (try? String(contentsOf: desk.url("Work/a (copy).json"), encoding: .utf8)) == "[3, 2, 1]\n"
        }
        #expect(try Data(contentsOf: desk.url("Work/a.json")) == theirs)
        // The page is still there after the host has looked at both files.
        desk.model.file.check()
        try await Task.sleep(for: .seconds(2))
        #expect(tv.window != nil && desk.model.selection == .file("Work/a (copy).json"))
        // With nothing typed the page goes, and there is no copy.
        desk.model.selection = nil
        try SampleFiles.write(Data("[1]\n".utf8), "Work/b.json", in: desk.vault.root)
        try await desk.open("Work/b.json")
        let (other, _) = try await page(desk, "b.json")
        try SampleFiles.write(theirs, "Work/b.json", in: desk.vault.root)
        try await codeUntil("another page") { other.window == nil && desk.model.file.pane != nil }
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.url("Work").path).filter { $0.hasPrefix("b") } == ["b.json"])
    }

    /// A save falls after another program took the file away, and typing goes
    /// on in a copy. The Library goes along, also when the file comes back.
    @Test func theLibraryGoesAlongWhereverTypingGoesOn() async throws {
        let desk = try desk(["Work/a.json": "[1]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        code.model.returnDelay = .zero
        tv.insertText("2, ", replacementRange: NSRange(location: 1, length: 0))
        try FileManager.default.removeItem(at: desk.url("Work/a.json"))
        await code.model.saveNow()
        try SampleFiles.write(Data("[\"theirs\"]\n".utf8), "Work/a.json", in: desk.vault.root)
        #expect(desk.model.selection == .file("Work/a (copy).json") && desk.model.file.name == "a (copy).json")
        desk.model.file.check()
        try await Task.sleep(for: .seconds(2))
        #expect(desk.model.selection == .file("Work/a (copy).json") && tv.window != nil && tv.string == "[2, 1]\n")
        // Their file is opened as any other.
        try await desk.open("Work/a.json")
        let theirs = try await page(desk, "a.json").tv
        try await codeUntil("their file") { theirs.string == "[\"theirs\"]\n" }
    }

    /// Nothing takes what was typed: the page stays, and says so.
    @Test func aPageWhoseWordsNothingTakesStays() async throws {
        let desk = try desk(["Work/a.json": "[1]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        code.model.saveDelay = .seconds(3600)
        tv.insertText("2, ", replacementRange: NSRange(location: 1, length: 0))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: desk.url("Work").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desk.url("Work").path) }
        let handle = try FileHandle(forWritingTo: desk.url("Work/a.json"))
        try handle.write(contentsOf: Data([0xFF, 0xFE, 0x00, 0x80]))
        try handle.close()
        try await codeUntil("said") { code.model.status?.contains("still here, unsaved") == true }
        try await Task.sleep(for: .seconds(2))
        #expect(tv.window != nil && tv.string == "[2, 1]\n" && desk.model.selection == .file("Work/a.json"))
        // Once it can be kept it is.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desk.url("Work").path)
        await code.model.saveNow()
        #expect(desk.model.selection == .file("Work/a (copy).json"))
        #expect(try String(contentsOf: desk.url("Work/a (copy).json"), encoding: .utf8) == "[2, 1]\n")
    }

    /// Letters still being composed when the file is left are typing.
    @Test func leavingTheFileWhileComposingKeepsTheLetters() async throws {
        let desk = try desk(["Work/a.json": "[\"a\"]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, _) = try await page(desk, "a.json")
        tv.setSelectedRange(NSRange(location: 3, length: 0))
        tv.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        desk.model.selection = nil
        try await codeUntil("the file has it") {
            (try? String(contentsOf: desk.url("Work/a.json"), encoding: .utf8)) == "[\"aか\"]\n"
        }
    }

    // MARK: - The problem's line

    @Test func theSentenceStandsUnderItsLineAndFixIsOneStep() async throws {
        let broken = "{\n  \"a\": 1\n  \"b\": 2\n}\n"
        let desk = try desk(["Work/a.json": broken])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        try await codeUntil("the check") { code.shownProblem != nil }
        let row = try #require(tv.subviews.compactMap { $0 as? ProblemRow }.first)
        #expect(!row.isHidden)
        let next = (broken as NSString).range(of: "\"b\"")
        let above = try #require(tv.rect(forCharacterRange: (broken as NSString).range(of: "1")))
        let below = try #require(tv.rect(forCharacterRange: next))
        // The page keeps room for it, and the text is the file's own.
        #expect(row.frame.minY >= above.minY + ContextTheme.naturalLine(CodeLook.font) && row.frame.maxY <= below.minY)
        #expect(tv.string == broken)
        // While someone types elsewhere it stays, and moves along.
        tv.insertText("\n", replacementRange: NSRange(location: 0, length: 0))
        #expect(!row.isHidden && code.shownProblem.map { code.line(at: $0.at) } == 2)
        #expect(code.fix() == false) // the answer is about an older text
        try await codeUntil("checked again") { code.model.isChecked }
        let steps = tv.stepCount
        #expect(code.fix())
        #expect(tv.string == "\n{\n  \"a\": 1,\n  \"b\": 2\n}\n")
        #expect(tv.stepCount == steps + 1 && tv.nextStep(undo: true) == "Fix")
        try await codeUntil("the sentence goes") { row.isHidden }
        tv.undo(nil)
        #expect(tv.string == "\n" + broken)
    }

    /// A file that is one long line, with no comma after one of its numbers.
    static func oneLine(_ count: Int, withoutCommaAfter missing: Int) -> String {
        "{" + (0..<count).map { "\"k\($0)\": \($0)" + ($0 == missing ? " " : $0 < count - 1 ? ", " : "") }.joined() + "}"
    }

    /// Only the row with the problem is tinted, however long its line is. There
    /// is no room between two rows of a line, so the foot has the sentence.
    @Test(arguments: [130, 1_300, 12_000]) func aProblemInALongLineTintsOneRowAndTheFootSaysWhat(count: Int) async throws {
        let broken = Self.oneLine(count, withoutCommaAfter: 5)
        let desk = try desk(["Work/a.json": broken])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        let scroll = try #require(tv.enclosingScrollView)
        let band = try #require(scroll.subviews.compactMap { $0 as? ProblemBand }.first)
        let row = try #require(tv.subviews.compactMap { $0 as? ProblemRow }.first)
        try await codeUntil("the sentence is at the foot") { code.model.problemIsInFoot }
        #expect(row.isHidden && !band.isHidden && tv.heightForChips == 0)
        #expect(abs(band.frame.height - CodeLook.lineHeight) < 1)
        let at = try #require(code.shownProblem?.at)
        let letters = scroll.convert(try #require(tv.rect(forCharacterRange: NSRange(location: at, length: 1))), from: tv)
        #expect(band.frame.minY <= letters.minY + 1 && band.frame.maxY >= letters.minY + ContextTheme.naturalLine(CodeLook.font) - 1, "\(band.frame) \(letters)")
        // The page makes no room anywhere.
        let style = try #require(tv.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.paragraphSpacing == 0)
        // What the button at the foot does.
        code.model.onFix()
        #expect(tv.string == broken.replacingOccurrences(of: "\"k5\": 5 ", with: "\"k5\": 5, "))
        try await codeUntil("the sentence goes") { band.isHidden && !code.model.problemIsInFoot && code.model.lastReport.isEmpty }
    }

    /// The last row of a line that wraps has room below it. When the window
    /// gets wider or narrower the sentence goes where there is room.
    @Test func theSentenceOfAWrappedLineGoesWhereThereIsRoom() async throws {
        // Line 2 wraps; its comma is missing at the end of its last row.
        let words = (0..<30).map { "word\($0)" }.joined(separator: " ")
        let broken = "{\n  \"a\": \"\(words)\"\n  \"b\": 2\n}\n"
        let desk = try desk(["Work/a.json": broken, "Work/b.json": "[\"\(words)\" 1, \"\(words)\"]\n"])
        defer { end(desk) }
        try await desk.open("Work/a.json")
        var (tv, code) = try await page(desk, "a.json")
        var row = try #require(tv.subviews.compactMap { $0 as? ProblemRow }.first)
        try await codeUntil("the sentence stands at its line") { !row.isHidden }
        let band = try #require(tv.enclosingScrollView?.subviews.compactMap { $0 as? ProblemBand }.first)
        let first = try #require(tv.rect(forCharacterRange: NSRange(location: 4, length: 1)))
        let next = try #require(tv.rect(forCharacterRange: (broken as NSString).range(of: "\"b\"")))
        #expect(!code.model.problemIsInFoot && abs(band.frame.height - CodeLook.lineHeight) < 1)
        #expect(tv.convert(band.frame, from: tv.enclosingScrollView).minY > first.minY + CodeLook.lineHeight / 2)
        #expect(row.frame.maxY <= next.minY)

        try await desk.open("Work/b.json")
        (tv, code) = try await page(desk, "b.json")
        row = try #require(tv.subviews.compactMap { $0 as? ProblemRow }.first)
        try await codeUntil("no room") { code.model.problemIsInFoot }
        #expect(row.isHidden)
        desk.window.setFrame(NSRect(x: -9000, y: -4000, width: 6000, height: 680), display: true)
        try await codeUntil("room") { !code.model.problemIsInFoot && !row.isHidden }
        desk.window.setFrame(NSRect(x: -9000, y: -4000, width: 1100, height: 680), display: true)
        try await codeUntil("no room again") { code.model.problemIsInFoot && row.isHidden }
    }

    @Test func everyFixPutsItsProblemRight() throws {
        for text in ["[1\n2]", "{\"a\" 1}", "[1, 2,]", "[True, FALSE]", "[None]", "{\"a\": 1, }"] {
            var text = text
            for _ in 0..<3 {
                guard let error = JSONCheck(text).error else { break }
                let fix = try #require(error.fix, "\(text)")
                text = (text as NSString).replacingCharacters(in: fix.range, with: fix.text)
            }
            #expect(JSONCheck(text).error == nil, "\(text)")
        }
        // Where more than one thing could be meant there is none.
        #expect(JSONCheck("[1").error?.fix == nil && JSONCheck("{a: 1}").error?.fix == nil)
    }

    // MARK: - Menus

    @Test func theContextMenuOffersOnlyWhatWorks() async throws {
        let desk = try desk(["Work/bad.json": "[1 2]", "Work/ok.json": "[1, 2]", "Work/a.py": "print(1)\n"])
        defer { end(desk) }
        try await desk.open("Work/ok.json")
        var (_, code) = try await page(desk, "ok.json")
        #expect(code.menuItems().map(\.title) == ["Format JSON", ""])
        try await desk.open("Work/bad.json")
        (_, code) = try await page(desk, "bad.json")
        try await codeUntil("the check") { code.model.report.error != nil }
        #expect(code.menuItems().map(\.title) == ["Show Problems", "Format JSON", ""])
        try await desk.open("Work/a.py")
        (_, code) = try await page(desk, "a.py")
        #expect(code.menuItems().isEmpty)
    }

    @Test func aLockedFileCannotBeTypedInOrFormatted() async throws {
        let desk = try desk(["Work/a.json": "[1,2]"])
        defer { end(desk) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: desk.url("Work/a.json").path)
        try await desk.open("Work/a.json")
        let (tv, code) = try await page(desk, "a.json")
        #expect(tv.isEditable == false && code.format() == false && code.menuItems().isEmpty)
        #expect(code.model.status?.contains("locked") == true)
    }

    // MARK: - The maker table

    @Test func theMakerLeavesAFileItCannotReadToTheFactsPage() async throws {
        let desk = try desk(["Work/latin.json": "x"])
        defer { end(desk) }
        try SampleFiles.write(Data([0x7B, 0xFF, 0xFE, 0x7D]), "Work/latin.json", in: desk.vault.root)
        try await desk.open("Work/latin.json")
        #expect(desk.model.file.pane != nil && desk.views(ContextTextView.self).allSatisfy { $0.extensions.first as? CodeExtension == nil })
    }

    @Test func theFeatureRegistersTheMakerForCodeFiles() {
        let saved = FilePaneMakers.table
        FilePaneMakers.table = [:]
        defer { FilePaneMakers.table = saved }
        _ = FeatureRegistry.makeHost([CodeFeature.self])
        #expect(FilePaneMakers.table[.code] != nil && FilePaneMakers.table[.table] == nil)
    }

    // MARK: - Board 9

    private func picture(_ path: String, _ text: String, _ number: Int, _ ready: (CodeExtension) -> Bool) async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved; ContextTheme.themeChanged() }
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (18, .navy)
        ContextTheme.themeChanged()
        let desk = try desk([path: text])
        defer { end(desk) }
        // SwiftUI only draws into a window that is on a screen; QuietWindows keeps it unseen.
        desk.window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        ContextTheme.applyLook(to: desk.window)
        desk.window.appearance = ContextTheme.appearance(for: .navy)
        try await desk.open(path)
        let (_, code) = try await page(desk, (path as NSString).lastPathComponent)
        desk.model.pointer(CGPoint(x: 600, y: 10))
        try await codeUntil("ready") { code.isFinished && ready(code) }
        let url = try boardPicture(desk.window, number)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// Board 9 with the kind of file it draws. TypeScript has colors here and
    /// no check, so its problem and its footer are in the next picture.
    @Test(.enabled(if: boardPicturesEnabled)) func board09Code() async throws {
        try await picture("Work/stale-hosts.ts", """
        // Lists hosts that were quiet for a week.
        import { connect } from "./store";

        interface Machine {
          label: string;
          lastSeen: number;
        }

        export async function quiet(weeks = 1) {
          const store = await connect("machines.sqlite");
          const since: number = Date.now() - weeks;
          const found = await store.all<Machine>("SELECT label, lastSeen FROM machines");
          return found.filter(m => m.lastSeen < since);
        }

        """, 9) { _ in true }
    }

    /// The same page with a problem, in the language that is checked.
    @Test(.enabled(if: boardPicturesEnabled)) func board09Problem() async throws {
        try await picture("Work/machines.json", """
        {
          "store": "machines.sqlite",
          "machines": [
            { "label": "lk-dc-01", "ports": [53, 88, 445], "quiet": false },
            { "label": "lk-print-01", "ports": [80, 9100], "quiet": true }
          ],
          "label": "Larkspur \\ud800",
          "weeks": 1
          "limit": 7
        }

        """, 109) { $0.shownProblem != nil }
    }

    /// A file that is one long line, with its problem near the top.
    @Test(.enabled(if: boardPicturesEnabled)) func board09LongLine() async throws {
        try await picture("Work/machines.json", Self.oneLine(1_300, withoutCommaAfter: 20), 209) { $0.model.problemIsInFoot }
    }
}
