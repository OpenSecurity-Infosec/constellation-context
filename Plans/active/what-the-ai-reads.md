# What the AI reads (C21)

**State: parked on 2026-12-25, not merged.** Branch `feat/what-the-ai-reads`, from `sprint/next` at `52e39f2`. It builds. Nothing was checked by hand in the installed app, so every line here is "Partial".

A side panel in the Library lists what an AI gets of the open file, part by part. The person leaves parts out, puts them back, or keeps the whole file from AIs.

## What works, with tests

- **Saving** (`Sources/ContextStore/CompanionCommand.swift`, `CompanionStore.swift`): every change is a `ContextCommand` through `Workspace.apply` and gives back a step to undo it. A save never lands on another program's change. Tests: `CompanionCommandTests`.
- **Files that move** (`CompanionMove.swift`): rename, trash and restore take the companion along. A rename keeps the file's own ending. This layer alone is also on `fix/rename-keeps-marks`.
- **The panel** (`Apps/Context/Documents/AIReading*.swift`): eye button, More menu, right-click menu, ⌥⌘I. Off by default; while closed it reads nothing. Tests: `AIReadingTests`.
  - Compared with the answers of `read_file` for each kind of file, before and after a mark and with the whole file kept back.
  - Each state has its sentence and way out: changed since marked, marks of a renamed file, damaged companion, name taken, unreadable note in the folder, private, too large, unreadable file.
  - One ⌘Z for each change, also for rename and trash in the Library.
- **On the page**: outlines on PDFs and pictures while the panel is open, sharing one selection with the list.
- **The list**: a companion shows as a note only when its file is gone.
- **Speed**: with a 500-page PDF of 5,000 parts the main thread was held at most 39 ms while opening it, 36 ms while opening the panel and 17 ms while marking (two runs).

## What is missing

1. ~~The `NoteStore` hook~~ Done on master (`NoteStore.couldBeCompanion`, `CompanionScanTests`, `IndexedCompanionsTests`), merged here.
2. ~~The random test~~ `AIReadingRandomTests`: three seeds, 14 steps each (marks, whole-file switch, saves by another program, rename, undo, redo); no left-out word comes out of `read_file`, `read_note`, `search_context` or `print_context`, and kept words stay in `read_file`. Since 2026-12-26 also `LeaveOutRandomTests`: five seeds, 1,000 steps each, on the vault itself (marks, notes, the switch, renames and saves in Context and by another program, trash, undo, redo), with and without the index, against what the test itself knows was left out.
3. ~~`search_context`~~ is compared in the same test, without an index (the file scan). With the index it is not compared.
4. Not tested: linked vaults, "Show the Hidden Words" on a scan, text recognition that isn't ready, keyboard and VoiceOver in the panel, clicks in the real window.
5. The panel and the page don't share the selection for notes, tables and Word files. No plan for it.
6. ⌥⌘I is also the overlay's inspector. In the Library it opens this panel instead. Check that by hand.
7. ~~ADR-0003~~ updated: guarded save, `private: true`, moving companions, `.trash/Companions/`, who shows companions.
8. The full test suite was not run on this branch.

## Questions and the answers given

1. *May `NoteStore` get a hook?* Yes, see "missing" 1. It comes with the rewritten `scan` of `fix/big-vaults`. Trashed companions go to `.trash/Companions/…`.
2. *Does the person's note about a file reach AIs?* Decision D46: yes, first and marked as the person's words, checked for `private` and blacked out. It is a follow-up after N4b. Until then the panel has no field for it, because we don't show things that do nothing (D43). An existing note stays untouched. **Done on 2026-12-26 for files:** `read_file` and "Ask with this page" put it first (`PersonsNote`), and the PDF panel has the field. For any other kind of file the panel shows a note that is there, because `read_file` hands it over too. Not in packs.
3. *What about notes with marks?* Say in one sentence that AIs can't open them as a note or edit them and get the rest as a file and in search. The first part and "as a file" are proven by a test; "in search" is not.
4. *Linked vaults?* Say it, offer no marks.
5. *Hidden words in a scan?* Showing them to the person is enough.
6. *What of the screen is left out?* Thumbnails, "About 4,000 tokens a page", "Ask with this page" and "Send as". **On the screen since 2026-12-26** (`AIReadingPDF`, `PDFThumbs`, `PageAsk`). The number is for all that would go: the page, the rules, the note, the question and the earlier ones. On a PDF the switch for the whole file is in the ⋯ menu; once it is on, it is in the panel. The heading is "What the AI gets", the button "What the AI reads".
7. *Companions in lists?* ⌘K hides them all. The Library shows those without a file.
8. *May `ContextAppTests` depend on `ContextAutomation`?* Yes, tests only.
9. *Another ending typed in a rename?* The file always keeps its own.

## Found on the way

An `.excalidraw.md` board in a pad or project is only a name to `read_file`, but `read_note` gives its whole text. The panel says so.

## Next step (updated 2026-12-25)

The branch `land/what-the-ai-reads` has master merged in. The `AIGets.swift` popover (notes) and this panel (files) both work; a later card joins them behind the eye. Still open: 4, 5, 6, 8, and a pass by hand.

Older text:


Merge `sprint/next`, add the `NoteStore` hook with its test, then write the random test (2). It is the proof that matters most. Then the rest of the list, the full suite, and a pass by hand.
