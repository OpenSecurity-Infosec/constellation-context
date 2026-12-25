import ContextDomain
import ContextVault
import CryptoKit
import Foundation

/// One pad's notes as Markdown files in the base vault (ADR-0001).
///
/// Live notes are files in `folder`; The Void is `trash`. Ids, trash
/// dates, and expiry live in a derived index under `.context/`; losing it
/// only resets ids and trash ages. File contents are exactly what the
/// user typed — no frontmatter is added.
public final class NoteStore: @unchecked Sendable {
    public struct Options: Sendable {
        /// Fixed file stem for single-note pads (a project's `context`).
        public var singleNoteStem: String?
        /// New notes expire after this long unless edited (clipboard).
        public var expireAfter: TimeInterval?

        public init(singleNoteStem: String? = nil, expireAfter: TimeInterval? = nil) {
            self.singleNoteStem = singleNoteStem
            self.expireAfter = expireAfter
        }
    }

    public let vault: BaseVault
    public let folder: URL
    public let trashFolder: URL
    public let indexURL: URL
    public let options: Options
    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]
    private var index = Index()
    private var outsideChanges: [UUID: OutsideChange] = [:]
    /// The files of notes that are no longer in the folder.
    private var departed: [UUID: (url: URL, identity: FileIdentity?)] = [:]
    /// The clock for `Doubt`. Tests have their own.
    var now: @Sendable () -> Date = { Date() }
    /// Tests put another program's save right before it, or have it fail.
    var swap: @Sendable (URL, URL) -> Int32 = VaultFile.swap
    /// Called while long texts are joined, outside the lock. For tests.
    var whileJoining: (@Sendable () -> Void)?
    private var prepared: [UUID: Prepared] = [:]
    /// For a note whose file can't be written to: its copy, the note's text in
    /// it, and what the copy says.
    private var keptBeside: [UUID: (copy: UUID, of: String, text: String)] = [:]
    /// What the conflict copies hold, so that each is read once.
    private var copies: [String: Copy] = [:]
    /// The copies made for a note since the start, which may have been under
    /// another name then.
    private var copiesMade: [UUID: Set<String>] = [:]

    /// What a save did about a file that another app had changed since the
    /// store last read or wrote it.
    public enum OutsideChange: Equatable, Sendable {
        /// Different lines were changed, so the file now has both edits. The
        /// note's text here is still only the person's until `reloadFromDisk`.
        case merged
        /// The same lines were changed. The note has the person's there, and
        /// the other version is a note of its own in the same folder. Its id
        /// is nil when that version isn't readable as text.
        case keptBoth(copy: UUID?)
        /// The file is locked. It was left alone, and the text stays unsaved
        /// until a later save finds it unlocked.
        case readOnly
    }

    struct Entry {
        var note: ContextNote
        /// Nil until the note first has text; empty notes never litter disk.
        var url: URL?
        /// The file as we last read or wrote it, to spot external edits.
        var stamp: FileStamp?
        var dirty = false
        /// The note's text when it was last in step with the file: what the
        /// person's typing since then is an edit of. Shares the note's
        /// storage until they type.
        var base = ""
        /// Hash of the file's bytes as last read or written.
        var diskHash: SHA256Digest?
        /// The file also has an outside edit this text doesn't show yet.
        var behind = false
        var identity: FileIdentity?
        var doubt: Doubt?
    }

    /// A file that is suddenly empty or not text is probably being written.
    /// It is a change only when a second look, `moment` later, finds the same.
    struct Doubt {
        var hash: SHA256Digest
        /// The file's date: emptied again is another matter.
        var written: Date?
        var since: Date
        var isSettled = false
    }

    public static let moment: TimeInterval = 1

    /// A join made before the lock was taken; good only for the same texts.
    private struct Prepared {
        var base: String, mine: String
        var data: Data
        var joined: NoteMerge
    }

    private struct Copy {
        var stamp: FileStamp
        var hash: SHA256Digest
        var isPrivate: Bool
        /// Hashes of its lines. Empty when it isn't text.
        var lines: Set<Int>
    }

    struct Index: Codable {
        var version = 1
        var notes: [String: Record] = [:]

        struct Record: Codable {
            var id: UUID
            var createdAt: Date?
            var trashedAt: Date?
            var expiresAt: Date?
        }
    }

    /// The Scratch pad: `Scratch/`, the vault's top-level `.trash/`, and
    /// `.context/index.json`.
    public convenience init(vault: BaseVault) {
        self.init(vault: vault, folder: vault.scratch, trash: vault.trash, index: vault.index)
    }

    public init(vault: BaseVault, folder: URL, trash: URL, index: URL, options: Options = Options()) {
        self.vault = vault
        self.folder = folder
        self.trashFolder = trash
        self.indexURL = index
        self.options = options
        try? vault.ensure()
        for dir in [folder, trash] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        lock.withLock {
            loadIndex()
            takeUpDrafts()
            scan()
        }
    }

    public func rename(id: UUID, name: String) throws {
        try lock.withLock {
            guard var entry = entries[id], let old = entry.url,
                  !entry.note.isTrashed, options.singleNoteStem == nil else {
                throw WorkspaceError.noSuchNote
            }
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
                  !name.contains(":") else { throw WorkspaceError.badRange }
            let stem = name.hasSuffix(".md") ? String(name.dropLast(3)) : name
            guard !stem.isEmpty else { throw WorkspaceError.badRange }
            let destination = folder.appendingPathComponent(stem + ".md")
            if old == destination { return }
            do { try VaultFile.move(old, to: destination) } catch let error as POSIXError where error.code == .EEXIST {
                throw WorkspaceError.badRange
            }
            if let oldKey = vault.relativePath(of: old), let newKey = vault.relativePath(of: destination) {
                index.notes[newKey] = index.notes.removeValue(forKey: oldKey)
            }
            entry.url = destination
            entries[id] = entry
            saveIndex()
        }
    }

    // MARK: - Reads

    public var liveNotes: [ContextNote] {
        lock.withLock {
            entries.values.map(\.note)
                .filter { !$0.isTrashed && !isExpired($0) }
                .sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    public var voidNotes: [ContextNote] {
        lock.withLock {
            entries.values.map(\.note)
                .filter(\.isTrashed)
                .sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
        }
    }

    public func note(id: UUID) -> ContextNote? {
        lock.withLock { entries[id]?.note }
    }

    public var allNotes: [ContextNote] {
        lock.withLock { entries.values.map(\.note) }
    }

    /// File backing a note, once it has been written.
    public func fileURL(id: UUID) -> URL? {
        lock.withLock { entries[id]?.url }
    }

    /// The note's file as last seen, also after it left the folder.
    public func file(id: UUID) -> (url: URL, identity: FileIdentity?)? {
        lock.withLock { entries[id].flatMap { entry in entry.url.map { ($0, entry.identity) } } ?? departed[id] }
    }

    /// Whether the note has text that isn't in its file.
    public func isUnsaved(id: UUID) -> Bool {
        lock.withLock { entries[id]?.dirty ?? false }
    }

    /// Whether a file has to be looked at again after `moment`.
    public var isInDoubt: Bool {
        lock.withLock { entries.values.contains { $0.doubt.map { !$0.isSettled } ?? false } }
    }

    /// Lets go of a note whose file went to another folder, with what was
    /// typed and the text it was typed into. Nil when nothing is unsaved.
    public func release(id: UUID) -> (text: String, base: String)? {
        lock.withLock {
            guard let entry = entries[id], entry.dirty else { return nil }
            entries[id] = nil
            departed[id] = nil
            return (entry.note.text, entry.base)
        }
    }

    /// The outside change the last saves of this note met, once: asking
    /// clears it.
    public func takeOutsideChange(id: UUID) -> OutsideChange? {
        lock.withLock { outsideChanges.removeValue(forKey: id) }
    }

    // MARK: - Writes

    @discardableResult
    public func create(text: String = "") -> ContextNote {
        lock.withLock {
            if options.singleNoteStem != nil, let existing = entries.values.first(where: { !$0.note.isTrashed }) {
                return existing.note
            }
            let text = text.withoutMark
            var note = ContextNote(text: text)
            note.expiresAt = options.expireAfter.map { note.createdAt.addingTimeInterval($0) }
            entries[note.id] = Entry(note: note)
            if !text.isEmpty { write(note.id) }
            if note.expiresAt != nil { record(note.id) { $0.expiresAt = note.expiresAt } }
            return note
        }
    }

    /// Replaces the note's text and saves it. `base` is the text it was made
    /// from; without one, that is what the file said. Typing that isn't in
    /// `base` is joined in. Where both changed the same words nothing happens
    /// and this throws `WorkspaceError.changedSince`: read the note again.
    public func update(id: UUID, text: String, from base: String? = nil) throws {
        prepare(id, text: text)
        try lock.withLock {
            guard let entry = entries[id] else { return }
            let typed = entry.note.text, base = base ?? entry.base
            var text = text
            if entry.dirty, !base.isSame(as: typed), !text.isSame(as: typed) {
                let joined = NoteMerge.join(base: base, mine: typed, theirs: text, hidden: vault.hiddenList.tags(), body: LineMerge.join)
                guard joined.lost.isEmpty else { throw WorkspaceError.changedSince }
                text = joined.text
            }
            edit(id, text: text)
            write(id, certain: true)
        }
    }

    /// Memory-only text update for the keystroke path. The caller coalesces
    /// disk writes via flush() so typing never blocks on file I/O.
    public func stage(id: UUID, text: String) {
        lock.withLock {
            guard entries[id] != nil else { return }
            edit(id, text: text)
            entries[id]?.dirty = true
        }
    }

    /// Text change shared by update and stage. Editing a note that would
    /// expire (a clipboard entry) keeps it.
    private func edit(_ id: UUID, text: String) {
        guard let old = entries[id]?.note.text, !old.isSame(as: text) else { return }
        // The mark is the file's, and `put` keeps it there.
        let text = text.withoutMark
        guard !old.isSame(as: text) else { return }
        entries[id]?.note.text = text
        entries[id]?.note.updatedAt = Date()
        if options.expireAfter != nil, entries[id]?.note.expiresAt != nil {
            entries[id]?.note.expiresAt = nil
            record(id) { $0.expiresAt = nil }
        }
    }

    /// Writes staged changes to disk. Safe to call redundantly. A note that
    /// could not be saved stays staged, and so does one whose file is in
    /// doubt or in another folder now, unless this is the last chance.
    public func flush(certain: Bool = false) {
        prepare()
        lock.withLock {
            for id in entries.keys where entries[id]?.dirty == true { write(id, certain: certain) }
        }
    }

    public func trash(id: UUID) {
        prepare(id)
        lock.withLock {
            guard entries[id] != nil else { return }
            if entries[id]?.dirty == true { write(id, certain: true) }
            let now = Date()
            entries[id]?.note.trashedAt = now
            guard let url = entries[id]?.url else {
                // Never written: nothing to keep.
                entries[id] = nil
                return
            }
            move(id, from: url, to: trashFolder)
            record(id) { $0.trashedAt = now }
        }
    }

    public func restore(id: UUID) {
        lock.withLock { restoreLocked(id: id, now: Date()) }
    }

    public struct BulkRestoreResult: Equatable, Sendable {
        public var restored: Int
        public var skippedExpired: Int

        public init(restored: Int, skippedExpired: Int) {
            self.restored = restored
            self.skippedExpired = skippedExpired
        }
    }

    /// Restores several trashed notes in one action. Notes past `expiresAt`
    /// are skipped (left for garbage collection) and counted.
    public func restoreMany(ids: [UUID], now: Date = Date()) -> BulkRestoreResult {
        lock.withLock {
            var restored = 0, skipped = 0
            for id in ids {
                guard let note = entries[id]?.note, note.isTrashed else { continue }
                if let exp = note.expiresAt, exp <= now {
                    skipped += 1
                    continue
                }
                restoreLocked(id: id, now: now)
                restored += 1
            }
            return BulkRestoreResult(restored: restored, skippedExpired: skipped)
        }
    }

    /// Sets or clears a hard expiry on a note.
    public func setExpiry(id: UUID, at date: Date?) {
        lock.withLock {
            guard entries[id] != nil else { return }
            entries[id]?.note.expiresAt = date
            record(id) { $0.expiresAt = date }
        }
    }

    public func destroy(id: UUID) {
        lock.withLock { destroyLocked(id: id) }
    }

    /// Deletes trashed notes older than 30 days and notes past `expiresAt`.
    public func collectGarbage(now: Date = Date()) {
        lock.withLock {
            let doomed = entries.values.map(\.note).filter { note in
                if let exp = note.expiresAt, exp <= now { return true }
                if let t = note.trashedAt, now.timeIntervalSince(t) > 30 * 24 * 3600 { return true }
                return false
            }
            for note in doomed { destroyLocked(id: note.id) }
        }
    }

    /// Picks up edits made by other apps (Obsidian, an editor, sync).
    /// A file changed on disk replaces the in-memory note unless that note
    /// has unsaved typing; then that is saved first, as `OutsideChange` says.
    @discardableResult
    public func reloadFromDisk() -> Bool {
        prepare()
        return lock.withLock { scan() }
    }

    // MARK: - Private

    /// Joining long texts takes a while, so it is done before the lock is
    /// taken. `save` uses the result only if neither the note nor the file
    /// has moved since, and joins again if so.
    private func prepare(_ id: UUID? = nil, text: String? = nil) {
        let work = lock.withLock {
            prepared = [:]
            return entries.compactMap { key, entry -> (id: UUID, url: URL, base: String, mine: String)? in
                guard id == nil || id == key, text != nil || entry.dirty, let url = entry.url, let stamp = FileStamp(of: url),
                      stamp != entry.stamp || entry.behind else { return nil }
                let mine = text ?? entry.note.text
                return entry.base.utf8.count + mine.utf8.count + Int(stamp.size) > 200_000 ? (key, url, entry.base, mine) : nil
            }
        }
        for one in work {
            guard let data = try? Data(contentsOf: one.url), let theirs = Self.decode(data), !theirs.isEmpty else { continue }
            whileJoining?()
            let joined = NoteMerge.join(base: one.base, mine: one.mine, theirs: theirs, hidden: vault.hiddenList.tags(), body: LineMerge.join)
            lock.withLock { prepared[one.id] = Prepared(base: one.base, mine: one.mine, data: data, joined: joined) }
        }
    }

    private func restoreLocked(id: UUID, now: Date) {
        guard let entry = entries[id], entry.note.isTrashed else { return }
        entries[id]?.note.trashedAt = nil
        entries[id]?.note.updatedAt = now
        if let url = entry.url { move(id, from: url, to: folder) }
        record(id) { $0.trashedAt = nil }
    }

    private func destroyLocked(id: UUID) {
        if let url = entries[id]?.url {
            try? FileManager.default.removeItem(at: url)
            if let rel = vault.relativePath(of: url) { index.notes[rel] = nil }
            saveIndex()
        }
        entries[id] = nil
    }

    /// Returns the copy it had to make of an outside version, if any.
    @discardableResult
    private func write(_ id: UUID, certain: Bool = false) -> UUID? {
        guard var entry = entries[id] else { return nil }
        entry.dirty = false
        if entry.url == nil {
            guard !entry.note.text.isEmpty else {
                entries[id] = entry
                return nil
            }
            let target = entry.note.isTrashed ? trashFolder : folder
            let stem = options.singleNoteStem ?? NoteFileName.timestamp(entry.note.createdAt)
            guard let url = try? VaultFile.create(Data(entry.note.text.utf8), stem: stem, in: target) else {
                entry.dirty = true
                entries[id] = entry
                return nil
            }
            // Not `settle`d yet: the save below looks at what is there.
            entry.url = url
            entry.base = entry.note.text
            entry.diskHash = SHA256.hash(data: Data(entry.note.text.utf8))
            entry.behind = false
            if let rel = vault.relativePath(of: url) {
                index.notes[rel] = Index.Record(id: id, createdAt: entry.note.createdAt, expiresAt: entry.note.expiresAt)
                saveIndex()
            }
        }
        var copy: UUID?
        if entry.url != nil {
            let outcome = save(&entry, certain: certain)
            copy = outcome.copy
            if outsideChanges[id] == .readOnly { outsideChanges[id] = nil }
            // Nothing that comes after a copy matters more than the copy.
            if let change = outcome.change {
                if case .keptBoth = change { outsideChanges[id] = change }
                if outsideChanges[id] == nil { outsideChanges[id] = change }
            }
        }
        entries[id] = entry
        return copy
    }

    /// Writes the note over the file only if the file is still the one last
    /// seen. Otherwise the outside edit is joined in, and words that would get
    /// lost by that are kept as a copy.
    ///
    /// `Rewrite` has the write itself, and what another program can still do.
    private func save(_ entry: inout Entry, certain: Bool) -> (change: OutsideChange?, copy: UUID?) {
        let mine = entry.note.text
        var kept: Kept?
        // Stays staged unless a write below succeeds.
        entry.dirty = true
        // Joining takes time, so the file is read again before the write and
        // the work redone if it moved. A file that never rests waits for the
        // next save.
        for _ in 0..<4 {
            guard let url = entry.url else { break }
            entry.identity = FileIdentity(of: url) ?? entry.identity
            // A link is written through, but never to a place out of the vault.
            guard let file = FileSave.target(of: url, in: vault) else { return (.readOnly, keepBeside(entry.note, url)) }
            let stamp = FileStamp(of: file)
            if FileManager.default.isReadOnlyFile(at: file) { return (.readOnly, nil) }
            let data: Data
            do {
                data = try Data(contentsOf: file)
            } catch CocoaError.fileReadNoSuchFile {
                if let place = entry.identity?.location(in: vault) {
                    if adopt(&entry, at: place) { continue }
                    if !certain { break }
                }
                // Deleted elsewhere: the text goes back.
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = Data(mine.utf8)
                do { try VaultFile.create(data, at: url) } catch let error as POSIXError where error.code == .EEXIST { continue } catch { break }
                entry.settle(mine, file: data, says: mine, stamp: nil)
                break
            } catch {
                break
            }
            let hash = SHA256.hash(data: data)
            let isNew = hash != entry.diskHash
            let theirs = Self.decode(data)
            if !isNew, !entry.behind {
                // The same bytes under another name or date need no write.
                if theirs.map({ $0.isSame(as: mine) }) == true {
                    entry.settle(mine, file: data, says: mine, stamp: stamp)
                } else if put(mine, over: data, at: file, &entry, &kept) == nil {
                    continue
                }
                break
            }
            if isInDoubt(&entry, data, theirs, stamp), !certain { break }
            let joined = theirs.map { theirs in
                if let ready = prepared[entry.note.id], ready.data == data, ready.base.isSame(as: entry.base),
                   ready.mine.isSame(as: mine) { return ready.joined }
                return NoteMerge.join(base: entry.base, mine: mine, theirs: theirs, hidden: vault.hiddenList.tags(), body: LineMerge.join)
            }
            if joined?.lost.isEmpty != true {
                guard keep(data, joined?.lost, of: entry.note, beside: url, &kept) else { break }
            }
            guard (try? Data(contentsOf: file)) == data else { continue }
            if let joined, let theirs, joined.text.isSame(as: theirs) {
                entry.settle(mine, file: data, says: theirs, stamp: stamp)
            } else if put(joined?.text ?? mine, over: data, at: file, &entry, &kept) == nil {
                continue
            }
            if kept == nil, isNew, !entry.dirty { return (.merged, nil) }
            break
        }
        // The person's version stays the newer of the two.
        if kept != nil { entry.note.updatedAt = Date() }
        return (kept?.change, kept?.copy)
    }

    private typealias Kept = (change: OutsideChange, copy: UUID?)

    /// Keeps an outside version as a copy, unless one has the words already.
    /// False when it couldn't.
    private func keep(_ other: Data, _ lost: [String]?, of note: ContextNote, beside url: URL, _ kept: inout Kept?) -> Bool {
        if hasCopy(of: other, lost, note, beside: url) { return true }
        guard let copy = keepCopy(of: other, text: Self.decode(other), against: note.text, beside: url, trashedAt: note.trashedAt) else { return false }
        copiesMade[note.id, default: []].insert(copy.url.path)
        kept = (.keptBoth(copy: copy.id), copy.id)
        return true
    }

    /// Keeps a note's text beside its file, which can't be written to. While
    /// nobody else changes that copy, it follows the note.
    private func keepBeside(_ note: ContextNote, _ url: URL) -> UUID? {
        if let last = keptBeside[note.id], let copy = entries[last.copy], !copy.dirty, !copy.note.isTrashed,
           copy.note.text.isSame(as: last.text) {
            guard !note.text.isSame(as: last.of) else { return last.copy }
            let text = NoteMerge.copy(of: note.text, beside: last.text, hidden: vault.hiddenList.tags())
            entries[last.copy]?.note.text = text
            entries[last.copy]?.note.updatedAt = Date()
            write(last.copy, certain: true)
            keptBeside[note.id] = (last.copy, note.text, text)
            return last.copy
        }
        guard let id = keepCopy(of: Data(note.text.utf8), text: note.text, against: note.text, beside: url, trashedAt: note.trashedAt)?.id else { return nil }
        keptBeside[note.id] = (id, note.text, note.text)
        return id
    }

    /// Whether to wait for a second look at a file that is suddenly empty or
    /// not text; see `Doubt`.
    private func isInDoubt(_ entry: inout Entry, _ data: Data, _ text: String?, _ stamp: FileStamp?) -> Bool {
        guard text?.isEmpty != false, !entry.base.isEmpty else {
            entry.doubt = nil
            return false
        }
        let hash = SHA256.hash(data: data), written = stamp?.date, now = now()
        guard let doubt = entry.doubt, doubt.hash == hash, doubt.written == written else {
            entry.doubt = Doubt(hash: hash, written: written, since: now)
            return true
        }
        if now.timeIntervalSince(doubt.since) >= Self.moment { entry.doubt?.isSettled = true }
        return entry.doubt?.isSettled != true
    }

    /// The note's file has another name now, or is in the trash. False when it
    /// is in neither of this pad's folders.
    private func adopt(_ entry: inout Entry, at url: URL) -> Bool {
        let parent = vault.relativePath(of: url.deletingLastPathComponent())
        let isTrashed = parent == vault.relativePath(of: trashFolder)
        guard isTrashed || parent == vault.relativePath(of: folder) else { return false }
        guard let new = vault.relativePath(of: url) else { return false }
        if let old = entry.url.flatMap(vault.relativePath(of:)), old != new {
            index.notes[new] = index.notes.removeValue(forKey: old) ?? Index.Record(id: entry.note.id, createdAt: entry.note.createdAt)
            if isTrashed != entry.note.isTrashed {
                entry.note.trashedAt = isTrashed ? Date() : nil
                index.notes[new]?.trashedAt = entry.note.trashedAt
            }
            saveIndex()
        }
        entry.url = vault.url(forRelativePath: new)
        return true
    }

    /// The write itself. Keeps a byte order mark the file starts with, which
    /// is not part of the note's text. Nil when the file is gone.
    private func put(_ text: String, over old: Data, at file: URL, _ entry: inout Entry, _ kept: inout Kept?) -> Void? {
        let note = entry.note, url = entry.url ?? file
        var made: Kept?
        let rewrite = Rewrite(url: file, old: old, base: Self.decode(old) ?? "", hidden: vault.hiddenList.tags(), swap: swap) { [unowned self] other, lost in
            keep(other, lost, of: note, beside: url, &made)
        }
        let outcome = rewrite.put(text)
        kept = made ?? kept
        switch outcome {
        case .done(let full, let data, let stamp):
            entry.settle(entry.note.text, file: data, says: full, stamp: stamp)
            return ()
        case .missing: return nil
        case .failed: return ()
        }
    }

    /// Short name for a file's bytes, in the names of drafts.
    static func version(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Takes up what a program that crashed while saving left behind. A
    /// version that had been replaced already goes; so does one whose words
    /// are all in the note or in a copy. Any other becomes a copy.
    private func takeUpDrafts() {
        for folder in [folder, trashFolder] {
            for draft in VaultFile.leftDrafts(in: folder) {
                guard let data = try? Data(contentsOf: draft.url) else { continue }
                let url = folder.appendingPathComponent(draft.stem + ".md")
                let note = (try? Data(contentsOf: url)).flatMap(Self.decode) ?? ""
                let known = Set(note.utf8.split(separator: 0x0A).map(Array.init))
                let lost = LineEndings.plain(String(decoding: data, as: UTF8.self)).utf8.split(separator: 0x0A).map(Array.init)
                    .filter { !known.contains($0) && !known.contains($0 + [0x0D]) }.map { String(decoding: $0, as: UTF8.self) }
                    .filter { !$0.allSatisfy(\.isWhitespace) }
                var kept: Kept?
                let person = ContextNote(text: note, trashedAt: folder == trashFolder ? now() : nil)
                if draft.version == Self.version(data) || lost.isEmpty
                    || keep(data, lost, of: person, beside: url, &kept) {
                    unlink(draft.url.path)
                }
            }
        }
    }

    static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The file's text without a byte order mark, or nil if it isn't UTF-8.
    static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: byteOrderMark) ? data.dropFirst(3) : data, as: UTF8.self)
    }

    private func move(_ id: UUID, from url: URL, to folder: URL) {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let dest = try? VaultFile.move(url, stem: stem, ext: url.pathExtension, to: folder) else { return }
        if let old = vault.relativePath(of: url), let new = vault.relativePath(of: dest) {
            index.notes[new] = index.notes.removeValue(forKey: old)
        }
        entries[id]?.url = dest
        saveIndex()
    }

    private func record(_ id: UUID, _ change: (inout Index.Record) -> Void) {
        guard let url = entries[id]?.url, let rel = vault.relativePath(of: url) else { return }
        var rec = index.notes[rel] ?? Index.Record(id: id)
        change(&rec)
        index.notes[rel] = rec
        saveIndex()
    }

    private func isExpired(_ note: ContextNote) -> Bool {
        if let exp = note.expiresAt { return exp <= Date() }
        return false
    }

    /// Reconciles memory with the Scratch and trash folders. Returns true
    /// when anything changed.
    @discardableResult
    private func scan() -> Bool {
        var changed = false
        var seen = Set<UUID>()
        var byPath: [String: UUID] = [:]
        for (id, entry) in entries {
            if let url = entry.url, let rel = vault.relativePath(of: url) { byPath[rel] = id }
        }
        let listings = [(folder, false), (trashFolder, true)].map { dir, trashed in (dir: dir, files: Self.list(dir), trashed: trashed) }
        let files = listings.map { ($0.files ?? [], $0.trashed) }
        let listed = Set(files.flatMap(\.0).compactMap(vault.relativePath(of:)))
        let anyCase = Set(listed.map { $0.lowercased() })
        // A folder that can't be read says nothing about its files.
        let unread = Set(listings.filter { $0.files == nil }.compactMap { vault.relativePath(of: $0.dir) })
        func isUnread(_ path: String) -> Bool { unread.contains((path as NSString).deletingLastPathComponent) }
        /// Whether the file is really gone, or has its name in other capitals.
        /// A listing can miss one that is being replaced.
        func isGone(_ path: String) -> Bool {
            if isUnread(path) || listed.contains(path) { return false }
            if anyCase.contains(path.lowercased()) { return true }
            var info = stat()
            return lstat(vault.url(forRelativePath: path).path, &info) != 0 && errno == ENOENT
        }
        // A file under a new name is the note whose file it was.
        var missing: [FileIdentity: UUID] = [:]
        for (rel, id) in byPath where !listed.contains(rel) && !isUnread(rel) {
            if let identity = entries[id]?.identity { missing[identity] = id }
        }
        for (urls, trashed) in files {
            for url in urls {
                guard let rel = vault.relativePath(of: url) else { continue }
                if byPath[rel] == nil, !missing.isEmpty, let id = FileIdentity(of: url).flatMap({ missing[$0] }),
                   var entry = entries[id], adopt(&entry, at: url) {
                    entries[id] = entry
                    byPath[rel] = id
                    changed = true
                }
                let stamp = FileStamp(of: url), diskDate = stamp?.date
                if let id = byPath[rel], let entry = entries[id] {
                    seen.insert(id)
                    guard stamp == nil || stamp != entry.stamp else { continue }
                    if entry.dirty {
                        if let copy = write(id) { seen.insert(copy) }
                        changed = true
                        // What couldn't be saved stays; the file waits.
                        guard entries[id]?.behind == true, entries[id]?.dirty == false else { continue }
                    }
                    let now = entry.dirty ? FileStamp(of: url) : stamp
                    guard let data = try? Data(contentsOf: url), var latest = entries[id] else { continue }
                    if !latest.behind, SHA256.hash(data: data) == latest.diskHash {
                        // Another date, name or tag, and the same text.
                        entries[id]?.stamp = now
                        entries[id]?.identity = FileIdentity(of: url)
                        entries[id]?.doubt = nil
                        continue
                    }
                    let read = Self.decode(data)
                    let isDoubtful = isInDoubt(&latest, data, read, now)
                    entries[id]?.doubt = latest.doubt
                    guard let text = read, !isDoubtful else { continue }
                    // Bytes, because Swift calls both spellings of é equal.
                    if !text.isSame(as: entry.note.text) {
                        entries[id]?.note.text = text
                        entries[id]?.note.updatedAt = now?.date ?? Date()
                    }
                    entries[id]?.settle(text, file: data, says: text, stamp: now)
                    changed = true
                    continue
                }
                guard let data = try? Data(contentsOf: url), let text = Self.decode(data) else { continue }
                let rec = index.notes[rel]
                let id = rec?.id ?? UUID()
                let created = rec?.createdAt ?? Self.creationDate(url) ?? diskDate ?? Date()
                let note = ContextNote(
                    id: id,
                    text: text,
                    createdAt: created,
                    updatedAt: diskDate ?? created,
                    trashedAt: trashed ? (rec?.trashedAt ?? diskDate ?? Date()) : nil,
                    expiresAt: rec?.expiresAt
                )
                if rec == nil { index.notes[rel] = Index.Record(id: id, createdAt: created) }
                // Not `url`: the spelling a listing gives a file behind a link
                // (`/private/var`) is not under the vault once it is gone.
                entries[id] = Entry(note: note, url: vault.url(forRelativePath: rel))
                entries[id]?.settle(text, file: data, says: text, stamp: stamp)
                seen.insert(id)
                changed = true
            }
        }
        // Files deleted by another app disappear, unless we hold unsaved
        // text for them — then the note is written back.
        for (id, entry) in entries where !seen.contains(id) {
            guard let path = entry.url.flatMap(vault.relativePath(of:)), isGone(path) else { continue }
            if entry.dirty {
                write(id)
            } else {
                departed[id] = entry.url.map { ($0, entry.identity) }
                entries[id] = nil
            }
            changed = true
        }
        let live = Set(entries.values.compactMap { $0.url.flatMap(vault.relativePath(of:)) })
        let stale = index.notes.keys.filter { !live.contains($0) && isGone($0) }
        for key in stale { index.notes[key] = nil }
        if changed || !stale.isEmpty { saveIndex() }
        return changed
    }

    /// Whether the words that would get lost are in a copy of this note
    /// already. Without `lost` only the same bytes will do. A copy of a
    /// private note has to be private too.
    private func hasCopy(of outside: Data, _ lost: [String]?, _ note: ContextNote, beside url: URL) -> Bool {
        let hidden = vault.hiddenList.tags(), isPrivate = hidden.hides(text: note.text) || hidden.hides(data: outside)
        let name = url.deletingPathExtension().lastPathComponent + " (conflict)"
        let hash = SHA256.hash(data: outside), lost = lost?.map(\.hashValue), made = copiesMade[note.id] ?? []
        let folder = url.deletingLastPathComponent()
        return Self.markdownFiles(in: folder).contains { file in
            guard file.lastPathComponent.hasPrefix(name) || made.contains(folder.appendingPathComponent(file.lastPathComponent).path), file.lastPathComponent != url.lastPathComponent, let copy = copy(at: file) else { return false }
            guard let lost else { return copy.hash == hash }
            return (!isPrivate || copy.isPrivate) && copy.lines.isSuperset(of: lost)
        }
    }

    private func copy(at file: URL) -> Copy? {
        guard let stamp = FileStamp(of: file) else { return nil }
        if let known = copies[file.path], known.stamp == stamp { return known }
        guard let data = try? Data(contentsOf: file) else { return nil }
        let text = Self.decode(data)
        let copy = Copy(
            stamp: stamp, hash: SHA256.hash(data: data), isPrivate: vault.hiddenList.tags().hides(data: data),
            lines: Set(text.map { NoteMerge.split(LineEndings.plain($0)).map(\.hashValue) } ?? [])
        )
        copies[file.path] = copy
        return copy
    }

    /// Saves an outside version as a note beside `url`, byte for byte, except
    /// that it is marked private when only `mine` was. Nil when it could not
    /// be saved; then the original must be left alone.
    private func keepCopy(
        of outside: Data, text outsideText: String?, against mine: String, beside url: URL, trashedAt: Date?
    ) -> (id: UUID?, url: URL)? {
        var data = outside, text = outsideText
        if let plain = outsideText, case let hidden = vault.hiddenList.tags(), !hidden.hides(data: outside), hidden.hides(text: mine) {
            let marked = NotePrivacy.marking(plain)
            text = marked
            data = Data((outside.starts(with: Self.byteOrderMark) ? Self.byteOrderMark : []) + Array(marked.utf8))
        }
        let stem = url.deletingPathExtension().lastPathComponent + " (conflict)"
        let date = FileStamp(of: url)?.date ?? Date()
        // Dated when that version was made, so it sorts below the note.
        guard let dest = try? VaultFile.create(data, stem: stem, in: url.deletingLastPathComponent(), modified: date) else { return nil }
        guard let text else { return (nil, dest) }
        let note = ContextNote(text: text, createdAt: date, updatedAt: date, trashedAt: trashedAt)
        entries[note.id] = Entry(note: note, url: dest)
        entries[note.id]?.settle(text, file: data, says: text, stamp: nil)
        record(note.id) {
            $0.createdAt = date
            $0.trashedAt = trashedAt
        }
        return (note.id, dest)
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder.iso.decode(Index.self, from: data)
        else { return }
        index = decoded
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder.iso.encode(index) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    static func markdownFiles(in folder: URL) -> [URL] { list(folder) ?? [] }

    /// Nil when the folder can't be read.
    private static func list(_ folder: URL) -> [URL]? {
        try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension.lowercased() == "md" }
    }

    static func creationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }
}

private extension NoteStore.Entry {
    /// The file is known to hold `data`, which reads as `fileText`, and this
    /// note holds `text`. When they differ the stamp is forgotten, so the next
    /// reload picks the file up.
    mutating func settle(_ text: String, file data: Data, says fileText: String, stamp: FileStamp?) {
        base = text
        diskHash = SHA256.hash(data: data)
        behind = !fileText.isSame(as: text)
        self.stamp = behind ? nil : stamp
        dirty = false
        doubt = nil
        identity = url.flatMap(FileIdentity.init(of:)) ?? identity
    }
}

extension JSONEncoder {
    static var iso: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var iso: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
