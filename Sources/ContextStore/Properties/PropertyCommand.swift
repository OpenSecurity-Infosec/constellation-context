import ContextDomain
import ContextVault
import Foundation

/// What a property of a note becomes.
public enum PropertyValue: Equatable, Sendable {
    /// `true` or `false` stays a checkbox where the file has a checkbox, and is
    /// a word in quotes anywhere else.
    case text(String)
    case list([String])
    /// The key goes, with its lines.
    case remove
    /// The key's own lines, as a file had them. Only an undo has these
    /// (`CommandResult.changed`), where `text` or `list` would not put back the
    /// same bytes: a checkbox, `null`, other quotes, a list on one line. With
    /// the line it was on, for a key that went from above others.
    case asWritten([String], at: Int? = nil)
}

/// Changing one property in one note's front matter: the edit behind a cell of
/// a table of notes. Goes through `Workspace.apply` like every other change.
public enum PropertyCommand: Equatable, Sendable {
    /// `path` is relative to the vault, as the index gives it.
    case set(path: String, key: String, value: PropertyValue)
    /// A new row: a note `name.md` (or `name 2.md`…) in `folder`, with these
    /// properties and an empty body. Gives back `CommandResult.row`.
    case create(folder: String, name: String, properties: [PropertyEntry])
    /// Undoes `create`: the new row goes to the vault's trash. Only while the
    /// note says what `create` wrote and nothing more; else nothing happens and
    /// it throws `WorkspaceError.changedSince`.
    case takeBack(path: String, properties: [PropertyEntry])
}

/// One property of a new row, in the order given.
public struct PropertyEntry: Equatable, Sendable {
    public var key: String
    public var value: PropertyValue

    public init(key: String, value: PropertyValue) { (self.key, self.value) = (key, value) }
}

/// Why a property could not be set. Carries no text of the note.
public enum PropertyError: Error, Equatable, Sendable {
    /// Not a name that is safe as a front matter key.
    case badKey
    /// A value with a line break, or a very large one.
    case badValue
    /// Not a folder of the vault, or not a name that is safe for a file.
    case badPlace
}

extension Workspace {
    /// The most a property value may hold.
    public static let longestPropertyValue = 10_000

    /// Sets one property and changes nothing else: the file's other keys,
    /// comments, links, embeds and body stay byte for byte. A note open in a pad
    /// is changed through its pad, so typing that has not reached the disk is
    /// joined in. Any other note is changed on disk, joined with whatever
    /// another program saved in the meantime (it throws `changedSince` where
    /// the same words were changed on both sides, and then nothing changes).
    func applyProperty(_ command: PropertyCommand) throws -> CommandResult {
        if case .create(let folder, let name, let properties) = command { return try createRow(folder: folder, name: name, properties: properties) }
        if case .takeBack(let path, let properties) = command { return try takeBackRow(path: path, properties: properties) }
        guard case .set(let path, let rawKey, let value) = command else { return .none }
        let (names, fresh) = Self.columnNames(rawKey)
        guard Self.isPropertyKey(fresh) else { throw PropertyError.badKey }
        switch value {
        case .text(let text): guard Self.isPropertyValue(text) else { throw PropertyError.badValue }
        case .list(let items): guard items.allSatisfy(Self.isPropertyValue) else { throw PropertyError.badValue }
        case .remove: break
        case .asWritten(let lines, _):
            // Lines of one key and no other, or they could add a key.
            var trial = MarkdownDocument(body: "")
            guard trial.setLines(lines, for: fresh), trial.existingKey(matching: names) != nil else { throw PropertyError.badValue }
        }
        /// The key is the one the file already spells (any letter case, quoted
        /// or not, `tag` for `tags`); only when there is none is it the
        /// column's own name. `before` is what undoes the edit.
        func edit(_ text: String) -> (text: String, key: String, before: PropertyValue) {
            var document = MarkdownDocument(parsing: text)
            let existing = document.existingKey(matching: names)
            let key = existing ?? fresh
            let name = Self.unquoted(key)
            let written = existing.flatMap { document.lines(for: $0) }, place = existing.flatMap { document.place(of: $0) }
            var before: PropertyValue
            if existing == nil { before = .remove }
            else if document.holdsList(for: key) { before = .list(document.list(for: key)) }
            else { before = .text(document.value(for: key) ?? "") }
            func set(_ value: PropertyValue, in document: inout MarkdownDocument) {
                // Where an undo, which is given `name`, will find it.
                let key = document.existingKey(matching: names) ?? Self.columnNames(name).fresh
                switch value {
                case .text(let text):
                    if document.isFlag(for: key), let isOn = Bool(text.lowercased()) { document.setFlag(isOn, for: key) } else { document.setValue(text, for: key) }
                case .list(let items): document.setList(items, for: key)
                case .remove: document.setValue(nil, for: key)
                case .asWritten(let lines, let place): _ = document.setLines(lines, for: key, at: place)
                }
            }
            set(value, in: &document)
            // An undo puts back what was there, byte for byte.
            if let written {
                var undone = document
                set(before, in: &undone)
                if undone.text != text { before = .asWritten(written, at: place) }
            }
            return (document.text, name, before)
        }
        guard Self.isNotePath(path) else { throw WorkspaceError.noSuchNote }
        if case .note(let pad, let id)? = locate(relativePath: path) {
            let s = store(for: pad)
            guard let base = s.note(id: id)?.text else { throw WorkspaceError.noSuchNote }
            let made = edit(base)
            guard made.text != base else { return .note(id) }
            try s.update(id: id, text: made.text, from: base)
            return .changed(path: path, key: made.key, before: made.before)
        }
        let url = vault.url(forRelativePath: path)
        guard Self.isInsideVault(url, root: vault.root) else { throw WorkspaceError.noSuchNote }
        guard let data = try? Data(contentsOf: url) else { throw WorkspaceError.noSuchNote }
        guard let base = NoteStore.decode(data) else { throw WorkspaceError.notWritable }
        let made = edit(base)
        guard made.text != base else { return .none }
        do { try FileSave(vault: vault, url: url, swap: swap).save(made.text, base: base) } catch FileSave.Failure.missing {
            throw WorkspaceError.noSuchNote
        } catch FileSave.Failure.locked {
            throw WorkspaceError.notWritable
        } catch FileSave.Failure.notSaved {
            throw WorkspaceError.changedSince
        }
        return .changed(path: path, key: made.key, before: made.before)
    }

    /// The names a column may have in a file, and the key a new one gets.
    /// Obsidian writes `note.severity` in a view's `order`; the index calls the
    /// tags `tag`.
    static func columnNames(_ raw: String) -> (names: [String], fresh: String) {
        var key = unquoted(raw.trimmingCharacters(in: .whitespaces))
        if key.lowercased().hasPrefix("note.") { key.removeFirst(5) }
        if ["tag", "tags", "file.tags"].contains(key.lowercased()) { return (["tags", "tag"], "tags") }
        return ([key], key)
    }

    private static func unquoted(_ key: String) -> String {
        guard key.count >= 2, let q = key.first, q == key.last, q == "\"" || q == "'" else { return key }
        return String(key.dropFirst().dropLast())
    }

    func createRow(folder: String, name rawName: String, properties: [PropertyEntry], body: String = "") throws -> CommandResult {
        let name = rawName.trimmingCharacters(in: .whitespaces)
        let folder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !name.isEmpty, name.count <= 150, name.utf8.count <= 200, !name.hasPrefix("."),
              !name.contains(where: { $0.isNewline || "/\\:\0#^[]|".contains($0) }),
              Self.isNotePath(folder.isEmpty ? name + ".md" : folder + "/" + name + ".md")
        else { throw PropertyError.badPlace }
        let document = try Self.newRow(properties, body: body), place = try rowFolder(folder)
        let made: URL
        do { made = try VaultFile.create(Data(document.text.utf8), stem: name, in: place) } catch { throw WorkspaceError.notWritable }
        return .row(path: folder.isEmpty ? made.lastPathComponent : folder + "/" + made.lastPathComponent)
    }

    /// The folder new rows go in, which is there already.
    func rowFolder(_ folder: String) throws -> URL {
        let place = folder.isEmpty ? vault.root : vault.url(forRelativePath: folder)
        var isFolder: ObjCBool = false
        guard folder.isEmpty || Self.isInsideVault(place, root: vault.root), FileManager.default.fileExists(atPath: place.path, isDirectory: &isFolder), isFolder.boolValue
        else { throw PropertyError.badPlace }
        return place
    }

    /// What a new row's file says.
    private static func newRow(_ properties: [PropertyEntry], body: String) throws -> MarkdownDocument {
        var document = MarkdownDocument(body: body)
        for entry in properties {
            let key = columnNames(entry.key).fresh
            guard isPropertyKey(key) else { throw PropertyError.badKey }
            switch entry.value {
            case .text(let text):
                guard isPropertyValue(text) else { throw PropertyError.badValue }
                document.setValue(text, for: key)
            case .list(let items):
                guard items.allSatisfy(isPropertyValue) else { throw PropertyError.badValue }
                document.setList(items, for: key)
            case .remove: break
            case .asWritten: throw PropertyError.badValue
            }
        }
        return document
    }

    /// Throws unless the note says what it said when it was made.
    func checkRow(path: String, properties: [PropertyEntry], body: String = "") throws {
        guard Self.isNotePath(path) else { throw WorkspaceError.noSuchNote }
        let url = vault.url(forRelativePath: path)
        guard Self.isInsideVault(url, root: vault.root), let data = try? Data(contentsOf: url) else { throw WorkspaceError.noSuchNote }
        guard data == Data(try Self.newRow(properties, body: body).text.utf8) else { throw WorkspaceError.changedSince }
        // Typing that isn't in the file yet counts too.
        if case .note(let pad, let id)? = locate(relativePath: path) {
            guard store(for: pad).note(id: id).map({ Data($0.text.utf8) == data }) == true else { throw WorkspaceError.changedSince }
        }
    }

    func takeBackRow(path: String, properties: [PropertyEntry], body: String = "") throws -> CommandResult {
        try checkRow(path: path, properties: properties, body: body)
        let url = vault.url(forRelativePath: path)
        switch locate(relativePath: path) {
        case .note(let pad, let id)?: return try apply(.trash(pad, id: id))
        case .document(let project, let fileName)?: return try apply(.removeDocument(project: project, fileName: fileName))
        case nil:
            let trash = vault.trash.appendingPathComponent((path as NSString).deletingLastPathComponent, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                _ = try VaultFile.move(url, stem: url.deletingPathExtension().lastPathComponent, to: trash)
            } catch { throw WorkspaceError.notWritable }
            return .none
        }
    }

    private static func isPropertyKey(_ key: String) -> Bool {
        guard !key.isEmpty, key.count <= 100, let first = key.first, first.isLetter || first.isNumber || first == "_" else { return false }
        return !key.contains { ":#\"'\n\r\t[]{},&*!|>%@`".contains($0) }
    }

    private static func isPropertyValue(_ text: String) -> Bool {
        text.count <= longestPropertyValue && !text.contains { $0.isNewline }
    }

    /// A Markdown file of the vault in a place a person sees. Never the
    /// clipboard history, never a folder that starts with a dot.
    private static func isNotePath(_ path: String) -> Bool {
        guard path.hasSuffix(".md"), !path.contains("\0") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") } && parts.first != "Clipboard"
    }
}
