import AppKit
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault

/// Where the tables of one window's notes get their rows, and the one way
/// their cells are changed: `Workspace.apply(.property(…))`.
///
/// What comes from here is for the person's own page and is only ever drawn.
/// It has private notes in it, so it must not reach a model: nothing of it is
/// put in the note's text, which is all that the AI features read.
@MainActor
final class NoteTableSource {
    private static let connected = NSMapTable<OpenNotes, NoteTableSource>.weakToStrongObjects()

    /// Once the index is there, and again for another vault.
    static func connect(_ controller: ContextWindowController, _ index: AppIndex) {
        guard connected.object(forKey: controller.openNotes) == nil else { return }
        connected.setObject(NoteTableSource(notes: controller.openNotes, index: index) { [weak controller] path, isInLibrary in
            controller?.openRow(path, inLibrary: isInLibrary)
        }, forKey: controller.openNotes)
        NotificationCenter.default.post(name: AppIndex.changed, object: index)
    }

    static func of(_ notes: OpenNotes) -> NoteTableSource? { connected.object(forKey: notes) }

    private weak var notes: OpenNotes?
    let index: AppIndex
    /// Opens a note in the window the table is in, or in the Library.
    let open: (_ path: String, _ inLibrary: Bool) -> Void

    init(notes: OpenNotes, index: AppIndex, open: @escaping (String, Bool) -> Void) {
        (self.notes, self.index, self.open) = (notes, index, open)
    }

    /// The path of an open note in the vault. Nil for a note of another vault.
    func path(of id: LibraryItemID) -> String? {
        guard let notes, let url = notes.url(of: id) else { return nil }
        return notes.workspace().vault.relativePath(of: url)
    }

    // MARK: - Reading

    func rows(_ query: NoteRowQuery) async throws -> NoteRowsPage {
        guard let reader = index.reader else { throw IndexError.notBuilt }
        return try await reader.rows(query, includePrivate: true)
    }

    /// The notes that link to this one, by name. Not the clipboard's entries.
    func linksIn(to path: String) async -> [String] {
        guard let reader = index.reader else { return [] }
        let found = (try? await reader.linksIn(to: path, includePrivate: true)) ?? []
        return found.filter { $0 != path && !$0.hasPrefix("Clipboard/") && $0.lowercased().hasSuffix(".md") }
            .sorted { Self.linkName($0).localizedStandardCompare(Self.linkName($1)) == .orderedAscending }
    }

    /// A `.base` file by the name a note calls it, as Obsidian finds it: by its
    /// path, beside the note, or anywhere under that name.
    func base(_ target: String, from note: String) async -> (path: String, text: String)? {
        guard let root = notes?.workspace().vault.root else { return nil }
        return await Task.detached(priority: .userInitiated) { Self.find(target, from: note, in: root) }.value
    }

    nonisolated static func name(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// What a note is called in a list of links: a project's own note goes by
    /// the project, because all of those files have the same name.
    nonisolated static func linkName(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        return parts.count == 3 && parts[0] == "Projects" && parts[2] == "context.md" ? parts[1] : name(path)
    }

    nonisolated static func find(_ target: String, from note: String, in root: URL) -> (path: String, text: String)? {
        let target = target.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = target.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }), !target.contains("\0") else { return nil }
        let realRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        func read(_ path: String) -> (path: String, text: String)? {
            let url = root.appendingPathComponent(path)
            // Not through a link out of the vault, and not a huge file.
            guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(realRoot + "/"),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                  (values.fileSize ?? 0) <= 1_048_576, let data = try? Data(contentsOf: url) else { return nil }
            return (path, String(decoding: data, as: UTF8.self))
        }
        if let found = read(target) { return found }
        let folder = (note as NSString).deletingLastPathComponent
        if !folder.isEmpty, let found = read(folder + "/" + target) { return found }
        guard parts.count == 1, let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var best: String?
        for case let url as URL in all where url.lastPathComponent.compare(target, options: [.caseInsensitive]) == .orderedSame {
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(realRoot + "/") else { continue }
            let path = String(full.dropFirst(realRoot.count + 1))
            // The nearest to the top, as Obsidian has it.
            if best.map({ ($0.split(separator: "/").count, $0) > (path.split(separator: "/").count, path) }) ?? true { best = path }
        }
        return best.flatMap(read)
    }

    // MARK: - Changing

    /// A change that was made, and what takes it back. That throws
    /// `WorkspaceError.changedSince` when somebody changed it again.
    struct Change {
        /// When the file was written: rows read before that are out of date.
        var written: Date
        var path: String
        var takeBack: @MainActor () throws -> Void
    }

    /// Sets one cell. Nil when it said that already.
    func set(_ key: String, of path: String, to text: String) throws -> Change? {
        guard let notes else { throw WorkspaceError.noSuchNote }
        // What is typed in that note is in its file first, and pages that show
        // it follow after.
        notes.beforeChange()
        defer { notes.afterChange(asStep: false) }
        let workspace = notes.workspace(), url = workspace.vault.url(forRelativePath: path)
        let names = Self.names(key)
        let document = Self.document(url)
        let holdsList = document.flatMap { d in d.existingKey(matching: names).map(d.holdsList) } ?? (names.contains("tags"))
        let value: PropertyValue = holdsList
            ? .list(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.map { names.contains("tags") && $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty })
            : .text(text)
        guard case .changed(let path, let written, let before) = try workspace.apply(.property(.set(path: path, key: key, value: value))) else { return nil }
        let lines = Self.lines(of: written, in: url)
        return Change(written: Self.modified(url), path: path) { [weak notes] in
            guard let notes else { return }
            notes.beforeChange()
            defer { notes.afterChange(asStep: false) }
            // Only the value this change put there is taken back.
            guard Self.lines(of: written, in: url) == lines else { throw WorkspaceError.changedSince }
            try notes.workspace().apply(.property(.set(path: path, key: written, value: before)))
        }
    }

    /// Makes a note for a new row.
    func create(_ name: String, in folder: String, _ properties: [PropertyEntry]) throws -> Change {
        guard let notes else { throw WorkspaceError.noSuchNote }
        notes.beforeChange()
        defer { notes.afterChange(asStep: false) }
        let workspace = notes.workspace()
        guard case .row(let path) = try workspace.apply(.property(.create(folder: folder, name: name, properties: properties))) else { throw WorkspaceError.notWritable }
        return Change(written: Self.modified(workspace.vault.url(forRelativePath: path)), path: path) { [weak notes] in
            guard let notes else { return }
            notes.beforeChange()
            defer { notes.afterChange(asStep: false) }
            try notes.workspace().apply(.property(.takeBack(path: path, properties: properties)))
        }
    }

    private static func names(_ key: String) -> [String] {
        let plain = key.lowercased().hasPrefix("note.") ? String(key.dropFirst(5)) : key
        return ["tag", "tags", "file.tags"].contains(plain.lowercased()) ? ["tags", "tag"] : [plain]
    }

    private static func document(_ url: URL) -> MarkdownDocument? {
        (try? Data(contentsOf: url)).map { MarkdownDocument(parsing: String(decoding: $0, as: UTF8.self)) }
    }

    private static func lines(of key: String, in url: URL) -> [String]? {
        document(url).flatMap { d in d.existingKey(matching: [key]).flatMap(d.lines(for:)) }
    }

    private static func modified(_ url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date ?? Date()
    }
}

extension ContextWindowController {
    /// A row of a table, or a link below a note.
    func openRow(_ path: String, inLibrary: Bool) {
        flushNow()
        switch workspace.locate(relativePath: path) {
        case .note(let pad, let id) where inLibrary: library.show(selecting: .note(pad, id))
        case .note, .document: showNote(path: path)
        case nil: library.show(selecting: .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path)))
        }
    }
}
