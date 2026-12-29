import ContextDomain
import ContextVault
import CryptoKit
import Darwin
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
    private var entries: NoteTable
    private var index = Index() { didSet { indexIsSaved = false } }
    private var indexIsSaved = true
    /// Keys as loaded or last saved here. A record this store deleted
    /// must not be resurrected from the file it is about to overwrite.
    private var indexBaseline: Set<String> = []
    private var outsideChanges: [UUID: OutsideChange] = [:]
    /// The files of notes that are no longer in the folder.
    private var departed: [UUID: (url: URL, identity: FileIdentity?)] = [:]
    /// The clock for `Doubt`. Tests have their own.
    var now: @Sendable () -> Date = { Date() }
    /// Tests put another program's save right before it, or have it fail.
    var swap: @Sendable (URL, URL) -> Int32 = VaultFile.swap
    /// Called while long texts are joined, outside the lock. For tests.
    var whileJoining: (@Sendable () -> Void)?
    /// Called between a scan's listing and what is done about it. For tests.
    var whileScanning: (@Sendable () -> Void)?
    private var held: Set<UUID> = []
    private var isFilling = false
    private let filling = DispatchGroup()
    /// Garbage was to be collected while the pad was being read.
    private var garbageWaits: Date?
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
        var url: URL? { didSet { path = url?.path } }
        /// `url`'s path, which the note is found by.
        private(set) var path: String?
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

        init(note: ContextNote, url: URL? = nil) {
            self.note = note
            self.url = url
            path = url?.path
        }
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

    public convenience init(vault: BaseVault, folder: URL, trash: URL, index: URL, options: Options = Options()) {
        self.init(vault: vault, folder: folder, trash: trash, index: index, options: options, edits: nil)
    }

    deinit { entries.releaseEdits() }

    init(vault: BaseVault, folder: URL, trash: URL, index: URL, options: Options = Options(), edits: PlanEdits?) {
        self.vault = vault
        self.folder = folder
        self.trashFolder = trash
        self.indexURL = index
        self.options = options
        try? vault.ensure()
        entries = NoteTable(edits: edits ?? PlanEdits(vault))
        for dir in [folder, trash] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        lock.withLock { loadIndex() }
        var listing = FolderListing([folder, trashFolder])
        if listing.hasDrafts {
            lock.withLock { takeUpDrafts() }
            listing = FolderListing([folder, trashFolder])
        }
        guard listing.stamps.count > Self.many else {
            scan(listing, isFirst: true)
            return
        }
        // The last notes are there at once, and the rest a moment later.
        let last = listing.stamps.compactMap { path, stamp in stamp.map { (path: path, date: $0.date) } }
            .filter { !$0.path.hasPrefix(trash.path + "/") }.sorted { $0.date > $1.date }
        var shown = 0
        for file in last where shown < 20 {
            guard let found = Found(URL(fileURLWithPath: file.path), false) else { continue }
            if lock.withLock({ add(found, isFirst: true) != nil }) { shown += 1 }
        }
        isFilling = true
        filling.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self, listing] in
            scan(listing, isFirst: true)
            let garbage = lock.withLock {
                isFilling = false
                return garbageWaits
            }
            filling.leave()
            if let garbage { collectGarbage(now: garbage) }
        }
    }

    // MARK: - Filling

    /// With more files than this the store opens with the last notes, and
    /// reads the others in the background. Whoever asks for all of them, or
    /// for one that isn't there yet, waits for it and never sees a part.
    static let many = 500

    private func waitForAll() { filling.wait() }

    private func waitFor(_ id: UUID) {
        if lock.withLock({ isFilling && entries[id] == nil }) { filling.wait() }
    }

    /// The note changed last, without waiting for the others.
    public var newestNote: ContextNote? {
        let known = lock.withLock { isFilling ? entries.liveNotes(at: Date()).first : nil }
        return known ?? liveNotes.first
    }

    /// Where a note is among the pad's notes, newest first, and how many there
    /// are. Nil for one that isn't there, and while the pad is being read.
    public func place(of id: UUID) -> (index: Int, count: Int)? {
        lock.withLock {
            guard !isFilling else { return nil }
            let notes = entries.liveNotes(at: Date())
            return notes.firstIndex { $0.id == id }.map { ($0, notes.count) }
        }
    }

    public func rename(id: UUID, name: String) throws {
        waitFor(id)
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
            vacate(destination, for: id)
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
        waitForAll()
        return lock.withLock { entries.liveNotes(at: Date()) }
    }

    public var voidNotes: [ContextNote] {
        waitForAll()
        return lock.withLock {
            entries.values.map(\.note)
                .filter(\.isTrashed)
                .sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
        }
    }

    public func note(id: UUID) -> ContextNote? {
        waitFor(id)
        return lock.withLock { entries[id]?.note }
    }

    public var allNotes: [ContextNote] {
        waitForAll()
        return lock.withLock { entries.values.map(\.note) }
    }

    /// File backing a note, once it has been written.
    public func fileURL(id: UUID) -> URL? {
        waitFor(id)
        return lock.withLock { entries[id]?.url }
    }

    /// The note's file as last seen, also after it left the folder.
    public func file(id: UUID) -> (url: URL, identity: FileIdentity?)? {
        waitFor(id)
        return lock.withLock { entries[id].flatMap { entry in entry.url.map { ($0, entry.identity) } } ?? departed[id] }
    }

    /// Whether the note has text that isn't in its file.
    public func isUnsaved(id: UUID) -> Bool {
        lock.withLock { entries[id]?.dirty ?? false }
    }

    var unsavedIDs: Set<UUID> { lock.withLock { entries.dirty } }

    /// Called after refreshing the pad. Avoid another reload or flush while
    /// checking whether a plan has pending typing in another store.
    func loadedID(at url: URL) -> UUID? {
        lock.withLock { entries.byPath[url.path] }
    }

    /// A failed save can outlive the editor that made it. Check only the
    /// dirty entries, without refreshing the folder or retrying a write.
    func hasUnsavedFile(_ url: URL, identity: FileIdentity?) -> Bool {
        lock.withLock {
            entries.dirty.contains { id in
                guard let entry = entries[id], let file = entry.url else { return false }
                return file.standardizedFileURL.path == url.standardizedFileURL.path ||
                    (identity != nil && (identity == entry.identity || identity == FileIdentity(of: file)))
            }
        }
    }

    /// Whether a file has to be looked at again after `moment`.
    public var isInDoubt: Bool {
        lock.withLock { !entries.inDoubt.isEmpty }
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
        if options.singleNoteStem != nil { waitForAll() }
        return lock.withLock {
            if options.singleNoteStem != nil, let existing = entries.values.first(where: { !$0.note.isTrashed }) {
                return existing.note
            }
            let text = text.withoutMark
            var note = ContextNote(text: text)
            note.expiresAt = options.expireAfter.map { note.createdAt.addingTimeInterval($0) }
            entries[note.id] = Entry(note: note)
            if !text.isEmpty { write(note.id) }
            if note.expiresAt != nil { record(note.id) { $0.expiresAt = note.expiresAt } }
            saveIndex()
            return note
        }
    }

    /// Replaces the note's text and saves it. `base` is the text it was made
    /// from; without one, that is what the file said. Typing that isn't in
    /// `base` is joined in. Where both changed the same words nothing happens
    /// and this throws `WorkspaceError.changedSince`: read the note again.
    public func update(id: UUID, text: String, from base: String? = nil) throws {
        waitFor(id)
        prepare(id, text: text)
        try lock.withLock {
            guard let entry = entries[id] else { return }
            let typed = entry.note.text, isKnown = base != nil, base = base ?? entry.base
            var text = text
            if entry.dirty || isKnown, !base.isSame(as: typed), !text.isSame(as: typed) {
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
        waitFor(id)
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
            saveIndex()
        }
    }

    /// Writes staged changes to disk. Safe to call redundantly. A note that
    /// could not be saved stays staged, and so does one whose file is in
    /// doubt or in another folder now, unless this is the last chance.
    public func flush(certain: Bool = false) {
        prepare()
        lock.withLock {
            for id in entries.dirty { write(id, certain: certain) }
        }
    }

    public func trash(id: UUID) {
        waitFor(id)
        prepare(id)
        lock.withLock {
            guard let current = entries[id] else { return }
            // An outside link cannot be saved. Avoid making a new live
            // conflict copy for typing that is going into the Void.
            let outside = current.url.map { FileSave.target(of: $0, in: vault) == nil } ?? false
            if current.dirty && !outside { write(id, certain: true) }
            let now = Date()
            entries[id]?.note.trashedAt = now
            guard let url = entries[id]?.url else {
                // Never written: nothing to keep.
                entries[id] = nil
                return
            }
            move(id, from: url, to: trashFolder)
            record(id) { $0.trashedAt = now }
            saveIndex()
            if current.dirty && outside { _ = recoverInVoid(id) }
        }
    }

    /// A locked file can be moved even though its last edit could not be
    /// written. Keep that version in the Void too. A failed move can leave
    /// the trash date set with the original still in the live folder.
    func recoverTrashedNote(id: UUID) -> Bool {
        lock.withLock { recoverInVoid(id) }
    }

    private func recoverInVoid(_ id: UUID) -> Bool {
        guard let entry = entries[id], let date = entry.note.trashedAt, let url = entry.url,
              url.deletingLastPathComponent().path == trashFolder.path,
              BaseVault(root: trashFolder).root.path == trashFolder.path,
              exists(url) else { return false }
        guard entry.dirty else { return true }
        let text = entry.note.text, data = Data(text.utf8)
        let stem = url.deletingPathExtension().lastPathComponent + " (conflict)"
        func matches(_ file: URL) -> Bool {
            FileIdentity(of: file) != nil && (try? Data(contentsOf: file)) == data
        }
        if Self.markdownFiles(in: trashFolder).contains(where: { $0.lastPathComponent.hasPrefix(stem) && matches($0) }) { return true }
        guard let copy = keepCopy(of: data, text: text, against: text, beside: url, trashedAt: date) else { return false }
        return matches(copy.url)
    }

    public func restore(id: UUID) {
        waitFor(id)
        lock.withLock {
            restoreLocked(id: id, now: Date())
            saveIndex()
        }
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
        waitForAll()
        return lock.withLock {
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
            saveIndex()
            return BulkRestoreResult(restored: restored, skippedExpired: skipped)
        }
    }

    /// Sets or clears a hard expiry on a note.
    public func setExpiry(id: UUID, at date: Date?) {
        waitFor(id)
        lock.withLock {
            guard entries[id] != nil else { return }
            entries[id]?.note.expiresAt = date
            record(id) { $0.expiresAt = date }
            saveIndex()
        }
    }

    public func destroy(id: UUID) {
        waitFor(id)
        lock.withLock {
            destroyLocked(id: id)
            saveIndex()
        }
    }

    /// Deletes trashed notes older than 30 days and notes past `expiresAt`.
    public func collectGarbage(now: Date = Date()) {
        lock.withLock {
            if isFilling { return garbageWaits = now }
            let doomed = entries.values.map(\.note).filter { note in
                if let exp = note.expiresAt, exp <= now { return true }
                if let t = note.trashedAt, now.timeIntervalSince(t) > 30 * 24 * 3600 { return true }
                return false
            }
            for note in doomed { destroyLocked(id: note.id) }
            saveIndex()
        }
    }

    /// Picks up edits made by other apps (Obsidian, an editor, sync).
    /// A file changed on disk replaces the in-memory note unless that note
    /// has unsaved typing; then that is saved first, as `OutsideChange` says.
    ///
    /// It lists the whole folder and looks at each file's date, and takes a
    /// while for thousands of them. For a note that is open there is `reload`.
    @discardableResult
    public func reloadFromDisk() -> Bool {
        waitForAll()
        prepare()
        return scan()
    }

    /// The same for the whole folder, away from the main thread. Notes with
    /// unsaved typing are left to their next save. It may take as long as it
    /// likes: whatever it found is looked at again, file by file, before it
    /// counts, so nothing done in Context meanwhile is undone by it.
    ///
    /// Notes that are held, being open in an editor, are left alone too.
    /// Otherwise one could change between the moment an editor reads it and
    /// the moment it puts a key in.
    @discardableResult
    public func reloadInBackground() async -> Bool {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let wasFilling = self.lock.withLock { self.isFilling }
                self.waitForAll()
                done.resume(returning: self.scan(savesTyping: false) || wasFilling)
            }
        }
    }

    /// The notes only `reload` may change, for all scans in the background.
    public func hold(_ ids: Set<UUID>) {
        lock.withLock { held = ids }
    }

    /// Looks at one note's file, and no other: what `reloadFromDisk` does for
    /// it. A file with another name now is followed, in this pad's folders.
    @discardableResult
    public func reload(id: UUID) -> Bool {
        waitFor(id)
        prepare(id)
        return lock.withLock {
            guard let url = entries[id]?.url else { return false }
            if exists(url) {
                // A case-insensitive lookup still finds the old spelling.
                if let identity = FileIdentity(of: url), identity != entries[id]?.identity,
                   let name = actualName(url), name != url.lastPathComponent,
                   followPeerRename(id, from: url) { return true }
                return take(id, savesTyping: true)
            }
            if var entry = entries[id], let place = entry.identity?.location(in: vault), adopt(&entry, at: place) {
                entries[id] = entry
                take(id, savesTyping: true)
                return true
            }
            if followPeerRename(id, from: url) { return true }
            return leave(id, savesTyping: true)
        }
    }

    /// A peer's atomic save replaces the inode. Look for one indexed move
    /// within this folder before the open editor treats the note as deleted.
    private func followPeerRename(_ id: UUID, from old: URL, oldNameReused: Bool = false) -> Bool {
        guard var entry = entries[id], !entry.dirty, let previous = relativePath(old), index.notes[previous]?.id == id else { return false }
        guard let disk = mergeDiskIndex() else { return false }
        var destination: (URL, Index.Record)?
        for (path, record) in disk.notes where record.id == id && path != previous && !path.utf8.contains(0) {
            guard index.notes[path]?.id == id else { continue }
            let name = (path as NSString).lastPathComponent
            let url = old.deletingLastPathComponent().appendingPathComponent(name)
            guard !name.hasPrefix("."), url.pathExtension.lowercased() == "md", relativePath(url) == path,
                  FileIdentity(of: url) != nil, actualName(url) == name else { continue }
            guard destination == nil else { return false }
            destination = (url, record)
        }
        guard let (url, record) = destination, entries.byPath[url.path] == nil,
              oldNameReused || moved(from: old, to: url) else { return false }
        // The peer's edit may have cleared a clip's expiry. Keep its record.
        index.notes[previous] = nil
        entry.url = url
        entry.note.expiresAt = record.expiresAt
        entries[id] = entry
        saveIndex()
        take(id, savesTyping: true)
        return true
    }

    private func moved(from old: URL, to new: URL) -> Bool {
        !exists(old) || (old.path.lowercased() == new.path.lowercased() && actualName(old) == new.lastPathComponent)
    }

    private func actualName(_ url: URL) -> String? {
        let current = URL(fileURLWithPath: url.path)
        guard let path = try? current.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else { return nil }
        return (path as NSString).lastPathComponent
    }

    /// The note whose file is at `url`, in one of this pad's folders, with
    /// what the file says now. Nil when there is no such file.
    public func reload(at url: URL) -> UUID? {
        guard let path = vault.relativePath(of: url) else { return nil }
        let url = vault.url(forRelativePath: path)
        if let id = lock.withLock({ entries.byPath[url.path] }) {
            reload(id: id)
            return fileURL(id: id)?.path == url.path ? id : nil
        }
        let parent = url.deletingLastPathComponent().path, isTrashed = parent == trashFolder.path
        guard isTrashed || parent == folder.path, url.pathExtension.lowercased() == "md", let file = Found(url, isTrashed) else { return nil }
        return lock.withLock {
            mergeDiskIndex()
            if let id = add(file, isFirst: false) {
                saveIndex()
                return id
            }
            return entries.byPath[url.path]
        }
    }

    // MARK: - Private

    /// Joining long texts takes a while, so it is done before the lock is
    /// taken. `save` uses the result only if neither the note nor the file
    /// has moved since, and joins again if so.
    private func prepare(_ id: UUID? = nil, text: String? = nil) {
        let work = lock.withLock {
            prepared = [:]
            return (id.map { [$0] } ?? Array(entries.dirty)).compactMap { key -> (id: UUID, url: URL, base: String, mine: String)? in
                guard let entry = entries[key], text != nil || entry.dirty, let url = entry.url, let stamp = FileStamp(of: url),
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
            vacate(url, for: id)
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
            // A relative link may point somewhere different after the move.
            // Leave it alone and recover the typing in the Void on exit.
            let identity = FileIdentity(of: url)
            if entry.note.isTrashed, identity == nil, exists(url) { return (.readOnly, nil) }
            entry.identity = identity ?? entry.identity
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
        vacate(vault.url(forRelativePath: new), for: entry.note.id)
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

    /// Another note's file was at `url` when last seen. Something else is there
    /// now, so that file went elsewhere: the note follows it or is gone too,
    /// and unsaved typing gets a file of its own.
    private func vacate(_ url: URL, for id: UUID) {
        guard let other = entries.byPath[url.path], other != id, var entry = entries[other] else { return }
        if let place = entry.identity?.location(in: vault), place.path != url.path, adopt(&entry, at: place) {
            entries[other] = entry
        } else if entry.dirty {
            entries[other]?.url = nil
            entries[other]?.identity = nil
        } else {
            // A new clip can reuse the timestamp of one a peer just edited
            // and renamed. The index can still locate the original clip.
            if !followPeerRename(other, from: url, oldNameReused: true) { _ = leave(other, savesTyping: false) }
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
        vacate(dest, for: id)
        if let old = vault.relativePath(of: url), let new = vault.relativePath(of: dest) {
            index.notes[new] = index.notes.removeValue(forKey: old)
        }
        entries[id]?.url = dest
    }

    private func record(_ id: UUID, _ change: (inout Index.Record) -> Void) {
        guard let url = entries[id]?.url, let rel = vault.relativePath(of: url) else { return }
        var rec = index.notes[rel] ?? Index.Record(id: id)
        change(&rec)
        index.notes[rel] = rec
    }

    private func isExpired(_ note: ContextNote) -> Bool {
        if let exp = note.expiresAt { return exp <= Date() }
        return false
    }

    // MARK: - The folder

    /// Whether `url` could be a companion (ADR-0003): its name without the
    /// last `.md` has a dot (`Plan.md` in `Plan.md.md`, `Scope.pdf` in
    /// `Scope.pdf.md`). Plain notes never pass this, so they cost nothing.
    private static func couldBeCompanion(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.utf8.count > 3, name.lowercased().hasSuffix(".md") else { return false }
        return name.dropLast(3).contains(".")
    }

    /// True when `url` is a companion of the regular file beside it (the
    /// name without the last `.md`): the source exists and the text is one.
    /// An ordinary note that merely uses `leave_out:`/`source_hash:` with
    /// no such file beside it is not a companion and stays a note.
    private static func isExcludedCompanion(_ url: URL, _ text: String) -> Bool {
        guard couldBeCompanion(url) else { return false }
        let sibling = url.deletingLastPathComponent()
            .appendingPathComponent(String(url.lastPathComponent.dropLast(3)))
        var info = stat()
        guard stat(sibling.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        return Companion.isCompanion(text)
    }

    /// Drops a companion from the notes. Its file stays untouched (nothing
    /// trashed or deleted) and its index record stays, so it may show up
    /// again under the same id when the source file goes away.
    private func expelCompanion(_ id: UUID) -> Bool {
        guard let entry = entries[id], let url = entry.url else { return false }
        departed[id] = (url, entry.identity)
        entries[id] = nil
        return true
    }

    /// A file no note is known for, as read away from the lock.
    private struct Found {
        var url: URL, isTrashed: Bool
        var stamp: FileStamp?, identity: FileIdentity?
        var data: Data, text: String

        init?(_ url: URL, _ isTrashed: Bool) {
            (self.url, self.isTrashed) = (url, isTrashed)
            stamp = FileStamp(of: url)
            identity = stamp?.identity
            guard let data = try? Data(contentsOf: url), let text = NoteStore.decode(data),
                  !NoteStore.isExcludedCompanion(url, text) else { return nil }
            (self.data, self.text) = (data, text)
        }
    }

    /// Brings memory in step with the folder and its trash. True when anything
    /// changed.
    ///
    /// The slow part, the listing with its dates and the reading of new files,
    /// is done without the lock, so by the end it is old. It only says where to
    /// look: under the lock, and never for long, each file it named is looked
    /// at again and counts as it is then. A note made since the listing isn't
    /// in it and is left alone; one that was saved, renamed or thrown away
    /// since is found as Context left it.
    @discardableResult
    private func scan(_ listing: FolderListing? = nil, isFirst: Bool = false, savesTyping: Bool = true) -> Bool {
        let known = lock.withLock { entries.byPath.map { (path: $0.key, id: $0.value, stamp: entries[$0.value]?.stamp) } }
        let listing = listing ?? FolderListing([folder, trashFolder])
        whileScanning?()
        var other: [UUID] = [], missing: [UUID] = [], paths = Set<String>(minimumCapacity: known.count)
        for note in known {
            paths.insert(note.path)
            if let stamp = listing.stamps[note.path] {
                // A candidate companion is looked at even when its file did
                // not change: its source may have appeared beside it.
                if stamp == nil || stamp != note.stamp || Self.couldBeCompanion(URL(fileURLWithPath: note.path)) { other.append(note.id) }
            } else if listing.misses(note.path) {
                missing.append(note.id)
            }
        }
        var new = listing.stamps.compactMap { path, stamp in paths.contains(path) ? nil : (path: path, stamp: stamp) }
        var changed = false
        /// Whether this scan may change the note. Asked under the lock.
        func isFree(_ id: UUID) -> Bool { savesTyping || !held.contains(id) && entries[id]?.dirty != true }
        // A file under a new name is the note whose file it was.
        if !missing.isEmpty, !new.isEmpty {
            lock.withLock {
                var ids: [FileIdentity: UUID] = [:]
                for id in missing { if let identity = entries[id]?.identity { ids[identity] = id } }
                new.removeAll { file in
                    guard let identity = file.stamp?.identity, let id = ids[identity], var entry = entries[id],
                          entries.byPath[file.path] == nil, FileIdentity(of: URL(fileURLWithPath: file.path)) == entry.identity,
                          isFree(id), entry.path.map({ listing.misses($0) }) == true, adopt(&entry, at: URL(fileURLWithPath: file.path)) else { return false }
                    entries[id] = entry
                    missing.removeAll { $0 == id }
                    other.append(id)
                    changed = true
                    return true
                }
            }
        }
        inTurns(other) { id in
            if isFree(id), take(id, savesTyping: savesTyping) { changed = true }
        }
        let trash = trashFolder.path + "/"
        let small = missing.isEmpty ? [] : Set(listing.stamps.keys.map { $0.lowercased() })
        for start in stride(from: 0, to: new.count, by: 2000) {
            let part = Array(new[start..<min(start + 2000, new.count)])
            let read = Self.together(part.count) { Found(URL(fileURLWithPath: part[$0].path), part[$0].path.hasPrefix(trash)) }
            // A peer's records for these files may be on disk but not yet in
            // memory; adopt them so `add` keeps the peer's ids, not new ones.
            lock.withLock { _ = mergeDiskIndex() }
            inTurns(read) { file in
                if let file, add(file, isFirst: isFirst, inBackground: !savesTyping) != nil { changed = true }
            }
        }
        // Files deleted by another app disappear, unless we hold unsaved text
        // for them: then the note is written back.
        inTurns(missing) { id in
            guard isFree(id), let path = entries[id]?.path, listing.misses(path) else { return }
            let isRenamed = small.contains(path.lowercased())
            guard isRenamed || !exists(URL(fileURLWithPath: path)) else { return }
            if leave(id, savesTyping: savesTyping) { changed = true }
        }
        lock.withLock {
            if isFirst {
                let root = vault.root.path + "/"
                for key in index.notes.keys where entries.byPath[root + key] == nil && listing.misses(root + key) && !exists(URL(fileURLWithPath: root + key)) {
                    index.notes[key] = nil
                }
            }
            saveIndex()
        }
        return changed
    }

    /// Does `work` for each under the lock, and lets others have it in
    /// between: nobody waits for more than a few of them.
    private func inTurns<Element>(_ all: [Element], _ work: (Element) -> Void) {
        var next = 0
        while next < all.count {
            lock.withLock {
                let end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 2_000_000
                repeat {
                    work(all[next])
                    next += 1
                } while next < all.count && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < end
            }
        }
    }

    /// Runs `work` on all cores and gives the results in order.
    private static func together<Result>(_ count: Int, _ work: (Int) -> Result) -> [Result] {
        guard count > 16 else { return (0..<count).map(work) }
        return Array(unsafeUninitializedCapacity: count) { buffer, filled in
            nonisolated(unsafe) let buffer = buffer, work = work
            DispatchQueue.concurrentPerform(iterations: (count + 63) / 64) { part in
                for i in part * 64..<min(count, part * 64 + 64) { (buffer.baseAddress! + i).initialize(to: work(i)) }
            }
            filled = count
        }
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT && errno != ENOTDIR
    }

    /// A note for a file that has none. Nil when it has one by now, or is gone.
    private func add(_ file: Found, isFirst: Bool, inBackground: Bool = false) -> UUID? {
        var file = file
        guard entries.byPath[file.url.path] == nil else { return nil }
        // A candidate companion is re-read even on the first fill: its
        // source may have appeared, or its text changed, since it was read.
        if Self.couldBeCompanion(file.url) || (!isFirst && (file.stamp == nil || FileStamp(of: file.url) != file.stamp)) {
            guard let now = Found(file.url, file.isTrashed) else { return nil }
            file = now
        }
        guard let rel = relativePath(file.url) else { return nil }
        let rec = index.notes[rel]
        // A peer can save atomically and then rename before our next scan.
        // The inode changed, but its index still names the same note. Retire
        // the missing, clean entry before allocating a second id for it.
        if let id = rec?.id, let previous = entries[id], let old = previous.url,
           old.path != file.url.path, let key = relativePath(old), index.notes[key]?.id == id,
           moved(from: old, to: file.url) {
            guard !previous.dirty, !inBackground || !held.contains(id) else { return nil }
            index.notes[key] = nil
            entries[id] = nil
        }
        let id = rec.flatMap { entries[$0.id] == nil ? $0.id : nil } ?? UUID(), date = file.stamp?.date
        let created = rec?.createdAt ?? Self.creationDate(file.url) ?? date ?? Date()
        let note = ContextNote(
            id: id,
            text: file.text,
            createdAt: created,
            updatedAt: date ?? created,
            trashedAt: file.isTrashed ? (rec?.trashedAt ?? date ?? Date()) : nil,
            expiresAt: rec?.expiresAt
        )
        if rec?.id != id { index.notes[rel] = Index.Record(id: id, createdAt: created) }
        var entry = Entry(note: note, url: file.url)
        entry.settle(file.text, file: file.data, says: file.text, stamp: file.stamp, identity: file.identity)
        entries[id] = entry
        return id
    }

    /// `vault.relativePath`, quickly, for a file in one of this pad's folders.
    private func relativePath(_ url: URL) -> String? {
        let path = url.path, root = vault.root.path + "/"
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : vault.relativePath(of: url)
    }

    /// Takes what a known note's file says now into the note, and the note's
    /// unsaved typing into the file.
    @discardableResult
    private func take(_ id: UUID, savesTyping: Bool) -> Bool {
        guard let entry = entries[id], let url = entry.url else { return false }
        // Before the stamp check and before any write: a file that became
        // a companion (or gained its source) leaves the list untouched.
        if Self.couldBeCompanion(url), let data = try? Data(contentsOf: url),
           let text = Self.decode(data), Self.isExcludedCompanion(url, text) {
            return expelCompanion(id)
        }
        let stamp = FileStamp(of: url)
        guard stamp == nil || stamp != entry.stamp else { return false }
        var changed = false
        if entry.dirty {
            guard savesTyping else { return false }
            write(id)
            changed = true
            // What couldn't be saved stays; the file waits.
            guard entries[id]?.behind == true, entries[id]?.dirty == false else { return true }
        }
        let now = entry.dirty ? FileStamp(of: url) : stamp
        guard let data = try? Data(contentsOf: url), var latest = entries[id] else { return changed }
        if !latest.behind, SHA256.hash(data: data) == latest.diskHash {
            // Another date, name or tag, and the same text.
            entries[id]?.stamp = now
            entries[id]?.identity = FileIdentity(of: url)
            entries[id]?.doubt = nil
            return changed
        }
        let read = Self.decode(data)
        if let text = read, Self.isExcludedCompanion(url, text) { return changed || expelCompanion(id) }
        let isDoubtful = isInDoubt(&latest, data, read, now)
        entries[id]?.doubt = latest.doubt
        guard let text = read, !isDoubtful else { return changed }
        // Bytes, because Swift calls both spellings of é equal.
        if !text.isSame(as: entry.note.text) {
            entries[id]?.note.text = text
            entries[id]?.note.updatedAt = now?.date ?? Date()
        }
        entries[id]?.settle(text, file: data, says: text, stamp: now)
        return true
    }

    /// A note whose file is gone from this pad goes too, or with unsaved
    /// typing is written back.
    private func leave(_ id: UUID, savesTyping: Bool) -> Bool {
        guard let entry = entries[id] else { return false }
        if entry.dirty {
            if savesTyping { write(id) }
            return savesTyping
        }
        departed[id] = entry.url.map { ($0, entry.identity) }
        if let rel = entry.url.flatMap(relativePath), !(entry.url.map(exists) ?? false) { index.notes[rel] = nil }
        entries[id] = nil
        return true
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
        vacate(dest, for: note.id)
        entries[note.id] = Entry(note: note, url: dest)
        entries[note.id]?.settle(text, file: data, says: text, stamp: nil)
        record(note.id) {
            $0.createdAt = date
            $0.trashedAt = trashedAt
        }
        saveIndex()
        return (note.id, dest)
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL), let decoded = NoteIndexFile.index(data) else { return }
        index = decoded
        indexBaseline = Set(decoded.notes.keys)
        indexIsSaved = true
    }

    /// Records another program saved since this store loaded or last saved
    /// its index, keyed by file. Local edits win. Only records that duplicate
    /// a loaded note under another name are refreshed. Call under the lock.
    @discardableResult
    private func mergeDiskIndex() -> Index? {
        withIndexLock { mergeDiskIndexLocked() }
    }

    private func mergeDiskIndexLocked() -> Index? {
        guard let data = try? Data(contentsOf: indexURL), let disk = NoteIndexFile.index(data) else { return nil }
        for (key, record) in disk.notes {
            if index.notes[key] == nil && !indexBaseline.contains(key) {
                index.notes[key] = record
            } else if let known = index.notes[key],
                      known.id != record.id || (known.expiresAt != nil && record.expiresAt == nil),
                      let old = entries[known.id]?.url, let original = relativePath(old),
                      original != key, index.notes[original]?.id == known.id {
                // We only cached a peer's destination while the local note
                // still had its old name. The peer can edit the clip or
                // reuse that destination for a different note meanwhile.
                // A local move already removed its original index key.
                index.notes[key] = record
            }
        }
        return disk
    }

    /// Serializes index read-merge-write across stores and processes
    /// (the app and contextctl share one pad). Without it, a peer's record
    /// saved between our merge read and our write is overwritten, and that
    /// note comes back under a new id. The lock file sits beside the index.
    private func withIndexLock<T>(_ work: () -> T) -> T {
        let fd = open(indexURL.path + ".lock", O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return work() }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        return work()
    }

    private func saveIndex() {
        guard !indexIsSaved else { return }
        // Without the merge, whichever store saves last erases the other's
        // new notes' records, and those notes come back under new ids.
        withIndexLock {
            _ = mergeDiskIndexLocked()
            indexIsSaved = (try? NoteIndexFile.data(index).write(to: indexURL, options: .atomic)) != nil
            if indexIsSaved { indexBaseline = Set(index.notes.keys) }
        }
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
    mutating func settle(_ text: String, file data: Data, says fileText: String, stamp: FileStamp?, identity known: FileIdentity? = nil) {
        base = text
        diskHash = SHA256.hash(data: data)
        behind = !fileText.isSame(as: text)
        self.stamp = behind ? nil : stamp
        dirty = false
        doubt = nil
        identity = known ?? url.flatMap(FileIdentity.init(of:)) ?? identity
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
