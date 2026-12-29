import CryptoKit
import Darwin
import Foundation

/// The vault as it is on disk right now: what may be indexed, and what each
/// file is really called.
///
/// "Could not list this folder" is always told apart from "this folder is
/// empty", because the index deletes rows for what is gone.
struct VaultFolder: Sendable {
    let url: URL
    let databaseURL: URL
    /// For a linked vault: a folder in it that is the Context vault, which is
    /// searched on its own. Its clipboard history stays out this way too.
    var leavingOut: URL?

    /// The vault once it has been found on disk.
    struct Root: Sendable {
        /// Links resolved, letter case as on disk, no slash at the end.
        let path: String
        /// The index's own files, if someone keeps them inside the vault, and
        /// a folder that is left out.
        let ownFiles: Set<String>
        /// A linked vault that never was Context's: `Clipboard` in it is a
        /// folder like any other.
        var isForeign = false

        /// Which vault an index belongs to, without storing its path.
        var key: String { VaultFolder.digest(path) }

        /// Volume and folder number. An empty folder left behind where a
        /// drive was mounted has another one.
        var identity: String {
            let volume = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            return "\(volume ?? "")/\(VaultFolder.info(path)?.st_ino ?? 0)"
        }

        func url(_ relative: String) -> URL { URL(fileURLWithPath: relative.isEmpty ? path : path + "/" + relative) }

        /// Never indexed: dot-files and dot-folders (`.obsidian`, `.trash`,
        /// `.context`), Clipboard, and the index itself.
        func isExcluded(_ relative: String) -> Bool {
            ownFiles.contains(relative) || relative.split(separator: "/").contains { Self.isExcluded(name: $0) }
        }

        static func isExcluded(name: some StringProtocol) -> Bool {
            name.hasPrefix(".") || (name.utf8.count == 9 && name.lowercased() == "clipboard")
        }
    }

    struct File: Sendable {
        let path: String
        let stamp: FileStamp
        /// Only its name is on this Mac. Reading it fetches all of it from
        /// iCloud or another service, and waits for that.
        var isAway = false
    }

    struct Listing: Sendable {
        var files: [File] = []
        /// Folders whose contents are unknown.
        var unlisted: [String] = []
    }

    // MARK: - Root

    /// The folder the person chose, as it is written, wherever it leads now.
    var configured: String { Self.digest(url.standardizedFileURL.path) }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func root() throws -> Root {
        guard let path = Self.realPath(url), let info = Self.info(path), info.st_mode & S_IFMT == S_IFDIR else {
            throw IndexError.vaultUnavailable
        }
        var own: Set<String> = []
        if let folder = Self.realPath(databaseURL.deletingLastPathComponent()), (folder + "/").hasPrefix(path + "/") {
            let inside = String((folder + "/" + databaseURL.lastPathComponent).dropFirst(path.count + 1))
            own = Set(IndexFile.suffixes.map { inside + $0 })
        }
        if let out = leavingOut.flatMap(Self.realPath), out.hasPrefix(path + "/") { own.insert(String(out.dropFirst(path.count + 1))) }
        return Root(path: path, ownFiles: own, isForeign: leavingOut != nil && Self.info(path + "/.context") == nil)
    }

    static func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        let path = String(cString: resolved)
        // `realpath` keeps the letter case it was given.
        return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? path
    }

    static func info(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    // MARK: - Listing

    /// Every file below `folder` that may be indexed. Links are not followed:
    /// they could lead out of the vault, or in circles. Throws only when the
    /// vault itself can't be listed.
    static func list(_ folder: String, in root: Root) throws -> Listing {
        var out = Listing()
        var folders = [folder]
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: root.url(folder).path)
            } catch CocoaError.fileReadNoSuchFile where !folder.isEmpty {
                continue
            } catch {
                guard !folder.isEmpty else { throw IndexError.vaultUnavailable }
                out.unlisted.append(folder)
                continue
            }
            for name in names where root.isForeign ? !name.hasPrefix(".") : !Root.isExcluded(name: name) {
                let path = folder.isEmpty ? name : folder + "/" + name
                guard !root.ownFiles.contains(path) else { continue }
                guard let info = info(root.path + "/" + path) else {
                    if errno != ENOENT { out.unlisted.append(path) }
                    continue
                }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: folders.append(path)
                case S_IFREG: out.files.append(File(path: path, stamp: FileStamp(info), isAway: info.st_flags & UInt32(SF_DATALESS) != 0))
                default: break
                }
            }
        }
        return out
    }
}

/// Changes whenever the file may have. The system sets the change time and
/// no app can set it back, so a rewrite of the same size that restores the
/// modification date is still noticed, and so is a change of permissions.
struct FileStamp: Equatable, Sendable {
    let text: String
    let size: Int64
    let modified: Double

    init(_ info: stat) {
        size = Int64(info.st_size)
        modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        text = "\(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) "
            + "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
    }

    /// Nil unless there is an ordinary file there now.
    static func of(_ url: URL) -> FileStamp? {
        guard let info = VaultFolder.info(url.path), info.st_mode & S_IFMT == S_IFREG else { return nil }
        return FileStamp(info)
    }
}

/// What things are really called, for one batch of changes. The Mac's disk
/// ignores letter case, so asking for `note.md` finds `Note.md`, and only the
/// folder's listing tells them apart. Each folder is listed once.
struct NameCache {
    enum Found {
        /// The name as it is on disk.
        case there(String)
        /// Gone. `in` is the nearest folder that still exists.
        case gone(in: String)
        /// A folder on the way can't be listed.
        case unknown
    }

    let root: VaultFolder.Root
    /// Names by their lowercased form. Nil for a folder that can't be listed.
    private var folders: [String: [String: [String]]?] = [:]

    init(root: VaultFolder.Root) { self.root = root }

    mutating func find(_ path: String) -> Found {
        var folder = ""
        let parts = path.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            guard let names = names(in: folder) else { return .unknown }
            let similar = names[part.lowercased()] ?? []
            guard let name = similar.first(where: { $0 == part }) ?? similar.first else { return .gone(in: folder) }
            let next = folder.isEmpty ? name : folder + "/" + name
            if index < parts.count - 1 {
                guard let info = VaultFolder.info(root.url(next).path) else { return .gone(in: folder) }
                guard info.st_mode & S_IFMT == S_IFDIR else { return .gone(in: folder) }
            }
            folder = next
        }
        return .there(folder)
    }

    /// True when `name` is in `folder` spelled exactly so. Nil if unknown.
    mutating func has(_ name: String, in folder: String) -> Bool? {
        guard let names = names(in: folder) else { return nil }
        return names[name.lowercased()]?.contains { $0.utf8.elementsEqual(name.utf8) } ?? false
    }

    private mutating func names(in folder: String) -> [String: [String]]? {
        if let known = folders[folder] { return known }
        let names = try? FileManager.default.contentsOfDirectory(atPath: root.url(folder).path)
        let byLowercase = names.map { Dictionary(grouping: $0) { $0.lowercased() } }
        folders[folder] = .some(byLowercase)
        return byLowercase
    }
}
