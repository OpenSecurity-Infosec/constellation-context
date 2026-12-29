@testable import ContextVault
import Foundation
import os
import Testing

@Suite struct ObsidianConnectorTests {
    @Test func indexedVaultScaleAndExternalChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for n in 0..<693 {
            try ("# Note \(n)\n" + String(repeating: "searchable body ", count: 100)).write(
                to: root.appendingPathComponent("Note-\(n).md"), atomically: true, encoding: .utf8)
        }
        let c = ObsidianConnector(id: "scale", displayName: "Scale", root: root)
        let clock = ContinuousClock()
        let cold = clock.now
        #expect(try await c.list().count == 693)
        let coldTime = cold.duration(to: clock.now)
        let warm = clock.now
        #expect(try await c.search("searchable").count == 693)
        print("693-note fixture: cold \(coldTime), warm search \(warm.duration(to: clock.now))")
        try "replacement needle".write(to: root.appendingPathComponent("Note-0.md"), atomically: true, encoding: .utf8)
        #expect(try await c.search("needle").count == 1)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Note-0.md"))
        #expect(try await c.list().count == 692)
        #expect(try await c.search("needle").isEmpty)
    }

    /// The Library makes one for each linked folder on the main thread, and a
    /// drive that is gone can take minutes to say where a folder is.
    @Test func makingOneAsksNoDisk() async throws {
        let (_, root) = try fixture()
        let link = root.appendingPathComponent("link")
        defer { try? FileManager.default.removeItem(at: root) }
        let connector = ObsidianConnector(id: "obs", displayName: "Notes", root: link)
        // It is only looked for now.
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("Projects"))
        #expect(connector.folder == root.appendingPathComponent("Projects").resolvingSymlinksInPath())
        #expect(try await connector.list().map(\.ref.noteID) == ["Alpha/Plan.md"])
    }

    /// A small Obsidian-style vault: config, nested notes, attachments,
    /// frontmatter with comments and wikilinks, and Obsidian's trash.
    func fixture() throws -> (ObsidianConnector, URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ctx-obsidian-\(UUID().uuidString)", isDirectory: true)
        for dir in [".obsidian", ".trash", "Projects/Alpha", "attachments"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        let files: [String: String] = [
            ".obsidian/app.json": #"{"newFileLocation":"folder","newFileFolderPath":"Inbox"}"#,
            ".obsidian/workspace.json": "{}",
            ".trash/Old.md": "trashed",
            "Home.md": "---\ntags: [home]\n# keep this comment\naliases:\n  - Start\n---\n# Home\n\nSee [[Projects/Alpha/Plan]] and ![[diagram.png]].\r\n",
            "Projects/Alpha/Plan.md": "Plan body #alpha\n",
            "attachments/diagram.png": "PNG",
        ]
        for (path, text) in files {
            try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        return (ObsidianConnector(id: "obs", displayName: "Notes", root: root), root)
    }

    /// Path → (contents, modification date) for every file, hidden included.
    func snapshot(_ root: URL) -> [String: (Data, Date?)] {
        var out: [String: (Data, Date?)] = [:]
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        while let url = walker?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let rel = String(url.standardizedFileURL.resolvingSymlinksInPath().path
                .dropFirst(root.standardizedFileURL.resolvingSymlinksInPath().path.count + 1))
            out[rel] = ((try? Data(contentsOf: url)) ?? Data(),
                        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        }
        return out
    }

    @Test func passesConnectorConformance() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-obsidian-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await checkConnectorConformance(ObsidianConnector(id: "obs", displayName: "Empty", root: root), app: SourceApp(
            write: { ref, body, date in
                let file = root.appendingPathComponent(ref.noteID)
                try Data(body.utf8).write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            },
            delete: { try FileManager.default.removeItem(at: root.appendingPathComponent($0.noteID)) }))
        #expect(snapshot(root).isEmpty, "nothing is left beside the note")
    }

    // MARK: - Writing only over what was read

    private static let plan = VaultNoteRef(vaultID: "obs", noteID: "Projects/Alpha/Plan.md")

    /// The plan as read, with something typed.
    private func typed(_ c: ObsidianConnector) async throws -> VaultNote {
        var note = try await c.read(Self.plan)
        note.document.body += "typed\n"
        return note
    }

    private func refusal(_ c: ObsidianConnector, _ note: VaultNote) async -> VaultError? {
        do { try await c.write(note) } catch { return error as? VaultError }
        return nil
    }

    enum Instead: CaseIterable { case folder, linkOut, linkToAnother, linkToTheSame, linkIntoHidden, folderLinkIntoHidden, unreadable, notText }

    /// What stands in the note's place now is not the note.
    @Test(arguments: Instead.allCases) func whatTookThePlaceOfANoteStays(_ instead: Instead) async throws {
        let (c, root) = try fixture(), fm = FileManager.default, file = root.appendingPathComponent(Self.plan.noteID)
        let outside = fm.temporaryDirectory.appendingPathComponent("ctx-outside-\(UUID().uuidString).md")
        defer { for url in [root, outside] { try? fm.removeItem(at: url) } }
        let note = try await typed(c)
        try fm.removeItem(at: file)
        func link(_ url: URL, _ text: String) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try fm.createSymbolicLink(at: file, withDestinationURL: url)
        }
        switch instead {
        case .folder: try fm.createDirectory(at: file, withIntermediateDirectories: true)
        case .linkOut: try link(outside, "Plan body #alpha\n")
        case .linkToAnother: try link(root.appendingPathComponent("Other.md"), "Other\n")
        case .linkToTheSame: try link(root.appendingPathComponent("Moved.md"), "Plan body #alpha\n")
        case .linkIntoHidden: try link(root.appendingPathComponent(".trash/Plan.md"), "Plan body #alpha\n")
        case .folderLinkIntoHidden:
            try fm.removeItem(at: file.deletingLastPathComponent())
            try Data("Plan body #alpha\n".utf8).write(to: root.appendingPathComponent(".trash/Plan.md"))
            try fm.createSymbolicLink(at: file.deletingLastPathComponent(), withDestinationURL: root.appendingPathComponent(".trash"))
        case .unreadable:
            try Data("Plan body #alpha\n".utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        case .notText: try Data([0xFF, 0xFE, 0x00]).write(to: file)
        }
        let before = snapshot(root).mapValues(\.0), there = try? Data(contentsOf: outside)
        #expect(await refusal(c, note) != nil)
        #expect(snapshot(root).mapValues(\.0) == before && (try? Data(contentsOf: outside)) == there)
        let isLink = [Instead.linkOut, .linkToAnother, .linkToTheSame, .linkIntoHidden].contains(instead)
        #expect(((try? fm.destinationOfSymbolicLink(atPath: file.path)) != nil) == isLink)
    }

    @Test func aFolderThatIsAwayIsNotADeletedNote() async throws {
        let (c, root) = try fixture()
        let note = try await typed(c)
        try FileManager.default.removeItem(at: root)
        if case .unavailable? = await refusal(c, note) {} else { Issue.record("it says the note is gone") }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    /// Another program saves between the look and the write, once or twice.
    @Test(arguments: [["other\n"], ["other\n", "later\n"], ["other\n", "later\n", "latest\n"]]) func aSaveInTheSameMomentStays(_ saves: [String]) async throws {
        var (c, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let left = OSAllocatedUnfairLock(initialState: saves)
        c.swap = { draft, file in
            if let next = left.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { try? Data(next.utf8).write(to: file, options: .atomic) }
            return VaultFile.swap(draft, file)
        }
        let before = Set(snapshot(root).keys)
        #expect(await refusal(c, try await typed(c)) == .conflict)
        #expect(try String(contentsOf: root.appendingPathComponent(Self.plan.noteID), encoding: .utf8) == saves.last)
        #expect(Set(snapshot(root).keys) == before)
    }

    @Test func deletedOrMadeAFolderInTheSameMoment() async throws {
        for isFolder in [false, true] {
            var (c, root) = try fixture()
            defer { try? FileManager.default.removeItem(at: root) }
            let isDone = OSAllocatedUnfairLock(initialState: false)
            c.swap = { draft, file in
                if !isDone.withLock({ let was = $0; $0 = true; return was }) {
                    try? FileManager.default.removeItem(at: file)
                    if isFolder { try? FileManager.default.createDirectory(at: file, withIntermediateDirectories: true) }
                }
                return VaultFile.swap(draft, file)
            }
            #expect(await refusal(c, try await typed(c)) == (isFolder ? .conflict : .notFound))
            var isDirectory: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(Self.plan.noteID).path, isDirectory: &isDirectory) == isFolder)
            #expect(isDirectory.boolValue == isFolder)
            #expect(snapshot(root).keys.allSatisfy { !$0.hasSuffix(VaultFile.ending) })
        }
    }

    @Test func aDiskThatCannotSwapStillChecks() async throws {
        var (c, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        c.swap = { _, _ in ENOTSUP }
        let old = try await typed(c), before = Set(snapshot(root).keys)
        #expect(await refusal(c, old) == nil)
        #expect(try String(contentsOf: root.appendingPathComponent(Self.plan.noteID), encoding: .utf8) == "Plan body #alpha\ntyped\n")
        c.swap = { _, file in
            try? Data("other\n".utf8).write(to: file)
            return ENOTSUP
        }
        #expect(await refusal(c, try await typed(c)) == .conflict)
        #expect(try String(contentsOf: root.appendingPathComponent(Self.plan.noteID), encoding: .utf8) == "other\n")
        #expect(Set(snapshot(root).keys) == before)
    }

    /// The first bytes, how letters are composed, and what the Mac knows about the file.
    @Test func aSaveKeepsWhatIsNotText() async throws {
        let (c, root) = try fixture(), file = root.appendingPathComponent(Self.plan.noteID)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0xEF, 0xBB, 0xBF] + Array("caf\u{E9}\n".utf8)).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        #expect(setxattr(file.path, "app.sample.mark", "x", 1, 0, 0) == 0)
        var note = try await c.read(Self.plan)
        #expect(note.document.text == "caf\u{E9}\n")
        // To Swift these are the same text; in the file they aren't.
        note.document = MarkdownDocument(parsing: "cafe\u{301}\n")
        try await c.write(note)
        #expect(try Data(contentsOf: file) == Data([0xEF, 0xBB, 0xBF] + Array("cafe\u{301}\n".utf8)))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o640)
        #expect(getxattr(file.path, "app.sample.mark", nil, 0, 0, 0) == 1)
    }

    @Test func listsNotesButNotHiddenFoldersOrAttachments() async throws {
        let (c, _) = try fixture()
        let ids = try await c.list().map(\.ref.noteID).sorted()
        #expect(ids == ["Home.md", "Projects/Alpha/Plan.md"])
        let plan = try await c.read(VaultNoteRef(vaultID: "obs", noteID: "Projects/Alpha/Plan.md"))
        #expect(plan.title == "Plan", "file name is the title, as in Obsidian")
    }

    @Test func readsFrontmatterTagsAndLinksUntouched() async throws {
        let (c, root) = try fixture()
        let home = try await c.read(VaultNoteRef(vaultID: "obs", noteID: "Home.md"))
        let raw = try String(contentsOf: root.appendingPathComponent("Home.md"), encoding: .utf8)
        #expect(home.document.text == raw)
        #expect(home.document.list(for: "aliases") == ["Start"])
        #expect(home.document.tags == ["home"])
        #expect(home.document.body.contains("[[Projects/Alpha/Plan]]"))
    }

    @Test func editsTouchOnlyTheEditedFile() async throws {
        let (c, root) = try fixture()
        let before = snapshot(root)
        var home = try await c.read(VaultNoteRef(vaultID: "obs", noteID: "Home.md"))
        home.document.setList(["home", "context"], for: "tags")
        try await c.write(home)
        let after = snapshot(root)
        #expect(Set(after.keys) == Set(before.keys), "no files created or removed")
        for (path, value) in before where path != "Home.md" {
            #expect(after[path]?.0 == value.0, "\(path) contents unchanged")
            #expect(after[path]?.1 == value.1, "\(path) not rewritten")
        }
        let text = try String(contentsOf: root.appendingPathComponent("Home.md"), encoding: .utf8)
        #expect(text.contains("# keep this comment"))
        #expect(text.hasSuffix("![[diagram.png]].\r\n"), "body bytes and CRLF kept")
    }

    @Test func unchangedWriteDoesNotTouchTheFile() async throws {
        let (c, root) = try fixture()
        let before = snapshot(root)["Home.md"]?.1
        let home = try await c.read(VaultNoteRef(vaultID: "obs", noteID: "Home.md"))
        try await c.write(home)
        #expect(snapshot(root)["Home.md"]?.1 == before)
    }

    @Test func editsAfterAnotherAppChangedTheFileConflict() async throws {
        let (c, root) = try fixture()
        var plan = try await c.read(VaultNoteRef(vaultID: "obs", noteID: "Projects/Alpha/Plan.md"))
        let url = root.appendingPathComponent("Projects/Alpha/Plan.md")
        try "Obsidian edit\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: url.path)
        plan.document.body = "Context edit\n"
        await #expect(throws: VaultError.conflict) { try await c.write(plan) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "Obsidian edit\n")
    }

    @Test func refusesPathsOutsideTheVaultOrInHiddenFolders() async throws {
        let (c, _) = try fixture()
        for id in ["../escape.md", ".obsidian/app.json", ".trash/Old.md", "Projects/../../x.md", "attachments/diagram.png", ""] {
            await #expect(throws: VaultError.notFound, "\(id)") {
                _ = try await c.read(VaultNoteRef(vaultID: "obs", noteID: id))
            }
        }
    }

    @Test func onlyANoteThatIsReallyGoneIsNotFound() async throws {
        let (c, root) = try fixture(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        func problem(_ connector: ObsidianConnector) async -> VaultError? {
            do { _ = try await connector.read(VaultNoteRef(vaultID: "obs", noteID: "Projects/Alpha/Plan.md")) } catch { return error as? VaultError }
            return nil
        }
        func isUnavailable(_ error: VaultError?) -> Bool { if case .unavailable = error { true } else { false } }
        // Its disk is not there. Also for one that is made meanwhile.
        let away = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-away")
        try fm.moveItem(at: root, to: away)
        #expect(await isUnavailable(problem(c)))
        #expect(await isUnavailable(problem(ObsidianConnector(id: "obs", displayName: "Notes", root: root))))
        try fm.moveItem(at: away, to: root)
        #expect(await problem(c) == nil)
        // There, but it can't be read.
        let plan = root.appendingPathComponent("Projects/Alpha/Plan.md")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: plan.path)
        #expect(await isUnavailable(problem(c)))
        try fm.removeItem(at: plan)
        #expect(await problem(c) == .notFound)
        try fm.removeItem(at: root.appendingPathComponent("Projects"))
        #expect(await problem(c) == .notFound)
    }

    @Test func newNotesGoWhereObsidianSaysAndConfigIsUntouched() async throws {
        let (c, root) = try fixture()
        let config = snapshot(root).filter { $0.key.hasPrefix(".obsidian") }
        let note = try await c.create(title: "Idea: fast notes?", body: "body\n")
        #expect(note.ref.noteID == "Inbox/Idea fast notes.md")
        #expect(note.title == "Idea fast notes")
        let after = snapshot(root).filter { $0.key.hasPrefix(".obsidian") }
        #expect(after.mapValues(\.0) == config.mapValues(\.0))
    }

    @Test func searchRanksTitleMatchesFirst() async throws {
        let (c, _) = try fixture()
        let hits = try await c.search("plan")
        #expect(hits.first?.ref.noteID == "Projects/Alpha/Plan.md")
        #expect(hits.map(\.ref.noteID).contains("Home.md"), "body mention also found")
    }

    @Test func searchPreservesCanonicalUnicodeAndLiteralPunctuation() async throws {
        let (c, _) = try fixture()
        let note = try await c.create(title: "CAFÉ", body: "A cafe\u{301} and [[target]] 计划")
        #expect(try await c.search("cafe\u{301}").first?.ref == note.ref)
        #expect(try await c.search("[[target]]").first?.ref == note.ref)
        #expect(try await c.search("计划").first?.ref == note.ref)
    }

    @Test func missingFolderIsReportedNotCrashed() async throws {
        let c = ObsidianConnector(id: "gone", displayName: "Gone", root: URL(fileURLWithPath: "/tmp/ctx-missing-\(UUID().uuidString)"))
        await #expect(throws: VaultError.self) { _ = try await c.list() }
    }
}
