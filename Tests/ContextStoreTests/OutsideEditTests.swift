import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

@Suite struct OutsideEditTests {
    /// A store with one saved note. Outside edits go straight to its file and
    /// keep its date, so only the bytes can give them away.
    private struct Bench {
        let vault = tempVault()
        let store: NoteStore
        let id: UUID
        let url: URL

        init(_ text: String) throws {
            store = NoteStore(vault: vault)
            id = store.create(text: text).id
            url = try #require(store.fileURL(id: id))
        }

        func outside(_ text: String) throws { try outside(Data(text.utf8)) }

        func outside(_ data: Data) throws {
            let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            try data.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: try #require(date)], ofItemAtPath: url.path)
        }

        func type(_ text: String) { store.stage(id: id, text: text) }
        func bytes() throws -> Data { try Data(contentsOf: url) }
        func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: vault.scratch.path).sorted() }
        func done() { try? FileManager.default.removeItem(at: vault.root) }
    }

    @Test func editToAnotherParagraphIsMerged() throws {
        let b = try Bench("one\n\ntwo\n\nthree\n")
        defer { b.done() }
        b.type("one\n\ntwo\n\nthree typed\n")
        try b.outside("one outside\n\ntwo\n\nthree\n")
        b.store.flush()
        #expect(try b.bytes() == Data("one outside\n\ntwo\n\nthree typed\n".utf8))
        #expect(try b.files().count == 1)
        #expect(b.store.takeOutsideChange(id: b.id) == .merged)
        #expect(b.store.takeOutsideChange(id: b.id) == nil)

        // The editor still shows only its own text and goes on typing. That
        // must not take the outside edit back out.
        #expect(b.store.note(id: b.id)?.text == "one\n\ntwo\n\nthree typed\n")
        b.type("one\n\ntwo\n\nthree typed more\n")
        b.store.flush()
        #expect(try b.bytes() == Data("one outside\n\ntwo\n\nthree typed more\n".utf8))
        #expect(b.store.takeOutsideChange(id: b.id) == nil)

        #expect(b.store.reloadFromDisk())
        #expect(b.store.note(id: b.id)?.text == "one outside\n\ntwo\n\nthree typed more\n")
        #expect(!b.store.reloadFromDisk())
    }

    @Test func sameLineKeepsBothVersions() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.type("one typed\ntwo\n")
        try b.outside("one outside\ntwo\n")
        b.store.flush()
        #expect(try b.bytes() == Data("one typed\ntwo\n".utf8))
        let names = try b.files()
        #expect(names.count == 2)
        guard case .keptBoth(copy: let copy?)? = b.store.takeOutsideChange(id: b.id) else { Issue.record("Expected a copy"); return }
        #expect(b.store.note(id: copy)?.text == "one outside\ntwo\n")
        let url = try #require(b.store.fileURL(id: copy))
        #expect(url.lastPathComponent == b.url.deletingPathExtension().lastPathComponent + " (conflict).md")
        #expect(try Data(contentsOf: url) == Data("one outside\ntwo\n".utf8))
        // A normal note in the pad, below the person's own, also when reopened.
        #expect(b.store.liveNotes.map(\.id) == [b.id, copy])
        #expect(NoteStore(vault: b.vault).liveNotes.map(\.id) == [b.id, copy])
        // Once is enough.
        b.type("one typed again\ntwo\n")
        b.store.flush()
        #expect(try b.files() == names)
    }

    @Test func reloadWithUnsavedTypingMergesAndKeepsTheCopyListed() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.type("one typed\ntwo\n")
        try Data("one\ntwo outside\n".utf8).write(to: b.url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: b.url.path)
        #expect(b.store.reloadFromDisk())
        #expect(b.store.note(id: b.id)?.text == "one typed\ntwo outside\n")

        b.type("one again\ntwo outside\n")
        try Data("one clash\ntwo outside\n".utf8).write(to: b.url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(9)], ofItemAtPath: b.url.path)
        b.store.reloadFromDisk()
        #expect(Set(b.store.liveNotes.map(\.text)) == ["one again\ntwo outside\n", "one clash\ntwo outside\n"])
    }

    @Test func typingComesBackWhenTheFileWasDeleted() throws {
        for reload in [false, true] {
            let b = try Bench("one")
            defer { b.done() }
            b.type("one typed")
            try FileManager.default.removeItem(at: b.url)
            if reload { b.store.reloadFromDisk() } else { b.store.flush() }
            #expect(try b.bytes() == Data("one typed".utf8))
            #expect(try b.files().count == 1)
            #expect(NoteStore(vault: b.vault).note(id: b.id)?.text == "one typed")
        }
    }

    @Test func frontMatterChangedOutsideIsKept() throws {
        let b = try Bench("---\ntags: [a]\nodd :   value\n---\n# Title\n\nBody [[Link]]\n")
        defer { b.done() }
        b.type("---\ntags: [a]\nodd :   value\n---\n# Title\n\nBody [[Link]] typed\n")
        try b.outside("---\ntags: [a, b]\nodd :   value\nnew: yes\n---\n# Title\n\nBody [[Link]]\n")
        b.store.flush()
        #expect(try b.bytes() == Data("---\ntags: [a, b]\nodd :   value\nnew: yes\n---\n# Title\n\nBody [[Link]] typed\n".utf8))
    }

    @Test func lineEndingsMarksAndAccentsKeepTheirBytes() throws {
        let b = try Bench("x")
        defer { b.done() }
        let start = "\u{FEFF}one\r\ncafe\u{301}\r\nlone\nlast"
        try Data(start.utf8).write(to: b.url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: b.url.path)
        b.store.reloadFromDisk()
        let text = try #require(b.store.note(id: b.id)?.text)
        b.type(text + " typed")
        try b.outside(start.replacingOccurrences(of: "one\r\n", with: "one 👩‍👧\r\nnew\r\n"))
        b.store.flush()
        #expect(try b.bytes() == Data("\u{FEFF}one 👩‍👧\r\nnew\r\ncafe\u{301}\r\nlone\nlast typed".utf8))

        // Only the spelling of é changed outside. It is still a change.
        b.store.reloadFromDisk()
        try Data("caf\u{E9}\n".utf8).write(to: b.url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(9)], ofItemAtPath: b.url.path)
        b.store.reloadFromDisk()
        #expect(b.store.note(id: b.id)?.text.utf8.elementsEqual("caf\u{E9}\n".utf8) == true)
    }

    @Test func aFileThatIsNotTextIsKeptAsItIs() throws {
        let b = try Bench("one")
        defer { b.done() }
        let odd = Data([0xFF, 0xFE, 0x00, 0x41])
        b.type("one typed")
        try b.outside(odd)
        var clock = Date()
        b.store.now = { [clock] in clock }
        b.store.flush()
        #expect(try b.bytes() == odd, "it may still be being written")
        #expect(b.store.isInDoubt)
        clock += NoteStore.moment
        b.store.now = { [clock] in clock }
        b.store.flush()
        #expect(b.store.takeOutsideChange(id: b.id) == .keptBoth(copy: nil))
        let copy = try #require(try b.files().first { $0.contains("(conflict)") })
        #expect(try Data(contentsOf: b.vault.scratch.appendingPathComponent(copy)) == odd)
        #expect(try b.bytes() == Data("one typed".utf8))
    }

    @Test func aFailedSaveKeepsTheTypingForNextTime() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        b.type("one typed\n")
        try b.outside("one outside\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: b.vault.scratch.path)
        b.store.flush()
        #expect(try b.bytes() == Data("one outside\n".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: b.vault.scratch.path)
        b.store.flush()
        #expect(try b.bytes() == Data("one typed\n".utf8))
        #expect(try b.files().count == 2)
    }

    @Test func aLockedFileIsLeftAloneAndTheTypingKept() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        func lock(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: b.url.path) }
        try lock(0o444)
        b.type("one typed\n")
        b.store.flush()
        b.store.flush()
        #expect(try b.bytes() == Data("one\n".utf8))
        #expect(b.store.takeOutsideChange(id: b.id) == .readOnly)
        #expect(b.store.note(id: b.id)?.text == "one typed\n")
        // Also when it changed first: no copies pile up while it is locked.
        try lock(0o644)
        try b.outside("one outside\n")
        try lock(0o444)
        b.store.flush()
        b.store.flush()
        #expect(try b.files().count == 1)
        try lock(0o644)
        b.store.flush()
        #expect(try b.bytes() == Data("one typed\n".utf8))
        #expect(try b.files().count == 2)
        guard case .keptBoth? = b.store.takeOutsideChange(id: b.id) else { Issue.record("Expected a copy"); return }
    }

    /// The outside version that lost, what the person typed, and the copy.
    @Test(arguments: [
        // Only the person's version is private.
        ("---\nodd :   x\ntags: [a]\n---\nout [[b]]\n", "---\nprivate: true\n---\nmine\n",
         "---\nodd :   x\ntags: [a]\nprivate: true\n---\nout [[b]]\n"),
        ("---\r\nprivate: no\r\nkeep: 1\r\n---\r\nout\r\n", "mine #private\n",
         "---\r\nprivate: true\r\nkeep: 1\r\n---\r\nout\r\n"),
        // The same, and the copy has no header, or a broken one.
        ("out cafe\u{301}", "mine #private\n", "---\nprivate: true\n---\nout cafe\u{301}"),
        ("\u{FEFF}out\r\nmore", "mine #private\n", "\u{FEFF}---\r\nprivate: true\r\n---\r\nout\r\nmore"),
        ("---\nopen: 1\nout\n", "mine #private\n", "---\nprivate: true\n---\n---\nopen: 1\nout\n"),
        // Only the outside version, both, neither: byte for byte.
        ("out #private\n", "mine\n", "out #private\n"),
        ("---\ntags: private\n---\nout\n", "mine #private\n", "---\ntags: private\n---\nout\n"),
        ("---\nprivate: false\n---\nout\n", "mine\n", "---\nprivate: false\n---\nout\n"),
        ("out\n", "mine\n", "out\n"),
    ])
    func aCopyIsPrivateWhenEitherVersionIs(outside: String, mine: String, expected: String) throws {
        let b = try Bench("start\n")
        defer { b.done() }
        b.type(mine)
        try b.outside(outside)
        b.store.flush()
        guard case .keptBoth(copy: let copy?)? = b.store.takeOutsideChange(id: b.id) else { Issue.record("Expected a copy"); return }
        let data = try Data(contentsOf: try #require(b.store.fileURL(id: copy)))
        #expect(data == Data(expected.utf8))
        #expect(NotePrivacy.isPrivate(data: data) == (NotePrivacy.isPrivate(text: outside) || NotePrivacy.isPrivate(text: mine)))
        #expect(b.store.note(id: copy)?.text == NoteStore.decode(data))
        // The note has the person's text, and what the outside version has in
        // its header; private when either was.
        b.store.reloadFromDisk()
        let note = try #require(b.store.note(id: b.id)).text
        #expect(MarkdownDocument(parsing: LineEndings.plain(note)).body == MarkdownDocument(parsing: mine).body)
        #expect(!outside.contains("keep: 1") || note.contains("keep: 1"))
        #expect(NotePrivacy.isPrivate(text: note) == (NotePrivacy.isPrivate(text: outside) || NotePrivacy.isPrivate(text: mine)))
        #expect(NoteStore.decode(try b.bytes()) == note)
        #expect(!b.store.reloadFromDisk())
    }

    @Test func untouchedFileIsWrittenAsBefore() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        for text in ["one\r\ntwo", "---\nodd :  x\n---\n[[a]] ![[b.png]]", "cafe\u{301}", "", "one\n"] {
            b.type(text)
            b.store.flush()
            let plain = b.vault.root.appendingPathComponent("plain.md")
            try text.write(to: plain, atomically: true, encoding: .utf8)
            #expect(try b.bytes() == Data(contentsOf: plain))
        }
        #expect(try b.files().count == 1)
        #expect(b.store.takeOutsideChange(id: b.id) == nil)
        #expect(!b.store.reloadFromDisk())
    }

    @Test func typingReadsNoFile() throws {
        let b = try Bench("one")
        defer { b.done() }
        try b.outside("two")
        for i in 0..<100 { b.type("one \(i)") }
        #expect(try b.bytes() == Data("two".utf8))
        #expect(b.store.takeOutsideChange(id: b.id) == nil)
        #expect(try b.files().count == 1)
    }

    @Test func twoStoresSavingInTurnLoseNothing() throws {
        let b = try Bench("A:\n\nmiddle\n\nB:\n")
        defer { b.done() }
        let other = NoteStore(vault: b.vault)
        // Neither reloads, so each only ever sees its own typing.
        var a = "A:\n\nmiddle\n\nB:\n", c = a
        for i in 0..<200 {
            if i % 2 == 0 {
                a = a.replacingOccurrences(of: "\n\nmiddle", with: " a\(i)\n\nmiddle")
                b.type(a)
                b.store.flush()
            } else {
                c = String(c.dropLast()) + " b\(i)\n"
                other.stage(id: b.id, text: c)
                other.flush()
            }
        }
        let evens = (0..<200).filter { $0 % 2 == 0 }.map { " a\($0)" }.joined()
        let odds = (0..<200).filter { $0 % 2 == 1 }.map { " b\($0)" }.joined()
        #expect(try b.bytes() == Data("A:\(evens)\n\nmiddle\n\nB:\(odds)\n".utf8))
        #expect(try b.files().count == 1)
    }

    @Test func twoStoresOnTheSameLineKeepEveryVersion() throws {
        let b = try Bench("start\n")
        defer { b.done() }
        let other = NoteStore(vault: b.vault)
        for i in 0..<20 {
            let store = i % 2 == 0 ? b.store : other
            store.stage(id: b.id, text: "version \(i)\n")
            store.flush()
        }
        let texts = Set(NoteStore(vault: b.vault).liveNotes.map(\.text))
        #expect(texts == Set((0..<20).map { "version \($0)\n" }))
    }
}

@Suite struct LineMergeTests {
    @Test(arguments: [
        ("a\nb\nc\n", "A\nb\nc\n", "a\nb\nC\n", "A\nb\nC\n"),
        ("a\nb\n", "a\nB\n", "a\nB\n", "a\nB\n"),
        ("a\nb\n", "A\nb\n", "a\nB\n", "A\nB\n"),
        ("a\nb\n", "a\nB\n", "a\nnew\nb\n", "a\nnew\nB\n"),
        ("a\nb\n", "b\n", "a\nb\nc\n", "b\nc\n"),
        ("a\nb\nc\n", "x\na\nb\nc\n", "a\nb\nc\ny\n", "x\na\nb\nc\ny\n"),
        ("a\nb\nc\n", "a\nb\nc\n", "", ""),
        // Same line, same place, and a last line that lost its newline.
        ("a\nb\n", "A\nb\n", "AA\nb\n", nil),
        ("a\n", "a\nx\n", "a\ny\n", nil),
        ("a\n", "A\n", "", nil),
        ("", "x", "y", nil),
        ("a\nb\n", "a\nB", "a\nb\nc\n", nil),
    ])
    func merges(base: String, mine: String, theirs: String, expected: String?) {
        #expect(LineMerge.merge(base: base, mine: mine, theirs: theirs) == expected)
        #expect(LineMerge.merge(base: base, mine: theirs, theirs: mine) == expected)
    }
}
