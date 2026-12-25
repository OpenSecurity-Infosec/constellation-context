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

    /// `$13.41` from millionths of a dollar.
    static func dollars(micros: Int) -> String {
        String(format: "$%.2f", Double(micros) / 1_000_000)
    }

    /// Cost words for one sum: `about $13.41`, or the unknown-price
    /// line — never $0 for a sum with an unpriced row.
    static func costWords(micros: Int?) -> String {
        micros.map { "about \(dollars(micros: $0))" } ?? "some prices unknown"
    }

    static func percent(_ share: Double) -> Int {
        Int((share * 100).rounded())
    }

    /// The person's name for a job, as on the screens. An unknown raw
    /// job (a row from a newer build) keeps its stored name.
    static func jobTitle(raw: String) -> String {
        switch raw {
        case ModelJob.suggest.rawValue: "Suggest as I write"
        case ModelJob.fillIn.rawValue: "Fill in after a call"
        case ModelJob.livingNote.rawValue: "Notes that keep themselves current"
        case ModelJob.ask.rawValue: "Ask my notes"
        case ModelJob.read.rawValue: "Read pictures and scans"
        case ModelJob.embed.rawValue: "Find by meaning"
        case ModelJob.voice.rawValue: "Turn speech into text"
        case ModelJob.summarize.rawValue: "Summarize a note"
        default: raw
        }
    }

    /// One recent call, by job and outcome only. A question call
    /// reads "Answered a question": never the question's words.
    static func recentTitle(jobRaw: String, outcome: String?) -> String {
        let base = switch jobRaw {
        case ModelJob.suggest.rawValue: "Suggested a line"
        case ModelJob.fillIn.rawValue: "Filled in after a call"
        case ModelJob.livingNote.rawValue: "Updated a note that keeps itself current"
        case ModelJob.ask.rawValue: "Answered a question"
        case ModelJob.read.rawValue: "Read for a question"
        case ModelJob.embed.rawValue: "Searched by meaning"
        case ModelJob.voice.rawValue: "Turned speech into text"
        case ModelJob.summarize.rawValue: "Summarized a note"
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
    /// rounded up to a whole 10,000 step, never below 50,000.
    @MainActor
    static func chartMax(dayTokens: [Int], dailyLimit: Int) -> Int {
        let needed = max(dayTokens.max() ?? 0, dailyLimit, SettingsPanelModel.dailyLimitStep)
        let rounded = Int((Double(needed) / Double(SettingsPanelModel.dailyLimitStep)).rounded(.up)) * SettingsPanelModel.dailyLimitStep
        return max(rounded, 50_000)
    }
}
