# ADR-0004: InkCore is copied in, not a package dependency

Status: proposed
Date: 2026-12-24

## Context

Whiteboards use Excalidraw's file format, so people can open the same board in Excalidraw and Obsidian. [InkDraw](https://github.com/PratikRai0101/inkdraw), an MIT-licensed iPad app, has a plain Swift package, `InkCore`, that covers the format, the hand-drawn line style, selection, undo and SVG export. It was nine days old when we read it, has one author, and has no release tags.

This repository has no outside packages. A new one needs an ADR.

## Decision

- Copy the source in at one fixed commit, `00c3e7b679c288e39d11101543e59d89c9139a6f`. Do not add a package dependency.
- Put it in `Sources/`, as two targets of the main package:
  - `Sources/InkCore/Upstream/` and `Sources/RoughSwift/` hold the copied files.
  - `Sources/InkCore/` holds our own files.
  A nested package under `Packages/` would need its own test run, and `swift test` on the test machine would skip it.
- The first commit holds the copied files unchanged. Every fix of ours is a later commit.
- `InkCore` imports Foundation only. It does not touch the disk, the network or the screen, and it depends on no Context module.
- Open and save boards through `BoardFile`, never through `ExcalidrawCodec` directly. The copied codec loses data (below).

### What was reviewed

All of the source and `Package.swift` were read before anything was compiled.

| Looked for | Found |
| --- | --- |
| Plugins, macros, build scripts, binary targets, package dependencies | None |
| Network use, process launches, unsafe pointers, dynamic loading | None |
| Imports | Foundation everywhere, CryptoKit in one file |
| File access | Only `InkbookPackage.swift`, which is left out |
| Hidden or direction-changing characters | None |
| Force unwraps | Four, removed |
| Other ways to stop the app | `Int(Double)` on numbers from a file, a dictionary that traps on a repeated id, fills and dashes that never finish on a huge shape. Fixed |

InkDraw's own 100 tests passed on this Mac in a scratch copy. They use XCTest, which the test machine does not have, so they are not copied in.

### What the copied codec loses

It promises a lossless round trip. It does not give one. On a plain open and save it:

- replaces arrowheads, fill styles and stroke styles it does not know. That includes most of Excalidraw's current arrowheads;
- drops unknown fields inside `boundElements`, `roundness` and arrow bindings, such as the binding `mode`;
- adds `focus` and `gap` to new-style bindings, made-up pressures to mouse-drawn lines, and `customData` to every freehand line;
- rounds `seed`, `roughness` and any whole number above 2^53, and rewrites the file's `version`;
- sorts every key.

`BoardFile` fixes this without changing the codec's model. It keeps the file's JSON as written. On save it runs the codec on the board as opened and on the board as edited, and applies only the difference to the original. A file with no edits is returned byte for byte. Text is compared by its bytes, because Swift counts `é` in one code point and in two as equal.

A fill, line or arrowhead style that the codec does not know is kept until somebody chooses another one.

### What was left out

| Left out | Why |
| --- | --- |
| `InkbookPackage` | InkDraw's own notebook format. It reads and deletes files, and is the only user of CryptoKit |
| `SnippetCodec`, `ClipboardPayload`, `ElementRemapper` | Shape libraries and InkDraw's private clipboard format |
| `StrokeSplitter` | An eraser that cuts lines. Not in the first version |
| `InkRibbon` | Triangles for InkDraw's Metal renderer |
| The app, its scripts and its Xcode project | iPad only |

### Obsidian files

`Name.excalidraw.md` is read and written with both kinds of block, `json` and `compressed-json`. The packing is lz-string, ported to Swift. Obsidian's Excalidraw plugin is under the AGPL, so none of its code or test files are in this repository. All of the Markdown outside the block is kept byte for byte.

The plugin also lists every text shape's words in the Markdown, and may prefer that list over the drawing. `BoardFile` does not change the list. It reports the affected shapes in `textMissingFromMarkdown`, and the editor has to deal with them before it lets people change text in an Obsidian board.

### Joining two copies

`BoardMerge` follows Excalidraw: the higher `version` wins, then the lower `versionNonce`. Excalidraw keeps the local copy when both are equal, and it has no real order for shapes without an `index`. Either can leave two people with different boards. `BoardMerge` settles the first by the shape's content.

For the second, `BoardFile` repairs the board in memory when it opens, as Excalidraw does in `restoreElements` (`packages/excalidraw/data/restore.ts`) and `syncInvalidIndices` (`packages/element/src/fractionalIndex.ts`), both read at commit `c2afe49b0c37eef1983e65fc6a4a15d873a1fd0c`:

- **Indexes follow the order of the array.** One that is missing, malformed or out of order is replaced. As many as possible are kept.
- **No shape is dropped for having the id of another.** The first shape keeps the id. The second `a` becomes `a-2`, and a shape with no id becomes `shape-2`. `renamedShapes` lists the new ids. Frames, labels and arrows that name a repeated id keep meaning the first shape; we do not guess, and `shapesWithUnclearReferences` lists them. Excalidraw picks random ids; these are the same for everyone who opens the file.

Opening and saving without an edit still gives the same bytes. The first save after an edit also writes the repairs, so an old file without indexes gets them, as it would in Excalidraw. If they were not written, reopening the file could give shapes other indexes than the people on the same board already have.

A received shape that is broken, or has a field of the wrong type, is left out, and `merge` returns its id. The rest of the message is taken. In a file, a shape with a field of the wrong type is kept as written, not drawn, and listed in `unreadableShapes`.

### Limits

`encoded()` and `merge` check the same limits as opening a file, so a file we cannot reopen is never written: 100 MB, on disk and unpacked, counted as UTF-8; 100,000 shapes; 128 levels; 5,000,000 values; 10,000,000 pixels.

Drawing has limits too. One shape gets about 20,000 fill lines and as many dashes. Past that the lines are spaced wider and drawn thicker. One SVG gets 400,000 points beyond four for each point in the file. Shapes after that are drawn with a plain fill and a plain line. A zigzag-filled square with the standard 2-pixel line reaches the first limit at about 470 pixels.

## Consequences

- We own this code. Nobody sends us its fixes.
- New shape types and styles survive a save, but are not drawn until we add them.
- A file past one of the limits, and text with half of a surrogate pair, are refused with a typed error. The file is not changed.
- Shapes are deleted by setting `isDeleted`, never by taking them out of the array. Images in `files` are not merged. An arrow or a text can point at a shape that is gone.
- Whoever edits a shape must raise its `version` and pick a new `versionNonce`, or a merge will not see the edit. InkCore's editing functions do not do this. After a change of order, `updateIndexes()` says which shapes need it.

### How to update

1. Clone InkDraw to an empty folder outside this repository. Read `git diff 00c3e7b..<new> -- Packages/InkCore`, looking for everything in the review table.
2. On a branch from the commit titled "Copy in InkCore from InkDraw at 00c3e7b, unchanged", copy the same files over and commit them unchanged.
3. Merge that branch. Git then puts our fixes and theirs together and shows any conflict.
4. Update the commit in `THIRD-PARTY-NOTICES.md` and here, and run `InkCoreTests`.

## Alternatives considered

- **A package dependency on the InkDraw repository.** Rejected: `Packages/InkCore` is not at the repository root, so SwiftPM cannot use it by URL. It would also pull in changes we had not read.
- **Excalidraw itself in a web view.** Rejected for the editor: it is a second app inside the app, with its own fonts, keys and undo. It is still the plan for browser guests.
- **Writing our own.** Rejected: the line style, freehand outlines and arrow routing are weeks of work that already exist under a licence we can use.

## Verification

- `Tests/InkCoreTests` round-trips every file in its `Fixtures` folder. Sixteen are public MIT-licensed drawings and seven are made for the tests. `Fixtures/SOURCES.md` lists them.
- Every shape in every file is moved and saved, and nothing else may differ, except for indexes that were missing.
- New indexes were compared with Excalidraw's own JavaScript for 4,008 random cases, once and by hand. Eighteen of them are in the test suite.
- 500 random message orders, with fixed seeds, end in the same board on every copy.
- Saved files were opened in the real Excalidraw component, version 0.18.0, once and by hand. `Fixtures/SOURCES.md` has the result. It is not part of the test suite, it was done before indexes were repaired on opening, and Obsidian itself has not been tried.
