import Foundation

/// Files in a vault, made and replaced so that no program ever sees half of
/// one and none is written over unseen. Everything is written whole under a
/// hidden name in the same folder (a draft) and then takes its place.
public enum VaultFile {
    // MARK: - New files

    /// Makes `stem.ext`, or `stem 2.ext`, `stem 3.ext`… when there is one.
    public static func create(_ data: Data, stem: String, ext: String = "md", in folder: URL, modified: Date? = nil) throws -> URL {
        let draft = try draft(data, for: stem, in: folder)
        defer { unlink(draft.path) }
        if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: draft.path) }
        return try move(draft, stem: stem, ext: ext, to: folder)
    }

    /// Makes the file at `url`. Throws `EEXIST` when there is one.
    public static func create(_ data: Data, at url: URL) throws {
        let draft = try draft(data, for: url.deletingPathExtension().lastPathComponent, in: url.deletingLastPathComponent())
        defer { unlink(draft.path) }
        try move(draft, to: url)
    }

    /// Moves a file into `folder`, under the first free name.
    public static func move(_ file: URL, stem: String, ext: String = "md", to folder: URL) throws -> URL {
        var taken = Set<String>()
        while true {
            let url = NoteFileName.available(stem: stem, ext: ext, in: folder, taken: taken)
            do {
                try move(file, to: url)
                return url
            } catch let error as POSIXError where error.code == .EEXIST {
                taken.insert(url.lastPathComponent)
            }
        }
    }

    /// Moves a file, never over another one: that throws `EEXIST`.
    public static func move(_ file: URL, to url: URL) throws {
        if renamex_np(file.path, url.path, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case ENOTSUP, EINVAL:
            // Some network and USB disks can't. The name is claimed with an
            // empty file first, so another program's is still never replaced.
            let claim = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard claim >= 0 else { throw failure() }
            close(claim)
            guard rename(file.path, url.path) == 0 else {
                let error = failure()
                unlink(url.path)
                throw error
            }
        case EXDEV: try FileManager.default.moveItem(at: file, to: url)
        default: throw failure()
        }
    }

    // MARK: - Drafts

    /// What a draft's name ends in.
    public static let ending = ".context-save"

    /// Writes `data` to a hidden file in `folder`. With `original` it gets
    /// that file's permissions, access list, creation date, tags and other
    /// attributes. `version` says which bytes it is to take the place of.
    public static func draft(_ data: Data, for stem: String, in folder: URL, like original: URL? = nil, version: String = "new") throws -> URL {
        var name = stem
        while name.utf8.count > 150 { name.removeLast() }
        let url = folder.appendingPathComponent(".\(name).\(getpid()).\(version).\(UInt32.random(in: 0 ... .max))\(ending)")
        let file = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard file >= 0 else { throw failure() }
        defer { close(file) }
        if let old = original.map({ open($0.path, O_RDONLY | O_CLOEXEC) }), old >= 0 {
            var info = stat()
            if fstat(old, &info) == 0 {
                fcopyfile(old, file, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
                fchmod(file, info.st_mode & 0o7777)
                var list = attrlist()
                list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
                list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
                fsetattrlist(file, &list, &info.st_birthtimespec, MemoryLayout<timespec>.size, 0)
            }
            close(old)
        }
        var written = 0
        while written < data.count {
            let count = data.withUnsafeBytes { Darwin.write(file, $0.baseAddress?.advanced(by: written), data.count - written) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                let error = failure()
                unlink(url.path)
                throw error
            }
            written += count
        }
        return url
    }

    /// Takes a draft away, also one that got an access list from its file that
    /// says it can't be deleted.
    public static func drop(_ draft: URL) {
        guard unlink(draft.path) != 0, errno != ENOENT, let none = acl_init(0) else { return }
        defer { acl_free(UnsafeMutableRawPointer(none)) }
        if acl_set_link_np(draft.path, ACL_TYPE_EXTENDED, none) == 0 { unlink(draft.path) }
    }

    /// Puts the draft in the file's place and the file in the draft's, in one
    /// step: whatever was there, however new, is in the draft's place then.
    /// Returns 0 or an error number, as `renamex_np` leaves it.
    @Sendable public static func swap(_ draft: URL, _ file: URL) -> Int32 {
        renamex_np(draft.path, file.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
    }

    /// Drafts in `folder` whose program is gone, with the stem of their file
    /// and the version they were to replace.
    public static func leftDrafts(in folder: URL) -> [(url: URL, stem: String, version: String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            guard name.hasPrefix("."), name.hasSuffix(ending) else { return nil }
            let parts = name.dropFirst().dropLast(ending.count).split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 4, let program = pid_t(parts[parts.count - 3]) else { return nil }
            let url = folder.appendingPathComponent(name)
            var info = stat(), process = proc_bsdinfo()
            guard lstat(url.path, &info) == 0 else { return nil }
            // The number may be another program's by now, started later.
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(program, PROC_PIDTBSDINFO, 0, &process, size) == size, process.pbi_start_tvsec <= info.st_ctimespec.tv_sec { return nil }
            return (url, parts.dropLast(3).joined(separator: "."), String(parts[parts.count - 2]))
        }
    }

    private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
