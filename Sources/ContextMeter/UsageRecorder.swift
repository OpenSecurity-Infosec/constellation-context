import ContextAI
import ContextSQLite
import Foundation

/// How usage rows reach disk without ever blocking the caller.
///
/// `enqueue` (what the meter's sink calls) only appends to a serial
/// work queue and returns at once, so the main thread never waits on
/// SQLite. The queue writes rows in the order they arrived. A row
/// that cannot be written is kept in memory, in order, and retried
/// ahead of later rows on the next write and on `flush()` -- a count
/// is never dropped silently, and a failed file never crashes the
/// app. `flush()` drains the queue on the caller's thread; the app
/// calls it when quitting (see `UsageMetering` in the app target).
///
/// When the file cannot be opened at all (damaged, or written by a
/// newer build), `store` is nil, every row stays in memory for the
/// session, and `isPersistent` is false so the meter can hold
/// background jobs back while foreground calls still run and count.
public final class UsageRecorder: @unchecked Sendable {
    struct PendingRow: Sendable {
        var record: UsageRecord
        var at: Date
        var day: String
    }

    private let store: UsageStore?
    private let queue = DispatchQueue(label: "context.meter.usage-writer", qos: .utility)
    private let lock = NSLock()
    /// Rows the disk has not accepted yet, oldest first. Guarded by
    /// `lock`; mutated only on `queue` (plus reads anywhere). A row
    /// sits here briefly while the queue writes it, so membership
    /// alone does not mean failure -- see `writeFailed`.
    private var retained: [PendingRow] = []
    /// Set when a drain has stopped on a failed write (or no store
    /// could be opened); cleared when a drain empties the queue.
    private var writeFailed = false

    /// Opens the usage file at `path`, or a private in-memory store
    /// when `path` is nil. A file that cannot be opened or migrated
    /// leaves `store` nil and changes nothing on disk.
    public init(path: String?) {
        store = try? UsageStore(path: path)
        writeFailed = store == nil
    }

    public convenience init() {
        self.init(path: nil)
    }

    /// True when rows are reaching the file: a store is open and the
    /// last drain did not fail. A row momentarily queued or being
    /// written does not make this false.
    public var isPersistent: Bool {
        lock.lock()
        defer { lock.unlock() }
        return store != nil && !writeFailed
    }

    /// Rows held in memory because the disk has not accepted them.
    public var retainedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return retained.count
    }

    /// Queues one row for writing, in arrival order. Returns
    /// immediately; never touches the disk on the caller's thread.
    public func enqueue(_ record: UsageRecord, at: Date, day: String) {
        let row = PendingRow(record: record, at: at, day: day)
        queue.async { [self] in drain(appending: row) }
    }

    /// Waits for everything queued so far and tries once more to
    /// write what is retained. Returns true when every row is on
    /// disk. Call from a background thread or at quit, never on the
    /// main thread during normal work.
    @discardableResult
    public func flush() -> Bool {
        queue.sync { drain(appending: nil) }
        return isPersistent
    }

    /// The stored total for a day, or nil when there is no usable
    /// store. The meter seeds its in-memory day total from this.
    public func storedTotal(day: String) -> Int? {
        guard let store else { return nil }
        // Drain first so the answer includes rows queued just now.
        queue.sync { drain(appending: nil) }
        return try? store.totalTokens(day: day)
    }

    /// Stored rows for a day range, after draining the queue. Nil
    /// when there is no usable store (rows then exist only in memory
    /// in `retained`).
    public func storedRows(fromDay: String, throughDay: String) -> [UsageRow]? {
        guard let store else { return nil }
        queue.sync { drain(appending: nil) }
        guard let all = try? store.rows() else { return nil }
        return all.filter { $0.day >= fromDay && $0.day <= throughDay }
    }

    /// Marks a suggestion taken or passed, on disk when possible and
    /// in the retained rows otherwise. Waits for the queue's turn, so
    /// call it from a background thread or accept the brief wait;
    /// it never reorders writes.
    @discardableResult
    public func markOutcome(callID: UUID, outcome: SuggestionOutcome) -> Bool {
        queue.sync {
            drain(appending: nil)
            if retained.contains(where: { $0.record.callID == callID }) {
                // The row is only in memory so far; remember the mark
                // and stamp it on the row when the drain writes it.
                markedOutcomes[callID] = outcome
                return true
            }
            guard let store else { return false }
            return (try? store.markOutcome(callID: callID, outcome: outcome)) ?? false
        }
    }

    /// Suggestion marks for rows still in memory, applied by
    /// `drain` right after each such row is written. Queue-confined.
    private var markedOutcomes: [UUID: SuggestionOutcome] = [:]

    /// Writes retained rows, then `fresh`, oldest first, stopping at
    /// the first failure and keeping the rest in memory. Runs on
    /// `queue` only.
    private func drain(appending fresh: PendingRow?) {
        lock.lock()
        if let fresh { retained.append(fresh) }
        lock.unlock()
        guard let store else { return }
        while true {
            lock.lock()
            guard let row = retained.first else {
                writeFailed = false
                lock.unlock()
                return
            }
            lock.unlock()
            do {
                try store.append(row.record, at: row.at, day: row.day)
            } catch {
                // Already stored (a retry after a partial drain):
                // keep going instead of wedging the queue forever.
                // Any other failure stops the drain; the row and
                // everything behind it stay in memory for the retry.
                if let sqliteError = error as? SQLiteError, case .constraintFailed = sqliteError {
                    // fall through to the removal below
                } else {
                    lock.lock()
                    writeFailed = true
                    lock.unlock()
                    return
                }
            }
            lock.lock()
            if !retained.isEmpty { retained.removeFirst() }
            let mark = markedOutcomes.removeValue(forKey: row.record.callID)
            lock.unlock()
            if let mark {
                _ = try? store.markOutcome(callID: row.record.callID, outcome: mark)
            }
        }
    }
}
