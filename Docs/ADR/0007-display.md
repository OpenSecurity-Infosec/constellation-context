# ADR-0007: Separate saving and presenting a note

Status: proposed
Date: 2026-12-26

## Context

A caller can ask for a durable result, open something the person already has, or save on one Mac and display on another. The creator and the app that opens the file may differ.

## Decision

Use the existing stdio MCP server directly. `create_note` goes through `Workspace.apply` and the key ledger. It may take `request` alongside `sources`. Save these with the existing creator field (`opened_by`, retained for compatibility) in Markdown frontmatter. The caller must obtain permission before sending the person's words. The request is part of the file and will travel with it.

`show_note` takes a vault-relative path. For compatibility the default is to send a link with the current client's label. A bare link has no attribution for the display. A named client can set `confirm: true` to wait for the app to acknowledge opening that path or offering it for a click. Display never rewrites the note.

Named links and confirmed delivery share one decision in the editor. Check for input in both windows before and after resolving the path. An active prompt, composition, selection drag or recent typing (including dictation) leaves an Open offer. Refuse a target with pending edits to it or its possible companions, including a failed save after navigation. Recheck the real path, client list, privacy, companion marks and destination on Open before changing focus. A bare link from the person still works for a private note.

Confirmed delivery, `ask` and `look` use one-use UUID links. Only an opaque identifier travels through Launch Services. The two processes exchange size-limited messages in a private temporary directory scoped to the vault. They check ownership, age, message type and the page again. The app label is self-reported and confers no permissions. The local user account is the trust boundary.

The confirmation follows the window that opened the item. For a pad editor it checks the caret’s owner. For the Library it checks both the selection and the page loaded in the editor. Both require the active, visible key window. A focused question or cell field holds delivery even during a pause. An open cell counts as a pending edit on the row’s file until submission succeeds or the person cancels it. Do not replace its table while a draft remains. Hold delivery while a board needs to settle and recheck access before changing the selection. A pending Keep From AIs or Leave Out write blocks page access even after Library navigation.

The Vision calls for the page to stay ready for typing. A single non-activating panel lets the person accept a delayed note, answer one question or consent to sharing the current saved selection and a picture of the visible text. Dismissal, switching pages or expiry gives the caller no page content.

`show` sends a single original or a temporary walkthrough over the same one-use link mechanism. The sender receives a dispatch receipt. The app waits for the person to choose Open because it cannot verify who initiated a presentation. Escape returns the original editor, its selection and its scroll position. `look` renders saved text using the editor’s visible character range. Both the picture and selection omit collapsed front matter, hidden table definitions and link destinations hidden by Markdown styling. It never captures the desktop or includes the contents of a rendered table.

The optional `experimental.workspaceScope.id` in MCP initialization identifies the resolved vault by a digest of its path. A registration with `display.scoped` requires the caller to bind this identifier to the request before sending any tool arguments. A restarted client must verify the binding again. A different path stops the request, including a retry after a lost save reply. Replacing a folder at the same location is outside this check.

Handing a checkbox to an AI and taking it back are explicit Note menu actions. They give the person control over where progress can appear without putting another control on the canvas. The AI can `take` only its own handed lines. `report` applies through the existing undoable turn mechanism and rechecks the AI’s current permission. Taking back a line stops future reports and leaves earlier work untouched. The AI cannot recall a task or tick the checkbox through these tools.

The editor keeps Undo for ten seconds per fresh change. On a repeat file notification, recheck the note’s visibility and refresh the whole turn, preserving the original deadlines. Order the answers by their most recent write on this page. A turn can have started much earlier, saved in several notes or shared its start second with another turn. Store optional fractional seconds on each save for ordering; older records use the turn’s start time. Bind a press to the turn the editor showed, even while another save is being located. If the lock is busy or another window changed the turn, refresh and let the person retry within that interval. A later edit to other words stays intact.

Library selection changes invalidate an outstanding request for an original, even if the person returns to the same item. An unfinished pack question still lives in the window when an ordinary note is selected. Protect it on Open as well as on automatic delivery. The person can return to the pack to finish or close the question.

The separate **Hand Plan to Servitor for Review** menu action makes the scope visible: a plan covers several child checkboxes, while a normal handoff covers one line. A review reads the saved children two spaces below an open `Plan:` checkbox. Only a named client with the same claim can report. Each working report names the current step by a digest of its normalized text. The store checks the order and step identity again against the version used for the edit. The same step in another position counts once. The review skips ticked and fully struck-out steps. A leading `!` requires the person to decide. This first version only allows feedback through undoable turns. It does not execute plan actions.

**Hand Plan to Servitor for Drafts** separates writing from review so the person chooses which work may appear on the page (Vision § AI works on the page). Store that choice with the handoff. Existing records default to their original scope. A caller must request drafts explicitly and receive confirmation of that scope. Only `Draft: …` steps can produce text. Any other open step pauses the plan. Enforce this when taking a step and when writing the reply. The only permitted effect is an undoable draft or summary beneath the plan. No plan text authorizes outside actions.

After a pause, the person can repeat the same plan menu action on the same parent. This retires the previous session and releases its claim immediately. A fresh request continues from the remaining saved steps. Accepted reviews and drafts still count. A waiting suggestion needs a decision first, and rejecting or undoing feedback stops continuation. A new voice request alone cannot displace an active claim.

The saved list can lag behind a strikeout. For local editors, signal pending changes with shared, nonblocking open-file-description locks on ranges of the vault directory. Use one descriptor per workspace. A note ID selects the range so the signal follows a rename and survives atomic file replacement. The signal carries no text. Hold it through composition, a pending drop, staged typing and failed saves. On a clean save the last editor releases it. A separate reader queries the range and compares the saved bytes again before returning a step. An unrelated note can continue. Ordinary one-line replies keep their existing merge behavior.

On a busy plan, MCP waits once for 850 ms outside the handoff and turn locks, then checks access and the step again. It follows the same record through a rename. A parent that disappears or is checked during that wait stops the call. An already placed report can return its receipt.

Concurrent answers can replace the note between hashing and reading its privacy marks. For `report`, retry that access check only on a detected version change. Allow six replacements and a final read so each duplicate in a six-answer batch can receive its receipt. Reopen the same claim, check the current path and companions, and read the permission level again before writing. A private, missing or continuously changing note gives the same refusal because its visibility is unverified. The retry loop ends before any change to the note or turn.

Finish composition in every editor before leaving a vault. If a final save fails, retire the claim and pause the plan until the person hands it over again. Verify a conflict copy in the original vault, including for a pad note that has since closed. If pausing or recovery fails, refuse the switch. Quitting has one path: a board and linked notes first, within their time limit, then plans and the notes of this vault. What a linked vault didn’t take goes into a note in Scratch. If that can’t be written either, the vault stays open. At quit, ask once before giving up unsaved edits and default to **Keep Open** so the person can preserve their Markdown (Vision § Files are the truth). Change the folder in Settings only after the switch succeeds. The editor, prompt and history follow the current workspace. Release closed pads so a retained window cannot hold a pending edit indefinitely.

If a locked note moved to the Void, verify a byte-for-byte copy of its unsaved text in the same trash folder. A trash date alone cannot prove that the move succeeded. Refuse to switch if the file stayed in the live folder or the recovery copy cannot be verified. A paused plan requires a new handoff even after a refused switch or **Keep Open**.

When another Context process saves and renames a clean note before the editor refreshes, its inode can change. Check the peer's current index for a single matching file in the same folder. Ignore stale intermediate names. A Clipboard filename can be reused within a second. Keep each clip's ID and expiry with its own file, including when an edit canceled expiry.

The system releases the locks on exit. A crash before saving or pausing can lose unsaved changes. Forced termination, unavailable or unwritable handoff state at termination, failure to acquire both kinds of lock, edits on another Mac and replacing the vault directory while it is open fall outside the guarantee. A recovery copy requires a writable destination.

For pointing, a numbered preview lets the person check what an AI would act on without interrupting the editor (Vision § AI works on the page). Match measured microphone intervals to local pane IDs on one walkthrough step. The clock is milliseconds of system uptime on the same Mac. Keep at most ten seconds of observations, only during speech with permission. A match needs a 150 ms rest spanning the word. Show nearby possibilities with question marks when unsure. Ending a session consumes its observations; moving to another step clears the preview. A match grants no permission and triggers no action.

The first live preview needs a separate, one-use menu action because the person must be able to try an instruction without sending it to the minds or moving anything (Vision § AI works on the page). It uses an isolated listener while ordinary voice is off. Only a recent, approved, scoped walkthrough can receive the request. Context asks on the current step. The person can decline without changing the keyboard or page. A fresh, user-private FIFO carries speech start, end and measured intervals in order, without a transcript, pointer history or audio file. The FIFO is scoped by the same workspace digest as the MCP session. The OS closes the stream if the sender exits. The app discards incomplete, late and out-of-order messages. Matching and clarification stay in Context.

Context allows three seconds from consent for an empty line announcing the writer and 25 seconds total. On macOS a FIFO can remain writable according to `poll` after the reader exits. Servitor checks by writing an empty line with blocking and `SIGPIPE` disabled. Closing the reader revokes access even during microphone preparation. A final recognized without a speech start uses up consent and produces no match.

On Macs where Apple's `SpeechTranscriber` is unavailable, the isolated preview can use an installed US English `DictationTranscriber`. It requests no download. Only measured word intervals qualify. A misheard word can leave a preview incomplete. Testing with synthesized audio does not establish accuracy with a microphone and pointer.

For a filtered table the visible result index identifies the row on this step. The badge follows the visible cells if the table was scrolled horizontally. For a board, map the pointer through the read-only view’s camera and test the visible geometry in reverse paint order. Locked objects still count. Clip paths before applying hit tolerance and include the inside of filled loops. This uses the geometry of the object, so it does not follow every irregularity of a hand-drawn stroke. Neither identifier leaves Context.

The A and B choices distinguish two possible references within the same pane without adding a persistent control (Vision § AI works on the page). Place those badges before the other numbers and reserve their rectangles. Offer actionable questions first, keeping each word’s original number. A changed layout clears the preview, including unanswered choices.

Keep the note version with each waiting plan reply. Recheck it on Keep, even after reopening Context. A step may have been struck out or moved while the reply was waiting, even when the insertion point still matches. Show a conflict in that case. Treat an unsaved PDF companion note as a pending edit. Protect an open circle and any PDF question or reply from outside navigation, even when the field no longer has focus.

## Consequences

The caller owns the user's intent, retry key and fallback. For a write-up it must supply real source paths. Direct dictation can omit them. Reserve the provider across restarts before saving or claiming a checkbox. Reuse the key for retries within the ledger's 30 days. Keep the returned path after a successful save and retry only display. Launch Services accepting a link alone cannot prove that the editor received focus. Client identity is self-reported.

An unfinished handoff keeps a note snapshot under `.context/handed` for relocation after edits. Context blacks out recognized secrets across the whole note before recording the snapshot. It keeps line numbers and uses offsets from the original file for the edit. A matching prose line after an edit makes an otherwise unique checkbox ambiguous. Finishing or recalling clears the snapshot and the task text. After one hour of silence a different session of the same AI may take over. The old session's key stays bound so a retry cannot take a different line. The queue needs the same protection as the vault.

## Alternatives considered

A combined save-and-open operation would require both actions on one machine. A second persistent database for attribution could diverge from the file.

## Verification

Use URL round trips, MCP calls against a temporary workspace, a recording opener, and an isolated app launch. See [the checks](../../Plans/active/display-surface.md).
