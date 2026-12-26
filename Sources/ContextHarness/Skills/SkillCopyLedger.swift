import ContextSQLite
import Foundation

/// What Context last wrote into each app, and which apps are switched on.
/// Its own small file, not the index: `sent_hash` cannot be rebuilt, and
/// without it an edit over there cannot be told from a stale copy.
public final class SkillCopyLedger: Sendable {
    public struct Record: Equatable, Sendable {
        public var skill: String
        public var target: String
        public var sentHash: String
        public var sentAt: Date
    }

    private let db: SQLiteDatabase

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        db = try SQLiteDatabase(path: url.path, busyTimeoutMs: 2_000)
        try db.migrate(to: 1) { _, db in
            try db.executeScript("""
            CREATE TABLE skill_copy (
                skill TEXT NOT NULL, target TEXT NOT NULL, sent_hash TEXT NOT NULL, sent_at REAL NOT NULL,
                PRIMARY KEY (skill, target));
            CREATE TABLE skill_target (target TEXT PRIMARY KEY, enabled INTEGER NOT NULL);
            """)
        }
    }

    /// In memory, for tests that need no file.
    public init() throws {
        db = try SQLiteDatabase(path: nil)
        try db.executeScript("""
        CREATE TABLE skill_copy (
            skill TEXT NOT NULL, target TEXT NOT NULL, sent_hash TEXT NOT NULL, sent_at REAL NOT NULL,
            PRIMARY KEY (skill, target));
        CREATE TABLE skill_target (target TEXT PRIMARY KEY, enabled INTEGER NOT NULL);
        """)
    }

    private static func record(_ row: SQLiteRow) -> Record? {
        guard let skill = row.text(at: 0), let target = row.text(at: 1), let hash = row.text(at: 2), let at = row.double(at: 3) else { return nil }
        return Record(skill: skill, target: target, sentHash: hash, sentAt: Date(timeIntervalSince1970: at))
    }

    public func record(skill: String, target: String) throws -> Record? {
        try db.query("SELECT skill, target, sent_hash, sent_at FROM skill_copy WHERE skill = ? AND target = ?",
                     bindings: [.text(skill), .text(target)]).first.flatMap(Self.record)
    }

    public func records(target: String) throws -> [Record] {
        try db.query("SELECT skill, target, sent_hash, sent_at FROM skill_copy WHERE target = ? ORDER BY skill",
                     bindings: [.text(target)]).compactMap(Self.record)
    }

    public func records(skill: String) throws -> [Record] {
        try db.query("SELECT skill, target, sent_hash, sent_at FROM skill_copy WHERE skill = ? ORDER BY target",
                     bindings: [.text(skill)]).compactMap(Self.record)
    }

    public func remember(skill: String, target: String, sentHash: String, at date: Date = Date()) throws {
        try db.execute("INSERT OR REPLACE INTO skill_copy (skill, target, sent_hash, sent_at) VALUES (?, ?, ?, ?)",
                       bindings: [.text(skill), .text(target), .text(sentHash), .double(date.timeIntervalSince1970)])
    }

    public func forget(skill: String, target: String) throws {
        try db.execute("DELETE FROM skill_copy WHERE skill = ? AND target = ?", bindings: [.text(skill), .text(target)])
    }

    /// Off until Matt turns an app on: nothing goes to another app by default.
    public func isEnabled(_ target: String) throws -> Bool {
        try db.query("SELECT enabled FROM skill_target WHERE target = ?", bindings: [.text(target)]).first?.int(at: 0) == 1
    }

    public func setEnabled(_ target: String, _ enabled: Bool) throws {
        try db.execute("INSERT OR REPLACE INTO skill_target (target, enabled) VALUES (?, ?)",
                       bindings: [.text(target), .int(enabled ? 1 : 0)])
    }
}
