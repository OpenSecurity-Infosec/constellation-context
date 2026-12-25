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
/// written to a small side file (`<usage file>.pending.json`: ids,
/// job, model and numbers only), which the worker imports exactly
/// once at the next successful open -- `call_id` is UNIQUE, so a
/// crash between import and side-file removal cannot double-count.
/// A damaged or newer-version usage file is never deleted or
/// recreated by this code; opening it simply keeps failing (and
/// retrying) until the file itself changes.
public final class UsageRecorder: @unchecked Sendable {
    struct PendingRow: Sendable {
        var record: UsageRecord
        var at: Date
        var day: String
        /// Every call folded into this row (more than one only after
        /// compaction): used to settle the ledger exactly once.
        var mergedCallIDs: [UUID]

        static func single(_ record: UsageRecord, at: Date, day: String) -> PendingRow {
            PendingRow(record: record, at: at, day: day, mergedCallIDs: [record.callID])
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
        var mergedCallIDs: [String]
    }

    private let path: String?
    private let retainedLimit: Int
    private let queue = DispatchQueue(label: "context.meter.usage-writer", qos: .utility)
    private let lock = NSLock()

    // Lock-guarded state, readable from any thread without touching
    // the disk or waiting for the worker.
    private var retained: [PendingRow] = []
    private var markedOutcomes: [UUID: SuggestionOutcome] = [:]
    private var storeOpen = false
    private var persistenceReady = false
    /// Confirmed day totals as last loaded/written by the worker;
    /// nil while no load has ever succeeded. The meter's own ledger
    /// is authoritative for gating; this backs `storedTotal(day:)`.
    private var totalsCache: [String: Int]?
    private var ledgerRef: MeterLedger?
    private var pendingTotals: [String: Int]?

    // Worker-queue-confined state.
    private var store: UsageStore?
    private var retryScheduled = false
    private var backoffStep = 0

    /// Creates the recorder and starts the worker. Opening the file
    /// happens on the worker -- never on the caller's thread, so
    /// constructing the shared meter from the main actor cannot
    /// block on a locked or migrating file. `path` nil means a
    /// private in-memory store (tests).
    public init(path: String?, retainedLimit: Int = 2_000) {
        self.path = path
        self.retainedLimit = max(1, retainedLimit)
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
        var cache = totalsCache ?? [:]
        for (day, total) in totals { cache[day] = max(cache[day] ?? 0, total) }
        totalsCache = cache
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

    /// The worker-confirmed stored total for a day, or nil while no
    /// load has succeeded (unknown is not zero). Session rows not yet
    /// written by the worker are not included; the meter's ledger
    /// adds those itself.
    public func storedTotal(day: String) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let totalsCache else { return nil }
        return totalsCache[day] ?? 0
    }

    /// Asks the worker to retry opening/writing now. Never blocks.
    public func kick() {
        queue.async { [weak self] in self?.drainAttempt() }
    }

    // MARK: - Writing

    /// Queues one row for writing, in arrival order. Returns at
    /// once; the only work on the caller's thread is a brief lock
    /// and, past `retainedLimit`, grouping the retained rows.
    public func enqueue(_ record: UsageRecord, at: Date, day: String) {
        lock.lock()
        retained.append(.single(record, at: at, day: day))
        if retained.count > retainedLimit { compactLocked() }
        lock.unlock()
        kick()
    }

    /// Joins retained rows into one row per job, model, day, note id
    /// and outcome (oldest first), so a long disk outage cannot grow
    /// memory without bound and no token count is lost. Token counts
    /// are summed; the cost is nil when any folded row is unpriced.
    private func compactLocked() {
        struct Key: Hashable {
            var job: ModelJob
            var model: String
            var day: String
            var noteID: UUID?
            var outcome: ModelOutcome
        }
        var order: [Key] = []
        var groups: [Key: PendingRow] = [:]
        var groupMarks: [Key: SuggestionOutcome] = [:]
        for row in retained {
            let key = Key(job: row.record.job, model: row.record.model, day: row.day,
                          noteID: row.record.noteID, outcome: row.record.outcome)
            if var group = groups[key] {
                var use = group.record.use
                use.input += row.record.use.input
                use.cached += row.record.use.cached
                use.output += row.record.use.output
                use.thinking += row.record.use.thinking
                use.costMicros = (group.record.use.costMicros != nil && row.record.use.costMicros != nil)
                    ? (group.record.use.costMicros ?? 0) + (row.record.use.costMicros ?? 0) : nil
                use.estimated = group.record.use.estimated || row.record.use.estimated
                group.record.use = use
                group.mergedCallIDs.append(contentsOf: row.mergedCallIDs)
                groups[key] = group
            } else {
                order.append(key)
                groups[key] = row
            }
            if groupMarks[key] == nil {
                for callID in row.mergedCallIDs {
                    if let mark = markedOutcomes[callID] { groupMarks[key] = mark; break }
                }
            }
        }
        retained = order.compactMap { groups[$0] }
        for (key, mark) in groupMarks {
            if let first = groups[key]?.record.callID { markedOutcomes[first] = mark }
        }
    }

    /// Bounded flush: waits at most `maxWait` (1 second at quit) for
    /// the worker to write what it can, then -- if rows remain --
    /// writes them to the side file for the next launch and returns
    /// false. Never waits row-by-row on a locked file: each worker
    /// write attempt itself is bounded by a short busy timeout.
    @discardableResult
    public func flush(maxWait: Duration = .seconds(1)) -> Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async { [weak self] in
            self?.drainAttempt()
            done.signal()
        }
        let seconds = Double(maxWait.components.seconds) + Double(maxWait.components.attoseconds) / 1e18
        if done.wait(timeout: .now() + max(seconds, 0)) != .success {
            writeSidefile()
            return false
        }
        lock.lock()
        let drained = retained.isEmpty && storeOpen && persistenceReady
        lock.unlock()
        if !drained { writeSidefile() }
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
            if retained.count > retainedLimit { compactLocked() }
            lock.unlock()
        }
        if !reservationRows.isEmpty { kick() }
        return flush(maxWait: .seconds(1))
    }

    /// Stored rows for a day range, after a drain attempt on the
    /// worker. Nil when no store could be opened. Called by the
    /// usage screen (card M3) off the main thread.
    public func storedRows(fromDay: String, throughDay: String) -> [UsageRow]? {
        var result: [UsageRow]?
        queue.sync { [weak self] in
            guard let self else { return }
            drainAttempt()
            result = store.flatMap { try? $0.storedRows(fromDay: fromDay, throughDay: throughDay) }
        }
        return result
    }

    /// Marks a suggestion taken or passed, on disk when possible and
    /// in the retained rows otherwise.
    @discardableResult
    public func markOutcome(callID: UUID, outcome: SuggestionOutcome) -> Bool {
        var marked = false
        queue.sync { [weak self] in
            guard let self else { return }
            drainAttempt()
            lock.lock()
            if retained.contains(where: { $0.mergedCallIDs.contains(callID) }) {
                markedOutcomes[callID] = outcome
                lock.unlock()
                marked = true
                return
            }
            lock.unlock()
            if let store {
                marked = (try? store.markOutcome(callID: callID, outcome: outcome)) ?? false
            }
        }
        return marked
    }

    // MARK: - Side file

    private var sidefilePath: String? {
        path.map { $0 + ".pending.json" }
    }

    /// Writes every not-yet-stored row to the side file, next to the
    /// usage file. Best effort: a read-only folder keeps the rows in
    /// memory only, and quit proceeds rather than hanging.
    private func writeSidefile() {
        guard let sidefilePath else { return }
        lock.lock()
        let rows = retained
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
                mergedCallIDs: row.mergedCallIDs.map(\.uuidString)
            )
        }
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        try? data.write(to: URL(fileURLWithPath: sidefilePath), options: [.atomic])
    }

    /// Imports side-file rows written by a previous run. Runs on the
    /// worker right after opening, before totals are loaded, so the
    /// loaded totals include them. The side file is removed only
    /// after every row is stored (duplicates by `call_id` count as
    /// stored); a corrupt side file is set aside, not deleted, and
    /// never blocks the store.
    private func importSidefile(using store: UsageStore) throws {
        guard let sidefilePath, FileManager.default.fileExists(atPath: sidefilePath) else { return }
        let url = URL(fileURLWithPath: sidefilePath)
        guard let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([SidefileRow].self, from: data) else {
            try? FileManager.default.moveItem(atPath: sidefilePath, toPath: sidefilePath + ".corrupt")
            return
        }
        for row in rows {
            guard let callID = UUID(uuidString: row.callID), let job = ModelJob(rawValue: row.job) else { continue }
            let use = TokenUse(input: row.tokensIn, cached: row.tokensCached, output: row.tokensOut,
                               thinking: row.tokensThinking, costMicros: row.costMicros, estimated: row.estimated)
            let record = UsageRecord(
                job: job, model: row.model, use: use,
                outcome: ModelOutcome(rawValue: row.outcome) ?? .failed,
                callID: callID, noteID: row.noteID.flatMap(UUID.init(uuidString:))
            )
            do {
                try store.append(record, at: Self.utcTimestampDate(row.at) ?? Date(), day: row.day)
            } catch let error as SQLiteError where error == .constraintFailed(code: error.code) {
                // Already in the table (imported before a crash):
                // exactly-once comes from the UNIQUE call_id.
                continue
            }
        }
        try? FileManager.default.removeItem(atPath: sidefilePath)
    }

    private static func utcTimestamp(_ date: Date) -> String {
        UsageStore.utcTimestamp(date)
    }

    private static func utcTimestampDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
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
                return
            }
            if path != nil, !FileManager.default.fileExists(atPath: path ?? "") {
                // Deleted under us: close the ghost connection and
                // reopen at the same path before writing more.
                closeStore()
                guard ensureOpen() else { return }
                continue
            }
            do {
                try store?.append(row.record, at: row.at, day: row.day)
            } catch {
                if let sqliteError = error as? SQLiteError, case .constraintFailed = sqliteError {
                    // Already stored (a retry, or a reservation row
                    // followed by the real one): drop and continue.
                    removeRetained(row)
                    continue
                }
                lock.lock()
                persistenceReady = false
                lock.unlock()
                scheduleRetry()
                return
            }
            removeRetained(row)
            lock.lock()
            if var cache = totalsCache {
                cache[row.day] = (cache[row.day] ?? 0) + row.total
                totalsCache = cache
            }
            lock.unlock()
            currentLedger()?.notePersisted(callIDs: row.mergedCallIDs, total: row.total, day: row.day)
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
        } else if let index = retained.firstIndex(where: { $0.mergedCallIDs.contains(row.record.callID) }) {
            retained.remove(at: index)
        }
    }

    private func closeStore() {
        store?.close()
        store = nil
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
        if let store {
            if path != nil, !FileManager.default.fileExists(atPath: path ?? "") {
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
            try importSidefile(using: opened)
            let totals = try opened.dayTotals()
            publishTotals(totals)
            lock.lock()
            storeOpen = true
            persistenceReady = true
            lock.unlock()
            backoffStep = 0
            return true
        } catch {
            store?.close()
            store = nil
            lock.lock()
            storeOpen = false
            persistenceReady = false
            lock.unlock()
            scheduleRetry()
            return false
        }
    }

    private func scheduleRetry() {
        guard !retryScheduled else { return }
        retryScheduled = true
        let delays: [TimeInterval] = [0.05, 0.1, 0.25, 0.5, 1, 2]
        let delay = delays[min(backoffStep, delays.count - 1)]
        backoffStep += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            retryScheduled = false
            drainAttempt()
        }
    }
}
