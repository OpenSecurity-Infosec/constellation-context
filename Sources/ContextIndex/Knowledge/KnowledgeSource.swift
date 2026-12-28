import ContextVault
import Foundation
import os

/// One place that knows something: the Context vault, or a vault linked to it.
/// What is shown of it, and when ⌘K asks it.
public struct SourceCard: Identifiable, Equatable, Sendable {
    /// Why a source is left out of a search.
    public enum Skip: Equatable, Sendable {
        case paused
        /// It is asked only for its tags, and none of them was typed.
        case noTag
        /// The folder is in the Context vault, which finds its notes already.
        case inContext
    }

    public let id: String
    public var name: String
    /// Nil for the Context vault itself.
    public var kind: VaultKind?
    /// Each with its `#`.
    public var tags: [String]
    public var onlyForTags: Bool
    public var isPaused: Bool
    public var isInContext: Bool

    /// The Context vault's.
    public static let contextID = "context"
    public static let context = SourceCard(id: contextID, name: "Context vault", kind: nil)

    public init(id: String, name: String, kind: VaultKind?, tags: [String] = [], onlyForTags: Bool = false, isPaused: Bool = false, isInContext: Bool = false) {
        (self.id, self.name, self.kind, self.tags) = (id, name, kind, tags)
        (self.onlyForTags, self.isPaused, self.isInContext) = (onlyForTags, isPaused, isInContext)
    }

    /// - Parameter base: the Context vault's folder.
    public init(_ vault: LinkedVault, base: URL) {
        self.init(
            id: vault.id, name: vault.name, kind: vault.kind, tags: vault.tags ?? [], onlyForTags: vault.onlyForTags ?? false,
            isPaused: vault.isPaused ?? false, isInContext: vault.path.map { Self.isInside($0, base.path) } ?? false)
    }

    /// Where it is, in a few words.
    public var place: String {
        switch kind {
        case .anytype: "Anytype on this Mac"
        case .obsidian: "Obsidian vault on this Mac"
        case nil: "Your notes on this Mac"
        }
    }

    /// Nil when it is asked.
    public func skip(_ text: String) -> Skip? {
        if isPaused { return .paused }
        if isInContext { return .inContext }
        return onlyForTags && !hasTag(in: text) ? .noTag : nil
    }

    /// `#client` is typed as `#client`, `#client/acme` or `tag:client`.
    private func hasTag(in text: String) -> Bool {
        let own = tags.map(Self.plain).filter { !$0.isEmpty }
        return IndexQuery.tokenize(text).contains { token in
            guard token.text.hasPrefix("#") || token.text.lowercased().hasPrefix("tag:") else { return false }
            let typed = Self.plain(token.text.hasPrefix("#") ? token.text : String(token.text.dropFirst("tag:".count)))
            return own.contains { typed == $0 || typed.hasPrefix($0 + "/") }
        }
    }

    private static func plain(_ tag: String) -> String {
        let name = IndexQuery.fold(tag).drop { $0 == "#" }
        // What a sentence puts behind a tag.
        return String(name.reversed().drop { ",.;:!?/".contains($0) }.reversed())
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        func real(_ path: String) -> String { VaultFolder.realPath(URL(fileURLWithPath: path)) ?? URL(fileURLWithPath: path).standardizedFileURL.path }
        let (path, folder) = (real(path), real(folder))
        return path == folder || path.hasPrefix(folder + "/")
    }
}

/// What a source found. `hits` name a note as the source does: a path in its
/// folder, or an Anytype object.
public struct SourceAnswer: Equatable, Sendable {
    public var hits: [SearchHit]
    /// The words that were looked for.
    public var terms: [String]
    /// Notes and folders that couldn't be read, so something may be missing.
    public var unread: Int

    public init(hits: [SearchHit] = [], terms: [String] = [], unread: Int = 0) { (self.hits, self.terms, self.unread) = (hits, terms, unread) }
}

/// Something ⌘K can ask. For the person's own screen only: an answer can hold
/// private notes, and nothing hands it to an AI.
public protocol KnowledgeSource: Sendable {
    var card: SourceCard { get }
    /// Throws when it can't answer. An empty answer means it looked.
    func find(_ text: String) async throws -> SourceAnswer
}

/// A search it can't do, or a place that isn't there, in words for the person.
public struct SourceTrouble: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }

    static func words(for error: any Error) -> String {
        switch error {
        case let error as SourceTrouble: error.message
        case let error as VaultError: error.message
        case let error as IndexError: error.message
        default: "Something went wrong there."
        }
    }
}

/// Asks many sources the same question at the same time. None waits for
/// another, and each one is heard of again: with an answer, a trouble, or that
/// it is late.
public struct SourceAsker: Sendable {
    public enum Event: Equatable, Sendable {
        case answered(String, SourceAnswer, took: Duration)
        case failed(String, String)
        /// The time is up. If it does answer this same question, that comes
        /// after it.
        case late(String)

        public var source: String {
            switch self {
            case .answered(let id, _, _), .failed(let id, _), .late(let id): id
            }
        }
    }

    public static let standardLimit = Duration.milliseconds(2_500)
    public let limit: Duration
    private let wait: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> ContinuousClock.Instant

    /// Tests give it a clock of their own.
    public init(
        limit: Duration = standardLimit, wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        (self.limit, self.wait, self.now) = (limit, wait, now)
    }

    /// Ends when each of them has answered or failed. Letting go of the stream
    /// stops them all, and nothing comes any more.
    public func ask(_ text: String, _ sources: [any KnowledgeSource]) -> AsyncStream<Event> {
        AsyncStream { stream in
            // Behind the search of the Context vault, which nobody waits longer
            // for because of these.
            let work = Task(priority: .utility) {
                await withTaskGroup(of: Void.self) { group in
                    for source in sources { group.addTask { await one(source, text, stream) } }
                }
                stream.finish()
            }
            stream.onTermination = { _ in work.cancel() }
        }
    }

    private func one(_ source: any KnowledgeSource, _ text: String, _ stream: AsyncStream<Event>.Continuation) async {
        let id = source.card.id, began = now()
        let isDone = OSAllocatedUnfairLock(initialState: false)
        let clock = Task {
            guard (try? await wait(limit)) != nil else { return }
            isDone.withLock { if !$0 { stream.yield(.late(id)) } }
        }
        defer { clock.cancel() }
        let answer: Event
        do { answer = .answered(id, try await source.find(text), took: now() - began) } catch {
            answer = .failed(id, SourceTrouble.words(for: error))
        }
        // Nobody listens any more, or it stopped because of that.
        guard !Task.isCancelled else { return }
        isDone.withLock { $0 = true; stream.yield(answer) }
    }
}
