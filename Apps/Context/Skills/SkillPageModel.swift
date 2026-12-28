import AppKit
import ContextAI
import ContextDomain
import ContextHarness
import ContextIndex
import ContextStore
import ContextVault
import Observation

/// One skill's page: what is known about it besides its file, and the changes
/// the page makes. The file itself is changed only through `Workspace`, one
/// step for ⌘Z each time.
@MainActor
@Observable
final class SkillPageModel {
    /// `Skills/<skill>/SKILL.md`
    let path: String
    /// The folder's name, which every copy goes by.
    let skill: String
    @ObservationIgnored private unowned let library: LibraryModel
    @ObservationIgnored let shelf: SkillShelf?

    private(set) var card: SkillCard?
    /// A copy is being made or taken away.
    private(set) var isBusy = false
    /// The last thing that did not work, in words.
    private(set) var problem: String?
    /// "Show me": the two texts, while they are on screen.
    var choice: SkillChoice?

    /// Asks before scripts go to another app. Tests answer themselves.
    @ObservationIgnored lazy var askAboutScripts: (_ names: [String], _ app: String) async -> Bool = { [weak self] names, app in
        await self?.askInSheet(names, app) ?? false
    }

    init(path: String, library: LibraryModel) {
        self.path = path
        skill = SkillFeature.folder(of: path) ?? ""
        self.library = library
        shelf = SkillShelves.shelf(for: library.notes.workspace().vault.root)
    }

    var id: LibraryItemID { .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path)) }

    // MARK: - Looking

    @ObservationIgnored private var looks = 0

    func look() async {
        guard let shelf else { return }
        looks += 1
        let mine = looks
        let found = await shelf.card(skill)
        // A look that began earlier can be done later.
        if mine == looks, found != card { card = found }
    }

    /// Why no AI is given this skill, for the person to put right.
    static func warning(_ file: SkillFile?, folder: String) -> String? {
        guard let file else { return "It has no front matter, so no AI is given it. Add a name and a description between two lines of ---." }
        switch file.problems(folder: folder).first(where: \.isBlocking) {
        case nil, .longFile: return nil
        case .noFrontMatter: return "It has no front matter, so no AI is given it."
        case .noName: return "It has no name, so no AI is given it. Write name: \(folder)."
        case .nameNotFolder: return "Its name has to be the name of its folder, so no AI is given it yet. Write name: \(folder)."
        case .nameTooLong: return "Its name is longer than 64 letters, so no AI is given it."
        case .nameBadCharacters: return "A skill\u{2019}s name has only small letters, digits and single hyphens, so no AI is given it yet."
        case .noDescription: return "It has no description, so no AI is given it. Say in a line when to use it."
        case .descriptionTooLong: return "Its description is longer than 1,024 letters, so no AI is given it."
        case .metadataNotText: return "The context- lines under metadata have to be plain text, so no AI is given it. Write context-tags: \"report retest\"."
        }
    }

    // MARK: - What it comes with

    func add(_ typed: String) -> Bool {
        guard let addition = SkillMetadata.addition(typed) else {
            problem = "Write a tag like #report, or a folder like Clients/."
            return false
        }
        return change("Add to Skill") { tags, folders in
            switch addition {
            case .tag(let tag): if !tags.contains(tag) { tags.append(tag) }
            case .folder(let folder): if !folders.contains(folder) { folders.append(folder) }
            }
        }
    }

    func remove(tag: String) { _ = change("Remove from Skill") { tags, _ in tags.removeAll { $0 == tag } } }
    func remove(folder: String) { _ = change("Remove from Skill") { _, folders in folders.removeAll { $0 == folder } } }

    private func change(_ name: String, _ edit: (_ tags: inout [String], _ folders: inout [String]) -> Void) -> Bool {
        problem = nil
        library.notes.beforeChange()
        guard let file = SkillFile(parsing: library.text) else { return false }
        var (tags, folders) = (file.contextTags, file.contextFolders)
        edit(&tags, &folders)
        guard tags != file.contextTags || folders != file.contextFolders else { return true }
        guard let value = SkillMetadata.value(tags: tags, folders: folders, in: library.text) else {
            problem = "The metadata lines in this file are written in a way Context leaves alone. Change them in the text (\u{2318}E)."
            return false
        }
        do {
            try Self.set(value, name, path, in: library)
            Task { await look() }
            return true
        } catch {
            problem = Self.unchanged
            return false
        }
    }

    private static let unchanged = "Couldn\u{2019}t change the skill. It may be locked, or another app changed the same lines."

    // What ⌘Z does outlives this page: a step stays when the person goes to
    // another note, and this model goes with the page. So the Library has the
    // step, as it has every other, and the step knows the file.

    private static func set(_ value: PropertyValue, _ name: String, _ path: String, in library: LibraryModel) throws {
        library.notes.beforeChange()
        let result = try library.notes.workspace().apply(.property(.set(path: path, key: "metadata", value: value)))
        library.notes.afterChange()
        guard case .changed(_, _, let before) = result else { return }
        undo(name, in: library) { try set(before, name, path, in: $0) }
    }

    private static func undo(_ name: String, in library: LibraryModel, _ work: @escaping @MainActor (LibraryModel) throws -> Void) {
        // While editing, the page's own ⌘Z has the step.
        guard library.editor.view == nil, let manager = library.editor.window?.undoManager else { return }
        let root = library.notes.workspace().vault.root
        manager.registerUndo(withTarget: library) { library in
            MainActor.assumeIsolated {
                // Another vault can have a skill of the same name.
                guard library.notes.workspace().vault.root == root else { return }
                do { try work(library) } catch { library.status = unchanged }
            }
        }
        manager.setActionName(name)
    }

    // MARK: - Where it is on its own

    func put(in app: SkillCopyLine) async {
        await act { [self] shelf in
            try await approving(app) { try await shelf.put(self.skill, in: app.id, scripts: $0) }
        }
    }

    func takeAway(from app: SkillCopyLine) async {
        await act { [self] shelf in
            if try await !shelf.takeAway(skill, from: app.id) { problem = "Someone edited the copy in \(app.name), so it stays there." }
        }
    }

    func showMe(_ app: SkillCopyLine) async {
        await act { [self] shelf in
            let sides = try await shelf.sides(skill, app.id)
            choice = SkillChoice(app: app, sides: sides, parts: await SkillJoin.parts(sides.here, sides.there))
        }
    }

    /// What was chosen goes in the note, and then the same over there.
    func use(_ choice: SkillChoice) async {
        let text = choice.text
        guard SkillFile(parsing: text)?.isValid(folder: skill) == true else {
            self.choice?.problem = "Put together like this the skill is not right by its format. Choose the same side for its first lines."
            return
        }
        self.choice = nil
        await act { [self] shelf in
            if text != choice.sides.here { try await Self.write(text, over: choice.sides.here, path, in: library) }
            try await approving(choice.app) { try await shelf.settle(self.skill, choice.app.id, seen: choice.sides.there, scripts: $0) }
        }
    }

    private static func write(_ text: String, over base: String, _ path: String, in library: LibraryModel, isUndo: Bool = false) async throws {
        library.notes.beforeChange()
        let note = VaultNote(ref: VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path), document: MarkdownDocument(parsing: text))
        _ = try await library.notes.workspace().apply(BaseVaultCommand.write(note, base: base))
        library.notes.afterChange()
        // A step back that takes a while can't be stepped forward again, and
        // must not become a new step.
        if isUndo { return }
        undo("Use the Other App\u{2019}s Text", in: library) { library in
            library.saveNow()
            Task { do { try await write(base, over: text, path, in: library, isUndo: true) } catch { library.status = unchanged } }
        }
    }

    /// Scripts are asked about only when there are any.
    private func approving(_ app: SkillCopyLine, _ work: (String?) async throws -> Void) async throws {
        do { try await work(nil) } catch SkillCopyError.scriptsNeedApproval {
            guard let shelf else { return }
            let scripts = try await shelf.scripts(skill)
            guard await askAboutScripts(scripts.names, app.name) else { return }
            try await work(scripts.fingerprint)
        }
    }

    private func act(_ work: (SkillShelf) async throws -> Void) async {
        guard let shelf, !isBusy else { return }
        isBusy = true
        problem = nil
        // What is typed here is what goes there.
        library.saveNow()
        do { try await work(shelf) } catch { problem = Self.words(error) }
        isBusy = false
        await look()
    }

    static func words(_ error: any Error) -> String {
        switch error as? SkillCopyError {
        case .hiddenFromAIs: "Something in this skill is kept from AIs, so it isn\u{2019}t copied."
        case .containsLink: "There is a link to another place in this skill\u{2019}s folder, so it isn\u{2019}t copied."
        case .tooBig: "This skill\u{2019}s folder is too big to copy."
        case .unknownFile(let name): "Context can\u{2019}t look inside \((name as NSString).lastPathComponent), so the skill isn\u{2019}t copied."
        case .wouldOverwrite, .changedMeanwhile: "The copy over there was edited a moment ago, so it is left as it is. Look again."
        case .badName, .missing, .unreadable: "Context can\u{2019}t read this skill, so nothing was changed."
        default:
            switch error as? SkillPageError {
            case .notRight: "This skill isn\u{2019}t right by the format yet, so it isn\u{2019}t copied."
            case .cantReadThere: "Context can\u{2019}t read the copy over there, so it is left as it is."
            case nil: "That didn\u{2019}t work. Nothing over there was changed."
            }
        }
    }

    private func askInSheet(_ names: [String], _ app: String) async -> Bool {
        guard let window = library.editor.window else { return false }
        let alert = NSAlert()
        alert.messageText = names.count == 1 ? "This skill has a script in it" : "This skill has \(names.count) scripts in it"
        let shown = names.prefix(8).joined(separator: "\n") + (names.count > 8 ? "\nand \(names.count - 8) more" : "")
        alert.informativeText = "\(app) can run what is in them on this Mac. Copy the skill only if you know them.\n\n\(shown)"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Copy with Scripts")
        return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
    }

    // MARK: - Going elsewhere

    /// Opens a file of the vault: a note where notes are, a file as a file.
    func open(_ path: String) {
        library.selection = Self.itemID(path, in: library)
    }

    func open(skill: String) { open("Skills/\(skill)/SKILL.md") }
    func open(beside file: String) { open("Skills/\(skill)/\(file)") }

    static func itemID(_ path: String, in library: LibraryModel) -> LibraryItemID {
        switch library.notes.workspace().locate(relativePath: path) {
        case .note(let pad, let id): return .note(pad, id)
        case .document(let project, let name): return .doc(project: project, fileName: name)
        case nil: break
        }
        let note = LibraryItemID.linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path))
        return library.fileID(for: note) ?? (path.lowercased().hasSuffix(".md") ? note : .file(path))
    }

    /// A link in the skill's text: to another skill first, else to a note.
    func follow(_ target: String) {
        let name = target.components(separatedBy: "|")[0].components(separatedBy: "#")[0]
        if card?.skills.contains(name) == true { open(skill: name) } else { library.followLink(target) }
    }
}

// MARK: - Choosing between two texts

/// A stretch of the two texts: the same in both, or different.
enum SkillPart: Equatable, Sendable, Identifiable {
    case same(id: Int, [String])
    case differ(id: Int, here: [String], there: [String])

    var id: Int {
        switch self {
        case .same(let id, _), .differ(let id, _, _): id
        }
    }
}

enum SkillJoin {
    /// Away from the main thread: a long file takes a moment.
    nonisolated static func parts(_ here: String, _ there: String) async -> [SkillPart] {
        await Task.detached {
            var parts: [SkillPart] = [], same: [String] = [], mine: [String] = [], theirs: [String] = []
            func endSame() {
                if !same.isEmpty { parts.append(.same(id: parts.count, same)); same = [] }
            }
            func endDiffer() {
                if !mine.isEmpty || !theirs.isEmpty { parts.append(.differ(id: parts.count, here: mine, there: theirs)); (mine, theirs) = ([], []) }
            }
            for line in LineDiff.compute(here, there) {
                switch line.kind {
                case .same: endDiffer(); same.append(line.text)
                case .removed: endSame(); mine.append(line.text)
                case .added: endSame(); theirs.append(line.text)
                }
            }
            endSame()
            endDiffer()
            return parts
        }.value
    }

    /// The text with the other app's words in the parts named.
    static func text(_ parts: [SkillPart], theirs: Set<Int>) -> String {
        parts.flatMap { part -> [String] in
            switch part {
            case .same(_, let lines): lines
            case .differ(let id, let here, let there): theirs.contains(id) ? there : here
            }
        }.joined(separator: "\n")
    }
}

/// "Show me" on screen: this side is chosen until the person says otherwise.
struct SkillChoice: Identifiable {
    let id = UUID()
    let app: SkillCopyLine
    let sides: SkillSides
    let parts: [SkillPart]
    var theirs: Set<Int> = []
    var problem: String?

    var text: String { SkillJoin.text(parts, theirs: theirs) }
    var differing: [SkillPart] { parts.filter { if case .differ = $0 { true } else { false } } }
}
