import Foundation
import os

/// An Obsidian vault folder, linked in place (ADR-0002). Notes are the
/// vault's `.md` files, addressed by path relative to the vault root.
///
/// Rules: hidden folders (`.obsidian/`, `.trash/`, `.git/`) are never
/// listed or written; an unchanged note is never rewritten; a write
/// whose file no longer holds what was read is refused as a conflict,
/// whatever its date says; paths that escape the vault are refused.
public struct ObsidianConnector: VaultConnector {
    private let index = ListingIndex()
    public let id: String
    public let displayName: String
    /// Links resolved, once somebody needs it: making a connector asks no disk,
    /// because one that is gone can take minutes to say so.
    public var root: URL { place.root }
    private let place: Place
    /// Tests come in between here.
    var swap: @Sendable (URL, URL) -> Int32 = VaultFile.swap
    public var kind: VaultKind { .obsidian }

    public init(id: String, displayName: String, root: URL) {
        self.id = id
        self.displayName = displayName
        place = Place(root)
    }

    private final class Place: Sendable {
        private let given: URL
        private let known = OSAllocatedUnfairLock<URL?>(initialState: nil)

        init(_ url: URL) { given = url }

        var root: URL {
            if let root = known.withLock({ $0 }) { return root }
            let root = given.standardizedFileURL.resolvingSymlinksInPath()
            known.withLock { $0 = root }
            return root
        }
    }

    public func list() async throws -> [VaultNoteSummary] {
        try await index.entries(self).map(\.summary)
    }

    public func search(_ query: String) async throws -> [VaultNoteSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().precomposedStringWithCanonicalMapping
        let entries = try await index.entries(self)
        guard !q.isEmpty else { return entries.map(\.summary) }
        // Canonically composed UTF-8 permits fast literal substring matching without
        // repeating Unicode normalization for every body on every keystroke.
        let needle = Data(q.utf8)
        var titles: [VaultNoteSummary] = []
        var bodies: [VaultNoteSummary] = []
        for entry in entries {
            if entry.title.range(of: needle) != nil {
                titles.append(entry.summary)
            } else if entry.text.range(of: needle) != nil {
                bodies.append(entry.summary)
            }
        }
        return titles + bodies
    }

    /// Memory-only, rebuildable index. Metadata is checked on every request so
    /// external additions, edits, renames and removals remain visible. On a
    /// thread of its own, because a note can be slow to give its text.
    private actor ListingIndex {
        private let queue = DispatchSerialQueue(label: "context.vault.listing", qos: .userInitiated)
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

        struct Entry {
            let summary: VaultNoteSummary
            let title: Data
            let text: Data
            let size: Int?
        }
        private var cached: [String: Entry] = [:]
        private var ordered: [Entry] = []

        func entries(_ connector: ObsidianConnector) throws -> [Entry] {
            try connector.ensureRoot()
            var next: [String: Entry] = [:]
            var changed = false
            var enumerationPrefix: String?
            for url in connector.markdownFiles() {
                try Task.checkCancellation()
                let filePath = url.path
                // Resolve the enumeration root once, retaining Foundation's /private aliases.
                // The walker excludes symlinks and does not descend symlink directories.
                if enumerationPrefix == nil {
                    guard let relative = connector.relativePath(url) else { continue }
                    enumerationPrefix = String(filePath.dropLast(relative.count))
                }
                guard let prefix = enumerationPrefix, filePath.hasPrefix(prefix) else { continue }
                let path = String(filePath.dropFirst(prefix.count))
                let metadata = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                if let old = cached[path], old.summary.modified == metadata.contentModificationDate,
                   old.size == metadata.fileSize {
                    next[path] = old
                    continue
                }
                changed = true
                let text = try String(contentsOf: url, encoding: .utf8)
                next[path] = Entry(summary: VaultNoteSummary(
                    ref: VaultNoteRef(vaultID: connector.id, noteID: path),
                    title: url.deletingPathExtension().lastPathComponent,
                    snippet: String(MarkdownDocument(parsing: text).body.prefix(160)),
                    modified: metadata.contentModificationDate), title: Data(url.deletingPathExtension().lastPathComponent.lowercased().precomposedStringWithCanonicalMapping.utf8), text: Data(text.lowercased().precomposedStringWithCanonicalMapping.utf8), size: metadata.fileSize)
            }
            changed = changed || next.count != cached.count
            cached = next
            if changed {
                ordered = next.values.sorted {
                    if $0.summary.modified == $1.summary.modified { return $0.summary.ref.noteID < $1.summary.ref.noteID }
                    return ($0.summary.modified ?? .distantPast) > ($1.summary.modified ?? .distantPast)
                }
            }
            return ordered
        }
    }

    public var folder: URL? { root }
    public func file(of ref: VaultNoteRef) -> URL? { try? fileURL(for: ref.noteID) }

    public func read(_ ref: VaultNoteRef) async throws -> VaultNote {
        let url: URL
        do { url = try fileURL(for: ref.noteID) } catch { throw try gone() }
        let data = try data(at: url)
        guard let text = String(validating: data, as: UTF8.self) else { throw Self.unreadable }
        let document = MarkdownDocument(parsing: data.starts(with: Self.mark) ? String(text.unicodeScalars.dropFirst()) : text)
        return note(ref, document, data, at: url)
    }

    @discardableResult
    public func write(_ note: VaultNote) async throws -> VaultNote {
        let url: URL
        do { url = try fileURL(for: note.ref.noteID) } catch { throw try gone() }
        // Behind a link is another note, or a place where nothing is written.
        guard relativePath(url)?.split(separator: "/").contains(where: { $0.hasPrefix(".") }) == false else { throw VaultError.notFound }
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw Self.isLink }
        let disk = try data(at: url)
        let new = (disk.starts(with: Self.mark) ? Data(Self.mark) : Data()) + Data(note.document.text.utf8)
        if disk != new {
            guard note.version == VaultNote.version(disk) else { throw VaultError.conflict }
            try replace(disk, with: new, at: url)
        }
        return self.note(note.ref, note.document, new, at: url)
    }

    /// The byte order mark some editors put first. It is no part of the text,
    /// and a file that has one keeps it.
    private static let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let unreadable = VaultError.unavailable("Could not read that note. Check the vault folder's permissions.")
    private static let isLink = VaultError.unsupported("This note’s file is a link to another one now, so Context doesn’t save to it.")

    private func note(_ ref: VaultNoteRef, _ document: MarkdownDocument, _ data: Data, at url: URL) -> VaultNote {
        VaultNote(
            ref: VaultNoteRef(vaultID: id, noteID: ref.noteID), document: document, modified: Self.modificationDate(url),
            name: url.deletingPathExtension().lastPathComponent, version: VaultNote.version(data))
    }

    /// On a disk that is not there now, no note is known to be gone.
    private func gone() throws -> VaultError {
        try ensureRoot()
        return .notFound
    }

    private func data(at url: URL) throws -> Data {
        do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { throw try gone() } catch { throw Self.unreadable }
    }

    /// Puts `new` in the place of `old`, and only of `old`: the two files change
    /// places, and what comes out is looked at. Anything else goes back, so a
    /// save of another program in this very moment stays too. (One that writes
    /// into the file it has open, and not a new one, can still come too late.)
    private func replace(_ old: Data, with new: Data, at url: URL) throws {
        let failed = VaultError.unavailable("Could not write \(url.lastPathComponent). Check the vault folder's permissions.")
        guard let draft = try? VaultFile.draft(
            new, for: url.deletingPathExtension().lastPathComponent, in: url.deletingLastPathComponent(),
            like: url, version: String(VaultNote.version(old).prefix(16))
        ) else { throw failed }
        func out() -> Data? { try? Data(contentsOf: draft) }
        switch swap(draft, url) {
        case 0: break
        case ENOTSUP, EINVAL:
            // Some network and USB disks can't.
            let isSame = (try? Data(contentsOf: url)) == old
            if isSame, rename(draft.path, url.path) == 0 { return }
            VaultFile.drop(draft)
            throw isSame ? failed : VaultError.conflict
        case let error:
            VaultFile.drop(draft)
            throw error == ENOENT ? try gone() : failed
        }
        var found = out(), put: Data? = new
        if found == old {
            VaultFile.drop(draft)
            return
        }
        // Should yet another version come out by that, the latest has to be
        // there in the end.
        for _ in 0..<50 {
            guard swap(draft, url) == 0 else {
                try? VaultFile.move(draft, to: url)
                break
            }
            guard let next = out() else { break }
            if next == put {
                VaultFile.drop(draft)
                break
            }
            (put, found) = (found, next)
        }
        throw VaultError.conflict
    }

    public func create(title: String, body: String) async throws -> VaultNote {
        try ensureRoot()
        let folder = try newNoteFolder()
        let url: URL
        do { url = try VaultFile.create(Data(body.utf8), stem: NoteFileName.slug(title), in: folder) } catch {
            throw VaultError.unavailable("Could not write to \(folder.lastPathComponent). Check the vault folder's permissions.")
        }
        guard let rel = relativePath(url) else { throw VaultError.invalid("Could not create the note.") }
        return try await read(VaultNoteRef(vaultID: id, noteID: rel))
    }

    /// Local file for an embed in a note, if it exists in the vault.
    public func attachmentURL(_ target: String, in ref: VaultNoteRef) -> URL? {
        guard let note = try? fileURL(for: ref.noteID) else { return nil }
        return MarkdownBlocks.resolve(target, noteFolder: note.deletingLastPathComponent(), vaultRoot: root)
    }

    // MARK: - Paths

    /// Resolves a note id to a file inside the vault, refusing anything
    /// outside it or inside a hidden folder.
    public func fileURL(for noteID: String) throws -> URL {
        let parts = noteID.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty,
              parts.allSatisfy({ $0 != ".." && $0 != "." && !$0.hasPrefix(".") }),
              noteID.lowercased().hasSuffix(".md")
        else { throw VaultError.notFound }
        let url = root.appendingPathComponent(noteID).standardizedFileURL
        guard relativePath(url) != nil else { throw VaultError.notFound }
        return url
    }

    func relativePath(_ url: URL) -> String? {
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(base) else { return nil }
        return String(path.dropFirst(base.count))
    }

    /// Obsidian's "Default location for new notes" when it is a folder
    /// (read from `.obsidian/app.json`, never written); else the root.
    func newNoteFolder() throws -> URL {
        let config = root.appendingPathComponent(".obsidian/app.json")
        if let data = try? Data(contentsOf: config),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           json["newFileLocation"] as? String == "folder",
           let folder = json["newFileFolderPath"] as? String, !folder.isEmpty,
           !folder.split(separator: "/").contains(where: { $0 == ".." || $0.hasPrefix(".") })
        {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return root
    }

    func ensureRoot() throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw VaultError.unavailable("The vault folder \(root.lastPathComponent) is missing. Link it again.")
        }
    }

    func markdownFiles() -> [URL] {
        guard let walker = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var out: [URL] = []
        for case let url as URL in walker where url.pathExtension.lowercased() == "md" {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            out.append(url)
        }
        return out
    }

    static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
