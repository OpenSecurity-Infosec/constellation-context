@testable import ContextStore
import ContextDomain
@testable import ContextVault
import Foundation
import Testing

/// Marks saved through `Workspace.apply`, and files that take them along.
struct CompanionCommandTests {
    private let workspace: Workspace
    private var vault: BaseVault { workspace.vault }
    private var rule: CompanionRule { CompanionRule(vault: vault) }

    init() throws {
        workspace = Workspace(vault: tempVault())
        try workspace.apply(.createProject(name: "Lark"))
    }

    private func put(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: vault.url(forRelativePath: path)) }
    private func text(_ path: String) -> String? { read(vault.url(forRelativePath: path)) }
    private func hash(_ path: String) throws -> String { Workspace.boardVersion(try Data(contentsOf: vault.url(forRelativePath: path))) }
    private func verdict(_ path: String) throws -> CompanionRule.Verdict {
        rule.verdict(for: vault.url(forRelativePath: path), hash: try hash(path))
    }
    @discardableResult
    private func save(_ change: CompanionStore.Change, _ path: String, on old: Companion? = nil) throws -> CompanionSaved {
        guard case .companion(let saved) = try workspace.apply(.companion(.save(change, file: path, basedOn: old))) else { throw WorkspaceError.badRange }
        return saved
    }
    @discardableResult
    private func mark(_ path: String, _ ids: [String] = ["t1#1"]) throws -> CompanionSaved { try save(.leaveOut(ids, fileHash: hash(path)), path) }
    /// As a panel finds it.
    private func found(_ path: String) throws -> Companion? {
        switch try CompanionStore(base: vault, linkedFolders: []).find(for: vault.url(forRelativePath: path), fileHash: hash(path)) {
        case .found(let companion): companion
        case .movedFrom(let companions): companions.first
        case .none, .nameTaken, .notFullyChecked: nil
        }
    }
    private func names(_ folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: vault.url(forRelativePath: folder).path).sorted()
    }

    private let doc = "Projects/Lark/docs/check.py"

    // MARK: - Saving

    @Test func everyChangeIsOneStepBackAndForth() throws {
        try put("a = 1\n", doc)
        let first = try mark(doc)
        let one = text(doc + ".md")
        #expect(try verdict(doc) == .parts(leaveOut: ["t1#1"], sourceHash: hash(doc)))
        let second = try save(.keepFromAIs(true, fileHash: hash(doc)), doc, on: first.companion)
        let two = text(doc + ".md")
        #expect(try verdict(doc) == .hidden)

        try workspace.apply(.companion(.putBack(second.step)))
        #expect(text(doc + ".md") == one)
        try workspace.apply(.companion(.putBack(second.step.reversed)))
        #expect(text(doc + ".md") == two)
        // Not twice, and not over another change.
        #expect(throws: CompanionError.conflict) { try workspace.apply(.companion(.putBack(second.step.reversed))) }
        #expect(throws: CompanionError.conflict) { try workspace.apply(.companion(.putBack(first.step))) }
        try workspace.apply(.companion(.putBack(second.step)))
        try workspace.apply(.companion(.putBack(first.step)))
        #expect(try names("Projects/Lark/docs") == ["check.py"])
        try workspace.apply(.companion(.putBack(first.step.reversed)))
        #expect(text(doc + ".md") == one)
    }

    @Test func theSwitchLeavesMarksAndTheNoteAlone() throws {
        try put("a = 1\n", doc)
        let marked = try mark(doc).companion
        let on = try save(.keepFromAIs(true, fileHash: hash(doc)), doc, on: marked).companion
        #expect(on?.leaveOut == ["t1#1"])
        // It holds for every later version of the file too.
        try put("a = 2\n", doc)
        #expect(try verdict(doc) == .hidden)
        let off = try save(.keepFromAIs(false, fileHash: hash(doc)), doc, on: on).companion
        #expect(off?.data == marked?.data)
        #expect(try verdict(doc) == .unclear)
    }

    /// Between the look and the swap, another program saves its own marks.
    @Test func aSaveInTheSameMomentIsNeverLost() throws {
        try put("a = 1\n", doc)
        let mine = try #require(try mark(doc).companion)
        let theirs = String(decoding: mine.data, as: UTF8.self).replacingOccurrences(of: "t1#1", with: "t1#2")
        let place = doc + ".md"
        workspace.swap = { [vault] draft, file in
            if (try? Data(contentsOf: file)) == mine.data { try? Data(theirs.utf8).write(to: vault.url(forRelativePath: place), options: .atomic) }
            return VaultFile.swap(draft, file)
        }
        #expect(throws: CompanionError.conflict) { try save(.leaveOut([], fileHash: hash(doc)), doc, on: mine) }
        #expect(text(place) == theirs)
        #expect(try names("Projects/Lark/docs") == ["check.py", "check.py.md"], "no draft stays")
        workspace.swap = { _, _ in EIO }
        #expect(throws: CompanionError.notSaved) { try save(.leaveOut([], fileHash: hash(doc)), doc, on: found(doc)) }
        #expect(text(place) == theirs)
    }

    @Test func hiddenPlacesAndOtherFoldersAreRefused() throws {
        let hash = String(repeating: "a", count: 64)
        for path in ["../x.pdf", ".trash/x.pdf", "Work/.x.pdf", "", "/x.pdf"] {
            #expect(throws: CompanionError.notAllowed) { try save(.leaveOut(["t1#1"], fileHash: hash), path) }
        }
        // A vault linked inside this one: its folder stays as it is.
        let inner = vault.root.appendingPathComponent("Linked")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try put("a", "Linked/a.txt")
        workspace.linkedFolders = [inner]
        try mark("Linked/a.txt")
        #expect(try names("Linked") == ["a.txt"])
        #expect(try verdict("Linked/a.txt") != .whole)
    }

    // MARK: - Marks from another name

    @Test func yesAndNoAreOneStepEach() throws {
        try put("a = 1\n", doc)
        let marked = try #require(try mark(doc).companion)
        let old = vault.url(forRelativePath: doc), new = "Projects/Lark/docs/new.py"
        try FileManager.default.moveItem(at: old, to: vault.url(forRelativePath: new))
        #expect(try verdict(new) == .unclear)
        guard case .companion(let yes) = try workspace.apply(.companion(.reattach(marked, file: new, fileHash: hash(new)))) else { return }
        #expect(try verdict(new) == .parts(leaveOut: ["t1#1"], sourceHash: hash(new)))
        #expect(try names("Projects/Lark/docs") == ["new.py", "new.py.md"])
        try workspace.apply(.companion(.putBack(yes.step)))
        #expect(try names("Projects/Lark/docs") == ["check.py.md", "new.py"])
        #expect(try verdict(new) == .unclear)

        // "No" is remembered.
        let no = try save(.markAgain([], fileHash: hash(new)), new)
        #expect(try verdict(new) == .whole)
        try workspace.apply(.companion(.putBack(no.step)))
        #expect(try verdict(new) == .unclear)

        // Somebody renamed both in the Finder.
        try FileManager.default.moveItem(at: marked.url, to: vault.url(forRelativePath: new + ".md"))
        let both = try #require(try found(new))
        guard case .companion(let fresh) = try workspace.apply(.companion(.startOver(both, file: new, fileHash: hash(new)))) else { return }
        #expect(fresh.companion?.leaveOut == [])
        #expect(try verdict(new) == .whole)
    }

    /// The marks would go back to a name and to bytes that are both gone, and
    /// then nobody finds them: all of the file would go to AIs.
    @Test func yesIsNotTakenBackOnceTheFileChanged() throws {
        try put("a = 1\n", doc)
        let marked = try #require(try mark(doc).companion), new = "Projects/Lark/docs/new.py"
        try FileManager.default.moveItem(at: vault.url(forRelativePath: doc), to: vault.url(forRelativePath: new))
        guard case .companion(let yes) = try workspace.apply(.companion(.reattach(marked, file: new, fileHash: hash(new)))) else { return }
        try put("a = 1\nb = 2\n", new)
        #expect(try verdict(new) == .unclear)
        #expect(throws: CompanionError.changedSinceMarked) { try workspace.apply(.companion(.putBack(yes.step))) }
        #expect(try verdict(new) == .unclear)
        #expect(try names("Projects/Lark/docs") == ["new.py", "new.py.md"])
        // As it was, it can be taken back and made again.
        try put("a = 1\n", new)
        try workspace.apply(.companion(.putBack(yes.step)))
        try workspace.apply(.companion(.putBack(yes.step.reversed)))
        #expect(try verdict(new) == .parts(leaveOut: ["t1#1"], sourceHash: hash(new)))
    }

    // MARK: - Moving

    @Test func aDocumentTakesItsMarksAlong() throws {
        try put("a = 1\n", doc)
        try mark(doc)
        let before = text(doc + ".md")
        #expect(try workspace.apply(.renameDocument(project: "Lark", fileName: "check.py", name: "hosts")) == .document(project: "Lark", fileName: "hosts.py"))
        #expect(try names("Projects/Lark/docs") == ["hosts.py", "hosts.py.md"])
        #expect(try verdict("Projects/Lark/docs/hosts.py") == .parts(leaveOut: ["t1#1"], sourceHash: hash("Projects/Lark/docs/hosts.py")))
        try workspace.apply(.renameDocument(project: "Lark", fileName: "hosts.py", name: "check.py"))
        #expect(text(doc + ".md") == before, "back again, to the byte")
        // The ending is the file's own.
        #expect(try workspace.apply(.renameDocument(project: "Lark", fileName: "check.py", name: "check.txt")) == .document(project: "Lark", fileName: "check.txt.py"))
        try workspace.apply(.renameDocument(project: "Lark", fileName: "check.txt.py", name: "check"))

        guard case .document(_, let trashed) = try workspace.apply(.removeDocument(project: "Lark", fileName: "check.py")) else { return }
        #expect(try names("Projects/Lark/docs") == [])
        #expect(text(".trash/Companions/Projects/Lark/docs/check.py.md") == before)
        #expect(try workspace.apply(.restoreDocument(project: "Lark", trashed: trashed)) == .document(project: "Lark", fileName: "check.py"))
        #expect(text(doc + ".md") == before)
        #expect(try names(".trash/Companions/Projects/Lark/docs") == [])
    }

    @Test func aNoteTakesItsMarksAlongAndComesBackWithThem() throws {
        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: "Plan\n\nfees 40\n")) else { return }
        try workspace.apply(.renameNote(.scratch, id: id, name: "Plan"))
        try mark("Scratch/Plan.md", ["t1#2"])
        try workspace.apply(.renameNote(.scratch, id: id, name: " Draft.md "))
        #expect(try names("Scratch") == ["Draft.md", "Draft.md.md"])
        try workspace.apply(.renameNote(.scratch, id: id, name: "Terms"))
        #expect(try verdict("Scratch/Terms.md") != .whole)

        try workspace.apply(.trash(.scratch, id: id))
        #expect(try names("Scratch") == [])
        #expect(try names(".trash/Companions") == ["Terms.md.md"])
        // Its name is taken by now, so it gets another, and so do its marks.
        try put("Other\n", "Scratch/Terms.md")
        try workspace.apply(.restoreMany(.scratch, ids: [id], now: Date()))
        #expect(try names("Scratch") == ["Terms 2.md", "Terms 2.md.md", "Terms.md"])
        #expect(try verdict("Scratch/Terms 2.md") == .parts(leaveOut: ["t1#2"], sourceHash: hash("Scratch/Terms 2.md")))
        #expect(try verdict("Scratch/Terms.md") == .whole)

        try workspace.apply(.trash(.scratch, id: id))
        try workspace.apply(.restore(.scratch, id: id))
        let restored = try #require(workspace.store(for: .scratch).note(id: id))
        #expect(!restored.isTrashed && abs(restored.updatedAt.timeIntervalSinceNow) < 3_600)
        #expect(try verdict("Scratch/Terms 2.md") != .whole)
        try workspace.apply(.trash(.scratch, id: id))
        try workspace.apply(.destroy(.scratch, id: id))
        #expect(try names(".trash/Companions") == [])
    }

    /// Whatever keeps a file from AIs goes along as it is.
    @Test(arguments: ["---\nsource: check.py\nleave_out: [\"t1#1\"]\n---\n", "My own note. #private\n"])
    func damagedAndPrivateNotesGoAlong(_ note: String) throws {
        try put("a = 1\n", doc)
        try put(note, doc + ".md")
        #expect(try verdict(doc) == .hidden)
        try workspace.apply(.renameDocument(project: "Lark", fileName: "check.py", name: "hosts"))
        #expect(text("Projects/Lark/docs/hosts.py.md") == note)
        #expect(try verdict("Projects/Lark/docs/hosts.py") == .hidden)
    }

    @Test func anOrdinaryNoteStaysAndIsNeverReplaced() throws {
        try put("a = 1\n", doc)
        try put("Mine\n", doc + ".md")
        try workspace.apply(.renameDocument(project: "Lark", fileName: "check.py", name: "hosts"))
        #expect(try names("Projects/Lark/docs") == ["check.py.md", "hosts.py"])
        // A note has the name the marks would need: nothing moves.
        try mark("Projects/Lark/docs/hosts.py")
        #expect(throws: CompanionError.nameTaken) { try workspace.apply(.renameDocument(project: "Lark", fileName: "hosts.py", name: "check")) }
        #expect(try names("Projects/Lark/docs") == ["check.py.md", "hosts.py", "hosts.py.md"])
        #expect(text(doc + ".md") == "Mine\n")
        #expect(try verdict("Projects/Lark/docs/hosts.py") != .whole)
        // And a file whose name is taken keeps its marks where they are.
        try put("b", "Projects/Lark/docs/taken.py")
        #expect(throws: WorkspaceError.noSuchDocument) { try workspace.apply(.renameDocument(project: "Lark", fileName: "hosts.py", name: "taken")) }
        #expect(try verdict("Projects/Lark/docs/hosts.py") != .whole)
    }

    /// Another program changes the marks while the file moves.
    @Test func theLatestMarksGoAlong() throws {
        try put("a = 1\n", doc)
        let marked = try #require(try mark(doc).companion)
        let old = vault.url(forRelativePath: doc), new = vault.url(forRelativePath: "Projects/Lark/docs/b.py")
        try workspace.taking(companionOf: old, to: new) {
            #expect(rule.verdict(for: old, hash: marked.sourceHash) != .whole)
            try FileManager.default.moveItem(at: old, to: new)
            #expect(rule.verdict(for: new, hash: marked.sourceHash) != .whole, "never without its marks")
            try put(String(decoding: marked.data, as: UTF8.self).replacingOccurrences(of: "t1#1", with: "t1#7"), doc + ".md")
        }
        #expect(rule.verdict(for: new, hash: marked.sourceHash) == .parts(leaveOut: ["t1#7"], sourceHash: marked.sourceHash))
        #expect(try names("Projects/Lark/docs") == ["b.py", "b.py.md"])
    }

    @Test func onlyTheCaseOfLettersChanges() throws {
        try put("a = 1\n", doc)
        try mark(doc)
        // The app refuses this one today; the marks must not suffer from it.
        _ = try? workspace.apply(.renameDocument(project: "Lark", fileName: "check.py", name: "Check"))
        let name = try #require(try names("Projects/Lark/docs").first { $0.hasSuffix(".py") })
        #expect(try verdict("Projects/Lark/docs/" + name) != .whole)
    }

    @Test func oldMarksInTheTrashGoAfterAMonth() throws {
        try put("a = 1\n", doc)
        try mark(doc)
        try workspace.apply(.removeDocument(project: "Lark", fileName: "check.py"))
        let place = vault.url(forRelativePath: ".trash/Companions/Projects/Lark/docs/check.py.md")
        let later = Date().addingTimeInterval(31 * 24 * 3600)
        CompanionMove.tidyTrash(of: vault, now: later)
        #expect(read(place) != nil, "its file is still there")
        try FileManager.default.removeItem(at: vault.url(forRelativePath: ".trash/Projects/Lark/docs/check.py"))
        CompanionMove.tidyTrash(of: vault)
        #expect(read(place) != nil)
        CompanionMove.tidyTrash(of: vault, now: later)
        #expect(read(place) == nil)
    }
}
