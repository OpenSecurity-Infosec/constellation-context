import CryptoKit
import Darwin
import Foundation

/// Finds, reads and saves companions (ADR-0003).
///
/// Saving changes the base vault, so it belongs behind `Workspace.apply` like
/// every other change. Don't call `save` from a view.
public struct CompanionStore: Sendable {
    public enum Lookup: Equatable, Sendable {
        /// Nothing marked and nothing added.
        case none
        case found(Companion)
        /// A normal note has the name. The file has no marks.
        case nameTaken
    }

    public enum Change: Equatable, Sendable {
        /// The full new list of marks. Refused if the file has changed since
        /// it was last marked.
        case leaveOut([String], fileHash: String)
        /// The same, after the person has looked at the changed file and
        /// marked it again.
        case markAgain([String], fileHash: String)
        /// What the person wrote. Leaves the marks and their hash alone.
        case note(String, fileHash: String)
    }

    static let largestCompanion = 5 * 1_048_576

    public let base: BaseVault
    /// Folders of linked vaults. Nothing is ever created inside one.
    public let linkedFolders: [URL]

    public init(base: BaseVault, linkedFolders: [URL]) {
        self.base = base
        self.linkedFolders = linkedFolders
    }

    public init(base: BaseVault, linked: [LinkedVault]) {
        self.init(base: base, linkedFolders: linked.compactMap { $0.path.map { URL(fileURLWithPath: $0, isDirectory: true) } })
    }

    // MARK: - Where

    /// Beside the file when Context owns the folder. Otherwise in the base
    /// vault, at `Companions/<folder name> <key>/<file name>.md`, where the
    /// key comes from the folder's full path so two folders never share.
    public func location(for file: URL) throws -> URL {
        let name = file.lastPathComponent
        guard !name.isEmpty, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) })
        else { throw CompanionError.notAllowed }
        let folder = Self.realPath(file.deletingLastPathComponent())
        if let inside = ownedPath(folder) {
            guard !inside.contains(where: { $0.hasPrefix(".") }) else { throw CompanionError.notAllowed }
            return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".md")
        }
        let key = SHA256.hash(data: Data(folder.precomposedStringWithCanonicalMapping.utf8))
            .prefix(6).map { String(format: "%02x", $0) }.joined()
        let label = NoteFileName.slug((folder as NSString).lastPathComponent)
        return base.root.appendingPathComponent("Companions/\(label) \(key)", isDirectory: true)
            .appendingPathComponent(name + ".md")
    }

    /// The folder's parts below the base vault, or nil if it is not Context's
    /// own. When a linked vault sits inside the base vault, or the other way
    /// round, the inner one decides.
    private func ownedPath(_ folder: String) -> [Substring]? {
        let root = Self.realPath(base.root)
        guard let inside = Self.parts(of: folder, below: root) else { return nil }
        let isLinked = linkedFolders.map(Self.realPath).contains {
            $0.count > root.count && Self.parts(of: folder, below: $0) != nil
        }
        return isLinked ? nil : inside
    }

    private static func parts(of path: String, below root: String) -> [Substring]? {
        if path == root { return [] }
        guard path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return nil }
        return path.dropFirst(root.count).split(separator: "/")
    }

    /// Links resolved and letter case as on disk, for as much as exists.
    private static func realPath(_ url: URL) -> String {
        let url = url.standardizedFileURL
        // `realpath` follows links, the last part included. `canonicalPath`
        // doesn't, but it does give the letter case that is on disk.
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            let path = String(cString: resolved)
            return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? path
        }
        guard url.path != "/", !url.path.isEmpty else { return "/" }
        return (realPath(url.deletingLastPathComponent()) as NSString).appendingPathComponent(url.lastPathComponent)
    }

    // MARK: - Read

    /// Throws `.damaged` or `.unreadable` instead of saying "no marks" when
    /// it can't be sure. Don't share the file's text in that case.
    public func find(for file: URL) throws -> Lookup {
        let url = try location(for: file)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return .none }
            throw CompanionError.unreadable
        }
        // A link or folder with the name is somebody else's. Leave it alone.
        guard info.st_mode & S_IFMT == S_IFREG else { return .nameTaken }
        guard info.st_size <= Self.largestCompanion, let data = try? Data(contentsOf: url) else {
            throw CompanionError.unreadable
        }
        guard let text = String(validating: data, as: UTF8.self) else { throw CompanionError.damaged }
        return try Companion(url: url, text: text, fileName: file.lastPathComponent).map(Lookup.found) ?? .nameTaken
    }

    // MARK: - Save

    /// Saves one change. `basedOn` is the companion the person was looking
    /// at, or nil if there was none; if the disk has moved on, nothing is
    /// written. Returns nil when there was nothing worth creating a note for.
    ///
    /// A companion that becomes empty is kept: the note is the person's.
    @discardableResult
    public func save(_ change: Change, for file: URL, basedOn: Companion?) throws -> Companion? {
        let current: Companion?
        switch try find(for: file) {
        case .none: current = nil
        case .found(let companion): current = companion
        case .nameTaken: throw CompanionError.nameTaken
        }
        guard current == basedOn else { throw CompanionError.conflict }
        return if let current {
            try update(current, with: change)
        } else {
            try create(change, for: file)
        }
    }

    private func create(_ change: Change, for file: URL) throws -> Companion? {
        let ids: [String], note: String, hash: String
        switch change {
        case .leaveOut(let list, let fileHash), .markAgain(let list, let fileHash): (ids, note, hash) = (list, "", fileHash)
        case .note(let text, let fileHash): (ids, note, hash) = ([], text, fileHash)
        }
        try Self.check(ids, hash)
        guard !ids.isEmpty || !note.allSatisfy(\.isWhitespace) else { return nil }
        var document = MarkdownDocument(body: "")
        document.setValue(file.lastPathComponent, for: "source")
        document.setValue(hash, for: "source_hash")
        if !ids.isEmpty { document.setList(ids, for: "leave_out") }
        document.body = note
        let companion = Companion(url: try location(for: file), document: document, sourceHash: hash, leaveOut: ids)
        try writeNew(companion)
        return companion
    }

    private func update(_ old: Companion, with change: Change) throws -> Companion {
        var document = old.document
        var hash = old.sourceHash, ids = old.leaveOut
        switch change {
        case .note(let text, let fileHash):
            try Self.check([], fileHash)
            // A closing fence at the very end of the file has no line break.
            let joins = document.header?.utf8.last != UInt8(ascii: "\n") && !text.isEmpty
            if text != document.body { document.body = (joins ? "\n" : "") + text }
        case .leaveOut(let list, let fileHash):
            // With no marks on record there is nothing that could be moved.
            guard old.sourceHash == fileHash || old.leaveOut.isEmpty else { throw CompanionError.changedSinceMarked }
            (ids, hash) = (list, fileHash)
        case .markAgain(let list, let fileHash):
            (ids, hash) = (list, fileHash)
        }
        try Self.check(ids, hash)
        if ids != old.leaveOut { document.setList(ids, for: "leave_out") }
        if hash != old.sourceHash { document.setValue(hash, for: "source_hash") }
        guard document != old.document else { return old }
        do {
            try Data(document.text.utf8).write(to: old.url, options: .atomic)
        } catch { throw CompanionError.notSaved }
        // Parse what was written, so the caller holds what the disk holds.
        return Companion(url: old.url, document: MarkdownDocument(parsing: document.text), sourceHash: hash, leaveOut: ids)
    }

    private static func check(_ ids: [String], _ hash: String) throws {
        guard ids.allSatisfy(Companion.isPassageID), Set(ids).count == ids.count, Companion.isHash(hash)
        else { throw CompanionError.invalidMark }
    }

    /// Creates the note complete or not at all, and never over another file,
    /// even one that appeared a moment ago.
    private func writeNew(_ companion: Companion) throws {
        let folder = companion.url.deletingLastPathComponent()
        // `Companions` could be a link that leads out of the base vault.
        guard ownedPath(Self.realPath(folder)) != nil else { throw CompanionError.notAllowed }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch { throw CompanionError.notSaved }

        let data = Data(companion.document.text.utf8)
        let draft = folder.appendingPathComponent(".companion-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: draft) }
        do { try data.write(to: draft, options: .withoutOverwriting) } catch { throw CompanionError.notSaved }
        guard renamex_np(draft.path, companion.url.path, UInt32(RENAME_EXCL)) != 0 else { return }
        switch errno {
        case EEXIST: throw CompanionError.nameTaken
        case ENOTSUP, EINVAL:
            // Some network and USB disks can't do that. This can't replace a
            // file either, but a crash half way could leave a short note.
            do { try data.write(to: companion.url, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {
                throw CompanionError.nameTaken
            } catch { throw CompanionError.notSaved }
        default: throw CompanionError.notSaved
        }
    }
}
