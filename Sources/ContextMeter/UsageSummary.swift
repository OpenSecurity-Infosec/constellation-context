import Foundation

/// One local day's token total (`tokens_in + tokens_out` summed over
/// the rows stamped with that day). Rows are stamped with the local
/// day a call *started* on, so grouping by the day string keeps sums
/// equal to the rows over midnight, a time-zone change and a clock
/// change: a later change of zone never re-stamps a stored row.
public struct UsageDayTotal: Equatable, Sendable {
    public var day: String
    public var tokens: Int

    public init(day: String, tokens: Int) {
        self.day = day
        self.tokens = tokens
    }
}

/// One job's month totals. `costMicros` is nil whenever any row in
/// the sum is unpriced: an unknown price is never shown as $0.
public struct UsageJobTotal: Equatable, Sendable {
    public var jobRaw: String
    public var tokens: Int
    public var costMicros: Int?
    public var unpriced: Int
    public var estimatedTokens: Int

    public init(jobRaw: String, tokens: Int, costMicros: Int?, unpriced: Int, estimatedTokens: Int) {
        self.jobRaw = jobRaw
        self.tokens = tokens
        self.costMicros = costMicros
        self.unpriced = unpriced
        self.estimatedTokens = estimatedTokens
    }
}

/// The last call, by job and outcome, with its tokens. Carries no
/// question words, note title or note text -- the table holds none.
public struct UsageRecentCall: Equatable, Sendable {
    public var id: Int64
    public var at: String
    public var day: String
    public var jobRaw: String
    /// Stored outcome: `taken`/`passed` for a marked suggestion,
    /// `failed`/`cancelled`, or nil for a completed unmarked call.
    public var outcome: String?
    public var total: Int
    public var estimated: Bool

    public init(id: Int64, at: String, day: String, jobRaw: String, outcome: String?, total: Int, estimated: Bool) {
        self.id = id
        self.at = at
        self.day = day
        self.jobRaw = jobRaw
        self.outcome = outcome
        self.total = total
        self.estimated = estimated
    }
}

/// The Usage tab's sums over one day range, from stored rows alone.
/// Every sum here equals the rows it was made from: the day totals,
/// the job totals and the month total all partition the same rows.
public struct UsageMonthSummary: Equatable, Sendable {
    public var rowCount: Int
    public var totalTokens: Int
    /// Nil whenever any row in the range is unpriced.
    public var costMicros: Int?
    public var unpricedRows: Int
    public var estimatedTokens: Int
    public var cachedTokens: Int
    public var inputTokens: Int
    /// One entry per requested day, in order, zero-filled.
    public var days: [UsageDayTotal]
    /// Jobs with rows only, largest first (ties by job name).
    public var jobs: [UsageJobTotal]
    /// The most recent calls, newest first.
    public var recent: [UsageRecentCall]

    public init(
        rowCount: Int, totalTokens: Int, costMicros: Int?, unpricedRows: Int,
        estimatedTokens: Int, cachedTokens: Int, inputTokens: Int,
        days: [UsageDayTotal], jobs: [UsageJobTotal], recent: [UsageRecentCall]
    ) {
        self.rowCount = rowCount
        self.totalTokens = totalTokens
        self.costMicros = costMicros
        self.unpricedRows = unpricedRows
        self.estimatedTokens = estimatedTokens
        self.cachedTokens = cachedTokens
        self.inputTokens = inputTokens
        self.days = days
        self.jobs = jobs
        self.recent = recent
    }

    public var isEmpty: Bool { rowCount == 0 }

    /// Estimated tokens as a share of the month total (0 when empty).
    public var estimatedShare: Double {
        totalTokens > 0 ? Double(estimatedTokens) / Double(totalTokens) : 0
    }

    /// Cached tokens as a share of input tokens, nil when no input
    /// was recorded at all.
    public var cachedShare: Double? {
        inputTokens > 0 ? Double(cachedTokens) / Double(inputTokens) : nil
    }

    /// Sums `rows` (any order) into the month totals. `days` lists
    /// the local days to fill, in order; rows stamped outside the
    /// list still count in the month, job and recent sums, so pass
    /// exactly the days the rows were loaded for.
    public static func make(rows: [UsageRow], days: [String], recentLimit: Int = 8) -> UsageMonthSummary {
        var total = 0
        var pricedCost = 0
        var unpriced = 0
        var estimated = 0
        var cached = 0
        var input = 0
        var byDay: [String: Int] = [:]
        var jobOrder: [String] = []
        var jobTokens: [String: Int] = [:]
        var jobCost: [String: Int] = [:]
        var jobUnpriced: [String: Int] = [:]
        var jobEstimated: [String: Int] = [:]
        for row in rows {
            total += row.total
            byDay[row.day, default: 0] += row.total
            if let cost = row.costMicros {
                pricedCost += cost
                jobCost[row.jobRaw, default: 0] += cost
            } else {
                unpriced += 1
                jobUnpriced[row.jobRaw, default: 0] += 1
            }
            if row.estimated { estimated += row.total }
            cached += row.tokensCached
            input += row.tokensIn
            if jobTokens[row.jobRaw] == nil { jobOrder.append(row.jobRaw) }
            jobTokens[row.jobRaw, default: 0] += row.total
            if row.estimated { jobEstimated[row.jobRaw, default: 0] += row.total }
        }
        let jobs = jobOrder.map { raw in
            UsageJobTotal(
                jobRaw: raw,
                tokens: jobTokens[raw] ?? 0,
                costMicros: (jobUnpriced[raw] ?? 0) > 0 ? nil : (jobCost[raw] ?? 0),
                unpriced: jobUnpriced[raw] ?? 0,
                estimatedTokens: jobEstimated[raw] ?? 0
            )
        }.sorted { a, b in
            a.tokens != b.tokens ? a.tokens > b.tokens : a.jobRaw < b.jobRaw
        }
        let recent = rows.sorted { $0.id > $1.id }.prefix(max(0, recentLimit)).map { row in
            UsageRecentCall(
                id: row.id, at: row.at, day: row.day, jobRaw: row.jobRaw,
                outcome: row.outcome, total: row.total, estimated: row.estimated
            )
        }
        return UsageMonthSummary(
            rowCount: rows.count,
            totalTokens: total,
            costMicros: unpriced > 0 ? nil : pricedCost,
            unpricedRows: unpriced,
            estimatedTokens: estimated,
            cachedTokens: cached,
            inputTokens: input,
            days: days.map { UsageDayTotal(day: $0, tokens: byDay[$0] ?? 0) },
            jobs: jobs,
            recent: recent
        )
    }

    /// Every `yyyy-MM-dd` day from `fromDay` through `throughDay`,
    /// inclusive, in order. Pure date arithmetic in a GMT Gregorian
    /// calendar at noon, so a daylight-saving jump (even one at
    /// midnight) and leap years cannot skip or repeat a day. Empty
    /// when the range is backwards or a day is not `yyyy-MM-dd`.
    public static func dayStrings(fromDay: String, throughDay: String) -> [String] {
        guard let gmt = TimeZone(secondsFromGMT: 0),
              let start = parseDay(fromDay), let end = parseDay(throughDay), end >= start else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gmt
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = gmt
        formatter.dateFormat = "yyyy-MM-dd"
        var days: [String] = []
        var current = start
        while current <= end {
            days.append(formatter.string(from: current))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current), next > current else { break }
            current = next
        }
        return days
    }

    private static func parseDay(_ day: String) -> Date? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let dayNumber = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(dayNumber)
        else { return nil }
        guard let gmt = TimeZone(secondsFromGMT: 0) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: dayNumber, hour: 12))
    }
}
