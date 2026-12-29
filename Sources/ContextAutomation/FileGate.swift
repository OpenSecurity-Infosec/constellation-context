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
    /// Who is asking, as the AI's app names itself. A pack marked Client data
    /// is not there for anyone it does not list, in every tool. This is
    /// identification, not a lock: the name is the one the app gave.
    var agent: String?
    /// Only `read_pack` sets it, for the pack's own note: it checks the list
    /// itself, so as to say why.
    var opensClientPacks = false

    private var companions: CompanionRule { CompanionRule(vault: vault, companionNames: companionNames) }

    /// A file that may be shared.
    struct Allowed {
        let file: DocumentFile
        /// Inside the vault, spelled as on disk.
        let path: String
        let marks: LeaveOut
        /// What the person wrote about it.
        var note: String?
    }

    enum Refusal: Error {
        /// Missing, hidden from AIs, outside the vault, or in a place no tool may
        /// read. They all look the same from outside.
        case notFound
        case failed(HandoverError)
    }

    static let largestText = 20 * 1_048_576

    // MARK: - Where

    /// A file's real place, with every link followed. Nil for anything
    /// outside the vault, in a folder whose name begins with a dot, in the
    /// trash, in Clipboard or in a folder the person keeps from AIs.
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
        guard let hidden = try? vault.hiddenFromAIs(), !hidden.hides(at: vault.url(forRelativePath: path)),
              !hidden.hides(at: URL(fileURLWithPath: real)) else { return nil }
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

    /// Whether `add_document` may copy it into a project: any file out of the
    /// vault, which the AI's own app can read anyway. In the vault, only what
    /// `open` gives. Its answer is the same, too, for one that is not there.
    func mayCopy(_ url: URL) -> Bool {
        guard let hidden = try? vault.hiddenFromAIs(), !hidden.hides(at: url) else { return false }
        guard let root = Self.realPath(vault.root.path), let real = Self.realPath(url.path) else { return false }
        guard real.hasPrefix(root + "/") else { return true }
        do { _ = try open(String(real.dropFirst(root.count + 1))) } catch Refusal.failed { return true } catch { return false }
        return true
    }

    /// A handoff can restart the whole access check on a concurrent save.
    /// Other callers must still treat unverified text as missing, including
    /// `mayCopy`, which lets some kinds of `.failed` through.
    func open(_ path: String, retryChanges: Bool = false, afterHash: ((URL) throws -> Void)? = nil) throws -> Allowed {
        guard let (url, path) = locate(path) else { throw Refusal.notFound }
        // Private first, then size, and only then the hash, which reads all
        // of it. An answer that takes longer would tell the file is there.
        guard companions.noneIsPrivate(for: url) else { throw Refusal.notFound }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Refusal.notFound }
        guard let format = try? DocumentRecognizer.recognize(url).format,
              size <= Self.largestText || !Self.isText(format, name: url.lastPathComponent) else { throw Refusal.notFound }
        guard size <= largestFile else {
            guard format != .unknown, companions.isKnownPublic(url) else { throw Refusal.notFound }
            throw Refusal.failed(.tooLarge(megabytes: largestFile / 1_048_576))
        }
        let file: DocumentFile
        do { file = try DocumentFile(reading: url) } catch DocumentError.changedWhileReading {
            throw Refusal.failed(.changedWhileReading)
        } catch is CancellationError { throw CancellationError() } catch { throw Refusal.notFound }
        try afterHash?(url)
        return Allowed(file: file, path: path, marks: try marks(for: file, retryChanges: retryChanges), note: companions.note(for: file.url, hash: file.hash))
    }

    /// Call it when the answer is ready. The person may have made the file
    /// private or left something out while it was being made.
    func confirm(_ allowed: Allowed) throws {
        guard try marks(for: allowed.file) == allowed.marks,
              companions.note(for: allowed.file.url, hash: allowed.file.hash) == allowed.note else { throw Refusal.failed(.changedWhileReading) }
        do { try allowed.file.checkUnchanged() } catch { throw Refusal.failed(.changedWhileReading) }
    }

    private func marks(for file: DocumentFile, retryChanges: Bool = false) throws -> LeaveOut {
        try checkOwnText(file, retryChanges: retryChanges)
        switch companions.verdict(for: file.url, hash: file.hash) {
        case .whole: return .nothing
        case .parts(let ids, let hash): return LeaveOut(ids: ids, sourceHash: hash)
        case .unclear: throw Refusal.failed(.marksUnclear)
        case .hidden: throw Refusal.notFound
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
    private func checkOwnText(_ file: DocumentFile, retryChanges: Bool) throws {
        guard Self.isText(file.format, name: file.name) else { return }
        let data: Data
        do { data = try file.data(limit: Self.largestText) } catch DocumentError.changedWhileReading where retryChanges {
            throw Refusal.failed(.changedWhileReading)
        } catch { throw Refusal.notFound }
        guard let hidden = try? vault.hiddenFromAIs(), !hidden.hides(data: data),
              let text = NoteFileText.decode(data), !Companion.isCompanion(text)
        else { throw Refusal.notFound }
        guard opensClientPacks || PackManifest.mayOpen(text, ai: agent) else { throw Refusal.notFound }
    }
}
