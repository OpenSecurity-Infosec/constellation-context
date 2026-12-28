import ContextDomain
import ContextSQLite
import Foundation

/// The last runs of each refresh job and what is remembered between them, in
/// its own small file beside the search index: outside the vault, and not in
/// the index, because it can't be worked out again. Each vault has its own.
///
/// It holds times, numbers, hashes and words of ours. What a job read is kept
/// as a hash of its name, so no path is in it either.
public final class RefreshLedger: Sendable {
    public static let fileName = "refresh.sqlite"
    /// Runs kept of each job. When there are more, the oldest go.
    public static let mostRuns = 60
    static let mostSeen = 5_000

    private let db: SQLiteDatabase
    private let vault: String

    /// Nil for `path` keeps it all in memory.
    public init(path: String?, vaultRoot: URL) throws {
        vault = RefreshInput.hash(Data(vaultRoot.path.utf8))
        if let path { try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true) }
        db = try SQLiteDatabase(path: path, busyTimeoutMs: 2_000)
        do {
            try db.migrate(to: 1) { _, db in
                try db.executeScript("""
                CREATE TABLE IF NOT EXISTS refresh_run (
                    id INTEGER PRIMARY KEY, vault TEXT NOT NULL, job TEXT NOT NULL, at REAL NOT NULL, outcome TEXT NOT NULL,
                    changes INTEGER NOT NULL, tokens INTEGER NOT NULL, reason TEXT);
                CREATE INDEX IF NOT EXISTS refresh_run_job ON refresh_run (vault, job, id);
                CREATE TABLE IF NOT EXISTS refresh_past (
                    vault TEXT NOT NULL, job TEXT NOT NULL, anchor REAL NOT NULL, changed_at REAL, fingerprint TEXT, checked_at REAL,
                    failures INTEGER NOT NULL, retry_at REAL, reason TEXT, PRIMARY KEY (vault, job));
                CREATE TABLE IF NOT EXISTS refresh_seen (
                    vault TEXT NOT NULL, job TEXT NOT NULL, input TEXT NOT NULL, hash TEXT NOT NULL, at REAL NOT NULL,
                    PRIMARY KEY (vault, job, input));
                """)
            }
        } catch {
            db.close()
            throw error
        }
    }

    public static func url(besideIndex index: URL) -> URL { index.deletingLastPathComponent().appendingPathComponent(fileName) }

    public func close() { db.close() }

    // MARK: - Runs

    public func record(_ run: RefreshRun, job: String) throws {
        try db.execute(
            "INSERT INTO refresh_run (vault, job, at, outcome, changes, tokens, reason) VALUES (?, ?, ?, ?, ?, ?, ?)",
            bindings: [.text(vault), .text(job), .double(run.at.timeIntervalSince1970), .text(run.outcome.rawValue), .int(Int64(run.changes)), .int(Int64(run.tokens)), Self.text(run.reason?.rawValue)])
        try db.execute(
            "DELETE FROM refresh_run WHERE vault = ? AND job = ? AND id NOT IN (SELECT id FROM refresh_run WHERE vault = ? AND job = ? ORDER BY id DESC LIMIT ?)",
            bindings: [.text(vault), .text(job), .text(vault), .text(job), .int(Int64(Self.mostRuns))])
    }

    /// Newest first.
    public func runs(job: String, limit: Int = RefreshLedger.mostRuns) throws -> [RefreshRun] {
        try db.query(
            "SELECT at, outcome, changes, tokens, reason FROM refresh_run WHERE vault = ? AND job = ? ORDER BY id DESC LIMIT ?",
            bindings: [.text(vault), .text(job), .int(Int64(max(0, limit)))]
        ).compactMap { row in
            guard let at = row.double(at: 0), let outcome = row.text(at: 1).flatMap(RefreshOutcome.init(rawValue:)) else { return nil }
            return RefreshRun(
                at: Date(timeIntervalSince1970: at), outcome: outcome, changes: Int(row.int(at: 2) ?? 0), tokens: Int(row.int(at: 3) ?? 0),
                reason: row.text(at: 4).flatMap(RefreshReason.init(rawValue:)))
        }
    }

    // MARK: - Between runs

    public func past(job: String) throws -> RefreshPast? {
        try db.query(
            "SELECT anchor, changed_at, fingerprint, checked_at, failures, retry_at, reason FROM refresh_past WHERE vault = ? AND job = ?",
            bindings: [.text(vault), .text(job)]
        ).first.flatMap { row in
            func date(_ at: Int) -> Date? { row.double(at: at).map(Date.init(timeIntervalSince1970:)) }
            guard let anchor = date(0) else { return nil }
            var past = RefreshPast(anchor: anchor)
            (past.changedAt, past.fingerprint, past.checkedAt) = (date(1), row.text(at: 2), date(3))
            (past.failures, past.retryAt, past.reason) = (Int(row.int(at: 4) ?? 0), date(5), row.text(at: 6).flatMap(RefreshReason.init(rawValue:)))
            return past
        }
    }

    public func save(_ past: RefreshPast, job: String) throws {
        try db.execute(
            "INSERT OR REPLACE INTO refresh_past (vault, job, anchor, changed_at, fingerprint, checked_at, failures, retry_at, reason) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            bindings: [
                .text(vault), .text(job), .double(past.anchor.timeIntervalSince1970), Self.date(past.changedAt), Self.text(past.fingerprint), Self.date(past.checkedAt),
                .int(Int64(past.failures)), Self.date(past.retryAt), Self.text(past.reason?.rawValue),
            ])
    }

    // MARK: - What was read

    public func seen(job: String) throws -> RefreshSeen {
        let rows = try db.query("SELECT input, hash FROM refresh_seen WHERE vault = ? AND job = ?", bindings: [.text(vault), .text(job)])
        return RefreshSeen(hashes: Dictionary(rows.compactMap { row in row.text(at: 0).flatMap { id in row.text(at: 1).map { (id, $0) } } }, uniquingKeysWith: { $1 }))
    }

    public func see(_ inputs: [RefreshInput], job: String, at date: Date) throws {
        try db.transaction { db in
            for input in inputs {
                try db.execute(
                    "INSERT OR REPLACE INTO refresh_seen (vault, job, input, hash, at) VALUES (?, ?, ?, ?, ?)",
                    bindings: [.text(vault), .text(job), .text(RefreshSeen.key(input.id)), .text(input.hash), .double(date.timeIntervalSince1970)])
            }
            try db.execute(
                "DELETE FROM refresh_seen WHERE vault = ? AND job = ? AND input NOT IN (SELECT input FROM refresh_seen WHERE vault = ? AND job = ? ORDER BY at DESC LIMIT ?)",
                bindings: [.text(vault), .text(job), .text(vault), .text(job), .int(Int64(Self.mostSeen))])
        }
    }

    private static func text(_ text: String?) -> SQLiteValue { text.map { .text($0) } ?? .null }
    private static func date(_ date: Date?) -> SQLiteValue { date.map { .double($0.timeIntervalSince1970) } ?? .null }
}

/// What a job has read before, in any run that did its work.
public struct RefreshSeen: Sendable {
    var hashes: [String: String] = [:]

    public init() {}
    init(hashes: [String: String]) { self.hashes = hashes }

    static func key(_ id: String) -> String { RefreshInput.hash(Data(id.utf8)) }
    /// It was read, and it was the same then.
    public func has(_ input: RefreshInput) -> Bool { hashes[Self.key(input.id)] == input.hash }
}
