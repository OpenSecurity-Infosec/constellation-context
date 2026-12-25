import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

@Suite struct NoteLocationTests {
    /// Writes a Markdown file into the vault at a vault-relative path.
    func write(_ vault: BaseVault, _ relative: String, _ text: String = "body\n") throws {
        let url = vault.url(forRelativePath: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func scratchNoteIsFound() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        try write(vault, "Scratch/hello world.md", "# Hello\n")
        let found = ws.locate(relativePath: "Scratch/hello world.md")
        guard case .note(let pad, let id)? = found else { Issue.record("expected a Scratch note, got \(String(describing: found))"); return }
        #expect(pad == .scratch)
        #expect(ws.store(for: .scratch).note(id: id)?.text == "# Hello\n")
    }

    @Test func scratchNamesWithSpecialCharactersAreFound() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        for name in ["a+b.md", "a&b.md", "a#b.md", "a%b.md", "emoji 😀.md", "雪だるま.md"] {
            try write(vault, "Scratch/" + name, name + "\n")
            guard case .note(let pad, let id)? = ws.locate(relativePath: "Scratch/" + name) else {
                Issue.record("expected Scratch/\(name) to be found"); continue
            }
            #expect(pad == .scratch)
            #expect(ws.store(for: .scratch).note(id: id)?.text == name + "\n")
        }
    }

    @Test func projectContextNoteIsFound() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        #expect(try ws.apply(.createProject(name: "Apollo")) == .project("Apollo"))
        guard case .note(let pad, let id)? = ws.locate(relativePath: "Projects/Apollo/context.md") else {
            Issue.record("expected the project context note"); return
        }
        #expect(pad == .project("Apollo"))
        #expect(ws.store(for: .project("Apollo")).note(id: id)?.text == "# Apollo\n\n")
    }

    @Test func projectDocumentIsFound() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        #expect(try ws.apply(.createProject(name: "Apollo")) == .project("Apollo"))
        try write(vault, "Projects/Apollo/docs/Guide Notes.md", "# Guide\n")
        #expect(ws.locate(relativePath: "Projects/Apollo/docs/Guide Notes.md")
            == .document(project: "Apollo", fileName: "Guide Notes.md"))
    }

    @Test func missingAndUnsafePathsGiveNil() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        try write(vault, "Scratch/real.md")
        for path in ["Scratch/missing.md", "Projects/Apollo/context.md", "Projects/Apollo/docs/missing.md",
                     "Scratch/sub/real.md", "Other/real.md", "Scratch/real.txt",
                     "/etc/x.md", "Scratch/../Scratch/real.md", ".trash/real.md", ".context/index.md"] {
            #expect(ws.locate(relativePath: path) == nil, "\(path) must give nil")
        }
        _ = try #require(ws.locate(relativePath: "Scratch/real.md"))
    }

    @Test func symlinkOutOfTheVaultGivesNil() throws {
        let vault = tempVault()
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-outside-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: vault.root)
            try? FileManager.default.removeItem(at: outside)
        }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secret.md")
        try "outside\n".write(to: secret, atomically: true, encoding: .utf8)

        let ws = Workspace(vault: vault)
        try FileManager.default.createSymbolicLink(
            at: vault.scratch.appendingPathComponent("linked.md"), withDestinationURL: secret)
        #expect(ws.locate(relativePath: "Scratch/linked.md") == nil)

        #expect(try ws.apply(.createProject(name: "Apollo")) == .project("Apollo"))
        try FileManager.default.createSymbolicLink(
            at: ws.project("Apollo").docs.appendingPathComponent("linked.md"), withDestinationURL: secret)
        #expect(ws.locate(relativePath: "Projects/Apollo/docs/linked.md") == nil)
    }

    @Test func tempRootBehindVarSymlinkStillFindsNotes() throws {
        // macOS temp folders sit behind /var -> /private/var: the vault
        // root keeps the /var spelling while directory listings come
        // back under /private/var. Resolving both sides the same way
        // keeps candidate and entry matching (and the outside check).
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        #expect(vault.root.path.hasPrefix("/var/"), "this test needs a /var temp dir: \(vault.root.path)")
        let ws = Workspace(vault: vault)
        try write(vault, "Scratch/via spelling.md", "either spelling\n")
        guard case .note(let pad, let id)? = ws.locate(relativePath: "Scratch/via spelling.md") else {
            Issue.record("expected the note under a /var-spelled temp root"); return
        }
        #expect(pad == .scratch)
        #expect(ws.store(for: .scratch).note(id: id)?.text == "either spelling\n")
    }

    @Test func clipboardIsNeverOpenedByALink() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        guard case .note(let id) = try ws.apply(.captureClip(text: "copied text")) else {
            Issue.record("expected a clipboard note"); return
        }
        let file = try #require(ws.store(for: .clipboard).fileURL(id: id)).lastPathComponent
        #expect(ws.locate(relativePath: "Clipboard/" + file) == nil)
        try write(vault, "Clipboard/handmade.md", "not a link target\n")
        #expect(ws.locate(relativePath: "Clipboard/handmade.md") == nil)
    }

    @Test func trashIsNeverOpenedByALink() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        guard case .note(let id) = try ws.apply(.createNote(.scratch, text: "gone soon")) else {
            Issue.record("expected a note"); return
        }
        let name = try #require(ws.store(for: .scratch).fileURL(id: id)).lastPathComponent
        try ws.apply(.trash(.scratch, id: id))
        #expect(ws.store(for: .scratch).voidNotes.map(\.id) == [id])
        #expect(ws.locate(relativePath: "Scratch/" + name) == nil)
        #expect(ws.locate(relativePath: ".trash/" + name) == nil)
        #expect(ws.locate(relativePath: ".trash/Scratch/" + name) == nil)
    }

    @Test func privateNoteMayBeOpened() throws {
        // D27 marking; `show` only displays the note on its owner's screen.
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let ws = Workspace(vault: vault)
        let text = "---\nprivate: true\n---\n#private\nonly mine\n"
        try write(vault, "Scratch/only mine.md", text)
        guard case .note(_, let id)? = ws.locate(relativePath: "Scratch/only mine.md") else {
            Issue.record("expected the private note to be found"); return
        }
        #expect(ws.store(for: .scratch).note(id: id)?.text == text)
    }
}
