import ContextAI
import ContextSQLite
import Foundation

/// How usage rows reach disk without ever blocking the caller.
///
/// One store worker owns the SQLite connection. It opens (and
/// migrates) the file off the caller's thread, loads the confirmed
/// day totals into the meter's ledger, and writes rows in arrival
/// order. `enqueue` only appends to a lock-guarded list and signals
/// the worker, so the main thread and the meter actor never wait on
/// the disk.
///
/// If the file cannot be opened or written (locked, read-only,
/// deleted, damaged), the worker keeps the rows in memory and
/// retries with back-off, reopening the file when it becomes usable
/// again. Rows it cannot write within a bounded `flush()` are also
/// written to a per-session side file (`<usage file>.pending-<session>.json`:
/// ids, job, model and numbers only), so a later bad session cannot
/// overwrite an earlier one's unwritten rows. The worker imports
/// every pending side file at the next successful open and deletes
/// each only after its rows are stored -- `call_id` is UNIQUE, so a
/// crash between import and removal cannot double-count.
/// A damaged or newer-version usage file is never deleted or
/// recreated by this code; opening it simply keeps failing (and
/// retrying) until the file itself changes.
public final class UsageRecorder: @unchecked Sendable {
    struct PendingRow: Sendable {
        var record: UsageRecord
        var at: Date
        var day: String

        static func single(_ record: UsageRecord, at: Date, day: String) -> PendingRow {
            PendingRow(record: record, at: at, day: day)
        }

        var total: Int { record.use.total }
    }

    /// One row of the side file. Numbers, job, model and ids only --
    /// never note text or titles (the usage table holds none either).
    private struct SidefileRow: Codable {
        var callID: String
        var at: String
        var day: String
        var job: String
        var model: String
        var noteID: String?
        var tokensIn: Int
        var tokensCached: Int
        var tokensOut: Int
        var tokensThinking: Int
        var costMicros: Int?
        var estimated: Bool
        var outcome: String
        /// Suggestion mark still only in memory when the side file
        /// was written (card Z2); applied after import.
        var mark: String?
    }

    /// Schedules a delayed retry; production dispatches after a
    /// delay on the worker queue, tests inject a fake clock.
    public typealias ScheduleAfter = @Sendable (_ delay: TimeInterval, _ action: @escaping @Sendable () -> Void) -> Void

    private let path: String?
    /// One side-file name per session, so sessions never overwrite
    /// each other's unwritten rows.
    private let sessionID = UUID()
    private let scheduleAfter: ScheduleAfter
    private let queue = DispatchQueue(label: "context.meter.usage-writer", qos: .default)
    private let lock = NSLock()

    // Lock-guarded state, readable from any thread without touching
    // the disk or waiting for the worker.
    private var retained: [PendingRow] = []
    private var markedOutcomes: [UUID: SuggestionOutcome] = [:]
    private var storeOpen = false
    private var persistenceReady = false
    private var ledgerRef: MeterLedger?
    private var pendingTotals: [String: Int]?

    // Worker-queue-confined state.
    private var store: UsageStore?
    private var storeFileKey: String?
    private var retryScheduled = false
    private var backoffStep = 0
    private var damagedBackoffStep = 0

    /// Creates the recorder and starts the worker. Opening the file
    /// happens on the worker -- never on the caller's thread, so
    /// constructing the shared meter from the main actor cannot
    /// block on a locked or migrating file. `path` nil means a
    /// private in-memory store (tests).
    public init(
        path: String?,
        scheduleRetryAfter: ScheduleAfter? = nil
    ) {
        self.path = path
        if let scheduleRetryAfter {
            self.scheduleAfter = scheduleRetryAfter
        } else {
            let queue = self.queue
            scheduleAfter = { delay, action in
                queue.asyncAfter(deadline: .now() + delay) { action() }
            }
        }
        queue.async { [weak self] in self?.drainAttempt() }
    }

    /// The meter attaches its ledger so confirmed totals and
    /// persisted rows can be pushed into it. Totals loaded before
    /// the attach are replayed immediately.
    func attach(ledger: MeterLedger) {
        lock.lock()
        ledgerRef = ledger
        let pending = pendingTotals
        pendingTotals = nil
        lock.unlock()
        if let pending { ledger.noteStoredTotals(pending) }
    }

    private func currentLedger() -> MeterLedger? {
        lock.lock()
        defer { lock.unlock() }
        return ledgerRef
    }

    private func publishTotals(_ totals: [String: Int]) {
        lock.lock()
        let ledger = ledgerRef
        if ledger == nil { pendingTotals = totals }
        lock.unlock()
        ledger?.noteStoredTotals(totals)
    }

    // MARK: - Reading state (never touches the disk)

    /// True when the worker has the file open and the last drain
    /// wrote everything queued. False while opening, retrying, or
    /// after a failed write -- the meter gates background work on
    /// whether day totals are known, not on this flag alone.
    public var isPersistent: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storeOpen && persistenceReady
    }

    /// Rows held in memory because the disk has not accepted them.
    public var retainedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return retained.count
    }

    /// Asks the worker to retry opening/writing now. Never blocks.
    public func kick() {
        queue.async { [weak self] in self?.drainAttempt() }
    }

    // MARK: - Writing

    /// Queues one row for writing, in arrival order. Returns at
    /// once; the only work on the caller's thread is a brief lock.
    public func enqueue(_ record: UsageRecord, at: Date, day: String) {
        lock.lock()
        retained.append(.single(record, at: at, day: day))
        lock.unlock()
        kick()
    }

    /// Bounded flush: waits at most `maxWait` (1 second at quit) for
    /// the worker to write what it can, then -- if rows remain --
    /// writes them to the side file for the next launch and returns
    /// false. Never waits row-by-row on a locked file: each worker
    /// write attempt itself is bounded by a short busy timeout.
    /// Time held back from the drain wait so writing the side file
    /// fits inside the same budget (at most a quarter of it).
    static func sidefileReserve(total: TimeInterval) -> TimeInterval {
        min(0.25, max(0, total) * 0.25)
    }

    static func drainBudget(total: TimeInterval, sidefileReserve: TimeInterval) -> TimeInterval {
        max(0, total - sidefileReserve)
    }

    @discardableResult
    public func flush(maxWait: Duration = .seconds(1)) -> Bool {
        let total = Double(maxWait.components.seconds) + Double(maxWait.components.attoseconds) / 1e18
        let waitBudget = Self.drainBudget(total: total, sidefileReserve: Self.sidefileReserve(total: total))
        let done = DispatchSemaphore(value: 0)
        queue.async { [weak self] in
            self?.drainAttempt()
            done.signal()
        }
        _ = done.wait(timeout: .now() + waitBudget) == .success
        lock.lock()
        var drained = retained.isEmpty && storeOpen && persistenceReady
        lock.unlock()
        if !drained {
            // Inside the reserved slice of the total budget.
            writeSidefile()
            lock.lock()
            drained = retained.isEmpty && storeOpen && persistenceReady
            lock.unlock()
        }
        // Every row is on disk; a side file from an earlier
        // timed-out flush this session is stale, not pending.
        if drained { removeSessionSidefile() }
        return drained
    }

    /// Quit path: queues reservation rows for calls still running,
    /// then one bounded flush (at most 1 second), then the side
    /// file for whatever is left. Returns true when every row is in
    /// the usage file.
    @discardableResult
    public func finishAtQuit(reservationRows: [(record: UsageRecord, at: Date, day: String)]) -> Bool {
        for row in reservationRows {
            lock.lock()
            retained.append(.single(row.record, at: row.at, day: row.day))
            lock.unlock()
        }
        if !reservationRows.isEmpty { kick() }
        return flush(maxWait: .seconds(1))
    }

    /// Stored rows for a day range, after a drain attempt on the
    /// worker. Nil when no store could be opened. Async: it must
    /// never wait synchronously behind queued retries.
    public func storedRows(fromDay: String, throughDay: String) async -> [UsageRow]? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else { continuation.resume(returning: nil); return }
                drainAttempt()
                continuation.resume(returning: store.flatMap { try? $0.storedRows(fromDay: fromDay, throughDay: throughDay) })
            }
        }
    }

    /// The whole usage table as CSV, after a drain attempt on the
    /// worker. Nil when no store could be opened. Async for the
    /// same reason as `storedRows`.
    public func csvExport() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else { continuation.resume(returning: nil); return }
                drainAttempt()
                continuation.resume(returning: store.flatMap { try? $0.csvExport() })
            }
        }
    }

    /// Marks a suggestion taken or passed, on disk when possible and
    /// in the retained rows otherwise. Async for the same reason as
    /// `storedRows`: the caller is usually the main thread at quit.
    @discardableResult
    public func markOutcome(callID: UUID, outcome: SuggestionOutcome) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else { continuation.resume(returning: false); return }
                drainAttempt()
                lock.lock()
                if retained.contains(where: { $0.record.callID == callID }) {
                    markedOutcomes[callID] = outcome
                    lock.unlock()
                    continuation.resume(returning: true)
                    return
                }
                lock.unlock()
                let marked = store.map { (try? $0.markOutcome(callID: callID, outcome: outcome)) ?? false } ?? false
                continuation.resume(returning: marked)
            }
        }
    }

    // MARK: - Side file

    /// This session's side file. Unique per session so one bad
    /// session's unwritten rows are never overwritten by the next.
    private var sessionSidefilePath: String? {
        path.map { "\($0).pending-\(sessionID.uuidString).json" }
    }

    /// Every pending side file next to the usage file: this
    /// session's predecessors (per-session names only).
    private var pendingSidefilePaths: [String] {
        guard let path else { return [] }
        let url = URL(fileURLWithPath: path)
        let directory = url.deletingLastPathComponent().path
        let base = url.lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return names
            .filter { $0.hasPrefix(base + ".pending-") && $0.hasSuffix(".json") }
            .sorted()
            .map { (directory as NSString).appendingPathComponent($0) }
    }

    private func removeSessionSidefile() {
        if let sessionSidefilePath { try? FileManager.default.removeItem(atPath: sessionSidefilePath) }
    }

    /// Writes every not-yet-stored row to the side file, next to the
    /// usage file. Best effort: a read-only folder keeps the rows in
    /// memory only, and quit proceeds rather than hanging.
    private func writeSidefile() {
        guard let sessionSidefilePath else { return }
        lock.lock()
        let rows = retained
        let marks = markedOutcomes
        lock.unlock()
        guard !rows.isEmpty else { return }
        let encoded = rows.map { row in
            SidefileRow(
                callID: row.record.callID.uuidString,
                at: Self.utcTimestamp(row.at),
                day: row.day,
                job: row.record.job.rawValue,
                model: row.record.model,
                noteID: row.record.noteID?.uuidString,
                tokensIn: row.record.use.input,
                tokensCached: row.record.use.cached,
                tokensOut: row.record.use.output,
                tokensThinking: row.record.use.thinking,
                costMicros: row.record.use.costMicros,
                estimated: row.record.use.estimated,
                outcome: row.record.outcome.rawValue,
                mark: marks[row.record.callID]?.rawValue
            )
        }
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        try? data.write(to: URL(fileURLWithPath: sessionSidefilePath), options: [.atomic])
        // The worker may have drained everything while this wrote:
        // the side file is stale then, and leaving it would import
        // already-stored rows again at the next reopen.
        lock.lock()
        let drainedMeanwhile = retained.isEmpty && storeOpen && persistenceReady
        lock.unlock()
        if drainedMeanwhile { removeSessionSidefile() }
    }

    /// Imports every pending side file from previous runs. Runs on
    /// the worker right after opening, before totals are loaded, so
    /// the loaded totals include them. Each file is removed only
    /// after every row is stored (duplicates by `call_id` count as
    /// stored). A file that cannot be read is left for the next
    /// launch; only content that fails to decode is set aside as
    /// damaged. Rows whose job this build does not know are stored
    /// under their raw job name.
    private func importSidefiles(using store: UsageStore) throws {
        for sidefilePath in pendingSidefilePaths {
            let url = URL(fileURLWithPath: sidefilePath)
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                // Short read failure is not damage: keep the file
                // and try again at the next open.
                continue
            }
            let rows: [SidefileRow]
            do {
                rows = try JSONDecoder().decode([SidefileRow].self, from: data)
            } catch {
                let corrupt = sidefilePath + ".corrupt"
                try? FileManager.default.removeItem(atPath: corrupt)
                try? FileManager.default.moveItem(atPath: sidefilePath, toPath: corrupt)
                continue
            }
            for row in rows {
                guard let callID = UUID(uuidString: row.callID) else { continue }
                let use = TokenUse(input: row.tokensIn, cached: row.tokensCached, output: row.tokensOut,
                                   thinking: row.tokensThinking, costMicros: row.costMicros, estimated: row.estimated)
                let background = ModelJob(rawValue: row.job)?.isBackground ?? false
                do {
                    try store.appendRaw(
                        callID: callID,
                        at: Self.utcTimestampDate(row.at) ?? Date(),
                        day: row.day, jobRaw: row.job, background: background,
                        model: row.model, noteID: row.noteID.flatMap(UUID.init(uuidString:)),
                        use: use, outcomeRaw: row.outcome == "completed" ? nil : row.outcome
                    )
                } catch let error as SQLiteError where error == .constraintFailed(code: error.code) {
                    // Already in the table (imported before a crash,
                    // or written this session): exactly-once comes
                    // from the UNIQUE call_id. Still settle the
                    // ledger below so the row is not counted twice
                    // (stored base plus in-memory unpersisted).
                }
                // Any other error propagates: the caller closes the
                // store and retries, and this file stays put.
                currentLedger()?.notePersisted(callID: callID, total: use.total, day: row.day)
                if let markRaw = row.mark, let mark = SuggestionOutcome(rawValue: markRaw) {
                    _ = try? store.markOutcome(callID: callID, outcome: mark)
                }
            }
            try? FileManager.default.removeItem(atPath: sidefilePath)
        }
    }

    private static func utcTimestamp(_ date: Date) -> String {
        UsageStore.utcTimestamp(date)
    }

    private static func utcTimestampDate(_ text: String) -> Date? {
        UsageStore.utcFormatter.date(from: text)
    }

    /// Device+inode identity of the usage file, reused as the
    /// shared UTC formatter is: cheap, and catches a file deleted
    /// and recreated under us (writes would land in a ghost).
    static func fileKey(of path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return "\(device.uint64Value):\(inode.uint64Value)"
    }

    // MARK: - Worker loop (queue only below)

    /// Opens the store if needed, then writes retained rows oldest
    /// first. Stops at the first failure, keeps the rest, and
    /// schedules a retry with back-off that clears itself once a
    /// drain succeeds -- no foreground call needed to recover.
    private func drainAttempt() {
        guard ensureOpen() else { return }
        while true {
            lock.lock()
            let row = retained.first
            lock.unlock()
            guard let row else {
                lock.lock()
                persistenceReady = store != nil
                lock.unlock()
                // Nothing retained and the store is open: rows an
                // earlier timed-out flush put in this session's
                // side file have landed, so the file is stale.
                if store != nil { removeSessionSidefile() }
                return
            }
            if storeFileChanged() {
                // Deleted or recreated under us: close the ghost
                // connection and reopen at the same path before
                // writing more, or rows would land in an unlinked file.
                closeStore()
                guard ensureOpen() else { return }
                continue
            }
            do {
                try store?.append(row.record, at: row.at, day: row.day)
            } catch {
                if let sqliteError = error as? SQLiteError, case .constraintFailed = sqliteError {
                    // Already stored (a retry, a reservation row
                    // followed by the real one, or an import of this
                    // session's side file): drop and continue. The
                    // ledger settle is a no-op when the import moved
                    // the count already, so it cannot double-count.
                    removeRetained(row)
                    currentLedger()?.notePersisted(callID: row.record.callID, total: row.total, day: row.day)
                    backoffStep = 0
                    damagedBackoffStep = 0
                    lock.lock()
                    let mark = markedOutcomes.removeValue(forKey: row.record.callID)
                    lock.unlock()
                    if let mark { _ = try? store?.markOutcome(callID: row.record.callID, outcome: mark) }
                    continue
                }
                lock.lock()
                persistenceReady = false
                lock.unlock()
                if let sqliteError = error as? SQLiteError, case .busy = sqliteError {
                    // Locked by someone else: keep the connection,
                    // the retry writes again shortly.
                    scheduleRetry()
                } else {
                    // Read-only, recreated, damaged: this connection
                    // will never land a write. Close it so the retry
                    // reopens the file as it now is.
                    closeStore()
                    scheduleRetry()
                }
                return
            }
            removeRetained(row)
            currentLedger()?.notePersisted(callID: row.record.callID, total: row.total, day: row.day)
            // A landed write is the only thing that clears back-off.
            backoffStep = 0
            damagedBackoffStep = 0
            lock.lock()
            let mark = markedOutcomes.removeValue(forKey: row.record.callID)
            lock.unlock()
            if let mark { _ = try? store?.markOutcome(callID: row.record.callID, outcome: mark) }
        }
    }

    private func removeRetained(_ row: PendingRow) {
        lock.lock()
        defer { lock.unlock() }
        if retained.first?.record.callID == row.record.callID {
            retained.removeFirst()
        } else if let index = retained.firstIndex(where: { $0.record.callID == row.record.callID }) {
            retained.remove(at: index)
        }
    }

    /// Whether the file at `path` is gone or a different file than
    /// the one the open store is writing to. Worker queue only.
    private func storeFileChanged() -> Bool {
        guard let path else { return false }
        guard let storeFileKey else { return !FileManager.default.fileExists(atPath: path) }
        return Self.fileKey(of: path) != storeFileKey
    }

    private func closeStore() {
        store?.close()
        store = nil
        storeFileKey = nil
        lock.lock()
        storeOpen = false
        persistenceReady = false
        lock.unlock()
    }

    /// Opens and migrates the store when there is none, imports any
    /// side file, and publishes confirmed totals. On failure the
    /// schedule-retry path runs and false is returned. The parent
    /// directory is created here, on the worker, so a missing
    /// Application Support folder recovers by itself.
    private func ensureOpen() -> Bool {
        if store != nil {
            if storeFileChanged() {
                closeStore()
            } else {
                return true
            }
        }
        if let path {
            let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        do {
            // Short busy timeout: a locked file fails this attempt
            // fast and the retry loop comes back, instead of one
            // append (or the quit flush) waiting seconds per row.
            let opened = try UsageStore(path: path, busyTimeoutMs: 200)
            store = opened
            try importSidefiles(using: opened)
            let totals = try opened.dayTotals()
            publishTotals(totals)
            storeFileKey = path.flatMap(Self.fileKey(of:))
            lock.lock()
            storeOpen = true
            persistenceReady = true
            lock.unlock()
            // Back-off is NOT reset here: a file that opens but
            // refuses writes would reopen in a tight loop. It resets
            // only after a successful write in `drainAttempt`.
            return true
        } catch {
            store?.close()
            store = nil
            storeFileKey = nil
            lock.lock()
            storeOpen = false
            persistenceReady = false
            lock.unlock()
            scheduleRetry(damaged: Self.isDamaged(error))
            return false
        }
    }

    /// A damaged or newer-version file will not fix itself in
    /// milliseconds; its retries back off to minutes. Anything else
    /// (locked, missing directory, read-only) retries quickly.
    static func isDamaged(_ error: Error) -> Bool {
        guard let sqliteError = error as? SQLiteError else { return false }
        switch sqliteError {
        case .newerVersion: return true
        case .openFailed(let code), .prepareFailed(let code), .stepFailed(let code):
            // SQLITE_CORRUPT (11) / SQLITE_NOTADB (26).
            return code == 11 || code == 26
        default:
            return false
        }
    }

    private func scheduleRetry(damaged: Bool = false) {
        guard !retryScheduled else { return }
        retryScheduled = true
        let delay: TimeInterval
        if damaged {
            let delays: [TimeInterval] = [60, 120, 300, 600]
            delay = delays[min(damagedBackoffStep, delays.count - 1)]
            damagedBackoffStep += 1
        } else {
            let delays: [TimeInterval] = [0.05, 0.1, 0.25, 0.5, 1, 2]
            delay = delays[min(backoffStep, delays.count - 1)]
            backoffStep += 1
        }
        scheduleAfter(delay) { [weak self] in
            guard let self else { return }
            queue.async { [weak self] in
                guard let self else { return }
                retryScheduled = false
                drainAttempt()
            }
        }
    }
}
