# ADR-0003: Document readers and companion notes

Status: proposed
Date: 2026-12-24

## Context

Context should open any file a person attaches, show an AI what is in it, and let the person leave parts out. Several file kinds are being built at the same time, by different people, so each must fit behind one contract without editing the others' files. Files come from strangers and can be mislabelled or malformed. What a person leaves out must never reach an AI by accident.

## Decision

### One contract

- `DocumentKind` is the broad kind. Its raw values are stored in the search index and never change. `DocumentFormat` is the exact format behind it, because one kind can need several readers (SQLite and CSV are both `table`).
- `DocumentRecognizer` alone decides the format. The first 4096 bytes come before the name; the name only chooses between things that are all text. Readers never test the bytes again.
- A `DocumentReader` lists the formats it reads and turns a `DocumentFile` into `Passage`s. A `DocumentFile` is already recognised and hashed, and gives the reader bytes of that version only.
- `DocumentRegistry` maps formats to readers. It is a plain value, built once at the start and passed on. A format with no reader still opens, with its name, kind and size.
- Files are opened for reading only. A link, folder, pipe, unreadable file, oversized file, or file that changes during the read gives a typed `DocumentError`. No error carries a path or any text.

### Where readers live

| Needs | Module |
| --- | --- |
| Foundation only (text, and the contract itself) | `ContextDomain`, in `Documents/` |
| PDFKit, Vision, ImageIO, AppKit, SQLite | a new module, `ContextDocuments`, which depends on `ContextDomain` only |
| Views for a kind | `ContextApp` |

`ContextDomain` may not import AppKit, and PDFKit brings AppKit in. The readers can't live in the app either, because `contextctl` and the MCP server need the same text. `ContextDocuments` holds readers and no views. It does not exist yet: it needs a target in `Package.swift`, and one file with the list of readers, one line for each kind.

### Word files

The name `word/document.xml` is often past the first 4096 bytes. `ZipDirectory` reads the zip's table of contents from the end of the file: at most 64 KB to find it and 4 MB to read it. It checks every offset, then checks that the named entry is really there and not empty. Nothing is unpacked. Zip64 archives, password-protected Word files, and files that name their main part differently open as `other`.

### Leaving something out

- Passage ids are numbered by position, so they are the same each time an unchanged file is read. They use letters, digits and `# . _ -` only.
- Text for an AI comes from `OpenedDocument.passagesForAI`, `textForAI` and `areasToCover`. Each requires a `LeaveOut`, and all go through one function.
- That function refuses instead of guessing. If the file changed since it was marked, or a marked passage can't be found, nothing is returned.
- The rule covers pictures too. A passage carries the areas its words cover. If a left-out passage has none, no picture of the file may be shared. Paint over a flattened copy, never a layer on the original.

### Companion notes

A companion is a Markdown note named after the whole file name, such as `Scope.pdf.md`:

```yaml
---
source: Scope.pdf
source_hash: <SHA-256 of the file, 64 lowercase hex digits>
leave_out:
  - "p3#2"
---
What the person wrote about the file.
```

- **When:** only when there is a mark or a note to save. It is kept if it later becomes empty.
- **Where:** beside the file if the folder is in the base vault. For a file in a linked vault, or anywhere else on the Mac, it goes in the base vault at `Companions/<folder name> <key>/Scope.pdf.md`. The key is the first 12 hex digits of the SHA-256 of the folder's full path. ADR-0002 holds: nothing is created in a linked vault. The path itself is not stored. If one vault is inside the other, the inner one decides. An Anytype object is not a file and has no companion.
- **Told apart from a normal note:** a companion has `source_hash` or `leave_out` in its front matter. A note without either is the person's own, whatever its name, and is never changed; saving marks then fails with `nameTaken`.
- **Damaged:** a note with those keys that is not fully valid is an error, never "no marks". Nothing from the file may go to an AI until it is fixed.
- **Changed file:** the companion and its old hash stay. New marks need the person to look again (`markAgain`). Writing a note does not update the hash.
- **Saving:** through `MarkdownDocument`, so unknown keys, comments and line endings stay. A new companion is created without ever replacing a file. An update is refused if the companion is not the one the person was looking at.
- `CompanionStore.save` changes the base vault, so the app must call it from a `Workspace.apply` operation.

`Plan.excalidraw.md` can be an Obsidian drawing or the companion of `Plan.excalidraw`. With `source_hash` in the front matter it is a companion; otherwise it is a drawing.

### How to add a file kind

See the comment on `DocumentReader` in `Sources/ContextDomain/Documents/DocumentReader.swift`. In short: one new file, list the formats, number passages by position, give areas for anything that can be shown as a picture, prove the file is unchanged, and add one line to the list of readers.

## Consequences

- Everything that lists, searches or assembles notes must skip companions with `Companion.isCompanion`. `ContextAssembler` includes every file in `docs/` today, so it would send a companion's text and ignore its marks. It must use `OpenedDocument` before marking is offered to anyone.
- Moving or renaming a file, its folder or a linked vault separates it from its companion. The marks are then not found and the file looks unmarked. `source_hash` allows a later search by content. Until that exists, a move inside Context must move the companion too.
- `source_hash` covers the file, not the reader. If a reader starts splitting text differently, or Vision finds different words after a macOS update, an old id can name different text. A reader that changes how it numbers passages must use a new part letter, so old marks fail instead of moving.
- Opening a file reads all of it once to hash it.
- `ContextVault` does not depend on `ContextDomain`, so the rule for a valid passage id is written in both.

## Alternatives considered

- **`recognizes(name:head:)` on each reader.** Rejected: the answer would depend on the order of readers, and 4096 bytes can't settle a Word file.
- **Readers in the app.** Rejected: command-line and MCP tools would need a second way to read files.
- **Marks for linked vaults beside the original.** Rejected by ADR-0002.
- **Saving under another name when a note has the companion's name.** Rejected: marks could be looked for in the wrong place and missed.
- **Ignoring marks that no longer fit.** Rejected: it shares exactly what the person asked to keep back.

## Verification

- `DocumentRecognizerTests`: a PDF named `scope.txt` is a PDF, bytes win over names, characters cut at byte 4096, and damaged zips.
- `DocumentReaderTests`: bytes and modification date unchanged for every format, typed errors, stable ids, and marks applied or refused.
- `CompanionTests`: round trips, normal notes left alone, damaged companions refused, and nothing created in a linked vault.
