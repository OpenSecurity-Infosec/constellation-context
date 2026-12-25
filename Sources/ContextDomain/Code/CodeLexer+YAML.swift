import Foundation

extension CodeLexer {
    /// YAML is read by its indentation: quotes, `#` and `|` mean something only
    /// where a value starts, so an apostrophe in a sentence is only a letter.
    mutating func readYAML() {
        let first = afterSpaces(start)
        let indent = first - start
        if first < end { endFrames(at: indent, first: units[first]) }
        if case .block = state.stack?.frame { return take(.string, to: end) }

        // The column of the key or dash that owns the value being read.
        var owner = indent - 1
        if indent == 0, end - start >= 3, ["---", "..."].contains(string(start, start + 3)),
           start + 3 == end || isSpace(units[start + 3]) {
            take(.punctuation, to: start + 3)
            owner = -1
        }
        while true {
            if case .text(let text) = state.stack?.frame { readText(text) }
            at = afterSpaces(at)
            guard at < end else { return }
            readYAMLNode(owner: &owner)
        }
    }

    /// Texts and brackets end at a line indented no more than their owner.
    private mutating func endFrames(at indent: Int, first: UInt16) {
        while true {
            switch state.stack?.frame {
            case .block(let owner) where indent <= max(owner, 0): pop()
            case .text(let text) where indent <= max(text.indent, 0): pop()
            case .flow(let owner, _) where indent <= max(owner, 0) && first != 93 && first != 125: pop()
            default: return
            }
        }
    }

    private mutating func readYAMLNode(owner: inout Int) {
        let here = units[at]
        let column = at - start
        let next = at + 1 < end ? units[at + 1] : 32
        var isInFlow = false
        if case .flow = state.stack?.frame { isInFlow = true }

        switch here {
        case 35 where at == start || isSpace(units[at - 1]):
            return take(.comment, to: end)
        case 45 where isSpace(next) && !isInFlow, 63 where isSpace(next):
            owner = column
            return take(.punctuation, to: at + 1)
        case 58 where isSpace(next) || isInFlow:
            return take(.punctuation, to: at + 1)
        case 38, 33, 42:   // &anchor !tag *alias
            var close = at + 1
            while close < end, !isSpace(units[close]), !(isInFlow && isFlowMark(units[close])) { close += 1 }
            return take(.type, to: close)
        case 124, 62:
            var close = at + 1
            while close < end, units[close] == 43 || units[close] == 45 || (48...57).contains(units[close]) { close += 1 }
            let rest = afterSpaces(close)
            if rest == end || (rest > close && units[rest] == 35) {
                push(.block(indent: owner))
                return take(.punctuation, to: close)
            }
        case 34, 39:
            let opening = at
            open(CodeText(quote: here, hasEscapes: here == 34, spansLines: true, indent: owner), length: 1)
            if case .text(let text) = state.stack?.frame { readText(text) }
            if unit(afterSpaces(at)) == 58 { owner = opening - start }
            return
        case 91, 123:
            if case .flow(let indent, let depth) = state.stack?.frame {
                replaceTop(with: .flow(indent: indent, depth: depth + 1))
            } else {
                push(.flow(indent: owner, depth: 1))
            }
            return take(.punctuation, to: at + 1)
        case 93, 125, 44:
            if here != 44, case .flow(let indent, let depth) = state.stack?.frame {
                if depth == 1 { pop() } else { replaceTop(with: .flow(indent: indent, depth: depth - 1)) }
            }
            return take(.punctuation, to: at + 1)
        default: break
        }

        // A plain value goes on to `: `, ` #`, or a bracket or comma inside [ ].
        var close = at + 1
        while close < end {
            let unit = units[close]
            if unit == 58, close + 1 == end || isSpace(units[close + 1]) || (isInFlow && isFlowMark(units[close + 1])) { break }
            if unit == 35, isSpace(units[close - 1]) { break }
            if isInFlow, isFlowMark(unit) { break }
            close += 1
        }
        let isKey = close < end && units[close] == 58
        while isSpace(units[close - 1]) { close -= 1 }
        if isKey {
            owner = column
            return take(.key, to: close)
        }
        let word = close - at <= 64 ? string(at, close) : "?"
        let isNumber = Double(word) != nil && word.utf8.contains { (48...57).contains($0) }
        take(words.keywords.contains(word) ? .keyword : isNumber ? .number : .plain, to: close)
    }

    private func isFlowMark(_ unit: UInt16) -> Bool { [44, 91, 93, 123, 125].contains(unit) }
}
