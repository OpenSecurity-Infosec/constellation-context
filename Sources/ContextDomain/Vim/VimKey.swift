import Foundation

/// One key press. The editor translates its own event into this.
public struct VimKeyEvent: Equatable, Sendable {
    public enum Key: Equatable, Sendable {
        case character(Character)
        case escape, enter, tab, backspace, deleteForward
        case leftArrow, rightArrow, upArrow, downArrow
        case home, end, pageUp, pageDown
    }

    public var key: Key
    public var control: Bool
    public var command: Bool
    public var option: Bool

    public init(key: Key, control: Bool = false, command: Bool = false, option: Bool = false) {
        self.key = key
        self.control = control
        self.command = command
        self.option = option
    }

    public init(character: Character, control: Bool = false, command: Bool = false, option: Bool = false) {
        self.init(key: .character(character), control: control, command: command, option: option)
    }

    public static let escape = VimKeyEvent(key: .escape)
    public static let enter = VimKeyEvent(key: .enter)
    public static let tab = VimKeyEvent(key: .tab)
    public static let backspace = VimKeyEvent(key: .backspace)
}

/// A macro is text in a register, as in Vim: `qa` fills it, `"ap` shows it,
/// and `@a` types it. Keys without a character of their own use the ones
/// macOS gives them.
extension VimKeyEvent {
    private static let named: [(Character, Key)] = [
        ("\u{1B}", .escape), ("\r", .enter), ("\t", .tab), ("\u{8}", .backspace), ("\u{F728}", .deleteForward),
        ("\u{F700}", .upArrow), ("\u{F701}", .downArrow), ("\u{F702}", .leftArrow), ("\u{F703}", .rightArrow),
        ("\u{F729}", .home), ("\u{F72B}", .end), ("\u{F72C}", .pageUp), ("\u{F72D}", .pageDown),
    ]

    /// Ctrl-[ is Esc, Ctrl-M is Return, and so on. An editor may also pass
    /// what `NSEvent.characters` holds for a key, such as `\r`.
    public var normalized: VimKeyEvent {
        guard case .character(let character) = key else { return self }
        guard control else {
            if character == "\n" || character == "\r\n" { return .enter }
            if character == "\u{7F}" { return .backspace }
            guard let match = Self.named.first(where: { $0.0 == character }) else { return self }
            return VimKeyEvent(key: match.1, option: option)
        }
        switch character {
        case "[", "c": return .escape
        case "m": return .enter
        case "h": return .backspace
        case "i": return .tab
        default: return self
        }
    }

    var isMovement: Bool {
        switch key {
        case .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown: return true
        default: return false
        }
    }

    var character: Character? {
        if case .character(let character) = key { return character }
        return nil
    }

    var macroText: String {
        guard case .character(let character) = key else {
            return Self.named.first { $0.1 == key }.map { String($0.0) } ?? ""
        }
        if control, let value = character.asciiValue, value & 0x1F != 0 {
            return String(UnicodeScalar(value & 0x1F))
        }
        return String(character)
    }

    init(macroCharacter character: Character) {
        if character == "\n" || character == "\r\n" {
            self = .enter
        } else if let match = Self.named.first(where: { $0.0 == character }) {
            self.init(key: match.1)
        } else if let value = character.asciiValue, value < 0x20 {
            self.init(character: Character(UnicodeScalar(value | 0x60)), control: true)
        } else {
            self.init(character: character)
        }
    }
}

public enum VimMode: Equatable, Sendable {
    case normal, insert, visual, visualLine
    /// `R`: typing overwrites.
    case replace

    public var isVisual: Bool { self == .visual || self == .visualLine }
    public var isTyping: Bool { self == .insert || self == .replace }
}

/// One replacement in the text, in UTF-16 offsets as NSTextView uses.
public struct VimEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

/// What a register holds. Whole lines (`yy`, `dd`, `V`) paste as lines.
public struct VimRegister: Equatable, Sendable {
    public var text: String
    public var linewise: Bool

    public init(text: String, linewise: Bool = false) {
        self.text = text
        self.linewise = linewise
    }
}

/// The bottom line while a pattern is being typed.
public struct VimPrompt: Equatable, Sendable {
    /// What it starts with: `/`, `?` or `:`.
    public var mark: Character
    public var text: String

    public init(mark: Character, text: String = "") {
        self.mark = mark
        self.text = text
    }
}

public enum VimScrollRequest: Equatable, Sendable {
    /// Make the cursor visible after a jump.
    case revealCursor
    /// Scroll by this many lines; up is negative.
    case lines(Int)
}

/// What the engine needs to know again after an undo: the cursor and marks
/// from before the step.
public struct VimMoment: Equatable, Sendable {
    var cursor: VimMark
    var marks: [Character: VimMark]
    var selection: VimSelection?
    /// How many lines the cursor was below the start of the change. A redo
    /// puts it there, where offsets into the old text mean nothing.
    var linesDown = 0
    /// Whether the note was, or is after the step, without any line.
    var hadNoLines = false
    var leavesNoLines = false
}

/// Where this key sits in an undo step. The editor owns undo; the engine
/// only says where one step begins and ends.
public struct VimUndoStep: Equatable, Sendable {
    /// Start a new step before applying the edit, and end one that is
    /// still open.
    public var begins: Bool
    /// Close the step after applying the edit. Until then, everything that
    /// changes the text belongs to it. Drop a step that changed nothing:
    /// Vim keeps it, and `u` then seems to do nothing.
    public var ends: Bool
    /// Keep this with a step that begins, and give it back to
    /// ``VimEngine/didUndo(_:before:isRedo:in:)``.
    public var before: VimMoment

    init(begins: Bool, ends: Bool, before: VimMoment) {
        self.begins = begins
        self.ends = ends
        self.before = before
    }
}

/// What the editor does after one key.
public struct VimEffect: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Not the engine's: the text view handles the key as usual.
        case passThrough
        /// Taken, and more keys are needed, as after `d` or `ci`.
        case pending
        case handled
        /// A bell: the command isn't possible here. A macro stops, but what
        /// it had already changed still arrives as `edit`.
        case rejected
        /// Undo, or redo, this many steps, then call `didUndo`.
        case undo(Int)
        case redo(Int)
        /// Esc in normal mode with nothing pending: the only key that may
        /// close the overlay or reject a proposal.
        case escapeInNormalMode
    }

    public var action: Action
    public var edit: VimEdit?
    /// The selection after the edit; nil leaves it alone. In normal mode the
    /// length is 0 and the block covers the character after it. In visual
    /// mode it is the selected text.
    public var selection: NSRange?
    /// The end that moves, in visual mode, else the selection's start. Keep
    /// this in view.
    public var cursor: Int
    public var undo: VimUndoStep?
    /// Only from `"+` and `"*`: put this on the Mac clipboard.
    public var clipboard: VimRegister?
    public var scroll: VimScrollRequest?
    /// Something to tell the user, in a few words.
    public var message: String?
    /// The text isn't the one this engine last knew: a change was made, or
    /// an edit refused, without telling it. A mistake in the editor, so
    /// assert that it is false. See ``VimEngine``.
    public var isOutOfStep = false

    public init(
        action: Action, edit: VimEdit? = nil, selection: NSRange? = nil, cursor: Int = 0,
        undo: VimUndoStep? = nil, clipboard: VimRegister? = nil, scroll: VimScrollRequest? = nil
    ) {
        self.action = action
        self.edit = edit
        self.selection = selection
        self.cursor = cursor
        self.undo = undo
        self.clipboard = clipboard
        self.scroll = scroll
    }
}
