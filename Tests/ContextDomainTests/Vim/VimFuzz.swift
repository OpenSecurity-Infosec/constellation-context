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
//
// Compared after every command: the text, the cursor, the mode and the
// register `""` with its kind. When those agree, also the registers "0 to "9
// and "-, and the marks a, b, ', < and >; these are counted on their own, and
// don't make a case "differ".
//
// Not compared: the named registers (only what a later `"ap` shows), the
// search pattern and direction and what `;` repeats (only what a later `n` or
// `;` shows), the marks [ ] ^ . and ", pending keys, messages and bells, the
// scroll position, the highlighted selection beyond its two ends, and
// anything Vim doesn't have: `il al ih ah`, curly quotes, `\r\n`, clicks,
// input methods, changes from outside. The engine's own tests cover those.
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
    var registers: [String] = []
    /// Offsets; -1 for a mark that isn't set.
    var marks: [Int] = []
    static let registerNames = Array("0123456789-"), markNames = Array("ab'<>")

    /// What differs besides the text, the cursor and the register `""`.
    func others(than other: FuzzState) -> [String] {
        zip(Self.registerNames, zip(registers, other.registers)).filter { $0.1.0 != $0.1.1 }.map { "\"\($0.0)" }
            + zip(Self.markNames, zip(marks, other.marks)).filter { $0.1.0 != $0.1.1 }.map { "mark \($0.0)" }
    }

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
      let old = []
      for n in split('0123456789-', '\zs')
        call add(old, getreg(n) . "\x01" . getregtype(n))
      endfor
      let marks = []
      for n in split("ab'<>", '\zs')
        let p = getpos("'" . n)
        call add(marks, [p[1], p[2]])
      endfor
      return [join(getline(1, '$'), "\n"), line('.'), col('.'), m, r, line('w0'), line('w$'), old, marks]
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
              let register = raw[4] as? String, let top = raw[5] as? Int, let bottom = raw[6] as? Int,
              let registers = raw[7] as? [String], let marks = raw[8] as? [[Int]] else { fatalError("odd state \(raw)") }
        var starts = [0]
        for (index, unit) in text.utf16.enumerated() where unit == 10 { starts.append(index + 1) }
        let lines = text.components(separatedBy: "\n")
        func offset(_ line: Int, _ column: Int) -> Int {
            // A mark can lie beyond the last line, or its line's end.
            let line = min(line, lines.count)
            return starts[line - 1] + String(decoding: Array(lines[line - 1].utf8.prefix(column - 1)), as: UTF8.self).utf16.count
        }
        let end = bottom < starts.count ? starts[bottom] - 1 : text.utf16.count
        let first = starts[max(top, 1) - 1]
        return FuzzState(text: text, cursor: offset(line, column), mode: mode, register: register,
                         visible: NSRange(first..<max(end, first)), registers: registers,
                         marks: marks.map { $0[0] == 0 ? -1 : offset($0[0], $0[1]) })
    }
}

// MARK: - The engine

extension VimEditor {
    var state: FuzzState {
        let mode: String
        switch engine.mode {
        case .normal: mode = "n"
        case .insert: mode = "i"
        case .replace: mode = "R"
        case .visual: mode = "v"
        case .visualLine: mode = "V"
        }
        func spelled(_ register: VimRegister?) -> String { register.map { $0.text + "\u{1}" + ($0.linewise ? "V" : "v") } ?? "\u{1}" }
        return FuzzState(text: text as String, cursor: cursor, mode: mode,
                         register: spelled(engine.register("\"")), visible: NSRange(),
                         registers: FuzzState.registerNames.map { spelled(engine.register($0)) },
                         marks: FuzzState.markNames.map { engine.mark($0, in: text) ?? -1 })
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
        case "cases": cases()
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

    /// Where the last reported case first differed in a mark or a numbered
    /// register, without a difference that shows.
    nonisolated(unsafe) static var silent: Difference?

    /// The first command after which the two differ.
    @discardableResult
    static func report(_ one: FuzzCase, _ vim: [FuzzState], full: Bool = false) -> Difference? {
        var editor = VimEditor.fresh(one.text, cursor: one.cursor)
        silent = nil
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
            if mine == theirs {
                let others = mine.others(than: theirs)
                if !others.isEmpty, silent == nil {
                    silent = Difference(kind: others.joined(separator: " "), detail: "\(before.debugDescription) [\(one.commands[0..<index].joined(separator: " ⏎ "))] \(command) \(theirs.marked.debugDescription)\n    vim    \(theirs.marks) \(theirs.registers)\n    engine \(mine.marks) \(mine.registers)")
                }
                continue
            }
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
        if vim.text.utf16.contains(13) { return "carriage return" }
        // `A` over a selection in column one lands inside an accented letter.
        if vim.text.contains("\u{FFFD}") { return "half a character" }
        // A macro can fill the memory in Vim.
        if vim.text.utf16.count > VimEngine.sizeLimit / 4 { return "size limit" }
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

    private static let showsSilent = ProcessInfo.processInfo.environment["VIM_FUZZ_MARKS"] != nil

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
            var commands = 0, unseen: [String: Int] = [:]
            // Vim carries things over from case to case, so a case that
            // differs is tried again in a Vim of its own.
            let suspects = zip(cases, answers).filter { report($0, $1) != nil || silent != nil }.map(\.0)
            commands = cases.reduce(0) { $0 + $1.commands.count }
            for one in suspects {
                guard let difference = report(one, RealVim.run([one])[0]) else {
                    guard let silent else { continue }
                    unseen[silent.kind, default: 0] += 1
                    if left > 0, showsSilent {
                        left -= 1
                        print("--- try \(one.marked.debugDescription) \(one.commands.map { "'\($0)'" }.joined(separator: " "))\nsilent \(silent.kind): \(silent.detail)")
                    }
                    continue
                }
                let reason = difference.reason ?? knownReason(one)
                kinds[reason ?? difference.kind, default: 0] += 1
                if left > 0 {
                    left -= 1
                    print("--- try \(one.marked.debugDescription) \(one.commands.map { "'\($0)'" }.joined(separator: " "))")
                    print("\(reason.map { "(\($0)) " } ?? "")\(difference.kind): \(difference.detail)")
                }
            }
            print("== \(name): \(cases.count) cases, \(commands) commands, \(kinds.values.reduce(0, +)) differ \(kinds)")
            print("   same, but for a mark or numbered register: \(unseen.values.reduce(0, +)) \(unseen)")
        }
        print("clipboard change count \(clipboard) before, \(NSPasteboard.general.changeCount) after")
    }

    // MARK: Cases for swift test

    /// Every row of the card's key table, at least once per key.
    private static let rows: [(String, String)] = [
        ("move", "h j k l w b e ge gE W B E 0 ^ $ g_ | + - _ gg G 3G 2w 3e 2b 4l 2j 2k 2$ fa Fa ta Ta 2fo 2to {find}; {find}, {find}2; } { 2} ) ( % 50% H M L"),
        ("delete", "dd 2dd dw d2w 3dw db de dge dW dB dE d0 d^ d$ dgg dG dj dk d} d{ d) d( d% dfa dFa dta dTa d/o<CR> d?o<CR> dvj dVw D 2D x 3x X 2X"),
        ("change", "cwx<Esc> c2wx<Esc> 3cwx<Esc> cWx<Esc> cbx<Esc> cex<Esc> ccx<Esc> 2ccx<Esc> Cx<Esc> Sx<Esc> 2Sx<Esc> sx<Esc> 3sx<Esc> c$x<Esc> cjx<Esc> c}x<Esc> cfax<Esc> c0x<Esc>"),
        ("yank", "yy 2yy Y yw yb y$ y0 yj yk y} yG yiw yip y`a"),
        ("indent", ">> <lt><lt> 2>> 3<lt><lt> >j >} >G <lt>G >ip"),
        ("case", "gUw guw g~w gUU guu g~~ gUiw gu$ g~e gUj ~ 4~"),
        ("object", ["w", "W", "s", "p", "\"", "'", "`", "(", ")", "b", "[", "]", "{", "}", "B", "<lt>", ">", "t"].flatMap { object in
            ["di", "da", "yi", "ya"].map { $0 + object } + ["ci\(object)x<Esc>", "ca\(object)x<Esc>"]
        }.joined(separator: " ") + " d2iw d2aw c2awx<Esc> d2ap d2i( 2da("),
        ("edit", "ix<Esc> 3ix<Esc> ax<Esc> 2ax<Esc> Ix<Esc> 2Ix<Esc> Ax<Esc> 3Ax<Esc> ox<Esc> 2ox<Esc> Ox<Esc> 2Ox<Esc> gIx<Esc> rz 3rz r<CR> Rxy<Esc> 2Rxy<Esc> Rxyz<BS><Esc> ione<CR>two<Esc> ix<BS><BS>y<Esc> J 3J gJ i日本<Esc>"),
        ("put", "yyp yyP yy3p ywP yw2p ddp ddP dwP xp yyjgp yyjgP \"ayw\"aP \"add\"ap \"Ayyj\"Ayy\"ap dwdd\"-P dddd\"2p"),
        ("select", "vld vlld vwd ved vbd v$d vjd vkd v0d Vd Vjd VGd vlc-<Esc> Vjcx<Esc> vwy vjy Vy viwd vawd vawawd viwiwd vipd vi(d va(a(d vi\"d vitd vititd vlrx vjrx vlJ VjJ vl~ vwU vwu V> Vj> Vj<lt> vlp yiwvep yywviwp yiwVp vlohd vjod vlS-<Esc> vlC-<Esc> vlD vlX vjY vwA-<Esc> vwI-<Esc> vlR-<Esc> vV<Esc> vl<Esc>gvd Vj<Esc>jgvd v3ld 2vd"),
        ("repeat", "dw. dw.. dd. x3. 2x. 2x3. cwx<Esc>w. ix<Esc>. 3ix<Esc>. ox<Esc>. Ax<Esc>j. ciwx<Esc>w. A日本<Esc>j. >>. ~. J. rzl. p. vld. vlU. Vd. diw. dap. xu xuu ddu dwdw2u dw.u xu<C-r> xxuu2<C-r> dwu<C-r> cwab<Esc>u ix<Esc>.iy<Esc>u oa<CR>b<Esc>u ggdGu"),
        ("macro", "qqxq@q qqdwq2@q qqA-<Esc>jq2@q qqI-<Esc>jq@q@@ qqf dlq9@q qqdwq@q. qqxjq9@qu qqciwx<Esc>wq2@q"),
        ("search", "/a<CR> ?a<CR> 2/a<CR> /o<CR>n /o<CR>N ?o<CR>n ?o<CR>N /o<CR>2n * # *n #N d/a<CR> d?a<CR> dn y/o<CR> c/o<CR>x<Esc> /zq<CR> d/zq<CR>"),
        ("mark", "majd'a makd'a mawd`a mawwd`a mawy`a majjd'a Gdgg'' Gd'' ggG`` G`` maddjd'a maix<Esc>w`a"),
        ("insert keys", "iab cd<C-w><Esc> iab cd<C-u>x<Esc> yiwA<C-r>0<Esc> ix<Del><Esc> ix<Left>y<Esc> A<BS><BS><Esc>"),
        ("fails", "99999999>> 9999dd d99999999w 99999999999x fZx dfZ diZ 99k 99jx d99j d99k"),
    ]

    /// The card's own table, with straight quotes, and the places it names.
    private static let table: [(String, String)] = [
        ("say \"he|llo\" now", "ci\"bye<Esc>"), ("|say \"hello\" now", "ci\"bye<Esc>"), ("one t|wo three", "daw"), ("f(a, |b)", "di("),
        ("|one two three four", "d3w"), ("|one two three", "dw¦."), ("no qu|otes here", "ci\"x<Esc>"),
    ]

    private static func cases() {
        var maker = CaseMaker(random: SeededGenerator(state: 15))
        func one(_ marked: String, _ commands: String) -> FuzzCase {
            let parts = marked.components(separatedBy: "|")
            return FuzzCase(text: parts.joined(), cursor: parts[0].utf16.count, commands: commands.components(separatedBy: "¦"))
        }
        var groups: [(String, [FuzzCase])] = []
        groups.append(("table", table.flatMap { before, keys in
            ["\(before)", "Text\n\n```\ncode\n\(before)\n```\nmore\n", "|", "|\n", "Text\n\(before)", "Text\n\(before)\n",
             "😀" + before, before.replacingOccurrences(of: "|", with: "|😀"), before + "👍"].map { one($0, keys) }
        }))
        for (name, keys) in rows {
            var found: [FuzzCase] = []
            // Commands with a space in them are told apart by what follows.
            let commands = keys.replacingOccurrences(of: "f dl", with: "f\u{E0FF}dl").replacingOccurrences(of: "ab cd", with: "ab\u{E0FF}cd")
                .components(separatedBy: " ").map { $0.replacingOccurrences(of: "\u{E0FF}", with: " ") }
            for command in commands {
                let keys = command.replacingOccurrences(of: "{find}", with: "fo¦")
                let candidates = (0..<24).map { _ -> FuzzCase in
                    let (text, cursor) = maker.text(lines: 1...5)
                    return FuzzCase(text: text, cursor: cursor, commands: keys.components(separatedBy: "¦"))
                }
                // Two texts where it does something; else one where it doesn't.
                let answers = RealVim.run(candidates)
                let works = zip(candidates, answers).filter { one, states in
                    states.last.map { $0.text != one.text || $0.cursor != one.cursor } ?? false
                }.map(\.0)
                found += works.isEmpty ? candidates.prefix(1) : works.prefix(name == "object" ? 1 : 2)
            }
            groups.append((name, found))
        }
        groups.append(("sequence", (0..<200).map { _ in maker.sequence() }))

        print("""
        // Written by `VimFuzz.swift cases`. The results are what Vim 9.1 did; don't
        // edit them. Fields: text, keys, result, mode, register. `|` is the cursor,
        // `¦` separates commands, `⏎` is a line break, `⇥` a tab. The cases where the
        // engine differs from Vim on purpose are left out; see `VimEngine`.
        let vimGeneratedCases = #\"""
        """)
        var left = [String: Int]()
        for (name, cases) in groups {
            print("## \(name)")
            for (one, together) in zip(cases, RealVim.run(cases)) {
                // Vim carries things over from case to case.
                guard let states = report(one, together) == nil ? together : RealVim.run([one]).first, let last = states.last, !one.text.contains("¦") else { continue }
                if let difference = report(one, states), let reason = difference.reason ?? knownReason(one) {
                    left[reason, default: 0] += 1
                    continue
                }
                let fields = [one.marked, one.commands.joined(separator: "¦"), last.marked, last.mode, last.register]
                print(fields.map { $0.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\t", with: "⇥").replacingOccurrences(of: "\u{1}", with: "¦") }
                    .joined(separator: "\t"))
            }
        }
        print("\"\"\"#")
        FileHandle.standardError.write(Data("left out: \(left)\n".utf8))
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
        print("macros without an end")
        for (text, keys) in [("word word word\nb", "qaA more<Esc>q99999999@a"), ("x\ny", "qqyyP@qq@q"), ("x y z", "qqyyp@qq@q"), (note, "qqxj@qq@q"),
                             (note, "qqGx@qq@q"), (note, "qqwdwu@qq@q"), (note, "qq/left<CR>x@qq@q"), (line, "qqwx@qq@q"), (line, "qqwix <Esc>@qq@q"), (line, "qqx$p0@qq@q"), (note, "qqdwG0i <Esc>gg@qq@q"), (note, "qqyyGp@qq@q"), (note, "qqf.@qq@q"), (note, "qqdd@qq@q"), (note, "qqvap~}@qq@q"), (note, "qqdas@qq@q"),
                             (line, "qqdi(@qq@q"), ("a", "qqylp0@qq@q"), ("a", "qq0@qq@q"), (String(repeating: "one two three\n", count: 2000), "qq0cwnew text<Esc>wx.A, end<Esc>0f,r;jq2000@q"), ("a", "qq999999p@qyl@q"), (line, "qq$xggjA-<Esc>@qq@q")] {
            var editor = VimEditor(text: text, cursor: 0)
            editor.keepsEffects = false
            let presses = VimEditor.keys(keys)
            for press in presses.dropLast() { editor.press(press) }
            var effect = editor.effect
            let times = (0..<5).map { _ in
                var engine = editor.engine
                let began = DispatchTime.now().uptimeNanoseconds
                effect = engine.handle(presses[presses.count - 1], in: editor.text, selection: editor.selection)
                return Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
            }
            print(String(format: "  %@ %.0f ms%@", keys.padding(toLength: 26, withPad: " ", startingAt: 0), times.min() ?? 0, effect.message == nil ? "" : ", stopped"))
        }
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
