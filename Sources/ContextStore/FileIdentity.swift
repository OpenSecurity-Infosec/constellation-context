import ContextVault
import Foundation

/// The file itself, whatever it is called: its number on its volume. A rename
/// or a move keeps it. An atomic save makes a new one, so it has to be taken
/// again after every write.
public struct FileIdentity: Hashable, Sendable {
    let volume: dev_t
    let number: ino_t

    init(volume: dev_t, number: ino_t) { (self.volume, self.number) = (volume, number) }

    /// Nil when there is no plain file at `url`.
    public init?(of url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        volume = info.st_dev
        number = info.st_ino
    }

    /// Opens the file whatever it is called now, on volumes that can.
    public var path: String { "/.vol/\(volume)/\(number)" }

    /// Where the file is now, if that is a Markdown file in `vault`. Costs one
    /// open; nothing is searched.
    public func location(in vault: BaseVault) -> URL? {
        let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else { return nil }
        let place = buffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } } ?? ""
        guard let root = realpath(vault.root.path, nil) else { return nil }
        defer { free(root) }
        let prefix = String(cString: root) + "/"
        guard place.hasPrefix(prefix), place.lowercased().hasSuffix(".md") else { return nil }
        return vault.url(forRelativePath: String(place.dropFirst(prefix.count)))
    }
}

/// What tells that a file changed without reading it. The date alone doesn't:
/// a program can set it back, and two saves can have the same.
struct FileStamp: Equatable {
    private(set) var identity: FileIdentity
    private(set) var size: off_t
    /// In nanoseconds since 1970.
    private var written: Int, changed: Int

    init?(of url: URL) {
        var isHidden = false
        self.init(path: url.path, isHidden: &isHidden)
    }

    /// Nil when there is no plain file at `path`.
    init?(path: String, isHidden: inout Bool) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        isHidden = info.st_flags & UInt32(UF_HIDDEN) != 0
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        identity = FileIdentity(volume: info.st_dev, number: info.st_ino)
        size = info.st_size
        written = Self.nanoseconds(info.st_mtimespec)
        changed = Self.nanoseconds(info.st_ctimespec)
    }

    init(_ identity: FileIdentity, size: off_t, written: timespec, changed: timespec) {
        (self.identity, self.size) = (identity, size)
        self.written = Self.nanoseconds(written)
        self.changed = Self.nanoseconds(changed)
    }

    /// A date too far off, which only a damaged file has, counts as the furthest.
    private static func nanoseconds(_ time: timespec) -> Int {
        let (seconds, isOver) = time.tv_sec.multipliedReportingOverflow(by: 1_000_000_000)
        return isOver ? (time.tv_sec < 0 ? .min : .max) : seconds &+ time.tv_nsec
    }

    var date: Date { Date(timeIntervalSince1970: Double(written / 1_000_000_000) + Double(written % 1_000_000_000) / 1e9) }

    /// The same file with the same text in it, though its name or its
    /// attributes may have changed.
    func isSameText(as other: FileStamp) -> Bool {
        (identity, size) == (other.identity, other.size) && written == other.written
    }
}
