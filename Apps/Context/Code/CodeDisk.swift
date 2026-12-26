import ContextStore
import Darwin
import Foundation

/// Reading a code file, and the rules for what may be edited. Writing goes
/// through `Workspace.apply` (see `CodeIO`), never from here.
enum CodeDisk {
    /// A code file over this opens as plain facts; the editor is for files a
    /// person reads and types in.
    static let maximumBytes = 16_000_000

    struct Loaded: Sendable, Equatable {
        /// Exactly the file's text: its BOM, line ends and last line break stay.
        let text: String
        /// What `BoardCommand.write` compares.
        let version: String
    }

    enum Failure: Error, Equatable { case unreadable, tooLarge, notText }

    /// Follows no link, takes in no more than `limit` bytes, and only UTF-8.
    /// A file that isn't valid UTF-8 is not shown as text: saving it would
    /// change its bytes.
    nonisolated static func read(_ url: URL, limit: Int = maximumBytes) throws -> Loaded {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.unreadable }
        guard info.st_size <= limit else { throw Failure.tooLarge }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        // The file may have grown since it was measured.
        guard data.count <= limit else { throw Failure.tooLarge }
        guard let text = String(validating: data, as: UTF8.self) else { throw Failure.notText }
        return Loaded(text: text, version: Workspace.boardVersion(data))
    }

    /// Why a file can only be looked at, in one sentence; nil when it can be
    /// edited. `path` is relative to the vault, nil outside the base vault.
    static func onlyToLook(path: String?, url: URL, hasWorkspace: Bool) -> String? {
        guard hasWorkspace, let path else { return "This file is in a linked vault, so it can only be looked at." }
        if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            return "This file is in a hidden folder, so it can only be looked at."
        }
        if !FileManager.default.isWritableFile(atPath: url.path) { return "This file is locked, so it can only be looked at." }
        return nil
    }
}
