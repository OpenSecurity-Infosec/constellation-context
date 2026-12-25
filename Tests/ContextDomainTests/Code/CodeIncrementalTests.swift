import ContextDomain
import Foundation
import Testing

@Suite struct CodeIncrementalTests {
    /// Seeded splitter: edits are reproducible, seed printed on failure.
    struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(max(1, bound))) }
    }

    let corpora: [(CodeLanguage, String)] = [
        (.json, "{\"name\": \"example\", \"items\": [1, 2.5, true, null], \"nested\": {\"a\": \"b\\n\"}}\n{\"second\": [[]]}\n"),
        (.typescript, "interface Box { v: number }\nconst f = (x: string): string => `v ${x}`;\n/* block\ncomment */\nlet r = /a\\/b/gi;\n"),
        (.tsx, "const el = <div className=\"a\">{items.map(i => <li key={i}>{i}</li>)}</div>;\nconst g = `t ${x}`;\n"),
        (.javascript, "const s = `a ${fn({ k: `in ${y}` })} b`;\nlet q = a / b;\n// tail\nlet t = \"x\";\n"),
        (.swift, "let s = \"\"\"\nmulti \\(x)\n\"\"\"\n/* outer /* inner */ done */\nlet raw = #\"a \"q\" b\"#\nfunc f() -> Int { 42 }\n"),
        (.python, "def f(x):\n    s = '''\nbody {x}\n'''\n    return f\"v {x}\"  # tail\nr = r\"a\\nb\"\n"),
        (.yaml, "name: example\nblock: |\n  first\n  second\nlist:\n  - a\n  - b\nflag: true\n"),
        (.shell, "#!/bin/sh\ncat <<EOF\nbody $HOME\nEOF\necho \"hi\" # tail\nx=$(date)\n"),
    ]

    @Test func twentyThousandRandomEditsMatchFullTokenize() {
        let seed: UInt64 = 0xC17E_2026_1225_0001
        var rng = RNG(state: seed)
        let replacements = ["", "x", "42", "\"s\"", "\n", "/*", "*/", "`", "#", ":", "😀", "let ", "   ", "\\", "${y}", "EOF", "|", "'''", "\"\"\""]
        var totalEdits = 0
        for (language, corpus) in corpora {
            var highlighter = CodeHighlighter(language: language, text: corpus)
            var shadow = Array(corpus.utf16)
            let editsPerLanguage = 2500
            for edit in 0..<editsPerLanguage {
                // Valid UTF-16 offsets only: never between surrogate pairs.
                var valid: [Int] = [0]
                for index in shadow.indices {
                    let previous = shadow[index]
                    if index + 1 < shadow.count, (0xD800...0xDBFF).contains(previous) {
                        valid.append(index + 2)
                        continue
                    }
                    if !(0xDC00...0xDFFF).contains(previous) { valid.append(index + 1) }
                }
                let at = valid[rng.below(valid.count)]
                var maxLength = shadow.count - at
                // Keep the end on a boundary too.
                while maxLength > 0 {
                    let end = at + maxLength
                    if end >= shadow.count { break }
                    if (0xD800...0xDBFF).contains(shadow[end - 1]), (0xDC00...0xDFFF).contains(shadow[end]) {
                        maxLength -= 1
                    } else { break }
                }
                var length = maxLength == 0 ? 0 : rng.below(min(6, maxLength) + 1)
                while length > 0 {
                    let end = at + length
                    if end < shadow.count, (0xD800...0xDBFF).contains(shadow[end - 1]),
                       (0xDC00...0xDFFF).contains(shadow[end]) { length -= 1 } else { break }
                }
                let replacement = replacements[rng.below(replacements.count)]
                let range = NSRange(location: at, length: length)
                highlighter.applyEdit(range: range, replacement: replacement)
                shadow.replaceSubrange(at..<(at + length), with: Array(replacement.utf16))
                totalEdits += 1
                if edit % 97 == 0 || edit == editsPerLanguage - 1 {
                    let fresh = CodeTokens.tokenize(language: language, text: highlighter.text)
                    #expect(highlighter.text.utf16.elementsEqual(shadow),
                            "\(language) text diverged, seed \(seed), edit \(edit)")
                    #expect(highlighter.tokens() == fresh,
                            "\(language) tokens diverged, seed \(seed), edit \(edit)")
                }
            }
            let fresh = CodeTokens.tokenize(language: language, text: highlighter.text)
            #expect(highlighter.tokens() == fresh, "\(language) final tokens diverged, seed \(seed)")
        }
        #expect(totalEdits == 20_000)
    }

    @Test func middleEditOfLargeJSONRecolorsFewLines() {
        var text = "{\n"
        for i in 0..<2000 { text += "\"key\(i)\": \(i),\n" }
        text += "\"last\": true\n}"
        var highlighter = CodeHighlighter(language: .json, text: text)
        let middle = text.utf16.count / 2
        // Move to a digit inside a value on that line.
        var at = middle
        let units = Array(text.utf16)
        while at < units.count, !(48...57).contains(units[at]) { at += 1 }
        let recolored = highlighter.applyEdit(range: NSRange(location: at, length: 1), replacement: "7")
        #expect(recolored.count <= 3, "recoloured \(recolored.count) lines")
        #expect(highlighter.tokens() == CodeTokens.tokenize(language: .json, text: highlighter.text))
    }

    @Test func openingBlockCommentRecolorsUntilStateResyncs() {
        let text = "let a = 1\nlet b = 2\nlet c = 3\nlet d = 4\n"
        var highlighter = CodeHighlighter(language: .swift, text: text)
        highlighter.applyEdit(range: NSRange(location: 0, length: 0), replacement: "/*\n")
        #expect(highlighter.tokens() == CodeTokens.tokenize(language: .swift, text: highlighter.text))
        highlighter.applyEdit(range: NSRange(location: 0, length: 0), replacement: "*/\n")
        #expect(highlighter.tokens() == CodeTokens.tokenize(language: .swift, text: highlighter.text))
    }

    @Test func tokensInRangeNeverSplitSurrogatePair() {
        let text = "let s = \"a\u{1F600}b\""
        let highlighter = CodeHighlighter(language: .swift, text: text)
        // Offset inside the emoji's surrogate pair.
        let inside = 12
        let tokens = highlighter.tokens(in: NSRange(location: inside, length: 0))
        #expect(tokens.allSatisfy { $0.range.location != inside && $0.range.location + $0.range.length != inside })
        let wide = highlighter.tokens(in: NSRange(location: inside, length: 1))
        #expect(!wide.isEmpty)
    }

    @Test func lineIndexFromHighlighterMatchesText() {
        var highlighter = CodeHighlighter(language: .python, text: "a = 1\r\nb = 2\rc = 3\n")
        #expect(highlighter.lineIndex() == LineIndex(text: highlighter.text))
        highlighter.applyEdit(range: NSRange(location: 0, length: 0), replacement: "# head\n")
        #expect(highlighter.lineIndex() == LineIndex(text: highlighter.text))
        #expect(highlighter.lineCount == 5)
    }
}
