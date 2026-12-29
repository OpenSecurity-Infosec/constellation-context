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

    public init(_ vault: LinkedVault, isInContext: Bool) {
        self.init(
            id: vault.id, name: vault.name, kind: vault.kind, tags: vault.tags ?? [], onlyForTags: vault.onlyForTags ?? false,
            isPaused: vault.isPaused ?? false, isInContext: isInContext)
    }

    /// By its written path only, so no disk is asked: one that is gone can take
    /// minutes to say so. `LinkedVaultSource` knows it for sure.
    public static func looksInside(_ vault: LinkedVault, _ base: URL) -> Bool {
        guard let path = vault.path else { return false }
        func parts(_ path: String) -> [Substring] {
            path.split(separator: "/").reduce(into: []) { if $1 == ".." { _ = $0.popLast() } else if $1 != "." { $0.append($1) } }
        }
        return parts(path).starts(with: parts(base.path))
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
        return onlyForTags && question(text).tags.isEmpty ? .noTag : nil
    }

    /// What this source is asked. Its own tags say whom to ask, and are not
    /// words to look for: a vault about clients need not write `#client` in
    /// every note. `#client` is typed as `#client`, `#client/acme` or
    /// `tag:client`, also in brackets, and of `#client/acme` the word `acme` is
    /// looked for. In quotes it is a word like any other.
    func question(_ text: String) -> (words: String, tags: [String]) {
        let own = tags.map(Self.plain).filter { !$0.isEmpty }
        var words: [String] = [], typed: [String] = []
        for token in IndexQuery.tokenize(text) where !token.text.isEmpty {
            let text = token.text.drop { "([{<“„‘'«".contains($0) }
            let isTag = text.hasPrefix("#"), isFilter = text.lowercased().hasPrefix("tag:")
            guard !token.isQuoted, isTag || isFilter, let (tag, known) = Self.typed(String(isFilter ? text.dropFirst("tag:".count) : text), among: own) else {
                words.append(IndexQuery.typed(token))
                continue
            }
            typed.append(tag)
            words += tag.dropFirst(known.count).split(separator: "/").map(String.init)
        }
        return (words.joined(separator: " "), typed)
    }

    /// The tag, and the one of its own that it is or is under.
    private static func typed(_ text: String, among own: [String]) -> (tag: String, own: String)? {
        let tag = plain(text)
        // "#client's" too, unless there is a tag like that.
        let ways = [tag] + ["'s", "’s"].filter(tag.hasSuffix).map { String(tag.dropLast($0.count)) }
        return ways.lazy.compactMap { way in own.filter { way == $0 || way.hasPrefix($0 + "/") }.max { $0.count < $1.count }.map { (way, $0) } }.first
    }

    private static func plain(_ tag: String) -> String {
        let name = IndexQuery.fold(tag).drop { $0 == "#" }
        // What a sentence puts behind a tag.
        return String(name.reversed().drop { ",.;:!?/)]}>”“’'»…".contains($0) }.reversed())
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
    /// It didn't look: its folder turned out to be in the Context vault, which
    /// finds its notes already.
    public var isInContext: Bool

    public init(hits: [SearchHit] = [], terms: [String] = [], unread: Int = 0, isInContext: Bool = false) {
        (self.hits, self.terms, self.unread, self.isInContext) = (hits, terms, unread, isInContext)
    }
}

/// What is in a source, without a question.
public struct SourceStanding: Equatable, Sendable {
    public var count: Int
    public var newest: Date?
    /// Folders that couldn't be looked into, so there may be more.
    public var unread: Int

    public init(count: Int, newest: Date?, unread: Int = 0) { (self.count, self.newest, self.unread) = (count, newest, unread) }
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

    public static func words(for error: any Error) -> String {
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
            // The clocks don't wait for the asking: whatever holds it up, it is
            // said in time.
            let asked = sources.map { source in
                let isDone = OSAllocatedUnfairLock(initialState: false)
                let clock = Task(priority: .userInitiated) {
                    guard (try? await wait(limit)) != nil else { return }
                    isDone.withLock { if !$0 { stream.yield(.late(source.card.id)) } }
                }
                return (source: source, isDone: isDone, clock: clock)
            }
            // Behind the search of the Context vault, which nobody waits longer
            // for because of these.
            let work = Task(priority: .utility) {
                await withTaskGroup(of: Void.self) { group in
                    for (source, isDone, clock) in asked {
                        group.addTask {
                            await one(source, text, isDone, stream)
                            clock.cancel()
                        }
                    }
                }
                stream.finish()
            }
            stream.onTermination = { _ in
                work.cancel()
                asked.forEach { $0.clock.cancel() }
            }
        }
    }

    private func one(_ source: any KnowledgeSource, _ text: String, _ isDone: OSAllocatedUnfairLock<Bool>, _ stream: AsyncStream<Event>.Continuation) async {
        let id = source.card.id, began = now()
        let answer: Event
        do { answer = .answered(id, try await source.find(text), took: now() - began) } catch {
            answer = .failed(id, SourceTrouble.words(for: error))
        }
        // Nobody listens any more, or it stopped because of that.
        guard !Task.isCancelled else { return }
        isDone.withLock { $0 = true; stream.yield(answer) }
    }
}
