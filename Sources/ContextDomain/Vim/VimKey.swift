import Foundation

/// One key press delivered to ``VimEngine``. The caller translates a
/// platform event into this value; the engine never sees raw strings.
public struct VimKeyEvent: Equatable, Sendable {
    public enum Key: Equatable, Sendable {
        case character(Character)
        case escape
        case enter
        case backspace
        case deleteForward
        case tab
        case leftArrow
        case rightArrow
        case upArrow
        case downArrow
        case home
        case end
        case pageUp
        case pageDown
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
    public static let backspace = VimKeyEvent(key: .backspace)
    public static let tab = VimKeyEvent(key: .tab)

    public var character: Character? {
        if case .character(let c) = key { return c }
        return nil
    }

    public var isEscapeKey: Bool {
        key == .escape || (control && character == "[")
    }
}

/// One replacement the caller applies to the text. Ranges are UTF-16
/// offsets (as NSTextView uses) referring to the text produced by the
/// preceding edits in the same effect: edits apply in order.
public struct VimEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

public enum VimSearchDirection: Equatable, Sendable {
    case forward
    case backward
}

/// State while a `/` or `?` prompt collects its pattern. The caller
/// shows this somewhere quiet; the pattern never enters the text.
public struct VimSearchPrompt: Equatable, Sendable {
    public var direction: VimSearchDirection
    public var text: String

    public init(direction: VimSearchDirection, text: String) {
        self.direction = direction
        self.text = text
    }
}

public enum VimScrollRequest: Equatable, Sendable {
    /// Reveal this UTF-16 range in the viewport (H, M, L, gg, G, search).
    case reveal(NSRange)
    /// Scroll by this many lines (Ctrl-d is positive, Ctrl-u negative).
    case scrollLines(Int)
}

/// Clipboard access, injected by the caller as a plain value.
///
/// The engine never touches the system pasteboard (or any pasteboard).
/// The editor connector passes closures backed by the real pasteboard
/// in the app; tests pass a fake recorder, so no test reads or writes
/// the user's clipboard or clipboard history.
public struct VimClipboardIO: Sendable {
    /// Current clipboard text, or `nil` when it holds none. Called by
    /// the engine before a key so `\"+p` sees external copies.
    public var read: @Sendable () -> String?
    /// Stores `text` as the clipboard content. Called only for
    /// `\"+`/`\"*` writes; plain yanks and deletes never reach it.
    public var write: @Sendable (String) -> Void

    public init(
        read: @escaping @Sendable () -> String?,
        write: @escaping @Sendable (String) -> Void
    ) {
        self.read = read
        self.write = write
    }
}

public enum VimUndoGroup: Equatable, Sendable {
    /// All edits in this effect are a single undo step (one command).
    case singleCommand
    /// Part of one insert/replace session: the caller groups every edit
    /// and pass-through keystroke of the session into one undo step.
    case insertSession
    /// No edits.
    case none
}

/// What one key produced. One struct rather than the draft enum because
/// a key can need several things at once, e.g. `"+dd` edits the text
/// and writes the clipboard.
public struct VimEffect: Equatable, Sendable {
    public enum Disposition: Equatable, Sendable {
        /// Not a Vim key here: the text view handles it as usual
        /// (typing in insert mode, arrow keys, command shortcuts).
        case passThrough
        /// Vim handled the key and is waiting for more (after `d`, `ci`...).
        case pending
        /// Vim handled the key; nothing above applies.
        case handled
        /// Vim refused the key (failed motion, limit reached). A bell.
        case rejected
        /// The caller undoes one group.
        case undo
        /// The caller redoes one group.
        case redo
        /// Esc in normal mode with nothing pending. The caller may close
        /// the overlay or reject an AI proposal.
        case escapeInNormalMode
    }

    public var disposition: Disposition
    /// Edits to apply in order, each range against the text left by the
    /// previous edits. Empty for pure movement or prompts.
    public var edits: [VimEdit]
    /// New selection (UTF-16). `nil` leaves the selection unchanged.
    public var selection: NSRange?
    /// Text to put on the system clipboard (only `"+` writes reach it).
    public var clipboardWrite: String?
    /// Non-nil while a search prompt is collecting a pattern.
    public var searchPrompt: VimSearchPrompt?
    /// Viewport request for Ctrl-d/Ctrl-u/H/M/L/search jumps.
    public var scroll: VimScrollRequest?
    public var undoGroup: VimUndoGroup

    public init(
        disposition: Disposition,
        edits: [VimEdit] = [],
        selection: NSRange? = nil,
        clipboardWrite: String? = nil,
        searchPrompt: VimSearchPrompt? = nil,
        scroll: VimScrollRequest? = nil,
        undoGroup: VimUndoGroup = .none
    ) {
        self.disposition = disposition
        self.edits = edits
        self.selection = selection
        self.clipboardWrite = clipboardWrite
        self.searchPrompt = searchPrompt
        self.scroll = scroll
        self.undoGroup = undoGroup
    }

    public static var passThrough: VimEffect {
        VimEffect(disposition: .passThrough, clipboardWrite: nil, undoGroup: .insertSession)
    }

    public static var none: VimEffect {
        VimEffect(disposition: .handled, clipboardWrite: nil)
    }

    public static var rejected: VimEffect {
        VimEffect(disposition: .rejected, clipboardWrite: nil)
    }
}

/// A register's content. `linewise` changes how `p` pastes.
public struct VimRegister: Equatable, Sendable {
    public var text: String
    public var linewise: Bool

    public init(text: String, linewise: Bool = false) {
        self.text = text
        self.linewise = linewise
    }
}

public enum VimMode: Equatable, Sendable {
    case normal
    case insert
    case visual
    case visualLine
    /// `R`: typed characters replace instead of inserting.
    case replace
}
