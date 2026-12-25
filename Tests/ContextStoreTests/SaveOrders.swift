import Foundation

/// Runs programs that share files in every order their disk steps can take.
///
/// Each program is a closure on a thread of its own that calls `step` before
/// anything the others could notice. Only one runs at a time, and which one
/// goes on at a step is what is tried: first the orders in which nobody is
/// interrupted, then those with one interruption, and so on. So the first
/// order that fails is one of the simplest.
struct SaveOrders {
    typealias Step = @Sendable (String) -> Void
    typealias Program = @Sendable (@escaping Step) -> Void

    /// Everything one run needs. `verdict` is asked when all are done and says
    /// what went wrong, or nil.
    struct Run {
        var programs: [Program]
        var verdict: () -> String?
    }

    struct Failure: CustomStringConvertible {
        var what: String, order: [String], interruptions: Int
        var description: String { "\(what) after \(interruptions) interruptions:\n" + order.joined(separator: "\n") }
    }

    struct Result {
        var runs = 0
        var failures: [Failure] = []
        /// Whether every order with so many interruptions was tried.
        var isComplete = true
    }

    private final class Stage: @unchecked Sendable {
        enum State: Equatable { case running, waiting(String), done }
        let condition = NSCondition()
        var states: [State], turn: Int?

        init(_ count: Int) { states = Array(repeating: .running, count: count) }

        func step(_ who: Int, _ name: String) {
            condition.withLock {
                states[who] = .waiting(name)
                condition.broadcast()
                while turn != who { condition.wait() }
                turn = nil
            }
        }

        func finish(_ who: Int) {
            condition.withLock {
                states[who] = .done
                condition.broadcast()
            }
        }

        /// Who can go on, and with what, once nobody runs. Empty at the end.
        func ready() -> [(who: Int, name: String)] {
            condition.withLock {
                while states.contains(.running) { condition.wait() }
                return states.enumerated().compactMap { who, state in
                    if case .waiting(let name) = state { (who, name) } else { nil }
                }
            }
        }

        func go(_ who: Int) {
            condition.withLock {
                states[who] = .running
                turn = who
                condition.broadcast()
            }
        }
    }

    /// `prefix` says who goes on at the first steps; after that nobody is
    /// interrupted.
    private static func play(_ run: Run, _ prefix: [Int]) -> [(ready: [Int], who: Int, name: String)] {
        let stage = Stage(run.programs.count)
        for (who, program) in run.programs.enumerated() {
            Thread.detachNewThread {
                stage.step(who, "start")
                program { stage.step(who, $0) }
                stage.finish(who)
            }
        }
        var trace: [(ready: [Int], who: Int, name: String)] = []
        while true {
            let ready = stage.ready()
            guard let first = ready.first else { return trace }
            let wanted = trace.count < prefix.count ? prefix[trace.count] : trace.last?.who
            let next = ready.first { $0.who == wanted } ?? first
            trace.append((ready.map(\.who), next.who, next.name))
            stage.go(next.who)
        }
    }

    /// Tries all orders with up to `interruptions`, or `limit` of them, spread
    /// evenly over those with the most.
    static func all(interruptions: Int, limit: Int = .max, stopAtFirst: Bool = true, _ make: () throws -> Run) rethrows -> Result {
        var result = Result(), level: [[Int]] = [[]]
        for cost in 0...interruptions {
            var next: [[Int]] = []
            while let prefix = level.popLast() {
                if result.runs >= limit {
                    result.isComplete = false
                    return result
                }
                let run = try make(), trace = play(run, prefix)
                result.runs += 1
                if let what = run.verdict() {
                    result.failures.append(Failure(what: what, order: trace.map { "\($0.who): \($0.name)" }, interruptions: cost))
                    if stopAtFirst { return result }
                }
                for at in prefix.count..<trace.count {
                    let before = at == 0 ? nil : trace[at - 1].who
                    for other in trace[at].ready where other != trace[at].who {
                        let order = trace[..<at].map(\.who) + [other]
                        if before.map(trace[at].ready.contains) == true, before != other { next.append(order) } else { level.append(order) }
                    }
                }
            }
            level = next
        }
        return result
    }

    /// Orders by chance, for scenes with too many of them.
    static func some(_ runs: Int, seed: UInt64, _ make: () throws -> Run) rethrows -> Result {
        var result = Result(isComplete: false), state = seed | 1
        for _ in 0..<runs {
            let run = try make()
            let prefix = (0..<200).map { _ -> Int in
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                return Int((state >> 20) % UInt64(run.programs.count))
            }
            let trace = play(run, prefix)
            result.runs += 1
            if let what = run.verdict() {
                let turns = zip(trace, trace.dropFirst()).filter { $0.who != $1.who }.count
                result.failures.append(Failure(what: what, order: trace.map { "\($0.who): \($0.name)" }, interruptions: turns))
            }
        }
        return result
    }
}
