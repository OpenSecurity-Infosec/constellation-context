import ContextDomain
import Foundation

/// Where a vault-relative path (`NotePath`) lands. A pad note opens in
/// the overlay; a project document opens in the Library.
public enum NoteLocation: Equatable, Sendable {
    case note(Pad, UUID)
    case document(project: String, fileName: String)
}

extension Workspace {
    /// Finds an existing note by its path inside the vault. Nil when the
    /// path is unsafe, leaves the vault once links are resolved, names
    /// nothing, or names Clipboard/trash — a link never opens those.
    /// A note marked private (D27) is still found: showing it happens on
    /// the person's own screen.
    public func locate(relativePath path: String) -> NoteLocation? {
        guard NotePath.isSafe(path) else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first, first != "Clipboard", first != ".trash" else { return nil }

        // Both sides resolved the same way (temp folders sit behind
        // /var -> /private/var), so a symlink inside the vault that
        // leads outside fails here whatever its name.
        let candidate = vault.url(forRelativePath: path)
        guard Self.isInsideVault(candidate, root: vault.root) else { return nil }

        switch first {
        case "Scratch" where parts.count == 2:
            return note(in: .scratch, candidate: candidate)
        case "Projects" where parts.count == 3 && parts[2] == "context.md":
            guard let project = actualName(parts[1], in: vault.projects) else { return nil }
            return note(in: .project(project), candidate: candidate)
        case "Projects" where parts.count == 4 && parts[2] == "docs":
            return document(project: parts[1], fileName: parts[3])
        default:
            return nil
        }
    }

    /// The live note in `pad` backing `candidate`, matched on resolved
    /// paths, so a file reached through an inside-the-vault link (or
    /// named in the other Unicode normalisation) still finds its note.
    private func note(in pad: Pad, candidate: URL) -> NoteLocation? {
        let store = store(for: pad)
        _ = store.reloadFromDisk()
        let wanted = Self.resolvedPath(candidate)
        let wantedPlain = Self.plainPath(candidate)
        return store.liveNotes.first { live in
            guard let file = store.fileURL(id: live.id) else { return false }
            return Self.resolvedPath(file) == wanted || Self.plainPath(file) == wantedPlain
        }.map { .note(pad, $0.id) }
    }

    private func document(project name: String, fileName: String) -> NoteLocation? {
        guard let actual = actualName(name, in: vault.projects) else { return nil }
        let wanted = fileName.precomposedStringWithCanonicalMapping
        guard let file = project(actual).documents().first(where: {
            $0.lastPathComponent.precomposedStringWithCanonicalMapping == wanted
        }), Self.isInsideVault(file, root: vault.root) else { return nil }
        return .document(project: actual, fileName: file.lastPathComponent)
    }

    /// The on-disk spelling of a folder name in `folder`, matched in
    /// NFC, so `Projects/café (NFD)` finds the project the disk holds.
    private func actualName(_ name: String, in folder: URL) -> String? {
        let wanted = name.precomposedStringWithCanonicalMapping
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return items.first {
            $0.lastPathComponent.precomposedStringWithCanonicalMapping == wanted
                && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }?.lastPathComponent
    }

    /// True when `url`, links resolved, sits under `root`, links resolved.
    static func isInsideVault(_ url: URL, root: URL) -> Bool {
        let resolvedRoot = resolvedPath(root)
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        return resolvedPath(url).hasPrefix(prefix)
    }

    /// Standardised path with symlinks resolved, in NFC.
    static func resolvedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
            .path.precomposedStringWithCanonicalMapping
    }

    /// Standardised path as named (no link resolution), in NFC.
    static func plainPath(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }
}
