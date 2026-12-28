import ContextDomain
import ContextVault
import CryptoKit
import Foundation

/// What a drop makes, as one step: all of it or nothing, and undone whole.
/// Goes through `Workspace.apply` like every other change.
public enum DropCommand: Equatable, Sendable {
    /// A new note in `folder` for each row, with the photo beside them.
    /// Gives back `CommandResult.rows`.
    case addRows([DroppedRow], folder: String, photo: DroppedPhoto)
    /// Undoes that. Only while every one of the notes still says what it said
    /// when it was made; else nothing happens and it throws
    /// `WorkspaceError.changedSince`.
    case takeBack(DroppedRows)
}

public enum DroppedPhoto: Equatable, Sendable {
    /// It is in the vault and stays where it is.
    case inVault(path: String)
    /// From somewhere else: it is put beside the rows.
    case new(name: String, data: Data)
}

/// One row to be made from a photo.
public struct DroppedRow: Equatable, Sendable {
    public var name: String
    public var properties: [PropertyEntry]
    /// Where in the photo it was read.
    public var spot: PhotoSpot
    /// The words as they were read, when the name doesn't say all of them.
    public var words: String

    public init(name: String, properties: [PropertyEntry], spot: PhotoSpot, words: String = "") {
        (self.name, self.properties, self.spot, self.words) = (name, properties, spot, words)
    }
}

/// What was made, and what it takes to undo it.
public struct DroppedRows: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        /// Relative to the vault.
        public let path: String
        /// With the source of the row.
        public let properties: [PropertyEntry]
        let body: String
    }

    public let rows: [Row]
    /// Where the photo is, relative to the vault.
    public let photo: String
    /// SHA-256 of a photo that this drop put there. Nil for one that was there.
    let madePhoto: String?
}

extension Workspace {
    /// More than a photo of a list has, and few enough to look through.
    public static let mostDroppedRows = 50

    func applyDrop(_ command: DropCommand) throws -> CommandResult {
        switch command {
        case .addRows(let rows, let folder, let photo): .rows(try addRows(rows, folder: folder, photo: photo))
        case .takeBack(let made): try takeBack(made)
        }
    }

    private func addRows(_ rows: [DroppedRow], folder rawFolder: String, photo: DroppedPhoto) throws -> DroppedRows {
        guard !rows.isEmpty, rows.count <= Self.mostDroppedRows else { throw PropertyError.badValue }
        let folder = rawFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/")), place = try rowFolder(folder)
        // Nothing of Context's own goes in another program's vault (ADR-0002).
        let real = Self.resolvedPath(place) + "/"
        guard !linkedFolders.contains(where: { real.hasPrefix(Self.resolvedPath($0) + "/") }) else { throw PropertyError.badPlace }
        let (path, made) = try put(photo, in: place, folder: folder)
        let name = (path as NSString).deletingLastPathComponent == folder ? (path as NSString).lastPathComponent : path
        var done: [DroppedRows.Row] = []
        do {
            for row in rows {
                let source = PropertyEntry(key: PhotoSource.key, value: .text(PhotoSource(photo: name, spot: row.spot).text))
                // What is still a guess comes last: it goes when it is kept,
                // and an undo of that puts it back at the end.
                let given = row.properties.filter { $0.key.lowercased() != PhotoSource.key }, isGuess = { (entry: PropertyEntry) in entry.key.lowercased() == PhotoSource.guessedKey }
                let properties = given.filter { !isGuess($0) } + [source] + given.filter(isGuess)
                let body = row.words.isEmpty ? "" : row.words + "\n"
                guard case .row(let path) = try createRow(folder: folder, name: row.name, properties: properties, body: body) else { throw WorkspaceError.notWritable }
                done.append(.init(path: path, properties: properties, body: body))
            }
        } catch {
            _ = try? takeBack(DroppedRows(rows: done, photo: path, madePhoto: made))
            throw error
        }
        return DroppedRows(rows: done, photo: path, madePhoto: made)
    }

    /// The photo's path in the vault, and its hash when it was put there now.
    private func put(_ photo: DroppedPhoto, in place: URL, folder: String) throws -> (path: String, made: String?) {
        switch photo {
        case .inVault(let path):
            let url = vault.url(forRelativePath: path)
            guard PhotoSource(path + "#0,0,1,1") != nil, Self.isInsideVault(url, root: vault.root), FileManager.default.fileExists(atPath: url.path)
            else { throw WorkspaceError.noSuchDocument }
            return (path, nil)
        case .new(let name, let data):
            let ending = (name as NSString).pathExtension.lowercased()
            guard PhotoSource.endings.contains(ending), !data.isEmpty else { throw PropertyError.badValue }
            let plain = String((name as NSString).deletingPathExtension.map { "/\\:\0#^[]|,".contains($0) || $0.isNewline ? "-" : $0 })
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let stem = plain.isEmpty ? "Photo" : String(plain.prefix(100))
            func path(_ url: URL) -> String { folder.isEmpty ? url.lastPathComponent : folder + "/" + url.lastPathComponent }
            // The same photo dropped once more is not kept twice.
            let same = place.appendingPathComponent(stem + "." + ending)
            if let there = try? Data(contentsOf: same), there == data { return (path(same), nil) }
            do { return (path(try VaultFile.create(data, stem: stem, ext: ending, in: place)), Self.hash(data)) } catch { throw WorkspaceError.notWritable }
        }
    }

    private func takeBack(_ made: DroppedRows) throws -> CommandResult {
        // All of them are looked at before the first one goes.
        for row in made.rows { try checkRow(path: row.path, properties: row.properties, body: row.body) }
        for row in made.rows { _ = try takeBackRow(path: row.path, properties: row.properties, body: row.body) }
        if let hash = made.madePhoto {
            let url = vault.url(forRelativePath: made.photo)
            // One that was drawn on since is left there, and so is one that
            // the rows of a later drop were read in.
            if Self.isInsideVault(url, root: vault.root), !isNamedBeside(made.photo), let data = try? Data(contentsOf: url), Self.hash(data) == hash {
                let trash = vault.trash.appendingPathComponent((made.photo as NSString).deletingLastPathComponent, isDirectory: true)
                try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                _ = try? VaultFile.move(url, stem: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension, to: trash)
            }
        }
        return .none
    }

    /// A note in the photo's folder says that it came from it.
    private func isNamedBeside(_ photo: String) -> Bool {
        let url = vault.url(forRelativePath: photo), beside = try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        return (beside ?? []).contains { note in
            guard note.pathExtension.lowercased() == "md", let data = try? Data(contentsOf: note),
                  let source = MarkdownDocument(parsing: String(decoding: data, as: UTF8.self)).value(for: PhotoSource.key).flatMap(PhotoSource.init) else { return false }
            return source.photo == url.lastPathComponent || source.photo == photo
        }
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
