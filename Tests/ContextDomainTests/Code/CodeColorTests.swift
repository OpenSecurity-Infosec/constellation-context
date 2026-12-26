import ContextDomain
import Foundation
import Testing

/// What a person expects to see, one case per line: the text, a piece of it
/// (its last place), and that piece's color.
@Suite struct CodeColorTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let text: String
        let piece: String
        let kind: CodeTokenKind
        var testDescription: String { "\(piece) in \(text)" }
        init(_ text: String, _ piece: String, _ kind: CodeTokenKind) {
            self.text = text
            self.piece = piece
            self.kind = kind
        }
    }

    private func check(_ one: Case, _ language: CodeLanguage) {
        let text = one.text as NSString
        let range = text.range(of: one.piece, options: .backwards)
        let tokens = allTokens(one.text, language)
        for offset in range.location..<range.upperBound where text.character(at: offset) > 32 {
            #expect(tokens.first { NSLocationInRange(offset, $0.range) }?.kind == one.kind, "\(one) at \(offset)")
        }
    }

    @Test(arguments: [
        Case("s.replace(/\"/g, x); const y = 1", "const", .keyword),
        Case("s.test(/ab/)", "/ab/", .string),
        Case("s.replace(/`/g, x)\nconst b = 1", "const", .keyword),
        Case("s.split(/\\/\\//); return 1", "return", .keyword),
        Case("return /x'y/.test(s); let a", "let", .keyword),
        Case("if (a) /b'/.test(c); let d", "let", .keyword),
        Case("x = (a + b) / 2; // half", "// half", .comment),
        Case("x = a[0] / total / n", "total", .plain),
        Case("x = a++ / b / c", "b", .plain),
        Case("x = node.type / b / c", "b", .plain),
        Case("x = this / b / c", "b", .plain),
        Case("x = a\n  / b / c", "b", .plain),
        Case("const a = `v ${f()} w`;\nconst b = 1", "const", .keyword),
        Case("const a = `v ${f({ k: `in ${y}` })} w`", " w`", .string),
        Case("`${a[0]}`; const b = 1", "const", .keyword),
        Case("x = `\nabc`", "`\n", .string),
        Case("x = 'a \\\nb'; let c", "b'", .string),
        Case("x = 'a\nlet c", "let", .keyword),
        Case("// don't\nlet a", "let", .keyword),
        Case("x = \"a // b\"", "// b", .string),
        Case("/* a\n b */ let c", "/* a", .comment),
        Case("\u{FEFF}import a", "import", .keyword),
        Case("a.from(b)", "from", .function),
        Case("function stale(days) {}", "stale", .function),
        Case("a.b", "b", .plain),
        Case("const open = 1", "open", .plain),
        Case("import a from './b'", "from", .keyword),
        Case("const el = <p>Don't `</p>;\nconst a = 1", "const", .keyword),
        Case("const el = <p>see http://a.b</p>; const a = 1", "const", .keyword),
        Case("const el = <A b={x} />; const c = <B d={y} />", "const", .keyword),
        Case("const el = <a href=\"x\">y</a>", "\"x\"", .string),
        Case("const el = <a>{b ? <c/> : 'd'}</a>; let e = a < b", "'d'", .string),
        Case("for (;i<n;) a = b>c; let d", "let", .keyword),
    ])
    func javascript(_ one: Case) { check(one, .javascript); check(one, .tsx) }

    @Test(arguments: [
        Case("const name: string = x", "string", .type),
        Case("interface Box { v: number }", "interface", .keyword),
        Case("const f = <T,>(x: T) => x;\nconst b = 1", "const", .keyword),
        Case("const f = <T extends A>(x: T) => x;\nconst b = 1", "const", .keyword),
        Case("type F = <T>(x: T) => T;\nconst b = 1", "const", .keyword),
        Case("const a = <Row<Key>\n  b=\"c\"\n/>; const d = 1", "const", .keyword),
        Case("const a = { type: 1 }", "type", .plain),
        Case("db.all<Host>(q)", "all", .function),
        Case("f(a<b, c)", "a", .plain),
        Case("if (a<b && c>(d)) {}", "a", .plain),
        Case("a!/b; let c = '/'", "let", .keyword),
    ])
    func typescript(_ one: Case) { check(one, .tsx) }

    @Test(arguments: [
        Case("func f() {}", "func", .keyword),
        Case("fileprivate let a", "fileprivate", .keyword),
        Case("deinit {}", "deinit", .keyword),
        Case("f(for: a, in: b)", "for", .plain),
        Case("rows.filter(isOpen)", "filter", .function),
        Case("let a = \"x \\(b) y\"", " y\"", .string),
        Case("let a = \"x \\(d[\"k\"] ?? \"none\") y\"", "\"k\"", .string),
        Case("let u = \"\\(p(\"http://x\"))\"; let b = 1", "let", .keyword),
        Case("let u = \"\\(p(\nlet b = 1", "let", .keyword),
        Case(##"let s = #"a "quoted" \(w)"# + t"##, "\\(w)\"#", .string),
        Case(##"let s = #"a \#(w) b"# + t"##, "w", .plain),
        Case("let s = \"\"\"\nline \"two\"\n\"\"\"\nlet y = 2", "\"two\"", .string),
        Case("let s = \"\"\"\nline\n\"\"\"\nlet y = 2", "let", .keyword),
        Case("/* a /* b\n c */ still\n*/ let x", "still", .comment),
        Case("/* a /* b\n c */ still\n*/ let x", "let", .keyword),
        Case("let r = /a\"b/; let c", "let", .keyword),
        Case("let r = a / b / c", "b", .plain),
        Case("#if DEBUG", "#if", .keyword),
    ])
    func swift(_ one: Case) { check(one, .swift) }

    @Test(arguments: [
        Case("a = '''\nb\n'''\nif x: pass", "if", .keyword),
        Case("a = '''\nb'''", "'''\n", .string),
        Case("a = f\"x {b} y\"  # c", "# c", .comment),
        Case("a = f\"x {d['k']} y\"", " y\"", .string),
        Case("a = f\"x {d[\"k k\"]} y\"", "k k", .string),
        Case("a = f\"{x:'>10} y\"  # c", "# c", .comment),
        Case("a = f\"{{x}} y\"", "x", .string),
        Case("a = rf\"\\{x}\"", "x", .plain),
        Case("a = r\"\\\"\" # c", "# c", .comment),
        Case("a = \"# no\"", "# no", .string),
        Case("class A: pass", "class", .keyword),
        Case("match = re.match(a)", "match", .function),
        Case("match a:", "match", .keyword),
    ])
    func python(_ one: Case) { check(one, .python) }

    @Test(arguments: [
        Case("echo a#b", "a#b", .plain),
        Case("echo a # don't\nif x", "if", .keyword),
        Case("echo ${#a[@]} ${a#*/} $#; if x", "if", .keyword),
        Case("echo don\\'t\nif x", "if", .keyword),
        Case("echo \\\"hi\nif x", "if", .keyword),
        Case("a=$((1 << 4))\nif x", "if", .keyword),
        Case("((a = b << c))\nif x", "if", .keyword),
        Case("cat <<< \"$a\"\nif x", "if", .keyword),
        Case("cat <<EOF\nif\nEOF\nif x", "if", .keyword),
        Case("cat <<-'E O'\nit's\n\tE O\nif x", "if", .keyword),
        Case("cat <<\\EOF | tr a b\nit's\nEOF\nif x", "if", .keyword),
        Case("cat <<END-A\nx\nEND-A\nif x", "if", .keyword),
        Case("a=\"$(cat <<EOF\nit's\nEOF\n)\"\nif x", "if", .keyword),
        Case("a=\"$(f \"$b\")\"\nif x", "if", .keyword),
        Case("a=\"$(case b in c) d;; esac)\"\nif x", "if", .keyword),
        Case("a=\"${b:-it's}\"\nif x", "if", .keyword),
        Case("x=\"${A-\\\\$}\"\nif x", "if", .keyword),
        Case("x=\"$(echo $)\"\nif x", "if", .keyword),
        Case("x=\"${A-$\"hi\"}\"\nif x", "if", .keyword),
        Case("__p9k_segment() {\n  local glyph=\"${PROMPT_CHAR-\\\\$}\"\n  echo -n \"$glyph\" # glyph\n}\nif x", "if", .keyword),
        Case("__p9k_segment() {\n  local glyph=\"$(echo $)\"\n  echo -n \"$glyph\" # glyph\n}\nif x", "# glyph", .comment),
        Case(": ${A:=\"\n\"}\nif x", "if", .keyword),
        Case("x=\"$(awk '\nseen { print $0 }\n')\"\nif x", "if", .keyword),
        Case("echo done", "done", .plain),
        Case("a='b\nc'\nif x", "c'", .string),
    ])
    func shell(_ one: Case) { check(one, .shell) }

    @Test(arguments: [
        Case("title: Don't stop\nname: x", "name", .key),
        Case("size: 5\" pipe\nname: x", "name", .key),
        Case("u: http://a.b/c#d # note", "# note", .comment),
        Case("u: http://a.b/c#d", "http://a.b/c#d", .plain),
        Case("runs-on: mac", "runs-on", .key),
        Case("app.io/first name: x", "app.io/first name", .key),
        Case("8080: x", "8080", .key),
        Case("on: push", "on", .key),
        Case("\"a b\": x", "\"a b\"", .key),
        Case("- run: |\n    it's\n  name: x", "name", .key),
        Case("- run: |\n    it's\n  name: x", "it's", .string),
        Case("run: |2-\n  it's\nname: x", "name", .key),
        Case("run: &a |  # why\n  it's\nname: x", "name", .key),
        Case("# don't\nname: x", "name", .key),
        Case("a: this is on fire", "on", .plain),
        Case("a: true", "true", .keyword),
        Case("a: -1.5e3", "-1.5e3", .number),
        Case("a: [b, 'c,\n  d']\nname: x", "name", .key),
        Case("a: 'b\nname: x", "name", .key),
        Case("a: [b\nname: x", "name", .key),
        Case("|\nname: x", "name", .key),
        Case("a: {b: c, \"d\":1}", "\"d\"", .key),
    ])
    func yaml(_ one: Case) { check(one, .yaml) }

    @Test(arguments: [
        Case("{\"a\" : \"b:c\"}", "\"a\"", .key),
        Case("{\"a\" : \"b:c\"}", "\"b:c\"", .string),
        Case("{\"a\": \"http://x\", \"b\": 1}", "\"b\"", .key),
        Case("{\"a\": -1.5e3}", "-1.5e3", .number),
        Case("{\"a\": null}", "null", .keyword),
        Case("{\"a\": \"x\n\"b\": 1}", "\"b\"", .key),
    ])
    func json(_ one: Case) { check(one, .json) }
}
