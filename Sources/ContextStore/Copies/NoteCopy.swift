import Foundation

/// Something an AI tried on a copy: the files it changed, over the real vault.
/// Nothing in the vault is touched by it. It holds note text, so never log one,
/// and no AI gets it as a note.
public struct NoteCopy: Codable, Equatable, Sendable, Identifiable {
    /// From then on it is offered for clean-up. It never goes by itself.
    public static let lifetime: TimeInterval = 14 * 24 * 60 * 60

    public let id: String
    /// What the person asked for, in a few words.
    public var name: String
    public var ask: String
    /// Who made it, as the person reads it.
    public var agent: String
    public var made: Date
    /// When the person last said to keep it, though it is old.
    public var kept: Date?
    public var files: [CopiedFile]

    public init(id: String = UUID().uuidString.lowercased(), name: String, ask: String, agent: String, made: Date, files: [CopiedFile]) {
        (self.id, self.name, self.ask, self.agent, self.made, self.files) = (id, name, ask, agent, made, files)
    }

    public func isOld(at now: Date) -> Bool { now.timeIntervalSince(max(made, kept ?? made)) > Self.lifetime }

    public func file(_ path: String) -> CopiedFile? { files.first { $0.path == path } }
}

/// One changed file of a copy.
public struct CopiedFile: Codable, Equatable, Sendable {
    /// Relative to the vault. Follows a note that is renamed in Context.
    public internal(set) var path: String
    /// SHA-256 of `original`.
    public let base: String
    /// The note as it was when the copy was made.
    public let original: String
    /// The same with what the AI made of it.
    public let changed: String

    public init(path: String, original: String, changed: String) {
        (self.path, self.original, self.changed) = (path, original, changed)
        base = NoteVersion.fullHash(original.utf8)
    }

    var isWhole: Bool { NoteVersion.fullHash(original.utf8) == base }

    public var originalPieces: NotePieces { NotePieces(original) }
    public var changedPieces: NotePieces { NotePieces(changed, titled: originalPieces.hasTitle) }
}

/// Where a piece goes in the note.
public enum CopyPlace: Equatable, Sendable {
    /// In the place of the note's own version of it. One the note doesn't have
    /// goes behind the piece it follows in the copy.
    case own
    /// Above the piece of the note that says this, the one closest to `near`
    /// where more than one does. If none does any more, `own`.
    case above(words: String, near: Int = 0)
    /// Below everything.
    case end
}

/// What a piece, or all of them, did to the note.
public struct CopyTaken: Equatable, Sendable {
    public let path: String
    /// The note's whole text before and after, with LF.
    public let before, after: String
    /// The same with the line ends the file has.
    let fileBefore, fileAfter: String
    /// The person had changed the same words since the copy was made. Theirs
    /// are all still there.
    public let keptYours: Bool
    /// Lines with a password stayed, which the AI never saw.
    public let keptHidden: Bool
}

/// Everything that happens to copies, and the one way their pieces get into a
/// note. Goes through `Workspace.apply` like every other change.
public enum CopyCommand: Equatable, Sendable {
    /// Keeps a copy, or keeps it once more after a change to it.
    case keep(NoteCopy)
    /// The vault's notes are what they were.
    case throwAway(ids: [String])
    /// Gives back `CommandResult.taken`. `piece` counts them as `CopyPieces`
    /// cuts them, at `cut` when the person saw them cut there.
    case take(copy: String, path: String, piece: Int, at: CopyPlace, cut: Int? = nil)
    case takeAll(copy: String, path: String)
    /// Undoes a take. What the person wrote since stays; where that is in the
    /// same place nothing happens and it throws `WorkspaceError.changedSince`.
    /// Gives back `CommandResult.taken` too, and undoing that is a redo.
    case putBack(CopyTaken)
}

public enum CopyError: Error, Equatable, Sendable {
    case noSuchCopy
    /// The note says all of it already.
    case nothingToTake
    case couldNotSave
}
