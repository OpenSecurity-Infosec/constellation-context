import ContextDomain
import Foundation
import Testing

@Suite struct CodeTokenizerTests {
    func tokenText(_ token: CodeToken, in text: String) -> String {
        (text as NSString).substring(with: token.range)
    }

    func kinds(_ text: String, _ language: CodeLanguage) -> [(String, CodeTokenKind)] {
        let tokens = CodeTokens.tokenize(language: language, text: text)
        return tokens.map { (tokenText($0, in: text), $0.kind) }
    }

    func assertSensible(_ text: String, _ language: CodeLanguage) {
        let tokens = CodeTokens.tokenize(language: language, text: text)
        let units = Array(text.utf16)
        var previousEnd = 0
        for token in tokens {
            #expect(token.range.location >= previousEnd, "tokens overlap or are unordered in \(language)")
            #expect(token.range.location >= 0 && token.range.location + token.range.length <= units.count)
            #expect(token.range.length > 0)
            for offset in [token.range.location, token.range.location + token.range.length] {
                if offset > 0, offset < units.count {
                    let splitsPair = (0xD800...0xDBFF).contains(units[offset - 1])
                        && (0xDC00...0xDFFF).contains(units[offset])
                    #expect(!splitsPair, "token splits a surrogate pair")
                }
            }
            previousEnd = token.range.location + token.range.length
        }
    }

    func kind(of needle: String, in text: String, language: CodeLanguage, occurrence: Int = 0) -> CodeTokenKind? {
        let tokens = CodeTokens.tokenize(language: language, text: text)
        var seen = 0
        for token in tokens where tokenText(token, in: text) == needle {
            if seen == occurrence { return token.kind }
            seen += 1
        }
        return nil
    }

    @Test func swiftBasics() {
        let text = "let total: Int = 42 // sum\nprint(total)"
        #expect(kind(of: "let", in: text, language: .swift) == .keyword)
        #expect(kind(of: "Int", in: text, language: .swift) == .type)
        #expect(kind(of: "42", in: text, language: .swift) == .number)
        #expect(kind(of: "// sum", in: text, language: .swift) == .comment)
        assertSensible(text, .swift)
    }

    @Test func swiftNestedBlockComment() {
        let text = "/* outer /* inner */ still comment */\nlet x = 1"
        #expect(kind(of: "let", in: text, language: .swift) == .keyword)
        let commentTokens = kinds(text, .swift).filter { $0.1 == .comment }
        #expect(commentTokens.count == 1)
        #expect(commentTokens.first?.0.contains("still comment") == true)
    }

    @Test func swiftRawAndMultilineStrings() {
        let raw = ##"let s = #"a "quoted" word"# + t"##
        #expect(kind(of: ##"#"a "quoted" word"#"##, in: raw, language: .swift) == .string)
        let multi = "let s = \"\"\"\nline two\nline three \"\"\"\nlet y = 2"
        #expect(kind(of: "line two", in: multi, language: .swift) == .string)
        #expect(kind(of: "let", in: multi, language: .swift, occurrence: 1) == .keyword)
        assertSensible(raw, .swift)
        assertSensible(multi, .swift)
    }

    @Test func swiftUnfinishedStringDoesNotHangOrCrash() {
        assertSensible("let s = \"abc\nlet x = ", .swift)
        assertSensible("let s = \"\"\"abc\ndef", .swift)
        assertSensible("/* never closed\nlet x = 1", .swift)
    }

    @Test func javascriptTemplateLiteralNesting() {
        let text = "const s = `a ${fn({ k: `inner ${y}` })} b`;"
        #expect(kind(of: "const", in: text, language: .javascript) == .keyword)
        #expect(kind(of: "inner ${y}`", in: text, language: .javascript) == .string
                || kinds(text, .javascript).contains { $0.0.contains("inner") && $0.1 == .string })
        #expect(kind(of: "y", in: text, language: .javascript) == .plain)
        assertSensible(text, .javascript)
    }

    @Test func javascriptRegexVersusDivision() {
        let regex = "const r = /a\\/b/gi;"
        #expect(kind(of: "/a\\/b/gi", in: regex, language: .javascript) == .string)
        let division = "let q = a / b / c;"
        #expect(!kinds(division, .javascript).contains { $0.1 == .string })
        assertSensible(regex, .javascript)
    }

    @Test func typescriptTypes() {
        let text = "const name: string = \"x\";\ninterface Box { v: number }"
        #expect(kind(of: "string", in: text, language: .typescript) == .type)
        #expect(kind(of: "number", in: text, language: .typescript) == .type)
        #expect(kind(of: "interface", in: text, language: .typescript) == .keyword)
    }

    @Test func tsxJSX() {
        let text = "const el = <div className=\"a\">{items}</div>;"
        assertSensible(text, .tsx)
        #expect(kind(of: "\"a\"", in: text, language: .tsx) == .string)
        #expect(kind(of: "items", in: text, language: .tsx) == .plain)
    }

    @Test func pythonStringsAndComments() {
        let text = "# heading\ndef f():\n    return f\"value {x}\"  # done"
        #expect(kind(of: "# heading", in: text, language: .python) == .comment)
        #expect(kind(of: "def", in: text, language: .python) == .keyword)
        #expect(kinds(text, .python).contains { $0.0.contains("value {x}") && $0.1 == .string })
        let triple = "s = '''\nmiddle line\n'''\nx = 1"
        #expect(kind(of: "middle line", in: triple, language: .python) == .string)
        #expect(kind(of: "x", in: triple, language: .python) == .plain)
        assertSensible(text, .python)
        assertSensible(triple, .python)
    }

    @Test func pythonRawString() {
        let text = "p = r\"a\\nb\""
        #expect(kinds(text, .python).contains { $0.0 == "r\"a\\nb\"" && $0.1 == .string })
    }

    @Test func shellHeredocAndComments() {
        let text = "cat <<EOF\nbody $HOME\nEOF\necho done # tail"
        #expect(kind(of: "body $HOME", in: text, language: .shell) == .string)
        #expect(kind(of: "EOF", in: text, language: .shell) == .string)
        #expect(kind(of: "# tail", in: text, language: .shell) == .comment)
        assertSensible(text, .shell)
    }

    @Test func shellHashInsideWordIsNotComment() {
        let text = "echo a#b c"
        #expect(!kinds(text, .shell).contains { $0.1 == .comment })
    }

    @Test func yamlKeysBlockAndBool() {
        let text = "name: example\nenabled: true\nnotes: |\n  first\n  second\nnext: 3"
        #expect(kind(of: "name", in: text, language: .yaml) == .key)
        #expect(kind(of: "true", in: text, language: .yaml) == .keyword)
        #expect(kind(of: "first", in: text, language: .yaml) == .string)
        #expect(kind(of: "3", in: text, language: .yaml) == .number)
        #expect(kind(of: "next", in: text, language: .yaml) == .key)
        assertSensible(text, .yaml)
    }

    @Test func jsonKeysVersusStrings() {
        let text = "{\"a\": \"b\", \"n\": -1.5e3, \"ok\": true}"
        #expect(kind(of: "\"a\"", in: text, language: .json) == .key)
        #expect(kind(of: "\"b\"", in: text, language: .json) == .string)
        #expect(kind(of: "-1.5e3", in: text, language: .json) == .number)
        #expect(kind(of: "true", in: text, language: .json) == .keyword)
    }

    @Test func emojiNeverSplit() {
        assertSensible("let s = \"a\u{1F600}b\"\nlet x = 1", .swift)
        assertSensible("x = '\u{1F600}'\n# \u{1F600}", .python)
        assertSensible("{\"k\u{1F600}y\": \"v\u{1F600}\"}", .json)
    }
}
