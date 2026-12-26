import ContextSQLite
import Foundation

/// One time an AI (or the writer) was given a skill's whole file.
public struct SkillUse: Equatable, Sendable {
    public let skill: String
    /// The vault-relative path of the note it was for, if it was for one.
    public let note: String?
    /// "writer", "claude-code", "servitor", ...
    public let reader: String
    public let at: Date
    /// About how many tokens went out.
    public let tokens: Int

    public init(skill: String, note: String? = nil, reader: String, at: Date, tokens: Int = 0) {
        (self.skill, self.note, self.reader, self.at, self.tokens) = (skill, note, reader, at, tokens)
    }
}

/// When each skill was used, and by whom. Use cannot be worked out again from
/// the files, so it is in its own small file, `skilluse.sqlite`, and not in the
/// search index, which is rebuilt. Nothing here deletes or recreates the file:
/// a damaged one, or one made by a newer build, is left as it is and opening
/// it throws.
///
/// It holds names, paths of notes inside the vault, a time and a number. Never
/// text.
public final class SkillLedger: @unchecked Sendable {
    public static let schemaVersion: Int32 = 1
    public static let fileName = "skilluse.sqlite"
    /// Rows kept; when there are more, the oldest go. A looping client then
    /// cannot grow the file without bound.
    public static let mostRows = 10_000
    static let longestReader = 64
    static let longestNote = 512

    private let db: SQLiteDatabase
    private let lock = NSLock()
    private let rowLimit: Int

    /// Opens (making it if need be) the file at `path`, or a private
    /// in-memory ledger for nil.
    public init(path: String?, busyTimeoutMs: Int32 = 2_000, mostRows: Int = SkillLedger.mostRows) throws {
        rowLimit = max(1, mostRows)
        db = try SQLiteDatabase(path: path, busyTimeoutMs: busyTimeoutMs)
        do {
            try db.migrate(to: Self.schemaVersion) { _, database in
                try database.executeScript("""
                CREATE TABLE IF NOT EXISTS skill_use (
                  id INTEGER PRIMARY KEY,
                  skill TEXT NOT NULL,
                  note_id TEXT,
                  reader TEXT NOT NULL,
                  at TEXT NOT NULL,
                  tokens INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS skill_use_skill ON skill_use(skill, at);
                """)
            }
        } catch {
            db.close()
            throw error
        }
    }

    /// Beside the search index, in the same app folder.
    public static func url(besideIndex index: URL) -> URL {
        index.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    public func close() { lock.withLock { db.close() } }

    // MARK: - Writing

    /// What is stored is cleaned first: `reader` loses control characters and
    /// is cut at 64 characters; `note` becomes a plain vault-relative path
    /// (`./a.md` and `a//b.md` become `a.md` and `a/b.md`) or is not kept at
    /// all when it is not one.
    public func record(_ use: SkillUse) throws {
        let reader = Self.cleanReader(use.reader)
        let note = use.note.flatMap(Self.cleanNote)
        try lock.withLock {
            _ = try db.execute(
                "INSERT INTO skill_use (skill, note_id, reader, at, tokens) VALUES (?, ?, ?, ?, ?)",
                bindings: [
                    .text(use.skill), note.map { .text($0) } ?? .null, .text(reader),
                    .text(Self.stamp(use.at)), .int(Int64(max(0, use.tokens))),
                ])
            // Old rows go first, so the newest uses are what "Lately" shows.
            _ = try db.execute(
                "DELETE FROM skill_use WHERE id <= (SELECT MAX(id) FROM skill_use) - ?",
                bindings: [.int(Int64(rowLimit))])
        }
    }

    static func cleanReader(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        let clean = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "unknown" : String(clean.prefix(longestReader))
    }

    static func cleanNote(_ text: String) -> String? {
        guard text.count <= longestNote, !text.hasPrefix("/"),
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) })
        else { return nil }
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(where: { $0.hasPrefix(".") }) else { return nil }
        return parts.joined(separator: "/")
    }

    // MARK: - Reading

    /// The newest uses of one skill, newest first (the page's "Lately").
    public func lately(skill: String, limit: Int = 10) throws -> [SkillUse] {
        try lock.withLock {
            try db.query(
                "SELECT skill, note_id, reader, at, tokens FROM skill_use WHERE skill = ? ORDER BY at DESC, id DESC LIMIT ?",
                bindings: [.text(skill), .int(Int64(max(0, limit)))]
            ).compactMap(Self.use)
        }
    }

    public func lastUse(of skill: String) throws -> SkillUse? { try lately(skill: skill, limit: 1).first }

    /// How many times a skill was used, from `since` on when given.
    public func count(skill: String, since: Date? = nil) throws -> Int {
        try lock.withLock {
            let rows = try db.query(
                "SELECT COUNT(*) FROM skill_use WHERE skill = ? AND at >= ?",
                bindings: [.text(skill), .text(Self.stamp(since ?? .distantPast))])
            return Int(rows.first?.int(at: 0) ?? 0)
        }
    }

    /// The last use of every skill, for a list.
    public func lastUses() throws -> [String: SkillUse] {
        try lock.withLock {
            let rows = try db.query("""
                SELECT skill, note_id, reader, at, tokens FROM skill_use
                WHERE id IN (SELECT MAX(id) FROM skill_use GROUP BY skill)
                """)
            return Dictionary(rows.compactMap(Self.use).map { ($0.skill, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private static func use(_ row: SQLiteRow) -> SkillUse? {
        guard let skill = row.text(at: 0), let reader = row.text(at: 2), let text = row.text(at: 3), let at = date(text) else { return nil }
        return SkillUse(skill: skill, note: row.text(at: 1), reader: reader, at: at, tokens: Int(row.int(at: 4) ?? 0))
    }

    // Fixed width and UTC, so text order is time order.
    private static func stamp(_ date: Date) -> String {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite, seconds > -62_135_596_800 else { return "0000-01-01T00:00:00.000Z" }
        let whole = seconds.rounded(.down)
        let millis = Int(((seconds - whole) * 1_000).rounded(.down))
        var parts = tm()
        var t = time_t(whole)
        gmtime_r(&t, &parts)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                      Int(parts.tm_year) + 1900, Int(parts.tm_mon) + 1, Int(parts.tm_mday),
                      Int(parts.tm_hour), Int(parts.tm_min), Int(parts.tm_sec), min(999, max(0, millis)))
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
