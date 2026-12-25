# ADR-0005: Code colors and syntax errors: our own lexer or tree-sitter

Status: accepted
Date: 2026-12-25, measured again after the engine was rewritten

## Context

Code files (JSON, TypeScript, TSX, JavaScript, Swift, Python, YAML, shell)
open in Context's own editor with colors, line numbers and, for JSON, syntax
errors. The sprint plan named tree-sitter through Neon. This ADR compares it
with the engine in `Sources/ContextDomain/Code/`.

The first version of that engine was rejected in review: 167 of 400 real
JavaScript files ended inside a string that had long been closed. The numbers
below are for the rewrite.

## Decision

Use our own lexer. Do not add tree-sitter now.

- `CodeHighlighter` keeps the state each line starts in. An edit colors about
  16,000 units from the edited line; the editor calls `colorMore()` when idle
  for the rest. Colors carry the version of the text they were made for.
- Where the lexer has to guess, a wrong guess ends with its line where the
  language allows it.
- `JSONCheck` finds the first JSON error. Other languages get no error marks.
- Revisit tree-sitter if we want syntax errors in the other languages, or
  colors by meaning (this name is a type, that one a parameter).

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
  eight times the surface. Our lexer is Swift with bounds checks: a fault
  in it can still stop the app, but cannot write over memory.
- Exactness: tree-sitter colours from real parse trees and capture
  queries, and reports real syntax errors (`ERROR` nodes) in every
  language. Ours knows words and what surrounds them. It cannot tell a
  variable from a type, or say that Swift, Python or TypeScript is broken.

## What our colors get right and wrong (measured)

Every character of real, whole files from public repositories and packages was
compared with a parser for that language: is it in a string, in a comment, or
in neither? "Ends open" counts files that end inside something already closed.

| Language | Compared with | Files | Ends open | Files with a difference |
| --- | --- | --- | --- | --- |
| JavaScript | TypeScript's parser | 2,205 | 0 | 0 |
| TypeScript | TypeScript's parser | 2,228 | 0 | 0 |
| TSX | TypeScript's parser | 888 | 0 | 1 |
| Python | `tokenize` | 3,728 | 0 | 1 |
| Swift | SourceKit | 2,030 | 0 | 3 (regex literals SourceKit does not mark) |
| YAML | the `yaml` package | 1,131 | 0 | 8 |
| Shell | `bash -n` | 3,028 | 0 | see below |

For shell there was no parser that gives places, so 17,206 beginnings of files
were given to `bash -n`: we agreed each time on whether a quote or heredoc was
open there. An independent review sampled 300 whole shell files and found 2
ending inside a string, both at a lone `$` just before the `}` closing a
parameter expansion. That case is fixed; the same check over 772 shell files
from bash-it and oh-my-zsh now finds none ending open. More than half of the
files were first seen after the rules were written; the only change they led
to was for a byte order mark.

Known to be wrong:

- Names: a variable has no color of its own, and any capitalized word looks
  like a type. A word such as `type` or `get` is judged by what follows it.
- Python and Swift: a line break inside `{ }` or `\( )` in a one-line string
  ends the string's color there. New versions of both languages allow it.
- YAML: a quote that starts a continued line of plain text looks like a string.
  `{{name}}` in a template that is not YAML yet is not a key.
- TSX: strings inside a tag's type arguments have the type color.
- JavaScript: a regex at the start of a line after `}` looks like a division.
- zsh is read as bash.
- Past 10,000 units a line is plain, and what it opens there is not followed.
- Past 200 nested levels the colors stay those of the surroundings.

Speed on Apple silicon, release build, processor time: a key, with the colors
of the screen, takes at most 2.3 ms in a 1 MB file, in any language, on one
line or many, whatever is typed. In a 20 MB file it takes at most 5.6 ms
(independent review, per key: JSON 5.6 ms, YAML 5.1 ms, shell 4.8 ms).
Opening or pasting 1 MB takes about 5 ms. An idle step takes under 1 ms. Checking
1 MB of JSON takes about 20 ms and formatting it about 55 ms, so neither
belongs on the main thread.

## Consequences

- No new package, no C code, no added app size, no notices to maintain.
- JSON gets exact errors and a Format action that changes only white space. It
  refuses, with a sentence, when a comment's place is not certain.
- A new syntax in one of these languages may need a change here.
- With tree-sitter later, `CodeHighlighter` stays and its lexer goes.

## Alternatives considered

- **tree-sitter through Neon now.** It gives syntax errors and colors by
  meaning. It costs 10 MB, a generated 26 MiB Swift parser and C code in our
  process on files from strangers, for errors nobody has asked for yet.
- **highlight.js.** A web runtime in a native editor.

## Verification

- `CodeHighlighterTests`: random edits equal starting again, for lines and
  colors, also while coloring is under way; hostile text takes even time.
- `CodeColorTests`: what a person expects, one case per line.
- `CodeRealFilesTests`: opt-in, takes a folder of real code.
- `JSONCheckTests`, `JSONFormatTests`. Outside the repo, 100,000 random texts
  got the same yes or no from Python's `json`.
- The tree-sitter figures are from the first version of this ADR and were not
  measured again. Not tested: Neon, tree-sitter on hostile files, speed on
  Intel, and the editor, which is the other half of C17.
