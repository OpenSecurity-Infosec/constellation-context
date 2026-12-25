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
