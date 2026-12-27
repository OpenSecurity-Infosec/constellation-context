import ContextMeter
import Foundation

/// "Last 30 days" on the Writing tab: how many suggestions were taken, by
/// model, and whether another model should be asked first. Pure.
struct WriterRecord: Equatable, Sendable {
    struct Model: Equatable, Sendable {
        var id: String
        var taken: Int
        var shown: Int
        var share: Double { shown > 0 ? Double(taken) / Double(shown) : 0 }
    }

    /// The most taken first.
    var models: [Model] = []
    /// How much of what was taken is still there, from 0 to 1.
    var kept: Double?

    static let days = 30
    /// So many of each model's lines must have been seen before one is called better.
    static let enough = 50

    init(rows: [UsageRow] = [], kept: Double? = nil) {
        var count: [String: Model] = [:]
        for row in rows where row.jobRaw == "suggest" {
            guard let outcome = row.outcome.flatMap(SuggestionOutcome.init(rawValue:)) else { continue }
            var model = count[row.model] ?? Model(id: row.model, taken: 0, shown: 0)
            model.shown += 1
            if outcome == .taken { model.taken += 1 }
            count[row.model] = model
        }
        models = count.values.sorted { ($1.share, $1.shown, $0.id) < ($0.share, $0.shown, $1.id) }
        self.kept = kept
    }

    var shown: Int { models.reduce(0) { $0 + $1.shown } }
    var taken: Int { models.reduce(0) { $0 + $1.taken } }

    private static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    var line: String {
        guard shown > 0 else { return "No suggestion has shown yet." }
        let start = "You took \(Self.percent(Double(taken) / Double(shown))) of suggestions"
        guard taken > 0, let kept else { return start + "." }
        let end = kept >= 0.6 ? "kept most" : kept >= 0.3 ? "kept about half" : "changed most"
        return "\(start) and \(end) of the words."
    }

    /// "Muse 31%, Opus 24%, GPT 15%".
    var byModel: String { models.prefix(4).map { "\(Self.shortName($0.id)) \(Self.percent($0.share))" }.joined(separator: ", ") }

    static func shortName(_ id: String) -> String {
        switch id {
        case "muse-ember-1.1": "Muse"
        case "claude-opus-5-6": "Opus"
        case "claude-sonnet-5-6": "Sonnet"
        case "gpt-6.1-terra": "GPT"
        default: WriterSettingsMap.displayName(id)
        }
    }

    /// The model to offer as the first one: each in the order was seen often
    /// enough, one is taken more than the first, and the person was not asked
    /// about it before. It is only ever offered.
    func better(than order: [String], offered: Set<String>) -> String? {
        let known = order.compactMap { id in models.first { $0.id == id } }
        guard order.count > 1, known.count == order.count, known.allSatisfy({ $0.shown >= Self.enough }),
              let best = known.max(by: { $0.share < $1.share }), let first = known.first,
              best.id != first.id, best.share > first.share, !offered.contains(best.id) else { return nil }
        return best.id
    }
}
