import ContextVault
import Darwin
import Foundation

/// By what a file is known again after it got another name: its number on the
/// disk, which a rename keeps, and its bytes, for when a program made a new
/// file of it. Everything here reads the disk: off the main thread, please.
struct WriterMark: Codable, Equatable, Sendable {
    var number: UInt64
    var size: Int64
    /// In nanoseconds since 1970.
    var written: Int64
    var hash: String

    /// Nil for what is no plain file, or too large.
    init?(of url: URL, data: Data? = nil) {
        guard let info = Self.info(url), info.st_size <= WriterSources.mostBytes, let data = data ?? (try? Data(contentsOf: url)) else { return nil }
        self.init(info, hash: WriterSources.hash(data))
    }

    private init(_ info: stat, hash: String) {
        (number, size, self.hash) = (UInt64(info.st_ino), Int64(info.st_size), hash)
        written = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
    }

    private static func info(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG ? info : nil
    }

    /// The file's number alone. It reads nothing of it.
    static func number(of url: URL) -> UInt64? { info(url).map { UInt64($0.st_ino) } }

    /// What became of a file since it was marked.
    enum Fate: Equatable, Sendable {
        /// It is still there. The mark as it is now, nil when there can't be one.
        case here(WriterMark?)
        /// It goes by another name. `left` is the mark of a new file that
        /// stands under the old one.
        case moved(to: String, WriterMark?, left: WriterMark?)
        case gone
    }

    static func fate(of path: String, _ old: WriterMark?, in vault: BaseVault) -> Fate {
        let url = vault.url(forRelativePath: path), there = info(url)
        if let old, let now = place(of: old.number, in: vault), now != path, (now as NSString).pathExtension.lowercased() == (path as NSString).pathExtension.lowercased() {
            let isThere = there?.st_ino == ino_t(old.number)
            // Reached by both names: another letter case, or a linked folder.
            if !isThere || now.lowercased() == path.lowercased() {
                let mark = WriterMark(of: vault.url(forRelativePath: now))
                return .moved(to: now, mark, left: isThere || there == nil ? nil : WriterMark(of: url))
            }
        }
        guard let there else { return .gone }
        if let old, WriterMark(there, hash: old.hash) == old { return .here(old) }
        return .here(WriterMark(of: url))
    }

    /// Whether these can all be true at once: no file in two places, and no
    /// two in one. Otherwise one was renamed between the looks.
    static func isOneMoment(_ fates: [(path: String, fate: Fate)]) -> Bool {
        var places: [UInt64: String] = [:], numbers: [String: UInt64] = [:]
        func fits(_ path: String, _ mark: WriterMark?) -> Bool {
            guard let number = mark?.number else { return true }
            if places[number] == nil { places[number] = path }
            if numbers[path] == nil { numbers[path] = number }
            return places[number] == path && numbers[path] == number
        }
        return fates.allSatisfy { path, fate in
            switch fate {
            case .here(let mark): fits(path, mark)
            case .moved(let new, let mark, let left): fits(new, mark) && fits(path, left)
            case .gone: true
            }
        }
    }

    /// Where the file with this number is in the vault. Nil when it is gone,
    /// in the trash or outside. One open; nothing is searched.
    static func place(of number: UInt64, in vault: BaseVault) -> String? {
        var root = stat()
        guard stat(vault.root.path, &root) == 0, let real = realpath(vault.root.path, nil) else { return nil }
        defer { free(real) }
        let file = open("/.vol/\(root.st_dev)/\(number)", O_EVTONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &name) != -1 else { return nil }
        let place = name.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } } ?? "", prefix = String(cString: real) + "/"
        guard place.hasPrefix(prefix) else { return nil }
        let path = String(place.dropFirst(prefix.count))
        return path.split(separator: "/").contains { $0.hasPrefix(".") } ? nil : path
    }
}
