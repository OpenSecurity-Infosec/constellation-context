# Agent Quickstart

Read this first. It takes five minutes and gets you productive in this repo. Then read [`AGENTS.md`](../AGENTS.md) (the rules) and [`Vision.md`](Vision.md) (the why).

## Context in 30 seconds

- **What:** Context is a minimalist, Mac-native, AI-first home for notes and memory, part of the Constellation Project with Crew and Cue.
- **Primary surface:** a ⌥A hotkey overlay with pads. **Scratch** is your heads-up pad. **Clipboard** is editable clipboard history. **Context pads** hold one project's live context each.
- **Secondary surface:** a minimal Bear-style Library.
- **Storage:** Context always owns an Obsidian-compliant **base vault** for its own data. Anytype (first) and Obsidian (second) attach as **linked vaults** through connectors.
- **The point:** projects are curated context packs that get injected into AI harnesses such as Claude Code. In the MVP, copy-as-context and a kept-current assembled file (`~/Context/.context/projects/<name>.md`) are real. Harness connectors and router sync are stubs behind interfaces.
- **AI:** `gpt-6.1-terra` through the CXN router, an OpenAI-compatible endpoint at `https://infer.cxn.sh/v1`. `constellation/auto` is deprecated.
- **The rules:**
  - Less is more.
  - Markdown files are the truth.
  - Instant.
  - AI edits the page.
  - Humans and agents share the same operations.

## Where things stand

The MVP in [Vision.md § MVP](Vision.md#mvp) is **not met yet**. Each item has code and tests, but the exit test has not been met. The gap list is in `Plans/active/MVP.md` § Status; start there. All eight steps are recorded in [`Plans/active/MVP.md`](../Plans/active/MVP.md), with commits and anything still unproven. Most features are **Partial**: tests pass, but the installed app hasn't been exercised by hand. The manual-check list is at the end of that plan, and the per-feature status is in `README.md` § MVP status.

The Antinote-parity era is over. First-line words are inert Markdown. Use explicit `::math`, `::sum`, `::avg`, `::count`, `::list`, `::code`, and `::timer` text commands; copies go to Clipboard only. OCR, The Void and export remain on-command.

## Build, test, run

Use the selected Xcode toolchain (`xcode-select -p`, currently Xcode 26.6). On this machine the Command Line Tools have no Swift Testing module, so do **not** set `DEVELOPER_DIR` to the Command Line Tools before running `swift test`.

```bash
swift build
./Scripts/test.sh                            # all suites, on cortex02; uses temp stores, never touches real notes
CONTEXT_REBUILD=1 ./Scripts/run-app.sh       # package, codesign, install /Applications/Context.app, launch
```

`run-app.sh` stamps `Contents/Resources/ContextRevision` with `git rev-parse --short HEAD`. If the stamp does not match HEAD, the installed app is stale.

**Tests run on cortex02, not on the Mac you are working on.** `./Scripts/test.sh` copies this checkout there, runs the tests and gives you the result; at most two runs go at once, so yours may wait. A full run is split over several processes (`Scripts/test-shards.py`) and takes minutes; logs stay in `.build/shards` there. Do not run bare `swift test` on a Mac someone is using. `CONTEXT_TEST_HERE=1 ./Scripts/test.sh` runs on this Mac: only for a test that needs Apple silicon, or a live key (keys are never sent to cortex02).

## Test machine: cortex02

cortex02 is the default computer-use and testing machine. It is a dedicated MacBook Pro (Intel x86_64, 32 GB, macOS 26), reachable at `cortex02.local` over SSH as `oz` (use the name: its address changes).

- **Checkout:** `~/Projects/constellation-context`, tracking `origin/master`. A LaunchAgent (`~/bin/context-ci-watch.sh`) pulls `master` every 2 minutes, builds, runs the tests with the Testing framework flags, and installs and relaunches `/Applications/Context.app` when `CFBundleVersion` differs from `origin/master`. After you push, run it by hand and report its result line:

  ```bash
  ssh oz@cortex02.local ~/bin/context-ci.sh && ssh oz@cortex02.local tail -1 ~/context-ci.log
  ```

  The old `~/Projects/context` checkout on branch `pivot` is retired; do not push to it.
- **Toolchain:** Xcode 26.5 is selected; the automatic check uses the Command Line Tools (Swift 6.3.3). `./Scripts/test.sh` works with either. The hosted editor tests run there because `oz` is logged into its desktop.
- **T3 Code:** the desktop app v0.1.9 (x64). There is no `t3` background service for Intel, so the app must stay running. The server is network-accessible on port 3773 and is paired with a pairing code from `~/.t3/bin/t3 pair`.
- **Claude Code:** `~/.local/bin/claude`.
- **Needs the owner once, at the machine:**
  - **Screen Recording and Accessibility** (and Automation → System Events) for `T3 Code (Beta)` and for SSH (`sshd-keygen-wrapper`), in System Settings → Privacy & Security. Until they are granted, `screencapture` and UI scripting fail.
  - **`claude` login.**

## Repo map

| Path | Owns |
| --- | --- |
| `Sources/ContextDomain` | Value types and pure logic: `Note`, `Pad`, `ClipboardPolicy`, paste normalizing, modes, checklist, search, slash commands, URL scheme, settings. No AppKit/SwiftUI. |
| `Sources/ContextVault` | `MarkdownDocument` (lossless frontmatter), `MarkdownBlocks`, `BaseVault` layout, `VaultConnector` + `ObsidianConnector` + `AnytypeConnector`/`AnytypeClient`, the linked-vault registry, `NotePrivacy` (**the one check** for what an AI may never see), and `SecretStore` (Keychain) |
| `Sources/ContextSQLite` | A small wrapper over the system SQLite: one connection, transactions, time limits, schema versions. Used only for data that can be rebuilt, or app data outside the vault |
| `Sources/ContextIndex` | The search index, one SQLite file outside the vault: `IndexStore` writes it, `IndexReader` searches it and checks each file again before an AI gets it, `IndexWatcher` keeps it up to date. `Knowledge/` asks linked vaults, which have no index: `KnowledgeSource`, `SourceAsker` |
| `Sources/ContextStore` | `NoteStore` (one pad's files, trash, and index), `Workspace` + `ContextCommand` (**the single mutation path**), the project model (`ProjectFiles`, `project.json`), and the `notes.json` migration |
| `Sources/ContextHarness` | `ContextAssembler`, `ContextDelivery` (kept-current file and delivery log), and the `HarnessConnector`/`RouterSync` interfaces with stubs |
| `Sources/ContextAI` | OpenAI-compatible `ModelClient`, `AIActions` → `Proposal`, `LineDiff`, and `OpencodeConfig` |
| `Sources/ContextMeter` | Counts model calls and enforces the daily and per-job limits. Numbers, model and ids only, never text |
| `Sources/ContextMath` | `math`/`sum`/`avg` evaluation, units, currency rates |
| `Sources/ContextExport` | Export (txt/md/pdf) and handoff to Notes/Obsidian/Bear |
| `Sources/InkCore`, `Sources/RoughSwift` | Whiteboards in Excalidraw's format. Always open and save through `BoardFile` (ADR-0004) |
| `Apps/Context` | App composition root: `ContextWindowController` (overlay, pads, menu bar), `ContextEditorView`, `ProjectActions`, `AIFlow`, `AppIndex` and `Finder/` (⌘K), `Knowledge/` (the linked vaults as ⌘K and Settings ask them), `AIHistory/`, `Packs/` (a pack in place of its plain note), `Made/`, `PageRequests` and `Walkthrough/` (notes another app opens, what it asks, and its walkthroughs), `HandedLines/`, `FinderWiring` (connects both to the overlay and starts the index), `Library`, `ClipboardWatcher`, Settings (`LinkedVaultsSettings`, `AISettings`), and the other windows |
| `Tests/*` | Swift Testing suites, including the connector conformance suite (`Tests/ContextVaultTests/ConnectorConformance.swift`) |
| `Scripts/` | `package-app.sh` and `run-app.sh` |
| `Docs/` | Vision, design guide, ADRs, and this file |
| `Plans/active/` | Implementation plans and the MVP log |

`ContextAutomation` provides the minimal `contextctl` CLI and stdio MCP server.
See [automation usage and limits](../Plans/active/context-automation.md).

## Where things live

- **Content:** the base vault, `~/Context` by default, contains:
  - `Scratch/` and `Clipboard/`;
  - `Projects/<name>/` with `context.md`, `docs/`, and `project.json`;
  - `.trash/`, Obsidian's own trash name, with per-pad subfolders;
  - `.context/`, which is derived and safe to delete: the indexes, `projects/<name>.md` (the assembled context), and `deliveries.jsonl`. Four folders in it are not: `turns/` (what the AIs changed, for undo), `stretched/` (the full text of paragraphs pulled shorter), `copies/` (what an AI tried on a copy of a note) and `handed/` (checkboxes handed to an AI, until it is done).
- **App data:** `~/Library/Application Support/ConstellationContext/` holds `settings.json`, `vaults.json` (linked vaults), `Extensions/`, the currency cache, `usage.sqlite` (tokens used), `index.sqlite` (the search index, safe to delete), `skilluse.sqlite` (when a skill was read), `skillcopies.sqlite` (which copies of skills Context put in other apps), `refresh.sqlite` (the last runs of each refresh job, no text), and `notes.json.migrated-*` (the pre-vault backup).
- **Secrets:** the Keychain, service `app.constellation.Context`, with accounts `anytype.apiKey` and `ai.apiKey`.
- **Bundle and scheme:** bundle id `app.constellation.Context`; URL scheme `context://` (`open`, `new`, `search`, `append`).
- **Global hotkey:** ⌥A. Region OCR: ⌥⇧S. In the app: ⌘K finds (⌘F too), ⇧⌘L opens the Library, Window → What the AIs changed…
- **Model config reference:** `~/.config/opencode/opencode.json`, the `cxn-router` provider. Settings → AI can import its key into the Keychain. Never copy the key into the repo, logs, or plain-text settings.
- **Live AI test:** `CONTEXT_TEST_HERE=1 CONTEXT_LIVE_AI_KEY=… ./Scripts/test.sh --filter LiveModelTests`. It is skipped without the variable.

## The Constellation family

Context should look, build, and behave like its siblings. When unsure how to do something, check how they do it.

| | Crew | Cue |
| --- | --- | --- |
| Path | `~/Projects/Crew` | `~/Projects/cue` |
| Agent contract | `AGENTS.md` | `AGENTS.md` |
| Look and feel | `Docs/Design-System.md` | `Docs/Design-Guide.md` §16 (visual system) |
| One mutation path | `CrewCommand` → `CrewEngine` | CommandCore (`CaptureCommands`) |
| Model client | `Sources/CrewConstellation` (its default endpoint and model are outdated) | — |
| ADRs | `Docs/ADR/` | `Docs/ADR/` |

Shared conventions:

- Swift 6 with strict concurrency, macOS 15+.
- SwiftPM is the module source of truth; XcodeGen generates an `.xcodeproj` only when one is needed.
- Swift Testing.
- `Domain` modules stay free of UI imports.
- No production dependency without an ADR.
- A `run-app.sh` close-out with a revision stamp.

The Constellation router lives at `~/Projects/constellation-workspace/constellation-router`.

The apps share no Swift package yet. Do not create one without an ADR.

## Compare the app with the design boards

- Make pictures: `CONTEXT_BOARD_DIR=/tmp/app ./Scripts/test.sh --filter BoardPictures` (each test calls `boardPicture(window, NN)` and writes a 1180x760 `board-NN.png`; skipped without the variable).
- Compare: `Scripts/compare-boards.py --boards <canvas folder> --app /tmp/app --out /tmp/cmp` (needs macOS `sips` and Chrome); `--only 1,14` limits it. The boards stay outside the repo.
- Open `/tmp/cmp/index.html` (side by side, overlay slider, difference, boards with no app picture listed); agents look at `/tmp/cmp/pairs/NN.png`.

## Gotchas

- **Global hotkeys and input-method candidate windows** cannot be tested automatically. They need a manual pass in the installed app.
- **Tests must never touch the user's real notes, vaults, Anytype space, or Keychain.**
  - Use `tempVault()` and `Workspace` on temp folders.
  - Use `FakeAnytype` for Anytype.
  - Use `MemorySecretStore` for secrets.
  - Use `FakeModel` for AI.
- **Tests stay off the desktop.** `Tests/QuietWindows` makes every test window transparent and click-through and leaves the keyboard with the app in use. Take a window away with `defer { window.orderOut(nil) }`. `CONTEXT_SHOW_TEST_WINDOWS=1` shows the windows; `CONTEXT_REPORT_OPEN_WINDOWS=<file>` lists those a test left open.
- **A new vault connector must pass `checkConnectorConformance`** before it ships.
- **Screenshots of the app need Screen Recording permission** for the terminal. Without it, visual checks are manual.
- **Status claims stay honest.** Mark a feature "Shipped" only after you verify it in the installed app. Otherwise it is "Partial".

## Where to start

1. Read the open items in `Plans/active/MVP.md`, starting with the manual-check list. Fix what fails there before building anything new.
2. Then take the next work from [Vision.md § MVP](Vision.md#mvp) "Later". The likely order:
   - a real Claude Code harness connector;
   - the `contextctl` CLI and MCP server;
   - owner verification of the legacy-mode consolidation.
3. Open a plan in `Plans/active/` for anything that crosses modules. Add an ADR for architectural decisions.

## Explicit text commands

Type a `::` command and choose it with Return or Tab in the existing completion
list. `::math`, `::sum`, `::avg` and `::count` insert results for the note text
excluding the command token; put the token on its own last line. `::list` formats
that text as editable Markdown tasks, and `::code` wraps it in a safe Markdown
fence. Each command is one undoable edit. `::timer` inserts elapsed time, starting
an in-memory stopwatch for the note on its first call; it has no running display
or persisted state. Clipboard collects copies independently of the current note.

For the dedicated skills CLI and MCP server see [Broker skills](Broker-Skills.md).
