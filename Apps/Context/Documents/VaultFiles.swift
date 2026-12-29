import ContextDocuments
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Darwin
import Foundation

/// A file of the base vault that is not a note, as the Library lists it.
struct VaultFileItem: Equatable, Sendable {
    /// Relative to the vault.
    let path: String
    let kind: DocumentKind
    let modified: Date
    let size: Int64
    let name: String
    let folder: String
    /// The name without characters that would show it as something else, and
    /// for a board without its ending: the sign beside it says that. Two
    /// boards of a folder that would show the same keep theirs.
    private(set) var shownName: String

    /// Made off the main thread, because there can be many.
    init(path: String, kind: DocumentKind, modified: Date, size: Int64) {
        (self.path, self.kind, self.modified, self.size) = (path, kind, modified, size)
        name = (path as NSString).lastPathComponent
        folder = (path as NSString).deletingLastPathComponent
        shownName = Self.shown(name, kind)
    }

    static func shown(_ name: String, _ kind: DocumentKind) -> String {
        TableNames.shown(kind == .board ? FileNames.shown(name) : name)
    }

    /// Whole names for the boards nobody could tell apart.
    static func tellApart(_ files: inout [VaultFileItem]) {
        var seen: [String: [Int]] = [:]
        for (at, file) in files.enumerated() where file.kind == .board { seen[file.folder + "/" + file.shownName, default: []].append(at) }
        for same in seen.values where same.count > 1 {
            for at in same { files[at].shownName = TableNames.shown(files[at].name) }
        }
    }

    static func kindName(_ kind: DocumentKind) -> String {
        switch kind {
        case .note: "Note"
        case .text: "Text"
        case .code: "Code"
        case .image: "Image"
        case .pdf: "PDF"
        case .word: "Word file"
        case .table: "Table"
        case .board: "Board"
        case .other: "File"
        }
    }

    /// The same signs as in the finder.
    static func sign(_ kind: DocumentKind) -> String {
        switch kind {
        case .note: "note.text"
        case .text: "doc.plaintext"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .word: "doc.text"
        case .table: "tablecells"
        case .board: "scribble"
        case .other: "doc"
        }
    }

    /// "9:40 AM", "Yesterday", "Tuesday", "Mar 4", "Mar 4, 2025"
    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return date.formatted(date: .omitted, time: .shortened) }
        if days == 1 { return "Yesterday" }
        if days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return date.formatted(.dateTime.month(.abbreviated).day()) }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

struct VaultListing: Equatable, Sendable {
    /// Newest first.
    var files: [VaultFileItem] = []
    /// `.md` files that are no notes: companions, boards, and other things
    /// under a wrong name.
    var notNotes: Set<String> = []

    func file(_ path: String) -> VaultFileItem? { files.first { $0.path == path } }
}

/// Context's own live databases. When a program closes any handle of a file,
/// macOS drops the locks SQLite holds on it in the same program, so Context
/// may not even look inside these, whatever folder the person chose as vault.
struct OwnDatabases: Sendable {
    var files: [URL]

    static let standard = OwnDatabases(files: {
        let index = IndexStore.defaultDatabaseURL()
        return [index, index.deletingLastPathComponent().appendingPathComponent("usage.sqlite")]
    }())

    private var all: [URL] {
        files.flatMap { file in ["", "-wal", "-shm", "-journal"].map { URL(fileURLWithPath: file.path + $0) } }
    }

    /// The disk is asked only about a file that has the name of one of them,
    /// or more than one name.
    func contain(_ name: String, _ info: stat) -> Bool {
        guard info.st_nlink > 1 || all.contains(where: { $0.lastPathComponent.lowercased() == name.lowercased() }) else { return false }
        return all.contains { url in
            var own = stat()
            return stat(url.path, &own) == 0 && own.st_ino == info.st_ino && own.st_dev == info.st_dev
        }
    }
}

/// Lists the vault's files on a thread of its own. What it knows of a file is
/// used again until the file changes, so only the first look opens them all.
actor VaultFileLister {
    private let queue = DispatchSerialQueue(label: "context.library.files", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private enum Found { case note, companion, file(DocumentKind) }
    private struct Known {
        let stamp: [Int]
        let found: Found
    }

    private let own: OwnDatabases
    private var root = ""
    private var known: [String: Known] = [:]
    /// For tests: how many files were opened.
    private(set) var opened = 0

    init(own: OwnDatabases) { self.own = own }

    /// Nil when the vault can't be listed, which is not the same as empty.
    /// Links are not followed. A folder that is one thing to the person, such
    /// as an app, is not looked into.
    func list(_ vault: URL) throws -> VaultListing? {
        if root != vault.path { (root, known) = (vault.path, [:]) }
        var next: [String: Known] = [:]
        var listing = VaultListing()
        var folders = [""]
        while let folder = folders.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root + "/" + folder) else {
                if folder.isEmpty { return nil }
                continue
            }
            let there = Set(names)
            for name in names where !name.hasPrefix(".") {
                try Task.checkCancellation()
                let path = folder.isEmpty ? name : folder + "/" + name
                let url = URL(fileURLWithPath: root + "/" + path)
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    let isPackage = name.contains(".") && (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                    if !isPackage { folders.append(path) }
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFREG, !Self.isPart(name, of: there), !Self.isManifest(path),
                      !own.contain(name, info) else { continue }
                let stamp = [Int(info.st_ino), Int(info.st_size), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec,
                             info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
                let entry = known[path].flatMap { $0.stamp == stamp ? $0 : nil } ?? Known(stamp: stamp, found: look(at: url, info))
                next[path] = entry
                switch entry.found {
                case .note: continue
                // One that lost its file is shown, or nobody could find it.
                case .companion: if there.contains(String(name.dropLast(3))) { listing.notNotes.insert(path) }
                case .file(let kind):
                    if url.pathExtension.lowercased() == "md" { listing.notNotes.insert(path) }
                    let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
                    listing.files.append(VaultFileItem(
                        path: path, kind: kind, modified: Date(timeIntervalSince1970: modified), size: Int64(info.st_size)))
                }
            }
        }
        known = next
        VaultFileItem.tellApart(&listing.files)
        listing.files.sort { $0.modified == $1.modified ? $0.path < $1.path : $0.modified > $1.modified }
        return listing
    }

    /// What SQLite keeps beside a database is part of it.
    private static func isPart(_ name: String, of folder: Set<String>) -> Bool {
        ["-wal", "-shm", "-journal"].contains { name.hasSuffix($0) && folder.contains(String(name.dropLast($0.count))) }
    }

    /// Context's own note of what is attached to a project.
    private static func isManifest(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count == 3 && parts[0] == "Projects" && parts[2] == "project.json"
    }

    private func look(at url: URL, _ info: stat) -> Found {
        let isMarkdown = url.pathExtension.lowercased() == "md"
        // In iCloud only. Reading its first bytes would fetch all of it.
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return isMarkdown ? .note : .file(.other) }
        opened += 1
        return autoreleasepool {
            guard let kind = try? DocumentRecognizer.recognize(url).kind else { return isMarkdown ? .note : .file(.other) }
            guard isMarkdown, kind == .note else { return .file(kind) }
            return Self.isCompanion(url) ? .companion : .note
        }
    }

    private static let mostHead = 256 * 1024

    private static func isCompanion(_ url: URL) -> Bool {
        let file = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        var head = [UInt8](repeating: 0, count: mostHead)
        let count = read(file, &head, mostHead)
        guard count > 0 else { return false }
        // Both keys have a low line, and most notes have none, so nearly
        // every note is settled without being taken apart.
        guard head.withUnsafeBytes({ memchr($0.baseAddress, Int32(UInt8(ascii: "_")), count) }) != nil else { return false }
        return Companion.isCompanion(String(decoding: head[..<count], as: UTF8.self))
    }
}
