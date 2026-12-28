import ContextDomain
import Foundation

/// A checkbox line the person handed to one AI, and what came of it. Stored in
/// the vault's `.context/handed/<id>.json`. Holds note text, so never log one.
struct HandedLine: Codable, Equatable {
    /// Taken by a session of the AI. Its id is all that session knows the line by.
    struct Claim: Codable, Equatable {
        var id: String
        var key: String
        var at: Date
    }

    struct Report: Codable, Equatable {
        /// Hashes: nothing here needs the words again, a retry brings them.
        var key: String
        var content: String
        /// The turn that puts it in the note. Written down before that is
        /// tried, so a retry can tell whether it happened.
        var turn: String
        /// It was to wait for the person.
        var held: Bool
        var placed = false
        var at: Date
        /// A review covers one specific step even when the list is reordered.
        var step: String?
    }

    let id: String
    /// The name the AI connects with, exactly.
    let agent: String
    var path: String
    /// A pad's note keeps its id when it is renamed.
    var pad: Pad?
    var note: UUID?
    /// The note as it was when the line was last found, and which line it was.
    /// Empty once the work is over.
    var base: Data
    var line: Int
    /// The line as the AI got it, with secrets blacked out.
    var given = ""
    let handed: Date
    /// Only a parent explicitly marked Plan: when handed over can expose steps.
    var plan: Bool?
    /// Older handoffs never permit drafting. Separate from the review queue.
    var drafts: Bool?
    /// Context had to leave this note with unsaved changes. Only a fresh
    /// handoff after the person checks the original can release it.
    var paused: Bool?
    var claim: Claim?
    /// Old request keys cannot silently acquire the next checkbox after a
    /// recall or another session taking over. Only hashes are retained.
    var retiredKeys: [String]?
    var reports: [Report] = []
    var closed: Date?

    /// How long a session may be silent before another may have its line.
    static let patience: TimeInterval = 3600
    /// How long a finished one is kept, for retries.
    static let lifetime: TimeInterval = 30 * 24 * 3600

    /// Whether `key` may have it now.
    func isFree(for key: String, at now: Date) -> Bool {
        guard paused != true else { return false }
        guard let claim else { return closed == nil }
        if claim.key == key { return true }
        return closed == nil && now.timeIntervalSince(max(claim.at, reports.last?.at ?? claim.at)) > Self.patience
    }

    var isWellFormed: Bool {
        guard TurnFiles.isValid(id: id), reports.allSatisfy({ TurnFiles.isValid(id: $0.turn) }) else { return false }
        return closed != nil || line >= 0 && String(validating: base, as: UTF8.self) != nil
    }
}

/// What is done with handed lines, through `Workspace.apply(.handedLine(…))`.
public enum HandedLineCommand: Equatable, Sendable {
    /// Only for the person's own action. `line` counts from 0 and `text` is
    /// what they saw there. `to` is the name the AI connects with.
    case hand(Pad, note: UUID, line: Int, text: String, to: String, at: Date, plan: Bool = false, drafts: Bool = false)
    /// Only the person can stop future reports on this checkbox.
    case recall(Pad, note: UUID, line: Int, text: String, from: String, at: Date)
    /// Only for leaving a vault after the last save attempt.
    case pauseUnsavedPlans
    /// For the AI it was handed to. The same key gets the same line.
    case take(id: String, agent: String, key: String, at: Date, plan: Bool = false, drafts: Bool = false)
    case report(HandedLineReport, saving: AgentEditSaving, at: Date)
}

public struct HandedLineReport: Equatable, Sendable {
    public enum Progress: String, Codable, Equatable, Sendable, CaseIterable {
        case working, done, stopped
    }

    public static let maxCharacters = 20_000

    /// As `take` gave it.
    public var claim: String
    public var agent: String
    /// How the note names the AI.
    public var label: String
    /// Makes a retry safe.
    public var key: String
    public var progress: Progress
    public var text: String
    public var step: String?

    public init(claim: String, agent: String, label: String, key: String, progress: Progress, text: String) {
        self.claim = claim
        self.agent = agent
        self.label = label
        self.key = key
        self.progress = progress
        self.text = text
    }
}

public enum HandedLineReply: Equatable, Sendable {
    /// `isNew` is false when this AI already had the line.
    case handed(isNew: Bool)
    /// The person handed the same plan over again. Kept reviews still count.
    case resumed
    case recalled
    case paused
    case taken(TakenLine)
    case reported(ReportedLine)
}

public struct TakenLine: Equatable, Sendable {
    public var claim: String
    public var path: String
    /// Without its list marker and box, secrets blacked out.
    public var text: String
    /// The answer is already there: this was a retry.
    public var isFinished: Bool
    /// For a plan: the next step, or nil when there are no steps left.
    public var step: String?
    public var stepText: String?
}

public struct ReportedLine: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        case saved, waiting
        /// Taken out of the note, or not kept, by the person or by the AI.
        case withdrawn
    }

    public var path: String
    public var state: State
    /// The line as it reads now, when the person has reworded it since.
    public var reworded: String?
    public var isFinished: Bool
}

/// A line an AI might get, to look at its note before asking for it.
public struct HandedLinePlace: Equatable, Sendable {
    public var id: String
    public var path: String
}

/// Nothing changed. Holds no words of a note.
public enum HandedLineError: Error, Equatable, Sendable {
    // For the person.
    case notCheckbox
    case ticked
    /// The note isn't what was on the screen.
    case changed
    case permission
    case editing
    /// No AI may see the note.
    case notShared

    // For the AI. The first is the one answer for a line that never was,
    // another AI's, and one in a note that is private or gone.
    case noSuchLine
    case lineGone
    case finished
    case keyUsed
    case badText
    /// Only a password or key stands where the answer would go.
    case besideSecret

    case couldNotSave
}
