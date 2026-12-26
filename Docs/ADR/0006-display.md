# ADR-0006: Separate saving and presenting a note

Status: proposed
Date: 2026-12-26

## Context

A caller can ask for a durable result, open something the person already has, or save on one Mac and display on another. The creator and the app that opens the file may differ.

## Decision

Use the existing stdio MCP server directly. `create_note` goes through `Workspace.apply` and the key ledger. It may take `request` alongside `sources`. Save these with the existing creator field (`opened_by`, retained for compatibility) in Markdown frontmatter. The caller must obtain permission before sending the person's words. The request is part of the file and will travel with it.

`show_note` takes only the vault-relative path. Supply the current client's label on the presentation link. The label is informational, confers no permissions and can be supplied by any local app. Keep the request, note body and sources out of URLs. A bare link has no attribution for the display. Display never rewrites the note.

## Consequences

The caller owns the user's intent, retry key and fallback. Reuse the key for retries within the ledger's 30 days. Keep the returned path after a successful save and retry only display. Launch Services accepting a link alone cannot prove that the editor received focus. Client identity is self-reported.

## Alternatives considered

A combined save-and-open operation would require both actions on one machine. A second persistent database for attribution could diverge from the file.

## Verification

Use URL round trips, MCP calls against a temporary workspace, a recording opener, and an isolated app launch. See [the checks](../../Plans/active/display-surface.md).
