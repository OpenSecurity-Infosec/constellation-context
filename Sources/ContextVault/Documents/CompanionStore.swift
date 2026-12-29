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
        /// The whole file, with one switch: `private: true` in the companion,
        /// which every way out to an AI obeys. The marks stay as they are.
        case keepFromAIs(Bool, fileHash: String)

        var fileHash: String {
            switch self {
            case .leaveOut(_, let hash), .markAgain(_, let hash), .note(_, let hash), .keepFromAIs(_, let hash): hash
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
    /// Tests put another program's save beside it.
    public var swap: @Sendable (URL, URL) -> Int32 = VaultFile.swap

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
            try replace(companion.data, with: moved.data, at: url)
        } else {
            // The new note first: a failure in between leaves two, never none.
            try writeNew(moved)
            try? remove(companion.data, at: companion.url)
        }
        return moved
    }

    /// The other answer, for a companion that has this file's name already:
    /// its marks are for something else. What the person wrote in it stays.
    @discardableResult
    public func startOver(_ companion: Companion, for file: URL, fileHash: String) throws -> Companion {
        guard case .movedFrom(let found) = try find(for: file, fileHash: fileHash), found.contains(companion),
              companion.url.lastPathComponent == file.lastPathComponent + ".md" else { throw CompanionError.conflict }
        let name = file.lastPathComponent
        var document = companion.document
        document.setValue(name, for: "source")
        document.setList([], for: "leave_out")
        let fresh = Companion(url: companion.url, document: document, source: Companion.asWritten(name) ?? name, sourceHash: fileHash, leaveOut: [])
        try replace(companion.data, with: fresh.data, at: companion.url)
        return fresh
    }

    private func create(_ change: Change, for file: URL, evenIfEmpty: Bool) throws -> Companion? {
        let hash = change.fileHash
        var ids: [String] = [], note = "", isKept = false
        switch change {
        case .leaveOut(let list, _), .markAgain(let list, _): ids = list
        case .note(let text, _): note = text
        case .keepFromAIs(let isOn, _): isKept = isOn
        }
        try Self.check(ids, hash)
        guard evenIfEmpty || isKept || !ids.isEmpty || !note.allSatisfy(\.isWhitespace) else { return nil }
        var document = MarkdownDocument(body: "")
        document.setValue(file.lastPathComponent, for: "source")
        document.setValue(hash, for: "source_hash")
        if !ids.isEmpty { document.setList(ids, for: "leave_out") }
        if isKept { document.setFlag(true, for: Self.privateKey) }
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
        case .keepFromAIs(let isOn, _):
            if isOn != NotePrivacy.isPrivate(document) {
                if isOn { document.setFlag(true, for: Self.privateKey) } else { document.setValue(nil, for: Self.privateKey) }
            }
        }
        try Self.check(ids, hash)
        if ids != old.leaveOut { document.setList(ids, for: "leave_out") }
        if hash != old.sourceHash { document.setValue(hash, for: "source_hash") }
        guard document != old.document else { return old }
        try replace(old.data, with: Data(document.text.utf8), at: old.url)
        // Parse what was written, so the caller holds what the disk holds.
        return Companion(url: old.url, document: MarkdownDocument(parsing: document.text), source: old.source, sourceHash: hash, leaveOut: ids)
    }

    private static let privateKey = "private"

    // MARK: - Never over another program's change

    /// Puts `new` in the place of `old`. If anything else is there, even
    /// since a moment ago, that stays and this throws `.conflict`.
    func replace(_ old: Data, with new: Data, at url: URL) throws {
        let folder = url.deletingLastPathComponent(), stem = url.deletingPathExtension().lastPathComponent
        // What a crash leaves is recognised by this version (`VaultFile`).
        let version = SHA256.hash(data: old).prefix(8).map { String(format: "%02x", $0) }.joined()
        guard (try? Data(contentsOf: url)) == old else { throw CompanionError.conflict }
        guard FileManager.default.isWritableFile(atPath: url.path),
              let draft = try? VaultFile.draft(new, for: stem, in: folder, like: url, version: version) else { throw CompanionError.notSaved }
        let error = swap(draft, url)
        if error == ENOTSUP || error == EINVAL {
            // Some network and USB disks can't swap.
            guard (try? Data(contentsOf: url)) == old, rename(draft.path, url.path) == 0 else {
                VaultFile.drop(draft)
                throw CompanionError.conflict
            }
            return
        }
        guard error == 0 else {
            VaultFile.drop(draft)
            throw error == ENOENT ? CompanionError.conflict : CompanionError.notSaved
        }
        guard var there = try? Data(contentsOf: draft) else { throw CompanionError.notSaved }
        if there == old {
            VaultFile.drop(draft)
            return
        }
        // Another program's version came out: back it goes. Should yet another
        // come out by that, the latest has to be there in the end.
        for _ in 0..<50 {
            guard swap(draft, url) == 0, let out = try? Data(contentsOf: draft) else { throw CompanionError.conflict }
            if out == new || out == there {
                VaultFile.drop(draft)
                break
            }
            there = out
        }
        throw CompanionError.conflict
    }

    /// Removes a companion that still says `old`.
    func remove(_ old: Data, at url: URL) throws {
        let aside = url.deletingLastPathComponent().appendingPathComponent(".companion-\(UUID().uuidString)")
        do { try VaultFile.move(url, to: aside) } catch { throw CompanionError.conflict }
        if (try? Data(contentsOf: aside)) == old {
            unlink(aside.path)
            return
        }
        try? VaultFile.move(aside, to: url)
        throw CompanionError.conflict
    }

    // MARK: - Undo

    /// Takes a change back, or makes it again with `step.reversed`. Only if
    /// the files still say what the change left in them.
    public func putBack(_ step: CompanionStep) throws {
        guard step.parts.allSatisfy({ Self.data(at: $0.url) == $0.after }) else { throw CompanionError.conflict }
        // Marks under the old name are only found again for the bytes they were
        // made for. Once the file changed, nobody would know of them, and what
        // the person left out would go to AIs.
        if let file = step.file, step.parts.contains(where: { $0.before != nil && $0.after == nil }) {
            guard let now = try? Data(contentsOf: file, options: .mappedIfSafe), let there = step.parts.compactMap(\.before).first,
                  let companion = try? Companion(url: file, text: String(decoding: there, as: UTF8.self)),
                  companion.sourceHash == SHA256.hash(data: now).map({ String(format: "%02x", $0) }).joined()
            else { throw CompanionError.changedSinceMarked }
        }
        // Marks appear in one place before they go from the other.
        for part in step.parts where part.before != nil {
            guard let before = part.before else { continue }
            if let after = part.after { try replace(after, with: before, at: part.url) } else { try create(before, at: part.url) }
        }
        for part in step.parts where part.before == nil {
            if let after = part.after { try remove(after, at: part.url) }
        }
    }

    static func data(at url: URL) -> Data? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func check(_ ids: [String], _ hash: String) throws {
        guard ids.allSatisfy(Companion.isPassageID), Set(ids).count == ids.count, Companion.isHash(hash)
        else { throw CompanionError.invalidMark }
    }

    /// Creates the note complete or not at all, and never over another file,
    /// even one that appeared a moment ago.
    private func writeNew(_ companion: Companion) throws { try create(companion.data, at: companion.url) }

    func create(_ data: Data, at url: URL) throws {
        let folder = url.deletingLastPathComponent()
        // `Companions` could be a link that leads out of the base vault.
        guard ownedPath(Self.realPath(folder)) != nil else { throw CompanionError.notAllowed }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch { throw CompanionError.notSaved }

        let draft = folder.appendingPathComponent(".companion-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: draft) }
        do { try data.write(to: draft, options: .withoutOverwriting) } catch { throw CompanionError.notSaved }
        guard renamex_np(draft.path, url.path, UInt32(RENAME_EXCL)) != 0 else { return }
        switch errno {
        case EEXIST: throw CompanionError.nameTaken
        case ENOTSUP, EINVAL:
            // Some network and USB disks can't do that. This can't replace a
            // file either, but a crash half way could leave a short note.
            do { try data.write(to: url, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {
                throw CompanionError.nameTaken
            } catch { throw CompanionError.notSaved }
        default: throw CompanionError.notSaved
        }
    }
}
