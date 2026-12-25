import Foundation

/// Everything that can happen to an AI's edit. Applied only through
/// `Workspace.apply(.agentTurn(…))`.
public enum AgentTurnCommand: Equatable, Sendable {
    /// Check an edit, then hold it or save it. The only one an AI may send;
    /// the rest are the person's.
    case edit(AgentEditRequest, saving: AgentEditSaving)
    /// Save waiting changes: the given ones, or with nil all of them. Each
    /// note is all or nothing.
    case keep(turn: String, changes: Set<Int>? = nil)
    /// Discard waiting changes. No note is touched.
    case drop(turn: String, changes: Set<Int>? = nil)
    /// Take back everything the turn saved and drop what still waits.
    case undo(turn: String)
    /// The person's answer to a conflict.
    case settle(TurnConflict, TurnChoice)
}

public struct AgentTurnReport: Equatable, Sendable {
    public struct Note: Equatable, Sendable {
        public var path: String
        public var outcome: TurnOutcome
    }

    public var turn: String
    /// Ids of the changes a new edit added. Empty for other commands.
    public var added: [Int] = []
    public var notes: [Note] = []

    public var conflicts: [TurnConflict] {
        notes.compactMap { if case .conflict(let conflict) = $0.outcome { conflict } else { nil } }
    }
}

public enum TurnOutcome: Equatable, Sendable {
    /// Accepted and held. The file is as it was.
    case waiting(version: String)
    /// The note was written; this is its new version.
    case saved(version: String)
    /// Nothing was written and nothing had to be.
    case unchanged
    /// The person changed the same words. Nothing was written.
    case conflict(TurnConflict)
    /// The note was moved, renamed or removed. Nothing was written.
    case missing
    /// The disk refused the write, or typing arrived during it. The turn
    /// still says what it said before.
    case notSaved
}

public enum TurnChoice: Equatable, Sendable {
    /// Leave the note as the person has it.
    case current
    /// Take the other version.
    case other
}

/// Two versions of a note where a keep or an undo met the person's own
/// edit. Both hold the person's edits elsewhere in the note.
public struct TurnConflict: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case keep(Set<Int>)
        case undo
    }

    public struct Difference: Equatable, Sendable {
        /// UTF-16 range in `current`, as NSTextView counts.
        public var range: NSRange
        public var current: String
        public var other: String
    }

    public var turn: String
    public var path: String
    public var action: Action
    /// Version of `current`. Settling is refused with a fresh conflict when
    /// the note has moved on.
    public var version: String
    /// The note as it is.
    public var current: String
    /// The note as it would be with the change kept or taken back.
    public var other: String

    /// Each place where the two versions differ, top to bottom.
    public var differences: [Difference] {
        let old = Array(current.utf8), new = Array(other.utf8)
        return ByteDiff.hunks(from: old, to: new).map { hunk in
            Difference(
                range: utf16Range(hunk.old, in: current),
                current: String(decoding: old[hunk.old], as: UTF8.self),
                other: String(decoding: new[hunk.new], as: UTF8.self)
            )
        }
    }
}

/// A waiting change placed in the text the editor is showing.
public struct AgentMark: Equatable, Sendable {
    public var turn: String
    public var agent: String
    public var change: Int
    public var why: String
    /// UTF-16 range the change would replace, as NSTextView counts.
    public var range: NSRange
    public var replacement: String
    /// The person has edited these words since, so keeping will ask. Then
    /// `range` covers what they have there now.
    public var isConflicted: Bool
}

func utf16Range(_ bytes: Range<Int>, in text: String) -> NSRange {
    let utf8 = text.utf8
    let start = utf8.index(utf8.startIndex, offsetBy: bytes.lowerBound)
    let end = utf8.index(start, offsetBy: bytes.count)
    return NSRange(start..<end, in: text)
}
