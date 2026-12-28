import ContextVault
import Foundation

/// Copies on disk: `.context/copies/<id>.json` in the base vault. Hidden like
/// the turn records beside them: no list shows them, the index leaves them out
/// and no tool of an AI reads there. Unlike the indexes in `.context/` they
/// can't be made again from the notes.
struct CopyFiles {
    let folder: URL

    init(vault: BaseVault) { folder = vault.state.appendingPathComponent("copies", isDirectory: true) }

    /// The newest first. One that is damaged is left out and left where it is.
    func all() -> [NoteCopy] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { $0.pathExtension == "json" }
            .compactMap { load($0.deletingPathExtension().lastPathComponent) }
            .sorted { ($0.made, $0.id) > ($1.made, $1.id) }
    }

    /// The names of the files, and what tells that one was written again.
    func version() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.map { "\($0.lastPathComponent) \(FileStamp(of: $0).map { "\($0.identity.number) \($0.date.timeIntervalSince1970) \($0.size)" } ?? "")" }.sorted()
    }

    /// The file can be edited by anything that can reach the vault, so nothing
    /// in it is believed: its paths are checked, and the hashes.
    func load(_ id: String) -> NoteCopy? {
        guard TurnFiles.isValid(id: id), let data = try? Data(contentsOf: url(id)),
              let copy = try? JSONDecoder.iso.decode(NoteCopy.self, from: data), copy.id == id, Self.isSound(copy) else { return nil }
        return copy
    }

    func save(_ copy: NoteCopy) throws(CopyError) {
        guard Self.isSound(copy) else { throw .couldNotSave }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder.iso.encode(copy).write(to: url(copy.id), options: .atomic)
        } catch {
            throw .couldNotSave
        }
    }

    func remove(_ id: String) throws(CopyError) {
        guard TurnFiles.isValid(id: id) else { throw .noSuchCopy }
        do { try FileManager.default.removeItem(at: url(id)) } catch CocoaError.fileNoSuchFile { throw .noSuchCopy } catch { throw .couldNotSave }
    }

    private static func isSound(_ copy: NoteCopy) -> Bool {
        TurnFiles.isValid(id: copy.id) && !copy.files.isEmpty && Set(copy.files.map(\.path)).count == copy.files.count
            && copy.files.allSatisfy { Workspace.isNotePath($0.path) && $0.isWhole }
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }
}
