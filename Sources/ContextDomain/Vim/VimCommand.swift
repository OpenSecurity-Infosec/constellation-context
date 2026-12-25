import Foundation

enum VimOperator: String, Sendable {
    case delete = "d", change = "c", yank = "y"
    case indent = ">", outdent = "<"
    case lowercase = "gu", uppercase = "gU", swapCase = "g~"
    // Not supported, but read whole, so that the `ap` of `gqap` isn't taken
    // for a command of its own.
    case format = "gq", formatInPlace = "gw", reindent = "=", rot13 = "g?"
    // Visual mode only.
    case join = "J", joinPlain = "gJ", replace = "r", insertBefore = "I", insertAfter = "A"

    var isSupported: Bool { ![.format, .formatInPlace, .reindent, .rot13].contains(self) }

    /// Works on whole lines whatever was selected.
    var isLinewise: Bool {
        switch self {
        case .indent, .outdent, .join, .joinPlain: return true
        default: return false
        }
    }
}

/// One complete command, as data: what `3"ad2w` means rather than the keys.
/// The dot command runs the same value again.
struct VimCommand: Equatable, Sendable {
    var register: Character?
    /// 0 when none was typed. `2d3w` is 6.
    var count = 0
    var operation: VimOperator?
    /// `v` or `V` between an operator and its motion.
    var force: Character?
    /// The command, motion or text object: `w`, `gg`, `f`, `iw`, `dd`.
    var name = ""
    /// The character after `f`, `r`, `m`, `q` and the like, or the pattern
    /// typed after `/`.
    var argument: String?

    var times: Int { max(count, 1) }
}

/// Collects keys until they make a command.
struct VimParser: Sendable {
    enum Result {
        case pending
        case command(VimCommand)
        case invalid
    }

    /// Vim's own limit for a typed count.
    static let countLimit = 99_999_999

    private var command = VimCommand()
    private var count = 0
    private var countBeforeOperator = 0
    private var prefix = ""
    private(set) var keys = ""
    var prompt: VimPrompt?

    var isEmpty: Bool { keys.isEmpty }
    /// The next key belongs to a command already begun, such as `f`.
    var awaitsMore: Bool { !prefix.isEmpty || prompt != nil }

    mutating func reset() { self = VimParser() }

    private mutating func finish(_ name: String, _ argument: String? = nil) -> Result {
        var done = command
        done.name = name
        done.argument = argument
        done.count = multiply(countBeforeOperator, count)
        reset()
        return .command(done)
    }

    private mutating func fail() -> Result {
        reset()
        return .invalid
    }

    private func multiply(_ a: Int, _ b: Int) -> Int {
        a == 0 ? b : b == 0 ? a : min(a * b, Self.countLimit)
    }

    private static let takesCharacter: Set<String> = ["f", "F", "t", "T", "r", "m", "'", "`", "q", "@"]
    /// Commands Vim has and this doesn't: two keys, both dropped.
    private static let unsupportedPairs: Set<String> = ["z", "Z", "[", "]", "<c-w>"]
    private static let objects = Set("wWspb()B{}[]<>t\"'`“”‘’lh")
    private static let motions: Set<String> = [
        "h", "j", "k", "l", "w", "W", "b", "B", "e", "E", "ge", "gE", "0", "^", "$", "|", "_", "+", "-",
        "gg", "G", "f", "F", "t", "T", ";", ",", "(", ")", "{", "}", "%", "H", "M", "L", "n", "N", "*", "#",
        "'", "`", "gj", "gk", "g_", "/", "?", "<space>", "<bs>", "<cr>",
    ]
    private static let commands: Set<String> = [
        "i", "a", "I", "A", "o", "O", "gI", "gi", "x", "X", "r", "R", "s", "S", "C", "D", "Y", "J", "gJ",
        "p", "P", "gp", "gP", "~", ".", "u", "<c-r>", "q", "@", "m", "v", "V", "gv", "<c-d>", "<c-u>", "<c-f>", "<c-b>",
    ]
    private static let visualCommands: Set<String> = [
        "o", "O", "x", "X", "r", "R", "s", "S", "C", "D", "Y", "J", "gJ", "p", "P", "gp", "gP", "~", "u", "U",
        "I", "A", "v", "V", "gv", "m", "q", "@", "<c-d>", "<c-u>", "<c-f>", "<c-b>",
    ]

    private static func name(_ key: VimKeyEvent) -> String? {
        switch key.key {
        case .character(let character):
            if key.control {
                switch character {
                case "j", "n": return "j"
                case "p": return "k"
                default: return "<c-\(character)>"
                }
            }
            return character == " " ? "<space>" : String(character)
        case .leftArrow: return "h"
        case .rightArrow: return "l"
        case .upArrow: return "k"
        case .downArrow: return "j"
        case .home: return "0"
        case .end: return "$"
        case .pageUp: return "<c-b>"
        case .pageDown: return "<c-f>"
        case .enter: return "<cr>"
        case .backspace: return "<bs>"
        case .deleteForward: return "x"
        case .tab, .escape: return nil
        }
    }

    mutating func take(_ key: VimKeyEvent, visual: Bool, recording: Bool) -> Result {
        if prompt != nil { return takePrompt(key) }
        keys += key.macroText

        // A character that belongs to the command before it.
        if prefix == "\"" {
            guard !key.control, case .character(let name) = key.key, Self.isRegister(name) else { return fail() }
            command.register = name
            prefix = ""
            countBeforeOperator = multiply(countBeforeOperator, count)
            count = 0
            return .pending
        }
        if Self.unsupportedPairs.contains(prefix) { return fail() }
        if Self.takesCharacter.contains(prefix) {
            switch key.key {
            case .character(let character) where !key.control: return finish(prefix, String(character))
            case .enter where prefix == "r": return finish(prefix, "\n")
            case .tab where prefix != "q" && prefix != "@" && prefix != "m": return finish(prefix, "\t")
            default: return fail()
            }
        }
        if prefix == "i" || prefix == "a" {
            guard !key.control, case .character(let object) = key.key, Self.objects.contains(object) else { return fail() }
            return finish(prefix + String(object))
        }

        guard var name = Self.name(key) else { return fail() }
        if prefix.isEmpty, name.count == 1, let digit = Int(name), name.utf8.count == 1,
           digit > 0 || (count > 0 && key.key == .character("0")) {
            count = min(count * 10 + digit, Self.countLimit)
            return .pending
        }
        name = prefix + name
        prefix = ""
        if name == "g" || name == "\"" {
            if name == "\"", command.operation != nil { return fail() }
            prefix = name
            return .pending
        }

        if let operation = command.operation {
            // The same operator again means whole lines; `g~~` and `g~g~` both do.
            if name == operation.rawValue || operation.rawValue == "g" + name { return finish("lines") }
            if name == "v" || name == "V" {
                command.force = Character(name)
                return .pending
            }
            if name == "i" || name == "a" {
                prefix = name
                return .pending
            }
        } else if visual {
            if let operation = VimOperator(rawValue: name), !Self.visualCommands.contains(name) {
                command.operation = operation
                return finish("selection")
            }
            if name == "i" || name == "a" {
                prefix = name
                return .pending
            }
        } else if let operation = VimOperator(rawValue: name), !Self.commands.contains(name) {
            command.operation = operation
            countBeforeOperator = multiply(countBeforeOperator, count)
            count = 0
            return .pending
        }

        if name == ":" || name == "!" {
            // Not supported, but `:w` must not be taken for a `w`.
            prompt = VimPrompt(mark: ":")
            return .pending
        }
        if name == "/" || name == "?" {
            prompt = VimPrompt(mark: Character(name))
            return .pending
        }
        if name == "q", recording, command.operation == nil { return finish("stop recording") }
        if Self.unsupportedPairs.contains(name) {
            prefix = name
            return .pending
        }
        // `d_` is another way to say `dd`.
        if name == "_", command.operation != nil { return finish("lines") }
        let known = Self.motions.contains(name)
            || (command.operation == nil && (visual ? Self.visualCommands : Self.commands).contains(name))
        guard known else { return fail() }
        if Self.takesCharacter.contains(name) {
            prefix = name
            return .pending
        }
        return finish(name)
    }

    private mutating func takePrompt(_ key: VimKeyEvent) -> Result {
        guard var line = prompt else { return fail() }
        switch key.key {
        case .enter:
            return line.mark == ":" ? fail() : finish(String(line.mark), line.text)
        case .backspace:
            if line.text.isEmpty { return fail() }
            line.text.removeLast()
        case .character("u") where key.control: line.text = ""
        case .character("w") where key.control:
            while line.text.last == " " { line.text.removeLast() }
            while let last = line.text.last, last != " " { line.text.removeLast() }
        case .character(let character) where !key.control: line.text.append(character)
        case .tab: line.text.append("\t")
        default: return fail()
        }
        prompt = line
        return .pending
    }

    static func isRegister(_ name: Character) -> Bool {
        name.isASCII && (name.isLetter || name.isNumber) || "\"+*-_".contains(name)
    }
}
