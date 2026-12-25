import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Every way a person's text gets into a file, with another program there too.
@Suite struct SavesTests {
    private final class Box<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private struct Bench {
        let vault = tempVault(), workspace: Workspace, store: NoteStore, id: UUID, url: URL

        init(_ text: String) throws {
            workspace = Workspace(vault: vault)
            store = workspace.store(for: .scratch)
            guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: text)) else { throw WorkspaceError.noSuchNote }
            self.id = id
            url = try #require(store.fileURL(id: id))
        }

        func all(_ folder: URL? = nil) throws -> [String] {
            try FileManager.default.contentsOfDirectory(at: folder ?? vault.scratch, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent != ".DS_Store" }.map { try String(contentsOf: $0, encoding: .utf8) }
        }
        func done() { try? FileManager.default.removeItem(at: vault.root) }
    }

    /// A swap with `saves` coming one by one right after it.
    private static func swapping(_ saves: [String]) -> @Sendable (URL, URL) -> Int32 {
        let left = Box(saves)
        return { draft, file in
            let result = VaultFile.swap(draft, file)
            if !left.value.isEmpty { try? Data(left.value.removeFirst().utf8).write(to: file, options: .atomic) }
            return result
        }
    }

    // MARK: - 1. A save right after ours

    @Test func aSaveRightAfterOursIsJoined() throws {
        let b = try Bench("one\ntwo\nthree\nfour\n")
        defer { b.done() }
        b.store.swap = Self.swapping(["one other\ntwo\nthree\nfour\n", "one other\ntwo\nthree\nfour more\n"])
        b.store.stage(id: b.id, text: "one\ntwo\nthree typed\nfour\n")
        b.store.flush()
        #expect(read(b.url) == "one other\ntwo\nthree typed\nfour more\n")
        b.store.reloadFromDisk()
        #expect(b.store.note(id: b.id)?.text == read(b.url))
        #expect(try b.all().count == 1)
    }

    @Test func aSaveRightAfterOursOnTheSameWords() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.store.swap = Self.swapping(["one other\ntwo\n"])
        b.store.stage(id: b.id, text: "one typed\ntwo\n")
        b.store.flush()
        #expect(try b.all().sorted() == ["one other\ntwo\n", "one typed\ntwo\n"])
        #expect(read(b.url) == "one typed\ntwo\n")
    }

    /// It has just emptied the file and goes on writing.
    @Test func aFileEmptiedRightAfterOurs() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.store.swap = Self.swapping([""])
        b.store.stage(id: b.id, text: "one typed\ntwo\n")
        b.store.flush()
        #expect(b.store.isUnsaved(id: b.id))
        try Data("one\ntwo other\n".utf8).write(to: b.url)
        b.store.flush()
        #expect(read(b.url) == "one typed\ntwo other\n")
    }

    // MARK: - 2. Replacing a note that is being typed in

    @Test func aReplacedNoteKeepsWhatIsBeingTyped() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        try b.workspace.apply(.stageText(.scratch, id: b.id, text: "one typed\ntwo\n"))
        try b.workspace.apply(.setText(.scratch, id: b.id, text: "one\ntwo new\n"))
        #expect(read(b.url) == "one typed\ntwo new\n")
        #expect(b.store.note(id: b.id)?.text == "one typed\ntwo new\n")
    }

    @Test func aReplacementOfTheTypedWordsIsRefused() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        try b.workspace.apply(.stageText(.scratch, id: b.id, text: "one typed\ntwo\n"))
        #expect(throws: (any Error).self) { try b.workspace.apply(.setText(.scratch, id: b.id, text: "one new\ntwo\n")) }
        #expect(b.store.note(id: b.id)?.text == "one typed\ntwo\n")
        b.store.flush()
        #expect(try b.all() == ["one typed\ntwo\n"])
        // Saved, it is there for all to read, and can be replaced.
        try b.workspace.apply(.setText(.scratch, id: b.id, text: "one new\ntwo\n"))
        #expect(try b.all() == ["one new\ntwo\n"])
    }

    /// Commands that build on the typing itself.
    @Test func changesToTheTypedTextGoThrough() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        try b.workspace.apply(.stageText(.scratch, id: b.id, text: "one typd\n"))
        try b.workspace.apply(.replace(.scratch, id: b.id, range: NSRange(location: 4, length: 4), with: "typed"))
        #expect(read(b.url) == "one typed\n")
        try b.workspace.apply(.stageText(.scratch, id: b.id, text: "one typed on"))
        try b.workspace.apply(.append(.scratch, id: b.id, text: "end"))
        #expect(read(b.url) == "one typed on\nend")
    }

    // MARK: - 3. Project documents

    @Test func aDocumentIsNotWrittenOverUnseen() throws {
        let b = try Bench("x")
        defer { b.done() }
        try b.workspace.apply(.createProject(name: "Sample"))
        let docs = b.workspace.project("Sample").docs, url = docs.appendingPathComponent("Doc.md")
        try Data("one\ntwo other\n".utf8).write(to: url)
        try b.workspace.apply(.writeDocument(project: "Sample", fileName: "Doc.md", text: "one typed\ntwo\n"))
        #expect(try b.all(docs).sorted() == ["one\ntwo other\n", "one typed\ntwo\n"])
        #expect(read(url) == "one typed\ntwo\n")
    }

    private func document(_ b: Bench, _ text: String) throws -> (docs: URL, url: URL) {
        try b.workspace.apply(.createProject(name: "Sample"))
        let docs = b.workspace.project("Sample").docs, url = docs.appendingPathComponent("Doc.md")
        try Data(text.utf8).write(to: url)
        return (docs, url)
    }

    @Test func aDocumentSavedByTwoIsJoined() throws {
        let b = try Bench("x")
        defer { b.done() }
        let (docs, url) = try document(b, "one\ntwo\nthree\nfour\n")
        func write(_ text: String) throws {
            try b.workspace.apply(.writeDocument(project: "Sample", fileName: "Doc.md", text: text, base: "one\ntwo\nthree\nfour\n"))
        }
        // Before we look, and right after our swap.
        try Data("one other\ntwo\nthree\nfour\n".utf8).write(to: url)
        b.workspace.swap = Self.swapping(["one other\ntwo\nthree\nfour more\n"])
        try write("one\ntwo\nthree typed\nfour\n")
        #expect(try b.all(docs) == ["one other\ntwo\nthree typed\nfour more\n"])
        // On the same words both are kept, once.
        for _ in 0..<2 {
            try Data("one\ntwo\nthree again\nfour\n".utf8).write(to: url)
            try write("one\ntwo\nthree typed\nfour\n")
        }
        #expect(try b.all(docs).sorted() == ["one\ntwo\nthree again\nfour\n", "one\ntwo\nthree typed\nfour\n"])
    }

    @Test func anotherNoteInTheVaultIsJoined() async throws {
        let b = try Bench("x")
        defer { b.done() }
        let url = b.vault.root.appendingPathComponent("Other.md")
        try Data("one\ntwo\nthree\n".utf8).write(to: url)
        let ref = VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: "Other.md")
        var note = try await b.workspace.baseConnector.read(ref)
        note.document = MarkdownDocument(parsing: "one\ntwo\nthree typed\n")
        b.workspace.swap = Self.swapping(["one other\ntwo\nthree\n"])
        _ = try await b.workspace.apply(BaseVaultCommand.write(note, base: "one\ntwo\nthree\n"))
        #expect(read(url) == "one other\ntwo\nthree typed\n")
    }

    /// After a crash in the middle of a save.
    @Test func whatACrashLeftOfADocumentIsTakenUp() throws {
        let b = try Bench("x")
        defer { b.done() }
        let (docs, url) = try document(b, "one\n")
        try Data("one other\n".utf8).write(to: docs.appendingPathComponent(".Doc.99999999.0000.1.context-save"))
        try b.workspace.apply(.writeDocument(project: "Sample", fileName: "Doc.md", text: "one typed\n", base: "one\n"))
        #expect(try b.all(docs).sorted() == ["one other\n", "one typed\n"])
        #expect(read(url) == "one typed\n")
    }

    /// An AI's edit goes in whole or not at all; the other save stays.
    @Test(arguments: [["one other\ntwo\n"], ["one other\ntwo\n", "one later\ntwo\n"]]) func anAIsEditNeverWritesOverAnother(saves: [String]) throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        let left = Box(saves), file = b.url
        let swap: @Sendable (URL, URL) -> Int32 = { draft, url in
            if !left.value.isEmpty { try? Data(left.value.removeFirst().utf8).write(to: file, options: .atomic) }
            return VaultFile.swap(draft, url)
        }
        #expect(!FileSave.replace(Data("one\ntwo\n".utf8), with: Data("one\nTWO\n".utf8), at: file, hidden: .onlyPrivate, swap: swap))
        #expect(read(file) == saves[saves.count - 1])
        // The second was put over the edit, and says nothing of the first.
        #expect(try b.all().sorted() == saves.sorted())
        #expect(FileSave.replace(Data(saves[saves.count - 1].utf8), with: Data("one\nTWO\n".utf8), at: file, hidden: .onlyPrivate, swap: swap))
        #expect(read(file) == "one\nTWO\n")
    }

    /// The other save comes right after the swap.
    @Test func anAIsEditThatIsWrittenOverSaysSo() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        #expect(!FileSave.replace(Data("one\ntwo\n".utf8), with: Data("one\nTWO\n".utf8), at: b.url, hidden: .onlyPrivate, swap: Self.swapping(["one other\ntwo\n"])))
        #expect(try b.all() == ["one other\ntwo\n"])
    }

    @Test func whatACrashLeftIsTakenUpWhenTheVaultOpens() throws {
        let b = try Bench("x")
        defer { b.done() }
        let (docs, url) = try document(b, "---\nprivate: true\n---\none\n")
        for (name, text) in [("1", "one other\n"), ("2", "one other\n"), ("3", try #require(read(url)))] {
            try Data(text.utf8).write(to: docs.appendingPathComponent(".Doc.99999999.0000.\(name).context-save"))
        }
        let before = FileStamp(of: url)
        _ = Workspace(vault: b.vault)
        #expect(FileStamp(of: url) == before)
        #expect(try b.all(docs).count == 2)
        #expect(read(docs.appendingPathComponent("Doc (conflict).md")) == "---\nprivate: true\n---\none other\n")
    }

    // MARK: - Bytes

    /// Swift calls both spellings of é equal; they are different files.
    @Test(arguments: [("caf\u{E9}\n", "cafe\u{301}\n"), ("cafe\u{301}\n", "caf\u{E9}\n")]) func anotherSpellingIsAChange(old: String, new: String) throws {
        let b = try Bench(old)
        defer { b.done() }
        b.store.stage(id: b.id, text: new)
        b.store.flush()
        #expect(try Data(contentsOf: b.url) == Data(new.utf8))
    }

    @Test(arguments: ["", "\u{FEFF}"]) func aByteOrderMarkIsNeverAdded(mark: String) throws {
        let b = try Bench("one\n")
        defer { b.done() }
        try Data((mark + "one\n").utf8).write(to: b.url)
        b.store.reloadFromDisk()
        for text in ["one a\n", "one ab\n", "one abc\n"] {
            b.store.stage(id: b.id, text: "\u{FEFF}" + text)
            b.store.flush()
            #expect(try Data(contentsOf: b.url) == Data((mark + text).utf8))
        }
    }

    /// Opened, handed back as it was, and closed.
    @Test(arguments: ["cafe\u{301}\n", "caf\u{E9}\n", "\u{FEFF}one\n", "\u{FEFF}\u{FEFF}one\n", "one\r\ntwo\r\n"]) func openingWritesNothing(text: String) throws {
        let b = try Bench("x")
        defer { b.done() }
        try Data(text.utf8).write(to: b.url)
        b.store.reloadFromDisk()
        let before = FileStamp(of: b.url)
        b.store.stage(id: b.id, text: try #require(b.store.note(id: b.id)).text)
        b.store.flush()
        b.store.reloadFromDisk()
        #expect(FileStamp(of: b.url) == before)
        #expect(try Data(contentsOf: b.url) == Data(text.utf8))
    }

    // MARK: - 4. Links

    @Test func aLinkInTheVaultIsWrittenThrough() throws {
        let b = try Bench("x")
        defer { b.done() }
        let real = b.vault.root.appendingPathComponent("Real.md"), link = b.vault.scratch.appendingPathComponent("Link.md")
        try Data("one\ntwo\n".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        b.store.reloadFromDisk()
        let id = try #require(b.store.liveNotes.first { $0.text.hasPrefix("one") }).id
        b.store.stage(id: id, text: "one typed\ntwo\n")
        try Data("one\ntwo other\n".utf8).write(to: real)
        b.store.flush()
        #expect(read(real) == "one typed\ntwo other\n")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(!b.store.isUnsaved(id: id))
    }

    @Test func aLinkOutOfTheVaultIsNeverFollowed() throws {
        let b = try Bench("x")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).md")
        defer { b.done(); try? FileManager.default.removeItem(at: outside) }
        let link = b.vault.scratch.appendingPathComponent("Link.md")
        try Data("one\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        b.store.reloadFromDisk()
        let id = try #require(b.store.liveNotes.first { $0.text == "one\n" }).id
        for text in ["one typed\n", "one typed on\n", "one typed on and on\n"] {
            b.store.stage(id: id, text: text)
            b.store.flush()
            b.store.reloadFromDisk()
            #expect(b.store.takeOutsideChange(id: id) == .readOnly)
            #expect(b.store.note(id: id)?.text == text)
            // One copy, which keeps up.
            let copies = try FileManager.default.contentsOfDirectory(atPath: b.vault.scratch.path).filter { $0.contains("(conflict)") }
            #expect(copies == ["Link (conflict).md"])
            #expect(read(b.vault.scratch.appendingPathComponent("Link (conflict).md")) == text)
        }
        #expect(read(outside) == "one\n")
        #expect(read(link) == "one\n")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }
}
