# No AI ever sees (card N4b)

**State: joined with the newest `master`, tests pass, not yet reviewed by someone else and not tried by hand in the installed app.** Every way out in the table is covered. The person lists tags (`#client`, also `#client/…`) and folders of the vault under Settings, AIs. For every AI such a note or file is as if it were `#private`. How it works is in ADR-0003.

## Open

1. **A review by somebody else**, and the installed app: nobody has tried the row, the folder picker, VoiceOver or the keyboard by hand.

Decided: ⌘K is the person's own view, so hidden notes stay in it with a lock, also under "For my AIs". No AI gets anything from that view.

## What a reviewer should try first

1. `Sources/ContextVault/HiddenFromAIs.swift` and `HiddenTag.swift`: the one check. Look for a spelling of a tag, or a way to name a file, that gets past it.
2. `ToolRegistry.call` in `Sources/ContextAutomation/ContextTool.swift`: the list is asked before a tool runs and again after. Change the list or rename the folder while a tool is at work.
3. By hand: hide a folder, rename it in Finder, ask an AI for anything (it gets one sentence and nothing else), then put it right in Settings. Then break `settings.json` and do the same.
4. `FileSave`, `NoteStore`, `OpenNotes`: type in a note while another program takes the tag out. Each file that is left must still be hidden.
5. Anything added to `master` since that hands text to an AI must ask `vault.hiddenFromAIs()`.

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
| ⌘K: everything, with a lock, also under "For my AIs" | `HiddenListIndexTests.everyAnswerFollowsTheList` |
| The app's AI actions, and "What the AI gets" (`AIGets` asks the same guard and the file) | `AIActionPrivacyTests.whatThePersonKeepsFromAIsSendsNothing` |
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
