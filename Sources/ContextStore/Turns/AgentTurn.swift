import CryptoKit
import Foundation

/// The version of a note's file: the first 16 hex characters of the
/// SHA-256 of its bytes. `read_note` hands it out and an edit sends it back.
public enum NoteVersion {
    public static func of(_ bytes: some Sequence<UInt8>) -> String {
        String(fullHash(bytes).prefix(16))
    }

    static func isWellFormed(_ version: String) -> Bool {
        version.utf8.count == 16 && version.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func fullHash(_ bytes: some Sequence<UInt8>) -> String {
        SHA256.hash(data: Data(bytes)).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }
}

/// Where one sentence that a change adds is from.
public struct AgentSource: Codable, Equatable, Sendable {
    /// The added sentence it is about, as it stands in `replace`.
    public var about: String
    /// What to call it: `Tom, 14 minutes in`.
    public var title: String
    /// Its own words.
    public var words: String
    /// Path of the note they are in. Nil is the note that is changed.
    public var note: String?

    public init(about: String, title: String, words: String, note: String? = nil) {
        self.about = about
        self.title = title
        self.words = words
        self.note = note
    }
}

/// One replacement an AI asks for. `find` must occur exactly once.
public struct AgentReplacement: Codable, Equatable, Sendable {
    public var find: String
    public var replace: String
    public var why: String
    /// Only Context gives the two below, after it has looked them up itself:
    /// an AI outside can say neither where words are from nor which of two
    /// equal lines it means.
    ///
    /// Where the added words are from. Nil when nobody looked.
    public var from: [AgentSource]?
    /// The byte in the note of version `base` at which `find` starts, for
    /// words that stand there more than once.
    public var at: Int?

    public init(find: String, replace: String, why: String = "", from: [AgentSource]? = nil, at: Int? = nil) {
        self.find = find
        self.replace = replace
        self.why = why
        self.from = from
        self.at = at
    }

    var length: Int {
        // Scalars, because one Character can hold any number of accents.
        ([find, replace, why] + (from ?? []).flatMap { [$0.about, $0.title, $0.words, $0.note ?? ""] }).reduce(0) { $0 + $1.unicodeScalars.count }
    }
}

/// An AI's edit to one note. All its changes are accepted, or none are.
public struct AgentEditRequest: Codable, Equatable, Sendable {
    public static let maxChanges = 100
    public static let maxCharacters = 200_000

    /// Path inside the base vault, such as `Scratch/Findings.md`.
    public var path: String
    /// The `NoteVersion` the AI read.
    public var base: String
    public var changes: [AgentReplacement]
    /// Groups the edits of one piece of work, across notes.
    public var turn: String
    public var agent: String
    /// What the person asked for, in their words, when known.
    public var asked: String?
    /// What the AI says it did, in its words, when known. Stored as
    /// one clean line; the first one a turn gives stays.
    public var did: String?
    /// The AI says that more edits of this turn follow. Nil is no.
    public var more: Bool?

    public init(
        path: String, base: String, changes: [AgentReplacement],
        turn: String, agent: String, asked: String? = nil, did: String? = nil, more: Bool? = nil
    ) {
        self.path = path
        self.base = base
        self.changes = changes
        self.turn = turn
        self.agent = agent
        self.asked = asked
        self.did = did
        self.more = more
    }
}

/// Whether an AI is still at a turn. Only the AI knows, so it is open only
/// after an edit that said more would follow. An AI that dies says nothing,
/// so an open turn counts for `quiet` after its last edit and no longer.
public struct TurnProgress: Codable, Equatable, Sendable {
    public enum Ending: String, Codable, Sendable {
        /// By the AI's last edit, or its undo.
        case finished
        /// By the person. The turn takes no edit after that.
        case stopped
    }

    /// Long enough for an AI to think between two edits.
    public static let quiet: TimeInterval = 120

    public internal(set) var lastEdit: Date
    public internal(set) var ending: Ending?
}

/// What happens to an accepted edit. Always passed in by the caller, which
/// reads the person's setting; the engine has no default.
public enum AgentEditSaving: String, Codable, Equatable, Sendable {
    /// Wait in the vault's `.context/turns/` until the person keeps it.
    case hold
    /// Save now, undoable as part of the turn.
    case rightAway
}

/// A piece of work by one AI: every change it asked for, in any number of
/// notes, and what is needed to take the kept ones back. Stored as
/// `.context/turns/<id>.json`. Holds note text, so never log one.
public struct AgentTurn: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let agent: String
    public internal(set) var asked: String?
    /// What the AI says it did: a claim, not a fact. One clean line. Nil in
    /// records written before the field existed.
    public internal(set) var did: String?
    public let started: Date
    public internal(set) var changes: [AgentChange] = []
    /// Every save this turn made, oldest first.
    var saves: [TurnSave] = []
    /// What the last undo of each note took out, so that `redo` can put it
    /// back. Nil in records written before the field existed.
    var undone: [TurnUndo]?
    /// Nil in records written before the field existed: those are finished.
    public internal(set) var progress: TurnProgress?
    /// Note texts that `changes` and `saves` point into, by full hash.
    var texts: [String: Data] = [:]

    init(id: String, agent: String, asked: String?, started: Date) {
        self.id = id
        self.agent = agent
        self.asked = asked
        self.started = started
    }

    /// The notes this turn touches, in the order it touched them.
    public var paths: [String] {
        var seen = Set<String>()
        return changes.map(\.path).filter { seen.insert($0).inserted }
    }

    /// True when every change does nothing but add tags such as `#vpn`.
    public var onlyAddsTags: Bool { !changes.isEmpty && changes.allSatisfy(\.onlyAddsTags) }

    public var waiting: [AgentChange] { changes.filter { $0.state == .waiting } }
    /// The person pressed Stop.
    public var isStopped: Bool { progress?.ending == .stopped }

    /// When the turn stops counting as being written. Nil when it is over.
    public var quietAt: Date? {
        guard let progress, progress.ending == nil else { return nil }
        return progress.lastEdit.addingTimeInterval(TurnProgress.quiet)
    }

    /// Also not when its last edit lies far ahead: the clock was put back.
    public func isWriting(at now: Date) -> Bool {
        guard let quietAt else { return false }
        return abs(quietAt.timeIntervalSince(now) - TurnProgress.quiet) < TurnProgress.quiet
    }

    /// True while some saved change can still be taken back.
    public var canUndo: Bool { changes.contains { $0.state == .kept } }

    /// A single turn may save in many notes. Only the writes to this page
    /// order its Undo row. Older records have just the turn's start time.
    public func lastSave(of changes: Set<Int>) -> TimeInterval {
        saves.last { !changes.isDisjoint(with: $0.changes) }?.written ?? started.timeIntervalSince1970
    }
}

public struct AgentChange: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case waiting, kept, dropped, undone
    }

    /// Unique within its turn.
    public let id: Int
    public let path: String
    public let find: String
    public let replace: String
    public let why: String
    /// Nil when it doesn't say, and in records written before the field existed.
    public var from: [AgentSource]?
    public internal(set) var state: State
    /// Where `find` is, in one of the turn's texts.
    var spot: TextSpot
    /// Where its line is in others of them, up to its end there, for what waits
    /// there. Nil when it is in none, and in records written before the field
    /// existed.
    var lines: [TextSpot]?
    /// A plan reply depends on steps outside its insertion range. Keep the
    /// original digest even if another change has moved the insertion point.
    var exactBase: String?

    /// It leaves its words as they are and adds lines below them.
    var addsBelow: Bool {
        let added = replace.utf8.dropFirst(find.utf8.count)
        return replace.utf8.starts(with: find.utf8) && (added.first == 0x0A || added.starts(with: [0x0D, 0x0A]))
    }

    /// Something Context found that belongs below a line of the person's. It goes
    /// along with that line.
    var isFilledIn: Bool { from?.isEmpty == false && addsBelow }

    var onlyAddsTags: Bool {
        func parts(_ text: String) -> (words: [Substring], tags: [Substring]) {
            let all = text.split(whereSeparator: \.isWhitespace)
            func isTag(_ word: Substring) -> Bool {
                word.first == "#" && word.dropFirst().contains(where: \.isLetter)
                    && word.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || "-_/".contains($0) }
            }
            return (all.filter { !isTag($0) }, all.filter(isTag))
        }
        let old = parts(find), new = parts(replace)
        return old.words == new.words && new.tags.count > old.tags.count && Set(new.tags).isSuperset(of: old.tags)
    }
}

struct TextSpot: Codable, Equatable, Sendable {
    var text: String
    var start: Int
    var length: Int

    var range: Range<Int> { start..<(start + length) }
}

/// A note's saves that were taken back, and what is needed to put them back:
/// the note's text before the undo, and a proof of the text the undo wrote.
struct TurnUndo: Codable, Equatable, Sendable {
    var path: String
    var saves: [TurnSave]
    var changes: [Int]
    /// Full hash and size of what the undo wrote. Redo happens only while the
    /// file is still exactly that.
    var wrote: String
    var wroteSize: Int
    /// Key in `texts` of the note as it was before the undo.
    var from: String
}

/// One write to one note, with the edits that reverse it.
struct TurnSave: Codable, Equatable, Sendable {
    struct Inverse: Codable, Equatable, Sendable {
        var spot: TextSpot
        var original: Data
        var changes: [Int]
    }

    var path: String
    var changes: [Int]
    /// Full hash and size of the file this save replaced, to prove that
    /// `inverse` leads back to it and to notice a save that never happened.
    var before: String
    var beforeSize: Int
    /// All in the same text, which is what was written.
    var inverse: [Inverse]
    /// Fractional seconds, since the shared ISO date format loses them.
    var written: TimeInterval?

    var after: String? { inverse.first?.spot.text }
}
