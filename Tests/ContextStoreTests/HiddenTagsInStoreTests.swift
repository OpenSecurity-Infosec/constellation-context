import ContextDomain
@testable import ContextStore
@testable import ContextVault
import Foundation
import Testing

/// The person's own tags and folders where notes are saved, joined and copied.
/// A join that dropped the tag would show AIs the words that were under it.
@Suite struct HiddenTagsInStoreTests {
    private struct Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-hidden-\(UUID().uuidString)")
        let vault: BaseVault
        let workspace: Workspace

        /// One line of the made-up settings is one line of the list.
        init(_ list: String...) throws {
            let settings = folder.appendingPathComponent("settings")
            vault = BaseVault(root: folder.appendingPathComponent("vault"), hiddenList: HiddenList(settingsURL: settings) {
                String(decoding: $0, as: UTF8.self).components(separatedBy: "\n")
            })
            for case let line in list where line.hasSuffix("/") {
                try FileManager.default.createDirectory(at: vault.root.appendingPathComponent(line), withIntermediateDirectories: true)
            }
            workspace = Workspace(vault: vault)
            try Data(list.joined(separator: "\n").utf8).write(to: settings)
        }

        func url(_ path: String) -> URL { vault.root.appendingPathComponent(path) }
        func put(_ text: String, _ path: String) throws {
            try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url(path))
        }
        func hides(_ url: URL) throws -> Bool { try vault.hiddenFromAIs().hides(url, Data(contentsOf: url)) }
        func done() { try? FileManager.default.removeItem(at: folder) }
    }

    private static let client = HiddenFromAIs(tagsOf: [.tag("client")])

    @Test func aJoinNeverLosesTheTag() {
        let base = "one\ntwo #client\nthree\n"
        for (mine, theirs) in [("one\ntwo\nthree\n", base + "secret words\n"), (base + "secret words\n", "one\ntwo\nthree\n"),
                               ("one\ntwo #client\nthree mine\n", "one\ntwo\nthree\n")] {
            let joined = NoteMerge.join(base: base, mine: mine, theirs: theirs, hidden: Self.client, body: LineMerge.join)
            #expect(Self.client.hides(text: joined.text), "\(joined.text)")
            // The mark outlives the list too, so a stricter word than the tag.
            if !joined.text.contains("#client") { #expect(NotePrivacy.isPrivate(text: joined.text)) }
            #expect(!NotePrivacy.isPrivate(text: NoteMerge.join(base: base, mine: mine, theirs: theirs, body: LineMerge.join).text), "not listed")
        }
        #expect(NotePrivacy.isPrivate(text: NoteMerge.copy(of: "old words\n", beside: "now #client\n", hidden: Self.client)))
        #expect(NoteMerge.copy(of: "old words\n", beside: "now #clients\n", hidden: Self.client) == "old words\n")
        #expect(NotePrivacy.isPrivate(text: NoteMerge.outOfHiddenFolder("words\n")) && NoteMerge.outOfHiddenFolder("words #private\n") == "words #private\n")
    }

    /// Typing and another program, on the same words: each file that is left
    /// is as hidden as the note was.
    @Test func aCopyIsAsHiddenAsItsNote() throws {
        let b = try Bench("#client")
        defer { b.done() }
        let store = b.workspace.store(for: .scratch)
        guard case .note(let id) = try b.workspace.apply(.createNote(.scratch, text: "one\ntwo\n")) else { return }
        let file = try #require(store.fileURL(id: id))
        try b.workspace.apply(.stageText(.scratch, id: id, text: "one typed #client\ntwo\n"))
        try Data("one other secret\ntwo\n".utf8).write(to: file, options: .atomic)
        store.flush()
        let files = try FileManager.default.contentsOfDirectory(at: b.vault.scratch, includingPropertiesForKeys: nil).filter { $0.pathExtension == "md" }
        #expect(files.count == 2, "both versions are kept")
        for file in files { #expect(try b.hides(file), "\(file.lastPathComponent)") }

        // The same for a project's document.
        try b.workspace.apply(.createProject(name: "Mill"))
        try b.put("one other secret\ntwo\n", "Projects/Mill/docs/Doc.md")
        try b.workspace.apply(.writeDocument(project: "Mill", fileName: "Doc.md", text: "one typed #client\ntwo\n", base: "one\ntwo\n"))
        let docs = b.workspace.project("Mill").documents()
        #expect(docs.count == 2)
        for file in docs { #expect(try b.hides(file), "\(file.lastPathComponent)") }
    }

    /// A copy in a project's documents would be out of the hidden folder.
    @Test func aFileFromAHiddenFolderIsNotCopiedOut() throws {
        let b = try Bench("Clients/")
        defer { b.done() }
        try b.workspace.apply(.createProject(name: "Mill"))
        try b.put("secret\n", "Clients/Offer.md")
        try b.put("open\n", "Files/Open.md")
        #expect(throws: WorkspaceError.leftOutForAI) { try b.workspace.apply(.addDocument(project: "Mill", file: b.url("Clients/Offer.md"))) }
        try b.workspace.apply(.addDocument(project: "Mill", file: b.url("Files/Open.md")))
        #expect(b.workspace.project("Mill").documents().map(\.lastPathComponent) == ["Open.md"])
        try FileManager.default.moveItem(at: b.url("Clients"), to: b.url("Customers"))
        #expect(throws: WorkspaceError.leftOutForAI) { try b.workspace.apply(.addDocument(project: "Mill", file: b.url("Files/Open.md"))) }
    }

    /// An AI's edit, and what its answer says, by the list of right now.
    @Test(arguments: [("#client", "Scratch/Note.md"), ("Files/", "Files/Note.md")])
    func anAIsTurnInAHiddenNoteIsMissing(line: String, path: String) throws {
        let b = try Bench(line)
        defer { b.done() }
        try b.put("one two #client\n", path)
        let request = AgentEditRequest(path: path, base: NoteVersion.of(try Data(contentsOf: b.url(path))), changes: [.init(find: "one", replace: "1")], turn: "t-1", agent: "sample-ai")
        #expect(throws: AgentEditError.self) { try b.workspace.apply(.agent(.edit(request, saving: .hold))) }
        #expect(try String(contentsOf: b.url(path), encoding: .utf8) == "one two #client\n")
        let open = try Bench("#other")
        defer { open.done() }
        try open.put("one two #client\n", path)
        if path.hasPrefix("Scratch") { _ = try open.workspace.apply(.agent(.edit(request, saving: .hold))) }
    }
}
