/// What a line of code can start inside of.
enum CodeFrame: Equatable {
    /// A block comment. Swift counts the ones inside it.
    case comment(depth: Int)
    case text(CodeText)
    /// Code inside a text (`${ }`, `\( )`, `$( )`) or inside JSX braces.
    case code(CodeHole)
    /// `case … esac` inside `$( )`, where a pattern's `)` closes nothing.
    case shellCase
    /// JSX: inside `<a …>` or `</a>`, and between the two.
    case tag(closing: Bool)
    case children
    /// A YAML `|` or `>` text: every line indented more than `indent`.
    case block(indent: Int)
    /// YAML's `[ ]` and `{ }`.
    case flow(indent: Int, depth: Int)
}

struct CodeText: Equatable {
    enum Hole { case none, script, swift, python, shell }
    var quote: UInt16
    /// 3 for `"""`.
    var length = 1
    /// Swift's `#"…"#`.
    var hashes = 0
    var hasEscapes = true
    /// Python's `r"…"`.
    var isRaw = false
    var hole = Hole.none
    /// False: an unfinished one ends with its line.
    var spansLines = false
    /// YAML: a line indented no more than this ends it.
    var indent = -1
}

struct CodeHole: Equatable {
    enum Kind { case plain, python, shell, parameter, arithmetic }
    var kind = Kind.plain
    var closer: UInt16
    var depth = 0
}

/// Frames, innermost first. Lines share them, so a line costs no copy.
final class CodeStack: Sendable {
    /// Deeper code than this keeps the colors of its surroundings.
    static let deepest = 200

    let frame: CodeFrame
    let below: CodeStack?
    let depth: Int
    /// True if this frame or one below must end with its line.
    let endsWithLine: Bool

    init(_ frame: CodeFrame, on below: CodeStack?) {
        self.frame = frame
        self.below = below
        depth = (below?.depth ?? 0) + 1
        let isShort = switch frame {
        case .text(let text): !text.spansLines
        case .code(let hole): hole.kind == .parameter || hole.kind == .arithmetic
        default: false
        }
        // A text that spans lines keeps the hole below it open too: a quote
        // inside `${…}` may close on a later line.
        if case .text(let text) = frame, text.spansLines {
            endsWithLine = false
        } else {
            endsWithLine = isShort || below?.endsWithLine == true
        }
    }
}

struct Heredoc: Equatable {
    var tag: [UInt16]
    var dropsTabs: Bool
}

/// Everything one line hands to the next.
struct CodeState: Equatable {
    var stack: CodeStack?
    var heredocs: [Heredoc] = []
    /// True once the lines are the first heredoc's own text.
    var isInHeredoc = false
    /// True after a value, where `/` divides and `<` compares. In shell: after
    /// a command's first word, where `if` and `done` are only words.
    var isAfterValue = false

    static func == (a: CodeState, b: CodeState) -> Bool {
        guard a.isAfterValue == b.isAfterValue, a.isInHeredoc == b.isInHeredoc,
              a.stack?.depth == b.stack?.depth, a.heredocs == b.heredocs else { return false }
        var x = a.stack
        var y = b.stack
        while let p = x, let q = y, p !== q {
            guard p.frame == q.frame else { return false }
            x = p.below
            y = q.below
        }
        return true
    }
}
