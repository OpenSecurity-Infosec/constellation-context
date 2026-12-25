import ContextDomain
import Foundation
import Testing

/// `|` marks the cursor, before and after.
private func after(_ before: String, _ keys: String) -> String {
    var editor = VimEditor(before)
    editor.press(keys)
    #expect(editor.problem == nil, "\(before) \(keys)")
    return editor.marked
}

private func check(_ cases: [(String, String, String)]) {
    for (before, keys, expected) in cases {
        let result = after(before, keys)
        #expect(result == expected, "\(before.debugDescription) \(keys)")
    }
}

/// What this thread has used, whatever else the Mac is doing.
private func processorSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
}

@Suite struct VimGeneratedTests {
    /// About a thousand cases with the real Vim's answers, for every row of
    /// the key table.
    @Test func matchVim() {
        var count = 0
        for line in vimGeneratedCases.split(separator: "\n") where !line.hasPrefix("##") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map {
                $0.replacingOccurrences(of: "⏎", with: "\n").replacingOccurrences(of: "⇥", with: "\t")
            }
            guard fields.count == 5 else {
                Issue.record("odd case \(line)")
                continue
            }
            count += 1
            let parts = fields[0].components(separatedBy: "|")
            var editor = VimEditor.fresh(parts.joined(), cursor: parts[0].utf16.count)
            for command in fields[1].components(separatedBy: "¦") {
                editor.press(command)
                // As Vim's script input ends.
                if editor.engine.mode.isTyping || editor.effect.action == .pending { editor.press("<Esc>") }
            }
            let mode = switch editor.engine.mode {
            case .normal: "n"
            case .visual: "v"
            case .visualLine: "V"
            case .insert: "i"
            case .replace: "R"
            }
            let register = editor.engine.register("\"").map { $0.text + ($0.linewise ? "¦V" : "¦v") } ?? "¦"
            #expect(editor.marked == fields[2] && mode == fields[3], "\(fields[0].debugDescription) \(fields[1])")
            #expect(register == fields[4], "register after \(fields[0].debugDescription) \(fields[1])")
            #expect(editor.problem == nil, "\(fields[0].debugDescription) \(fields[1])")
        }
        #expect(count > 900)
    }
}

@Suite struct VimCardTests {
    private static let table: [(String, String, String)] = [
        ("say “he|llo” now", "ci”bye<Esc>", "say “by|e” now"),
        ("|say “hello” now", "ci”bye<Esc>", "say “by|e” now"),
        ("say \"he|llo\" now", "ci\"bye<Esc>", "say \"by|e\" now"),
        ("|say \"hello\" now", "ci\"bye<Esc>", "say \"by|e\" now"),
        ("one t|wo three", "daw", "one |three"),
        ("f(a, |b)", "di(", "f(|)"),
        ("|one two three four", "d3w", "|four"),
        ("|one two three", "dw.", "|three"),
        ("no qu|otes here", "ci”", "no qu|otes here"),
        ("no qu|otes here", "ci\"", "no qu|otes here"),
    ]

    @Test func table() { check(Self.table) }

    @Test func inACodeBlock() {
        check(Self.table.map { ("Text\n\n```swift\n\($0)\n```\n\nmore", $1, "Text\n\n```swift\n\($2)\n```\n\nmore") })
    }

    @Test func atTheEnd() {
        check(Self.table.map { ("Text\n\n\($0)", $1, "Text\n\n\($2)") })
        check(Self.table.map { ("Text\n\n\($0)\n", $1, "Text\n\n\($2)\n") })
    }

    @Test func nextToAnEmoji() {
        for emoji in ["😀", "👍🏽", "👨‍👩‍👧", "🇫🇷", "❤️"] {
            check(Self.table.map { ("\(emoji) \($0) \(emoji)", $1, "\(emoji) \($2) \(emoji)") }.filter { !$0.0.contains("four") && !$0.0.contains("|one two three") })
        }
        check([("|one 😀 three four", "d3w", "|four"), ("|one 👍🏽 three", "dw.", "|three"), ("a |👨‍👩‍👧 b", "x", "a | b"), ("a👍🏽|b", "X", "a|b")])
    }

    @Test func inAnEmptyNote() {
        for (_, keys, _) in Self.table {
            let result = after("|", keys)
            #expect(result == "|", "\(keys)")
        }
        check([("|", "ihi<Esc>", "h|i"), ("|", "ohi<Esc>", "\nh|i"), ("|", "p", "|"), ("|", "dd", "|"), ("|", "x", "|"), ("|", "J", "|"), ("|", "Vd", "|")])
    }
}

@Suite struct VimMarkdownObjectTests {
    private let list = "Intro\n- one\n- [ ] two wo|rds\n  goes on\n  - nested\n\n- three\n"

    @Test func listItem() {
        check([
            (list, "dil", "Intro\n- one\n- [ ]| \n  - nested\n\n- three\n"),
            (list, "cilx<Esc>", "Intro\n- one\n- [ ] |x\n  - nested\n\n- three\n"),
            (list, "dal", "Intro\n- one\n|\n- three\n"),
            ("- one\n  - nes|ted\n- two", "dal", "- one\n|- two"),
            ("- one\n  - nes|ted\n- two", "dil", "- one\n  -| \n- two"),
            ("1. fi|rst\n2) second", "dal", "|2) second"),
            ("1. first\n10) sec|ond", "cilx<Esc>", "1. first\n10) |x"),
            ("* st|ar\n+ plus", "yiljp", "* star\n+ psta|rlus"),
            ("no l|ist here", "dil", "no l|ist here"),
            ("no l|ist here", "dal", "no l|ist here"),
            ("-no|t one", "dal", "-no|t one"),
            ("|", "dil", "|"),
        ])
    }

    @Test func headingSection() {
        let note = "# A\n\nfirst\n\n## B\nse|cond\n\n### C\nthird\n\n## D\nlast"
        check([
            (note, "dah", "# A\n\nfirst\n\n|## D\nlast"),
            (note, "dih", "# A\n\nfirst\n\n## B\n|\n## D\nlast"),
            ("# A\nte|xt\n```\n# not a heading\n```\n# B", "dah", "|# B"),
            ("```\n# no|t a heading\n```", "dah", "```\n# no|t a heading\n```"),
            ("# A|\n# B", "dih", "# |A\n# B"),
            ("bef|ore\n# A", "dah", "bef|ore\n# A"),
            ("# A\nx\n# B\nla|st", "dah", "# A\n|x"),
        ])
    }

    @Test func selected() {
        var editor = VimEditor(list)
        editor.press("vil")
        #expect(editor.text.substring(with: editor.selection) == "two words\n  goes on")
        editor.press("<Esc>vah")
        #expect(editor.engine.mode == .visual)
        editor = VimEditor("# A\nx|\n\n# B")
        editor.press("vih")
        #expect(editor.engine.mode == .visualLine)
        #expect(editor.text.substring(with: editor.selection) == "x\n")
    }
}

/// What the review of the first version found, in its order.
@Suite struct VimReviewTests {
    @Test func indentOnTheLastEmptyLine() {
        check([("a\n|", ">>", "a\n|"), ("a\n|", "<lt><lt>", "a\n|"), ("a\n|", "V>", "a\n|")])
    }

    @Test func hugeCounts() {
        let start = processorSeconds()
        check([
            ("ab|cd", "99999999999999999999x", "a|b"), ("a|b\nc", "99999999>>", "  |ab\n  c"),
            ("|abc", "x9999999999999p", "|bc"), ("|abc", "9999999999999ix<Esc>", "|xabc"), ("a|bc", "99999999999999J", "|abc"),
            ("a|b\nc", "99999999999999j", "ab\n|c"), ("|ab", "yl99999999@q", "|ab"),
        ])
        // A macro that calls itself, and grows the note.
        var editor = VimEditor("|x")
        editor.press("qqyyP@qq@q")
        #expect(editor.problem == nil)
        #expect(processorSeconds() - start < 30)
    }

    @Test func joinOnTheLastLine() {
        var editor = VimEditor("a\n|")
        editor.press("J")
        #expect(editor.marked == "a\n|" && editor.effect.action == .rejected && editor.effect.edit == nil)
    }

    @Test func backwardSelection() { check([("one two t|hree", "vbd", "one two |ree")]) }

    @Test func dotRepeatsTheChange() {
        check([
            ("|one two three", "dw.x.", "|ree"), ("|one two three", "cwx<Esc>w.w.", "x x |x"), ("|abcdef", "3xu.", "|def"),
            ("|a\nb", "A日本<Esc>j.", "a日本\nb日|本"), ("on|e two", "ciw“q”<Esc>w.", "“q” “q|”"),
        ])
    }

    @Test func eachChangeIsItsOwnStep() {
        check([("|abc", "ix<Esc>.iy<Esc>u", "|xxabc"), ("|abc", "ix<Esc>.iy<Esc>3u", "|abc"), ("|abc", "xxx2u", "|bc"), ("|abc", "xxx3u2<C-r>", "|c")])
    }

    @Test func countsOnInserts() {
        check([
            ("|a", "5ix<Esc>", "xxxx|xa"), ("|ab", "3ax<Esc>", "axx|xb"), ("|a\nb", "2ox<Esc>", "a\nx\n|x\nb"), ("  a|b", "3Ix<Esc>", "  xx|xab"),
            ("|ab", "3Ax<Esc>", "abxx|x"), ("|abcdefgh", "3Rxy<Esc>", "xyxyx|ygh"), ("|a", "2Ox<Esc>", "x\n|x\na"),
        ])
    }

    @Test func countsOnLinesAndDot() {
        check([("|a\nb\nc", "2>>", "  |a\n  b\nc"), ("|abcdefgh", "2x2.", "|efgh"), ("|abcdefgh", "2x3.", "|fgh"), ("|abcdefgh", "3x.", "|gh")])
    }

    @Test func operatorRanges() {
        check([
            ("axb|c", "dFx", "a|c"), ("one two th|ree", "d?two<CR>", "one |ree"), ("a|bcd", "majjma$d`a", "a|d"),
            ("a |b\nc\n\nd", "d}", "a| \n\nd"), ("a\n\nb\n|c", "d{", "a\n|c"), ("on|e\ntwo", "d/two<CR>", "o|n\ntwo"),
            ("one |two\n  three", "d2w", "one| "), ("a|  b", "cwx<Esc>", "a|xb"), ("|one two", "cwx<Esc>", "|x two"), ("|one\ntwo", "dw", "|\ntwo"),
        ])
    }

    @Test func visualCommands() {
        check([
            ("|one two", "ywwviwp", "one one| "), ("|one two", "ywwviwP", "one one| "), ("a\n|b\nc", "yyVjp", "a\n|b"),
            ("a|bcd", "vlrx", "a|xxd"), ("a|bcd", "vlsx<Esc>", "a|xd"), ("a|b\nc", "vSx<Esc>", "|x\nc"), ("a|b\nc", "vCx<Esc>", "|x\nc"),
            ("a|b\nc", "vD", "|c"), ("a|b\nc", "vX", "|c"), ("|a\nb\nc", "VjJ", "a| b\nc"),
            ("a|bcd", "vlA-<Esc>", "abc|-d"), ("|a b c d", "vawawd", "|c d"),
        ])
        var editor = VimEditor("a|b\nc")
        editor.press("vY")
        #expect(editor.engine.register("0") == VimRegister(text: "ab\n", linewise: true))
    }

    @Test func deletingTheLastLine() { check([("a\nb|b", "dd", "|a"), ("a\nb\n|c", "dk", "|a"), ("|a", "dd", "|"), ("a\n|", "dd", "|a")]) }

    @Test func objects() {
        check([
            ("f(a|)", "di(", "f(|)"), ("f[a|]", "di[", "f[|]"), ("no t|ag", "dit", "no t|ag"), ("<b>a|b</b>", "dit", "<b>|</b>"),
            ("One. Tw|o.", "das", "One|."), ("a\n\nb|c\n", "dap", "a\n|"), ("a\n\nb|c", "dap", "|a"),
        ])
    }

    @Test func macroStopsAtTheFirstFailure() {
        check([("|axbxc", "qqfxrzq5@q", "azb|zc"), ("|a\nb\nc", "qqA-<Esc>jq9@q", "a-\nb-\nc|-"), ("|one two three four", "qqdwq@q.", "|four")])
    }

    @Test func motions() {
        check([
            ("one two| three", "ge", "one tw|o three"), ("one t|wo", "ge", "on|e two"), ("|abc\na\nabcd", "$jj", "abc\na\nabc|d"), ("ab ab |ab", "?ab<CR>", "ab |ab ab"),
            ("|ab ab x", "?ab<CR>", "ab |ab x"), ("|t t t t", "2/t<CR>", "t t |t t"),
        ])
    }

    @Test func cursorAfterLinewiseCommands() {
        check([("  a|b\nc", "yy", "  a|b\nc"), ("a|B", "guu", "|ab"), ("a|b", "gUU", "|AB"), ("a|b\n  c", "dd", "  |c")])
    }

    @Test func registerInInsertMode() {
        check([("|one two", "yiwA <C-r>\"<Esc>", "one two on|e"), ("|one", "yiwo<C-r>0<C-r>0<Esc>", "one\noneon|e")])
        var editor = VimEditor("|one")
        editor.press("yiwi<C-r>")
        #expect(editor.engine.pendingKeys == "^R" && editor.effect.action == .pending)
        #expect(editor.text == "one")
    }

    /// Ctrl-u takes what was typed, and not the line it was typed on.
    @Test func erasingWhileTyping() {
        check([
            ("one\ntwo thr|ee", "ix<C-u><Esc>", "one\ntwo th|ree"), ("one\ntw|o", "o<BS>x<C-u><Esc>", "one\ntw|o"),
            ("one\n|two", "i<BS>x<C-u><Esc>", "on|etwo"), ("one tw|o", "i<C-w><Esc>", "one| o"), ("one tw|o", "iab cd<C-w><Esc>", "one twab| o"),
            ("one tw|o", "iab<Left><C-u><Esc>", "one t|wbo"), ("one tw|o", "i<C-u><Esc>", "|o"),
        ])
    }

    @Test func windowsLineBreaks() {
        check([
            ("|one\r\ntwo", "A!<Esc>", "one|!\r\ntwo"), ("|one\r\ntwo", "ox<Esc>", "one\r\n|x\r\ntwo"), ("|one\r\ntwo", "J", "one| two"),
            ("|one\r\ntwo\r\n", "dd", "|two\r\n"), ("one\r\n|two", "yyP", "one\r\n|two\r\ntwo"), ("on|e\r\ntwo", "$x", "o|n\r\ntwo"),
            ("one\r\n|two", "Ox<Esc>", "one\r\n|x\r\ntwo"), ("|a\r\nb", "vjd", "|"),
        ])
        var editor = VimEditor("|one\r\ntwo")
        editor.press("yj")
        #expect(editor.engine.register("0")?.text == "one\ntwo\n")
    }
}

/// What the editor may rely on.
@Suite struct VimContractTests {
    @Test func oneStepPerCommandAndPerInsert() {
        var editor = VimEditor("|one two")
        editor.press("dw")
        #expect(editor.effect.undo?.begins == true && editor.effect.undo?.ends == true)
        editor.press("w")
        #expect(editor.effect.undo == nil)
        editor.press("i")
        #expect(editor.effect.undo?.begins == true && editor.effect.undo?.ends == false)
        editor.press("abc")
        #expect(editor.effect.undo == nil && editor.effect.action == .passThrough)
        editor.press("<Esc>")
        #expect(editor.effect.undo?.begins == false && editor.effect.undo?.ends == true)
        #expect(editor.undoCount == 2)
        editor.press("u")
        #expect(editor.text == "two")
        editor.press("3u")
        #expect(editor.effect.action == .undo(3) && editor.text == "one two")
        editor.press("2<C-r>")
        #expect(editor.effect.action == .redo(2))
    }

    @Test func aMacroIsOneEditAndOneStep() {
        var editor = VimEditor("|a\nb\nc\nd")
        editor.press("qqA-<Esc>jq")
        let count = editor.undoCount
        editor.press("2@q")
        #expect(editor.text == "a-\nb-\nc-\nd" && editor.undoCount == count + 1)
        editor.press("u")
        #expect(editor.text == "a-\nb\nc\nd")
    }

    @Test func undoBringsBackMarksAndTheCursor() {
        var editor = VimEditor("a\nb|b\nc")
        editor.press("majddk")
        #expect(editor.marked == "a\n|bb" || editor.marked == "|a\nbb")
        editor.press("ggjdd")
        #expect(editor.engine.mark("a", in: editor.text) == nil)
        editor.press("u")
        #expect(editor.engine.mark("a", in: editor.text) == 3)
    }

    @Test func aStepOfSomeoneElse() {
        var editor = VimEditor("one t|wo")
        editor.replace(NSRange(location: 0, length: 3), with: "three")
        editor.undo()
        #expect(editor.text == "one two" && editor.selection.location == 0 && editor.engine.mode == .normal)
    }

    @Test func outsideChangesMoveMarksAndTheSelection() {
        var editor = VimEditor("one\nt|wo\nthree")
        editor.press("mak")
        editor.replace(NSRange(location: 0, length: 0), with: "new\n", cursor: 0)
        editor.press("`a")
        #expect(editor.marked == "new\none\nt|wo\nthree")
        editor.replace(NSRange(location: 4, length: 4), with: "", cursor: 0)
        editor.press("`a")
        #expect(editor.marked == "new\nt|wo\nthree")
    }

    @Test func listContinuationRepeats() {
        var editor = VimEditor("- on|e\n- two")
        editor.press("A")
        // Return in a list: the editor adds the marker.
        editor.replace(NSRange(location: 5, length: 0), with: "\n- ")
        editor.press("x<Esc>j.")
        #expect(editor.text == "- one\n- x\n- two\n- x")
    }

    @Test func anInputMethodRepeats() {
        var editor = VimEditor("|\n")
        editor.press("i")
        editor.press(VimKeyEvent(character: "n"), isComposing: true)
        #expect(editor.effect == VimEffect(action: .passThrough, cursor: 0))
        for (length, text) in [(0, "n"), (1, "に"), (1, "にh"), (2, "にほ"), (2, "にほん"), (3, "日本")] {
            editor.replace(NSRange(location: 0, length: length), with: text)
        }
        editor.press(.escape, isComposing: true)
        #expect(editor.effect.action == .passThrough && editor.engine.mode == .insert)
        editor.press(.enter, isComposing: true)
        #expect(editor.effect.action == .passThrough && editor.text == "日本\n")
        editor.press("<Esc>j.")
        #expect(editor.text == "日本\n日本")
        editor.press("u")
        #expect(editor.text == "日本\n")
        editor.press("u")
        #expect(editor.text == "\n")
    }

    @Test func aClickForgetsPendingKeysAndTheColumn() {
        var editor = VimEditor("abc\na\nab|c")
        editor.press("2d")
        #expect(editor.engine.pendingKeys == "2d" && editor.effect.action == .pending)
        editor.click(1)
        #expect(editor.engine.pendingKeys.isEmpty && editor.engine.mode == .normal)
        editor.press("w")
        #expect(editor.text == "abc\na\nabc" && editor.marked == "abc\n|a\nabc")
        editor.press("k$")
        editor.click(0)
        editor.press("jj")
        #expect(editor.marked == "abc\na\n|abc")
        editor.click(3)
        #expect(editor.marked == "ab|c\na\nabc", "behind the last character is on it")
    }

    @Test func aDragSelects() {
        var editor = VimEditor("|one two three")
        editor.click(4, length: 3)
        #expect(editor.engine.mode == .visual)
        editor.press("l")
        #expect(editor.selection == NSRange(location: 4, length: 4))
        editor.press("ox")
        #expect(editor.marked == "one |three")
        editor.click(0, length: 3)
        editor.click(5)
        #expect(editor.engine.mode == .normal)
        // Without the call, the next key notices.
        editor.selection = NSRange(location: 0, length: 4)
        editor.press("d")
        #expect(editor.marked == "|three")
    }

    @Test func resetIsAlwaysSound() {
        for keys in ["2d", "v", "V", "i", "R", "qq", "\"", "/ab", ":w", "ix<C-r>", "ci\"", "f", "vi"] {
            var editor = VimEditor("one \"t|wo\" three")
            editor.press(keys)
            editor.reset()
            #expect(editor.engine.mode == .normal && editor.engine.pendingKeys.isEmpty, "\(keys)")
            #expect(editor.engine.prompt == nil && editor.engine.recordingRegister == nil, "\(keys)")
            let text = editor.text as String
            editor.selection = NSRange(location: 0, length: 0)
            editor.press("x")
            #expect(editor.text as String == String(text.dropFirst()) && editor.problem == nil, "\(keys)")
            editor.press("<Esc>")
            #expect(editor.effect.action == .escapeInNormalMode, "\(keys)")
        }
        var editor = VimEditor("|one")
        editor.press("ma")
        editor.reset(to: .insert, keepingMarks: false)
        #expect(editor.engine.mode == .insert && editor.engine.mark("a", in: editor.text) == nil)
        editor.reset(to: .visual)
        #expect(editor.engine.mode == .normal)
    }

    @Test func startsInInsertMode() {
        var editor = VimEditor("|", mode: .insert)
        editor.press("hello")
        #expect(editor.text == "hello")
        editor.press("<Esc>")
        #expect(editor.engine.mode == .normal && editor.marked == "hell|o" && editor.undoCount == 1)
        #expect(editor.effect.action == .handled)
    }

    @Test func aForgottenReportIsNoticed() {
        for keys in ["d", "2", "\"a", "v", "V", "/on", "ci", "f"] {
            var editor = VimEditor("one t|wo three")
            editor.mayMissReports = true
            editor.press(keys)
            // Someone changes the text and doesn't say so.
            editor.text.insert("new ", at: 0)
            editor.press("w")
            #expect(editor.effect.isOutOfStep && editor.effect.action == .rejected, "\(keys)")
            #expect(editor.text == "new one two three" && editor.engine.mode == .normal, "\(keys)")
            #expect(editor.engine.pendingKeys.isEmpty && editor.engine.prompt == nil, "\(keys)")
            editor.press("x")
            #expect(!editor.effect.isOutOfStep && editor.text.length == 16, "\(keys)")
        }
    }

    @Test func aForgottenReportWithNothingUnfinished() {
        var editor = VimEditor("|one two")
        editor.mayMissReports = true
        editor.press("x")
        editor.text.append(" three")
        editor.press("w")
        #expect(editor.effect.isOutOfStep && editor.marked == "ne |two three")
        editor.press("b")
        #expect(!editor.effect.isOutOfStep)
        // While typing, no key is lost.
        editor.press("ia")
        editor.text.append("!")
        editor.press("b")
        #expect(editor.effect.isOutOfStep && editor.effect.action == .passThrough && editor.text == "abne two three!")
        editor.press("<Esc>")
        #expect(!editor.effect.isOutOfStep && editor.engine.mode == .normal && editor.problem == nil)
    }

    @Test func forgottenUndoResetAndClick() {
        var engine = VimEngine()
        let start = NSRange(location: 0, length: 0)
        let edit = engine.handle(VimKeyEvent(character: "x"), in: "one", selection: start)
        #expect(edit.edit != nil && !edit.isOutOfStep)
        // Undone, without didUndo.
        #expect(engine.handle(VimKeyEvent(character: "l"), in: "one", selection: start).isOutOfStep)
        // Another note, without reset: noticed by a click too.
        engine.didSelect(start, in: "another")
        #expect(engine.handle(VimKeyEvent(character: "l"), in: "another", selection: start).isOutOfStep)
        #expect(!engine.handle(VimKeyEvent(character: "l"), in: "another", selection: start).isOutOfStep)
        engine.reset(keepingMarks: false)
        #expect(!engine.handle(VimKeyEvent(character: "l"), in: "the third", selection: start).isOutOfStep)
        // One change reported, the one before it not.
        engine.textDidChange(in: start, replacement: "b", text: "abthe third")
        #expect(engine.handle(VimKeyEvent(character: "l"), in: "abthe third", selection: start).isOutOfStep)
    }

    @Test func aRefusedEdit() {
        for keys in ["dw", "x", "p", "cwx", "vd", "3J", "yyp", "\"add", "rz", "o"] {
            var editor = VimEditor("one t|wo\nthree\nfour")
            editor.press("ylma")
            editor.refusesEdits = true
            editor.press(String(keys.prefix(keys == "cwx" ? 2 : 9)))
            #expect(editor.marked == "one t|wo\nthree\nfour", "\(keys)")
            #expect(editor.engine.mode == .normal && editor.engine.pendingKeys.isEmpty, "\(keys)")
            #expect(editor.engine.register("a") == nil, "\(keys)")
            #expect(editor.engine.mark("a", in: editor.text) == 5, "\(keys)")
            editor.refusesEdits = false
            editor.press("x")
            #expect(editor.marked == "one t|o\nthree\nfour" && editor.undoCount == 1 && editor.problem == nil, "\(keys)")
        }
        // Esc after `3i` types the rest; refused once, it still leaves.
        var editor = VimEditor("|one")
        editor.press("3iab")
        editor.refusesEdits = true
        editor.press("<Esc>")
        #expect(editor.engine.mode == .insert)
        editor.press("<Esc>")
        #expect(editor.engine.mode == .normal && editor.text == "abone" && editor.undoCount == 1)
    }

    @Test func anEndlessMacroIsStopped() {
        for (keys, runs) in [("qqA more<Esc>q99999999@q", 2), ("qq0v@qq@q", 1)] {
            var results: Set<String> = []
            for _ in 0..<runs {
                var editor = VimEditor("on|e two")
                let presses = VimEditor.keys(keys)
                for press in presses.dropLast() { editor.press(press) }
                let before = editor.text as String, steps = editor.undoCount
                editor.press(presses[presses.count - 1])
                #expect(editor.effect.action == .rejected && editor.effect.message != nil, "\(keys)")
                #expect(editor.engine.mode == .normal && editor.engine.pendingKeys.isEmpty && editor.problem == nil, "\(keys)")
                results.insert(editor.text as String)
                // One step takes all of it back.
                if editor.undoCount > steps { editor.press("u") }
                #expect(editor.text as String == before, "\(keys)")
            }
            #expect(results.count == 1, "the same place every time: \(keys)")
        }
        // One that runs into the end of the text stops by itself, as in Vim.
        var editor = VimEditor("|one two three four")
        editor.press("qqwx@qq0@q")
        #expect(editor.marked == "one o hree o|u")
        #expect(editor.effect.action == .rejected && editor.effect.message == nil)
    }

    /// Two thousand lines, thirty-four keys each, is work and not a mistake.
    @Test func aLongMacroFinishes() {
        var editor = VimEditor("|" + String(repeating: "one two\n", count: 2000))
        editor.keepsEffects = false
        editor.press("qq0cwnew text<Esc>wx.A, end<Esc>0f,r;jq")
        editor.press("1999@q")
        #expect(editor.effect.message == nil && editor.text.hasSuffix("new text o; end\n") && !editor.text.contains("one"))
    }

    @Test func onlyAnIdleEscapeMayClose() {
        for keys in ["i", "v", "V", "R", "2", "d", "\"a", "/x", "f", "q"] {
            var editor = VimEditor("o|ne")
            editor.press(keys)
            editor.press("<Esc>")
            #expect(editor.effect.action != .escapeInNormalMode && editor.engine.mode == .normal, "\(keys)")
            editor.press("<Esc>")
            #expect(editor.effect.action == .escapeInNormalMode && editor.effect.edit == nil, "\(keys)")
        }
    }

    @Test func commandShortcutsPass() {
        for keys in ["", "i", "v", "2d", "/a", "R"] {
            var editor = VimEditor("o|ne")
            editor.press(keys)
            let mode = editor.engine.mode, pending = editor.engine.pendingKeys, prompt = editor.engine.prompt
            for key in ["<D-c>", "<D-z>", "<D-a>"] {
                editor.press(key)
                #expect(editor.effect.action == .passThrough && editor.effect.edit == nil && editor.effect.undo == nil)
            }
            editor.press(VimKeyEvent(key: .escape, command: true))
            #expect(editor.effect.action == .passThrough)
            #expect(editor.engine.mode == mode && editor.engine.pendingKeys == pending && editor.engine.prompt == prompt)
        }
    }

    @Test func theClipboardIsAValue() {
        var editor = VimEditor("|one\ntwo")
        editor.press("ddyyxdw")
        #expect(editor.effects.allSatisfy { $0.clipboard == nil }, "only \"+ reaches the clipboard")
        editor = VimEditor("|one\ntwo")
        editor.press("\"+yy")
        #expect(editor.effect.clipboard == VimRegister(text: "one\n", linewise: true))
        // The editor hands back what it wrote: still whole lines.
        editor.engine.setClipboard("one\n")
        editor.press("j\"+p")
        #expect(editor.marked == "one\ntwo\n|one")
        editor.engine.setClipboard("X")
        editor.press("\"+P")
        #expect(editor.marked == "one\ntwo\n|Xone")
        #expect(editor.effect.clipboard == nil)
        editor.press("\"*yl")
        #expect(editor.effect.clipboard == VimRegister(text: "X"))
        editor.engine.setClipboard("")
        editor.press("\"+p")
        #expect(editor.effect.action == .rejected && editor.text == "one\ntwo\nXone")
        editor.engine.setClipboard("a\r\nb\r\n")
        editor.press("gg\"+P")
        #expect(editor.marked == "|a\nb\none\ntwo\nXone")
    }

    @Test func theBottomLine() {
        var editor = VimEditor("|one two")
        editor.press("\"a2")
        #expect(editor.engine.pendingKeys == "\"a2")
        editor.press("<Esc>/tw")
        #expect(editor.engine.prompt == VimPrompt(mark: "/", text: "tw") && editor.engine.pendingKeys.isEmpty)
        editor.press("<BS>")
        #expect(editor.engine.prompt?.text == "t")
        editor.press("<CR>")
        #expect(editor.engine.prompt == nil && editor.marked == "one |two")
        editor.press("qa")
        #expect(editor.engine.recordingRegister == "a")
        editor.press("q")
        #expect(editor.engine.recordingRegister == nil)
    }

    @Test func unsupportedCommandsAreReadWhole() {
        for keys in [":wq<CR>", ":%d<CR>", "!!sort<CR>", "gqip", "=ap", "zz", "ZZ", "<C-w>x", "g?w", "]x", "[x", "gwj", "vgqj<Esc>", "v=<Esc>", "U"] {
            var editor = VimEditor("one t|wo\nthree")
            editor.press(keys)
            #expect(editor.text == "one two\nthree" && editor.engine.pendingKeys.isEmpty && editor.engine.prompt == nil, "\(keys)")
            #expect(editor.undoCount == 0, "\(keys)")
        }
    }

    @Test func aCharacterIsNeverSplit() {
        for character in ["👨‍👩‍👧", "🇫🇷", "👍🏽", "e\u{301}", "한", "1️⃣", "🏴‍☠️"] {
            check([
                ("a|\(character)b", "x", "a|b"), ("|a\(character)b", "lX", "|\(character)b"), ("|a\(character)b", "llrz", "a\(character)|z"),
                ("a|\(character)b", "rz", "a|zb"), ("|a\(character)b", "lix<Esc>", "a|x\(character)b"), ("|a\(character)b", "f\(character)x", "a|b"),
                ("|\(character)\(character)", "vld", "|"), ("|ab", "r\(character)", "|\(character)b"),
            ])
        }
    }

    @Test func rejectedKeysChangeNothing() {
        for keys in ["fz", "dfz", "di(", "\"zp", "@z", "n", ";", ".", "'z", "99k", "J", "u"] {
            var editor = VimEditor("o|ne")
            editor.press(keys)
            #expect(editor.marked == "o|ne" && editor.effect.edit == nil && editor.engine.mode == .normal, "\(keys)")
        }
    }

    @Test func differsFromVimOnPurpose() {
        check([
            ("|One", "gu0", "|One"), ("a|bc", "vr<CR>", "|a\nc"), ("|a/b", "/a/b<CR>", "|a/b"), ("x| a.b", "/.b<CR>", "x a|.b"),
            ("|a\nab", "ab<BS>c<Esc>j.", "ac\nab|c"),
        ])
    }

    @Test func scrolling() {
        var editor = VimEditor("|" + (1...40).map { "line \($0)" }.joined(separator: "\n"))
        editor.visible = NSRange(location: 0, length: 69)
        editor.press("<C-d>")
        #expect(editor.effect.scroll == .lines(5) && editor.text.substring(from: editor.cursor).hasPrefix("line 6\n"))
        editor.press("<C-u>")
        #expect(editor.effect.scroll == .lines(-5) && editor.cursor == 0)
        editor.press("L")
        #expect(editor.text.substring(from: editor.cursor).hasPrefix("line 10\n"))
        editor.press("M")
        #expect(editor.text.substring(from: editor.cursor).hasPrefix("line 5\n"))
        editor.press("/line 30<CR>")
        #expect(editor.effect.scroll == .revealCursor)
    }

    /// A range the text view reports may be stale; nothing may trap.
    @Test func staleSelections() {
        for location in [-5, 3, 99, NSNotFound] {
            var engine = VimEngine()
            for key in VimEditor.keys("xdwvd.ix<Esc>GggV>") {
                let effect = engine.handle(key, in: "ab", selection: NSRange(location: location, length: 7), visible: NSRange(location: 50, length: 9))
                if let edit = effect.edit { #expect(edit.range.location >= 0 && NSMaxRange(edit.range) <= 2) }
            }
        }
    }

    @Test func aLargeNoteStaysFast() {
        let line = "Zoë met José 👍 at the café, said: \"naïve?\" and left.\n"
        let note = NSMutableString(string: String(repeating: line, count: 1_000_000 / line.utf16.count))
        var engine = VimEngine()
        var selection = NSRange(location: note.length / 2, length: 0)
        let start = processorSeconds()
        for key in VimEditor.keys("G<C-u>}gg<C-d>jk$/zzzz<CR>*#G") {
            selection = engine.handle(key, in: note, selection: selection).selection ?? selection
        }
        // Far above what it takes, as this is a debug build. The
        // first engine took minutes. `VimFuzz.swift speed` measures.
        #expect(processorSeconds() - start < 20)
    }
}
