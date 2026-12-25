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
| A0 MCP server repair | landed | Ember 1.1 High | `20e0489` | 15 automation tests, one session by hand over a pipe | No real MCP client yet |
| M1 Usage on every model call | landed | Ember 1.1 High | `20e0489` | 59 AI tests with fakes | Never run against the live router. Nothing is stored or limited until M2 |
| N1 Settings registry | landed | Opus 5.6 Low | `b30d750` | 465 tests on Matt's Mac, old files load and nothing is lost | No screen shows it until N2. Nothing enforces "an AI may change this" yet. The token limits are samples Matt has not confirmed |
| C15 Vim engine (no editor yet) | building | Ember 1.1 High | `feat/vim-mode` | | |
| C16 Open any file: contract | reviewed, fixes under way | Opus 5.6 Low, reviewed by Ember 1.1 | `feat/document-reader` `6eb4f58` | 427 tests | Review found three ways to lose a "leave this out" mark. No real Word, PDF or HEIC file tried |
| C22 SQLite index | building | Ember 1.1 High | `feat/sqlite-index` | | |
| W1 Whiteboard file format | in review | Opus 5.6 Low | `feat/ink-core` `48dfe5a` | 409 tests, 23 drawings round-trip | Not in the app. Not run on cortex02 |
| N2 Settings panel | building | Ember 1.1 High | `feat/settings-panel` | | |
| C2 A link that opens one note | building | Ember 1.1 High | `feat/show-note-link` | | |
| A2 AI edits: the engine, no editor or tool | building | Opus 5.6 Low | `feat/agent-turns` | | |

Next: C3 after C2. M2 after M1 and C22's SQLite wrapper. C17 to C20 after C16. C23 after C22. A2 in the editor after C15.

## Who owns shared files

| File | Owner now |
| --- | --- |
| `Apps/Context/ContextEditorView.swift` | nobody. C15 takes it next, then Z1 |
| `Apps/Context/ContextAppMain.swift` | C2 (also `ContextWindowController.swift` and `Library.swift`) |
| `Sources/ContextAutomation/*` | nobody. C3 takes it next |
| `Sources/ContextDomain/ContextSettings.swift` | nobody |
| `Apps/Context/SettingsWindow.swift`, `AISettings.swift`, `LinkedVaultsSettings.swift` | N2 |
| `Sources/ContextStore/Workspace.swift` | A2 (its own cases in `apply` only) |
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

## Problems

- Dec 24, 2026: C1's first tests copied made-up text to the real clipboard. Matt's running Context recorded it, so his Clipboard history has at least 13 extra entries made of test text. Nothing has been deleted; that is Matt's call. No test may use the general pasteboard now.
- Dec 24, 2026: closing Search, The Void or Settings could crash the app, and typing in Search or pressing Restore did nothing because their controllers were already gone. Fixed in `bc6cbca`, with tests that failed before the fix. This is the likely cause of a crash on Matt's Mac at 2:27 PM that day, not a proven one.

## Installed on Matt's Mac

`bc6cbca`, Dec 24, 2026. The Aa and code buttons are gone with it (see Base).
