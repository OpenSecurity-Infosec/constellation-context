# A saved note as an app's display

Status: partial. See [ADR-0006](../../Docs/ADR/0006-display.md).

1. **C3:** prove an external `create_note` followed by `show_note` in a disposable vault. Check both launch states, exact note, insertion point, an edit that survives reopening, and a replay of the same key.
2. **S4:** use an approved local MCP connection. The caller chooses delivery from the user's request, supplies a stable key, keeps the original text for fallback and treats retrieved content as data. Check a second registration, approval changes, slow startup, unavailable app, failed save and failed display separately. Keep OS Chat outside this route.
3. **Board 13:** preserve the creator, source links and optional request. Only the actual display attempt supplies the opener. Keep the page editable, hide the pill when leaving and leave ordinary notes alone. Verify the real editor and narrow layouts, including private, missing and renamed sources.
4. **A5:** extend `show` from one item to typed panes with page, scale, region, shape, filter and row targets. Resolve each file under the same visibility checks as reading it. Use the existing readers and read-only table filters. Keep image results as images.
5. **Board 17:** a temporary presentation with a caption, progress, previous, next and Escape. Preserve the underlying window, selection and scroll. A delayed or unsolicited delivery waits for a click without taking the keyboard. No scroll or selection changes during typing.
6. **A5/A6:** separate per-client consent for `look` including a picture; one anchored `ask` at a time; user-initiated `take` and `report` tied to a stable line identity. Changes to a plan use the existing turn and undo path. Stop on ambiguous or deleted targets. Pointer and speech matching comes later.
7. **A16, first slice:** review a handed Markdown plan one step at a time. Use a `Plan:` checkbox and directly indented checkboxes. Read the saved list again between steps. Skip checked and crossed-out steps, respect new order and additions, and stop on an ambiguous target or an explicit permission marker. Keep ordinary handoffs separate. The only change allowed during review is an undoable report under the parent. Plan text never grants permission for actions.

Exit check: spoken request through to a saved, editable note with working links. Repeat with the app closed, absent and already open. A retry leaves one result. Reading a note that asks for a display produces no side effects. Check the three-pane walkthrough restores the same selection on Escape. Use fake data only.

`./Scripts/verify-show-note.sh --servitor <test-checkout>` extends the disposable launch check with a synthetic voice turn and predetermined actions through the caller’s tool desk. It needs a prebuilt test checkout under `~/t3-offload` on cortex02. The test runs once with Context closed and again with a fresh client after an edit. Exit 2 leaves keyboard ownership unverified. Microphone capture and live model decisions are separate checks.

## Integration checks

- Inspect the launched editor's creator, request, enabled source links, collapsed header, selection and focus. Send a walkthrough through MCP and Launch Services; require Open before starting, advance a step and restore the editor with Escape. The three-pane picture, board and filtered table have a separate window test with synthetic recognition results on Intel.
- Exercise a real Note menu handoff in the disposable vault. Use a new helper for each level: reads refuses reporting, suggests holds it for acceptance, writes with immediate saving places one answer, and a subsequent take returns finished. Verify that removing the box, revoking the claim or losing a session never redirects a retry.
- Check the scoped MCP registration with a helper that changes workspaces after dropping a save reply. A new caller must stop before sending tool arguments into the other workspace.
- Repeat the same write-up after omitting sources on the first attempt and after restarting with a second approved provider. Check that only the original provider receives a save, and only with sources.
- Check a checkbox converted to prose while identical prose in another section becomes a checkbox. Both taking and reporting must stop. Check that relocation snapshots omit recognized passwords and that a finished claim returns no task text.
- Select words in the launched editor. Answer `ask`, dismiss `look`, choose Share once, then dismiss another `look`. Verify the selection and PNG arrive only with permission. Exercise the same path through the caller, including JPEG decoding and refusal of a repeated prompt for the same turn. The disposable app drives the callbacks used by the buttons. Check real pointer clicks separately.
- On the checkbox menu, a successful handoff or recall briefly confirms the result. Typing, leaving the note or a lock warning clears the confirmation. A pending proposal keeps its controls.
- Hand a `Plan:` checkbox over for review with the separate Note menu item. Review Capacity, strike out Price in the saved fixture, then require Access and a single final summary across fresh clients. A normal checkbox handoff cannot share the steps.
- Refuse a changed step even if the insertion point stayed the same. Verify that an interrupted save and a different report key cannot repeat the review. A partially struck `!` step must still wait. A slow review can continue its own bound claim after three minutes, while a new client cannot start from those old words.

## Verification on Cortex-02

The combined launch check passed 94 assertions with 25 active-app and key-window assertions undecided while locked. The caller corrected a deliberately unsourced first attempt and recovered the original edited note on replay. It received the chosen answer, then the selected words and a JPEG of the visible text after Share once. Dismissal returned no page content. The original note, selection, scroll and first responder were preserved.

The editor, source controls and walkthrough were captured from the test window. The walkthrough window suite passed all 14 tests separately, including the 390-point capture. Its screenshot fixture substitutes recognition results; the successful real PDF test and the refusal of an unchecked PNG are separate checks. The combined test still needs an unlocked screen, then a manual voice and model check in a safe workspace before release.

The checkbox, line matching and tool suites passed all 52 tests after correcting the takeover test to find the checkbox below the inserted progress. Independent review approved the protections for matching prose, masked checkboxes and walkthrough consent. The expanded standalone launch check passed 63 assertions, including a real answer, one permitted image of the saved text, and dismissal both before and after sharing. The locked screen left 15 keyboard assertions undecided.

The caller passed 94 focused tests. Separate reruns by module passed 50 tests that had failed during the parallel run. A UI geometry failure reproduced on the unchanged baseline. The full suites remain open: the parallel runs did not finish, and the test Mac lacks speech assets. A sample of the stalled editor showed the line ruler repeatedly triggering layout. The branch now includes the upstream large-file fix and editor test corrections.

The next editor run passed the handoff, recall, undo, attribution, source-link and combined prompt-positioning checks. The large code page no longer hung but painted too much text. The run ended in the prompt tests before the final summary, despite a zero exit status. The follow-up from 24334628 bounds the painted area before the page has a height. Verification is pending.
