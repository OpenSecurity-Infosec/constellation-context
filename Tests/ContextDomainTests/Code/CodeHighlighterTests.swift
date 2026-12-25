import ContextDomain
import Foundation
import Testing

@Suite struct CodeHighlighterTests {
    static let samples: [(CodeLanguage, String)] = [
        (.json, "{\"name\": \"a\", \"items\": [1, 2.5, true],\n \"b\": {\"c\": \"d\\n\"}}\n"),
        (.typescript, "const f = (x: string) => `v ${g({ k: `in ${x}` })} w`;\n/* block\ncomment */\nlet r = s.replace(/\"/g, a / b);\n"),
        (.tsx, "const el = <div className=\"a\">\n  Don't {items.map(i => <li key={i}>{i}</li>)}\n</div>;\n"),
        (.javascript, "const s = `a ${fn({ k: `in ${y}` })} b`;\nlet q = (a) / b;\n// tail\n"),
        (.swift, "let s = \"\"\"\nmulti \\(x[\"k\"])\n\"\"\"\n/* outer /* inner\n */ done */\nlet raw = #\"a \"q\" b\"#\n"),
        (.python, "def f(x):\n    s = f'''\nbody {x:>{w}}\n'''\n    return f\"v {x['a']}\"  # tail\n"),
        (.yaml, "- run: |\n    first\n  name: Don't\n  list: [a, 'b\n    c']\nflag: true\n"),
        (.shell, "cat <<EOF >\"$(dirname \"$0\")/x\"\nbody $HOME\nEOF\nx=\"$(case $a in b) echo 'c';; esac)\" # tail\n"),
    ]
    static let pieces = [
        "\r\n", "\r", "\n", "\n\n", "\u{2028}", "😀", "é", "", "", "x", "\"", "'", "`", "${", "}", "$(", ")", "/*", "*/", "/",
        "#", "<<EOF\n", "EOF", "|\n", "  ", "\"\"\"", "'''", "\\", "\\(", "<a>", "</a>", "[", "]", ": ",
    ]

    /// 4,800 edits: after each one the lines, and at the end of each short
    /// burst the colors, are what a fresh start gives.
    @Test(arguments: samples.indices) func editingEqualsStartingAgain(_ index: Int) {
        let (language, sample) = Self.samples[index]
        var random = SeededRandom(state: 0xC17E + UInt64(index))
        for round in 0..<12 {
            var text = Array((round % 9 == 8 ? "" : String(repeating: sample, count: 1 + round % 3)).utf16)
            if round % 2 == 1 { text = Array(String(decoding: text, as: UTF16.self).replacing("\n", with: "\r\n").utf16) }
            var highlighter = CodeHighlighter(language: language, text: String(decoding: text, as: UTF16.self))
            for step in 0..<50 {
                let start = [0, text.count, .random(in: 0...text.count, using: &random), .random(in: 0...text.count, using: &random)]
                    .randomElement(using: &random) ?? 0
                let length = min([0, 0, 1, 2, 7, text.count].randomElement(using: &random) ?? 0, text.count - start)
                let new = Int.random(in: 0..<10, using: &random) == 0 ? sample : Self.pieces.randomElement(using: &random) ?? ""
                highlighter.edit(NSRange(location: start, length: length), with: new)
                text.replaceSubrange(start..<(start + length), with: Array(new.utf16))
                let whole = String(decoding: text, as: UTF16.self)
                // An edit through a pair leaves half a character, which a String repairs.
                guard Array(whole.utf16) == text else {
                    text = Array(whole.utf16)
                    highlighter = CodeHighlighter(language: language, text: whole)
                    continue
                }
                #expect(highlighter.lines == LineIndex(text: whole), "\(language) round \(round) step \(step)")
                if step % 5 == 4 {
                    let tokens = allTokens(highlighter)
                    #expect(tokens == allTokens(whole, language), "\(language) round \(round) step \(step)")
                    var end = 0
                    for token in tokens {
                        #expect(token.range.location >= end && token.range.length > 0)
                        end = token.range.upperBound
                    }
                    #expect(end <= text.count)
                }
            }
        }
    }

    /// The same with files so long that coloring is still under way while
    /// the person types.
    @Test(arguments: samples.indices) func editingBeforeTheFileIsColored(_ index: Int) {
        let (language, sample) = Self.samples[index]
        var random = SeededRandom(state: 0xC17F + UInt64(index))
        var highlighter = CodeHighlighter(language: language, text: String(repeating: sample, count: 900))
        #expect(!highlighter.isFinished)
        var text = String(repeating: sample, count: 900) as NSString
        for _ in 0..<60 {
            let range = NSRange(location: .random(in: 0...text.length, using: &random), length: 0)
            let new = Self.pieces.randomElement(using: &random) ?? ""
            highlighter.edit(range, with: new)
            text = text.replacingCharacters(in: range, with: new) as NSString
            if Bool.random(using: &random) { _ = highlighter.colorMore() }
        }
        guard String(decoding: Array((text as String).utf16), as: UTF16.self) == text as String else { return }
        #expect(allTokens(highlighter) == allTokens(text as String, language))
        #expect(highlighter.lines == LineIndex(text: text as String))
    }

    @Test func undoOfALargeReplacement() {
        let text = String(repeating: "let a = `b ${c}`; // d\n", count: 4000)
        var highlighter = CodeHighlighter(language: .typescript, text: text)
        let length = text.utf16.count
        highlighter.edit(NSRange(location: 0, length: length), with: "/*")
        highlighter.edit(NSRange(location: 0, length: 2), with: text)
        #expect(allTokens(highlighter) == allTokens(text, .typescript))
        #expect(highlighter.lines == LineIndex(text: text))
    }

    @Test func typingOnTheLastFullLineAddsNoLines() {
        var highlighter = CodeHighlighter(language: .swift, text: "a\nb\n")
        for _ in 0..<10 { highlighter.edit(NSRange(location: 3, length: 0), with: "x") }
        #expect(highlighter.lines.count == 3)
    }

    @Test func oldColorsNeverLandOnNewText() {
        var highlighter = CodeHighlighter(language: .swift, text: "let a = 1")
        let all = NSRange(location: 0, length: 9)
        let old = highlighter.colors(in: all)
        #expect(old.tokens(for: highlighter)?.isEmpty == false)
        highlighter.edit(NSRange(location: 0, length: 0), with: "x")
        #expect(old.tokens(for: highlighter) == nil)
        #expect(old.tokens(for: CodeHighlighter(language: .swift, text: "let a = 1")) == nil)
    }

    /// `/*` at the top of a long file: the screen at once, the rest in steps.
    @Test func aCommentOpenedAtTheTopIsColoredInSteps() {
        let text = String(repeating: "let a = 1\n", count: 20_000)
        var highlighter = CodeHighlighter(language: .swift, text: text)
        while highlighter.colorMore() != nil {}
        let touched = highlighter.edit(NSRange(location: 0, length: 0), with: "/*")
        #expect(touched.length < 40_000)
        #expect(!highlighter.isFinished)
        let screen = highlighter.colors(in: NSRange(location: 0, length: 3000))
        #expect(screen.isFinal)
        #expect(screen.tokens(for: highlighter)?.allSatisfy { $0.kind == .comment } == true)
        #expect(!highlighter.colors(in: NSRange(location: 190_000, length: 3000)).isFinal)
        var steps = 0
        while let range = highlighter.colorMore() {
            #expect(range.length < 40_000)
            steps += 1
        }
        #expect(steps > 5)
        #expect(allTokens(highlighter).allSatisfy { $0.kind == .comment })
    }

    @Test func aLongLineIsColoredUpToALimit() {
        let line = String(repeating: "[1, 2], ", count: 50_000)
        let text = "`\(line)\nconst a = 1"
        let tokens = allTokens("const b = `x`; " + line + "\nconst a = 1", .javascript)
        #expect(tokens.filter { $0.kind == .keyword }.count == 2)
        #expect(tokens.dropLast(4).last.map { $0.range.upperBound <= 10_000 } == true)
        // An unfinished text on such a line does not color the lines below.
        #expect(allTokens(text, .javascript).contains { $0.kind == .keyword })
    }

    @Test func rangesOutsideTheTextAreCut() {
        var highlighter = CodeHighlighter(language: .json, text: "[1]")
        for range in [NSRange(location: NSNotFound, length: 1), NSRange(location: -5, length: 2),
                      NSRange(location: 1, length: .max), NSRange(location: 9, length: 9)] {
            _ = highlighter.colors(in: range)
            highlighter.edit(range, with: "")
        }
        #expect(highlighter.lines == LineIndex(text: "["))
    }

    @Test(arguments: [
        ("`${\n", CodeLanguage.typescript), ("`${", .typescript), ("/[ ", .javascript), ("<a>{\n", .tsx), ("<a", .tsx), ("<T<", .tsx),
        ("#", .swift), ("\"\\(\n", .swift), ("/*\n", .swift), ("\\#", .swift), ("/a ", .swift),
        ("f'''{\n", .python), ("f'{", .python), ("<<A ", .shell), ("<<A\n", .shell), ("\"$(\n", .shell), ("${a:-' ", .shell),
        ("\"$(case x in\n", .shell), ("[\n ", .yaml), ("[", .yaml), ("a: |\n", .yaml), ("- ", .yaml), ("\"a\" ", .yaml),
        ("[", .json), ("\"a\" ", .json), ("type ", .typescript),
    ])
    func hostileTextTakesEvenTime(_ piece: String, _ language: CodeLanguage) {
        #expect(growsEvenly(2000) { count in _ = allTokens(String(repeating: piece, count: count), language) })
    }

    @Test func manyHeredocsTakeEvenTime() {
        #expect(growsEvenly(1500) { count in
            _ = allTokens(String(repeating: "<<A ", count: count) + "\n" + String(repeating: "A\n", count: count), .shell)
        })
    }
}
