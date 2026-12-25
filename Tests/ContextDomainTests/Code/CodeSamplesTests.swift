import ContextDomain
import Foundation
import Testing

/// Thirty handwritten snippets per language: whole, nested and unfinished
/// code. Every snippet must tokenize without overlapping tokens, without
/// splitting a surrogate pair, and must produce at least one token.
@Suite struct CodeSamplesTests {
    let json: [String] = [
        #"{"a": 1}"#, #"{}"#, #"[]"#, #"[1, 2, 3]"#, #"{"a": {"b": [true, null]}}"#,
        #""just a string""#, #"42"#, #"-0.5e-3"#, #"{"esc": "a\nb\"c\\d"}"#,
        #"{"emoji": "😀"}"#, #"{"a": 1"#, #"{"a": }"#, #"[1, 2"#, #""unterminated"#,
        #"{"a" 1}"#, #"{a: 1}"#, #"// comment\n{}"#, #"[1,]"#, #"{"dup": 1, "dup": 2}"#,
        #"{"deep": [[[{"x": []}]]]}"#, "[true,\nfalse,\nnull]", "{\n  \"k\": \"v\"\n}",
        #"{"": ""}"#, #"[0, -0, 1e10, 1E-10]"#, #"{"tab": "\t"}"#, #"{"uni": "é"}"#,
        #"{"a": 1} trailing"#, #"{"unclosed": "text"#, #"["a", "b", ]"#, #"{"n": 01}"#,
    ]

    let typescript: [String] = [
        "let x: number = 1;", "const s: string = \"hi\";", "function f(a: boolean): void {}",
        "interface P { id: number }", "type D = Date | string;", "enum E { A, B }",
        "const arr: number[] = [1, 2];", "class C implements P2 {", "import x from \"y\";",
        "export default function g() {}", "const t = `hi ${name}`;", "// comment only",
        "/* block\ncomment */", "let r = /ab+c/gi;", "let q = a / b;", "async () => await f()",
        "let u: unknown = maybe;", "const m = new Map<string, number>();", "let s = \"unclosed",
        "let o = {", "x as string", "y satisfies Z", "let b: bigint = 10n;",
        "type F<T> = (x: T) => T;", "declare const VERSION: string;", "namespace N { export const v = 1 }",
        "switch (x) { case 1: break; }", "for (const item of items) use(item);",
        "let nested = fn({ k: `inner ${y}` });", "throw new Error(\"boom\");",
    ]

    let tsx: [String] = [
        "const el = <div/>;", "const el = <div className=\"x\">hi</div>;",
        "const el = <span>{value}</span>;", "function A() { return <p>x</p>; }",
        "const el = <input disabled />;", "const el = <Comp prop={1} other=\"s\" />;",
        "const list = items.map(i => <li key={i.id}>{i.name}</li>);",
        "const el = <>fragment</>;", "const el = <div onClick={() => go()}>x</div>;",
        "type P = { title: string };", "const el = <Section title=\"T\"><p>body</p></Section>;",
        "// jsx comment", "/* block */", "const el = <div>{cond && <b>yes</b>}</div>;",
        "const el = <a href={url}>link</a>;", "let x: number = 1;", "const s = `t ${v}`;",
        "const el = <div", "const el = <div>unclosed", "return <main>{children}</main>;",
        "const el = <ul>{rows}</ul>;", "const C = (p: P) => <h1>{p.title}</h1>;",
        "import React from \"react\";", "const el = <img src=\"x.png\" alt=\"\" />;",
        "export const Badge = () => <mark>new</mark>;", "const el = <div data-id={\"7\"}>x</div>;",
        "if (ok) return <Empty/>;", "const t = \"plain\";", "const n = 42; // number",
        "const el = <Wrap><Inner/></Wrap>;",
    ]

    let javascript: [String] = [
        "let x = 1;", "const s = \"hi\";", "const t = `tpl ${x}`;", "function f() { return 2; }",
        "// line comment", "/* block */", "const re = /a+b/gi;", "let q = a / b / c;",
        "class Box { constructor(v) { this.v = v; } }", "const o = { a: 1, b: [2, 3] };",
        "import m from \"mod\";", "export const pi = 3.14;", "if (x === null) throw \"e\";",
        "for (let i = 0; i < 9; i++) sum += i;", "while (ready) poll();",
        "const s = \"unclosed", "const t = `unclosed ${x", "/* never closed",
        "const v = a?.b ?? \"fallback\";", "delete obj.prop;", "typeof x === \"string\"",
        "new Promise((ok) => ok(1))", "let [a, b] = pair;", "let { a, b } = obj;",
        "label: for (;;) break label;", "const el = \"a\" + 'b' + `c`;",
        "x++; --y; z **= 2;", "const big = 9007199254740993n;", "void doThing();",
        "const nested = `a ${`b ${c}`} d`;",
    ]

    let swift: [String] = [
        "let x = 1", "var name: String = \"hi\"", "func f(_ a: Int) -> Bool { return true }",
        "struct P { var id: Int }", "enum E { case a, b(Int) }", "class C: P2 { init() {} }",
        "// comment", "/* block /* nested */ done */", "let s = \"text \\(value)\"",
        "let raw = #\"raw \"quoted\" text\"#", "let multi = \"\"\"\nline\n\"\"\"",
        "guard let x else { return }", "if let y = maybe { use(y) }", "for i in 0..<10 {}",
        "switch v { case .a: break default: break }", "let n: Double = 1.5e3",
        "let unterminated = \"abc", "let multiOpen = \"\"\"\nnever closed",
        "/* never closed", "@Published var flag = false", "override func viewDidLoad() {}",
        "let arr = [1, 2, 3].map { $0 * 2 }", "throw NSError()", "let b: Bool = false",
        "protocol Service { func run() async throws }", "typealias Handler = () -> Void",
        "let d = [\"k\": \"v\"]", "await task.value", "let emoji = \"😀\"",
        "#available(macOS 15, *)", "let hex = 0xFF", "private(set) var state = State.idle",
    ]

    let python: [String] = [
        "x = 1", "def f(a):\n    return a", "class C:\n    pass", "# comment",
        "s = \"text\"", "t = '''\nmiddle\n'''", "u = \"\"\"doc\nmore\"\"\"",
        "raw = r\"a\\nb\"", "path = rb\"c:\\tmp\"", "f = f\"val {x}\"",
        "import os", "from pathlib import Path", "if x is None: raise ValueError(\"e\")",
        "for i in range(10):\n    print(i)", "while ready:\n    poll()",
        "with open(p) as fh:\n    data = fh.read()", "decorator\ndef wrapped(): pass",
        "@property\ndef name(self): return self._n", "x = \"unclosed",
        "s = '''\nnever closed", "match v:\n    case 1:\n        pass",
        "data = {\"k\": [1, 2]}", "result = [x * 2 for x in items if x]",
        "async def go():\n    await fetch()", "b = b\"bytes\"", "n = 1_000_000",
        "big = 12345678901234567890", "neg = -42", "pi = 3.14159",
        "text = \"emoji 😀 here\"", "try:\n    risky()\nexcept OSError:\n    pass",
    ]

    let yaml: [String] = [
        "name: value", "count: 42", "enabled: true", "nothing: null", "missing: ~",
        "list:\n  - a\n  - b", "nested:\n  inner: 1\n  deep: 2", "quoted: \"hi there\"",
        "single: 'it''s'", "block: |\n  first\n  second", "folded: >\n  wrapped\n  text",
        "empty:", "number: -1.5e3", "yesval: yes", "flag: off",
        "# comment line", "key: value # trailing comment", "anchors: &a 1",
        "ref: *a", "tagged: !!str 42", "seq: [1, 2, 3]", "map: {a: 1, b: 2}",
        "multi: |\n  keep\n\n  blank above", "next: after", "unclosed: \"text",
        "bad: [1, 2", "word: plain scalar", "path: /usr/local/bin", "url: https://example.test/x",
        "time: 10:30", "date: 2026-12-25", "dash: - item follows\n  - second",
    ]

    let shell: [String] = [
        "echo hi", "ls -la /tmp", "# comment", "echo text # trailing",
        "x=1", "export PATH=$HOME/bin:$PATH", "if [ -f file ]; then cat file; fi",
        "for f in *.txt; do echo $f; done", "while read -r line; do echo $line; done < in.txt",
        "cat <<EOF\nbody\nEOF", "cat <<-'END'\n\tbody\n\tEND", "echo \"double $HOME\"",
        "echo 'single $HOME'", "echo a#b", "cmd1 | cmd2 && cmd3 || cmd4",
        "grep -n \"pattern\" file.txt", "mv old.txt new.txt", "mkdir -p build/out",
        "echo \"unclosed", "echo 'unclosed", "/* not a shell comment */",
        "case $x in a) echo a;; *) echo other;; esac", "function go { echo go; }",
        "arr=(one two three)", "echo ${arr[0]}", "result=$(date)", "echo `date`",
        "sleep 1\ncat <<EOF\nlater\nEOF", "echo done; echo again # tail",
        "path=/usr/local/bin/tool", "x=$((1 + 2))", "! grep -q x file",
    ]

    @Test func thirtyPerLanguageTokenizeSensibly() {
        let samples: [(CodeLanguage, [String])] = [
            (.json, json), (.typescript, typescript), (.tsx, tsx), (.javascript, javascript),
            (.swift, swift), (.python, python), (.yaml, yaml), (.shell, shell),
        ]
        for (language, list) in samples {
            #expect(list.count >= 30, "\(language) has \(list.count) samples")
            for sample in list {
                let tokens = CodeTokens.tokenize(language: language, text: sample)
                let units = Array(sample.utf16)
                #expect(!tokens.isEmpty, "\(language): no tokens for \(sample)")
                var previousEnd = 0
                for token in tokens {
                    #expect(token.range.location >= previousEnd)
                    #expect(token.range.location + token.range.length <= units.count)
                    #expect(token.range.length > 0)
                    for offset in [token.range.location, token.range.location + token.range.length]
                    where offset > 0 && offset < units.count {
                        let splits = (0xD800...0xDBFF).contains(units[offset - 1])
                            && (0xDC00...0xDFFF).contains(units[offset])
                        #expect(!splits)
                    }
                    previousEnd = token.range.location + token.range.length
                }
            }
        }
    }
}
