import CryptoKit
import Darwin
import Foundation

/// The one rule for what a file's companion says about AIs (ADR-0003).
/// Everything that hands a file of the base vault to an AI asks here. What the
/// file says about itself and where it is comes from `HiddenFromAIs`, and the
/// caller asks that first. A companion that `HiddenFromAIs` hides, hides its
/// file.
public struct CompanionRule: Sendable {
    public enum Verdict: Equatable, Sendable {
        /// There is no companion, or it leaves nothing out.
        case whole
        /// Everything but these passages.
        case parts(leaveOut: [String], sourceHash: String)
        /// There are marks, but not for the file as it is now.
        case unclear
        /// A companion is hidden from AIs, damaged or can't be read, or one
        /// that may belong to this file couldn't be checked. Or nobody knows
        /// what the person hid.
        case hidden
    }

    public let vault: BaseVault
    /// See `CompanionStore.companionNames`.
    public var companionNames: (@Sendable (URL) -> [String]?)?

    public init(vault: BaseVault, companionNames: (@Sendable (URL) -> [String]?)? = nil) {
        self.vault = vault
        self.companionNames = companionNames
    }

    private static let largestCompanion = 5 * 1_048_576

    /// `hash` is the SHA-256 of the file's bytes, as lowercase hex.
    public func verdict(for file: URL, hash: String) -> Verdict {
        guard let hidden = try? vault.hiddenFromAIs(), noneIsPrivate(for: file, hidden) else { return .hidden }
        func isPublic(_ companion: Companion) -> Bool { !hidden.hides(data: Data(companion.document.text.utf8)) }
        var found: [Companion] = []
        for store in stores(for: file) {
            // A companion that can't be read may say "private".
            guard let lookup = try? store.find(for: file, fileHash: hash) else { return .hidden }
            switch lookup {
            case .none, .nameTaken: break
            case .found(let companion):
                guard isPublic(companion) else { return .hidden }
                found.append(companion)
            case .movedFrom(let companions):
                // They are in the folder where this file's own would be.
                guard let place = try? store.location(for: file), !hidden.hides(at: place.deletingLastPathComponent()) else { return .hidden }
                return companions.allSatisfy(isPublic) ? .unclear : .hidden
            // One of the notes that couldn't be checked may say "private".
            case .notFullyChecked: return .hidden
            }
        }
        let marked = found.filter { !$0.leaveOut.isEmpty }
        guard !marked.isEmpty else { return .whole }
        guard marked.allSatisfy({ $0.sourceHash == hash }) else { return .unclear }
        return .parts(leaveOut: marked.flatMap(\.leaveOut), sourceHash: hash)
    }

    public func verdict(for file: URL, bytes: Data) -> Verdict {
        verdict(for: file, hash: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }

    /// What the person wrote about the file, for an AI that gets the file
    /// (D46). Ask only after `verdict` said that something of the file may go
    /// out: a note that holds the file back is never handed over. Nil when
    /// there is none, and when the file's companion can't be read.
    public func note(for file: URL, hash: String) -> String? {
        guard let hidden = try? vault.hiddenFromAIs() else { return nil }
        let notes = stores(for: file).compactMap { store -> String? in
            guard case .found(let companion)? = try? store.find(for: file, fileHash: hash),
                  !hidden.hides(data: Data(companion.document.text.utf8)) else { return nil }
            return companion.note.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }

    /// Reads only the notes that have the companion's name. Any such note
    /// counts, even one the person wrote by hand with nothing in it but
    /// "private". Cheap, so ask before reading a large file.
    public func noneIsPrivate(for file: URL) -> Bool {
        guard let hidden = try? vault.hiddenFromAIs() else { return false }
        return noneIsPrivate(for: file, hidden)
    }

    private func noneIsPrivate(for file: URL, _ hidden: HiddenFromAIs) -> Bool {
        guard let places = places(for: file) else { return false }
        return places.allSatisfy { place in
            var info = stat()
            guard lstat(place.path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: return true
            case S_IFREG:
                guard info.st_size <= Self.largestCompanion, let data = try? Data(contentsOf: place) else { return false }
                return !hidden.hides(place, data)
            default: return false
            }
        }
    }

    /// For a file nobody hashed. False when that can't be told from a few
    /// small reads.
    public func isKnownPublic(_ file: URL) -> Bool {
        guard noneIsPrivate(for: file), let places = places(for: file) else { return false }
        // Its own companion must be sound. No file has this hash.
        for store in stores(for: file) {
            switch try? store.find(for: file, fileHash: String(repeating: "0", count: 64)) {
            case .none?, .nameTaken?, .found?: break
            case .movedFrom?, .notFullyChecked?, nil: return false
            }
        }
        // Without a hash, a companion left over from another name could be
        // this file's.
        return Set(places.map { $0.deletingLastPathComponent() }).allSatisfy { folder in
            holdsNoStrayCompanion(folder, home: file.deletingLastPathComponent())
        }
    }

    /// Whether a companion beside the file leaves parts out. Their hash
    /// says whether the marks are for this version, so a caller that
    /// cannot hash must not treat the file as known public on sight.
    public func hasLeaveOutMarks(for file: URL) -> Bool {
        for store in stores(for: file) {
            if case .found(let companion)? = try? store.find(for: file, fileHash: String(repeating: "0", count: 64)),
               !companion.leaveOut.isEmpty { return true }
        }
        return false
    }

    private func holdsNoStrayCompanion(_ folder: URL, home: URL) -> Bool {
        let names: [String]
        do {
            names = try companionNames?(folder) ?? FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch CocoaError.fileReadNoSuchFile { return true } catch { return false }
        let strays = names.filter {
            $0.lowercased().hasSuffix(".md") && !FileManager.default.fileExists(atPath: home.appendingPathComponent(String($0.dropLast(3))).path)
        }
        guard strays.count <= 2_000 else { return false }
        return strays.allSatisfy { name in
            guard let handle = try? FileHandle(forReadingFrom: folder.appendingPathComponent(name)) else { return false }
            defer { try? handle.close() }
            guard let head = try? CompanionStore.head(of: handle) else { return false }
            return !Companion.isCompanion(String(decoding: head, as: UTF8.self))
        }
    }

    /// A companion sits beside its file, or under `Companions` when the
    /// folder belongs to a linked vault. Not everyone who asks knows which
    /// folders are linked, so look in both places.
    private func stores(for file: URL) -> [CompanionStore] {
        [[], [file.deletingLastPathComponent()]].map {
            var store = CompanionStore(base: vault, linkedFolders: $0)
            store.companionNames = companionNames
            return store
        }
    }

    /// Every location whose unsaved edits can change the file's visibility.
    public func places(for file: URL) -> [URL]? {
        try? stores(for: file).map { try $0.location(for: file) }
    }
}

/// The notes in a folder that could be companions, looked for once and then
/// remembered. Make a new one for each piece of work: it never looks again.
public final class CompanionNames: @unchecked Sendable {
    let isPlainNote: @Sendable (URL) -> Bool
    private let lock = NSLock()
    private var known: [String: [String]] = [:]

    /// - Parameter isPlainNote: true for a note known not to be a companion,
    ///   which then isn't opened.
    public init(isPlainNote: @escaping @Sendable (URL) -> Bool = { _ in false }) { self.isPlainNote = isPlainNote }

    /// For `CompanionStore.companionNames`. Nil when the folder can't be listed.
    public func names(in folder: URL) -> [String]? {
        lock.withLock {
            if let names = known[folder.path] { return names }
            guard let all = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
            let names = all.filter { name in
                guard name.lowercased().hasSuffix(".md") else { return false }
                let file = folder.appendingPathComponent(name)
                guard !isPlainNote(file) else { return false }
                // One that can't be read could be anything.
                guard let handle = try? FileHandle(forReadingFrom: file) else { return true }
                defer { try? handle.close() }
                guard let head = try? CompanionStore.head(of: handle) else { return true }
                let text = String(decoding: head, as: UTF8.self).lowercased()
                return text.contains("source_hash") || text.contains("leave_out")
            }
            known[folder.path] = names
            return names
        }
    }
}
