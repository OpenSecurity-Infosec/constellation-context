import ContextDomain
import Foundation
import Synchronization

/// Something Context does again by itself. It knows what it reads and how to
/// do its work, and nothing of when: `RefreshPlanner` has the rules and
/// `RefreshRunner` follows them.
public protocol RefreshJob: Sendable {
    /// Also the name of its choices in the settings, `refresh.jobs.<id>`.
    var id: String { get }
    var title: String { get }
    /// What it reads and does, in one or two sentences.
    var about: String { get }
    /// Goes on after when it runs: "Sundays, from what you wrote that week".
    var detail: String? { get }
    var usesModel: Bool { get }
    /// What the person can choose from for when it runs, each at any hour.
    var times: [RefreshWhen] { get }

    /// False while there is nothing of it here, and then it has no row.
    func isThere() async -> Bool
    /// Whether a change to this file, relative to the vault, is one it waits
    /// for. An empty path stands for any file.
    func hears(_ path: String) -> Bool
    /// It changes a note of the person's.
    var changesNote: Bool { get }
    /// That note. Nil also when it can't be told yet.
    func note() async -> RefreshNote?

    /// Looks at what the work would read. No model is asked here.
    func read(_ question: RefreshQuestion) async throws -> RefreshReading
    /// Asks the meter whether this many tokens may be used now, and throws
    /// when not. Asked before anything is sent.
    func ask(_ tokens: Int) async throws
    /// Does the work as one step that can be taken back.
    func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone
}

extension RefreshJob {
    public var detail: String? { nil }
    public var changesNote: Bool { false }
    public func isThere() async -> Bool { true }
    public func hears(_ path: String) -> Bool { false }
    public func note() async -> RefreshNote? { nil }
    public func ask(_ tokens: Int) async throws {}
}

public struct RefreshNote: Equatable, Sendable {
    /// Relative to the vault. Nil when there is no such note yet.
    public var path: String?
    /// Changes in it that wait for the person's Keep.
    public var held = 0

    public init(path: String?, held: Int = 0) { (self.path, self.held) = (path, held) }
}

public struct RefreshQuestion: Sendable {
    public var now: Date
    /// What it has read before. Empty when it is to run although nothing changed.
    public var seen: RefreshSeen
    /// The most one run may use. 0 for a job that asks no model.
    public var maxTokens: Int
    /// When it last did its work, or first tried to when it never has. What is
    /// newer has not been read. Nil the first time.
    public var lastLooked: Date?

    public init(now: Date, seen: RefreshSeen = RefreshSeen(), maxTokens: Int = 0, lastLooked: Date? = nil) {
        (self.now, self.seen, self.maxTokens, self.lastLooked) = (now, seen, maxTokens, lastLooked)
    }
}

public struct RefreshReading: Sendable {
    public var inputs: [RefreshInput]
    /// The most tokens the work can take, prompt and answer.
    public var tokens = 0
    /// When the person last changed the note it writes in.
    public var editedAt: Date?
    /// What is left undone as things are now, for a run that finds nothing new.
    public var reason: RefreshReason?
    /// There is work left although nothing it reads has changed.
    public var hasWork: Bool
    /// What the job keeps for `run`, so that nothing is read twice.
    public var kept: (any Sendable)?

    public init(_ inputs: [RefreshInput], tokens: Int = 0, editedAt: Date? = nil, reason: RefreshReason? = nil, hasWork: Bool = false, kept: (any Sendable)? = nil) {
        (self.inputs, self.tokens, self.editedAt, self.reason, self.hasWork, self.kept) = (inputs, tokens, editedAt, reason, hasWork, kept)
    }
}

/// Counts what a run used, so that it is known also when it fails.
public final class RefreshSpent: Sendable {
    private let count = Mutex(0)
    public init() {}
    public var tokens: Int { count.withLock { $0 } }
    public func add(_ tokens: Int) { count.withLock { $0 += max(0, tokens) } }
}

public struct RefreshDone: Equatable, Sendable {
    public var changes: Int
    /// What was left for the person to do.
    public var reason: RefreshReason?

    public init(changes: Int, reason: RefreshReason? = nil) { (self.changes, self.reason) = (changes, reason) }
}

/// Why a job stops. Any other error counts as `.failed(.failed)`.
public enum RefreshStop: Error, Equatable, Sendable {
    case waits(until: Date, RefreshReason)
    case needsPerson(RefreshReason)
    case failed(RefreshReason)
    /// The person changed the note while it ran. Nothing went wrong: it starts
    /// again once they have left the note alone.
    case edited
}
