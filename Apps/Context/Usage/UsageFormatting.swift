import ContextAI
import Foundation

/// Words and numbers for the Usage tab. Nothing here carries a
/// question's words, a note's title or text: job names and outcomes
/// only, from rows that hold ids and numbers.
enum UsageFormatting {
    /// `1,910,000`.
    static func full(_ tokens: Int) -> String {
        tokens.formatted(.number.grouping(.automatic))
    }

    /// Screen style: `1.91M`, `640k`, `86k`, `4.1k`, `999`.
    static func compact(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            return trimmed(Double(tokens) / 1_000_000, decimals: 2) + "M"
        }
        if tokens >= 1_000 {
            return trimmed(Double(tokens) / 1_000, decimals: 1) + "k"
        }
        return "\(tokens)"
    }

    private static func trimmed(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// `$13.41` from millionths of a dollar. A cost above zero but
    /// under one cent reads "less than $0.01", never "$0.00"; only a
    /// true zero cost reads "$0.00".
    static func dollars(micros: Int) -> String {
        if micros > 0, micros < 10_000 { return "less than $0.01" }
        return String(format: "$%.2f", Double(micros) / 1_000_000)
    }

    /// Cost words for one sum: `about $13.41`, or the unknown-price
    /// line — never $0 for a sum with an unpriced row.
    static func costWords(micros: Int?) -> String {
        micros.map { "about \(dollars(micros: $0))" } ?? "some prices unknown"
    }

    /// One job's price in a narrow column: `$4.10`, `<$0.01`, and `no price`
    /// where none is known (never a guess, never $0).
    static func jobCost(micros: Int?) -> String {
        guard let micros else { return "no price" }
        return micros > 0 && micros < 10_000 ? "<$0.01" : dollars(micros: micros)
    }

    /// One call's size: `4.0k`, `1.3k`, `86k`.
    static func callSize(_ tokens: Int) -> String {
        tokens >= 1_000 && tokens < 10_000 ? String(format: "%.1fk", Double(tokens) / 1_000) : compact(tokens)
    }

    /// What a person types for a size: `100000`, `100,000`, `100k`,
    /// `1.5M`. Nil for anything else (the field then keeps the saved value).
    static func tokens(from text: String) -> Int? {
        var t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: "")
        var factor = 1.0
        if t.hasSuffix("k") { factor = 1_000; t.removeLast() } else if t.hasSuffix("m") { factor = 1_000_000; t.removeLast() }
        guard let number = Double(t), number >= 0, number.isFinite else { return nil }
        let value = number * factor
        return value > Double(Int.max / 2) ? nil : Int(value.rounded())
    }

    static func percent(_ share: Double) -> Int {
        Int((share * 100).rounded())
    }

    /// The person's name for a job, as on the screens. An unknown raw
    /// job (a row from a newer build) keeps its stored name.
    static func jobTitle(raw: String) -> String {
        switch raw {
        case ModelJob.suggest.rawValue: "Suggest as I write"
        case ModelJob.fillIn.rawValue: "Write in a note"
        case ModelJob.livingNote.rawValue: "Notes that keep themselves current"
        case ModelJob.ask.rawValue: "Ask my notes"
        case ModelJob.read.rawValue: "Read pictures and scans"
        case ModelJob.embed.rawValue: "Find by meaning"
        case ModelJob.voice.rawValue: "Turn speech into text"
        case ModelJob.summarize.rawValue: "Summarize a note"
        case ModelJob.stretch.rawValue: "Stretch a paragraph"
        case ModelJob.lens.rawValue: "Look through a lens"
        case ModelJob.drop.rawValue: "Drop one thing on another"
        case ModelJob.offer.rawValue: "Offer the rest"
        case ModelJob.goBig.rawValue: "Try on a copy"
        case ModelJob.onCall.rawValue: "Cards beside you on a call"
        case ModelJob.style.rawValue: "How I write"
        default: raw
        }
    }

    /// One recent call, by job and outcome only. A question call
    /// reads "Answered a question": never the question's words.
    static func recentTitle(jobRaw: String, outcome: String?) -> String {
        let base = switch jobRaw {
        case ModelJob.suggest.rawValue: "Suggested a line"
        case ModelJob.fillIn.rawValue: "Wrote in a note"
        case ModelJob.livingNote.rawValue: "Updated a note that keeps itself current"
        case ModelJob.ask.rawValue: "Answered a question"
        case ModelJob.read.rawValue: "Read for a question"
        case ModelJob.embed.rawValue: "Searched by meaning"
        case ModelJob.voice.rawValue: "Turned speech into text"
        case ModelJob.summarize.rawValue: "Summarized a note"
        case ModelJob.stretch.rawValue: "Stretched a paragraph"
        case ModelJob.lens.rawValue: "Looked through a lens"
        case ModelJob.drop.rawValue: "Dropped one thing on another"
        case ModelJob.offer.rawValue: "Offered the rest"
        case ModelJob.goBig.rawValue: "Tried a change on a copy"
        case ModelJob.onCall.rawValue: "Put a card beside you on a call"
        case ModelJob.style.rawValue: "Learned how you write"
        default: jobTitle(raw: jobRaw)
        }
        switch outcome {
        case "taken": return base + ", taken"
        case "passed": return base + ", not taken"
        case "failed": return base + ", failed"
        case "cancelled": return base + ", didn't finish"
        default: return base
        }
    }

    /// Local time for a stored UTC timestamp, or the stored day when
    /// it cannot be read.
    static func timeString(at iso: String, day: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        guard let date = formatter.date(from: iso) else { return day }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Chart scale: at least the tallest day and the daily limit,
    /// rounded up to a whole 10,000 step, never below 50,000. Both
    /// inputs are clamped first, so `Int.max` cannot overflow the
    /// rounding multiplication.
    @MainActor
    static func chartMax(dayTokens: [Int], dailyLimit: Int) -> Int {
        let tallest = SettingsPanelModel.clampedTokenLimit(dayTokens.max() ?? 0)
        let needed = max(tallest, SettingsPanelModel.clampedTokenLimit(dailyLimit), SettingsPanelModel.dailyLimitStep)
        let rounded = Int((Double(needed) / Double(SettingsPanelModel.dailyLimitStep)).rounded(.up)) * SettingsPanelModel.dailyLimitStep
        return max(rounded, 50_000)
    }

    /// The scale a limit drag runs on, frozen when the drag starts:
    /// the chart scale plus a fifth of headroom above the line
    /// (whole 10,000 steps), so the line can also be dragged up. Freezing matters —
    /// a scale recomputed from the limit being dragged would move
    /// under the pointer and run away.
    @MainActor
    static func dragScale(dayTokens: [Int], dailyLimit: Int) -> Int {
        let top = chartMax(dayTokens: dayTokens, dailyLimit: dailyLimit), step = SettingsPanelModel.dailyLimitStep
        return top + max(1, top / 5 / step) * step
    }

    /// The daily limit at a drag height `y` points from the chart's
    /// top, on a frozen scale: snapped to 10,000 steps and never
    /// below one. 0 means no limit at all, which pulling the line
    /// down to the floor must not mean.
    @MainActor
    static func dailyLimit(atY y: Double, chartHeight: Double, scale: Int) -> Int {
        guard chartHeight > 0, scale > 0 else { return 0 }
        let fraction = min(max(1 - y / chartHeight, 0), 1)
        return max(SettingsPanelModel.dailyLimitStep, SettingsPanelModel.snappedDailyLimit(Int(fraction * Double(scale))))
    }

    /// The drag height of a limit line on a frozen scale; the
    /// inverse of `dailyLimit(atY:chartHeight:scale:)`.
    @MainActor
    static func limitY(forLimit tokens: Int, chartHeight: Double, scale: Int) -> Double {
        guard scale > 0 else { return chartHeight }
        let clamped = SettingsPanelModel.clampedTokenLimit(scale)
        return chartHeight * (1 - Double(SettingsPanelModel.clampedTokenLimit(tokens)) / Double(clamped))
    }

    /// Whether a drag that starts `startY` points from the chart's
    /// top picks up the limit. With a limit it must start within 12
    /// points of the line; with no limit there is no line to find,
    /// so a drag anywhere on the chart sets one.
    @MainActor
    static func dragStartsLimit(startY: Double, limit: Int, chartHeight: Double, scale: Int) -> Bool {
        guard limit > 0 else { return true }
        return abs(startY - limitY(forLimit: limit, chartHeight: chartHeight, scale: scale)) <= 12
    }
}
