import Foundation

/// Stops waiting when time is up or the caller is cancelled, even for work
/// that can't be interrupted, such as a system framework drawing one page.
/// That work finishes on its own thread and its result is thrown away.
/// Only so much of it may pile up: see `AbandonedWork`.
struct Deadline: Sendable {
    let end: ContinuousClock.Instant
    let abandoned: AbandonedWork

    init(seconds: Double, abandoned: AbandonedWork) {
        self.init(end: .now + .seconds(seconds), abandoned: abandoned)
    }

    private init(end: ContinuousClock.Instant, abandoned: AbandonedWork) {
        self.end = end
        self.abandoned = abandoned
    }

    var hasPassed: Bool { ContinuousClock.now >= end }

    func capped(seconds: Double) -> Deadline { Deadline(end: min(end, .now + .seconds(seconds)), abandoned: abandoned) }

    /// For work that blocks its thread.
    func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await wait { answer, ended in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try work() }
                ended()
                answer.give(result)
            }
            return {}
        }
    }

    /// For async work, which is also told to stop.
    func runAsync<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await wait { answer, ended in
            let task = Task.detached {
                let result: Result<T, any Error>
                do { result = .success(try await work()) } catch { result = .failure(error) }
                ended()
                answer.give(result)
            }
            return { task.cancel() }
        }
    }

    private func wait<T: Sendable>(_ start: (Answer<T>, @escaping @Sendable () -> Void) -> @Sendable () -> Void) async throws -> T {
        try Task.checkCancellation()
        guard !hasPassed else { throw HandoverError.tookTooLong }
        let piece = try abandoned.begin()
        let answer = Answer<T>()
        let stop = start(answer) { abandoned.ended(piece) }
        let timer = Task.detached {
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            answer.give(.failure(HandoverError.tookTooLong))
        }
        defer {
            timer.cancel()
            stop()
            abandoned.left(piece)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { answer.wait($0) }
        } onCancel: {
            answer.give(.failure(CancellationError()))
        }
    }

    /// The first result wins.
    private final class Answer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<T, any Error>?
        private var waiting: CheckedContinuation<T, any Error>?

        func give(_ new: Result<T, any Error>) {
            let resume: CheckedContinuation<T, any Error>? = lock.withLock {
                guard result == nil else { return nil }
                result = new
                defer { waiting = nil }
                return waiting
            }
            resume?.resume(with: new)
        }

        func wait(_ continuation: CheckedContinuation<T, any Error>) {
            let ready: Result<T, any Error>? = lock.withLock {
                if result == nil { waiting = continuation }
                return result
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}

/// Counts work that nobody waits for any more. Past the limit nothing new
/// starts until some of it ends, so slow files can't fill the Mac's memory by
/// being asked for again and again.
public final class AbandonedWork: @unchecked Sendable {
    /// Every tool in this process counts together.
    public static let shared = AbandonedWork()
    static let limit = 2

    private let lock = NSLock()
    private var next = 0
    private var running: Set<Int> = []
    private var left: Set<Int> = []

    public init() {}

    /// `contextctl` answers one request at a time, so at most one piece can
    /// be given up on between two calls, and the limit holds exactly.
    func begin() throws -> Int {
        try lock.withLock {
            guard left.count < Self.limit else { throw HandoverError.busy }
            next += 1
            running.insert(next)
            return next
        }
    }

    func ended(_ piece: Int) {
        lock.withLock {
            running.remove(piece)
            left.remove(piece)
        }
    }

    /// The caller has gone. It is only abandoned if it hasn't ended.
    func left(_ piece: Int) {
        lock.withLock { if running.contains(piece) { left.insert(piece) } }
    }
}
