import ContextDomain
import Foundation
import Testing

@Suite struct VimEngineTests {
    @Test func generatedCasesMatchRealVim() {
        for c in generatedVimCases {
            let outcome = VimHarness.run(
                before: c.before, keys: c.keys,
                startingMode: c.startingMode, visibleLines: c.visibleLines)
            let (afterText, afterCursor) = VimHarness.splitMarker(c.after)
            let matches = outcome.text == afterText && outcome.cursor == afterCursor
            let message = c.name + ": got " + render(outcome.text, outcome.cursor)
                + " mode " + String(describing: outcome.mode)
                + ", want " + render(afterText, afterCursor)
            #expect(matches, Comment(stringLiteral: message))
            if let mode = c.mode {
                #expect(outcome.mode == mode, Comment(stringLiteral: c.name + " mode"))
            }
        }
    }

    @Test func runHandWrittenCases() {
        for c in handCases {
            let outcome = VimHarness.run(
                before: c.before, keys: c.keys,
                startingMode: c.startingMode, visibleLines: c.visibleLines)
            let (afterText, afterCursor) = VimHarness.splitMarker(c.after)
            let matches = outcome.text == afterText && outcome.cursor == afterCursor
            let message = c.name + ": got " + render(outcome.text, outcome.cursor)
                + " mode " + String(describing: outcome.mode)
                + ", want " + render(afterText, afterCursor)
            #expect(matches, Comment(stringLiteral: message))
            if let mode = c.mode {
                #expect(outcome.mode == mode, Comment(stringLiteral: c.name + " mode"))
            }
        }
    }

    private func render(_ text: String, _ cursor: Int) -> String {
        let ns = text as NSString
        let clamped = min(max(cursor, 0), ns.length)
        return ns.replacingCharacters(
            in: NSRange(location: clamped, length: 0), with: "|") as String
    }

    // MARK: - Prompt card cases (also present as generated cases)

    @Test func cardCases() {
        let cases: [(String, String, String)] = [
            ("say “he|llo” now", "ci”bye<Esc>", "say “by|e” now"),
            ("|say “hello” now", "ci”bye<Esc>", "say “by|e” now"),
            ("one t|wo three", "daw", "one |three"),
            ("f(a, |b)", "di(", "f(|)"),
            ("|one two three four", "d3w", "|four"),
            ("|one two three", "dw.", "|three"),
            ("no qu|otes here", "ci\"", "no qu|otes here"),
        ]
        for (before, keys, after) in cases {
            let outcome = VimHarness.run(before: before, keys: keys)
            let (afterText, afterCursor) = VimHarness.splitMarker(after)
            #expect(
                outcome.text == afterText && outcome.cursor == afterCursor,
                "\(before) \(keys): got \(render(outcome.text, outcome.cursor)), want \(after)")
        }
    }
}

private let handCases: [VimTableCase] = [
    // Emoji and combining characters: one grapheme per step/delete.
    VimTableCase(name: "emoji-x", before: "a😀|b c\n", keys: "x", after: "a😀| c\n"),
    VimTableCase(name: "emoji-from-before", before: "a|😀b c\n", keys: "lx", after: "a😀| c\n"),
    VimTableCase(name: "zwj-x", before: "x👨‍👩‍👧|y z\n", keys: "X", after: "x|y z\n"),
    VimTableCase(name: "combining-x", before: "cafe\u{301}|x y\n", keys: "X", after: "caf|x y\n"),
    VimTableCase(name: "emoji-dw", before: "😀| one two\n", keys: "dw", after: "😀|one two\n"),
    VimTableCase(name: "emoji-replace", before: "a😀|b\n", keys: "rx", after: "a😀|x\n"),
    VimTableCase(name: "emoji-at-end", before: "ab😀|\n", keys: "x", after: "a|b\n"),
    // Marks: m, ` and '
    VimTableCase(name: "mark-backtick", before: "|one two three four\n", keys: "wmxww`x", after: "one |two three four\n"),
    VimTableCase(name: "mark-linewise", before: "|one\ntwo\nthree\n", keys: "jmx'x", after: "one\n|two\nthree\n"),
    VimTableCase(name: "mark-unset", before: "ab|c\n", keys: "`z", after: "ab|c\n"),
    // Markdown extras (no Vim oracle): list items and heading sections.
    VimTableCase(name: "list-item-inner", before: "- fir|st item\n- second item\n", keys: "dil", after: "-| \n- second item\n"),
    VimTableCase(name: "list-item-around", before: "- fir|st item\n  continuation\n- second item\n", keys: "dal", after: "- second item\n"),
    VimTableCase(name: "heading-inner", before: "# Title\nbo|dy text\nmore body\n# Next\n", keys: "dih", after: "# Title\n|# Next\n"),
    VimTableCase(name: "heading-around", before: "# Title\nbo|dy text\nmore body\n# Next\n", keys: "dah", after: "|# Next\n"),
    // Scrolling with a visible window: H/M/L and Ctrl-d/u/f/b.
    VimTableCase(name: "H-motion", before: "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n", keys: "jjH", after: "|l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n", visibleLines: (0, 9)),
    VimTableCase(name: "M-motion", before: "l1\nl2\nl3\nl4\n|l5\nl6\nl7\nl8\nl9\nl10\n", keys: "M", after: "l1\nl2\nl3\nl4\n|l5\nl6\nl7\nl8\nl9\nl10\n", visibleLines: (0, 8)),
    VimTableCase(name: "L-motion", before: "|l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n", keys: "L", after: "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\n|l10\n", visibleLines: (0, 9)),
    VimTableCase(name: "ctrl-d", before: "|l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n", keys: "<C-d>", after: "l1\nl2\nl3\nl4\n|l5\nl6\nl7\nl8\nl9\nl10\n", visibleLines: (0, 9)),
    VimTableCase(name: "ctrl-u", before: "l1\nl2\nl3\nl4\n|l5\nl6\nl7\nl8\nl9\nl10\n", keys: "<C-u>", after: "|l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n", visibleLines: (0, 9)),
    // Search prompt state and simple searches not in the generated set.
    VimTableCase(name: "search-slash", before: "|one two three\n", keys: "/three<CR>", after: "one two |three\n"),
    VimTableCase(name: "search-question", before: "one two t|hree\n", keys: "?one<CR>", after: "|one two three\n"),
    VimTableCase(name: "search-aborted", before: "|one two\n", keys: "/two<Esc>", after: "|one two\n"),
    VimTableCase(name: "search-not-found", before: "|one two\n", keys: "/zzz<CR>", after: "|one two\n"),
    // Visual mode corners.
    VimTableCase(name: "visual-toggle-off", before: "|one two\n", keys: "vlv", after: "o|ne two\n"),
    VimTableCase(name: "visual-line-toggle", before: "|one\ntwo\n", keys: "VV", after: "|one\ntwo\n"),
    VimTableCase(name: "visual-o-swap", before: "|one two three\n", keys: "vlwo", after: "|one two three\n"),
    VimTableCase(name: "visual-object-yank", before: "one t|wo three\n", keys: "viwy", after: "one |two three\n"),
    // Empty and boundary notes.
    VimTableCase(name: "empty-dd", before: "|\n", keys: "dd", after: "|\n"),
    VimTableCase(name: "empty-dw", before: "|\n", keys: "dw", after: "|\n"),
    VimTableCase(name: "empty-o", before: "|\n", keys: "ohello<Esc>", after: "\nhell|o\n"),
    VimTableCase(name: "last-char-x", before: "a|b\n", keys: "x", after: "|a\n"),
    VimTableCase(name: "last-char-l", before: "a|b\n", keys: "l", after: "a|b\n"),
    VimTableCase(name: "replace-at-eol", before: "|abc\n", keys: "Rxy<Esc>", after: "x|yc\n"),
    VimTableCase(name: "replace-bs-restore", before: "|abc\n", keys: "Rx<BS>y<Esc>", after: "|ybc\n"),
    VimTableCase(name: "insert-arrows-replay-dot", before: "|x\n", keys: "il<Left>y<Esc>.", after: "|ylylx\n"),
]

@Suite struct VimFocusedTests {
    @Test func escapeInNormalModeIsDistinct() {
        var engine = VimEngine()
        let effect = engine.handle(.escape, text: "abc\n", selection: NSRange(location: 0, length: 0))
        #expect(effect.disposition == .escapeInNormalMode)
    }

    @Test func commandAndComposingAlwaysPassThrough() {
        var engine = VimEngine()
        let cmd = VimKeyEvent(character: "c", command: true)
        #expect(engine.handle(cmd, text: "abc\n", selection: NSRange(location: 0, length: 0)).disposition == .passThrough)
        #expect(engine.handle(VimKeyEvent(character: "d"), text: "abc\n", selection: NSRange(location: 0, length: 0), isComposing: true).disposition == .passThrough)
        #expect(engine.mode == .normal)
    }

    @Test func startingModeIsConfigurable() {
        var engine = VimEngine(startingMode: .insert)
        #expect(engine.mode == .insert)
        let effect = engine.handle(VimKeyEvent(character: "x"), text: "\n", selection: NSRange(location: 0, length: 0))
        #expect(effect.disposition == .passThrough)
    }

    @Test func registersNamedAppendNumberedUnnamed() {
        // Named yank, then uppercase append.
        let yanked = VimHarness.run(before: "|abc def ghi\n", keys: "\"ayw\"Ayw")
        #expect(yanked.engine.register("a")?.text == "abc abc ")
        #expect(yanked.engine.register("\"")?.text == "abc ")
        // Two linewise deletes rotate the numbered registers.
        let deleted = VimHarness.run(before: "|abc\ndef\nghi\n", keys: "dd")
        #expect(deleted.engine.register("1")?.text == "abc\n")
        let deletedTwice = VimHarness.run(before: "|abc\ndef\nghi\n", keys: "ddj")
        _ = deletedTwice
        let twoDeletes = VimHarness.run(before: "|abc\ndef\nghi\n", keys: "dd2dd")
        #expect(twoDeletes.engine.register("1")?.text == "def\nghi\n")
        #expect(twoDeletes.engine.register("2")?.text == "abc\n")
        // A small delete does not rotate numbered registers.
        let small = VimHarness.run(before: "|abc\ndef\n", keys: "ddx")
        #expect(small.engine.register("1")?.text == "abc\n")
        #expect(small.engine.register("\"")?.text == "d")
    }

    @Test func clipboardRegisterWritesClipboardEffectOnly() {
        var engine = VimEngine()
        let text = "abc\n"
        var selection = NSRange(location: 0, length: 0)
        var last: VimEffect?
        for key in VimHarness.parseKeys("\"+yy") {
            last = engine.handle(key, text: text, selection: selection)
            if let sel = last?.selection { selection = sel }
        }
        #expect(last?.clipboardWrite == "abc\n")
        #expect(engine.register("+")?.text == "abc\n")
        // Plain yank never writes the system clipboard.
        let plain = VimHarness.run(before: "|abc\n", keys: "yy")
        #expect(plain.lastEffect?.clipboardWrite == nil)
    }

    @Test func clipboardIOUsesInjectedFakeOnly() {
        // The fake stands in for the system clipboard. No test in this
        // suite touches the system pasteboard, even to save/restore:
        // the running app would record such writes into real history.
        let fake = FakeClipboard(stored: nil)
        let io = fake.io
        var engine = VimEngine()
        var text = "abc def\n"
        var selection = NSRange(location: 0, length: 0)
        var last: VimEffect?
        for key in VimHarness.parseKeys("\"+yy") {
            last = engine.handle(key, text: text, selection: selection, clipboard: io)
            if let sel = last?.selection { selection = sel }
        }
        #expect(last?.clipboardWrite == "abc def\n")
        #expect(fake.writes == ["abc def\n"])
        #expect(fake.stored == "abc def\n")

        // Plain yank writes nothing to the injected clipboard.
        _ = engine.handle(VimKeyEvent(character: "y"), text: text, selection: selection, clipboard: io)
        _ = engine.handle(VimKeyEvent(character: "y"), text: text, selection: selection, clipboard: io)
        #expect(fake.writes == ["abc def\n"])

        // External text seeded in the fake is pulled in for "+p.
        let seeded = FakeClipboard(stored: "seed")
        var pasteEngine = VimEngine()
        var pasteText = "ab\n"
        var pasteSelection = NSRange(location: 0, length: 0)
        var pasteEffect: VimEffect?
        for key in VimHarness.parseKeys("\"+p") {
            pasteEffect = pasteEngine.handle(
                key, text: pasteText, selection: pasteSelection, clipboard: seeded.io)
            for edit in pasteEffect?.edits ?? [] {
                let ns = pasteText as NSString
                let loc = min(max(edit.range.location, 0), ns.length)
                let range = NSRange(
                    location: loc,
                    length: min(max(edit.range.length, 0), ns.length - loc))
                pasteText = ns.replacingCharacters(in: range, with: edit.replacement) as String
            }
            if let sel = pasteEffect?.selection { pasteSelection = sel }
        }
        #expect(pasteText == "aseedb\n")
        #expect(seeded.writes.isEmpty)
    }

    @Test func marksShiftAfterEditsBeforeThem() {
        let outcome = VimHarness.run(before: "one tw|o three\n", keys: "ma")
        #expect(outcome.engine.mark("a") == 6)
        let inserted = VimHarness.run(before: "one tw|o three\n", keys: "maxx")
        _ = inserted
        // Insert before the mark via insert mode typing.
        var engine = VimEngine()
        var text = "one two\n"
        var selection = NSRange(location: 0, length: 3)
        // set mark a at offset 3: walk there with lllma through engine
        selection = NSRange(location: 5, length: 0)
        _ = engine.handle(VimKeyEvent(character: "m"), text: text, selection: selection)
        _ = engine.handle(VimKeyEvent(character: "a"), text: text, selection: selection)
        #expect(engine.mark("a") == 5)
        // External insert at 0 shifts the mark by the inserted length.
        engine.noteInsertedText("XX", at: 0)
        #expect(engine.mark("a") == 7)
        _ = text
    }

    @Test func searchPromptStateLifecycle() {
        var engine = VimEngine()
        let text = "one two three\n"
        var selection = NSRange(location: 0, length: 0)
        var effect = engine.handle(VimKeyEvent(character: "/"), text: text, selection: selection)
        #expect(effect.searchPrompt?.direction == .forward)
        #expect(effect.searchPrompt?.text == "")
        _ = engine.handle(VimKeyEvent(character: "t"), text: text, selection: selection)
        effect = engine.handle(VimKeyEvent(character: "w"), text: text, selection: selection)
        #expect(effect.searchPrompt?.text == "tw")
        effect = engine.handle(.enter, text: text, selection: selection)
        #expect(effect.searchPrompt == nil)
        #expect(effect.selection?.location == 4)
    }

    @Test func screenMotionsEmitScrollEffects() {
        let outcome = VimHarness.run(
            before: "|l1\nl2\nl3\nl4\nl5\n", keys: "L", visibleLines: (0, 4))
        #expect(outcome.lastEffect?.scroll == .reveal(NSRange(location: 12, length: 0)))
        let scrolled = VimHarness.run(
            before: "|l1\nl2\nl3\nl4\nl5\n", keys: "<C-d>", visibleLines: (0, 4))
        #expect(scrolled.lastEffect?.scroll == .scrollLines(2))
    }

    @Test func selfRecursiveMacroStops() {
        let outcome = VimHarness.run(before: "|one two three\n", keys: "qa@aq@a")
        #expect(outcome.lastEffect?.disposition == .rejected)
        #expect(outcome.text == "one two three\n")
    }

    @Test func insertSessionIsOneUndoStep() {
        let outcome = VimHarness.run(before: "|x\n", keys: "ihello<Esc>u")
        #expect(outcome.text == "x\n")
        #expect(outcome.cursor == 0)
        let command = VimHarness.run(before: "|one two three\n", keys: "dwu")
        #expect(command.text == "one two three\n")
    }

    @Test func quotedHandlesEscapesAndOddQuotes() {
        // Escaped quote does not end the string.
        let escaped = VimTextObject.quoted("\"", around: false, in: "say \"a\\\"b\" now\n", at: 6)
        #expect(escaped == NSRange(location: 5, length: 4))
        // Escaped backslash: the following quote still counts.
        let pair = VimTextObject.quoted("\"", around: true, in: "\"a\\\\\" b\n", at: 1)
        #expect(pair == NSRange(location: 0, length: 5))
        // Odd trailing quote is unpaired and ignored.
        let odd = VimTextObject.quoted("\"", around: false, in: "\"a\" \"b\n", at: 7)
        #expect(odd == nil)
        // Cursor before the pair jumps forward.
        let forward = VimTextObject.quoted("\"", around: false, in: "x \"ab\" y\n", at: 0)
        #expect(forward == NSRange(location: 3, length: 2))
        // No pair after the cursor: nil.
        let none = VimTextObject.quoted("\"", around: false, in: "x \"ab\" y\n", at: 8)
        #expect(none == nil)
    }

    @Test func largeNoteMotionsStayFast() {
        let line = "one two three four five six seven eight\n"
        let text = String(repeating: line, count: 25_000) // ~1 MB
        #expect(text.utf16.count > 900_000)
        let start = ContinuousClock.now
        // dw near the start, a word jump near the end, and G.
        _ = VimHarness.run(before: "|" + text, keys: "dw")
        let endCursor = (text.utf16.count - 20)
        let ns = text as NSString
        let tail = ns.substring(with: NSRange(location: endCursor, length: 0))
        _ = tail
        let nearEnd = String(text.prefix(text.utf16.count / 2))
        let tailText = ns.substring(from: endCursor)
        _ = VimHarness.run(before: nearEnd + "|" + tailText, keys: "dw")
        _ = VimHarness.run(before: "|" + text, keys: "G")
        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(10))
    }
}

/// Fake system clipboard for `VimClipboardIO`. Records every write so
/// tests can prove exactly what would have reached the pasteboard,
/// without ever touching the system pasteboard.
final class FakeClipboard: @unchecked Sendable {
    private let lock = NSLock()
    private var storedText: String?
    private var recordedWrites: [String] = []

    init(stored: String?) {
        storedText = stored
    }

    var stored: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedText
    }

    var writes: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedWrites
    }

    var io: VimClipboardIO {
        VimClipboardIO(
            read: { [self] in stored },
            write: { [self] text in
                lock.lock()
                storedText = text
                recordedWrites.append(text)
                lock.unlock()
            })
    }
}
