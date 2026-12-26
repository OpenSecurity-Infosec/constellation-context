import ContextVault
import CryptoKit
import Foundation

/// Saving a whiteboard of the base vault. A board is saved whole, because its
/// parts can't be joined line by line as a note's can: whoever has the board
/// open joins it with what another program saved, and tries again.
public enum BoardCommand: Sendable {
    /// Replaces the board at `path`, if it still is `version`. Otherwise it
    /// throws `WorkspaceError.changedSince`, and nothing is lost.
    case write(path: String, data: Data, version: String)
    /// Makes a new file beside the board at `path`, never over another one.
    case writeCopy(path: String, data: Data)
}

/// A board's file as it was read or written.
public struct SavedBoard: Equatable, Sendable {
    /// Relative to the vault.
    public let path: String
    public let version: String
    /// The file that was put there. It is known before anybody else can move
    /// it, so a rename right after the save can still be followed.
    public let identity: FileIdentity?

    public init(path: String, version: String, identity: FileIdentity? = nil) {
        (self.path, self.version, self.identity) = (path, version, identity)
    }
}

extension Workspace {
    /// The bytes of a file, as `BoardCommand` compares them.
    public static func boardVersion(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Call it off the main thread.
    @discardableResult
    public func apply(_ command: BoardCommand) throws -> SavedBoard {
        switch command {
        case .write(let path, let data, let version):
            let url = try boardURL(path)
            guard let target = FileSave.target(of: url, in: vault) else { throw WorkspaceError.notWritable }
            takeUpDrafts(ofBoard: target)
            let old = try boardBytes(at: target)
            guard !FileManager.default.isReadOnlyFile(at: target) else { throw WorkspaceError.notWritable }
            guard Self.boardVersion(old) == version else { throw WorkspaceError.changedSince }
            var identity = FileIdentity(of: target)
            let swap = swap
            if old != data, !FileSave.replace(old, with: data, at: target, hidden: vault.hiddenList.tags(), swap: { draft, file in
                identity = FileIdentity(of: draft)
                return swap(draft, file)
            }) {
                // Another program was there in the same moment, or the disk
                // refused. Which one, the file says.
                guard Self.boardVersion(try boardBytes(at: target)) == version else { throw WorkspaceError.changedSince }
                throw CocoaError(.fileWriteUnknown)
            }
            return SavedBoard(path: path, version: Self.boardVersion(data), identity: identity)
        case .writeCopy(let path, let data):
            let url = try boardURL(path)
            let (stem, ending) = Self.boardName(url.lastPathComponent)
            let copy = try VaultFile.create(data, stem: stem + " (copy)", ext: ending, in: url.deletingLastPathComponent())
            let folder = (path as NSString).deletingLastPathComponent
            return SavedBoard(
                path: folder.isEmpty ? copy.lastPathComponent : folder + "/" + copy.lastPathComponent, version: Self.boardVersion(data),
                identity: FileIdentity(of: copy))
        }
    }

    /// Obsidian's boards have two endings.
    private static func boardName(_ name: String) -> (stem: String, ending: String) {
        let whole = ".excalidraw.md"
        if name.lowercased().hasSuffix(whole), name.count > whole.count {
            return (String(name.dropLast(whole.count)), String(name.suffix(whole.count - 1)))
        }
        let ending = (name as NSString).pathExtension
        // A file with no ending (a Makefile, a script) keeps none.
        return ((name as NSString).deletingPathExtension, ending)
    }

    /// Only places a person sees, and only in the vault.
    private func boardURL(_ path: String) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { throw WorkspaceError.noSuchDocument }
        let url = vault.url(forRelativePath: path)
        guard Self.isInsideVault(url, root: vault.root) else { throw WorkspaceError.noSuchDocument }
        return url
    }

    private func boardBytes(at url: URL) throws -> Data {
        do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { throw WorkspaceError.noSuchDocument }
    }

    /// What a program that crashed while saving this board left: the version
    /// that had been replaced goes, any other becomes a copy beside it.
    private func takeUpDrafts(ofBoard target: URL) {
        let folder = target.deletingLastPathComponent(), stem = target.deletingPathExtension().lastPathComponent
        for draft in VaultFile.leftDrafts(in: folder) where draft.stem == stem {
            guard let data = try? Data(contentsOf: draft.url) else { continue }
            let name = Self.boardName(target.lastPathComponent)
            if draft.version == NoteStore.version(data) || data == (try? Data(contentsOf: target))
                || (try? VaultFile.create(data, stem: name.stem + " (conflict)", ext: name.ending, in: folder)) != nil {
                unlink(draft.url.path)
            }
        }
    }
}
