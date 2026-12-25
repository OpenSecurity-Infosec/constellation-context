# No AI ever sees (card N4b)

**State: whole.** The person lists tags (`#client`, also `#client/…`) and folders of the vault under Settings, AIs. For every AI such a note or file is as if it were `#private`. How it works is in ADR-0003. Not yet tried by hand in the installed app.

## Every way out, and its test

| Way out | By tag and by folder |
| --- | --- |
| `read_note`, `read_file`, `show_note`, `edit`, `add_document`, `search_context`, `list_projects`, `print_context`, `undo` | `HiddenFromAIsToolTests.everyToolAnswersAsIfTheyWereGone` (byte for byte the answer for a file that isn't there, with and without the index) and `nothingHiddenEverComesOut` (random notes, tags, folders, moves, list changes) |
| Pictures inside a note | `NotePictureTests.picturesThePersonHidesAreNotThere` |
| Going on with a turn, and its undo | `aTurnInANoteThatIsHiddenNowIsMissing`, `HiddenTagsInStoreTests.anAIsTurnInAHiddenNoteIsMissing` |
| Copying a file out of a hidden folder | `HiddenTagsInStoreTests.aFileFromAHiddenFolderIsNotCopiedOut` |
| Context pack, kept-current file, harness and router delivery | `HiddenFromAIsPackTests.aPackFollowsTheList` |
| Notes from linked vaults in a pack | `HiddenFromAIsPackTests.linkedNotesAreAskedToo` |
| Companions | `HiddenFromAIsTests.aCompanionWithSuchATagHidesItsFile` |
| The index, without a new scan, and its limits | `HiddenListIndexTests` |
| ⌘K: everything, with a lock; "For my AIs" leaves it out | `HiddenListIndexTests.everyAnswerFollowsTheList` |
| The app's AI actions | `AIActionPrivacyTests.whatThePersonKeepsFromAIsSendsNothing` |
| Building block for the suggester | `HiddenListTests.theBuildingBlockGoesByWordsAndPlace` |
| Damaged settings, or a listed folder that is gone: nothing goes out | `damagedSettingsGiveNothingOut`, `aRenamedFolderStopsEverything` |
| No tool writes `settings.json` | `noToolCanWriteTheSettings` |

## Decisions

- **A listed folder that was renamed or deleted:** nobody can tell where its notes went, so AIs get nothing until the person removes it or adds it again. The row in Settings names it.
- **Damaged settings:** a save by the app keeps the list marked as lost until the person presses Use This List.
- **Merges and copies** keep the person's tags as they keep `#private`: when the tag would get lost, the result is marked `private: true`.
- **A hidden project** has no kept-current file; an old one is deleted.

## Limits, the same as for `#private`

- `read_file` and the file names in a pack don't look for tags in the words inside a Word or PDF file. `search_context` does. Mark such a file with a companion or put it in a hidden folder. Closing it takes a check in `Sources/ContextDocuments/Handover/HandoverMaker.swift`, once the file is open.
- `create_note` with the title of a hidden note gets the file name "Title 2", which hints that there is one.
