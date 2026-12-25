import ContextVault
import Darwin
import Foundation

/// The Markdown files of some folders with what tells whether they changed.
/// Asks for a folder's files and dates in one go: a call for each file takes
/// 70 ms for ten thousand, this a few.
struct FolderListing {
    /// By full path. Nil for one that isn't a plain file, such as a link.
    private(set) var stamps: [String: FileStamp?] = [:]
    /// Whether a save that never ended left something.
    private(set) var hasDrafts = false
    /// A folder that can't be read says nothing about its files.
    private var unread: Set<String> = []

    /// Tests force the slow listing. Not for production use.
    nonisolated(unsafe) static var forceOneByOne = false

    init(_ folders: [URL]) {
        for folder in folders {
            let path = folder.path
            if Self.forceOneByOne {
                if !listOneByOne(path) { unread.insert(path) }
            } else if !list(path), !listOneByOne(path) { unread.insert(path) }
        }
    }

    /// Whether the file isn't there under this very name. True for one that
    /// has its name in other capitals now; a listing can miss one that is
    /// being replaced, so the rest is to be looked at.
    func misses(_ path: String) -> Bool { stamps[path] == nil && !unread.contains((path as NSString).deletingLastPathComponent) }

    private mutating func found(_ name: String, in folder: String, _ isHidden: Bool, _ stamp: FileStamp?) {
        if name.hasPrefix(".") {
            if name.hasSuffix(VaultFile.ending) { hasDrafts = true }
        } else if !isHidden, name.utf8.count > 3, name.suffix(3).lowercased() == ".md" {
            stamps[folder + "/" + name] = .some(stamp)
        }
    }

    private mutating func listOneByOne(_ folder: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return false }
        for name in names {
            var isHidden = false
            let stamp = FileStamp(path: folder + "/" + name, isHidden: &isHidden)
            found(name, in: folder, isHidden, stamp)
        }
        return true
    }

    /// False when this disk can't; nothing was taken in then.
    private mutating func list(_ folder: String) -> Bool {
        let directory = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return false }
        defer { close(directory) }
        func bits(_ all: Int...) -> attrgroup_t { all.reduce(0) { $0 | attrgroup_t(truncatingIfNeeded: $1) } }
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        let common = bits(Int(ATTR_CMN_NAME), Int(ATTR_CMN_DEVID), Int(ATTR_CMN_OBJTYPE), Int(ATTR_CMN_MODTIME), Int(ATTR_CMN_CHGTIME), Int(ATTR_CMN_FLAGS), Int(ATTR_CMN_FILEID))
        let returned = attrgroup_t(bitPattern: Int32(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS))
        wanted.commonattr = common | returned
        wanted.fileattr = bits(Int(ATTR_FILE_DATALENGTH))
        var all: [(name: String, isHidden: Bool, stamp: FileStamp?)] = []
        let size = 256 * 1024
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        while true {
            let count = getattrlistbulk(directory, &wanted, buffer.baseAddress, size, 0)
            guard count >= 0 else { return false }
            if count == 0 { break }
            var start = 0
            for _ in 0..<count {
                let length = Int(buffer.loadUnaligned(fromByteOffset: start, as: UInt32.self))
                var at = start + 4
                func next<Value: BitwiseCopyable>(_: Value.Type) -> Value {
                    defer { at += MemoryLayout<Value>.size }
                    return buffer.loadUnaligned(fromByteOffset: at, as: Value.self)
                }
                let has = next(attribute_set_t.self)
                guard has.commonattr & common == common else { return false }
                let nameAt = at, name = next(attrreference_t.self)
                let device = next(dev_t.self), kind = next(fsobj_type_t.self)
                let written = next(timespec.self), changed = next(timespec.self), flags = next(UInt32.self), number = next(UInt64.self)
                let bytes = has.fileattr & wanted.fileattr != 0 ? next(off_t.self) : 0
                let text = UnsafeRawBufferPointer(rebasing: buffer[(nameAt + Int(name.attr_dataoffset))...].prefix(max(0, Int(name.attr_length) - 1)))
                let isFile = kind == fsobj_type_t(VREG.rawValue)
                all.append((
                    String(decoding: text, as: UTF8.self), flags & UInt32(UF_HIDDEN) != 0,
                    isFile ? FileStamp(FileIdentity(volume: device, number: number), size: bytes, written: written, changed: changed) : nil
                ))
                start += length
            }
        }
        stamps.reserveCapacity(stamps.count + all.count)
        for one in all { found(one.name, in: folder, one.isHidden, one.stamp) }
        return true
    }
}
