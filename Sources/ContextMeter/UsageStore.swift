import ContextAI
import ContextSQLite
import Foundation

/// One row of `model_use`, for queries and tests. `outcome` is the
/// suggestion outcome (`taken`/`passed`), `failed` for a call that
/// failed, `cancelled` for one cancelled (or still running at
/// quit), and nil for a completed call nobody has marked yet.
public struct UsageRow: Equatable, Sendable {
    public var id: Int64
    public var callID: UUID
    public var at: String
    public var day: String
    /// The known job, or nil when the stored name is not one this
    /// build knows (rows from a newer build are kept, not dropped).
    public var job: ModelJob?
    /// Job exactly as stored, so unknown jobs survive a round trip.
    public var jobRaw: String
    public var background: Bool
    public var model: String
    public var noteID: UUID?
    public var tokensIn: Int
    public var tokensCached: Int
    public var tokensOut: Int
    public var tokensThinking: Int
    public var costMicros: Int?
    public var estimated: Bool
    public var outcome: String?

    public var total: Int { tokensIn + tokensOut }
}

/// Tokens and cost for one job over a day range. `costMicros` is nil
/// whenever any row in the sum is unpriced (`unpriced > 0`): an
/// unknown price is never shown as $0.
public struct JobTokenUsage: Equatable, Sendable {
    public var job: ModelJob
    public var tokens: Int
    public var costMicros: Int?
    public var unpriced: Int
}

/// Tokens for one model, with the share of its suggestions that were
/// taken. `takenShare` is nil when no suggestion for the model has
/// been marked taken or passed yet.
public struct ModelTokenUsage: Equatable, Sendable {
    public var model: String
    public var tokens: Int
    public var taken: Int
    public var passed: Int
    /// Suggestions marked taken or passed.
    public var shown: Int { taken + passed }
    public var takenShare: Double? { shown > 0 ? Double(taken) / Double(shown) : nil }
}

/// A suggestion outcome recorded against a call (card Z2).
public enum SuggestionOutcome: String, Sendable {
    case taken, passed
}

/// The usage table: one row per model call Context made, in its own
/// SQLite file apart from the rebuildable search index (the plan's
/// `model_use` table, plus a `call_id` column so a suggestion outcome
/// can be marked against the exact call). This file cannot be
/// rebuilt, so nothing here deletes or recreates it: a damaged or
/// newer-version file is left untouched and opening it throws.
public final class UsageStore: @unchecked Sendable {
    public static let schemaVersion: Int32 = 1

    /// Column names in table order; also the CSV header.
    public static let columns = [
        "id", "call_id", "at", "day", "job", "background", "model", "note_id",
        "tokens_in", "tokens_cached", "tokens_out", "tokens_thinking",
        "cost_micros", "estimated", "outcome",
    ]

    private let db: SQLiteDatabase

    /// Opens the file at `path` (creating it and its schema on first
    /// use), or a private in-memory database when `path` is nil.
    /// Throws `SQLiteError.newerVersion` -- changing nothing -- when a
    /// newer build of the app wrote the file. `busyTimeoutMs` bounds
    /// how long one statement waits on a locked file; the store
    /// worker passes a short timeout and retries instead.
    public init(path: String?, busyTimeoutMs: Int32 = 5_000) throws {
        db = try SQLiteDatabase(path: path, busyTimeoutMs: busyTimeoutMs)
        do {
            try migrate()
        } catch {
            db.close()
            throw error
        }
    }

    public convenience init() throws {
        try self.init(path: nil)
    }

    public func close() {
        db.close()
    }

    /// Brings the schema to `schemaVersion` in one transaction.
    public func migrate() throws {
        try db.migrate(to: Self.schemaVersion) { _, database in
            try database.executeScript("""
            CREATE TABLE IF NOT EXISTS model_use (
              id INTEGER PRIMARY KEY,
              call_id TEXT NOT NULL UNIQUE,
              at TEXT NOT NULL,
              day TEXT NOT NULL,
              job TEXT NOT NULL,
              background INTEGER NOT NULL,
              model TEXT NOT NULL,
              note_id TEXT,
              tokens_in INTEGER NOT NULL,
              tokens_cached INTEGER NOT NULL DEFAULT 0,
              tokens_out INTEGER NOT NULL,
              tokens_thinking INTEGER NOT NULL DEFAULT 0,
              cost_micros INTEGER,
              estimated INTEGER NOT NULL DEFAULT 0,
              outcome TEXT
            );
            CREATE INDEX IF NOT EXISTS model_use_day ON model_use(day, job);
            """)
        }
    }

    // MARK: - Writing

    /// Stores one call. `at` is the call's start time and `day` its
    /// local day (the meter stamps both at reservation time, so a
    /// call that finishes after midnight still counts for the day it
    /// started). A duplicate `call_id` throws a constraint error;
    /// callers retrying a batch treat that as already stored.
    @discardableResult
    public func append(_ record: UsageRecord, at: Date, day: String) throws -> Int64 {
        try appendRaw(
            callID: record.callID, at: at, day: day, jobRaw: record.job.rawValue,
            background: record.job.isBackground, model: record.model, noteID: record.noteID,
            use: record.use, outcomeRaw: record.outcome == .completed ? nil : record.outcome.rawValue
        )
    }

    /// Stores one call under a raw job name, for side-file rows whose
    /// job this build does not know. `outcomeRaw` nil means completed;
    /// any other string is stored as-is.
    @discardableResult
    public func appendRaw(
        callID: UUID, at: Date, day: String, jobRaw: String, background: Bool,
        model: String, noteID: UUID?, use: TokenUse, outcomeRaw: String?
    ) throws -> Int64 {
        let bindings: [SQLiteValue] = [
            .text(callID.uuidString),
            .text(Self.utcTimestamp(at)),
            .text(day),
            .text(jobRaw),
            .int(background ? 1 : 0),
            .text(model),
            noteID.map { .text($0.uuidString) } ?? .null,
            .int(Int64(use.input)),
            .int(Int64(use.cached)),
            .int(Int64(use.output)),
            .int(Int64(use.thinking)),
            use.costMicros.map { .int(Int64($0)) } ?? .null,
            .int(use.estimated ? 1 : 0),
            outcomeRaw.map { .text($0) } ?? .null,
        ]
        // One transaction so the rowid read cannot pick up another
        // writer's insert on this shared connection.
        return try db.transaction { database in
            try database.execute("""
            INSERT INTO model_use
              (call_id, at, day, job, background, model, note_id, tokens_in,
               tokens_cached, tokens_out, tokens_thinking, cost_micros, estimated, outcome)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, bindings: bindings)
            return try database.query("SELECT last_insert_rowid()").first?.int(at: 0) ?? 0
        }
    }

    /// Marks a suggestion taken or passed (card Z2). The first mark
    /// wins: a row already marked, or a failed row, is left alone and
    /// the result is false.
    @discardableResult
    public func markOutcome(callID: UUID, outcome: SuggestionOutcome) throws -> Bool {
        let changed = try db.execute(
            "UPDATE model_use SET outcome = ? WHERE call_id = ? AND outcome IS NULL",
            bindings: [.text(outcome.rawValue), .text(callID.uuidString)]
        )
        return changed > 0
    }

    // MARK: - Queries

    /// Total tokens (in + out; cached and thinking are parts of those)
    /// for one local day, `yyyy-MM-dd`.
    public func totalTokens(day: String) throws -> Int {
        let row = try db.query(
            "SELECT COALESCE(SUM(tokens_in + tokens_out), 0) FROM model_use WHERE day = ?",
            bindings: [.text(day)]
        ).first
        return Int(row?.int(at: 0) ?? 0)
    }

    /// By job over an inclusive day range, busiest first.
    public func byJob(fromDay: String, throughDay: String) throws -> [JobTokenUsage] {
        try db.query("""
        SELECT job, COALESCE(SUM(tokens_in + tokens_out), 0), SUM(cost_micros),
               COALESCE(SUM(cost_micros IS NULL), 0)
        FROM model_use WHERE day BETWEEN ? AND ? GROUP BY job ORDER BY 2 DESC
        """, bindings: [.text(fromDay), .text(throughDay)]).compactMap { row in
            guard let jobText = row.text(at: 0), let job = ModelJob(rawValue: jobText) else { return nil }
            let unpriced = Int(row.int(at: 3) ?? 0)
            return JobTokenUsage(
                job: job,
                tokens: Int(row.int(at: 1) ?? 0),
                costMicros: unpriced > 0 ? nil : Int(row.int(at: 2) ?? 0),
                unpriced: unpriced
            )
        }
    }

    /// By model over an inclusive day range, with each model's
    /// taken-share among its marked suggestions.
    public func byModel(fromDay: String, throughDay: String) throws -> [ModelTokenUsage] {
        try db.query("""
        SELECT model, COALESCE(SUM(tokens_in + tokens_out), 0),
               COALESCE(SUM(outcome = 'taken'), 0), COALESCE(SUM(outcome = 'passed'), 0)
        FROM model_use WHERE day BETWEEN ? AND ?
        GROUP BY model ORDER BY 2 DESC
        """, bindings: [.text(fromDay), .text(throughDay)]).map { row in
            ModelTokenUsage(
                model: row.text(at: 0) ?? "",
                tokens: Int(row.int(at: 1) ?? 0),
                taken: Int(row.int(at: 2) ?? 0),
                passed: Int(row.int(at: 3) ?? 0)
            )
        }
    }

    public func rowCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) FROM model_use").first?.int(at: 0) ?? 0)
    }

    /// Every row in the order calls were stored.
    public func rows() throws -> [UsageRow] {
        try db.query("SELECT \(Self.columns.joined(separator: ", ")) FROM model_use ORDER BY id")
            .compactMap(Self.row(from:))
    }

    /// Rows in an inclusive day range, filtered in SQL, in the order
    /// calls were stored.
    public func storedRows(fromDay: String, throughDay: String) throws -> [UsageRow] {
        try db.query("""
        SELECT \(Self.columns.joined(separator: ", ")) FROM model_use
        WHERE day BETWEEN ? AND ? ORDER BY id
        """, bindings: [.text(fromDay), .text(throughDay)])
            .compactMap(Self.row(from:))
    }

    /// Confirmed token total per local day, for the meter ledger.
    public func dayTotals() throws -> [String: Int] {
        var totals: [String: Int] = [:]
        for row in try db.query("""
        SELECT day, COALESCE(SUM(tokens_in + tokens_out), 0) FROM model_use GROUP BY day
        """) {
            if let day = row.text(at: 0) { totals[day] = Int(row.int(at: 1) ?? 0) }
        }
        return totals
    }

    // MARK: - CSV export

    /// The whole table as CSV: the column names as the header, then
    /// one line per row in stored order. Fields are quoted whenever
    /// they contain a comma, a quote or a newline (quotes doubled),
    /// per RFC 4180. The table holds ids and counts only -- no note
    /// text and no titles.
    public func csvExport() throws -> String {
        var lines = [Self.columns.joined(separator: ",")]
        for row in try rows() {
            lines.append(Self.csvLine(row))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func csvLine(_ row: UsageRow) -> String {
        let fields: [String?] = [
            String(row.id), row.callID.uuidString, row.at, row.day, row.jobRaw,
            row.background ? "1" : "0", row.model, row.noteID?.uuidString,
            String(row.tokensIn), String(row.tokensCached), String(row.tokensOut),
            String(row.tokensThinking), row.costMicros.map(String.init),
            row.estimated ? "1" : "0", row.outcome,
        ]
        return fields.map(Self.csvField).joined(separator: ",")
    }

    /// One CSV field, decided on the UTF-8 bytes so a CR/LF pair and
    /// a quote followed by a combining mark are seen for what they
    /// are. Quoted whenever a comma, quote or newline is present. A
    /// value starting with `=`, `+`, `-`, `@`, tab or CR gets a
    /// leading single quote so spreadsheets cannot run it as a
    /// formula -- except real numbers, which stay as they are.
    static func csvField(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        let bytes = [UInt8](value.utf8)
        var field = value
        if [0x3D, 0x2B, 0x2D, 0x40, 0x09, 0x0D].contains(bytes[0]), !Self.isNumberBytes(bytes) {
            field = "'" + value
        }
        let needsQuote = bytes.contains { $0 == 0x2C || $0 == 0x22 || $0 == 0x0A || $0 == 0x0D }
        guard needsQuote else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Whether the bytes are a plain number (optional sign, digits,
    /// optional fraction and exponent): CSV cells like `-123` are
    /// data, not formulas, and keep their sign.
    static func isNumberBytes(_ bytes: [UInt8]) -> Bool {
        var index = 0
        if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
        var digits = 0
        while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1; digits += 1 }
        if index < bytes.count, bytes[index] == 0x2E {
            index += 1
            var fractionDigits = 0
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1; fractionDigits += 1 }
            if fractionDigits == 0 { return false }
        }
        guard digits > 0 else { return false }
        if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 {
            index += 1
            if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
            var exponentDigits = 0
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1; exponentDigits += 1 }
            if exponentDigits == 0 { return false }
        }
        return index == bytes.count
    }

    // MARK: - Helpers

    /// The one timestamp formatter, reused everywhere instead of
    /// allocating per row (quit sits inside a 1-second budget).
    nonisolated(unsafe) static let utcFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    static func utcTimestamp(_ date: Date) -> String {
        utcFormatter.string(from: date)
    }

    static func row(from sqliteRow: SQLiteRow) -> UsageRow? {
        guard let callIDText = sqliteRow.text(at: 1), let callID = UUID(uuidString: callIDText),
              let jobText = sqliteRow.text(at: 4)
        else { return nil }
        let job = ModelJob(rawValue: jobText)
        return UsageRow(
            id: sqliteRow.int(at: 0) ?? 0,
            callID: callID,
            at: sqliteRow.text(at: 2) ?? "",
            day: sqliteRow.text(at: 3) ?? "",
            job: job,
            jobRaw: jobText,
            background: sqliteRow.int(at: 5) != 0,
            model: sqliteRow.text(at: 6) ?? "",
            noteID: sqliteRow.text(at: 7).flatMap(UUID.init(uuidString:)),
            tokensIn: Int(sqliteRow.int(at: 8) ?? 0),
            tokensCached: Int(sqliteRow.int(at: 9) ?? 0),
            tokensOut: Int(sqliteRow.int(at: 10) ?? 0),
            tokensThinking: Int(sqliteRow.int(at: 11) ?? 0),
            costMicros: sqliteRow.int(at: 12).map(Int.init),
            estimated: sqliteRow.int(at: 13) != 0,
            outcome: sqliteRow.text(at: 14)
        )
    }
}
