import ContextDomain
import Foundation

/// Why an AI's edit, or a command on a turn, was refused. Nothing changed.
///
/// Never holds a disk path. Some cases hold a passage of the note for the
/// AI that is editing it, so do not log them. `change` counts from 0.
public enum AgentEditError: Error, Equatable, Sendable {
    /// Missing, private, a clipboard entry or a path outside the vault: all
    /// one answer on purpose, so it carries no detail.
    case noSuchNote
    case badTurnID
    case badAgentName
    case badVersion
    case noSuchTurn
    case noSuchChange(Int)
    /// A note this turn never touched, asked for by path.
    case noSuchPath
    /// An empty set of changes to keep, drop or settle.
    case nothingChosen
    /// The turn holds something in a note this command touches that the person
    /// was not shown.
    case somethingNew
    /// The turn id is in use, by another AI or by a record that is damaged.
    case turnTaken
    case turnUnreadable
    /// The person pressed Stop on this turn.
    case stopped
    case readOnly
    /// Another command has held the turns for too long.
    case busy
    case couldNotSave
    case noChanges
    case tooManyChanges(Int)
    case tooLong(Int)
    case emptyFind(change: Int)
    case nothingToChange(change: Int)
    case notFound(change: Int, nearest: String?)
    case foundSeveral(change: Int, count: Int)
    /// The note changed since `base` and the words to replace are gone.
    case stale(change: Int, passage: String?, version: String)
    case changesOverlap(change: Int, with: Int)
    /// These words already have a waiting change in the same turn.
    case alreadyWaiting(change: Int, waiting: Int)
    /// A password or key in the note would no longer be recognized as one.
    case wouldShowSecret

    /// What was wrong and what to try, in words for the AI.
    public var message: String {
        switch self {
        case .noSuchNote:
            "No note at that path. Search for the note and use the path it gives."
        case .badTurnID:
            "`turn` must be 1 to 64 letters, digits or hyphens."
        case .badAgentName:
            "The AI's name must be 1 to 64 characters on one line."
        case .badVersion:
            "`base` must be the version read_note gave: 16 characters, 0 to 9 and a to f."
        case .noSuchTurn:
            "There is no turn with that id."
        case .noSuchChange(let id):
            "Change \(id) is not waiting in this turn."
        case .noSuchPath:
            "That note isn't part of this change, so nothing was undone there."
        case .nothingChosen:
            "Choose at least one change."
        case .somethingNew:
            "This turn has changed since it was read. Read it again."
        case .turnTaken:
            "That turn id is already in use. Pick a new one."
        case .turnUnreadable:
            "The saved record of this turn can't be read. Use a new turn id."
        case .stopped:
            "The person pressed Stop, so this turn takes no more edits. Nothing was changed. What you sent before is theirs to keep or undo. Don't go on with this work in a new turn unless they ask you to."
        case .readOnly:
            "The note is read-only, so it was not changed."
        case .busy:
            "Context is busy with another change. Nothing was changed. Try again in a moment."
        case .couldNotSave:
            "The change could not be saved. Nothing was changed. Try again."
        case .noChanges:
            "Send at least one change."
        case .tooManyChanges(let count):
            "\(count) changes is too many. Send at most \(AgentEditRequest.maxChanges) at a time."
        case .tooLong(let count):
            "The edit is \(count) characters long. Send at most \(AgentEditRequest.maxCharacters) at a time."
        case .emptyFind(let change):
            "Change \(change + 1): `find` is empty. Give the exact words to replace."
        case .nothingToChange(let change):
            "Change \(change + 1): `find` and `replace` are the same."
        case .notFound(let change, let nearest):
            "Change \(change + 1): those words are not in the note." + Self.quote(nearest, "The nearest text is:")
        case .foundSeveral(let change, let count):
            "Change \(change + 1): those words are in the note \(count) times. Include more of the text around the one you mean."
        case .stale(let change, let passage, let version):
            "Change \(change + 1): the note was edited since you read it. It is now version \(version)."
                + Self.quote(passage, "That passage now reads:")
        case .changesOverlap(let change, let other):
            "Changes \(other + 1) and \(change + 1) replace some of the same words. Join them into one."
        case .alreadyWaiting(let change, _):
            "Change \(change + 1): you already have a change waiting on those words."
        case .wouldShowSecret:
            "This edit changes the words that tell Context there is a password or key beside them, so it would no longer be hidden. Nothing was changed. Leave the words around \(BlackOut.mark) as they are."
        }
    }

    private static func quote(_ passage: String?, _ lead: String) -> String {
        passage.map { " \(lead)\n\($0)" } ?? " Read the note again."
    }
}
