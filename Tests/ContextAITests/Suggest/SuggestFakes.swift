@testable import ContextAI
import Foundation
import Testing

/// Wakes a waiting test when something has happened, so that it neither
/// polls nor watches the time.
final class Signal: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// How often it has been sent.
    var now: Int { lock.withLock { count } }

    func send() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            count += 1
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        for c in all { c.resume() }
    }
    /// Returns at once if it was sent since `seen`, or when cancelled.
    func next(after seen: Int) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                let isOver = lock.withLock { () -> Bool in
                    if count != seen || Task.isCancelled { return true }
                    waiting[id] = c
                    return false
                }
                if isOver { c.resume() }
            }
        } onCancel: { lock.withLock { waiting.removeValue(forKey: id) }?.resume() }
    }
}

/// Things a test holds up until it says so, or until the waiting task is
/// cancelled.
final class Held: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]
    private let changed: Signal
    init(_ changed: Signal) { self.changed = changed }
    var count: Int { lock.withLock { waiting.count } }

    func wait(_ id: UUID = UUID()) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let isCancelled = lock.withLock { () -> Bool in
                    if Task.isCancelled { return true }
                    waiting[id] = c
                    return false
                }
                if isCancelled { c.resume(throwing: CancellationError()) } else { changed.send() }
            }
        } onCancel: {
            lock.withLock { waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }
    func release(_ id: UUID) { lock.withLock { waiting.removeValue(forKey: id) }?.resume() }
    func releaseAll() {
        for c in lock.withLock({ let all = Array(waiting.values); waiting = [:]; return all }) { c.resume() }
    }
}

/// A clock the test moves.
final class FakeClock: SuggestClock, @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0
    private var due: [UUID: Int] = [:]
    let changed = Signal()
    let held: Held
    init() { held = Held(changed) }

    func sleep(milliseconds: Int) async throws {
        let id = UUID()
        lock.withLock { due[id] = now + milliseconds }
        defer { lock.withLock { due[id] = nil } }
        try await held.wait(id)
    }
    /// The next moment anything is due, up to `limit`, then wakes it.
    /// Returns false when nothing is due any more.
    fileprivate func step(to limit: Int) -> Bool {
        let ids = lock.withLock { () -> [UUID] in
            guard let next = due.values.min(), next <= limit else { now = max(now, limit); return [] }
            now = max(now, next)
            return due.filter { $0.value <= next }.map(\.key)
        }
        for id in ids { held.release(id) }
        return !ids.isEmpty
    }
    var time: Int { lock.withLock { now } }
}

final class FakeTransport: ModelTransport, @unchecked Sendable {
    struct Call: Sendable { var system, page: String; var cap: Int?; var reply: String }
    private let lock = NSLock()
    private var _calls: [Call] = [], open = 0, _mostOpen = 0, _cancelled = 0
    let clock: FakeClock
    var delay = 0
    /// How long a cancelled request goes on before it ends.
    var endsLateBy = 0
    var reply: @Sendable (Int) -> String = { _ in "and then it worked" }
    /// Runs on the main thread when a request arrives.
    var onCall: (@MainActor @Sendable () -> Void)?
    init(_ clock: FakeClock) { self.clock = clock }

    var calls: [Call] { lock.withLock { _calls } }
    var mostOpen: Int { lock.withLock { _mostOpen } }
    var cancelled: Int { lock.withLock { _cancelled } }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        try Task.checkCancellation() // As URLSession does.
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        let messages = json["messages"] as? [[String: String]] ?? []
        let text = lock.withLock { () -> String in
            let text = reply(_calls.count)
            _calls.append(Call(system: messages.first?["content"] ?? "", page: messages.last?["content"] ?? "",
                               cap: json["max_completion_tokens"] as? Int, reply: text))
            open += 1; _mostOpen = max(_mostOpen, open)
            return text
        }
        defer { lock.withLock { open -= 1 } }
        await onCall?()
        if delay > 0 {
            do { try await clock.sleep(milliseconds: delay) } catch {
                lock.withLock { _cancelled += 1 }
                if endsLateBy > 0 { await Task.detached { [clock, endsLateBy] in try? await clock.sleep(milliseconds: endsLateBy) }.value }
                throw error
            }
        }
        return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]]))
    }
}

@MainActor final class Flag { var on: Bool; init(_ on: Bool) { self.on = on } }

/// A suggester with a fake clock, one fake model or more, and a text.
@MainActor final class Desk {
    let clock = FakeClock()
    let models: [FakeTransport]
    let mayRead = Flag(true)
    /// Holds up the meter's decision when `holdsGate` is set.
    let gateHeld: Held
    let s: Suggester
    var usage: [UsageRecord] { records.all }
    private let records = Records()

    final class Records: @unchecked Sendable {
        private let lock = NSLock(); private var r: [UsageRecord] = []
        var all: [UsageRecord] { lock.withLock { r } }
        func add(_ x: UsageRecord) { lock.withLock { r.append(x) } }
    }

    init(models count: Int = 1, reply: String? = nil, delay: Int = 0, settings: SuggestSettings = SuggestSettings(),
         gate: ModelGate? = nil, holdsGate: Bool = false, parts: SuggestParts = SuggestParts()) {
        let gateHeld = Held(clock.changed)
        self.gateHeld = gateHeld
        let holds: ModelGate = { _, _, _, _ in try await gateHeld.wait(); return nil }
        let gate = holdsGate ? holds : gate
        let clock = clock, mayRead = mayRead, records = records
        models = (0..<count).map { _ in
            let t = FakeTransport(clock); t.delay = delay
            if let reply { t.reply = { _ in reply } }
            return t
        }
        s = Suggester(clients: models.enumerated().map { i, t in
            ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid")!, model: "m\(i + 1)"), apiKey: "k",
                        transport: t, usageSink: { records.add($0) }, gate: gate)
        }, settings: settings, clock: clock, mayRead: { mayRead.on }, isBlackedOut: { $0.contains("▮") }, parts: { parts })
        s.unfinishedTasksChanged = { [changed = clock.changed] in changed.send() }
    }

    var model: FakeTransport { models[0] }
    var shown: String? { s.shown?.text }

    func write(_ before: String, _ after: String = "", selected: Int = 0, composing: Bool = false) {
        s.update(text: NSMutableString(string: before + after),
                 selection: NSRange(location: (before as NSString).length, length: selected), isComposing: composing)
    }
    /// Until every task of the suggester has ended or is being held. Has
    /// no limit of its own: the suites' `timeLimit` ends a real hang.
    func settle() async {
        while !Task.isCancelled {
            let seen = clock.changed.now
            if s.unfinishedTasks <= clock.held.count + gateHeld.count { return }
            await clock.changed.next(after: seen)
        }
    }
    func pass(_ milliseconds: Int) async {
        let end = clock.time + milliseconds
        await settle()
        while clock.step(to: end) { await settle() }
    }
}
