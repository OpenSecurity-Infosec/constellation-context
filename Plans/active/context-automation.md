# Minimal project automation

Vision principle 5 and the Later automation roadmap justify a local CLI and
stdio MCP server sharing three operations: list projects, print assembled
context, and add a document. ContextAutomation depends on Store, Vault and
Harness; additions call Workspace.apply and assembly uses ContextAssembler.
No UI, network listener, settings, secrets or dependencies are added.

Use `swift run contextctl --vault /absolute/base/vault list-projects`,
`print-context PROJECT`, `add-document PROJECT FILE`, or `mcp` for newline JSON-RPC
stdio. The default vault is ~/Context; pass --vault for a relocated base vault.
Linked connectors are not loaded in this slice: printing fails explicitly when
assembly reports missing references or other warnings. No partial context is
silently delivered. MCP clients launch the executable with `mcp` as argument.

Owner checks: use a disposable project to compare CLI context with app copy,
add a document while the app is open and verify refresh/restart, and connect an
MCP client to list tools, list projects, read context and add a temporary file.

## MCP server (card A0)

- Protocol versions, newest first: `2025-11-25`, `2025-06-18`, `2025-03-26`,
  `2024-11-05`. `initialize` answers with the client's requested version when
  supported, otherwise the newest. The wire behaviour relied on (newline
  stdio framing, `ping`, `tools/list`, `tools/call` with text content,
  annotations, `isError`) is the same in all four; current tools send no
  `structuredContent`, so nothing version-specific leaks to older clients.
- Arguments are `[String: JSONValue]` (`JSONValue.swift`): string, integer,
  number, boolean, array, object, null, with typed accessors. Booleans never
  decode as numbers. A missing or null `arguments` means an empty object.
- A tool returns a `ToolReply` (`ToolReply.swift`): content blocks (only
  `.text` today; card A1 adds image/audio/link cases there), optional
  `structuredContent`, and `isError`.
- One file per tool under `Sources/ContextAutomation/Tools/`, each a
  `ContextTool` (name, title, description, input schema, `readOnlyHint`,
  run) plus one line in `ToolRegistry.standard`
  (`list_projects`, `print_context` read-only; `add_document` not).

### `search_context` (card C4)

| | |
| --- | --- |
| `query` | Required, at most 500 characters. Every word must be there; quoted words stay together. Case, accents on Latin letters, and Hebrew and Arabic vowel marks don't count. The last word of a term matches the start of a word. |
| `project` | Optional, the exact name from `list_projects`. |
| `limit` | 1 to 20, default 8. |
| Each result | `path` for `read_file` (or `read_note`), `title`, `kind`, `modified`, `snippet`, and `place` when there is one. |
| `more` | Yes or no: at least one more file that may be shown matches. |
| `truncated` | Two seconds were up before everything was searched. "No matches" is never said then. |
| Order | Matches in the title or file name, then the newest, then by path. |
| Size | At most 10 KB for the whole reply. Passages get shorter first, then results are dropped. |
| What may be seen | `FileGate`, the rule of `read_file`, with marks and companions in both places. Passwords are covered before matching and cutting. |
| File names | Shown as they are, so the AI can open the file; a bare token no label marks as a secret is shown too. |
| Not searched | Clipboard, trash, dot-files, links, text files over 5 MB, other files over 100 MB. |
| Time | It grows with the number of private notes, so it shows roughly how many there are, but not their words. That is accepted. |

The index is only read. It answers for files that have not changed since;
the others are read themselves, and so are all of them when there is no usable
index or it stays locked for 250 ms. Both ways give the same answer, except that a
few very rare letters typed in capitals are found only without the index.

### `edit`, `undo`, and what each AI may do

| | |
| --- | --- |
| `edit` | `path`, `base` (the `version` from `read_note`), `changes` (`find`, `replace`, and `why` if given), and if wanted `turn`, `did` and `more` (true while other edits of the same turn follow, so that the page can say "still writing"). All changes are made, or none. Answers `path`, `state` (`saved` or `waiting`), `version` and `turn`. |
| `undo` | `turn`. Answers each note's `path` and `state`: `undone`, `nothing_saved`, `stays_saved`, `needs_person`, `missing`, `read_only` or `not_saved`. |
| Which notes | Scratch, a project's `context.md` and its `docs`. `read_note` reads Markdown notes in other folders too; for one of those `edit` (and `show_note`) says that it can be read but not edited (opened). A private note, a companion, a note with parts left out for AIs, a text over 20 MB, a Client data pack that does not list this AI and a missing note all answer "No note called …". |
| The only way in | `Workspace.apply(.agent(…))`. |

| Level | `edit` | `undo` |
| --- | --- | --- |
| `reads`, where every AI starts | Refused | Refused |
| `suggests` | Waits until the person keeps it | Withdraws what waits. What was saved stays, and the person can undo it |
| `writes` | Saved at once, or waits when the setting "When a writing AI changes something" says so | Takes back all of the turn |

Reading, searching, `create_note` and `add_document` work at every level: they
read or add, and change nothing that is there.

- **Where the level comes from.** `ais.known.<name>.may` in the app's
  `settings.json`, read again at every call (`AILevels.swift`). A missing or
  damaged file, a level or a key under `ais` that this version doesn't know:
  the AI only reads. So does a file with the same key twice in one object,
  anywhere in it: Foundation would silently keep one of them. No tool writes that file, and no AI may change the setting.
- **Companions.** Every tool that hands over a file, or its name, asks
  `CompanionRule`. `add_document` answers for a file kept from AIs as for one
  that isn't there, and `show_note` for one whose companion is private or
  unclear. To find companions that lost their file without opening every note,
  `read_note`, `read_file`, `edit` and `show_note` take the plain notes from the
  search index as far as it is up to date (`IndexedCompanions.swift`).
- **This is a guard against mistakes and not a wall.** The name is what the AI
  calls itself in `initialize` (`clientInfo.name`, cleaned to one line of at
  most 64 characters). Any program the person runs could use another AI's name,
  or write the files itself. An AI without a name only reads. The first name of
  a connection counts until it ends.
- **Passwords.** `read_note` shows `[blacked out]`, also for a plain word where the
  note says that it is one, and an edit holding that mark is refused. Words that
  reach into a password are "not in the note", so it can't be guessed letter by letter, and it can't be changed. An edit that
  would make Context stop recognizing one, by changing "Password:" beside it,
  is refused, and an undo that would do it is left to the person. This is
  checked when the AI asks. It isn't checked again when the person keeps a waiting edit.
- **Unsaved words.** `contextctl` can't see what is typed in the app and not
  saved yet (about 0.6 seconds). It edits the file, and the app joins both when it
  saves. Where both changed the same words, the person's stay, although the AI
  was told "saved".
- **An old `base`** is fine as long as the words to replace are still there once.
- **Stopped in the middle** of an edit, the note is as before or as after. If it is as
  before, the change waits in the turn, and `undo` withdraws it.
- No answer quotes the note. `find` is matched byte for byte, so in a note with
  Windows line ends it must have those.
- Levels for each folder and pack are not built. They belong in `AIGrant`.

### `show`, `ask`, `look`, `take` and `report`

For an AI that uses Context as its screen ([ADR-0007](../../Docs/ADR/0007-display.md)).
A file kept from AIs is missing here as everywhere, and the app asks again before
it shows or shares anything.

| | |
| --- | --- |
| `show` | An original (`path`), or a walkthrough (`title`, `steps`). The person clicks Open first. |
| `ask` | One question with two to six choices, on the open note. |
| `look` | The open note's path, selection and a picture of its visible text, once and only when the person shares it. Not of a note that has a password in it or something unsaved. |
| `take` | The next checkbox or plan step the person handed to this AI. |
| `report` | Its answer, below that line. Refused at `reads`; saved or waiting like `edit`. |

- Errors say what was wrong (`ToolError.swift`): unknown project/tool names
  get the closest known names (edit distance, then shared prefix), and a
  missing or wrongly typed argument names the argument and expected type.
  Tool failures are `isError` results; malformed requests, unknown tools
  and unknown methods are JSON-RPC errors. Messages never carry a full
  disk path, note text or a raw Swift error, and echoed caller text is
  truncated.
- The stdio loop survives empty and malformed lines, notifications (never
  answered, never run), batch arrays (answered element by element as one
  array line; an empty batch is one invalid-request error) and string,
  number or null ids (preserved exactly). Only protocol messages go to
  stdout. The CLI commands above behave exactly as before.
