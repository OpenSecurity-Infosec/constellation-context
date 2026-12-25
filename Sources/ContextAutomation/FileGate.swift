import ContextDomain
import ContextDocuments
import ContextVault
import Darwin
import Foundation

/// The one way a file in the vault gets to an AI. It decides whether the file
/// exists as far as the AI is concerned, and what was left out of it.
struct FileGate {
    let vault: BaseVault
    var largestFile = HandoverLimits().fileBytes
    /// See `CompanionStore.companionNames`.
    var companionNames: (@Sendable (URL) -> [String]?)?

    /// A file that may be shared.
    struct Allowed {
        let file: DocumentFile
        /// Inside the vault, spelled as on disk.
        let path: String
        let marks: LeaveOut
    }

    enum Refusal: Error {
        /// Missing, private, outside the vault, or in a place no tool may
        /// read. They all look the same from outside.
        case notFound
        case failed(HandoverError)
    }

    static let largestText = 20 * 1_048_576
    private static let largestCompanion = 5 * 1_048_576

    // MARK: - Where

    /// A file's real place, with every link followed. Nil for anything
    /// outside the vault, hidden, in the trash or in Clipboard.
    func locate(_ path: String) -> (url: URL, path: String)? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
              let root = Self.realPath(vault.root.path), let real = Self.realPath(vault.root.path + "/" + path)
        else { return nil }
        // Judge the place it really is, not the name it was asked by.
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard real.hasPrefix(prefix) else { return nil }
        let inside = String(real.dropFirst(prefix.count))
        let folders = inside.split(separator: "/")
        guard !folders.contains(where: { $0.hasPrefix(".") }), folders.first?.lowercased() != "clipboard" else { return nil }
        // A hard link is an ordinary file here. Whoever put one in the vault
        // has put the file in the vault.
        var info = stat()
        guard lstat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return (URL(fileURLWithPath: real), inside)
    }

    /// Links resolved and letter case as on disk. Nil if nothing is there.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        let real = String(cString: resolved)
        return (try? URL(fileURLWithPath: real).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? real
    }

    // MARK: - Whether

    func open(_ path: String) throws -> Allowed {
        guard let (url, path) = locate(path) else { throw Refusal.notFound }
        // Private first, then size, and only then the hash, which reads all
        // of it. An answer that takes longer would tell the file is there.
        guard try companionPlaces(url).allSatisfy(mayBeShared) else { throw Refusal.notFound }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Refusal.notFound }
        guard let format = try? DocumentRecognizer.recognize(url).format,
              size <= Self.largestText || !Self.isText(format, name: url.lastPathComponent) else { throw Refusal.notFound }
        guard size <= largestFile else {
            guard format != .unknown, isKnownPublic(url) else { throw Refusal.notFound }
            throw Refusal.failed(.tooLarge(megabytes: largestFile / 1_048_576))
        }
        let file: DocumentFile
        do { file = try DocumentFile(reading: url) } catch DocumentError.changedWhileReading {
            throw Refusal.failed(.changedWhileReading)
        } catch is CancellationError { throw CancellationError() } catch { throw Refusal.notFound }
        return Allowed(file: file, path: path, marks: try marks(for: file))
    }

    /// Whether this file's companion files let it be shown whole: none may be
    /// private, none damaged or unclear, and none may leave parts out. This is
    /// the `marks(for:)` verdict for callers that already hold the file's
    /// bytes and hash, such as `read_note`, which pages notes of any size.
    func companionAllowsWhole(_ file: URL, hash: String) -> Bool {
        guard let places = try? companionPlaces(file), places.allSatisfy(mayBeShared) else { return false }
        for store in stores(for: file) {
            switch try? store.find(for: file, fileHash: hash) {
            case .none?, .nameTaken?: break
            case .found(let companion):
                guard Self.isPublic(companion), companion.leaveOut.isEmpty else { return false }
            case .movedFrom?, .notFullyChecked?, nil: return false
            }
        }
        return true
    }

    /// Call it when the answer is ready. The person may have made the file
    /// private or left something out while it was being made.
    func confirm(_ allowed: Allowed) throws {
        guard try marks(for: allowed.file) == allowed.marks else { throw Refusal.failed(.changedWhileReading) }
        do { try allowed.file.checkUnchanged() } catch { throw Refusal.failed(.changedWhileReading) }
    }

    private func marks(for file: DocumentFile) throws -> LeaveOut {
        try checkOwnText(file)
        guard try companionPlaces(file.url).allSatisfy(mayBeShared) else { throw Refusal.notFound }
        var found: [Companion] = []
        for store in stores(for: file.url) {
            let lookup: CompanionStore.Lookup
            // A companion that can't be read may say "private".
            do { lookup = try store.find(for: file.url, fileHash: file.hash) } catch { throw Refusal.notFound }
            switch lookup {
            case .none, .nameTaken: break
            case .found(let companion):
                guard Self.isPublic(companion) else { throw Refusal.notFound }
                found.append(companion)
            case .movedFrom(let companions):
                guard companions.allSatisfy(Self.isPublic) else { throw Refusal.notFound }
                throw Refusal.failed(.marksUnclear)
            // One of the notes that couldn't be checked may say "private".
            case .notFullyChecked: throw Refusal.notFound
            }
        }
        let marked = found.filter { !$0.leaveOut.isEmpty }
        guard let first = marked.first else { return .nothing }
        guard marked.allSatisfy({ $0.sourceHash == file.hash }) else { throw Refusal.failed(.marksUnclear) }
        return LeaveOut(ids: marked.flatMap(\.leaveOut), sourceHash: first.sourceHash)
    }

    /// For a file too large to read, that isn't text. Whatever can't be judged
    /// from a few small reads counts as private.
    private func isKnownPublic(_ file: URL) -> Bool {
        guard let places = try? companionPlaces(file) else { return false }
        // Its own companion must be sound. No file has this hash.
        for store in stores(for: file) {
            switch try? store.find(for: file, fileHash: String(repeating: "0", count: 64)) {
            case .none?, .nameTaken?, .found?: break
            case .movedFrom?, .notFullyChecked?, nil: return false
            }
        }
        // Without a hash, a companion left over from another name could be
        // this file's.
        return Set(places.map { $0.deletingLastPathComponent() }).allSatisfy { folder in
            holdsNoStrayCompanion(folder, home: file.deletingLastPathComponent())
        }
    }

    private func holdsNoStrayCompanion(_ folder: URL, home: URL) -> Bool {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch CocoaError.fileReadNoSuchFile {
            return true
        } catch { return false }
        let strays = names.filter {
            $0.lowercased().hasSuffix(".md") && !FileManager.default.fileExists(atPath: home.appendingPathComponent(String($0.dropLast(3))).path)
        }
        guard strays.count <= 2_000 else { return false }
        return strays.allSatisfy { name in
            guard let handle = try? FileHandle(forReadingFrom: folder.appendingPathComponent(name)) else { return false }
            defer { try? handle.close() }
            guard let head = try? handle.read(upToCount: 65_536) ?? Data() else { return false }
            return !Companion.isCompanion(String(decoding: head, as: UTF8.self))
        }
    }

    /// Anything named as a note counts, whatever its bytes look like.
    private static func isText(_ format: DocumentFormat, name: String) -> Bool {
        if ["md", "markdown"].contains((name as NSString).pathExtension.lowercased()) { return true }
        return switch format {
        case .markdown, .plainText, .sourceCode, .csv, .tsv, .excalidraw, .excalidrawMarkdown: true
        case .png, .jpeg, .gif, .webp, .heic, .tiff, .pdf, .docx, .sqlite, .unknown: false
        }
    }

    /// A note, and any other file that is text, can call itself private. A
    /// companion is never handed over: its marks tell where the gaps are.
    private func checkOwnText(_ file: DocumentFile) throws {
        guard Self.isText(file.format, name: file.name) else { return }
        guard let data = try? file.data(limit: Self.largestText), !NotePrivacy.isPrivate(data: data),
              let text = NoteFileText.decode(data), !Companion.isCompanion(text)
        else { throw Refusal.notFound }
    }

    /// A companion sits beside its file, or under `Companions` when the
    /// folder belongs to a linked vault. Nothing tells `contextctl` which
    /// folders are linked, so look in both places.
    private func stores(for file: URL) -> [CompanionStore] {
        [[], [file.deletingLastPathComponent()]].map {
            var store = CompanionStore(base: vault, linkedFolders: $0)
            store.companionNames = companionNames
            return store
        }
    }

    private func companionPlaces(_ file: URL) throws -> [URL] {
        do { return try stores(for: file).map { try $0.location(for: file) } } catch { throw Refusal.notFound }
    }

    /// Any note with the companion's name counts, even one the person wrote
    /// by hand with nothing in it but "private".
    private func mayBeShared(_ companion: URL) -> Bool {
        var info = stat()
        guard lstat(companion.path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return true
        case S_IFREG:
            guard info.st_size <= Self.largestCompanion, let data = try? Data(contentsOf: companion) else { return false }
            return !NotePrivacy.isPrivate(data: data)
        default: return false
        }
    }

    private static func isPublic(_ companion: Companion) -> Bool {
        !NotePrivacy.isPrivate(data: Data(companion.document.text.utf8))
    }
}
