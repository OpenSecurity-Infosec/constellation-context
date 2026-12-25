import ContextVault
import Foundation

public enum BaseVaultCommand: Sendable {
    /// `base` is the file's text that the note was made from. Without it, a
    /// note whose file has a later date is refused.
    case write(VaultNote, base: String? = nil)
}

extension Workspace {
    public static let baseSourceID = "context.base"

    public var baseConnector: any VaultConnector {
        ObsidianConnector(id: Self.baseSourceID, displayName: "Base Vault", root: vault.root)
    }

    /// Paths and dates are checked as the connector does; the file is saved the
    /// way a pad's notes are.
    public func apply(_ command: BaseVaultCommand) async throws -> VaultNote {
        switch command {
        case .write(let note, let base):
            let connector = ObsidianConnector(id: Self.baseSourceID, displayName: "Base Vault", root: vault.root)
            let url = try connector.fileURL(for: note.ref.noteID)
            var known = base
            if known == nil {
                let now = try await connector.read(note.ref)
                if let readAt = note.modified, let date = now.modified, date > readAt.addingTimeInterval(0.001) { throw VaultError.conflict }
                known = now.document.text
            }
            do { try FileSave(vault: vault, url: url, swap: swap).save(note.document.text, base: known) } catch FileSave.Failure.missing {
                throw VaultError.notFound
            } catch FileSave.Failure.locked {
                throw WorkspaceError.notWritable
            }
            let written = try await connector.read(note.ref)
            for pad in pads { _ = store(for: pad).reloadFromDisk() }
            return written
        }
    }
}
