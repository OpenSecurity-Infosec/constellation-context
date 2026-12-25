import ContextDomain
import ContextDocuments
import ContextVault
import Darwin
import Foundation

/// The one way a file in the vault gets to an AI. It decides whether the file
/// exists as far as the AI is concerned, and what was left out of it.
struct FileGate {
    let vault: BaseVault
    var largestHashed = 2_048 * 1_048_576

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
        // The marks are found by the file's hash, which takes reading all of
        // it. Past this size that is too slow, and without them we can't tell
        // whether the file is private, so it counts as if it were.
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largestHashed else {
            throw Refusal.notFound
        }
        let file: DocumentFile
        do { file = try DocumentFile(reading: url) } catch DocumentError.changedWhileReading {
            throw Refusal.failed(.changedWhileReading)
        } catch is CancellationError { throw CancellationError() } catch { throw Refusal.notFound }
        return Allowed(file: file, path: path, marks: try marks(for: file))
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

    /// A note, and any other file that is text, can call itself private. A
    /// companion is never handed over: its marks tell where the gaps are.
    private func checkOwnText(_ file: DocumentFile) throws {
        switch file.format {
        case .markdown, .plainText, .sourceCode, .csv, .tsv, .excalidraw, .excalidrawMarkdown:
            guard file.size <= Self.largestText else { throw Refusal.notFound }
            guard let data = try? file.data(limit: Self.largestText), !NotePrivacy.isPrivate(data: data),
                  let text = NoteFileText.decode(data), !Companion.isCompanion(text)
            else { throw Refusal.notFound }
        default: break
        }
    }

    /// A companion sits beside its file, or under `Companions` when the
    /// folder belongs to a linked vault. Nothing tells `contextctl` which
    /// folders are linked, so look in both places.
    private func stores(for file: URL) -> [CompanionStore] {
        [CompanionStore(base: vault, linkedFolders: []),
         CompanionStore(base: vault, linkedFolders: [file.deletingLastPathComponent()])]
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
