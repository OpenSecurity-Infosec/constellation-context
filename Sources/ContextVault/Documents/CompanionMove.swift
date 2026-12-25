import Darwin
import Foundation

/// Takes a file's companion along when the file gets another name or place
/// inside Context. Call `begin`, move the file, then `finish`; or `cancel`
/// when the file couldn't be moved.
///
/// At every moment in between the file has its marks: the new note is there
/// before the file, and the old one goes after it.
public struct CompanionMove {
    private struct Part {
        let old: URL, new: URL
        var data: Data
    }

    private let store: CompanionStore
    private let names: (old: String, new: String)
    private var parts: [Part] = []

    /// From one visible place in the vault to another.
    public init(of file: URL, to new: URL, in store: CompanionStore) throws {
        (self.store, names) = (store, (file.lastPathComponent, new.lastPathComponent))
        // Beside the file, and where it would be if the folder was once a
        // linked vault. `CompanionRule` looks in both places too.
        for linked in [false, true] {
            func place(_ url: URL) throws -> URL {
                try CompanionStore(base: store.base, linkedFolders: linked ? [url.deletingLastPathComponent()] : []).location(for: url)
            }
            try add(place(file), place(new))
        }
    }

    /// Into the vault's trash.
    public init(of file: URL, toTrash trashed: URL, in store: CompanionStore) throws {
        (self.store, names) = (store, (file.lastPathComponent, trashed.lastPathComponent))
        guard let place = Self.trashPlace(of: trashed, in: store.base) else { throw CompanionError.notAllowed }
        try add(CompanionStore(base: store.base, linkedFolders: []).location(for: file), place)
    }

    /// And back.
    public init(of trashed: URL, fromTrashTo file: URL, in store: CompanionStore) throws {
        (self.store, names) = (store, (trashed.lastPathComponent, file.lastPathComponent))
        guard let place = Self.trashPlace(of: trashed, in: store.base) else { throw CompanionError.notAllowed }
        try add(place, CompanionStore(base: store.base, linkedFolders: []).location(for: file))
    }

    /// `.trash/Companions/…`: the pads list what is in their trash folders,
    /// and a companion is not a note.
    static func trashPlace(of trashed: URL, in vault: BaseVault) -> URL? {
        guard let path = vault.relativePath(of: trashed), path.hasPrefix(".trash/") else { return nil }
        return vault.trash.appendingPathComponent("Companions/" + path.dropFirst(".trash/".count) + ".md")
    }

    private mutating func add(_ old: URL, _ new: URL) throws {
        guard old != new else { return }
        var info = stat()
        guard lstat(old.path, &info) == 0 else {
            guard errno == ENOENT || errno == ENOTDIR else { throw CompanionError.unreadable }
            return
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return
        case S_IFREG: break
        // It keeps the file from AIs, and a link can't be taken along safely.
        default: throw CompanionError.damaged
        }
        guard info.st_size <= CompanionStore.largestCompanion, let data = try? Data(contentsOf: old) else { throw CompanionError.unreadable }
        guard belongs(data) else { return }
        parts.append(Part(old: old, new: new, data: data))
    }

    /// A damaged one goes along as it is, and so does any note with the name
    /// that says "private": both keep the file from AIs.
    private func belongs(_ data: Data) -> Bool {
        guard let text = String(validating: data, as: UTF8.self) else { return true }
        return Companion.isCompanion(text) || NotePrivacy.isPrivate(data: data)
    }

    /// The same note with the file's new name in it.
    private func renamed(_ data: Data, _ url: URL) -> Data {
        guard let text = String(validating: data, as: UTF8.self), let companion = try? Companion(url: url, text: text),
              companion.isFor(names.old) else { return data }
        var document = companion.document
        document.setValue(names.new, for: "source")
        return Data(document.text.utf8)
    }

    /// Only the case of letters differs, so the disk may see one file.
    private func isSamePlace(_ part: Part) -> Bool { part.old.path.lowercased() == part.new.path.lowercased() }

    public func begin() throws {
        var made: [Part] = []
        do {
            for part in parts where !isSamePlace(part) {
                try create(renamed(part.data, part.old), at: part.new)
                made.append(part)
            }
        } catch {
            undo(made)
            throw error
        }
    }

    public func cancel() { undo(parts.filter { !isSamePlace($0) }) }

    private func undo(_ parts: [Part]) {
        for part in parts { try? store.remove(renamed(part.data, part.old), at: part.new) }
    }

    /// Another program may have changed the old note meanwhile. Its version
    /// is the one that counts.
    public func finish() {
        for part in parts {
            if isSamePlace(part) {
                guard rename(part.old.path, part.new.path) == 0 else { continue }
                try? store.replace(part.data, with: renamed(part.data, part.old), at: part.new)
                continue
            }
            var data = part.data
            for _ in 0..<5 {
                if (try? store.remove(data, at: part.old)) != nil { break }
                guard let now = CompanionStore.data(at: part.old) else { break }
                if (try? store.replace(renamed(data, part.old), with: renamed(now, part.old), at: part.new)) == nil { break }
                data = now
            }
        }
    }

    private func create(_ data: Data, at url: URL) throws {
        if store.base.relativePath(of: url)?.hasPrefix(".trash/") == true {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try VaultFile.create(data, at: url)
            } catch let error as POSIXError where error.code == .EEXIST {
                throw CompanionError.nameTaken
            } catch { throw CompanionError.notSaved }
        } else { try store.create(data, at: url) }
    }

    // MARK: - The trash

    /// The file is deleted for good, and its marks with it.
    public static func forget(_ trashed: URL, in vault: BaseVault) {
        if let place = trashPlace(of: trashed, in: vault) { unlink(place.path) }
    }

    /// Marks of files that left the trash another way. They stay as long as a
    /// note does there.
    public static func tidyTrash(of vault: BaseVault, now: Date = Date()) {
        let root = vault.trash.appendingPathComponent("Companions", isDirectory: true)
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in all where url.pathExtension == "md" {
            guard let path = vault.relativePath(of: url)?.dropFirst(".trash/Companions/".count).dropLast(3) else { continue }
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  now.timeIntervalSince1970 - Double(info.st_ctimespec.tv_sec) > 30 * 24 * 3600,
                  lstat(vault.trash.appendingPathComponent(String(path)).path, &info) != 0, errno == ENOENT else { continue }
            unlink(url.path)
        }
    }
}
