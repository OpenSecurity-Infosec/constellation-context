import Foundation

/// Stops waiting when time is up or the caller is cancelled, even for work
/// that can't be interrupted, such as a system framework drawing one page.
/// That work finishes on its own thread and its result is thrown away.
struct Deadline: Sendable {
    let end: ContinuousClock.Instant

    init(seconds: Double) { end = .now + .seconds(seconds) }
    private init(end: ContinuousClock.Instant) { self.end = end }

    var hasPassed: Bool { ContinuousClock.now >= end }

    func capped(seconds: Double) -> Deadline { Deadline(end: min(end, .now + .seconds(seconds))) }

    /// For work that blocks its thread.
    func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await wait { answer in
            DispatchQueue.global(qos: .userInitiated).async { answer.give(Result { try work() }) }
            return {}
        }
    }

    /// For async work, which is also told to stop.
    func runAsync<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await wait { answer in
            let task = Task.detached {
                do { answer.give(.success(try await work())) } catch { answer.give(.failure(error)) }
            }
            return { task.cancel() }
        }
    }

    private func wait<T: Sendable>(_ start: (Answer<T>) -> @Sendable () -> Void) async throws -> T {
        try Task.checkCancellation()
        guard !hasPassed else { throw HandoverError.tookTooLong }
        let answer = Answer<T>()
        let stop = start(answer)
        let timer = Task.detached {
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            answer.give(.failure(HandoverError.tookTooLong))
        }
        defer {
            timer.cancel()
            stop()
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
