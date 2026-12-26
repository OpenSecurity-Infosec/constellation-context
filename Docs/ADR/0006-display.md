# ADR-0006: Separate saving and presenting a note

Status: proposed
Date: 2026-12-26

## Context

A caller can ask for a durable result, open something the person already has, or save on one Mac and display on another. The creator and the app that opens the file may differ.

## Decision

Use the existing stdio MCP server directly. `create_note` goes through `Workspace.apply` and the key ledger. It may take `request` alongside `sources`. Save these with the existing creator field (`opened_by`, retained for compatibility) in Markdown frontmatter. The caller must obtain permission before sending the person's words. The request is part of the file and will travel with it.

`show_note` takes a vault-relative path. For compatibility the default is to send a link with the current client's label. A bare link has no attribution for the display. A named client can set `confirm: true` to wait for the app to acknowledge opening that path or offering it for a click. Display never rewrites the note.

Confirmed delivery, `ask` and `look` use one-use UUID links. Only an opaque identifier travels through Launch Services. The two processes exchange size-limited messages in a private temporary directory scoped to the vault. They check ownership, age, message type and the page again. The app label is self-reported and confers no permissions. The local user account is the trust boundary.

The Vision calls for the page to stay ready for typing. A single non-activating panel lets the person accept a delayed note, answer one question or consent to sharing the current saved selection and a picture of the visible text. Dismissal, switching pages or expiry gives the caller no page content.

## Consequences

The caller owns the user's intent, retry key and fallback. Reuse the key for retries within the ledger's 30 days. Keep the returned path after a successful save and retry only display. Launch Services accepting a link alone cannot prove that the editor received focus. Client identity is self-reported.

## Alternatives considered

A combined save-and-open operation would require both actions on one machine. A second persistent database for attribution could diverge from the file.

## Verification

Use URL round trips, MCP calls against a temporary workspace, a recording opener, and an isolated app launch. See [the checks](../../Plans/active/display-surface.md).
