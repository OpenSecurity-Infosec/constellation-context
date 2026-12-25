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

`ContextDomain` may not import AppKit, and PDFKit brings AppKit in. The readers can't live in the app either, because `contextctl` and the MCP server need the same text. `ContextDocuments` holds readers and no views. `Sources/ContextDocuments/DocumentReaders.swift` lists every reader, one line each. The app, `contextctl` and the MCP server all use that list.

### Word files

The name `word/document.xml` is often past the first 4096 bytes. `ZipDirectory` reads the zip's table of contents from the end of the file: at most 64 KB to find it and 4 MB to read it. It checks every offset, then checks that the named entry is really there and not empty. One small part is unpacked, `_rels/.rels` (64 KB at most), because it says which part is the main one: a file that only carries the name as a decoy opens as `other`. Zip64 archives, password-protected Word files, and files that name their main part differently open as `other`.

### Leaving something out

- Passage ids are numbered by position, so they are the same each time an unchanged file is read. They use letters, digits and `# . _ -` only.
- Text for an AI comes from `OpenedDocument.passagesForAI`, `textForAI` and `areasToCover`. Each requires a `LeaveOut`, and all go through one function.
- That function refuses instead of guessing. If the file changed since it was marked, or a marked passage can't be found, nothing is returned. Everywhere below, when Context can't be sure what was marked, nothing is shared.
- The rule covers pictures too. A passage carries the areas its words cover. An area that isn't on its page is refused. If a left-out passage has none, no picture of the file may be shared. Paint over a flattened copy, never a layer on the original.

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

- **When:** only when there is a mark, a note or an answer (see "Renamed file") to save. It is kept if it later becomes empty.
- **Where:** beside the file if the folder is in the base vault. For a file in a linked vault, or anywhere else on the Mac, it goes in the base vault at `Companions/<folder name> <key>/Scope.pdf.md`. The key is the first 12 hex digits of the SHA-256 of the folder's full path. ADR-0002 holds: nothing is created in a linked vault. The path itself is not stored. If one vault is inside the other, the inner one decides. An Anytype object is not a file and has no companion.
- **Told apart from a normal note:** a companion has `source_hash` or `leave_out` as a key. A note without either is the person's own, whatever its name, and is never changed; saving marks then fails with `nameTaken`. The keys count in any shape (indented, quoted, in capitals, after a broken `---`) anywhere in the front matter or the first 200 lines, except in fenced code and `#` comments. A normal note that uses one of them as a key there is therefore taken for a damaged companion.
- **Damaged:** a note with those keys that is not fully valid is an error, never "no marks". That includes a list where the number of items written is not the number read, and a companion that is a symbolic link. Nothing from the file may go to an AI until it is fixed.
- **Renamed file:** if a file has no companion, `find` looks at the notes in the folder where its companion would be. One made for the same bytes, whose own file is gone, gives `movedFrom`. Sharing stops until the person says the marks belong (`reattach`) or marks the file again. It reads the start of at most 2,000 notes; past that, or if one can't be read, the answer is `notFullyChecked`, which also stops sharing. An answer of "nothing to leave out" is saved as a companion with no marks, so the question is asked once.
- **Changed file:** the companion and its old hash stay. New marks need the person to look again (`markAgain`). Writing a note does not update the hash.
- **Saving:** through `MarkdownDocument`, so unknown keys, comments and line endings stay. A new companion is created without ever replacing a file. An update is refused if the companion is not the one the person was looking at.
- `CompanionStore.save` changes the base vault, so the app must call it from a `Workspace.apply` operation.

`Plan.excalidraw.md` can be an Obsidian drawing or the companion of `Plan.excalidraw`. With `source_hash` in the front matter it is a companion; otherwise it is a drawing.

### Tables

SQLite and CSV/TSV files open as a `TableFile`: tables, columns, pages of rows, counts. The table pane and the text for an AI both use it.

**A database is read from a private copy.** SQLite never opens the original.

- With a rollback journal, the copy is made under a shared lock at SQLite's own lock bytes, taken only if it is free and held for that one copy. It writes nothing to the original. The lock belongs to the open file (`F_OFD_SETLK`), so it is safe with several copies at once. With a `-wal`, or where the lock isn't available, the database and its sidecars must have the same size, date and inode before and after.
- After 20 tries Context says the database is being changed by another program. A journal left by a crash is played back in the copy. One that names a second database is refused, because playing it back could delete a file outside the copy.
- The limit is 2 GB. Free space is checked first, and a clone is used where the disk can make one. The copy is removed on close and when nothing holds it; one left by a crash is removed the next time a database is opened.
- **Known limit:** when a program closes any handle of a file, macOS drops the locks SQLite holds on that file in the same program. So don't open a database in the pane that Context itself has open for writing, such as the search index or the usage meter.

**Formulas in the file are a stranger's code.** Views and generated columns can call functions and never end. SQLite looks at the time limit and at a cancel only between steps, not inside one function and not while compiling. So:

- an authorizer allows only SELECT over the file's own tables and views;
- functions are on a list, without those that can take the square of their input (`instr`, `replace`, `trim` with two arguments) or make large values (`zeroblob`, `randomblob`);
- values in formulas are at most 50,000 bytes and patterns 100;
- before a view runs, `EXPLAIN` lists what it calls, and one round may cost at most about half a second;
- before a view is compiled, its size with all views inside it written out is estimated from its text, and a view that would grow too large is refused.

A refused function, a time limit and an unsupported feature each have their own sentence. "Damaged" is said only when SQLite says so, and only when the damaged page is reached. Virtual tables such as rtree and full-text search, and the side tables that hold their insides, are named but not shown.

**SQLite's defensive mode is not set.** `sqlite3_db_config` takes variable arguments, which Swift can't call without a small C target. Defensive mode stops SQL from damaging a file through the schema or shadow tables. Here the file is a throwaway copy, `query_only` is on and the authorizer refuses every write, so it would add a second lock on a closed door. If Context ever runs SQL that a stranger wrote whole, add the C target first.

**Names** can hold characters that can't be seen or that turn the direction of text. On screen, for VoiceOver and for an AI, `�` stands for each. Cells keep their text, and copying gives the real text. A table whose name is over 10,000 bytes is only listed. A definition over 10 MB keeps the whole file from opening.

**Each open file has its own queue**, so a slow query never takes one of Swift's few shared threads.

**CSV** is read once to find its rows, and one handle stays open. Every call checks size, date and inode, and says "This file changed" when they differ. A quote that is never closed is plain text. The first row is the header when its cells are all different, not empty and not numbers.

**An AI gets** at most 20 tables, 60 columns, 5 sample rows, 200 characters a cell, 100 a name and about 40 KB in all, with a last line that says what was left out.

### How to add a file kind

See the comment on `DocumentReader` in `Sources/ContextDomain/Documents/DocumentReader.swift`. In short: one new file, list the formats, number passages by position, give areas for anything that can be shown as a picture, prove the file is unchanged, and add one line to the list of readers.

## Consequences

- Everything that lists, searches or assembles notes must skip companions with `Companion.isCompanion`. `ContextAssembler` includes every file in `docs/` today, so it would send a companion's text and ignore its marks. It must use `OpenedDocument` before marking is offered to anyone.
- A move to another folder, a renamed or moved folder, and a rename together with an edit still separate a file from its companion, and the file then looks unmarked. A move inside Context must move the companion too. Finding the rest needs an index of companions.
- A copy of a marked file, with the original still there, has no marks.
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
- `TableFileTests`, `CSVTableTests`, `TablePaneModelTests`: crash journals, busy writers, damaged files, hostile views, 500 CSV files with the answers of Python's `csv` stored beside them, and late or failing answers in the pane.
- `TableProofTests` (by hand, `CONTEXT_TABLE_PROOF=1`, release): the time limit and cancel for every allowed function, thousands of copies against a busy writer, and large files.
