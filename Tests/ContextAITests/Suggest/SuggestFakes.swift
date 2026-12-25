import ContextAI
import Foundation
import Testing

final class FakeClock: SuggestClock, @unchecked Sendable {
    private struct Sleeper {
        var id: UUID
        var deadline: Int64
        var continuation: CheckedContinuation<Void, Error>
    }
    private let lock = NSLock()
    private var now: Int64 = 0
    private var sleepers: [Sleeper] = []

    func nowMilliseconds() -> Int64 { lock.withLock { now } }
    var pendingSleepers: Int { lock.withLock { sleepers.count } }

    func sleep(milliseconds: Int) async throws {
        if Task.isCancelled { throw CancellationError() }
        let id = UUID()
        let deadline = nowMilliseconds() + Int64(max(0, milliseconds))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                var resumeCancelled = false
                var resumeNow = false
                lock.withLock {
                    if Task.isCancelled { resumeCancelled = true }
                    else if deadline <= now { resumeNow = true }
                    else { sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation)) }
                }
                if resumeCancelled { continuation.resume(throwing: CancellationError()) }
                else if resumeNow { continuation.resume() }
            }
        } onCancel: {
            var taken: Sleeper?
            lock.withLock {
                if let idx = sleepers.firstIndex(where: { $0.id == id }) { taken = sleepers.remove(at: idx) }
            }
            taken?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Move virtual time forward, waking every sleeper whose
    /// deadline has passed, in deadline order. Yields first so a
    /// sleeper task scheduled just before this call (the
    /// suggester's wait task, a timeout task, a transport delay)
    /// registers its deadline against the *old* virtual time,
    /// exactly as a real clock would measure from the call.
    @MainActor
    func advance(byMilliseconds ms: Int) async {
        for _ in 0..<50 { await Task.yield() }
        var due: [Sleeper] = []
        lock.withLock {
            now += Int64(max(0, ms))
            due = sleepers.filter { $0.deadline <= now }.sorted { $0.deadline < $1.deadline }
            sleepers.removeAll { $0.deadline <= now }
        }
        for s in due { s.continuation.resume() }
    }
}

final class FakeSuggestTransport: ModelTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private var _bodies: [Data] = []
    private var _concurrent = 0
    private var _maxConcurrent = 0
    private var _cancelled = 0
    var clock: FakeClock?
    var delayMilliseconds = 0
    var replyFor: @Sendable (Data, Int) -> String = { _, _ in " and then it worked" }

    var calls: Int { lock.withLock { _calls } }
    var bodies: [Data] { lock.withLock { _bodies } }
    var maxConcurrent: Int { lock.withLock { _maxConcurrent } }
    var cancelledCount: Int { lock.withLock { _cancelled } }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        let index = lock.withLock { () -> Int in
            let i = _calls; _calls += 1; _bodies.append(body); _concurrent += 1; _maxConcurrent = max(_maxConcurrent, _concurrent); return i
        }
        defer { lock.withLock { _concurrent -= 1 } }
        if delayMilliseconds > 0, let clock {
            do {
                try await clock.sleep(milliseconds: delayMilliseconds)
            } catch {
                lock.withLock { _cancelled += 1 }
                throw error
            }
        }
        try Task.checkCancellation()
        let payload: [String: Any] = ["choices": [["message": ["role": "assistant", "content": replyFor(body, index)]]]]
        return (200, try JSONSerialization.data(withJSONObject: payload))
    }
}

@MainActor
func waitUntil(_ label: String, _ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<20_000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("timed out waiting for \(label)")
    return false
}

func suggestClient(_ transport: FakeSuggestTransport, model: String = "test-model", gate: ModelGate? = nil) -> ModelClient {
    ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: model), apiKey: "test-key", transport: transport, gate: gate)
}
