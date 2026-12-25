// Compares VimEngine with the real Vim, key by key. Not part of `swift test`:
// without VIM_FUZZ this file is empty. From the repository's root:
//
//     swiftc -O -swift-version 6 -parse-as-library -D VIM_FUZZ \
//         Sources/ContextDomain/Vim/*.swift Tests/ContextDomainTests/Vim/Vim{Harness,Fuzz}.swift -o /tmp/vimfuzz
//     /tmp/vimfuzz compare 1 20000 10000     # seed, single commands, sequences
//     /tmp/vimfuzz engine 1 200000           # seed, keys; no Vim needed
//     /tmp/vimfuzz speed
//     /tmp/vimfuzz cases > Tests/ContextDomainTests/Vim/VimGeneratedCases.swift
//     /tmp/vimfuzz try 'one |two' 'dw' '.'
//
// The real Vim can write to the Mac clipboard. It is started without any
// configuration, with 'clipboard' empty, and inside a sandbox that keeps it
// from reaching the pasteboard at all. No generator sends `"+`, `"*`, `:` or
// `!`, and the pasteboard's change count (never its contents) is checked
// before and after.
#if VIM_FUZZ
import AppKit
import Foundation

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct FuzzCase {
    var text: String
    var cursor: Int
    /// Complete commands. After each, text and cursor are compared.
    var commands: [String]
    /// Lines in Vim's window; 0 when the whole text fits.
    var window = 0

    var marked: String { (text as NSString).replacingCharacters(in: NSRange(location: cursor, length: 0), with: "|") }
}

/// Where Vim, or the engine, stands after a command.
struct FuzzState: Equatable {
    var text: String
    var cursor: Int
    var mode: String
    var register: String
    var visible: NSRange

    static func == (a: FuzzState, b: FuzzState) -> Bool {
        a.text == b.text && a.cursor == b.cursor && a.mode == b.mode && a.register == b.register
    }

    var visibleLines: Int { (text as NSString).substring(with: visible).components(separatedBy: "\n").count }

    var marked: String {
        let copy = NSMutableString(string: text)
        copy.insert("|", at: min(cursor, copy.length))
        return copy as String
    }
}

// MARK: - The real Vim

enum RealVim {
    /// Stand-ins for keys that JSON can't carry as Vim spells them.
    private static let special: [(VimKeyEvent.Key, String, String)] = [
        (.backspace, "\u{E001}", "\\<BS>"), (.deleteForward, "\u{E002}", "\\<Del>"),
        (.leftArrow, "\u{E003}", "\\<Left>"), (.rightArrow, "\u{E004}", "\\<Right>"),
        (.upArrow, "\u{E005}", "\\<Up>"), (.downArrow, "\u{E006}", "\\<Down>"),
        (.home, "\u{E007}", "\\<Home>"), (.end, "\u{E008}", "\\<End>"),
    ]

    private static func spelled(_ command: String) -> String {
        VimEditor.keys(command).map { key in special.first { $0.0 == key.key }?.1 ?? key.macroText }.joined()
    }

    private static let script = #"""
    set nocompatible encoding=utf-8 clipboard= backspace=indent,eol,start
    set shiftwidth=2 tabstop=4 noautoindent nojoinspaces startofline
    set nomore belloff=all noswapfile nofsync noshowcmd noshowmode shortmess=aoOstTWIcFS cmdheight=5 nowrap
    set timeoutlen=0 ttimeoutlen=0
    exe 'set lines=' . g:height
    let s:special = {SPECIAL}
    func! s:State()
      let m = mode()
      let r = getreg('"') . "\x01" . getregtype('"')
      return [join(getline(1, '$'), "\n"), line('.'), col('.'), m, r, line('w0'), line('w$')]
    endfunc
    func! s:Keys(k)
      let k = a:k
      for [from, to] in items(s:special)
        let k = join(split(k, from, 1), to)
      endfor
      return k
    endfunc
    func! s:Run(case)
      enew!
      setlocal bufhidden=wipe buftype=nofile
      " Only `>` uses it here. For Ctrl-r in insert mode, tabs stay tabs.
      let &l:expandtab = a:case.expandtab
      if g:window | exe 'resize ' . g:window | endif
      for r in split('abcdefghijklmnopqrstuvwxyz0123456789-', '\zs')
        call setreg(r, [])
      endfor
      let @/ = ''
      call setcharsearch({'char': ''})
      call setline(1, 'zz')
      call cursor(1, 1)
      call feedkeys('x', 'xt')
      let ul = &undolevels
      set undolevels=-1
      call setline(1, a:case.lines)
      let &undolevels = ul
      call setpos("''", [0, 1, 1, 0])
      call cursor(a:case.line, a:case.col)
      set scroll=0
      if g:window | redraw | endif
      let states = [s:State()]
      let v:errors = []
      for k in a:case.keys
        " Inside this, Vim doesn't pause for a second after an error message.
        let s:keys = s:Keys(k)
        silent call assert_fails("call feedkeys(s:keys, 'xt')")
        redraw
        call add(states, s:State())
      endfor
      if mode() =~# "[vV]" | exe "normal! \<Esc>" | endif
      call writefile([json_encode(states)], g:output, 'aS')
    endfunc
    for s:line in readfile(g:input)
      call s:Run(json_decode(s:line))
    endfor
    qa!
    """#

    static func run(_ cases: [FuzzCase]) -> [[FuzzState]] {
        // Cases that need a small window go in a run of their own.
        var results = [[FuzzState]](repeating: [], count: cases.count)
        for window in Set(cases.map(\.window)).sorted() {
            let indices = cases.indices.filter { cases[$0].window == window }
            for chunk in stride(from: 0, to: indices.count, by: 2000) {
                let part = Array(indices[chunk..<min(chunk + 2000, indices.count)])
                for (index, states) in zip(part, answers(part.map { cases[$0] }, window: window)) { results[index] = states }
            }
        }
        return results
    }

    /// A case that Vim itself hangs or crashes on gets no answer, and the
    /// next Vim goes on after it.
    private static func answers(_ cases: [FuzzCase], window: Int) -> [[FuzzState]] {
        var states: [[FuzzState]] = []
        while states.count < cases.count {
            states += run(Array(cases[states.count...]), window: window)
            if states.count < cases.count { states.append([]) }
        }
        return states
    }

    private static func run(_ cases: [FuzzCase], window: Int) -> [[FuzzState]] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vimfuzz-\(UUID().uuidString)")
        let input = folder.appendingPathComponent("in"), output = folder.appendingPathComponent("out")
        let source = folder.appendingPathComponent("run.vim"), profile = folder.appendingPathComponent("no-pasteboard.sb")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try #"(version 1)(allow default)(deny mach-lookup (global-name-regex #"^com\.apple\.pasteboard"))"#
                .write(to: profile, atomically: true, encoding: .utf8)
            let table = special.map { "'\($0.1)': \"\($0.2)\"" }.joined(separator: ", ")
            try script.replacingOccurrences(of: "SPECIAL", with: table).write(to: source, atomically: true, encoding: .utf8)
            let lines = try cases.map { one -> String in
                let text = one.text as NSString
                let before = text.substring(to: one.cursor)
                let line = before.components(separatedBy: "\n").count
                let column = (before.components(separatedBy: "\n").last ?? "").utf8.count + 1
                let object: [String: Any] = [
                    "lines": one.text.components(separatedBy: "\n"), "line": line, "col": column, "keys": one.commands.map(spelled),
                    "expandtab": one.commands.contains { command in
                        VimEditor.keys(command).contains { $0.key == .character("<") || $0.key == .character(">") }
                    } ? 1 : 0,
                ]
                return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
            }
            try lines.joined(separator: "\n").write(to: input, atomically: true, encoding: .utf8)
        } catch { fatalError("can't write the cases: \(error)") }

        let vim = Process()
        vim.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        vim.arguments = ["-f", profile.path, "/usr/bin/vim", "--clean", "-N", "-u", "NONE", "-i", "NONE", "-n", "--not-a-term", "-T", "dumb",
                         "--cmd", "set clipboard=", "--cmd", "let g:window=\(window)", "--cmd", "let g:height=60",
                         "--cmd", "let g:input='\(input.path)'", "--cmd", "let g:output='\(output.path)'", "-S", source.path]
        vim.environment = ["TERM": "dumb", "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin", "HOME": folder.path]
        vim.standardInput = FileHandle.nullDevice
        vim.standardOutput = FileHandle.nullDevice
        vim.standardError = FileHandle.nullDevice
        do { try vim.run() } catch { fatalError("can't start Vim: \(error)") }
        // Ten seconds without an answer is a hang.
        var progress = Date(), written = 0
        while vim.isRunning, Date().timeIntervalSince(progress) < 10 {
            usleep(20_000)
            let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int) ?? 0
            if size != written { (written, progress) = (size, Date()) }
        }
        if vim.isRunning { kill(vim.processIdentifier, SIGKILL) }
        guard let result = try? String(contentsOf: output, encoding: .utf8) else { return [] }
        return result.split(separator: "\n").map { line in
            guard let states = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [[Any]] else { return [] }
            return states.map(state)
        }
    }

    private static func state(_ raw: [Any]) -> FuzzState {
        guard let text = raw[0] as? String, let line = raw[1] as? Int, let column = raw[2] as? Int, let mode = raw[3] as? String,
              let register = raw[4] as? String, let top = raw[5] as? Int, let bottom = raw[6] as? Int else { fatalError("odd state \(raw)") }
        var starts = [0]
        for (index, unit) in text.utf16.enumerated() where unit == 10 { starts.append(index + 1) }
        let start = starts[line - 1]
        let own = text.components(separatedBy: "\n")[line - 1]
        let prefix = String(decoding: Array(own.utf8.prefix(column - 1)), as: UTF8.self)
        let end = bottom < starts.count ? starts[bottom] - 1 : text.utf16.count
        let first = starts[max(top, 1) - 1]
        return FuzzState(text: text, cursor: start + prefix.utf16.count, mode: mode, register: register,
                         visible: NSRange(first..<max(end, first)))
    }
}

// MARK: - The engine

extension VimEditor {
    /// As Vim starts each case: one `x` was done somewhere else.
    static func fresh(_ one: FuzzCase) -> VimEditor {
        var editor = VimEditor(text: "zz", cursor: 0)
        editor.press("x")
        editor.engine.reset(keepingMarks: false)
        var next = VimEditor(text: one.text, cursor: one.cursor)
        next.engine = editor.engine
        next.keepsEffects = false
        next.keepsEmptySteps = true
        return next
    }

    var state: FuzzState {
        let mode: String
        switch engine.mode {
        case .normal: mode = "n"
        case .insert: mode = "i"
        case .replace: mode = "R"
        case .visual: mode = "v"
        case .visualLine: mode = "V"
        }
        let register = engine.register("\"")
        return FuzzState(text: text as String, cursor: cursor, mode: mode,
                         register: register.map { $0.text + "\u{1}" + ($0.linewise ? "V" : "v") } ?? "\u{1}", visible: NSRange())
    }
}

// MARK: - Cases

struct CaseMaker {
    var random: SeededGenerator

    mutating func pick<T>(_ items: [T]) -> T { items[Int.random(in: 0..<items.count, using: &random)] }
    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }

    static let words = [
        "one", "two", "three", "a", "b", "x", "foo_bar", "Hello", "WORLD", "42", "don't", "e\u{301}te\u{301}", "café", "naïve",
        "日本", "かな", "😀", "👍", "❤️", "z.z", "a-b", "...", "--", "!?", "(", ")", "[x]", "(a b)", "{ c }", "<d>", "f(a, b)", "[1, [2]]",
        "\"q r\"", "'s'", "`t u`", "\"", "'", "\\", "\\\"", "<b>", "</b>", "<p>hi</p>", "<i>x y</i>", "End.", "Stop!", "Why?", "so.)", "tx", "t",
    ]

    mutating func line() -> String {
        if chance(14) { return "" }
        if chance(4) { return pick([" ", "  ", "\t"]) }
        var line = chance(25) ? pick(["  ", "    ", "\t", " ", "- ", "  - ", "\t\t"]) : ""
        for index in 0..<Int.random(in: 1...6, using: &random) {
            if index > 0 { line += chance(80) ? " " : pick(["", "  ", "\t"]) }
            line += pick(Self.words)
        }
        return line + (chance(12) ? pick([" ", "  "]) : "")
    }

    mutating func text(lines: ClosedRange<Int> = 1...7) -> (String, Int) {
        let lines = (0..<Int.random(in: lines, using: &random)).map { _ in line() }
        let text = lines.joined(separator: "\n") + (chance(40) ? "\n" : "")
        // Any character of any line, or an empty line.
        var places: [Int] = []
        var at = 0
        for line in text.components(separatedBy: "\n") {
            var offset = at
            if line.isEmpty { places.append(at) }
            for character in line {
                places.append(offset)
                offset += String(character).utf16.count
            }
            at = offset + 1
        }
        return (text, pick(places))
    }

    mutating func count(_ percent: Int = 30) -> String { chance(percent) ? pick(["1", "2", "2", "3", "4", "5", "10", "99"]) : "" }
    mutating func register() -> String { chance(12) ? "\"" + pick(["a", "b", "A", "B", "1", "2", "-", "_", "0", "\""]) : "" }

    mutating func target() -> String { pick(["a", "b", "o", "t", " ", "(", ")", "\"", ".", "e", "é", "日", "😀", "x"]) }

    mutating func motion() -> String {
        switch Int.random(in: 0..<12, using: &random) {
        case 0...1: return pick(["h", "j", "k", "l", " ", "<BS>", "+", "-", "_", "<CR>"])
        case 2...4: return pick(["w", "b", "e", "ge", "W", "B", "E", "gE"])
        case 5: return pick(["0", "^", "$", "g_", "|", "gg", "G"])
        case 6...7: return pick(["f", "F", "t", "T"]) + target()
        case 8: return pick(["{", "}", "(", ")", "%", "%", "H", "M", "L"])
        case 9: return pick(["/", "?"]) + pick(["t", "o", "one", "two", "b", "(", "é", "日", "a b", "zq", "x"]) + "<CR>"
        case 10: return pick(["*", "#", "n", "N", ";", ","])
        default: return pick(["`a", "'a", "``", "''"])
        }
    }

    mutating func object() -> String {
        pick(["i", "a"]) + pick(["w", "w", "W", "s", "s", "p", "p", "\"", "\"", "'", "`", "(", ")", "b", "[", "]", "{", "}", "B", "<lt>", ">", "t", "t"])
    }

    mutating func typed() -> String {
        if chance(6) { return "" }
        var typed = pick(["x", "ab", "new ", "é", "日本", "😀", "a b", "(", "q.", "Z", "one<CR>two", "<CR>", "ab<BS>", "<BS>", "<BS>x", "a<BS><BS>c"])
        if chance(5) { typed += pick(["<C-w>", "<C-u>", "<C-r>a", "<C-r>\"", "<Del>"]) }
        return typed
    }

    mutating func reach() -> String { chance(55) ? count(25) + motion() : count(15) + object() }

    /// One complete command from normal mode.
    mutating func command() -> String {
        switch Int.random(in: 0..<20, using: &random) {
        case 0...2: return count(35) + motion()
        case 3...6:
            return register() + count(20) + pick(["d", "d", "d", "y", "gu", "gU", "g~", ">", "<lt>"]) + (chance(4) ? pick(["v", "V"]) : "") + reach()
        case 7...8: return register() + count(20) + "c" + reach() + typed() + "<Esc>"
        case 9: return register() + count(35) + pick(["dd", "yy", ">>", "<lt><lt>", "guu", "gUU", "g~~", "dd", "Y"])
        case 10: return register() + count(30) + pick(["cc", "S", "C", "s"]) + typed() + "<Esc>"
        case 11...12: return register() + count(35) + pick(["x", "X", "D", "x"])
        case 13: return count(35) + pick(["J", "gJ", "~", "J"])
        case 14: return count(30) + "r" + pick(["z", "é", "😀", "<CR>", " "])
        case 15...16: return count(30) + pick(["i", "a", "I", "A", "o", "O", "R", "gI"]) + typed() + "<Esc>"
        case 17: return register() + count(30) + pick(["p", "P", "p", "P", "gp", "gP"])
        default: return visual()
        }
    }

    mutating func visual() -> String {
        var keys = count(4) + pick(["v", "v", "V"])
        for _ in 0..<Int.random(in: 0...3, using: &random) {
            // Vim on the Mac maps Backspace in visual mode; as a mapping it
            // behaves oddly in the middle, so it comes last.
            keys += chance(65) ? count(20) + motion().replacingOccurrences(of: "<BS>", with: "h") : chance(80) ? count(10) + object() : pick(["o", "v", "V", "O"])
        }
        var end = pick(["d", "x", "y", "c", "s", "S", "C", "R", "D", "X", "Y", "J", "gJ", "p", "P", "~", "u", "U", "g~", "gu", "gU", ">", "<lt>", "r", "I", "A", "<Esc>", "", "<BS>"])
        if end == "<BS>", keys.contains(where: { "fFtT".contains($0) }) { end = "x" }
        // A command that stops halfway tells nothing.
        // And `3I` in visual mode types keys from an earlier command in Vim
        // when nothing is typed.
        keys += (end.isEmpty || end == "<BS>" ? "" : register() + (chance(12) && end != "I" && end != "A" ? pick(["2", "3"]) : "")) + end
        if end == "U" { keys = keys.replacingOccurrences(of: "U", with: "gU") }
        // If the first `v` was undone, `r`, `c` and the like are still whole commands.
        if end == "r" { keys += pick(["z", "日"]) }
        if ["c", "s", "S", "C", "R", "I", "A"].contains(end) { keys += typed() + "<Esc>" }
        return keys
    }

    mutating func single() -> FuzzCase {
        let (text, cursor) = self.text()
        return FuzzCase(text: text, cursor: cursor, commands: [command()])
    }

    mutating func scrolling() -> FuzzCase {
        let (text, cursor) = self.text(lines: 30...60)
        let commands = (0..<Int.random(in: 1...4, using: &random)).map { _ in
            count(25) + pick(["<C-d>", "<C-u>", "<C-d>", "H", "M", "L", "dH", "yL", "j", "gg", "G"])
        }
        return FuzzCase(text: text, cursor: cursor, commands: commands, window: 20)
    }

    mutating func sequence() -> FuzzCase {
        let (text, cursor) = self.text()
        var commands: [String] = []
        var hasMacro = false
        for _ in 0..<Int.random(in: 2...8, using: &random) {
            switch Int.random(in: 0..<20, using: &random) {
            case 0...10: commands.append(command())
            case 11...13: commands.append(count(20) + ".")
            case 14...15: commands.append(count(20) + "u")
            case 16: commands.append(count(10) + "<C-r>")
            case 17: commands.append("m" + pick(["a", "a", "b"]))
            case 18:
                if hasMacro, chance(60) {
                    commands.append(count(35) + pick(["@q", "@@", "@q"]))
                } else {
                    commands.append("qq" + (0..<Int.random(in: 1...3, using: &random)).map { _ in macroStep() }.joined() + "q")
                    commands.append(count(35) + "@q")
                    hasMacro = true
                }
            default: commands.append(pick(["gv", "gvd", "gv", "`a", "'a", ";", ",", "n", "N", "gix<Esc>"]))
            }
        }
        // Should the mode still be visual, the second U of `gUU` is Vim's
        // command to restore a line, which the engine doesn't have.
        commands = commands.map { $0.replacingOccurrences(of: "gUU", with: "gUgU") }
        return FuzzCase(text: text, cursor: cursor, commands: commands)
    }

    /// No `q` in it, which would end the recording.
    private mutating func macroStep() -> String {
        while true {
            let step = command()
            if !step.contains("q") { return step }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Running

@main
enum VimFuzz {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = Array(CommandLine.arguments.dropFirst())
        func number(_ index: Int, _ fallback: Int) -> Int { index < arguments.count ? Int(arguments[index]) ?? fallback : fallback }
        switch arguments.first {
        case "compare": compare(seed: number(1, 1), singles: number(2, 20000), sequences: number(3, 10000), shown: number(4, 40))
        case "engine": engine(seed: number(1, 1), keys: number(2, 200_000))
        case "speed": speed()
        case "try": attempt(arguments[1], Array(arguments[2...]))
        default: print("compare | engine | speed | cases | try")
        }
    }

    static func attempt(_ marked: String, _ commands: [String]) {
        let parts = marked.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t").components(separatedBy: "|")
        let one = FuzzCase(text: parts.joined(), cursor: parts[0].utf16.count, commands: commands)
        report(one, RealVim.run([one])[0], full: true)
    }

    struct Difference {
        var kind: String
        var detail: String
        /// Why the two may differ here, if that can be seen.
        var reason: String?
    }

    /// The first command after which the two differ.
    @discardableResult
    static func report(_ one: FuzzCase, _ vim: [FuzzState], full: Bool = false) -> Difference? {
        var editor = VimEditor.fresh(one)
        for (index, command) in one.commands.enumerated() {
            guard index + 1 < vim.count else {
                return Difference(kind: "no answer", detail: "\(one.marked.debugDescription) \(one.commands.joined(separator: " ⏎ "))")
            }
            let before = editor.marked
            editor.visible = vim[index].visible
            editor.press(command)
            // Out of keys in the middle of something, Vim's script input
            // ends as if Esc was typed.
            if editor.engine.mode.isTyping || editor.effect.action == .pending { editor.press("<Esc>") }
            // How far a page is depends on the window's height, which a
            // short text doesn't tell.
            if editor.scrolledLines, one.window == 0 { return nil }
            let mine = editor.state, theirs = vim[index + 1]
            if full {
                print("\(command)\n  vim    \(theirs.marked.debugDescription) \(theirs.mode) \(theirs.register.debugDescription)")
                print("  engine \(mine.marked.debugDescription) \(mine.mode) \(mine.register.debugDescription)")
            }
            if let problem = editor.problem { return Difference(kind: "problem", detail: "\(before.debugDescription) \(command): \(problem)") }
            if mine == theirs { continue }
            let kind = mine.text != theirs.text ? "text" : mine.cursor != theirs.cursor ? "cursor" : mine.mode != theirs.mode ? "mode" : "register"
            let shown = kind == "register"
                ? "vim \(theirs.register.debugDescription) engine \(mine.register.debugDescription)"
                : "\n    vim    \(theirs.marked.debugDescription) \(theirs.mode)\n    engine \(mine.marked.debugDescription) \(mine.mode)"
            let story = one.commands[0..<index].joined(separator: " ⏎ ")
            return Difference(kind: kind, detail: "\(before.debugDescription) [\(story)] \(command) \(shown)",
                              reason: one.window > vim[index].visibleLines && command.contains("<C-") ? "window not full" : reason(one.commands, index, vim[index], theirs, mine, undidNothing: editor.undidNothing))
        }
        return nil
    }

    private static func reason(_ commands: [String], _ index: Int, _ before: FuzzState, _ vim: FuzzState, _ mine: FuzzState, undidNothing: Bool) -> String? {
        let command = commands[index]
        let undoes = commands[...index].contains { $0.last == "u" || $0.hasSuffix("<C-r>") }
        // `r<Enter>` over a selection puts a carriage return in the text.
        if vim.text.contains("\r") { return "carriage return" }
        // Behind the last character, where the cursor can't be.
        let text = vim.text as NSString
        if vim.mode == "n", vim.cursor > 0, vim.cursor == text.length || text.character(at: vim.cursor) == 10,
           text.character(at: vim.cursor - 1) != 10 { return "cursor past the end" }
        // Which lines an undo touched decides whether the jump mark stays.
        let usesMark = [command] + (command.hasSuffix(".") ? Array(commands[..<index]) : [])
        if (index > 0 && before.mode.lowercased() == "v" && (command.contains("gi") || command.contains("gI"))) || (command.contains("gI") && command.first != "g" && command.first?.isNumber != true) {
            return "gi in visual mode"
        }
        if undoes, usesMark.contains(where: { $0.contains("`") || $0.contains("'") || $0.hasPrefix("gi") }) { return "mark after undo" }
        if command.last == "u" || command.hasSuffix("<C-r>"), commands[..<index].contains(where: { $0.contains("@") }),
           vim.text == mine.text { return "cursor after undoing a macro" }
        // The window's lines are only known as they were before the macro.
        if command.contains("@") || command.hasPrefix("qq"),
           commands[...index].contains(where: { $0.hasPrefix("qq") && $0.contains { "HML".contains($0) } }) {
            return "window in a macro"
        }
        // 'expandtab' is on for `>`, and then counts for Ctrl-r too.
        if commands.contains(where: { $0.contains("<C-r>\"") || $0.contains("<C-r>a") }), commands.contains(where: { $0.contains(">") || $0.contains("<lt>") }),
           command.contains("R") || vim.text.filter({ !$0.isWhitespace }) == mine.text.filter({ !$0.isWhitespace }) { return "tabs from a register" }
        // Repeating a `v$` from the third column on, Vim's column overflows
        // and it selects backwards.
        if commands[...index].contains(where: { $0.hasSuffix(".") }), commands[..<index].contains(where: { $0.contains("v") }),
           commands[..<index].contains(where: { $0.contains("$") || $0.contains("D") || $0.contains("C") }) {
            return "repeated v$"
        }
        // Vim takes a string to go on after a line that ends in a backslash.
        if (mine.text + "\n").contains("\\\n"), mine.text.contains("\"") { return "backslash at a line's end" }
        if undidNothing, command.last == "u" || command.hasSuffix("<C-r>") { return "undo of nothing" }
        return nil
    }

    /// Why a case may differ, by trying it again without the thing blamed.
    static func knownReason(_ one: FuzzCase) -> String? {
        // Vim counts columns in bytes, and puts a mark, a repeated selection
        // or the cursor after an undo in the wrong place after an accent.
        func plain(_ string: String) -> String {
            let map: [Character: String] = ["日": "H", "本": "O", "か": "K", "な": "N", "😀": "%", "👍": "&", "❤️": "$"]
            return string.map { map[$0] ?? String($0).decomposedStringWithCanonicalMapping.filter(\.isASCII).nonEmpty ?? "u" }.joined()
        }
        var other = one
        other.text = plain(one.text)
        other.cursor = plain((one.text as NSString).substring(to: one.cursor)).utf16.count
        other.commands = one.commands.map(plain)
        if other.text != one.text || other.commands != one.commands, report(other, RealVim.run([other])[0]) == nil { return "bytes" }
        // Vim's `gu` over nothing, such as `gu0` in column one, changes text
        // that the motion doesn't cover.
        other = one
        other.commands = one.commands.map { command in
            ["gu", "gU", "g~"].reduce(command) { $0.replacingOccurrences(of: $1, with: "y") }
        }
        if other.commands != one.commands, report(other, RealVim.run([other])[0]) == nil { return "case of nothing" }
        // `.` repeats what typing did, Vim repeats the keys. That shows when
        // a key had nothing to erase, or erases a word.
        other = one
        other.commands = one.commands.map { command in
            ["<C-w>", "<C-u>", "<Del>", "<BS>"].reduce(command) { $0.replacingOccurrences(of: $1, with: "") }
        }
        if other.commands != one.commands, report(other, RealVim.run([other])[0]) == nil { return "erasing keys" }
        return nil
    }

    static func compare(seed: Int, singles: Int, sequences: Int, shown: Int) {
        let clipboard = NSPasteboard.general.changeCount
        var maker = CaseMaker(random: SeededGenerator(state: UInt64(seed)))
        let groups: [(String, [FuzzCase])] = [
            ("single commands", (0..<singles).map { _ in maker.single() }),
            ("scrolling", (0..<(singles / 40)).map { _ in maker.scrolling() }),
            ("sequences", (0..<sequences).map { _ in maker.sequence() }),
        ]
        var left = shown
        for (name, cases) in groups where !cases.isEmpty {
            let answers = RealVim.run(cases)
            var kinds: [String: Int] = [:]
            var commands = 0
            // Vim carries things over from case to case, so a case that
            // differs is tried again in a Vim of its own.
            let suspects = zip(cases, answers).filter { report($0, $1) != nil }.map(\.0)
            commands = cases.reduce(0) { $0 + $1.commands.count }
            for one in suspects {
                guard let difference = report(one, RealVim.run([one])[0]) else { continue }
                let reason = difference.reason ?? knownReason(one)
                kinds[reason ?? difference.kind, default: 0] += 1
                if left > 0 {
                    left -= 1
                    print("--- try \(one.marked.debugDescription) \(one.commands.map { "'\($0)'" }.joined(separator: " "))")
                    print("\(reason.map { "(\($0)) " } ?? "")\(difference.kind): \(difference.detail)")
                }
            }
            print("== \(name): \(cases.count) cases, \(commands) commands, \(kinds.values.reduce(0, +)) differ \(kinds)")
        }
        print("clipboard change count \(clipboard) before, \(NSPasteboard.general.changeCount) after")
    }

    // MARK: The engine alone

    static func engine(seed: Int, keys: Int) {
        var maker = CaseMaker(random: SeededGenerator(state: UInt64(seed)))
        let odd = ["👨‍👩‍👧", "🇫🇷🇩🇪", "👍🏽", "🏴‍☠️", "e\u{301}\u{302}", "\r\n", "1️⃣", "한국", "नमस्ते", "\u{200D}", "\r"]
        let plain = Array("hjklwbeWBE0^$gGfFtT;,{}()%HMLdcyxXrRsSDCYJpPiaIAoOvVu~.nN*#/?q@m'`\"abz123456789<>[]").map(String.init)
        let named = ["<Esc>", "<Esc>", "<CR>", "<BS>", "<Tab>", "<Del>", "<Left>", "<Right>", "<Up>", "<Down>", "<C-d>", "<C-u>", "<C-r>", "<C-w>", "<C-f>"]
        var pressed = 0, slowest = 0.0, slowestKeys = ""
        while pressed < keys {
            var (text, _) = maker.text()
            for _ in 0..<3 where !text.isEmpty {
                let at = text.index(text.startIndex, offsetBy: Int.random(in: 0..<text.count, using: &maker.random))
                text.insert(contentsOf: maker.pick(odd), at: at)
            }
            var editor = VimEditor(text: text, cursor: 0)
            editor.keepsEffects = false
            var story = ""
            for _ in 0..<200 {
                let key = maker.chance(12) ? maker.pick(named) : maker.chance(4) ? maker.pick(odd) : maker.pick(plain)
                story += key
                let before = editor.marked, mode = editor.engine.mode
                let start = Date()
                switch Int.random(in: 0..<100, using: &maker.random) {
                case 0:
                    let at = editor.anyPlace(&maker.random)
                    story += "(click \(at))"
                    editor.click(at)
                case 1:
                    let ends = [editor.anyPlace(&maker.random), editor.anyPlace(&maker.random)].sorted()
                    story += "(drag \(ends))"
                    editor.click(ends[0], length: ends[1] - ends[0])
                case 2 where !editor.engine.mode.isVisual:
                    let ends = [editor.anyPlace(&maker.random), editor.anyPlace(&maker.random)].sorted()
                    let new = maker.pick(["", "日本", "- a\n- b", "x"] + odd)
                    story += "(replace \(ends) \(new.debugDescription))"
                    editor.replace(NSRange(ends[0]..<ends[1]), with: new)
                    if VimEditor.splitsCharacter(editor.text, editor.selection.location) { editor.click(0) }
                case 3: editor.engine.setClipboard(maker.pick(odd) + maker.pick(["", "\n", "\r\n", " a\nb"]))
                case 4 where maker.chance(10): editor.reset()
                default: break
                }
                editor.press(key)
                let spent = Date().timeIntervalSince(start)
                if spent > slowest { (slowest, slowestKeys) = (spent, String(story.suffix(60))) }
                pressed += 1
                if let problem = editor.problem {
                    print("PROBLEM \(problem)\n  \(text.debugDescription)\n  \(story)\n  \(mode) \(before.debugDescription) \(key)\n  \(editor.effect)")
                    exit(1)
                }
                if editor.text.length > 200_000 { break }
            }
        }
        print("\(pressed) keys, no problem. Slowest \(Int(slowest * 1000)) ms: …\(slowestKeys)")
    }

    static func speed() {
        let lines = "Zoë met José 👍 at the café (near “Quai 9”), said: \"naïve?\" and left.\n- one thing\n\n"
        let note = String(repeating: lines, count: 1_000_000 / lines.utf16.count)
        let line = note.replacingOccurrences(of: "\n", with: " ")
        for (name, text) in [("1 MB note", note + "last"), ("1 MB line", "first\n" + line + "\nlast")] {
            print("\(name), \(text.utf16.count) UTF-16 units, \(text.utf8.count) bytes")
            var worst = 0.0
            let keys = ["G", "gg", "<C-d>", "<C-u>", "}", "{", ")", "(", "j", "k", "$", "0", "w", "b", "e", "ge", "W", "B", "h", "l", "x", "dd", "u",
                        "J", "p", "P", "~", "%", "*", "#", "n", "N", "50%", "9999G", "fz", ";", "Tq", "yy", "o", ">>", "D", "H", "M", "L",
                        "/zzzz<CR>", "?zzzz<CR>", "diw", "ci\"", "di(", "dip", "das", "dit", "dil", "dih", "vip", "v$", "V", "ma", "`a", "yG", "guu", "."]
            for key in keys {
                var slowest = 0.0
                for start in [0, 7, text.utf16.count / 2, text.utf16.count - 3] {
                    var editor = VimEditor(text: text, cursor: 0)
                    editor.selection.location = editor.text.rangeOfComposedCharacterSequence(at: start).location
                    editor.visible = NSRange(location: max(editor.selection.location - 1000, 0), length: 2000)
                    let presses = VimEditor.keys(key)
                    for press in presses.dropLast() { editor.press(press) }
                    // The best of five: the rest is what else the Mac is doing.
                    let times = (0..<5).map { _ in
                        var engine = editor.engine
                        let began = DispatchTime.now().uptimeNanoseconds
                        _ = engine.handle(presses[presses.count - 1], in: editor.text, selection: editor.selection, visible: editor.visible)
                        return Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
                    }
                    slowest = max(slowest, times.min() ?? 0)
                }
                worst = max(worst, slowest)
                print(String(format: "  %@ %.2f ms", key.padding(toLength: 10, withPad: " ", startingAt: 0), slowest))
            }
            print(String(format: "  slowest %.2f ms", worst))
        }
    }
}

private extension VimEditor {
    /// An offset where a click could land.
    func anyPlace(_ random: inout SeededGenerator) -> Int {
        guard text.length > 0 else { return 0 }
        let at = Int.random(in: 0...text.length, using: &random)
        guard at < text.length else { return at }
        let start = text.rangeOfComposedCharacterSequence(at: at).location
        return Self.splitsCharacter(text, start) ? start - 1 : start
    }
}
#endif
