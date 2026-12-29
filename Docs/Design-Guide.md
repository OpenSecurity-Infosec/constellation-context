# Context — Design Guide

Context is a calm, native Mac app where **text is the interface**. The look is set by the design drawings, one "board" per screen, and that look is the rule. When the code and a board disagree, the board wins; when no board covers a screen, build it from the tokens and parts below, and do not invent a second look. It belongs to the Constellation family, so when this guide is silent follow Cue (`~/Projects/cue/Docs/Design-Guide.md` §16) and Crew (`~/Projects/Crew/Docs/Design-System.md`).

**Before you call a screen done, compare a picture of the app with its board.** Render the screen at the board's size and text size with the board's own text, look at both side by side, and correct until positions agree within 2 points and colors are equal. `SnapshotTests` draws pictures into `CONTEXT_SNAPSHOT_DIR`. A green test run is not a look check.

## Character

- Restrained, typographic and quiet. Not an AI dashboard, and no sparkle icons.
- Fast and keyboard-first. Every action is reachable without the mouse and has a menu item with a key equivalent.
- Dense where it helps and empty everywhere else. Less is more: no setting, mode or visible control without a one-sentence reason tied to the Vision.

## Tokens

Every color is a named token, never a hex value in a view. A token is read as `ContextTheme.color(.panel)` (`NSColor`) or `Color.ctx(.panel)` (SwiftUI). The sets are pure data in `ColorTheme` (ContextDomain).

| Token | Use | Navy |
| --- | --- | --- |
| `window` | The page and the window | `171825` |
| `deep` | Wells, fields, dark text on a light fill | `12131E` |
| `panel` | Tiles, cards, popovers | `212336` |
| `panelRaised` | The chosen segment, a raised chip | `3A3E5A` |
| `selected` | The chosen row or tab | `262A42` |
| `line` | Borders that must be seen | `34374F` |
| `lineSoft` | Dividers between rows | `282B40` |
| `text`, `textSoft` | Primary text | `E6E8F6`, `D8DBEE` |
| `secondary` | Captions, quiet rows | `A2A7C6` |
| `tertiary` | The small centred title, placeholders | `7F85A8` |
| `faint` | Outlines of quiet buttons, an off switch | `4A4E6C` |
| `accent` | Selection, links, the caret | `8FB8FF` |
| `strategy`, `good`, `bad`, `live`, `warn` | An AI's plan (purple), done (green), a problem (pink), work in progress (peach), a caution (yellow) | `C4B3FF`, `A6E3A1`, `F28CAA`, `FAB387`, `F9D698` |
| `paperPage` | The light page of a document shown inside the app | `F4F3EF` |
| `sky` | Behind the live map, darker than a window so that a faint light shows. The other themes use `deep` | `0B0D1C` |

Color carries meaning and covers little of the surface. The accent is for what you can act on; the rest are signals.

## Themes

Navy (the default), Paper, Mocha and Forest. The choice is Settings › General › Theme, saved as `general.theme`, and every open window follows it at once.

- **Navy** is dark only and stays navy when the Mac is in light mode. Its windows force the dark appearance, controls, menus and popovers included.
- **Paper, Mocha and Forest** keep a light and a dark set and follow the system appearance.
- Every set must read: `text` at 7:1 and `secondary` at 4.5:1 on `window` and on `panel` (`ColorThemeTests` checks it).
- An unknown theme name reads as Navy and is kept in the file. The old top-level `colorTheme` key is not read and stays as it is.

## Type and spacing

System sans for the interface and the body; the system serif (New York) for titles; the system monospace for code and the Vim line. All of the page's numbers live in `CanvasTypography` as ratios of the text size, given here at the default 18.

| Part | Value at size 18 |
| --- | --- |
| Page title | New York regular 36, line 46 |
| Body | 18, line 28, 10 between lines (each line is its own paragraph) |
| Title to body | 30; an empty line under it is no taller than its letters |
| Headings below the title | sans semibold: `##` 20 and smaller ones 18, line 28; a second `#` 23, line 32; 14 above and 6 below |
| Column | 640 wide, scaling with the text size, never closer than 32 to the window's sides |
| Title top | 96 from the window's top in a tall window, less in a short one; lines never pass under the header row |
| Caret | accent, 2 wide |
| Small text | 13 captions and section labels, 14 secondary lines, 15 rows in panels, 16 rows in settings |

Typography is display only: it is attributes on the text view, and the Markdown file never changes. The Library's editor and reader use the same column.

## The page and the window

- The page is the window: one `window` color from edge to edge, a 1 point `line` border and a 12 point corner where the system allows.
- The main window and the Library open at 1180 by 760, or the most of it that fits the screen, remember their own size and place afterwards, and never open off screen. Opening from the hotkey is instant.
- **No visible window chrome.** No title bar, separator, toolbar or status bar. The traffic lights always show; hiding them makes the window look broken.

## Header

At rest nothing shows but the traffic lights. When the pointer is near the top edge, or a keyboard user focuses a header control, three square tiles fade in at the top right, 34 points each, 6 apart, 18 from the top and the right edge: an eye (what the AI gets), share, and more (⋯). On Clipboard and projects the pad name also shows, small and in `tertiary`, centred in the window; it opens the pad list. Scratch never shows its name. In the Library a file's name shows there with its ending (`Statement of work.pdf`, `hosts.sqlite`, `check-hosts.ts`), but a whiteboard's without it, there and in every list: Context draws a board as a page, and the ending is only how it is kept (`FileNames`). Two boards of one folder that would show the same name (`Plan.excalidraw` and `Plan.excalidraw.md`) both show all of it, also to VoiceOver. What a file is decides, not what it is called.

- There is no plus tile and no find tile. New Note (⌘N) and Find (⌘K) stay on their keys, in the Note menu, in the canvas's right-click menu and in ⋯.
- Hidden, the header draws nothing at all, yet its controls stay in the accessibility tree and keep their labels (never `opacity(0)`); hit testing keeps the mouse out.
- A tile is lit (accent fill, dark icon) while what it opens is open.
- Typing or composing hides pointer-revealed chrome until the pointer moves again.

## Shared parts

All live in `Apps/Context/Look/`. Use them; do not restyle a control in place. Each has an accessibility label, shows a keyboard focus ring, and animates only when Reduce Motion is off.

| Part | What it is |
| --- | --- |
| `CtxHeaderTile` | The 34 point tile with a sketched icon (`CtxIcon`: eye, share, more) |
| `.ctxPrimary` button | Light `text` fill, dark text, 34 high, radius 8 |
| `.ctxOutline` button | Transparent, 1 point `faint` line, same size |
| `CtxChip` | A small label naming who or what: tinted fill, dark semibold text |
| `CtxSegmented` | Choices side by side, one lit; `.pill` on a panel, `.tabs` for settings tabs |
| `CtxToggle` | The 38 by 22 switch; accent when on |
| `CtxMarkRow` | A radio or checkbox row with a title and an optional line under it |
| `.ctxPanel()` | A raised surface: `panel` fill, 1 point line, radius 12 (14 for popovers), shadow |
| `CtxPillBar` | The floating bar at the foot of a page, 52 high, fully rounded |
| `CtxSectionLabel` | A 13 point `secondary` heading over a group of rows |
| `CtxPageTitle` | A serif page title, 30 by default |
| `CtxTwoColumnPage` | Two columns divided by a 1 point `line` |

## Structural rules

- **Text only by default.** Chrome appears on hover or on command and recedes while you type.
- **Native where it counts.** Native menus, context menus, the share picker and SF Symbols for object actions; the look above for everything drawn by Context.
- **No AI sparkle.** AI lives behind one command entry point and shows up as inline proposals. Accepting is one undoable edit.
- **Progressive disclosure.** Model, vault and harness configuration stay out of the writing surface.
- **Accessibility identifiers.** Every actionable control gets a stable identifier for UI tests and agent verification.
- **Three layers of disclosure.** Hidden (text, caret, margins); hover bands (the header at the top edge, the note-position dots at the bottom edge, which also flash after a note switch); native menus (every note action is built once in `noteMenuItems` and appears in the menu bar, the right-click menu and ⋯).
- **Transient work floats.** AI proposals are floating cards at the bottom of the canvas and disappear when accepted or rejected. Text commands insert ordinary Markdown.
- **No hint text.** Shortcuts live in menus, not in the canvas.

## Surfaces

- **Quick overlay.** One pad at a time, with the page described above. Switch pads by swipe or ⌘[ / ⌘]. It opens ready to type.
- **Finder.** ⌘K opens it over the page, and closes it. Empty, it lists what was touched lately by day; typing searches the base vault, the open project first. Esc puts the cursor back where it was.
- **Library.** Sources, note list and editor, but zen: it opens as the note alone. The pointer at the left edge (or ⌃⌘S) slides in the sources and the list. Read/Edit (⌘E) and the note's actions sit in a header that fades in at the top edge.
- **Settings.** Tabs along the top, a serif page title, rows of 16 point text with their controls at the right; two columns where a page has a second list (keys, AIs).
- **Settings inspector.** A panel that slides in from the right edge (⋯ › Show Inspector; ⌥⌘I is What the AI Gets) with the current pad's project documents, delivery targets, AI model and text size. The window grows to make room so the text stays put.
- **Canvas editor.** Markdown is styled inline as you type, not shown in a split preview. Its marks (`#`, `**`, `_`, backticks, a link's brackets and address) show only on the lines the caret or the selection is on; list bullets, checkboxes, quotes and fences always show. The file on disk stays plain Markdown.
- **Held changes.** What an AI holds for the person is drawn on the page and is never in its text: old words struck, new ones on a light accent wash with the AI's name, a bar in the margin. Undo and Keep take the name's place under the pointer or the keys. One pill at the bottom is for all of that AI's work. Nothing moves the caret or the line it is on.
- **Filled in lines.** What an AI adds below the person's rough lines is held like every change, and looks like the page: gray words, a little smaller, with a glass in the margin, no wash, no bar and no name. The pointer on a sentence outlines the line and shows on a card where the sentence is from; the glass shows all of the line's sources. A click or the keys bring Undo and Keep for that line, in the page's colors and without a name. At the bottom a plain line of the page says which words are whose, with Undo and Keep for all of it.
- **Stretch.** The pointer at a long paragraph's bottom edge brings an accent pill, and nothing else. Pulled up, the edge snaps to one line, key points or everything; a dashed place with bars stands for the words that were pulled away, and the count and the lengths stand beside the page, or in one row below it when there is no room. The slider below says who it is for; its middle is the person's own words. All of it is drawn over the page. Return or a click beside it keeps what shows as one undo step, Esc and ⌘Z put it back, and pulling all the way down always gives the original. While it is open every key is for it, and a ⌘ command puts it back first. When someone has changed the short text since, it says that the other lengths leave those changes out.
- **Try on a copy.** A window of its own: the note's pieces at the left, the copy's at the right, one card each with its heading and what it begins with. Green is what the note doesn't have; a piece it has in other words says how it differs. A piece is dragged over at a slight tilt, with a line where it would go or the card it would replace in green; Esc or letting go elsewhere puts it back. ↑ ↓ choose, Return takes, Space or a click shows all the words. The ideas are buttons over the copy, on a second line when there is no room, and “Other…” is only a word. The pill at the bottom says how many came over. ⌘Z works there and on the page.
- **Do it twice** (built, not in the app yet). After two changes of the same kind, and a short rest, the others are drawn over the page at once: words that go paler and struck, the new ones small above them. Whole lines get two columns, old and new, also for the two that are done already, and at the right "you did this", "suggested" or "you choose"; without room for it the new line lies over the old one. Orange is what is left to the person, with the reason. One pill at the foot asks, with "Not now" and the key of any suggestion. Where ⇥ has work of its own, in a table or on a list line the offer isn't about, it does that, and the pill names no key. In a narrow window the question goes first; how many are left to the person or out of sight is always said. It waits while anything else on the page does, and one offer that is passed doesn't come back.
- **Circle and ask.** ⇧⌘A on a board or a PDF: a dashed accent loop, and one card for the question, what goes along, who is asked and Ask. The card stands 12 below the circle with its left edge at the circle's middle, 30 from the window's sides; it moves along, no further than to the circle's left edge, to cover the least of the other shapes. Without room below it stands above, then beside the circle. When none of these is free between the header's tiles and the tool bar, the card goes over those two rather than over the circle, there also closer than 12. It covers what was circled only when the window has no clear place for it, and then as little as it can. A card that grows with its answer stays where it is while it can, by the same rule. It is always in the window: in a low one the answer scrolls sooner, then the picture of the part goes, then a long question scrolls sooner. The room its shadow takes lets clicks through, and while a card reaches up into the header, the title and the tiles give way to it. Its line counts what a person would count: boxes, ellipses, drawings, pictures, words that stand by themselves, and an arrow that is all in the circle; not the words in a box, nor an arrow that comes in from outside.
- **Prompt box.** Hidden at rest: nothing is drawn. ⌘J opens it with the caret in it. The pointer in the bottom band shows a faint, see-through pill at the page's column width, above the note-position dots and the Vim line; a click or ⌘J makes it solid. It fades when the pointer leaves or the person types in the note, unless words are in it; Esc closes it, puts the caret back, and keeps the words. One line grows to five; the model's name sits at the right and the working state is a quiet word with Stop. The subject is the selected words, else the note, said in one small line. A change comes back as held changes in the page; an answer in a small panel above the box in reading type, with Copy and Insert. No icon, no chat window, no history column.

## References

These are for feel and interaction only. Do not copy proprietary assets or code.

| Reference | Take from it |
| --- | --- |
| Antinote | Instant overlay, pads and swipe navigation |
| Bear | Library layout and typographic Markdown editing |
| Granola | AI working directly on the canvas (not its meeting features), and its type |
| Cue and Crew | Constellation family conventions and native chrome |
