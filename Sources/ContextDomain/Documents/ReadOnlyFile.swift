import CryptoKit
import Darwin
import Foundation

/// One file opened for reading only. Everything the document code reads from
/// a file it does not own goes through here.
///
/// It never follows a link, never waits on a pipe, and notices when the file
/// is written to or replaced between opening and `checkUnchanged()`.
final class ReadOnlyFile {
    /// What must stay the same for two reads to be of the same version.
    struct Version: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let modified: [Int]
        /// The system sets this on every change and no app can set it back,
        /// so it catches a rewrite that restores the modification date.
        let changed: [Int]

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = Int(info.st_size)
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }
    }

    let url: URL
    let version: Version
    private let descriptor: Int32
    var size: Int { version.size }

    init(_ url: URL) throws {
        guard url.isFileURL else { throw DocumentError.unreadable }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR: throw DocumentError.notFound
            case ELOOP: throw DocumentError.symlink
            default: throw DocumentError.unreadable
            }
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            close(descriptor)
            throw DocumentError.unreadable
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw info.st_mode & S_IFMT == S_IFDIR ? DocumentError.folder : DocumentError.notAFile
        }
        self.url = url
        self.descriptor = descriptor
        version = Version(info)
    }

    deinit { close(descriptor) }

    /// Exactly `count` bytes from `offset`. Fewer means the file shrank.
    func bytes(at offset: Int, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else {
            throw DocumentError.changedWhileReading
        }
        var data = Data(count: count)
        var done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { buffer in
                pread(descriptor, buffer.baseAddress.map { $0 + done }, count - done, off_t(offset + done))
            }
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { throw DocumentError.unreadable }
            guard got > 0 else { throw DocumentError.changedWhileReading }
            done += got
        }
        return data
    }

    /// SHA-256 of the whole file as lowercase hex, holding one piece in memory.
    func sha256(pieceSize: Int = 1_048_576, afterPiece: (Int) throws -> Void = { _ in }) throws -> String {
        var hasher = SHA256()
        var offset = 0
        while offset < size {
            try Task.checkCancellation()
            // The pool frees each piece at once instead of at the end.
            offset += try autoreleasepool {
                let piece = try bytes(at: offset, count: min(pieceSize, size - offset))
                hasher.update(data: piece)
                return piece.count
            }
            try afterPiece(offset)
        }
        try checkUnchanged()
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Throws if the open file was written to, or another file took its name.
    func checkUnchanged() throws {
        var open = stat(), named = stat()
        guard fstat(descriptor, &open) == 0, Version(open) == version,
              lstat(url.path, &named) == 0, Version(named) == version
        else { throw DocumentError.changedWhileReading }
    }
}
