# ADR-0005: Code colours and syntax errors — own tokenizer or tree-sitter

Status: proposed (draft for the pilot to decide, card C17)
Date: 2026-12-25

## Context

Code files (JSON, TypeScript, TSX, JavaScript, Swift, Python, YAML, shell)
open in Context's own editor with colours, line numbers and syntax errors.
The sprint plan names tree-sitter, one grammar per language, through Neon
(BSD-3-Clause, per its repository licence), wrapped behind our own type.
The engine card (C17) built the logic half with no window and no outside
package. This ADR compares that shipped engine with tree-sitter on
measured facts, so the pilot can decide before the editor card wires
either one up.

Our languages are the eight `CodeLanguage` cases. Shell is the awkward
one: tree-sitter has no shell grammar, only bash.

## Decision

Proposed: ship the C17 engine now, and do not add tree-sitter yet.

- Colours come from our own incremental, line-by-line tokenizer
  (`CodeTokens` / `CodeHighlighter` in `ContextDomain`), carried state
  included: block comments (nested in Swift), multi-line and raw strings,
  template literals with nested `${}`, heredocs, YAML block scalars,
  Python triple quotes.
- Syntax errors come from our own strict JSON parser (`JSONCheck`) for
  JSON, JSONC (`tsconfig.json` and friends) and JSON Lines. Other
  languages get colours only, no error marks.
- Revisit tree-sitter through Neon only if the pilot wants syntax errors
  in the other languages, or colours the tokenizer cannot give (real
  type/variable/JSX-tag scopes). It would sit behind the same
  `CodeHighlighter` shape, so the editor would not change.

## What tree-sitter would add (measured, 2026-12-25)

Measured on this Mac (arm64, `clang -O2`, current HEAD of each grammar,
runtime tree-sitter 0.26.x generated with CLI 0.26.13), in a throwaway
folder outside the repo:

| Piece | Licence | `parser.c` | Object |
| --- | --- | --- | --- |
| runtime (`lib.c`) | MIT | — | 320 KiB |
| JSON | MIT | 28 KiB | 12 KiB |
| JavaScript | MIT | 2.7 MiB | 416 KiB |
| TypeScript | MIT | 8.3 MiB | 1.4 MiB |
| TSX | MIT | 8.4 MiB | 1.4 MiB |
| Swift | MIT | 26 MiB | 5.2 MiB |
| Python | MIT | 3.3 MiB | 456 KiB |
| YAML | MIT | 1.2 MiB | 176 KiB |
| Bash (for shell) | MIT | 9.5 MiB | 1.3 MiB |

- Linked together with a trivial `main`, stripped: **10 MB** added to the
  app, before Neon itself. Swift is half of it, and TypeScript + TSX are
  two near-identical 1.4 MB parsers because both languages are claimed.
- Build time, single-threaded `clang -O2` on this Mac: runtime 3.5 s,
  parsers about 5.4 s in total (Swift 2.2 s of it) — roughly 9 s added to
  every clean build, plus Neon.
- The Swift grammar's `parser.c` is **not in its git repository**
  (`.gitignore` excludes `/src/*` except `scanner.c` and the JSON). It
  must be generated with the tree-sitter CLI at build or vendoring time,
  and the generated file (26 MiB) then has to be pinned and updated by
  hand. The other grammars commit their `parser.c`.
- Licences are not a blocker: runtime and every grammar above are MIT;
  Neon is BSD-3-Clause. Notices would go in `THIRD-PARTY-NOTICES.md`.
- Safety: tree-sitter and the external scanners are C running **in our
  process** on files from strangers. A parser bug is an app crash, and
  there is no sandbox or timeout boundary unless we parse in a helper
  process. Tree-sitter is built for editors and widely fuzzed, but it is
  still native code we cannot audit line by line, and eight grammars is
  eight times the surface. Our tokenizer is plain Swift over `[UInt16]`;
  its worst case is a wrong colour, never a crash (tested so far).
- Exactness: tree-sitter colours from real parse trees and capture
  queries, and reports real syntax errors (`ERROR` nodes) in every
  language. Our tokenizer is heuristic outside JSON: keywords, strings,
  comments, numbers and obvious types are right; it cannot tell a local
  variable from a type, or validate Swift/Python/TS syntax.

For scale, our engine on the same Mac (release build): a 1 MB JSON file
colours in 30 ms and checks in 62 ms; one key typed in its middle
recolours in 0.004 ms (best of 20). Colouring stops at
`CodeHighlighter.coloringLimitUTF16` (4,194,304 UTF-16 units); past that
the file opens as plain text with correct line numbers.

## Consequences

- No new package, no C code, no app-size or build-time cost, and no
  licence notices to maintain — today.
- JSON gets exact errors (first error only, marked on the line it belongs
  to, e.g. a missing comma) and a lossless Format action. The other
  seven languages get colours but no syntax-error marks; a broken Swift
  file colours sensibly and says nothing.
- If the pilot later wants errors in every language, the cost is the
  10 MB and ~9 s above, generated Swift parser upkeep, Neon pinned
  behind our own type (Neon's own page says it is not quite ready for
  release), and a decision on parsing untrusted files in-process.
- The editor card connects to `CodeHighlighter` either way; adopting
  tree-sitter later replaces the tokenizer internals, not the editor.

## Alternatives considered

- **Adopt tree-sitter through Neon now.** Gives real syntax errors and
  exact colour scopes in all languages. Rejected for now: 10 MB and a
  generated 26 MiB Swift parser for a feature (non-JSON errors) nobody
  has asked the editor to show yet, plus in-process C on stranger files.
- **Our tokenizer, JSON-only errors (proposed).** Zero added size or
  dependencies; exact where it matters most (JSON is the file kind people
  paste, break and reformat). Its colours are heuristic outside JSON.
- **Highlight.js / a JavaScript highlighter.** Rejected: a web runtime in
  a native editor, and worse fit than tree-sitter on every axis.
- **A syntax-highlighting package with no parser.** Rejected: same
  heuristic colours as ours, with a dependency and no path to errors.

## Verification

- C17 suites in `ContextDomainTests/Code/`: 30 handwritten snippets per
  language tokenize with non-overlapping ranges that never split a
  surrogate pair; 20,000 seeded random edits recolour to exactly the
  from-scratch tokens; `JSONCheck` agrees with `JSONSerialization` on
  50,000 seeded broken and whole texts except the deliberate differences
  documented on it (trailing commas, overflowing numbers, depth past
  ~512); formatting preserves key order, number and escape spellings and
  duplicate keys, parses to the same value, and is idempotent.
- Tree-sitter figures above were measured locally from the public
  sources (HEAD of each grammar, 2026-12-25, `clang -O2`, arm64) and the throwaway build was deleted.
- Not tested: Neon itself (not added), tree-sitter on hostile files,
  and any editor wiring — that is the other half of C17.
