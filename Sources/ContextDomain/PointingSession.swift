/// A local preview for one utterance on one unchanged page. The caller
/// supplies opaque hit-test IDs and times in milliseconds since boot. Only
/// sample during speech. Cancel on a page change, loss of focus or mute.
public struct PointingSession<Target: Hashable & Sendable>: Sendable {
    public enum Preview: Equatable, Sendable {
        case highlight(Target)
        case ask([Target])
    }

    private struct Rest: Sendable {
        let target: Target
        var first, last: Int
    }

    private var rests: [Rest] = []
    private var latest: Int?
    private var continuous = false
    private var active = true

    public init() {}

    public mutating func cancel() {
        active = false
        latest = nil
        rests.removeAll()
    }

    /// A stationary pointer still needs observations. A missed 100 ms
    /// interval breaks a rest, even if both hits are on the same object.
    public mutating func observe(_ target: Target?, at time: Int) {
        guard active else { return }
        guard time >= 0, time >= (latest ?? 0) else { return cancel() }
        if let latest, time - latest >= 100 { continuous = false }
        latest = time
        trim(at: time)
        guard let target else { continuous = false; return }
        if continuous, rests.last?.target == target {
            rests[rests.count - 1].last = time
        } else {
            // The number of events is bounded even with a stuck clock.
            guard rests.count < 1_024 else { return cancel() }
            rests.append(Rest(target: target, first: time, last: time))
        }
        continuous = true
    }

    private mutating func trim(at time: Int) {
        let cutoff = time - 10_000
        rests.removeAll { $0.last < cutoff }
        if !rests.isEmpty { rests[0].first = max(rests[0].first, cutoff) }
    }

    /// One result per pointing word, in spoken order. Never infer a hit
    /// from proximity alone. All observations are discarded on return.
    public mutating func finish(words: [Range<Int>], at now: Int) -> [Preview]? {
        defer { cancel() }
        guard active, let latest, now >= latest, (1...16).contains(words.count) else { return nil }
        trim(at: now)
        let held = rests.filter { $0.last - $0.first >= 150 }
        var result: [Preview] = [], previous = max(0, now - 10_000)
        for word in words {
            guard word.lowerBound >= previous, !word.isEmpty, word.upperBound <= latest else { return nil }
            previous = word.upperBound
            if let match = held.first(where: { $0.first <= word.lowerBound && $0.last >= word.upperBound }) {
                result.append(.highlight(match.target))
                continue
            }
            let middle = word.lowerBound + word.count / 2
            func distance(_ rest: Rest) -> Int { max(0, rest.first - middle, middle - rest.last) }
            var choices: [Target] = []
            for rest in held.sorted(by: { distance($0) < distance($1) }) where distance(rest) <= 750 {
                if !choices.contains(rest.target) { choices.append(rest.target) }
                if choices.count == 2 { break }
            }
            result.append(.ask(choices))
        }
        return result
    }
}
