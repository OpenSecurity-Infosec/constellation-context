import Foundation

/// All an AI may do: ask for an edit, and take back its own turn. Tools that
/// answer an AI use only this, through `Workspace.apply(.agent(…))`.
public enum AgentCommand: Equatable, Sendable {
    /// Check an edit, then hold it or save it.
    case edit(AgentEditRequest, saving: AgentEditSaving)
    /// Undo everything `agent` saved in its turn. Another AI's turn, a damaged
    /// one and one that never was all get `noSuchTurn`.
    case undo(turn: String, agent: String)
    /// Discard what still waits in `agent`'s turn. Touches no note, so it is
    /// for an AI that may suggest and not write. Refused as `undo` is.
    case withdraw(turn: String, agent: String)
}

/// The answer to an AI. It has no field that could hold note text.
public struct AgentReply: Equatable, Sendable {
    public struct Note: Equatable, Sendable {
        public var path: String
        public var outcome: Outcome
    }

    public enum Outcome: Equatable, Sendable {
        case waiting(version: String)
        case saved(version: String)
        case unchanged
        /// The person has edited the same words, or a password would come into
        /// view. Only they can decide.
        case needsPerson
        /// Moved, removed or, since the edit, private.
        case missing
        case readOnly
        case notSaved
        /// After `withdraw`: this note holds saved changes of the turn.
        case staysSaved
    }

    public var turn: String
    /// Ids of the changes a new edit added.
    public var added: [Int] = []
    public var notes: [Note] = []
}

/// What the person decides about a turn, through `Workspace.apply(.turn(…))`.
/// Never send one, or show its report, on behalf of an AI: conflicts hold
/// whole notes, private ones included.
public enum TurnCommand: Equatable, Sendable {
    /// Save waiting changes: the given ones, or with nil all of them. Each
    /// note is all or nothing.
    case keep(turn: String, changes: Set<Int>? = nil)
    /// Take back a keep, for the person's ⌘Z: these changes wait again, and
    /// what was kept before and since stays. All of it or nothing: refused with
    /// `somethingNew` when their words were changed since, or when they were
    /// kept together with others that aren't named. Where the note has its old
    /// text back already, only the record changes.
    case unkeep(turn: String, changes: Set<Int>)
    /// Discard waiting changes. No note is touched.
    case drop(turn: String, changes: Set<Int>? = nil)
    /// Take back what the turn saved. With `paths` nil, everything it
    /// saved; with a set, only those notes — the turn's other notes stay
    /// exactly as they are. An empty set, or a path this turn never
    /// touched, is refused (`nothingChosen`, `noSuchPath`). In each note
    /// where that is done, what still waits is dropped; where it isn't,
    /// it goes on waiting.
    ///
    /// When turns that replaced the same words are undone in another order
    /// than they were kept, the text can end up different from where it
    /// started. Each such step is a conflict the person answers first.
    case undo(turn: String, paths: Set<String>? = nil)
    /// Put back what the last undo took out of each note (all the turn's
    /// notes, or only `paths`), so a note is as it was before that undo.
    /// A note the person has changed since stays as it is and is reported as
    /// `unchanged`. An empty set, or a path this turn never touched, is
    /// refused as for `undo`.
    case redo(turn: String, paths: Set<String>? = nil)
    /// The person's answer to a conflict.
    case settle(TurnConflict, TurnChoice)
    /// Take no more edits of this turn. What waits goes on waiting, what was
    /// saved stays, and no note is touched. The AI hears it with its next edit.
    case stop(turn: String)
}

public struct TurnReport: Equatable, Sendable {
    public struct Note: Equatable, Sendable {
        public var path: String
        public var outcome: TurnOutcome
        /// Waiting changes to this note that the command discarded.
        public var dropped: [Int] = []
        /// Changes to this note that wait after the command.
        public var stillWaiting: [Int] = []
    }

    public var turn: String
    public var notes: [Note] = []

    public var conflicts: [TurnConflict] {
        notes.compactMap { if case .conflict(let conflict) = $0.outcome { conflict } else { nil } }
    }
}

public enum TurnOutcome: Equatable, Sendable {
    /// The note was written; this is its new version.
    case saved(version: String)
    /// Nothing was written and nothing had to be.
    case unchanged
    /// The person changed the same words. Nothing was written.
    case conflict(TurnConflict)
    /// The note was moved, renamed or removed. Nothing was written.
    case missing
    /// The note's file is locked against changes. Nothing was written.
    case readOnly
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
///
/// Two are equal when their texts are, also after `forgetWords`.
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
        /// UTF-16 range in the conflict's `other`.
        public var otherRange: NSRange
    }

    public var turn: String
    public var path: String
    public var action: Action
    /// Version of `current`. Settling is refused with a fresh conflict when
    /// the note has moved on.
    public var version: String
    /// The note as it is.
    public private(set) var current: String
    /// The note as it would be with the change kept or taken back.
    public private(set) var other: String
    public private(set) var hasWords = true
    /// Full hashes of both texts, which is what an answer is checked by.
    private let digest: [String]

    init(turn: String, path: String, action: Action, version: String, current: String, other: String) {
        self.turn = turn
        self.path = path
        self.action = action
        self.version = version
        self.current = current
        self.other = other
        digest = [NoteVersion.fullHash(current.utf8), NoteVersion.fullHash(other.utf8)]
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.turn == b.turn && a.path == b.path && a.action == b.action && a.version == b.version && a.digest == b.digest
    }

    /// Lets go of both texts, for a note whose words may not be shown. It can
    /// still be answered.
    public mutating func forgetWords() {
        current = ""
        other = ""
        hasWords = false
    }

    /// Each place where the two versions differ, top to bottom.
    public var differences: [Difference] {
        // Bridged text has no fast UTF-8 view, and every range walks it.
        var current = current, other = other
        current.makeContiguousUTF8()
        other.makeContiguousUTF8()
        let old = Array(current.utf8), new = Array(other.utf8)
        return ByteDiff.hunks(from: old, to: new).map { hunk in
            Difference(
                range: utf16Range(hunk.old, in: current),
                current: String(decoding: old[hunk.old], as: UTF8.self),
                other: String(decoding: new[hunk.new], as: UTF8.self),
                otherRange: utf16Range(hunk.new, in: other)
            )
        }
    }
}

/// The turns on record.
public struct AgentTurnList: Equatable, Sendable {
    /// Newest first.
    public var turns: [AgentTurn] = []
    /// Ids whose record can't be read, so what they changed can't be undone.
    public var damaged: [String] = []
}

/// A waiting change placed in the text the editor is showing.
public struct AgentMark: Equatable, Sendable {
    public var turn: String
    public var agent: String
    public var change: Int
    public var why: String
    /// Where its words are from, when it says.
    public var from: [AgentSource] = []
    /// UTF-16 range the change would replace, as NSTextView counts.
    public var range: NSRange
    /// Those of them that it named. `range` goes on to the end of the line when
    /// it only adds lines below and the person has written on behind them.
    public var named: NSRange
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
