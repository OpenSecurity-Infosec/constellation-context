import ContextDomain
import ContextVault
import Foundation

extension CompanionNames {
    /// Knows from the index which notes of one folder are no companions, so
    /// that only those that changed since are opened. Without a usable index,
    /// or while it stays locked for 250 ms, each note is.
    public static func indexed(folder: URL, vaultRoot: URL, databaseURL: URL, registry: DocumentRegistry) async -> CompanionNames {
        guard let root = try? VaultFolder(url: vaultRoot, databaseURL: databaseURL).root(),
              let path = (try? folder.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath, path.hasPrefix(root.path + "/")
        else { return CompanionNames() }
        let reader = IndexReader(databaseURL: databaseURL, vaultRoot: vaultRoot, registry: registry, timeLimit: .seconds(1), busyTimeoutMs: 250)
        let stamps = (try? await reader.plainNotes(in: String(path.dropFirst(root.path.count + 1)))) ?? [:]
        await reader.close()
        return CompanionNames { file in
            guard file.deletingLastPathComponent().path == path, let stamp = stamps[file.lastPathComponent] else { return false }
            return FileStamp.of(file)?.text == stamp
        }
    }
}

extension IndexReader {
    /// Name and stamp of every file right in this folder that was read and is
    /// no companion.
    fileprivate func plainNotes(in folder: String) async throws -> [String: String] {
        try await call { call in try read(call) { db in
            // "0" comes right after "/".
            let rows = try db.query(
                "SELECT path, stamp FROM item WHERE path > ? AND path < ? AND companion = 0 AND hash <> ''",
                bindings: [.text(folder + "/"), .text(folder + "0")])
            var stamps: [String: String] = [:]
            for row in rows {
                guard let name = row.text(at: 0)?.dropFirst(folder.count + 1), !name.contains("/"), let stamp = row.text(at: 1) else { continue }
                stamps[String(name)] = stamp
            }
            return stamps
        } }
    }
}
