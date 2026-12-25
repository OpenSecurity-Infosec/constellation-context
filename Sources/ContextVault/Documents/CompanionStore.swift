import CryptoKit
import Darwin
import Foundation

/// Finds, reads and saves companions (ADR-0003).
///
/// Saving changes the base vault, so it belongs behind `Workspace.apply` like
/// every other change. Don't call `save` from a view.
public struct CompanionStore: Sendable {
    /// Only `.none`, `.nameTaken` and a `.found` whose marks apply allow
    /// sharing. The other two block it until the person has decided.
    public enum Lookup: Equatable, Sendable {
        /// Nothing marked and nothing added.
        case none
        case found(Companion)
        /// A normal note has the name. The file has no marks.
        case nameTaken
        /// The same bytes were marked under another name, and that file is
        /// gone or the name in the companion is not this one. Never empty.
        /// Ask, then call `reattach`, or save `.markAgain` to start afresh.
        case movedFrom([Companion])
        /// Too many notes in the folder, or one that can't be read, to rule
        /// out `movedFrom`. Ask, then save `.markAgain`, which may be empty.
        case notFullyChecked
    }

    public enum Change: Equatable, Sendable {
        /// The full new list of marks. Refused if the file has changed since
        /// it was last marked.
        case leaveOut([String], fileHash: String)
        /// The same, after the person has looked at the changed file and
        /// marked it again. Also the person's answer to `.movedFrom` and
        /// `.notFullyChecked`, so there it is saved even with no marks.
        case markAgain([String], fileHash: String)
        /// What the person wrote. Leaves the marks and their hash alone.
        case note(String, fileHash: String)

        var fileHash: String {
            switch self {
            case .leaveOut(_, let hash), .markAgain(_, let hash), .note(_, let hash): hash
            }
        }
    }

    static let largestCompanion = 5 * 1_048_576

    /// Notes opened while looking for a file's old companion. Each costs one
    /// short read.
    var scanLimit = 20_000
    /// For someone who asks about many files in a folder: the names of the
    /// notes in it that are companions or can't be read. Nil looks at every
    /// note, every time.
    public var companionNames: (@Sendable (_ folder: URL) -> [String]?)?
    static let scanHead = 65_536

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
    public func find(for file: URL, fileHash: String) throws -> Lookup {
        let url = try location(for: file)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            guard errno == ENOENT || errno == ENOTDIR else { throw CompanionError.unreadable }
            return try findMoved(to: file, fileHash: fileHash, in: url.deletingLastPathComponent()) ?? .none
        }
        let companion: Companion?
        switch info.st_mode & S_IFMT {
        case S_IFDIR: companion = nil
        // A link may lead to marks, but we neither follow nor replace it.
        case S_IFREG: companion = try read(url, size: Int(info.st_size))
        default: throw CompanionError.damaged
        }
        guard let companion else {
            return try findMoved(to: file, fileHash: fileHash, in: url.deletingLastPathComponent()) ?? .nameTaken
        }
        if companion.isFor(file.lastPathComponent) { return .found(companion) }
        // Both were renamed, or only the letter case changed.
        guard companion.sourceHash == fileHash else { throw CompanionError.damaged }
        return .movedFrom([companion])
    }

    private func read(_ url: URL, size: Int) throws -> Companion? {
        guard size <= Self.largestCompanion, let data = try? Data(contentsOf: url) else {
            throw CompanionError.unreadable
        }
        guard let text = String(validating: data, as: UTF8.self) else { throw CompanionError.damaged }
        return try Companion(url: url, text: text)
    }

    /// Companions in `folder` that were made for these exact bytes and whose
    /// own file is gone. Nil when there are certainly none.
    private func findMoved(to file: URL, fileHash: String, in folder: URL) throws -> Lookup? {
        let names: [String]
        do {
            names = try companionNames?(folder) ?? FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch CocoaError.fileReadNoSuchFile { return nil } catch { return .notFullyChecked }
        let home = file.deletingLastPathComponent()
        func exists(_ name: String) -> Bool {
            var info = stat()
            return lstat(home.appendingPathComponent(name).path, &info) == 0
        }

        var reads = 0
        var isSure = true
        var moved: [Companion] = []
        for name in names.sorted() where name.lowercased().hasSuffix(".md") {
            // Most companions still sit next to their file: no need to read.
            if exists(String(name.dropLast(3))) { continue }
            guard reads < scanLimit else {
                isSure = false
                break
            }
            reads += 1
            let url = folder.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                // Any note we can't read could be a stray companion: a file
                // without an extension has one with no second dot. Unsure.
                isSure = false
                continue
            }
            defer { try? handle.close() }
            guard let head = try? Self.head(of: handle) else {
                isSure = false
                continue
            }
            // Only a note that names these bytes can hold marks for them.
            guard head.range(of: Data(fileHash.utf8)) != nil,
                  let companion = try read(url, size: Int(info.st_size)), companion.sourceHash == fileHash
            else { continue }
            if companion.isFor(file.lastPathComponent) || !companion.possibleSources.contains(where: exists) {
                moved.append(companion)
            }
        }
        if !moved.isEmpty { return .movedFrom(moved) }
        return isSure ? nil : .notFullyChecked
    }

    /// Enough of a note to tell whether it is a companion: its beginning, and
    /// all of it when the front matter goes on past that. Never "unsure" for
    /// a note that only starts with a line: it would hide its whole folder.
    static func head(of handle: FileHandle) throws -> Data {
        let head = try handle.read(upToCount: scanHead) ?? Data()
        guard head.count == scanHead, Companion.hasUnclosedFrontMatter(String(decoding: head, as: UTF8.self)) else { return head }
        return head + (try handle.read(upToCount: largestCompanion) ?? Data())
    }

    // MARK: - Save

    /// Saves one change. `basedOn` is the companion the person was looking
    /// at, or nil if there was none; if the disk has moved on, nothing is
    /// written. Returns nil when there was nothing worth creating a note for.
    ///
    /// A companion that becomes empty is kept: the note is the person's.
    @discardableResult
    public func save(_ change: Change, for file: URL, basedOn: Companion?) throws -> Companion? {
        guard Companion.isHash(change.fileHash) else { throw CompanionError.invalidMark }
        let current: Companion?
        var answersQuestion = false
        switch try find(for: file, fileHash: change.fileHash) {
        case .none: current = nil
        case .found(let companion): current = companion
        case .nameTaken: throw CompanionError.nameTaken
        case .movedFrom(let found) where found.contains { $0.url.lastPathComponent == file.lastPathComponent + ".md" }:
            // It has the right name already, so it must be reattached first.
            throw CompanionError.needsConfirmation
        case .movedFrom, .notFullyChecked:
            guard case .markAgain = change else { throw CompanionError.needsConfirmation }
            (current, answersQuestion) = (nil, true)
        }
        guard current == basedOn else { throw CompanionError.conflict }
        return if let current {
            try update(current, with: change)
        } else {
            try create(change, for: file, evenIfEmpty: answersQuestion)
        }
    }

    /// Gives a renamed file its marks back, once the person has said they
    /// belong to it. `companion` comes from `.movedFrom`.
    @discardableResult
    public func reattach(_ companion: Companion, to file: URL, fileHash: String) throws -> Companion {
        guard case .movedFrom(let found) = try find(for: file, fileHash: fileHash), found.contains(companion) else {
            throw CompanionError.conflict
        }
        let name = file.lastPathComponent
        var document = companion.document
        document.setValue(name, for: "source")
        let url = try location(for: file)
        let moved = Companion(url: url, document: document, source: Companion.asWritten(name) ?? name,
                              sourceHash: companion.sourceHash, leaveOut: companion.leaveOut)
        if companion.url.lastPathComponent == url.lastPathComponent {
            do { try Data(document.text.utf8).write(to: url, options: .atomic) } catch { throw CompanionError.notSaved }
        } else {
            // The new note first: a failure in between leaves two, never none.
            try writeNew(moved)
            try? FileManager.default.removeItem(at: companion.url)
        }
        return moved
    }

    private func create(_ change: Change, for file: URL, evenIfEmpty: Bool) throws -> Companion? {
        let ids: [String], note: String, hash: String
        switch change {
        case .leaveOut(let list, let fileHash), .markAgain(let list, let fileHash): (ids, note, hash) = (list, "", fileHash)
        case .note(let text, let fileHash): (ids, note, hash) = ([], text, fileHash)
        }
        try Self.check(ids, hash)
        guard evenIfEmpty || !ids.isEmpty || !note.allSatisfy(\.isWhitespace) else { return nil }
        var document = MarkdownDocument(body: "")
        document.setValue(file.lastPathComponent, for: "source")
        document.setValue(hash, for: "source_hash")
        if !ids.isEmpty { document.setList(ids, for: "leave_out") }
        document.body = note
        let name = file.lastPathComponent
        let companion = Companion(url: try location(for: file), document: document, source: Companion.asWritten(name) ?? name, sourceHash: hash, leaveOut: ids)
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
        return Companion(url: old.url, document: MarkdownDocument(parsing: document.text), source: old.source, sourceHash: hash, leaveOut: ids)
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
