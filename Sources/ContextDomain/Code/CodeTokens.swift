import Foundation

/// The kind of one piece of code, for colouring. Ranges are UTF-16.
public enum CodeTokenKind: String, Sendable, Equatable, CaseIterable {
    case keyword, string, number, comment, key, type, punctuation, plain
}

/// One coloured piece of text. `range` is UTF-16, as `NSTextView` uses.
public struct CodeToken: Equatable, Sendable {
    public let kind: CodeTokenKind
    public let range: NSRange

    public init(kind: CodeTokenKind, range: NSRange) {
        self.kind = kind
        self.range = range
    }
}

/// Full tokenizing of a text. The editor normally uses `CodeHighlighter`
/// so an edit recolours only the lines whose state changed; this is the
/// same tokenizer run over every line, and the reference the incremental
/// results are tested against.
public enum CodeTokens {
    public static func tokenize(language: CodeLanguage, text: String) -> [CodeToken] {
        CodeHighlighter(language: language, text: text).tokens()
    }
}

struct RelToken: Equatable {
    var kind: CodeTokenKind
    var start: Int // UTF-16 offset from the line start
    var end: Int
}

enum EscapeMode: Equatable {
    case backslash
    case none
    case raw(hashes: Int)
    case yamlSingle
}

enum LexFrame: Equatable {
    case blockComment(nested: Bool)
    case string(end: [UInt16], escape: EscapeMode, carry: Bool)
    case template
    case templateExpression(braceDepth: Int)
    case yamlBlock(parentIndent: Int)
}

struct HeredocTag: Equatable {
    var word: [UInt16]
    var stripTabs: Bool
}

/// The small state carried from one line to the next.
struct LexState: Equatable {
    var frames: [LexFrame] = []
    var pendingHeredocs: [HeredocTag] = []

    static let initial = LexState()
}

struct LineLexResult {
    var tokens: [RelToken]
    var exitState: LexState
}

struct LineTokenizer {
    let language: CodeLanguage
    let units: [UInt16]

    private func matches(_ delimiter: [UInt16], at position: Int, limit: Int) -> Bool {
        guard position + delimiter.count <= limit else { return false }
        for k in delimiter.indices where units[position + k] != delimiter[k] { return false }
        return true
    }

    private func isDigit(_ unit: UInt16) -> Bool { (48...57).contains(unit) }
    private func isLetter(_ unit: UInt16) -> Bool {
        (65...90).contains(unit) || (97...122).contains(unit) || unit >= 128
    }
    private func isIdentStart(_ unit: UInt16) -> Bool {
        isLetter(unit) || unit == 95 || unit == 36 // _ $
    }
    private func isIdentPart(_ unit: UInt16) -> Bool {
        isLetter(unit) || isDigit(unit) || unit == 95 || unit == 36
    }
    private func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }

    private var keywords: Set<String> {
        switch language {
        case .swift:
            return ["associatedtype", "class", "defer", "if", "import", "init", "inout", "internal",
                    "let", "open", "operator", "override", "postfix", "prefix", "private", "precedencegroup",
                    "protocol", "public", "rethrows", "static", "struct", "subscript", "typealias", "var",
                    "break", "case", "continue", "default", "do", "else", "fallthrough", "for", "guard",
                    "in", "repeat", "return", "switch", "where", "while", "as", "false", "is", "nil",
                    "self", "Self", "super", "throws", "true", "try", "catch", "throw", "async", "await",
                    "actor", "enum", "extension", "final", "lazy", "mutating", "nonmutating", "optional",
                    "required", "weak", "unowned", "indirect", "some", "any", "macro", "borrowing", "consuming"]
        case .typescript, .tsx:
            return ["break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete",
                    "do", "else", "export", "extends", "false", "finally", "for", "function", "if", "import",
                    "in", "instanceof", "let", "new", "null", "return", "super", "switch", "this", "throw",
                    "true", "try", "typeof", "var", "void", "while", "with", "yield", "await", "async",
                    "static", "get", "set", "of", "from", "as", "enum", "abstract", "declare", "readonly",
                    "public", "private", "protected", "override", "satisfies", "infer", "keyof", "namespace",
                    "module", "implements", "interface", "type", "is", "undefined"]
        case .javascript:
            return ["break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete",
                    "do", "else", "export", "extends", "false", "finally", "for", "function", "if", "import",
                    "in", "instanceof", "let", "new", "null", "return", "super", "switch", "this", "throw",
                    "true", "try", "typeof", "var", "void", "while", "with", "yield", "await", "async",
                    "static", "get", "set", "of", "from", "as", "undefined"]
        case .python:
            return ["False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
                    "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
                    "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return",
                    "try", "while", "with", "yield", "match", "case"]
        case .shell:
            return ["if", "then", "else", "elif", "fi", "case", "esac", "for", "while", "until", "do",
                    "done", "in", "function", "select", "time", "coproc", "return", "exit", "export",
                    "local", "readonly", "declare", "typeset", "eval", "exec", "source"]
        case .yaml:
            return ["true", "false", "null", "True", "False", "Null", "TRUE", "FALSE", "NULL",
                    "yes", "no", "on", "off", "Yes", "No", "On", "Off", "YES", "NO", "ON", "OFF", "~"]
        case .json:
            return ["true", "false", "null"]
        }
    }

    private var typeWords: Set<String> {
        switch language {
        case .typescript, .tsx:
            return ["string", "number", "boolean", "any", "unknown", "void", "object", "symbol", "bigint", "never"]
        case .swift:
            return ["Int", "Double", "Float", "Bool", "String", "Character", "Void"]
        case .python:
            return ["int", "str", "float", "bool", "list", "dict", "set", "tuple", "object", "type"]
        default:
            return []
        }
    }

    private enum Prev: Equatable {
        case none, word(String), punctuation, string, number, keyword
    }

    /// Tokenizes one line (content range `lo..<hi`, break excluded) given
    /// the state at its start. Tokens are relative to `lo`.
    func lexLine(lo: Int, hi: Int, entry: LexState, lineNumber: Int) -> LineLexResult {
        var tokens: [RelToken] = []
        var state = entry
        func emit(_ kind: CodeTokenKind, _ from: Int, _ to: Int) {
            if to > from { tokens.append(RelToken(kind: kind, start: from - lo, end: to - lo)) }
        }
        func firstNonSpace(from: Int) -> Int {
            var i = from
            while i < hi, isSpace(units[i]) { i += 1 }
            return i
        }
        let indent = firstNonSpace(from: lo) - lo

        // A YAML block scalar swallows following indented lines.
        if language == .yaml, let frame = state.frames.last, case .yamlBlock(let parentIndent) = frame {
            let blank = firstNonSpace(from: lo) >= hi
            if blank || indent > parentIndent {
                let from = firstNonSpace(from: lo)
                emit(.string, from, hi)
                return LineLexResult(tokens: tokens, exitState: state)
            }
            state.frames.removeLast()
        }

        // A heredoc body line is string until the delimiter line.
        if language == .shell, let tag = state.pendingHeredocs.first {
            var from = lo
            if tag.stripTabs {
                while from < hi, units[from] == 9 { from += 1 }
            }
            var trimEnd = hi
            while trimEnd > from, isSpace(units[trimEnd - 1]) { trimEnd -= 1 }
            let trimmed = Array(units[from..<trimEnd])
            if trimmed.elementsEqual(tag.word) {
                state.pendingHeredocs.removeFirst()
                emit(.string, from, hi)
                // Anything after the delimiter still belongs to this line.
                return lexRestOfLineAfterHeredoc(state: state, tokens: tokens, lo: lo, hi: hi,
                                                  resumeAt: hi, lineNumber: lineNumber)
            }
            emit(.string, firstNonSpace(from: lo), hi)
            return LineLexResult(tokens: tokens, exitState: state)
        }

        return lexNormal(state: &state, initialTokens: tokens, lo: lo, hi: hi,
                         lineNumber: lineNumber)
    }

    private func lexRestOfLineAfterHeredoc(state: LexState, tokens: [RelToken], lo: Int, hi: Int,
                                           resumeAt: Int, lineNumber: Int) -> LineLexResult {
        // The delimiter line is fully consumed as the heredoc end.
        _ = resumeAt
        var next = state
        next.frames = next.frames.filter { frame in
            if case .string(_, _, let carry) = frame { return carry }
            return true
        }
        return LineLexResult(tokens: tokens, exitState: next)
        _ = lo
        _ = hi
        _ = lineNumber
    }

    private func lexNormal(state: inout LexState, initialTokens: [RelToken], lo: Int, hi: Int,
                           lineNumber: Int) -> LineLexResult {
        var tokens = initialTokens
        func emit(_ kind: CodeTokenKind, _ from: Int, _ to: Int) {
            if to > from { tokens.append(RelToken(kind: kind, start: from - lo, end: to - lo)) }
        }
        func emitStringToken(_ from: Int, _ to: Int) {
            var kind = CodeTokenKind.string
            if language == .json || language == .yaml {
                var p = to
                while p < hi, isSpace(units[p]) { p += 1 }
                if p < hi, units[p] == 58 {
                    if language == .json { kind = .key }
                    else if p + 1 >= hi || isSpace(units[p + 1]) || units[p + 1] == 123 || units[p + 1] == 91 { kind = .key }
                }
            }
            emit(kind, from, to)
        }
        let quote: UInt16 = 34, singleQuote: UInt16 = 39, backtick: UInt16 = 96
        var newHeredocs: [HeredocTag] = []
        var pendingTokenStart: Int?
        var prev: Prev = .none
        var lastPunct: UInt16 = 0
        var spaceBefore = true
        var i = lo
        let lineIndent = { () -> Int in
            var p = lo
            while p < hi, isSpace(units[p]) { p += 1 }
            return p - lo
        }()

        func finish() -> LineLexResult {
            var frames: [LexFrame] = []
            for frame in state.frames {
                if case .string(_, _, let carry) = frame, !carry { continue }
                frames.append(frame)
            }
            var exit = state
            exit.frames = frames
            exit.pendingHeredocs = state.pendingHeredocs + newHeredocs
            return LineLexResult(tokens: tokens, exitState: exit)
        }

        while i < hi {
            // Inside a carried frame: scan to its end on this line.
            if let top = state.frames.last {
                switch top {
                case .blockComment(let nested):
                    let start = pendingTokenStart ?? i
                    pendingTokenStart = nil
                    var j = i
                    var depth = 1
                    var closed: Int?
                    while j < hi {
                        if nested, j + 1 < hi, units[j] == 47, units[j + 1] == 42 { depth += 1; j += 2; continue }
                        if j + 1 < hi, units[j] == 42, units[j + 1] == 47 {
                            depth -= 1; j += 2
                            if depth == 0 { closed = j; break }
                            continue
                        }
                        j += 1
                    }
                    emit(.comment, start, closed ?? hi)
                    if closed != nil { state.frames.removeLast(); i = closed!; prev = .punctuation; spaceBefore = false }
                    else { i = hi }
                    continue
                case .string(let end, let escape, _):
                    let start = pendingTokenStart ?? i
                    pendingTokenStart = nil
                    var j = i
                    var closed: Int?
                    while j < hi {
                        if matches(end, at: j, limit: hi) {
                            closed = j + end.count
                            break
                        }
                        if escape == .backslash, units[j] == 92 { j = min(hi, j + 2); continue }
                        if case .raw(let hashes) = escape, units[j] == 92 {
                            var k = j + 1
                            var count = 0
                            while k < hi, units[k] == 35, count < hashes { k += 1; count += 1 }
                            if count == hashes { j = min(hi, k + 1); continue }
                        }
                        if escape == .yamlSingle, units[j] == singleQuote, j + 1 < hi, units[j + 1] == singleQuote {
                            j += 2; continue
                        }
                        j += 1
                    }
                    emitStringToken(start, closed ?? hi)
                    if closed != nil { state.frames.removeLast(); i = closed!; prev = .string; spaceBefore = false }
                    else { i = hi }
                    continue
                case .template:
                    let start = pendingTokenStart ?? i
                    pendingTokenStart = nil
                    var j = i
                    var closed: Int?
                    var interpolation: Int?
                    while j < hi {
                        if units[j] == 92 { j = min(hi, j + 2); continue }
                        if units[j] == backtick { closed = j + 1; break }
                        if units[j] == 36, j + 1 < hi, units[j + 1] == 123 { interpolation = j; break }
                        j += 1
                    }
                    if let interpolation {
                        emit(.string, start, interpolation + 2)
                        state.frames.append(.templateExpression(braceDepth: 0))
                        i = interpolation + 2
                        prev = .punctuation
                        spaceBefore = false
                        continue
                    }
                    emit(.string, start, closed ?? hi)
                    if closed != nil { state.frames.removeLast(); i = closed!; prev = .string; spaceBefore = false }
                    else { i = hi }
                    continue
                case .templateExpression, .yamlBlock:
                    break
                }
            }

            let unit = units[i]
            if isSpace(unit) { spaceBefore = true; i += 1; continue }

            // Braces inside a template interpolation.
            if let top = state.frames.last, case .templateExpression(let depth) = top {
                if unit == 123 {
                    state.frames[state.frames.count - 1] = .templateExpression(braceDepth: depth + 1)
                    emit(.punctuation, i, i + 1); i += 1; prev = .punctuation; lastPunct = unit; spaceBefore = false
                    continue
                }
                if unit == 125 {
                    if depth == 0 {
                        state.frames.removeLast()
                    } else {
                        state.frames[state.frames.count - 1] = .templateExpression(braceDepth: depth - 1)
                    }
                    emit(.punctuation, i, i + 1); i += 1; prev = .punctuation; lastPunct = unit; spaceBefore = false
                    continue
                }
            }

            // Comments.
            let slash: UInt16 = 47
            if unit == slash, i + 1 < hi, units[i + 1] == slash,
               language == .json || language == .javascript || language == .typescript
               || language == .tsx || language == .swift {
                emit(.comment, i, hi)
                i = hi
                continue
            }
            if unit == slash, i + 1 < hi, units[i + 1] == 42,
               language != .yaml && language != .shell && language != .python {
                state.frames.append(.blockComment(nested: language == .swift))
                pendingTokenStart = i
                i += 2
                continue
            }
            if unit == 35 { // #
                var isComment = false
                switch language {
                case .python: isComment = true
                case .shell: isComment = spaceBefore || [59, 124, 38, 40].contains(lastPunct)
                case .yaml: isComment = spaceBefore || prev == .none
                default: break
                }
                if isComment {
                    emit(.comment, i, hi)
                    i = hi
                    continue
                }
            }

            // Regex literal in JS/TS when a value cannot precede it.
            if unit == slash, language == .javascript || language == .typescript || language == .tsx {
                let regexAllowed: Bool
                switch prev {
                case .none, .punctuation: regexAllowed = true
                case .keyword: regexAllowed = true
                default: regexAllowed = false
                }
                if regexAllowed {
                    var j = i + 1
                    var inClass = false
                    var closed: Int?
                    while j < hi {
                        if units[j] == 92 { j = min(hi, j + 2); continue }
                        if units[j] == 91 { inClass = true }
                        if units[j] == 93 { inClass = false }
                        if units[j] == slash, !inClass { closed = j + 1; break }
                        if units[j] == 10 { break }
                        j += 1
                    }
                    if let closed {
                        var end = closed
                        while end < hi, isLetter(units[end]) || isDigit(units[end]) { end += 1 }
                        emit(.string, i, end)
                        i = end; prev = .string; spaceBefore = false
                        continue
                    }
                }
            }

            // String and template starts.
            if let opened = stringStart(at: i, hi: hi, lineStart: lo) {
                state.frames.append(opened.frame)
                pendingTokenStart = opened.tokenStart
                i = opened.afterOpen
                continue
            }

            // Shell heredoc.
            if language == .shell, unit == 60, i + 1 < hi, units[i + 1] == 60,
               !(i + 2 < hi && units[i + 2] == 60) {
                var j = i + 2
                var strip = false
                if j < hi, units[j] == 45 { strip = true; j += 1 }
                while j < hi, isSpace(units[j]) { j += 1 }
                let wordStart = j
                var word: [UInt16] = []
                var wordEnd = j
                if j < hi, units[j] == singleQuote || units[j] == quote {
                    let q = units[j]
                    j += 1
                    let innerStart = j
                    while j < hi, units[j] != q { j += 1 }
                    word = Array(units[innerStart..<j])
                    if j < hi { j += 1 }
                    wordEnd = j
                } else {
                    while j < hi, isIdentPart(units[j]) { word.append(units[j]); j += 1 }
                    wordEnd = j
                }
                if !word.isEmpty {
                    emit(.punctuation, i, i + 2)
                    emit(.string, wordStart, wordEnd)
                    newHeredocs.append(HeredocTag(word: word, stripTabs: strip))
                    i = wordEnd; prev = .string; spaceBefore = false
                    continue
                }
            }

            // YAML block scalar start.
            if language == .yaml, unit == 124 || unit == 62,
               prev == .none || lastPunct == 58 || lastPunct == 45 {
                var j = i + 1
                if j < hi, units[j] == 43 || units[j] == 45 { j += 1 }
                if j < hi, isDigit(units[j]) { j += 1 }
                var k = j
                while k < hi, isSpace(units[k]) { k += 1 }
                if k >= hi || units[k] == 35 {
                    emit(.punctuation, i, j)
                    state.frames.append(.yamlBlock(parentIndent: lineIndent))
                    i = j; prev = .punctuation; lastPunct = unit; spaceBefore = false
                    continue
                }
            }

            // Numbers.
            if isDigit(unit) || (unit == 45 && i + 1 < hi && isDigit(units[i + 1]))
                || (unit == 46 && i + 1 < hi && isDigit(units[i + 1])
                                 && language != .yaml && language != .shell && language != .json) {
                let start = i
                if units[i] == 45 { i += 1 }
                if unit == 48, i + 1 < hi, units[i + 1] == 120 || units[i + 1] == 88 || units[i + 1] == 98 || units[i + 1] == 111 {
                    i += 2
                    while i < hi, isDigit(units[i]) || (65...70).contains(units[i]) || (97...102).contains(units[i]) || units[i] == 95 { i += 1 }
                } else {
                    while i < hi {
                        if isDigit(units[i]) || units[i] == 95 { i += 1; continue }
                        if units[i] == 46, i + 1 < hi, isDigit(units[i + 1]) { i += 1; continue }
                        if units[i] == 101 || units[i] == 69 {
                            var k = i + 1
                            if k < hi, units[k] == 43 || units[k] == 45 { k += 1 }
                            if k < hi, isDigit(units[k]) { i = k; continue }
                        }
                        break
                    }
                    // Letter suffixes such as 1.5f, 10L, 3j.
                    while i < hi, isLetter(units[i]) && !isSpace(units[i]) { i += 1 }
                }
                emit(.number, start, i)
                prev = .number; spaceBefore = false
                continue
            }

            // Words.
            if isIdentStart(unit) {
                let start = i
                while i < hi, isIdentPart(units[i]) { i += 1 }
                if language == .python {
                    // String prefix handled in stringStart via lookahead.
                }
                if language == .shell {
                    while i < hi, shellWordExtra(units[i]) { i += 1 }
                }
                let word = String(decoding: units[start..<i], as: UTF16.self)
                let kind: CodeTokenKind
                if keywords.contains(word) {
                    kind = .keyword
                    prev = .keyword
                } else if typeWords.contains(word) {
                    kind = .type
                    prev = .word(word)
                } else if (language == .swift || language == .typescript || language == .tsx
                           || language == .javascript || language == .python),
                          let first = word.utf16.first, (65...90).contains(first) {
                    kind = .type
                    prev = .word(word)
                } else {
                    kind = .plain
                    prev = .word(word)
                }
                // YAML bare key: a word followed by ": " or a trailing ":".
                if language == .yaml, kind == .plain {
                    var p = i
                    while p < hi, units[p] == 32 { p += 1 }
                    if p < hi, units[p] == 58, (p + 1 >= hi || isSpace(units[p + 1])) {
                        emit(.key, start, i)
                        spaceBefore = false
                        continue
                    }
                }
                emit(kind, start, i)
                spaceBefore = false
                continue
            }

            // Punctuation (one run, stopping before quotes and comments).
            let start = i
            i += 1
            while i < hi {
                let c = units[i]
                if isSpace(c) || isIdentStart(c) || isDigit(c) { break }
                if c == quote || c == singleQuote || c == backtick { break }
                if c == slash, i + 1 < hi, units[i + 1] == slash || units[i + 1] == 42 { break }
                if language == .swift, c == 35, swiftHashIsStringStart(at: i, hi: hi) { break }
                if c == 35, language == .python || language == .shell || language == .yaml { break }
                i += 1
            }
            lastPunct = units[i - 1]
            emit(.punctuation, start, i)
            prev = .punctuation
            spaceBefore = false
        }
        _ = lineNumber
        return finish()
    }

    private func shellWordExtra(_ unit: UInt16) -> Bool {
        // Path and assignment characters that stay inside one shell word.
        if isIdentPart(unit) { return true }
        return [45, 46, 47, 58, 61, 43, 126, 37, 64, 35, 42, 63, 44].contains(unit)
    }

    private func swiftHashIsStringStart(at position: Int, hi: Int) -> Bool {
        var j = position
        while j < hi, units[j] == 35 { j += 1 }
        return j < hi && units[j] == 34
    }

    private struct StringOpen {
        var frame: LexFrame
        var afterOpen: Int
        var tokenStart: Int
    }

    private func stringStart(at position: Int, hi: Int, lineStart: Int) -> StringOpen? {
        let quote: UInt16 = 34
        let singleQuote: UInt16 = 39
        let backtick: UInt16 = 96
        func triple(at p: Int) -> Bool {
            p + 2 < hi && units[p] == units[p + 1] && units[p] == units[p + 2]
        }
        switch language {
        case .json:
            guard units[position] == quote else { return nil }
            return StringOpen(frame: .string(end: [quote], escape: .backslash, carry: false),
                              afterOpen: position + 1, tokenStart: position)
        case .javascript, .typescript, .tsx:
            if units[position] == backtick {
                return StringOpen(frame: .template, afterOpen: position + 1, tokenStart: position)
            }
            guard units[position] == quote || units[position] == singleQuote else { return nil }
            return StringOpen(frame: .string(end: [units[position]], escape: .backslash, carry: false),
                              afterOpen: position + 1, tokenStart: position)
        case .swift:
            var hashes = 0
            var j = position
            while j < hi, units[j] == 35 { j += 1; hashes += 1 }
            if hashes > 0 || units[position] == quote {
                guard j < hi, units[j] == quote else { return nil }
                let escape: EscapeMode = hashes > 0 ? .raw(hashes: hashes) : .backslash
                if triple(at: j) {
                    var end = [quote, quote, quote]
                    end += Array(repeating: 35, count: hashes)
                    return StringOpen(frame: .string(end: end, escape: escape, carry: true),
                                      afterOpen: j + 3, tokenStart: position)
                }
                var end = [quote]
                end += Array(repeating: 35, count: hashes)
                return StringOpen(frame: .string(end: end, escape: escape, carry: false),
                                  afterOpen: j + 1, tokenStart: position)
            }
            return nil
        case .python:
            // Optional prefix letters directly before the quote.
            var j = position
            var prefix: [UInt16] = []
            if units[position] != quote, units[position] != singleQuote {
                while j < hi, isLetter(units[j]), prefix.count < 3 {
                    prefix.append(units[j])
                    j += 1
                }
                let word = String(decoding: prefix, as: UTF16.self).lowercased()
                let validPrefixes: Set<String> = ["r", "b", "u", "f", "rb", "br", "rf", "fr", "ur"]
                guard validPrefixes.contains(word), j < hi,
                      units[j] == quote || units[j] == singleQuote else { return nil }
            }
            let word = String(decoding: prefix, as: UTF16.self).lowercased()
            let escape: EscapeMode = word.contains("r") ? .none : .backslash
            let q = units[j]
            if triple(at: j) {
                return StringOpen(frame: .string(end: [q, q, q], escape: escape, carry: true),
                                  afterOpen: j + 3, tokenStart: position)
            }
            return StringOpen(frame: .string(end: [q], escape: escape, carry: false),
                              afterOpen: j + 1, tokenStart: position)
        case .yaml:
            if units[position] == quote {
                return StringOpen(frame: .string(end: [quote], escape: .backslash, carry: true),
                                  afterOpen: position + 1, tokenStart: position)
            }
            if units[position] == singleQuote {
                return StringOpen(frame: .string(end: [singleQuote], escape: .yamlSingle, carry: true),
                                  afterOpen: position + 1, tokenStart: position)
            }
            return nil
        case .shell:
            if units[position] == singleQuote {
                return StringOpen(frame: .string(end: [singleQuote], escape: .none, carry: true),
                                  afterOpen: position + 1, tokenStart: position)
            }
            if units[position] == quote {
                return StringOpen(frame: .string(end: [quote], escape: .backslash, carry: true),
                                  afterOpen: position + 1, tokenStart: position)
            }
            if units[position] == backtick {
                return StringOpen(frame: .string(end: [backtick], escape: .backslash, carry: true),
                                  afterOpen: position + 1, tokenStart: position)
            }
            return nil
        }
    }
}
