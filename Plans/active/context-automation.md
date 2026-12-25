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

| Argument | Type | Notes |
| --- | --- | --- |
| `query` | string, required | Words or a quoted phrase, at most 500 characters. Matching follows the index rules: case and accents do not count, the last word of a term matches a word start, quoted words stay consecutive. |
| `project` | string, optional | Exact project name from `list_projects`; only that project's folder is searched. |
| `limit` | integer, optional | 1 to 20, default 8. |

Results carry `path`, `title`, `kind`, `modified`, `snippet` (about 20
to 40 words round the match) and, when the reader gives one, `place`
(a heading, a page). `more` counts further matches when known cheaply;
`truncated` says not everything was searched. The whole answer stays
under 10 KB, the search takes at most 2 seconds, and every string goes
through `CheckedReply`. Nothing found is a normal answer with a next
step, not an error.

The index (read-only, path injected into `ToolContext`/`Automation`) is
searched first; files changed since indexing or never indexed are found
by listing the vault and comparing stamps, under count and byte caps.
Without a usable index the files are read directly with the same
matching. Every hit is re-read and re-checked (`includePrivate: false`,
`NotePrivacy`) just before it goes out, so a private note leaves no
trace in hits, counts, ordering or hints. Clipboard, `.trash`,
dot-places, files outside the vault and symlinks are never searched.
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
