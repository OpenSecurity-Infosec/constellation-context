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
