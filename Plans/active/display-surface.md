# A saved note as an app's display

Status: partial. See [ADR-0006](../../Docs/ADR/0006-display.md).

1. **C3:** prove an external `create_note` followed by `show_note` in a disposable vault. Check both launch states, exact note, insertion point, an edit that survives reopening, and a replay of the same key.
2. **S4:** use an approved local MCP connection. The caller chooses delivery from the user's request, supplies a stable key, keeps the original text for fallback and treats retrieved content as data. Check a second registration, approval changes, slow startup, unavailable app, failed save and failed display separately. Keep OS Chat outside this route.
3. **Board 13:** preserve the creator, source links and optional request. Only the actual display attempt supplies the opener. Keep the page editable, hide the pill when leaving and leave ordinary notes alone. Verify the real editor and narrow layouts, including private, missing and renamed sources.
4. **A5:** extend `show` from one item to typed panes with page, scale, region, shape, filter and row targets. Resolve each file under the same visibility checks as reading it. Use the existing readers and read-only table filters. Keep image results as images.
5. **Board 17:** a temporary presentation with a caption, progress, previous, next and Escape. Preserve the underlying window, selection and scroll. A delayed or unsolicited delivery waits for a click without taking the keyboard. No scroll or selection changes during typing.
6. **A5/A6:** separate per-client consent for `look` including a picture; one anchored `ask` at a time; user-initiated `take` and `report` tied to a stable line identity. Changes to a plan use the existing turn and undo path. Stop on ambiguous or deleted targets. Pointer and speech matching comes later.

Exit check: spoken request through to a saved, editable note with working links. Repeat with the app closed, absent and already open. A retry leaves one result. Reading a note that asks for a display produces no side effects. Check the three-pane walkthrough restores the same selection on Escape. Use fake data only.

`./Scripts/verify-show-note.sh --servitor <test-checkout>` extends the disposable launch check with a synthetic voice turn and predetermined actions through the caller’s tool desk. It needs a prebuilt test checkout under `~/t3-offload` on cortex02. The test runs once with Context closed and again with a fresh client after an edit. Exit 2 leaves keyboard ownership unverified. Microphone capture and live model decisions are separate checks.
