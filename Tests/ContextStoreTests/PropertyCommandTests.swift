import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

@Suite struct PropertyCommandTests {
    /// Front matter as Obsidian users write it: keys Context does not know, a
    /// comment, a list in both styles, quotes, and links and embeds below.
    static let finding = """
    ---
    client: Larkspur
    owner: Priya Nair
    # kept by Obsidian
    status: Open
    severity: High
    tags:
      - finding
      - web
    cssclasses: [wide, "wide two"]
    due: 2026-01-22
    ---
    # Password reset link never expires

    See [[Larkspur kickoff]] and ![[reset-flow.png]].
    Trailing line without a newline
    """

    private func bench(_ files: [String: String] = ["Findings/Password reset.md": finding]) throws -> (Workspace, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-props-\(UUID().uuidString)", isDirectory: true)
        let workspace = Workspace(vault: BaseVault(root: root))
        for (path, text) in files {
            let url = workspace.vault.url(forRelativePath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return (workspace, root)
    }

    private func text(_ workspace: Workspace, _ path: String) throws -> String {
        try String(contentsOf: workspace.vault.url(forRelativePath: path), encoding: .utf8)
    }

    private let path = "Findings/Password reset.md"

    /// The lines that are in one text and not at the same place in the other.
    private func differences(_ a: String, _ b: String) -> (a: [String], b: [String]) {
        let x = a.components(separatedBy: "\n"), y = b.components(separatedBy: "\n")
        var head = 0
        while head < min(x.count, y.count), x[head] == y[head] { head += 1 }
        var tail = 0
        while tail < min(x.count, y.count) - head, x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
        return (Array(x[head..<(x.count - tail)]), Array(y[head..<(y.count - tail)]))
    }

    @Test func changingACellChangesOneLineOfOneNote() throws {
        let (workspace, root) = try bench(["Findings/Password reset.md": Self.finding, "Findings/Other.md": "---\nstatus: Open\n---\nother\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let other = try text(workspace, "Findings/Other.md")
        try workspace.apply(.property(.set(path: path, key: "status", value: .text("Retest"))))
        let now = try text(workspace, path)
        let diff = differences(Self.finding, now)
        #expect(diff.a == ["status: Open"])
        #expect(diff.b == ["status: Retest"])
        #expect(try text(workspace, "Findings/Other.md") == other)
        // The value reads back as the person's other program reads it.
        let document = MarkdownDocument(parsing: now)
        #expect(document.value(for: "status") == "Retest")
        #expect(document.list(for: "tags") == ["finding", "web"])
        #expect(document.value(for: "due") == "2026-01-22")
    }

    @Test func unknownKeysLinksEmbedsAndTheBodyAreUntouchedByteForByte() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        for (key, value) in [("severity", "Low"), ("owner", "Ada Quinn"), ("brand new", "x"), ("due", "2027-02-03")] {
            try workspace.apply(.property(.set(path: path, key: key, value: .text(value))))
        }
        let now = try text(workspace, path)
        let before = MarkdownDocument(parsing: Self.finding), after = MarkdownDocument(parsing: now)
        #expect(after.body == before.body)
        #expect(now.contains("# kept by Obsidian\n"))
        #expect(now.contains("cssclasses: [wide, \"wide two\"]\n"))
        #expect(now.contains("tags:\n  - finding\n  - web\n"))
        #expect(now.hasSuffix("[[Larkspur kickoff]] and ![[reset-flow.png]].\nTrailing line without a newline"))
        #expect(after.value(for: "client") == "Larkspur")
        #expect(after.value(for: "brand new") == "x")
        #expect(after.keys == before.keys + ["brand new"])
    }

    @Test func listsAndRemovingAKey() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        try workspace.apply(.property(.set(path: path, key: "tags", value: .list(["finding", "retest", "a: b"]))))
        try workspace.apply(.property(.set(path: path, key: "cssclasses", value: .remove)))
        let document = MarkdownDocument(parsing: try text(workspace, path))
        #expect(document.list(for: "tags") == ["finding", "retest", "a: b"])
        #expect(!document.keys.contains("cssclasses"))
        #expect(document.value(for: "client") == "Larkspur")
    }

    @Test func aNoteWithoutFrontMatterGetsOnlyTheNewKey() throws {
        let (workspace, root) = try bench(["Findings/Bare.md": "# Bare\n\nbody [[x]]\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        try workspace.apply(.property(.set(path: "Findings/Bare.md", key: "status", value: .text("Open"))))
        #expect(try text(workspace, "Findings/Bare.md") == "---\nstatus: Open\n---\n# Bare\n\nbody [[x]]\n")
    }

    @Test func theSameValueWritesNothing() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = workspace.vault.url(forRelativePath: path)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        try workspace.apply(.property(.set(path: path, key: "status", value: .text("Open"))))
        try workspace.apply(.property(.set(path: path, key: "nothing here", value: .remove)))
        #expect(try text(workspace, path) == Self.finding)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == date)
    }

    @Test func crlfFilesKeepTheirLineEnds() throws {
        let crlf = Self.finding.replacingOccurrences(of: "\n", with: "\r\n")
        let (workspace, root) = try bench([path: crlf])
        defer { try? FileManager.default.removeItem(at: root) }
        try workspace.apply(.property(.set(path: path, key: "status", value: .text("Fixed"))))
        #expect(try text(workspace, path) == crlf.replacingOccurrences(of: "status: Open", with: "status: Fixed"))
    }

    /// Another program saves the note between our look at it and our save.
    @Test func anOutsideSaveInTheSameMomentIsJoinedNotOverwritten() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = workspace.vault.url(forRelativePath: path)
        let theirs = Self.finding.replacingOccurrences(of: "Trailing line without a newline", with: "Trailing line without a newline\nAdded in Obsidian")
        let once = Once()
        workspace.swap = { draft, file in
            if once.first() { try? Data(theirs.utf8).write(to: file, options: .atomic) }
            return VaultFile.swap(draft, file)
        }
        try workspace.apply(.property(.set(path: path, key: "status", value: .text("Retest"))))
        let now = try String(contentsOf: url, encoding: .utf8)
        #expect(now.contains("status: Retest\n"))
        #expect(now.contains("Added in Obsidian"))
        #expect(now.contains("![[reset-flow.png]]"))
        let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(files == ["Password reset.md"])
    }

    /// An outside change to the very property is not silently lost either way:
    /// the file keeps one of the two values and the other is in a copy.
    @Test func bothSidesChangingTheSameLineLosesNothing() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = workspace.vault.url(forRelativePath: path)
        let theirs = Self.finding.replacingOccurrences(of: "status: Open", with: "status: Blocked")
        let once = Once()
        workspace.swap = { draft, file in
            if once.first() { try? Data(theirs.utf8).write(to: file, options: .atomic) }
            return VaultFile.swap(draft, file)
        }
        _ = try? workspace.apply(.property(.set(path: path, key: "status", value: .text("Retest"))))
        let folder = url.deletingLastPathComponent()
        var all = ""
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where !name.hasPrefix(".") {
            all += try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        }
        #expect(all.contains("Blocked"))
        #expect(all.contains("Retest"))
    }

    @Test func aNoteOpenInAPadJoinsTypingThatHasNotBeenSaved() throws {
        let (workspace, root) = try bench([:])
        defer { try? FileManager.default.removeItem(at: root) }
        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: "---\nstatus: Open\n---\nfirst\n")),
              let url = workspace.store(for: .scratch).fileURL(id: id), let relative = workspace.vault.relativePath(of: url)
        else { Issue.record("no note"); return }
        workspace.store(for: .scratch).stage(id: id, text: "---\nstatus: Open\n---\nfirst\nsecond typed\n")
        try workspace.apply(.property(.set(path: relative, key: "status", value: .text("Done"))))
        workspace.flushAll()
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved == "---\nstatus: Done\n---\nfirst\nsecond typed\n")
        #expect(workspace.store(for: .scratch).note(id: id)?.text == saved)
    }

    @Test func badKeysValuesAndPlacesAreRefused() throws {
        let (workspace, root) = try bench(["Clipboard/clip.md": "x\n", ".hidden/n.md": "x\n", "Findings/notes.txt": "x\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        for key in ["", "  ", "a: b", "a\nb", "#a", "- a", "[a]", "a\"b", String(repeating: "k", count: 101)] {
            #expect(throws: PropertyError.badKey) { try workspace.apply(.property(.set(path: path, key: key, value: .text("v")))) }
        }
        #expect(throws: PropertyError.badValue) { try workspace.apply(.property(.set(path: path, key: "status", value: .text("a\nb")))) }
        #expect(throws: PropertyError.badValue) { try workspace.apply(.property(.set(path: path, key: "status", value: .list(["a", "b\r"])))) }
        #expect(throws: PropertyError.badValue) {
            try workspace.apply(.property(.set(path: path, key: "status", value: .text(String(repeating: "v", count: Workspace.longestPropertyValue + 1)))))
        }
        for bad in ["../x.md", "/etc/x.md", "Findings//x.md", "Clipboard/clip.md", ".hidden/n.md", "Findings/notes.txt", "Findings/gone.md", "", "Findings/.x.md"] {
            #expect(throws: WorkspaceError.noSuchNote) { try workspace.apply(.property(.set(path: bad, key: "a", value: .text("v")))) }
        }
        #expect(try text(workspace, "Clipboard/clip.md") == "x\n")
        #expect(try text(workspace, ".hidden/n.md") == "x\n")
        #expect(try text(workspace, "Findings/notes.txt") == "x\n")
    }

    @Test func aNewRowIsANoteWithItsPropertiesAndNeverOverwrites() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let props = [PropertyEntry(key: "severity", value: .text("High")), PropertyEntry(key: "tags", value: .list(["finding"]))]
        let first = try workspace.apply(.property(.create(folder: "Findings", name: "Verbose error", properties: props)))
        #expect(first == .row(path: "Findings/Verbose error.md"))
        let second = try workspace.apply(.property(.create(folder: "Findings/", name: "Verbose error", properties: props)))
        #expect(second == .row(path: "Findings/Verbose error 2.md"))
        let written = try text(workspace, "Findings/Verbose error.md")
        let document = MarkdownDocument(parsing: written)
        #expect(document.value(for: "severity") == "High")
        #expect(document.list(for: "tags") == ["finding"])
        #expect(document.body.isEmpty)
        // The note beside it is untouched.
        #expect(try text(workspace, path) == Self.finding)
    }

    @Test func aNewRowIsTakenBackOnlyWhileItIsNew() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        try workspace.apply(.createProject(name: "Apollo"))
        for folder in ["Scratch", "Projects/Apollo/docs"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        let entries = [PropertyEntry(key: "status", value: .text("Open")), PropertyEntry(key: "tags", value: .list(["web"]))]
        for folder in ["Findings", "", "Scratch", "Projects/Apollo/docs"] {
            guard case .row(let path) = try workspace.apply(.property(.create(folder: folder, name: "New one", properties: entries))) else { return #expect(Bool(false)) }
            let url = workspace.vault.url(forRelativePath: path)
            #expect(FileManager.default.fileExists(atPath: url.path))
            try workspace.apply(.property(.takeBack(path: path, properties: entries)))
            #expect(!FileManager.default.fileExists(atPath: url.path), "\(path)")
        }
        // It went to the trash, where it can be found again.
        let trashed = FileManager.default.enumerator(at: workspace.vault.trash, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        #expect(trashed.filter { $0.hasPrefix("New one") }.count >= 3)

        guard case .row(let path) = try workspace.apply(.property(.create(folder: "Findings", name: "Kept", properties: entries))) else { return #expect(Bool(false)) }
        let url = workspace.vault.url(forRelativePath: path)
        try Data((try text(workspace, path) + "words\n").utf8).write(to: url)
        #expect(throws: WorkspaceError.changedSince) { try workspace.apply(.property(.takeBack(path: path, properties: entries))) }
        #expect(try text(workspace, path).hasSuffix("words\n"))
        #expect(throws: WorkspaceError.noSuchNote) { try workspace.apply(.property(.takeBack(path: "Findings/None.md", properties: entries))) }
        #expect(throws: WorkspaceError.noSuchNote) { try workspace.apply(.property(.takeBack(path: "../out.md", properties: entries))) }
    }

    @Test func aNewRowRefusesBadNamesFoldersAndProperties() throws {
        let (workspace, root) = try bench(["Clipboard/clip.md": "x\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["", "  ", "a/b", "..", ".hidden", "a\nb", "a:b"] {
            #expect(throws: PropertyError.badPlace) { try workspace.apply(.property(.create(folder: "Findings", name: name, properties: []))) }
        }
        for folder in ["../out", "Clipboard", ".trash", "Findings/none", "Findings/Password reset.md"] {
            #expect(throws: PropertyError.badPlace) { try workspace.apply(.property(.create(folder: folder, name: "x", properties: []))) }
        }
        #expect(throws: PropertyError.badKey) {
            try workspace.apply(.property(.create(folder: "Findings", name: "x", properties: [PropertyEntry(key: "a: b", value: .text("v"))])))
        }
        #expect(throws: PropertyError.badValue) {
            try workspace.apply(.property(.create(folder: "Findings", name: "x", properties: [PropertyEntry(key: "a", value: .text("v\nw"))])))
        }
        #expect(!FileManager.default.fileExists(atPath: workspace.vault.url(forRelativePath: "Findings/x.md").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.vault.url(forRelativePath: "Clipboard").path) == ["clip.md"])
    }

    @Test func aLockedNoteAndALinkOutOfTheVaultAreNotWritten() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = workspace.vault.url(forRelativePath: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        #expect(throws: WorkspaceError.notWritable) { try workspace.apply(.property(.set(path: path, key: "status", value: .text("x")))) }
        #expect(try text(workspace, path) == Self.finding)

        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).md")
        try Data("---\na: 1\n---\n".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let link = workspace.vault.url(forRelativePath: "Findings/Link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: (any Error).self) { try workspace.apply(.property(.set(path: "Findings/Link.md", key: "a", value: .text("2")))) }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "---\na: 1\n---\n")
    }

    /// Setting every property of a note one after the other is the same as
    /// writing them by hand, and a second pass changes nothing.
    @Test func manyEditsAgreeWithAnotherParserAndSettle() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let values = ["Plain", "with: colon", "2026-02-02", "12", "true", "ünï cødé"]
        for (index, value) in values.enumerated() {
            let key = "key\(index % 4)"
            try workspace.apply(.property(.set(path: path, key: key, value: .text(value))))
            #expect(MarkdownDocument(parsing: try text(workspace, path)).value(for: key) == value)
        }
        let settled = try text(workspace, path)
        for (index, value) in values.enumerated() where index >= values.count - 4 {
            try workspace.apply(.property(.set(path: path, key: "key\(index % 4)", value: .text(value))))
        }
        #expect(try text(workspace, path) == settled)
    }

    // MARK: Keys as the file spells them

    @Test func aCellEditFindsTheKeyWhateverItsLetterCaseQuotesOrPrefix() throws {
        let file = "---\nSeverity: High\n\"Due date\": 2026-01-22\nowner: Ada\ntags:\n  - finding\n---\nbody\n"
        let (workspace, root) = try bench(["Findings/Odd.md": file])
        defer { try? FileManager.default.removeItem(at: root) }
        let odd = "Findings/Odd.md"
        try workspace.apply(.property(.set(path: odd, key: "severity", value: .text("Low"))))
        try workspace.apply(.property(.set(path: odd, key: "Due Date", value: .text("2026-03-01"))))
        try workspace.apply(.property(.set(path: odd, key: "note.owner", value: .text("Priya"))))
        try workspace.apply(.property(.set(path: odd, key: "tag", value: .list(["finding", "retest"]))))
        #expect(try text(workspace, odd) == "---\nSeverity: Low\n\"Due date\": 2026-03-01\nowner: Priya\ntags:\n  - finding\n  - retest\n---\nbody\n")
        // A key the file does not have goes in under the column's own name.
        try workspace.apply(.property(.set(path: odd, key: "note.status", value: .text("Open"))))
        try workspace.apply(.property(.set(path: odd, key: "file.tags", value: .list(["a"]))))
        let after = MarkdownDocument(parsing: try text(workspace, odd))
        #expect(after.keys == ["Severity", "\"Due date\"", "owner", "tags", "status"])
        #expect(after.list(for: "tags") == ["a"])
    }

    @Test func aNewTagKeyIsCalledTags() throws {
        let (workspace, root) = try bench(["Findings/Bare.md": "---\na: 1\n---\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        try workspace.apply(.property(.set(path: "Findings/Bare.md", key: "tag", value: .list(["x"]))))
        #expect(try text(workspace, "Findings/Bare.md") == "---\na: 1\ntags:\n  - x\n---\n")
    }

    // MARK: Undo

    @Test func aCellEditGivesBackWhatPutsItBack() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        func change(_ key: String, _ value: PropertyValue) throws -> CommandResult { try workspace.apply(.property(.set(path: path, key: key, value: value))) }
        let original = Self.finding
        // A text, a list, a key that was not there, and a key that goes.
        let steps: [(String, PropertyValue, String, PropertyValue)] = [
            ("Status", .text("Retest"), "status", .text("Open")),
            ("tag", .list(["x"]), "tags", .list(["finding", "web"])),
            ("brand new", .text("v"), "brand new", .remove),
        ]
        for (column, value, key, before) in steps {
            let result = try change(column, value)
            #expect(result == .changed(path: path, key: key, before: before))
            guard case .changed(let p, let k, let b) = result else { continue }
            try workspace.apply(.property(.set(path: p, key: k, value: b)))
            #expect(try text(workspace, path) == original)
        }
        // A key that goes comes back where it was.
        guard case .changed(let p, "owner", let before) = try change("note.Owner", .remove) else { Issue.record("nothing went"); return }
        try workspace.apply(.property(.set(path: p, key: "owner", value: before)))
        #expect(try text(workspace, path) == original)
        // Nothing changed, nothing to undo.
        #expect(try change("status", .text("Open")) == .none)
    }

    /// A checkbox stays one, and an undo gives back the very bytes.
    @Test func aCheckboxStaysACheckboxAndUndoIsByteForByte() throws {
        let file = "---\na: 1\ndone: true\n\"Due date\": null\nsingle: 'x: y'\nwide: [one, \"two\"]\nnested:\n  deep: 1\nz: 2\n---\nbody\n"
        let odd = "Findings/Odd.md"
        for crlf in [false, true] {
            let original = crlf ? file.replacingOccurrences(of: "\n", with: "\r\n") : file
            let (workspace, root) = try bench([odd: original])
            defer { try? FileManager.default.removeItem(at: root) }
            for (key, value) in [("done", PropertyValue.text("false")), ("Done", .text("later")), ("due date", .text("2026-01-02")), ("single", .text("z")),
                                 ("wide", .list(["three"])), ("nested", .text("flat"))] {
                guard case .changed(let path, let name, let before) = try workspace.apply(.property(.set(path: odd, key: key, value: value))) else {
                    Issue.record("\(key) did not change")
                    continue
                }
                let now = try text(workspace, odd)
                #expect(now != original)
                if value == .text("false") { #expect(now == original.replacingOccurrences(of: "done: true", with: "done: false")) }
                try workspace.apply(.property(.set(path: path, key: name, value: before)))
                #expect(try text(workspace, odd) == original, "\(key)")
            }
            // One that went comes back as it was written, and where it was.
            guard case .changed(let path, let name, let before) = try workspace.apply(.property(.set(path: odd, key: "due date", value: .remove))) else {
                Issue.record("nothing went")
                continue
            }
            try workspace.apply(.property(.set(path: path, key: name, value: before)))
            #expect(try text(workspace, odd) == original)
        }
    }

    /// Somebody changed the lines above meanwhile: a key that comes back never
    /// lands between another key and its items.
    @Test func aKeyThatComesBackNeverSplitsAnother() throws {
        let odd = "Findings/Odd.md"
        for (now, expected) in [
            ("a:\n  - 1\n  - 2\n  - 3\nz: 2", "a:\n  - 1\n  - 2\n  - 3\nz: 2\nk: v"),
            ("", "k: v"), ("a: 1", "a: 1\nk: v"), ("a: 1\nb: 1\nc: 1", "a: 1\nb: 1\nk: v\nc: 1"),
        ] {
            let (workspace, root) = try bench([odd: "---\na: 1\n# mine\nk: v\nz: 2\n---\n"])
            defer { try? FileManager.default.removeItem(at: root) }
            guard case .changed(let path, let name, let before) = try workspace.apply(.property(.set(path: odd, key: "k", value: .remove))) else {
                Issue.record("nothing went")
                continue
            }
            #expect(before == .asWritten(["k: v"], at: 2))
            func lines(_ inner: String) -> String { "---\n" + (inner.isEmpty ? "" : inner + "\n") + "---\n" }
            try Data(lines(now).utf8).write(to: workspace.vault.url(forRelativePath: odd))
            try workspace.apply(.property(.set(path: path, key: name, value: before)))
            #expect(try text(workspace, odd) == lines(expected))
        }
    }

    /// Lines from a file go back under their own key and nowhere else.
    @Test func linesAsWrittenCanNotAddAnything() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        for lines in [[], ["status: a", "private: false"], ["owner: a"], ["status: a", "---"], ["status: a\nowner: b"], ["# note", "status: a"], ["words"]] {
            #expect(throws: PropertyError.badValue, "\(lines)") { try workspace.apply(.property(.set(path: path, key: "status", value: .asWritten(lines)))) }
        }
        #expect(try text(workspace, path) == Self.finding)
    }

    @Test func aTextThatYAMLReadsAsSomethingElseStaysText() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        for value in ["null", "~", "true", "No", "? x", "a"] {
            try workspace.apply(.property(.set(path: path, key: "status", value: .text(value))))
            #expect(MarkdownDocument(parsing: try text(workspace, path)).value(for: "status") == value)
            if value != "a" { #expect(try text(workspace, path).contains("status: \"\(value)\"\n")) }
        }
    }

    @Test func aNewRowNameThatIsTooLongInBytesOrBreaksALinkIsRefused() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let cjk = String(repeating: "漢", count: 100)
        for name in [cjk, "a#b", "a^b", "a[b", "a]b", "a|b"] {
            #expect(throws: PropertyError.badPlace) { try workspace.apply(.property(.create(folder: "Findings", name: name, properties: []))) }
        }
        let fine = try workspace.apply(.property(.create(folder: "Findings", name: String(repeating: "漢", count: 60), properties: [PropertyEntry(key: "note.Severity", value: .text("x"))])))
        guard case .row(let made) = fine else { Issue.record("no row"); return }
        #expect(MarkdownDocument(parsing: try text(workspace, made)).value(for: "Severity") == "x")
    }
}

/// True once.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
}
