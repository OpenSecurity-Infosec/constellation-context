# Context sprint: status

Updated Dec 24, 2026. This file says where each card stands, so a fresh thread can pick up. The plan it follows is `context-sprint.md`, a private document that is kept out of this public repository until Matt decides otherwise.

## Base

`origin/master` at `907b315`. All 381 tests in 66 suites pass on it on Matt's Mac (Dec 24, 2026).

- Matt's Mac had two commits that master did not: `980c728` and `4fdde93`. They are kept on `sephiroth-latest`. There were no uncommitted files.
- Master folded in the compatible parts of both on Nov 13 (`616d67a`) and dropped the Aa and code buttons, the raw Markdown switch and a second Markdown styling engine on purpose.
- So Matt's installed app (`4fdde93`) shows two buttons that this base does not have. Installing this base removes them. They can be brought back from `sephiroth-latest`.

## Cards

States: waiting, building, in review, landed. "Checked in the app" means someone saw it work in the installed app.

| Card | State | Owner | Branch or commit | Tested | Not tested |
| --- | --- | --- | --- | --- | --- |
| P1 Read OS Chat | landed | Opus 5.6 High | report only | Code read, nothing run | |
| P2 Read Servitor | landed | Opus 5.6 High | report only | Code read, nothing run | |
| P5 Read the router's existing work | landed | Sonnet 5.6 | report only | Code read, nothing run | |
| P3 Newest Context code | landed | Pilot | `sephiroth-latest` | Full suite on the base | |
| P4 Contracts | landed | Pilot | D26 to D35 | | |
| O1 Storage interface (another repo) | ready, needs a thread in that project | Opus 5.6 Low | | | |
| C1 Copy, paste, undo | landed | Ember 1.1 High | `cf169fb` | 471 tests on Matt's Mac. The Edit menu was read in the running app | Pressing ⌘C, ⌘X and ⌘V needs a check by hand, because tests may not use the real clipboard |
| A0 MCP server repair | landed | Ember 1.1 High | `20e0489` | 15 automation tests, one session by hand over a pipe | Claude Code is the only real client tried |
| M1 Usage on every model call | landed | Ember 1.1 High | `20e0489` | 59 AI tests with fakes | Never run against the live router. Nothing is stored or limited until M2 |
| N1 Settings registry | landed | Opus 5.6 Low | `b30d750` | 465 tests on Matt's Mac, old files load and nothing is lost | No screen shows it until N2. Nothing enforces "an AI may change this" yet. The token limits are samples Matt has not confirmed |
| C15 Vim mode (engine) | review said land after small fixes; being fixed | Opus 5.6 High took over from Ember 1.1; Ember reviews | `feat/vim-engine` | 1,233 tests on its branch. Against the real Vim: 5 of 20,000 single commands and 69 of 10,000 sequences differ, most of them Vim's own quirks or choices | Not connected to the editor. `:`, `=`, `gq`, `z`, Ctrl-v and Ctrl-o do nothing for now. The reviewer's own 2,454 everyday sequences match Vim. A macro without an end holds the app for a second; being fixed. A real text view and input method are untried. Owns `Sources/ContextDomain/Vim/*` |
| C16 Open any file: contract | landed | Opus 5.6 Low, reviewed by Ember 1.1 | `2da1d6a` | 531 tests on Matt's Mac | Nothing in the app uses it yet. A marked file moved to another folder, renamed and edited, or copied is not recognised, so its marks are not applied |
| C22 SQLite index | landed | Opus 5.6 Low, reviewed three times by Ember 1.1 | `feat/sqlite-index` `e010a35` | 1,018 tests on `master`, 8 keyboard tests skipped (locked screen) | A letter typed costs 2 ms in the middle case and 20 ms at the slow end (10,000 notes). Nothing in the app uses it yet (C23, C4). Not run on real notes |
| C23 One finder on ⌘K | landed | Opus 5.6 Low, reviewed by Ember 1.1 | `feat/one-finder` `4f9d4e1` | 1,184 tests on `master`, with the keyboard tests; about 1 ms per key at 10,000 notes | Review found: ↵ pressed fast opened the previous search's note. Not connected to a window yet. Linked vaults outside the base vault aren't searched, so the Library stays until that is solved. PDFs are found by name only until C18. ⌘⌫ must clear typed text before it may trash a note. Owns `Finder/*`, `AppIndex.swift` and `Sources/ContextIndex/*` |
| C4 One search tool for AIs, `search_context` | second version in review | Opus 5.6 Low took over from Ember 1.1; a fresh Ember reviews | `feat/search-context-2` `0aaab7a` | 1,303 tests on its branch | At 10,000 notes 0.11 to 0.35 s of processor time with the index, 0.7 to 2.2 s without. The index version is now 4, so indexes are rebuilt. The time a search takes can show roughly how many private notes there are, never their words (accepted). Owns `Tools/SearchContext.swift` and `Sources/ContextIndex/*` |
| C22a Privacy check and SQLite wrapper | landed | Opus 5.6 Low, reviewed by the pilot | `feat/privacy-and-sqlite` `27b0fe6` | 621 tests on `master` | Nothing calls them yet: C3, A2, C22 and M2 do next. A reader in a separate process isn't tested |
| W1 Whiteboard file format | landed | Opus 5.6 Low, reviewed twice by Ember 1.1 | `feat/ink-core` `9e5de22` | 780 tests on `master`, 8 keyboard tests skipped (locked screen); 23 drawings round-trip | Nothing in the app uses it yet (W2). New saves not yet opened in Excalidraw or Obsidian. Pushed before a failing run was read; the failures were test waits, see Problems |
| W2 Whiteboard on the Mac | review: land after one fix; being fixed | Opus 5.6 Low took over from Ember 1.1; Ember reviews | `feat/whiteboard-2` `1ed1a62` | 1,289 tests on its branch; the reviewer's 3,000 random runs and 230 public Excalidraw files | One real loss found: another program saves an older copy over a saved board, and closing it says nothing. 5,000 shapes: 6 ms to pan, 16 ms to drag. No real window, input method, VoiceOver or Obsidian tried. Not connected to the Library. Owns `Sources/InkCore/Editing/*` and `Apps/Context/Whiteboard/*` |
| N2 Settings panel | landed | Ember 1.1 High, reviewed by the pilot | see git log | 583 tests on Matt's Mac, pictures compared with the screens | Shows General, Models and Knowledge only (D36). An unreadable settings file is not yet mentioned in the panel |
| C2 A link that opens one note | landed | Ember 1.1 High, reviewed by the pilot | `c3571e2` | 565 tests on Matt's Mac | Opening a real link with the app running and quit still needs a check |
| C3 Tools to create, read and show notes | landed | Ember 1.1 High, reviewed by the pilot | `4705836` | 653 tests. A Claude Code session used the installed tools on a made-up vault: list, print, create, safe repeat, read, and a private note answers like a missing one | `show_note` opening a real link. The project file goes stale when a note is made private in another app, until Context next refreshes it |
| C13 Hidden controls, new-note button | landed | Ember 1.1 High, reviewed by Opus 5.6 and the pilot | `feat/near-mouse-controls` `52e9654` | 712 tests on `master`, pictures compared with the screen | Real pointer, Full Keyboard Access, full screen and a second display. Plus inside a project makes the note in Scratch, as ⌘N does: Matt to decide |
| A2 AI edits: the engine, no editor or tool | landed | Opus 5.6 Low, reviewed twice by Ember 1.1 | `feat/agent-turns` `98b150a` | 697 tests on `master`, 560 random steps and 40-step fuzz runs | No editor, no tool, not tried in the app. Known and small: an AI that guesses another AI's turn id learns that it is taken; a damaged undo record is listed as healthy until someone uses it; if another app marks a note private while the same lines are being typed in Context, only the copy stays private |
| A8 What the AIs changed, with undo | landed | Opus 5.6 Low, reviewed four times (last by Ember 1.1, the last small fix by the pilot) | `feat/ai-history-2` `a8e234a` | 1,059 tests on `master`, 8 keyboard tests skipped (locked screen); 5,000 random steps by the reviewer | Nothing opens it yet: the menu line and the open-note calls come after E1 (`AIHistoryWindowController.configure(…)`, then `shared?.show(turn:)`). Undo from the real menu, VoiceOver and larger text untried |
| E1 An open note always follows its file (new) | landed | Opus 5.6 Low; reviewed by Ember 1.1 with its own stress test | `fix/open-notes-follow` `76d7a2f` | 1,348 tests on `master`; the reviewer's runs: 10,000 random steps, 300 kills, two and three programs, 20,000 joins, no word lost | A save swaps files, so another program's save in the last moment is kept. Saving costs 40% more (10 ms at 1 MB), 0.6 s after the last key. A real mouse drag, Obsidian by hand and network disks are untried. What is left is in E1b |
| E1b Saves, the rest (new) | building | Opus 5.6 Low | `fix/saves-2` | | An outside save in the instant after ours can still lose typed words; `setText` from MCP or the command line and project documents still overwrite; linked notes become plain files. All older than E1. Owns `Sources/ContextStore/*` and `OpenNotes.swift` |
| Connecting 1: finder on ⌘K, AI history in the menu, black-out in the app's own AI actions (new) | in review | Opus 5.6 Low, reviewed by Ember 1.1 | `feat/connect-1` `561bff7` | 1,368 tests on its branch, one failure since fixed on `master` | The old search window goes; ⌘F opens the finder too. A change notice from another program held the main thread 150 ms at 10,000 notes; being fixed before it lands. Owns `ContextWindowController.swift`, `ContextAppMain.swift`, AIFlow and `AIActions.swift` |
| Connecting 2: files open in the Library (new) | building | Opus 5.6 Low, reviewed by Ember 1.1 | `feat/connect-2` | | Tables, CSV and Word now, Quick Look for the rest; PDFs, pictures and boards plug in when C18 and W2 land. Owns `Library.swift`, `LibraryZen.swift` |
| E2 Style only what changed on each key (new) | after E1 | | | | Today each key styles the whole page again: slow typing in very long notes |
| A1 Pictures, pages and crops for an AI | landed | Opus 5.6 Low, reviewed by Ember 1.1 | `feat/handover` `5a2bf55` | full suite on `master`; 14 protections switched off one at a time, each caught | Real Claude Code read a made-up picture and Word file through the installed app; a private file and a missing one gave the same answer. PDFs go out as pictures only until C18 lands. A HEIC cut short can be sent half drawn |
| M2 Usage table, meter and limits | landed | Ember 1.1 High, reviewed three times by Opus 5.6 | `feat/usage-meter` `4c90215` | 955 tests on `master`, 8 keyboard tests skipped (locked screen) | Never run against the live router. A job over 100k tokens is refused until M3 can ask |
| M3 Usage tab, and asking before a large job | landed | Ember 1.1 High, reviewed by Opus 5.6; the fixes checked by the pilot | `feat/usage-screen` `509d17f` | 1,100 tests on `master`, the 8 keyboard tests among them (the screen was unlocked) | The question sheet, dragging the limit line and VoiceOver are untried by hand, and no live model call was made. The pilot added: more room above the limit line, a drag starts on the line only, its floor is 10,000 and not "no limit", the dot on "More" |
| Save checks the file first (new) | landed | Opus 5.6 Low, reviewed by the pilot | `c3571e2` | 565 tests on Matt's Mac, 200 alternating saves | Not tried in the app with Obsidian. When typing marks a note private and it clashes, the copy of the other version may not be private |
| C18 Images and PDFs | third version in review | Opus 5.6 High; Ember reviews | `feat/pdf-image-readers-2` `dcbfddc` | 399 tests in the suites it touches | The helper can now read only what it is handed, words drawn as shapes are read, and pictures for AIs are drawn in the helper too. macOS needs about 2 to 5 minutes after a new build before pictures can be read. Text in a PDF can't be selected in the pane. Not connected to the Library |
| C17 Code mode (engine only) | second version in review | Opus 5.6 Low took over from Ember 1.1; a fresh Ember reviews | `feat/code-engine-2` `be5bb2e` | 1,222 tests on its branch; about 15,000 real files, none stuck in a wrong color; JSON check agrees with Python on 100,000 texts | At most 2.3 ms per key at 1 MB. The author advises keeping our own colors, so D42 stands. JSON check and Format belong off the main thread. Not connected to the editor. Owns `Sources/ContextDomain/Code/*` |
| C19 Word files | landed | Opus 5.6 Low, reviewed by Ember 1.1, last changes by the pilot | `feat/word-reader-2` `758ad4b` | 160 of 177 public Word files read, no crash, words compared with Apple's converter | Registered, so AIs get a Word file's words through `read_file`. No window shows Word files yet. White or tiny text counts as visible |
| C20 SQLite and CSV as a table | landed | Opus 5.6 Low took over from Ember 1.1; reviewed by Ember, the last fixes by the pilot | `feat/table-files-2` `92629d0` | 1,254 tests on `master`; 6,000 damaged databases without a crash; 22,000 CSV files against Python (two known differences: unclosed quotes, empty lines) | Checked with the installed tool on a made-up CSV and database: passwords covered, originals unchanged. AIs can read `.csv` and databases through `read_file`: names, counts and a few sample rows. Not connected to the Library. Tables over 512 columns don't show rows; a table definition over 10 MB keeps the file from opening. Not tried on macOS 15. Never open Context's own live databases in it |
| A10a Black out passwords and keys (first half of A10) | landed, with its follow-up | Opus 5.6 Low, reviewed twice by Ember 1.1; landed by the pilot although the second review said to wait | `feat/black-out-secrets` `0dc6c85`, `feat/black-out-words` `3bb4981` | 1,132 tests on `master`, keyboard tests among them. Second reviewer: 0 of 200 harmless texts in nine languages lost a word, about 18 of 99 new labelled secrets got through | Before it, nothing was covered, and what is missing are more label words (token and secret key in Chinese, Japanese, Korean, Spanish, Italian, French), so waiting would have protected less. Common shapes only, never all. The follow-up covers eleven kinds of label in nine languages and halves the time on text made of label words (0.5 s for 4 MB). "pin is the 482113" is no longer covered. **The app's own AI actions (`AIActions.propose`) are not covered yet**: after E1, cover the note and project text and refuse a reply that holds the mark. Known limit: a note's `version` could help guess a short secret in a tiny note |
| T1 Tests that can be trusted on cortex02 (new) | landed; its two runs on cortex02 still to come | Opus 5.6 Low, reviewed by the pilot | `fix/tests-on-cortex02` `cdd63b4` | 1,137 tests on `master` at a load of 125 to 160 | The two notes from one key were one note and one refused call, counted wrong. The stall was heavy tests filling Swift's shared threads, not a deadlock. The pilot fixed a lock that closed its file twice, in `create_note` and in the index. Send to Apple Notes and region capture changed how they wait and were not tried by hand |
| Z2 When the faded suggestion speaks (engine only) | review said land after small fixes; being fixed | Opus 5.6 Low took over from Ember 1.1; a fresh Ember reviews | `feat/suggest-engine-2` `367608c` | 1,217 tests on its branch, 66,000 random events; 0.03 to 0.15 ms per key in a 1 MB note | Half the code of the first version. Estimated tokens for an hour of steady writing (2,300 words, 150 requests): 164,000 with a page of 1,000 tokens and no samples, 735,000 with 3,800 tokens of samples and facts. Matt chooses the limit. Never tried with a live model. Owns `Sources/ContextAI/Suggest/*` |

Next: C17 after C15 is in the editor. Connecting the file panes to the Library after C2, C18 and C19. C23 after C22. A2 in the editor after C15.

## Who owns shared files

| File | Owner now |
| --- | --- |
| `Apps/Context/ContextEditorView.swift` | C15 (connecting Vim), then E2 and A2 in the editor, then Z1 |
| `Apps/Context/ContextAppMain.swift` | Connecting 1, with `ContextWindowController.swift`. `Library.swift`, `LibraryZen.swift`: Connecting 2 |
| `Sources/ContextAutomation/*` | C4 (T1 may fix `create_note` keys). `Sources/ContextDomain/BlackOut/*`: nobody. `Sources/ContextAI/Suggest/*`: Z2. `Sources/ContextHarness/*`: nobody |
| `Sources/ContextDomain/ContextSettings.swift` | nobody |
| `Apps/Context/SettingsWindow.swift`, `LinkedVaultsSettings.swift` | nobody. `Settings/*`, `Usage/*` and `Sources/ContextMeter/*`: nobody |
| `Sources/ContextStore/Workspace.swift` | nobody |
| `Sources/ContextStore/NoteStore.swift` | nobody |
| `Package.swift` | C16, C22 and W1 each add targets. The pilot settles clashes |

## Decisions made by the pilot

These are defaults Matt can change.

| No. | Date | Decision |
| --- | --- | --- |
| D26 | Dec 24, 2026 | The search index lives in the app's existing Application Support folder, `ConstellationContext`, beside `usage.sqlite`. The plan named a second folder for it. |
| D27 | Dec 24, 2026 | A note is private when its front matter has `private: true` or the tag `private`, or its text has `#private`. Private notes are left out of every AI answer and every model request. |
| D28 | Dec 24, 2026 | SQLite is reached through one small module over the system library, `ContextSQLite`. No package is added. |
| D29 | Dec 24, 2026 | One search tool, `search_context`, from the start. It replaces the planned `search_notes`. |
| D30 | Dec 24, 2026 | `create_note` takes an optional key, so a retry returns the first note instead of making a second. |
| D31 | Dec 24, 2026 | `contextctl` ships inside Context.app and uses the vault chosen in the app's settings. |
| D32 to D35 | Dec 24, 2026 | About other repositories. Recorded in the private plan. |
| D36 | Dec 24, 2026 | The settings panel shows a setting only when something in the app uses it. Each card adds its own settings to the shown list, so there is never a switch that does nothing. |
| D37 | Dec 24, 2026 | Private notes are left out of everything assembled for an AI: `print_context`, copy as context, and the project file that Claude Code reads. |
| D38 | Dec 24, 2026 | Pictures and pages go to an AI through a new tool, `read_file`. `read_note` stays text, with the note's own pictures only when asked for. |
| D39 | Dec 24, 2026 | Words in a public note are public, also a link that names a private note. The index adds nothing to that: for an AI, a private target gets the same answer as one that doesn't exist. |
| D40 | Dec 24, 2026 | A PDF is opened by a small helper program, `context-reader`, that can be stopped, because PDFKit can't be interrupted. The app shows a PDF itself only after the helper has read it within its limits. |
| D41 | Dec 24, 2026 | The first version of "What the AIs changed" leaves out three things of its screen: "Go back to 1:09", the time slider and the top buttons. Undo by note and by turn comes first; going back in time needs the history of Matt's own changes (A14). |
| D42 | Dec 25, 2026 | Code mode starts with colors of our own, and error marks for JSON only. The plan names tree-sitter for errors in the other languages. Measured, it adds about 10 MB and runs C parsers on strangers' files inside the app, so it waits until Matt asks for those marks. It can be added later behind the same type (ADR-0005). |

## Problems

- Dec 25, 2026: first versions of C15, C18, C20, W2, C17, C4 and Z2 passed their own tests and failed review, mostly on privacy, real files, large notes and event order. From now on, cards of that kind start with Opus 5.6 Low and Ember 1.1 reviews. Ember builds cards with exact files and checks. A brief names the real files, the size and the outside check the work is measured against.
- Dec 25, 2026: the stress test for E1 found ways to lose words that the installed app has too, all rare: two programs that make a note in the same second can write to one file name; a save can overwrite another program's save in the moment before it; a note emptied by another program while the person types at its end keeps only the new words; an outside change with the same time stamp is missed. A vault behind a symbolic link shows no notes (Matt's is a normal folder). All go with E1.

- Dec 24, 2026: C1's first tests copied made-up text to the real clipboard. Matt's running Context recorded it, so his Clipboard history has at least 13 extra entries made of test text. Nothing has been deleted; that is Matt's call. No test may use the general pasteboard now.
- Dec 24, 2026: closing Search, The Void or Settings could crash the app, and typing in Search or pressing Restore did nothing because their controllers were already gone. Fixed in `bc6cbca`, with tests that failed before the fix. This is the likely cause of a crash on Matt's Mac at 2:27 PM that day, not a proven one.

- Dec 24, 2026: showing a note with an empty front matter key, such as Obsidian's bare `aliases:`, crashed the app. Fixed on master with a test that crashed before the fix.
- Dec 24, 2026: a save could overwrite a change another program made to the same note. Fixed in `c3571e2`. Another program can still be overwritten if it saves in the instant between the last check and the write.
- Dec 24, 2026: the Vim reviewer's comparison with the real Vim wrote sample words to the real clipboard at least 94 times, replacing what was on it. Up to 45 Clipboard entries made between 19:07 and 19:13 may come from it. Nothing has been deleted. The rule for workers now covers other programs too.
- Dec 24, 2026: this Mac had 13 GB of disk left. Build folders of finished cards were deleted, which freed 7 GB. Workers now delete their own.
- Dec 24, 2026: `f37b042` (W1) was pushed before its failing test run was read: 2 of 780 failed, a known streaming wait and the overlay keyboard test. Both waits are longer now. The full suite passes, but this Mac's screen was locked by then, so **the 8 keyboard tests in `EditMenuTests` and `CanvasControlsTests` still have to be run on an unlocked screen.** Push only after reading the total and the skipped tests. Settled later that night: with the screen unlocked, all 8 ran and passed in the 1,100-test run of M3.
- cortex02's screen is locked, so the test that presses menu keys is skipped there. It runs on an unlocked Mac.

## Installed on Matt's Mac

The commit named "E1 landed: status", Dec 25, 2026. The Aa and code buttons are gone with it (see Base).
