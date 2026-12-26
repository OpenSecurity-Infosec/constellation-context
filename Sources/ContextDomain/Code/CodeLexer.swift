import Foundation

/// Reads one line at a time: its tokens, and the state the next line starts in.
///
/// It knows words and what surrounds them, not grammar. Where it has to guess,
/// it guesses so that a mistake ends with its line.
struct CodeLexer {
    /// A line is colored up to here; the rest of it is plain.
    static let longestLine = 10_000

    let language: CodeLanguage
    let units: [UInt16]
    let collects: Bool
    private(set) var tokens: [CodeToken] = []

    let words: CodeWords
    var state = CodeState()
    var at = 0
    var start = 0
    var end = 0
    /// Where a text or comment opened, until its token is written.
    private var opened: Int?
    /// The line ends in a backslash that joins the next one to it.
    private var isJoined = false
    /// Nothing closes a `/` or a `'` on this line, so don't look again.
    private var hasNoRegex = false
    private var hasNoQuote = false
    /// For each `(` on this line: does an `if` or `while` own it?
    private var parens: [Bool] = []
    private var lastWord = ""
    private var firstWord = ""

    init(language: CodeLanguage, units: [UInt16], collects: Bool) {
        self.language = language
        self.units = units
        self.collects = collects
        words = .of(language)
    }

    mutating func read(_ line: Range<Int>, from entry: CodeState) -> CodeState {
        state = entry
        // A byte order mark is not part of the first word.
        start = line.lowerBound + (line.lowerBound < line.upperBound && units[line.lowerBound] == 0xFEFF ? 1 : 0)
        at = start
        end = min(line.upperBound, start + Self.longestLine)
        let isCut = end < line.upperBound
        if isCut, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
        opened = nil
        isJoined = false
        hasNoRegex = false
        hasNoQuote = false
        parens.removeAll(keepingCapacity: true)
        lastWord = ""
        firstWord = ""

        if state.isInHeredoc {
            readHeredocLine()
        } else if language == .yaml {
            readYAML()
        } else {
            while at < end || opened != nil { readNext() }
        }
        // What the rest of a very long line does is unknown: assume nothing.
        return isCut ? entry : finish()
    }

    private mutating func finish() -> CodeState {
        if !isJoined {
            while let stack = state.stack, stack.endsWithLine { state.stack = stack.below }
            if language == .shell { state.isAfterValue = false }
            if !state.heredocs.isEmpty {
                if case .text = state.stack?.frame {} else { state.isInHeredoc = true }
            }
        }
        return state
    }

    private mutating func readNext() {
        switch state.stack?.frame {
        case .comment(let depth): readComment(depth)
        case .text(let text): readText(text)
        case .tag(let closing): readTag(closing: closing)
        case .children: readChildren()
        case .code(let hole): readCode(hole)
        default: readCode(nil)
        }
    }

    // MARK: Small tools

    func unit(_ offset: Int) -> UInt16 { offset < end ? units[offset] : 0 }
    func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }
    private func isDigit(_ unit: UInt16) -> Bool { unit >= 48 && unit <= 57 }
    private func isWordStart(_ unit: UInt16) -> Bool {
        (unit >= 97 && unit <= 122) || (unit >= 65 && unit <= 90) || unit == 95 || unit == 36 || unit >= 128
    }
    private func isWordPart(_ unit: UInt16) -> Bool { isWordStart(unit) || isDigit(unit) }

    /// The first place from `offset` that is not a space.
    func afterSpaces(_ offset: Int) -> Int {
        var offset = offset
        while offset < end, isSpace(units[offset]) { offset += 1 }
        return offset
    }

    func afterWord(_ offset: Int) -> Int {
        var offset = offset
        while offset < end, isWordPart(units[offset]) { offset += 1 }
        return offset
    }

    /// How many times `unit` stands at `offset`, up to `limit`.
    private func run(of unit: UInt16, at offset: Int, limit: Int = .max) -> Int {
        var count = 0
        while count < limit, offset + count < end, units[offset + count] == unit { count += 1 }
        return count
    }

    func string(_ from: Int, _ to: Int) -> String { String(decoding: units[from..<to], as: UTF16.self) }

    /// Writes a token up to `to` and goes there.
    mutating func take(_ kind: CodeTokenKind, to: Int) {
        let from = opened ?? at
        opened = nil
        at = to
        guard collects, to > from else { return }
        if kind == .punctuation, let last = tokens.last, last.kind == kind, last.range.upperBound == from {
            tokens[tokens.count - 1] = CodeToken(kind: kind, range: NSRange(location: last.range.location, length: to - last.range.location))
        } else {
            tokens.append(CodeToken(kind: kind, range: NSRange(location: from, length: to - from)))
        }
    }

    /// Past a backslash and the character after it.
    private func afterEscape(_ offset: Int) -> Int {
        min(end, offset + (UTF16.isLeadSurrogate(unit(offset + 1)) ? 3 : 2))
    }

    /// False if the code is nested too deeply to follow.
    @discardableResult
    mutating func push(_ frame: CodeFrame) -> Bool {
        guard (state.stack?.depth ?? 0) < CodeStack.deepest else { return false }
        state.stack = CodeStack(frame, on: state.stack)
        return true
    }

    mutating func pop() { state.stack = state.stack?.below }

    mutating func replaceTop(with frame: CodeFrame) {
        state.stack = CodeStack(frame, on: state.stack?.below)
    }

    /// Starts a text whose opening mark is `length` units long.
    mutating func open(_ text: CodeText, length: Int) {
        guard push(.text(text)) else { return take(.punctuation, to: at + length) }
        opened = at
        at += length
    }

    // MARK: Comments and texts

    private mutating func readComment(_ depth: Int) {
        var depth = depth
        var offset = at
        while offset < end {
            if units[offset] == 42, unit(offset + 1) == 47 {
                offset += 2
                depth -= 1
                if depth == 0 {
                    pop()
                    return take(.comment, to: offset)
                }
            } else if language == .swift, units[offset] == 47, unit(offset + 1) == 42 {
                offset += 2
                depth += 1
            } else {
                offset += 1
            }
        }
        take(.comment, to: end)
        replaceTop(with: .comment(depth: depth))
    }

    mutating func readText(_ text: CodeText) {
        var offset = at
        while offset < end {
            let here = units[offset]
            if here == text.quote, run(of: here, at: offset, limit: text.length) == text.length,
               run(of: 35, at: offset + text.length, limit: text.hashes) == text.hashes {
                let close = offset + text.length + text.hashes
                if language == .yaml, here == 39, unit(close) == 39 {
                    offset = close + 1
                    continue
                }
                pop()
                state.isAfterValue = true
                return take(isKey(before: close) ? .key : .string, to: close)
            }
            if here == 92, text.hasEscapes {
                let hashes = run(of: 35, at: offset + 1, limit: text.hashes)
                if hashes < text.hashes || (text.hole == .python && unit(offset + 1) == 123) {
                    offset += 1
                } else if text.hole == .python, !text.isRaw, unit(offset + 1) == 78, unit(offset + 2) == 123 {
                    // \N{EURO SIGN} is a character's name, not code.
                    offset = units[offset..<end].firstIndex(of: 125) ?? end
                } else if text.hole == .swift, unit(offset + 1 + hashes) == 40 {
                    return openHole(CodeHole(closer: 41), from: offset, length: 2 + hashes)
                } else {
                    if offset + 1 == end { isJoined = language != .swift && language != .json }
                    offset = afterEscape(offset + hashes)
                }
                continue
            }
            switch text.hole {
            case .script where here == 36 && unit(offset + 1) == 123:
                return openHole(CodeHole(closer: 125), from: offset, length: 2)
            case .python where here == 123:
                if unit(offset + 1) != 123 {
                    return openHole(CodeHole(kind: .python, closer: 125), from: offset, length: 1)
                }
                offset += 1
            case .shell where here == 96:
                return openHole(CodeHole(kind: .shell, closer: 96), from: offset, length: 1)
            case .shell where here == 36 && (unit(offset + 1) == 40 || unit(offset + 1) == 123):
                take(.string, to: offset)
                return readDollar(hole: nil)
            default: break
            }
            offset += 1
        }
        take(.string, to: end)
    }

    private mutating func openHole(_ hole: CodeHole, from offset: Int, length: Int) {
        take(.string, to: offset)
        if push(.code(hole)) {
            take(.punctuation, to: offset + length)
        } else {
            take(.string, to: offset + length)
        }
        state.isAfterValue = false
    }

    private func isKey(before offset: Int) -> Bool {
        guard language == .json || language == .yaml else { return false }
        let next = afterSpaces(offset)
        guard unit(next) == 58 else { return false }
        if language == .json || next + 1 >= end || isSpace(units[next + 1]) { return true }
        if case .flow = state.stack?.frame { return true }
        return false
    }

    // MARK: Code

    private mutating func readCode(_ hole: CodeHole?) {
        let here = units[at]
        if isSpace(here) { at += 1; return }
        if let hole, readEdge(of: hole, here) { return }
        if language == .shell { return readShell(hole) }

        switch here {
        case 47 where unit(at + 1) == 47 && language != .python:
            return take(.comment, to: end)
        case 47 where unit(at + 1) == 42 && language != .python:
            opened = at
            at += 2
            if !push(.comment(depth: 1)) { take(.comment, to: end) }
            return
        case 47:
            if let close = regexEnd() {
                state.isAfterValue = true
                return take(.string, to: close)
            }
        case 35 where language == .python:
            return take(.comment, to: end)
        case 35 where language == .swift:
            let hashes = run(of: 35, at: at)
            let next = unit(at + hashes)
            if next == 34 { return openSwiftText(hashes: hashes) }
            if next == 47, !state.isAfterValue {
                return open(CodeText(quote: 47, hashes: hashes, spansLines: true), length: hashes + 1)
            }
            return take(isWordStart(next) ? .keyword : .punctuation, to: afterWord(at + hashes))
        case 34 where language == .swift:
            return openSwiftText(hashes: 0)
        case 34,
             39 where language != .swift && language != .json:
            if language == .python { return openPythonText(prefix: 0) }
            return open(CodeText(quote: here), length: 1)
        case 96 where language == .swift:
            // `default` as a name.
            let close = afterWord(at + 1)
            state.isAfterValue = true
            return take(.plain, to: unit(close) == 96 ? close + 1 : at + 1)
        case 96 where language != .python && language != .json:
            return open(CodeText(quote: 96, hole: .script, spansLines: true), length: 1)
        case 60:
            if let name = tagNameEnd(), push(.tag(closing: false)) {
                take(.punctuation, to: at + 1)
                return take(.type, to: afterTypeArguments(name))
            }
        case 64 where isWordStart(unit(at + 1)):
            state.isAfterValue = false
            return take(.type, to: afterWord(at + 1))
        default: break
        }
        if isDigit(here) || (here == 46 && isDigit(unit(at + 1)) && !state.isAfterValue)
            || (here == 45 && language == .json && isDigit(unit(at + 1))) {
            return readNumber()
        }
        if isWordStart(here) { return readWord() }
        readPunctuation(here)
    }

    /// The end of the code inside a text, and the brackets that hide it.
    private mutating func readEdge(of hole: CodeHole, _ here: UInt16) -> Bool {
        if here == hole.closer, hole.depth == 0 {
            pop()
            take(.punctuation, to: at + 1)
            state.isAfterValue = true
            return true
        }
        var hole = hole
        let isPython = hole.kind == .python
        switch here {
        // f"{value:>10}": what follows the colon is text again.
        case 58 where isPython && hole.depth == 0:
            pop()
            take(.punctuation, to: at + 1)
            return true
        case 40 where isPython || hole.closer == 41, 91 where isPython, 123 where isPython || hole.kind == .plain && hole.closer == 125:
            hole.depth += 1
        case 41 where isPython || hole.closer == 41, 93 where isPython, 125 where isPython || hole.kind == .plain && hole.closer == 125:
            hole.depth = max(0, hole.depth - 1)
        default:
            return false
        }
        replaceTop(with: .code(hole))
        readPunctuation(here)
        return true
    }

    private mutating func openSwiftText(hashes: Int) {
        let isLong = run(of: 34, at: at + hashes, limit: 3) == 3
        // #"""# is a short text holding one quote.
        let length = isLong && !(hashes > 0 && run(of: 35, at: at + hashes + 3, limit: hashes) == hashes) ? 3 : 1
        open(CodeText(quote: 34, length: length, hashes: hashes, hole: .swift, spansLines: length == 3),
             length: hashes + length)
    }

    private mutating func openPythonText(prefix: Int) {
        let quote = units[at + prefix]
        let length = run(of: quote, at: at + prefix, limit: 3) == 3 ? 3 : 1
        let letters = string(at, at + prefix).lowercased()
        let hasHoles = letters.contains("f") || letters.contains("t")
        open(CodeText(quote: quote, length: length, isRaw: letters.contains("r"), hole: hasHoles ? .python : .none, spansLines: length == 3),
             length: prefix + length)
    }

    /// The end of a `/…/` that starts here, or nil if this divides.
    private mutating func regexEnd() -> Int? {
        guard language != .python, language != .json, !state.isAfterValue, !hasNoRegex else { return nil }
        if language == .swift, isSpace(unit(at + 1)) { return nil }
        var offset = at + 1
        var isInClass = false
        while offset < end {
            switch units[offset] {
            case 92: offset = afterEscape(offset); continue
            case 91: isInClass = true
            case 93: isInClass = false
            case 47 where !isInClass:
                if language == .swift, isSpace(units[offset - 1]) { return nil }
                return language == .swift ? offset + 1 : afterWord(offset + 1)
            default: break
            }
            offset += 1
        }
        hasNoRegex = true
        return nil
    }

    private mutating func readNumber() {
        var offset = at + 1
        let isHex = units[at] == 48 && (unit(offset) | 32) == 120
        while offset < end {
            let here = units[offset]
            let isSign = (here == 43 || here == 45) && !isHex && (units[offset - 1] | 32) == 101
            guard isWordPart(here) || ((here == 46 || isSign) && isDigit(unit(offset + 1))) else { break }
            offset += 1
        }
        state.isAfterValue = true
        take(.number, to: offset)
    }

    private mutating func readWord() {
        let close = afterWord(at)
        let next = unit(close)
        if language == .python, next == 34 || next == 39, close - at <= 2,
           ["r", "b", "u", "f", "t", "rb", "br", "rf", "fr", "rt", "tr"].contains(string(at, close).lowercased()) {
            return openPythonText(prefix: close - at)
        }
        let isFirst = firstWord.isEmpty
        // No word that matters is longer; a name can be as long as its line.
        let word = close - at <= 24 ? string(at, close) : "?"
        if isFirst { firstWord = word }
        let isProperty = at > start && units[at - 1] == 46 && !(at > start + 1 && units[at - 2] == 46)
        let isScript = language == .javascript || language == .typescript || language == .tsx
        // A label or key: `for:` in Swift, `type:` in TypeScript.
        let isLabel = next == 58 && word != "default" && (isScript || language == .swift)
        var isKeyword = !isProperty && !isLabel && words.keywords.contains(word)
        if isKeyword, words.sometimes.contains(word) {
            isKeyword = (language != .python || isFirst) && isUsedAsKeyword(before: close)
        }
        state.isAfterValue = !isKeyword || words.values.contains(word)
        lastWord = isKeyword ? word : ""
        if isKeyword {
            take(.keyword, to: close)
        } else if !isProperty, !isLabel, words.types.contains(word)
            || (language != .json && units[at] >= 65 && units[at] <= 90) {
            take(.type, to: close)
        } else {
            take(!isLabel && language != .json && isCalled(at: close) ? .function : .plain, to: close)
        }
    }

    /// A `(` stands right behind the name, or behind its `<Types>`.
    private func isCalled(at offset: Int) -> Bool {
        if unit(offset) == 40 { return true }
        guard unit(offset) == 60 else { return false }
        // Types are names, dots, commas and brackets: not `a<b && c>(d)`.
        var depth = 0
        for place in offset..<min(end, offset + 80) {
            switch units[place] {
            case 60: depth += 1
            case 62:
                depth -= 1
                if depth == 0 { return unit(place + 1) == 40 }
            case let here where isWordPart(here) || [32, 44, 46, 91, 93].contains(here): break
            default: return false
            }
        }
        return false
    }

    /// `type` in `type A = B`, but not in `type = 5`, `type(x)` or `a, type)`.
    private func isUsedAsKeyword(before offset: Int) -> Bool {
        let next = afterSpaces(offset)
        guard next < end else { return language != .python }
        switch units[next] {
        case 61, 44, 41, 46, 58, 59, 63, 93: return false   // = , ) . : ; ? ]
        case 40, 91: return next > offset || language == .swift   // ( [
        default: return true
        }
    }

    private mutating func readPunctuation(_ here: UInt16) {
        switch here {
        case 40:
            parens.append(["if", "while", "for", "with"].contains(lastWord))
            state.isAfterValue = false
        case 41:
            state.isAfterValue = !(parens.popLast() ?? false)
        case 93, 125:
            state.isAfterValue = true
        case 43 where unit(at + 1) == 43, 45 where unit(at + 1) == 45:
            // `a++ / b`: still after a value.
            return take(.punctuation, to: at + 2)
        case 33 where at > start && !isSpace(units[at - 1]) && unit(at + 1) != 61:
            break   // `a! / b`: still after a value.
        default:
            state.isAfterValue = false
        }
        lastWord = ""
        take(.punctuation, to: at + 1)
    }

    // MARK: JSX

    /// The end of the tag's name if JSX starts at this `<`.
    private func tagNameEnd() -> Int? {
        guard language == .tsx || language == .javascript, !state.isAfterValue else { return nil }
        let first = unit(at + 1)
        guard isWordStart(first) || first == 62 else { return nil }
        let close = afterName(at + 1)
        // What can follow a tag's name: a space, / > or the line's end.
        guard close == end || [32, 9, 47, 62].contains(units[close]) || afterTypeArguments(close) > close else { return nil }
        // Generics: <T = A>, <T extends A>, <T>(x: T) => …
        let next = afterSpaces(close)
        if unit(next) == 61 || string(at + 1, min(close, at + 6)) == "const" { return nil }
        if next > close, string(next, min(end, next + 8)) == "extends " { return nil }
        if unit(close) == 62, unit(close + 1) == 40, first >= 65, first <= 90 { return nil }
        return close
    }

    /// `a-b`, `a.b` and `a:b` are one name in JSX.
    private func afterName(_ offset: Int) -> Int {
        var offset = offset
        while offset < end, isWordPart(units[offset]) || [45, 46, 58].contains(units[offset]) { offset += 1 }
        return offset
    }

    /// Past the `<Row>` of `<Table<Row> …>`.
    private func afterTypeArguments(_ offset: Int) -> Int {
        guard language == .tsx, unit(offset) == 60 else { return offset }
        var depth = 0
        for place in offset..<end {
            if units[place] == 60 { depth += 1 }
            if units[place] == 62 { depth -= 1 }
            if depth == 0 { return place + 1 }
        }
        return offset
    }

    private mutating func readTag(closing: Bool) {
        let here = units[at]
        switch here {
        case 32, 9:
            at += 1
        case 47 where unit(at + 1) == 62:
            pop()
            state.isAfterValue = true
            take(.punctuation, to: at + 2)
        case 47 where unit(at + 1) == 47:
            take(.comment, to: end)
        case 47 where unit(at + 1) == 42:
            opened = at
            at += 2
            if !push(.comment(depth: 1)) { take(.comment, to: end) }
        case 62:
            if closing {
                pop()
                if case .children = state.stack?.frame { pop() }
                state.isAfterValue = true
            } else {
                replaceTop(with: .children)
            }
            take(.punctuation, to: at + 1)
        case 123:
            openHole(CodeHole(closer: 125), from: at, length: 1)
        case 34, 39:
            open(CodeText(quote: here, hasEscapes: false, spansLines: true), length: 1)
        default:
            let close = afterName(at)
            if close > at { take(.plain, to: close) } else { take(.punctuation, to: at + 1) }
        }
    }

    private mutating func readChildren() {
        var offset = at
        while offset < end, units[offset] != 123, units[offset] != 60 { offset += 1 }
        take(.plain, to: offset)
        guard offset < end else { return }
        if units[at] == 123 { return openHole(CodeHole(closer: 125), from: at, length: 1) }
        let isClosing = unit(at + 1) == 47
        let name = at + (isClosing ? 2 : 1)
        guard isClosing || isWordStart(unit(name)) || unit(name) == 62, push(.tag(closing: isClosing)) else {
            return take(.plain, to: at + 1)
        }
        take(.punctuation, to: name)
        take(.type, to: afterTypeArguments(afterName(name)))
    }

    // MARK: Shell

    private mutating func readHeredocLine() {
        guard let heredoc = state.heredocs.first else { return }
        let text = heredoc.dropsTabs ? start + run(of: 9, at: start) : start
        if units[text..<end].elementsEqual(heredoc.tag) {
            state.heredocs.removeFirst()
            state.isInHeredoc = !state.heredocs.isEmpty
        }
        at = afterSpaces(start)
        take(.string, to: end)
    }

    private mutating func readShell(_ hole: CodeHole?) {
        let here = units[at]
        let isPlainCode = hole?.kind != .parameter && hole?.kind != .arithmetic
        let isInside = state.stack != nil
        switch here {
        case 35 where isPlainCode && (at == start || isSpace(units[at - 1]) || [59, 124, 38, 40, 41, 96].contains(units[at - 1])):
            take(.comment, to: end)
        case 92:
            if at + 1 == end { isJoined = true } else { state.isAfterValue = true }
            take(.plain, to: afterEscape(at))
        case 39 where isPlainCode:
            open(CodeText(quote: 39, hasEscapes: false, spansLines: true), length: 1)
        case 39:
            // In "${a:-it's}" this is only an apostrophe.
            if !hasNoQuote, let close = units[(at + 1)..<end].firstIndex(of: 39) {
                take(.string, to: close + 1)
            } else {
                hasNoQuote = true
                take(.plain, to: at + 1)
            }
        case 34:
            open(CodeText(quote: 34, hole: .shell, spansLines: true), length: 1)
        case 36:
            readDollar(hole: hole)
        case 60 where isPlainCode && unit(at + 1) == 60:
            readHeredocStart()
        case 40 where isPlainCode && unit(at + 1) == 40 && !state.isAfterValue:
            openShellHole(CodeHole(kind: .arithmetic, closer: 41, depth: 1), length: 2)
        case 40 where isInside && isPlainCode:
            openShellHole(CodeHole(kind: .shell, closer: 41), length: 1)
        case 59, 124, 38, 40, 41, 96, 123, 125, 33:   // ; | & ( ) ` { } !
            state.isAfterValue = false
            take(.punctuation, to: at + 1)
        case 60, 62, 61, 91, 93:   // < > = [ ]
            state.isAfterValue = true
            take(.punctuation, to: at + 1)
        default:
            readShellWord()
        }
    }

    /// `$name`, `${…}`, `$(…)`, `$((…))` or `$'…'`. `hole` is the hole this
    /// `$` sits in, if any: a lone `$` just before its closer keeps the closer.
    private mutating func readDollar(hole: CodeHole?) {
        let next = unit(at + 1)
        switch next {
        case 123:
            openShellHole(CodeHole(kind: .parameter, closer: 125), length: 2)
        case 40 where unit(at + 2) == 40:
            openShellHole(CodeHole(kind: .arithmetic, closer: 41, depth: 1), length: 3)
        case 40 where state.stack != nil:
            openShellHole(CodeHole(kind: .shell, closer: 41), length: 2)
        case 40:
            state.isAfterValue = false
            take(.punctuation, to: at + 2)
        case 39:
            open(CodeText(quote: 39, spansLines: true), length: 2)
        case 34:
            // `$"`: only the `$` is taken here too; the quote is read next.
            take(.plain, to: at + 1)
        default:
            state.isAfterValue = true
            // A lone `$` at the end of a hole (`$}`, `$)`): take only the `$`
            // and leave the closer for `readEdge`, or the hole never closes.
            let atHoleEnd = hole.map { next == $0.closer } ?? false
            take(.plain, to: isWordStart(next) && next != 36 ? afterWord(at + 1)
                 : atHoleEnd ? at + 1
                 : min(end, at + (next > 32 && next < 128 ? 2 : 1)))
        }
    }

    private mutating func openShellHole(_ hole: CodeHole, length: Int) {
        push(.code(hole))
        state.isAfterValue = false
        take(.punctuation, to: at + length)
    }

    private mutating func readShellWord() {
        // Spaces, and ; | & ( ) < > ' " ` $ \ { } [ ] =
        var close = at + 1
        while close < end, units[close] > 32,
              ![59, 124, 38, 40, 41, 60, 62, 39, 34, 96, 36, 92, 123, 125, 91, 93, 61].contains(units[close]) { close += 1 }
        let word = close - at <= 24 ? string(at, close) : "?"
        let isAlone = close == end || units[close] <= 32 || [59, 41, 38, 124].contains(units[close])
        if firstWord.isEmpty { firstWord = word }
        let isListIn = word == "in" && ["for", "case", "select"].contains(firstWord)
        if isAlone, words.keywords.contains(word), isListIn || !state.isAfterValue {
            if state.stack != nil, word == "case" { push(.shellCase) }
            if word == "esac", case .shellCase = state.stack?.frame { pop() }
            state.isAfterValue = ["case", "for", "select", "function", "export", "local", "readonly", "declare",
                                  "typeset", "source", "in"].contains(word)
            return take(.keyword, to: close)
        }
        state.isAfterValue = true
        take(units[at..<close].allSatisfy(isDigit) ? .number : .plain, to: close)
    }

    private mutating func readHeredocStart() {
        if unit(at + 2) == 60 { return take(.punctuation, to: at + 3) }
        let dropsTabs = unit(at + 2) == 45
        take(.punctuation, to: at + (dropsTabs ? 3 : 2))
        at = afterSpaces(at)
        var tag: [UInt16] = []
        var quote: UInt16 = 0
        var close = at
        while close < end {
            let here = units[close]
            if quote != 0 {
                if here == quote { quote = 0 } else { tag.append(here) }
            } else if here == 39 || here == 34 {
                quote = here
            } else if here <= 32 || [59, 124, 38, 40, 41, 60, 62, 96].contains(here) {
                break
            } else if here != 92 {
                tag.append(here)
            }
            close += 1
        }
        guard !tag.isEmpty, quote == 0, state.heredocs.count < 8 else { return }
        state.heredocs.append(Heredoc(tag: tag, dropsTabs: dropsTabs))
        state.isAfterValue = true
        take(.string, to: close)
    }
}
