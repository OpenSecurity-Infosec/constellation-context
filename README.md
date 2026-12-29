# Constellation Context

Context is a minimalist, Mac-native, AI-first home for notes and memory, and part of the Constellation Project. It keeps plain Markdown files a keystroke away and curates them into the context your AI harnesses work from.

- **Why and where it's going:** [Docs/Vision.md](Docs/Vision.md)
- **Agents start here:** [Docs/Quickstart.md](Docs/Quickstart.md), then [AGENTS.md](AGENTS.md)
- **Look and feel:** [Docs/Design-Guide.md](Docs/Design-Guide.md)

## Clone, build, run

Requirements: macOS 15+, Xcode 26 (Swift 6.1+). On this Mac, Command Line Tools alone lack Swift Testing, so `swift test` needs the selected Xcode.

```bash
git clone <repo-url> context
cd context
./Scripts/test.sh          # runs on cortex02; CONTEXT_TEST_HERE=1 runs on this Mac
CONTEXT_REBUILD=1 ./Scripts/run-app.sh
```

`run-app.sh` packages the debug build into `/Applications/Context.app` and opens it. The package step stamps the build: `CFBundleVersion` is the short git hash (cortex02's auto-installer compares it to `origin/master`), and **Context › About Context** and the Inspector footer show `<hash> · built <local time>`. The About panel also shows the commit subject. **⌥A** (Option+A) toggles the overlay from anywhere. **⌘K** finds any note or file in the base vault. **⇧⌘L** opens the Library, which also searches linked vaults.

## Typing regression tests

`Tests/ContextAppTests/EditorTypingTests` hosts the real overlay on a temporary vault and types into it with key events. They cover typing order and the caret, renders between keys, typing mid-line, the saved file, edits made elsewhere, note switching, and provisional (marked) text from input methods and macOS inline predictions, which must never be saved or written back as real characters. They need a logged-in desktop session, and they run as part of `swift test`.

## MVP status

**The MVP is not met yet.** The gaps are listed in `Plans/active/MVP.md` § Status. "Partial" means automated tests pass, but the installed app has not been exercised by hand for that feature. "Shipped" means verified in the installed app.

| MVP feature | Status |
| --- | --- |
| **Base vault**: notes are Markdown files in `~/Context` (Scratch/, Clipboard/, Projects/), Obsidian-compliant, external edits reload, one-time `notes.json` migration | Shipped for storage and migration (real notes migrated). Partial for Settings → Base vault → Change… |
| **Anytype connector**: link with the 4-digit code or an API key, pick a space, objects as Markdown with properties as frontmatter, edits send only what changed | Partial (tested against a fake of the documented API v1 `2025-11-08`; not yet linked to a real Anytype) |
| **Obsidian connector**: link a vault folder in place, never touches `.obsidian/`, refuses conflicting writes | Partial (fixture-vault tests; the real iCloud vault not yet linked) |
| **Pads**: Scratch, Clipboard (editable history, password-manager copies skipped, untouched entries expire after 30 days), one Context pad per project; ⌘1–⌘9, ⇧⌘N new project | Partial |
| **Where knowledge lives** (Settings → Knowledge) and **⌘K across linked vaults**: each source says whether it answers, how new it is and what AIs may read of it. Tags say what a linked vault knows about, and ⌘K can ask it only for those: `#client larkspur` then asks that vault for "larkspur", whether or not its notes carry the tag. Pause leaves it out, and ⌘K's foot says whom it didn't ask. "Try it" asks a question of all of them and shows who answered and how fast. In ⌘K your own notes are there at once, what linked vaults find comes in underneath with its source, and one line names a vault that gave no answer. A vault on a drive that hangs, or with a note that never gives its text, holds up no other. A note that is only in iCloud is found by its name and not fetched; a line says that something wasn't read. A folder under "No AI ever sees" also counts for a linked vault that is that folder or in it. A linked note's front matter shows as a small table above its text. Nothing of a linked vault is copied or changed by a search | Partial (tests with folders and a made-up space; not tried in the installed app or on a real Anytype). Asked are the words you type in everything, not a project and not ⌥⌘A. Anytype finds words only, and no filters such as `status:` or a tag that isn't among its own |
| **Projects and injection**: live context, `docs/`, linked references; Copy as Context (⇧⌘C); kept-current `~/Context/.context/projects/<name>.md` for `@` import, also when another program changes the project or makes a note in it private; delivery log | Partial |
| **Harness connectors** (Claude Code, opencode) and **router sync** | Stubs by design. They report "not built yet" |
| **AI actions** via `gpt-6.1-terra` (CXN router): Summarize, Tidy, Extract to Project, Compact as diff proposals with Accept/Reject and one-step undo. Passwords and keys of common shapes are blacked out before anything is sent, a reply that holds the blacked out mark is refused, and private notes are never sent | Partial (the client is verified live against the real endpoint; the overlay flow has not been run by hand). Tidy and Compact on a note that holds a password usually end in that refusal |
| **Finder** (⌘K, also ⌘F and the magnifier): notes and files of the base vault as you type, by day when empty, with a preview, open, trash with ⌘Z, Show in Finder. ⌥⌘A shows only skills, prompts, voices, packs and rules | Partial. PDFs and other files open in the Mac's Finder. Project documents can't be trashed from here |
| **What the AIs changed** (Window menu): each AI's changes, with undo by note and by turn | Partial |
| **Live map** (Window → Live Map): the notes as a network, dots for notes, rings for tags, lines for links and shared tags, and the way each AI took through it with the same in words below; two sessions of one AI are two ways. A note that is written moves nothing that is on the map: what is new gets a free place. Light runs along a way only while an AI reads, and Reduce Motion stops it; the way fades over an hour. Drag or use the arrow keys to turn it, press a dot to open the note. Private notes, and what is on the list of what no AI sees, are not on it | Partial (tests in a temp vault with the real AI tools; not tried by hand in the installed app, on a real vault, or with VoiceOver). Only what an AI reads through `contextctl mcp` is seen, and only for two weeks; other apps such as a CRM are not on the map, and pictures hang on no tag because Context gives them none. Places are kept until Context quits; after that, notes written meanwhile can change the arrangement |
| **AI changes in the page**: what an AI holds shows where it belongs, old words struck and new ones beside or below, with Keep and Undo for one change or all of an AI's work (⌥⌘↓ ⌥⌘↑ choose, ⌥⌘↩ keep, ⌥⌘⌫ undo). The text and the file stay without it until it is kept. The AI's name and color stand at the change. While an AI says that more edits follow, the bar says "still writing" and has a Stop, which refuses the rest of all that AI is at there and tells it so, and which is there too while changes of another AI wait; an AI that went quiet is no longer shown as writing after two minutes. A reason shows beside the change only when the AI sent one. A change to a property shows in the table of notes on the page, and is kept or undone there with a right-click; ⌘Z has a kept one wait again. One that also changes words in that note is kept in the note itself. What a trusted AI saved by itself is marked for a moment, with an Undo; a save in a row of a table is said too | Partial (tests on the real overlay and Library in a temp vault; not tried by hand in the installed app, nor with VoiceOver or a real input method) |
| **Fill in after a call** (Note → Fill In My Lines, or "fill in" in the box, ⌘J): your rough lines stay as you typed them, and an AI adds what is missing below each, in gray, from the call's transcript in the note (lines with a time and a name, as calling apps write them, or anything below a heading, or a line of its own, “Transcript” that has times or names; what you type below the call stays yours), the notes of the project and the notes it links to. Point at a sentence to see where it is from: who said it and when, or which note. One Keep or Undo for all of it, or for one line with a click. A sentence without a source, or with an amount, date or name its source hasn't, is left out. What goes below a line stays with it when you write on in front of it or behind it, or move it; when you change or delete the line's own words, it is dropped with the next Keep, Undo or Fill In, and nothing says so. Private notes, Client data, tags in "Never from" and other clients' notes never go. A password said on the call is blacked out wherever it stands in what goes: once anything in the note speaks of a password, PIN, key or token, so is every word that looks like one. You can go on typing meanwhile | Partial (tests with a fake model; not tried with a real model or by hand in the installed app. A password of plain words, or one that is spelled out letter by letter, isn't known for one when no label stands beside it. Web pages and PDFs behind links and notes in linked vaults are not read. A claim that is wrong without a wrong number, date or name isn't caught (“Starts Jan 22” for “ends Jan 22”, “40 servers” for “40 users”), so look at the source. A source note that was renamed since is no longer shown on the card. After Keep the added words look like yours; "What the AIs changed" still has them) |
| **Stretch a paragraph**: pull its bottom edge and it says less (one line, key points), pull it back and every word is there; a slider goes from plain words to technical. Nothing changes until Return or a click beside it, and then it is one undo step. The full text is kept in the base vault's `.context/stretched/` | Partial (tests with a fake model; not tried by hand in the installed app, with a live model, or with VoiceOver) |
| **Do it twice**: change two things on a page the same way by hand, and the page offers to do the rest | Not in the app yet. It is built and tested by itself, but on made-up pages like real ones too many of its offers would have done harm: it can't yet tell a new name for a thing ("client" to "customer") from news about it ("ordered" to "delivered") |
| **Try it on a copy** (Note → Try on a Copy…): an AI tells the whole note another way on a copy (as an attack, in half the length, by who fixes it, or as you say it), and you drag over the pieces you like, or take one with Return, or all of it. Your note is untouched until then, each piece is one ⌘Z, and what you wrote meanwhile stays. A piece your note has already is replaced or moved, never doubled. A line with a password the AI couldn’t see stays in your note, below what you took. Copies are in the base vault's `.context/copies/`, which no list, index or AI tool reads; after 14 days you are asked about them, and none goes by itself | Partial (tests with a fake model and simulated mouse; not tried by hand in the installed app, with a live model, or with VoiceOver). Only for notes in the base vault, and only Context's own model can make a copy. A note renamed outside Context loses sight of its copies until they are offered for clean-up |
| **Hold a lens over the page** (Window → Lens, ⌥⌘L): drag it or move it with the arrow keys, and what lies under it shows another way, in the same place: for the client, where it’s from, what AIs changed, what is risky. The page never changes. Only the lines under it are asked for, once it lies still; an answer with another number, name or severity is thrown away and the page’s own words show, and Return asks again; notes to yourself, comments and columns like “Internal note” never go out. It reads the rows of a table of notes too, but none from a private note. A board of notes only shows through, and it doesn’t work on whiteboards, tables files or PDFs | Partial (tests with a fake model; not tried by hand in the installed app, with a live model, or with VoiceOver) |
| **Suggestions while you write**: faded words at the caret (⇥ takes them, ⌥→ one word, ⌃⇥ the next model, Esc puts them away). They are written from how you write (a note with `type: voice`), the page's skills, two or three passages from pages with the tags in Settings → Writing, and what the page links to or shows as a table. A page about another client, one an AI wrote more than a fifth of, one with a tag in "Never from" and anything private never goes along. Hold ⌥ over the words, or Note → What It's Writing From, for the list with what each thing costs, what is left out and why, and the whole prompt as sent; × leaves a thing out on that page, in every window and also after either note is renamed, "Add a page" asks for one | Partial (tested with a fake model on test vaults. Not tried by hand: holding ⌥ with a real pointer, the real models, and whether it sounds like you. Pages are matched by type and tag, not by meaning. A client is known only by a `client` property, a `client/…` tag or a folder in `Clients/`. What an AI wrote is known from Context's own records, so text pasted in from elsewhere counts as yours. A note that is changed and renamed by another program while Context is closed is not known again, so its × is lost) |
| **AIs through `contextctl mcp`**: read notes and files (Word, tables, PDFs, pictures), search, make notes, and edit or undo by level. An AI nobody has set only reads (Settings → AIs). Private notes are never shown, and passwords and keys of common shapes are blacked out | Partial (reading was tried with Claude Code on a made-up vault; editing only in tests) |
| **Files in the Library**: tables, CSV, Word, PDFs and pictures open in place, read-only. After a new version macOS needs some minutes before words in pictures can be read | Partial |
| **Ask about a PDF** (in the Library: the eye tile or ⌥⌘I, "Ask with this page"; or ⇧⌘A and draw round a part): the page goes as a picture and words, only the picture, or only the words. The token count is for all that is sent: the page, the rules, your note, your question and the earlier ones. What you left out and passwords are black on the picture and missing from the words. Your note to the AI goes along, here and in `read_file`; a note that is there already shows for every kind of file | Partial (tests with a made-up PDF and a fake model; not tried with a real model, a scanned PDF, or by hand in the installed app. Packs don't carry the note yet. Answers aren't kept. A note that couldn't be saved because another program changed it waits in memory until you open the file again; quitting before that loses it) |
| **Whiteboards** in the Library: open, draw on and save Excalidraw boards (`.excalidraw`, and Obsidian's `.excalidraw.md`), joined with what another program saved meanwhile | Partial (not tried by hand; no way yet to make a new board; saved boards not yet opened in Excalidraw or Obsidian) |
| **Tables in the text**: a plain Markdown table is drawn as a table, without its bars and dashes: columns under one another, a thin line between rows, a dot for severity words. The row the caret is on shows its Markdown; rows that are selected together stay a table. ⇥ and ⇧⇥ go from cell to cell. In a narrow window long cells take more lines, and the cells of a table with very many columns stand under one another. The text and the file stay as they are | Partial (not tried by hand in the installed app) |
| **Writing look**: a page with a tag from Settings → Writing → "Learn how I write from" (such as `#report`) is set in the serif, larger and wider apart. While you write there, the other paragraphs step back, until the pointer moves, the page is scrolled or words are selected; not with VoiceOver or Increase Contrast | Partial (not tried by hand in the installed app; tables of notes don't step back) |
| **Tables of notes in a note**: a line `![[Name.base]]` or a `base` block (Obsidian's format) is shown as a table or a board; cells change the notes' properties and "+ New" makes one, each with one ⌘Z; the note's properties stand under its title and the notes that link to it below the text | Partial (not in the Library's Read view; Table/Board and a chosen sort last until Context quits) |
| **Drop one thing on another**: hold a photo of a list over a table of notes and the rows it would add show below the last one; let go and they are notes with the photo beside them, as one ⌘Z. The words are read on this Mac and only they go to the model, which sorts them. A value it chose has a “?” until you keep or change it, and a click on a row shows its spot in the photo. An error message dropped on a code file shows the fix first. With ⌥ held, without a model, and on a private note, a drop does what it did before | Partial (tests with a made-up recognizer and model; not tried by hand in the installed app, with a real photo, or with a live model) |
| **Packs** in the Library (Note → New Pack, or any note with `type: pack`): what goes along with an AI, what each thing costs, what is left out and why, who may open a pack marked Client data, who opened it last. Copy it as Markdown, or try a question with Context's own model, which never gets a pack marked Client data. The list of AIs goes by the name an AI's app gives, so it is no lock, and the notes in a pack can still be read one by one | Partial (tests on the real Library in a temp vault; not tried by hand). Of a board only the name goes, of a table its name and size; a part of a board and web pages can't be put in |
| **Refresh** (Settings → Refresh): what Context does again by itself, when, what it costs and its last five runs, with Run now and Pause. Three jobs: "How I write" looks once a week at pages you wrote and holds changes to your note with `type: voice` for you to keep or undo (off until you turn it on; no private page, no page about a client and none an AI wrote is sent); "Projects with linked notes" makes a project's context file again when a note in another vault changed; "Skills in other apps" updates the copies Context made from the open vault. When nothing it reads changed, nothing is sent | Partial (tests with a fake model and a fake clock; not tried by hand in the installed app or with a live model). It runs only while Context is open |
| **Usage and limits** for AI tokens (Settings → Usage) | Partial (not tried against the live router) |
| **Library**: sources, search across all of them, Read view with images inline, Edit view (⌘E), Add to Project | Partial |
| Paste keeps Markdown (lists, quotes, tables, code) | Partial |
| **Vim mode** in the editor, off by default (Settings → General) | Partial (tests on a real text view; keyboard focus, input methods and the pasteboard registers not tried by hand) |

Not in the MVP: real harness connectors, router-level injection, MCP-backed vaults, widgets, and rich objects beyond images. See [Vision.md](Docs/Vision.md#mvp).

## Baseline: Antinote features (historical)

This is the pre-pivot parity record. Antinote parity work is closed, and the table is not a roadmap. The descriptions below record historical behavior: first-line modes, mode controls, AutoPaste, live currency fetching and checklist controls have since been removed. Explicit `::math`, `::sum`, `::avg`, `::count`, `::list`, `::code` and `::timer` commands insert or format ordinary text; Clipboard alone collects copies. This consolidation remains Partial pending owner interaction checks.

| Antinote feature | Context status (honest: Partial until proven feelable vs Antinote) |
| --- | --- |
| Global hotkey overlay (⌥A) | Shipped |
| Plain-text notes, formatting stripped on paste | Changed: paste keeps Markdown structure and drops only styling and invisible characters (OCR text still goes through the old cleaner) |
| Swipe/arrow navigation between notes, new note past the end | Partial (‹/› buttons and ⌘[/⌘] work; trackpad swipe untested across hardware) |
| `math` inline evaluation with descriptive text | Partial (per-line errors in the gutter; keystroke path stages to memory with coalesced disk flush, gutter re-evals memoized on unchanged body, 10k-line eval ~0.2s in tests) |
| Unit conversions (length, weight, temperature) | Partial (length/mass/temperature joined by volume, area, speed, time, data size, pressure (Pa/kPa/bar/psi/atm/mmHg), and energy (J/kJ/cal/kcal/Wh/kWh/BTU; thermochemical calories, international-table BTU); below-absolute-zero temperatures show a clear gutter error; temperature offsets for every C/F/K pair; abbreviated/plural/case/glued/multiword forms (`10km`, `°F`, `square feet`, `miles per hour`) plus compound quantities (`5 ft 6 in in cm`), `in`/`to` phrasing (inch `in` included), variables and descriptive labels around the conversion; incompatible units read `can't convert kg to mi` in the gutter and an unknown unit names the side that is unknown, while prose with in/to stays blank; thousands/scientific amounts parse and tiny/huge results display in scientific notation instead of rounding to 0; fluid measures and `ton` are US customary unless spelled imperial/metric, `yr` is 365.25 days, KB/MB are decimal vs KiB/MiB binary and `Mb` ≠ `MB`; unit-tested on cortex only — live gutter/editor feel in the packaged app vs Antinote unverified; no months or spaced expressions as compound-quantity amounts) |
| Currency + crypto conversions in `math` (cached rates, offline fallback) | Partial (live rates + 1h cache; outage keeps last cache with its age in the footnote, honest offline message with no cache, recovers on next refresh) |
| Reactive variables (`name = expr`, recalculates down the note) | Partial (sequential down-the-note: redefinition shadows lines below only, `x = x + 1` increments, failed assignment clears the name instead of leaking a stale value; unknown vs defined-below vs cycle vs bad/reserved name are distinct gutter errors; unicode/underscore names, case-sensitive; `sum`/`avg`/unit/currency words usable, only `in`/`to` reserved; assignment RHS accepts unit/currency conversions and conversion amounts accept variables; `sum`/`avg` count a variable use once and its definition not at all; gutter shows `name = value` on assignment lines; unit-tested on cortex only — live gutter/editor feel in the packaged app vs Antinote unverified; trailing `//` comments are ignored before dependency analysis and evaluation (including assignments and conversions), with regression tests; no hoisting, chained assignment, implicit multiplication, or equations/comparisons) |
| `sum` / `avg` totals | Partial (per-line contribution gutter, live totals, thousands folding, ISO-date ignore, comment skip) |
| `count` lines/words/chars with `//` comments | Partial (per-line word/char gutter with ignored-line marks, live totals derived from the same rows, comment/blank skip) |
| `list` checklists with tick-off | Partial (nesting + marker cycling + drag-reorder with subtree-follow and persisted order; live-drag human verification still open) |
| `code` snippet buffer | Partial (plain-text hold, no per-block highlighting yet) |
| `timer` stopwatch / countdown / pomodoro | Partial (inline controls + named fullscreen with progress ring, elapsed/remaining status line, paused state, Done-in finish line, finish beep; Antinote-grade scene art still missing) |
| `paste` AutoPaste collection | Partial |
| Screenshot-to-text OCR (on-device) | Partial (image drop + ⌥⇧S region capture via Apple Vision into the current note; Esc cancels; Screen Recording permission prompt on first use) |
| One-click export (txt, Markdown, PDF) | Partial (quick export writes to last folder/Downloads with slug names + dedup + Finder reveal; Save As… remembers its folder; write failures alert instead of vanishing) |
| Copy to clipboard | Shipped |
| Recoverable trash (The Void) with expiry | Partial (30-day expiry with per-note days-left countdown; multi-select bulk restore with expired-skip notice) |
| Apple Notes / Obsidian / Bear direct export | Partial. Send to Obsidian now uses the linked Obsidian vault (Settings → Knowledge) |
| Link shrink (shortened display, click expand, ⌘↩ open) | Partial (links are detected and clickable, with ⌘↩ open: scheme URLs, `mailto:`/`tel:`, bare domains, e-mail, localhost, IPv4, with punctuation and parenthesis trims. The note text is never rewritten, so long URLs show in full; the collapsed display and click-to-expand from the parity line are not ported because they rewrote the editor string) |
| Native `::` commands (`today`, `now`, `sort_lines`, `uuid`) + JS extensions | Partial (builtins + sandboxed .js work; no extension gallery) |
| Checklist nesting (Tab) + marker cycling (⌘⇧M) | Partial |
| Two-finger swipe navigation | Partial (same as swipe row above) |
| Note search pane (⌘F) | Replaced by the finder (⌘K; ⌘F still opens it) |
| iCloud sync | Removed. Notes are Markdown files in the base vault; use iCloud Drive, Obsidian Sync, or git to sync the folder (ADR-0001) |
| URL schemes (`context://`) | Partial (open/new/search/append parse + handle; malformed URLs (unknown or duplicate parameters, credentials, ports, fragments, empty append) are rejected; real Raycast/Alfred flows untested) |
| Raycast/Alfred | Partial via URL schemes (see Automation below; no native extensions) |
| Themes (Navy default, Paper, Mocha, Forest; instant switch in Settings › General) | Partial (navy is dark only; the others follow the system; the page is the design's centred 640 column at text size 18; verified in snapshot pictures, not yet by hand in the installed app; Antinote paper types, theme maker, app icon picker missing) |
| Dock + menu bar + pin (dock / menu / both / neither) | Partial (toggles live; menu-bar-only edge cases unproven) |

## Automation (URL schemes, Raycast, Alfred)

Context registers the `context://` scheme. Drive it from Raycast, Alfred,
Shortcuts, or the terminal (`open "context://..."`):

| URL | Action |
| --- | --- |
| `context://open` | Show the overlay |
| `context://new?text=hello` | New note, optionally prefilled |
| `context://search?query=milk` | Open the finder with these words |
| `context://append?text=more` | Append to the current note |

Raycast: Script Commands or Quicklinks calling `open "context://new?text=…"`.
Alfred: Workflow → Open URL with the same forms.

## Extensions (`::` commands)

Type `::` in any note for autocomplete: native builtins plus installed
JavaScript extensions. Drop `.js` files into the Extensions folder
(Settings → Reveal), each declaring a command:

```js
// name: shout — hint: Uppercase the note body
function run(input) { return { fullText: input.text.toUpperCase() }; }
```

`input` is `{ text, token, selection, now }`. Return `{ replacement }` to
swap the `::token`, `{ fullText }` to rewrite the buffer, `{ append }` to
add, or a bare string. Scripts run sandboxed in JavaScriptCore with no
network bridge; Settings → "Let extensions call their own APIs" stays OFF
unless you opt in.

## Notes

- Notes live on this Mac as Markdown files in the base vault, `~/Context` by default (Settings → Base vault). It opens in Obsidian as-is. Legacy `notes.json` content moves there once, and the old file is kept as `notes.json.migrated-*`.
- Linked vaults are listed in `~/Library/Application Support/ConstellationContext/vaults.json`. The Anytype and AI API keys are in the Keychain.
- No accounts and no analytics. Network calls happen only for AI actions you run (sent to the endpoint in Settings → AI), and for a linked Anytype (localhost).
- License: MIT (see `LICENSE`).
