import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

@Suite struct NoteMergeTests {
    func join(_ base: String, _ mine: String, _ theirs: String) -> NoteMerge {
        NoteMerge.join(base: base, mine: mine, theirs: theirs, body: LineMerge.join)
    }

    @Test(arguments: [
        // Each side its own key; the file's order and odd spelling stay.
        ("---\na: 1\nb: 2\n---\nx\n", "---\na: 9\nb: 2\n---\nx\n", "---\nz:  [q]\nb: 3\na: 1\n# note\n---\nx\n", "---\nz:  [q]\nb: 3\na: 9\n---\nx\n"),
        // The same key: the person's.
        ("---\na: 1\n---\n", "---\na: 2\n---\n", "---\na: 3\n---\n", "---\na: 2\n---\n"),
        // Added, with its list, behind the key it follows; and taken out.
        ("---\na: 1\nb: 2\nc: 3\n---\n", "---\na: 1\ntags:\n  - x\n- y\nc: 3\n---\n", "---\na: 1\nb: 2\nc: 4\n---\n", "---\na: 1\ntags:\n  - x\n- y\nc: 4\n---\n"),
        // A header on one side only, or gone.
        ("x\n", "x\ny\n", "---\na: 1\n---\nx\n", "---\na: 1\n---\nx\ny\n"),
        ("x\n", "---\na: 1\n---\nx\n", "---\nb: 1\n---\nx\n", "---\nb: 1\na: 1\n---\nx\n"),
        ("---\na: 1\n---\nx\n", "---\na: 1\n---\nx\ny\n", "x\n", "x\ny\n"),
        ("---\na: 1\n---", "---\na: 1\n---\nx", "---\na: 2\n---", "---\na: 2\n---\nx"),
        // Private on either side, however the other has it.
        ("---\nprivate: false\n---\nx\n", "---\nprivate: true\n---\nx\n", "---\nprivate: no\n---\nx\n", "---\nprivate: true\n---\nx\n"),
        ("x\n", "x #private\n", "X\n", "x #private\n"),
        ("x\n", "xx\n", "x #private\n", "---\nprivate: true\n---\nxx\n"),
        // CRLF stays where the file has it, and so does a byte order mark.
        ("a\nb\nc\n", "a\nbb\nnew\nc\n", "a\r\nb\r\nc\r\n", "a\r\nbb\r\nnew\r\nc\r\n"),
        ("a\r\nb\r\n", "a\r\nb\r\nc", "a\nb\n", "a\nb\nc"),
        ("a\r\nb\nc\nd\n", "a\nb\nc\nD\n", "A\r\nb\nc\nd\n", "A\r\nb\nc\nD\n"),
        ("\u{FEFF}---\na: 1\n---\nx\n", "\u{FEFF}---\na: 1\n---\ny\n", "\u{FEFF}---\na: 2\n---\nx\n", "\u{FEFF}---\na: 2\n---\ny\n"),
    ])
    func joins(base: String, mine: String, theirs: String, expected: String) {
        #expect(join(base, mine, theirs).text.utf8.elementsEqual(expected.utf8), "\(join(base, mine, theirs).text.debugDescription)")
    }

    @Test func onlyNewWordsCountAsLost() {
        #expect(join("one two\n\n", "one TWO\n\n", "one three\n\nfar\n") == NoteMerge(text: "one TWO\n\nfar\n", lost: ["one three"]))
        #expect(join("one two\n", "one TWO\n", "one\n").lost == [])
        #expect(join("one\n", "ONE\n", "").lost == [])
        #expect(NoteMerge.holds("a\r\none three\r\n", ["one three"]))
        #expect(!NoteMerge.holds("a one three\n", ["one three"]))
    }

    @Test func endingsComeBackAsTheyWere() {
        for file in ["a\r\nb\nc\r\nd", "\r\n\r\n", "a\r\n", "a\nb\r\n\r\n"] {
            #expect(LineEndings.restored(LineEndings.plain(file), like: file).utf8.elementsEqual(file.utf8))
        }
        #expect(LineEndings.plain("a\rb\r\r\nc") == "a\rb\r\nc")
    }
}

@Suite struct FollowTests {
    private final class Clock: @unchecked Sendable { var now = Date() }

    /// Another program empties the file, or writes half a letter, then the rest.
    @Test(arguments: [Data(), Data([0xC3])], [false, true])
    func aFileBeingWrittenIsNoChangeYet(half: Data, isTyping: Bool) throws {
        let store = NoteStore(vault: tempVault()), clock = Clock()
        defer { try? FileManager.default.removeItem(at: store.vault.root) }
        store.now = { clock.now }
        let id = store.create(text: "one\ntwo\n").id
        let url = try #require(store.fileURL(id: id))
        if isTyping { store.stage(id: id, text: "one\ntwo typed\n") }
        let text = store.note(id: id)?.text
        try half.write(to: url)
        for _ in 0..<3 { store.reloadFromDisk(); store.flush() }
        #expect(store.note(id: id)?.text == text)
        #expect(try Data(contentsOf: url) == half)
        #expect(store.isInDoubt)
        try Data("ONE\ntwo\n".utf8).write(to: url)
        store.reloadFromDisk()
        #expect(!store.isInDoubt)
        #expect(store.note(id: id)?.text == (isTyping ? "ONE\ntwo typed\n" : "ONE\ntwo\n"))
        #expect(store.liveNotes.count == 1)
    }

    @Test func aFileReallyEmptiedIsFollowed() throws {
        let store = NoteStore(vault: tempVault()), clock = Clock()
        defer { try? FileManager.default.removeItem(at: store.vault.root) }
        store.now = { clock.now }
        let id = store.create(text: "one\n").id
        try Data().write(to: try #require(store.fileURL(id: id)))
        store.reloadFromDisk()
        #expect(store.note(id: id)?.text == "one\n")
        clock.now += NoteStore.moment
        store.reloadFromDisk()
        #expect(store.note(id: id)?.text == "")
        #expect(!store.isInDoubt)
    }

    /// The person is typing in a note whose file was emptied, and stays empty.
    @Test(arguments: [("", " typed"), ("---\nprivate: true\ntags: [a]\n---\n", " typed"), ("", " typed #private")])
    func emptiedForGoodWhileTyping(header: String, typed: String) throws {
        let store = NoteStore(vault: tempVault()), clock = Clock()
        defer { try? FileManager.default.removeItem(at: store.vault.root) }
        store.now = { clock.now }
        let id = store.create(text: header + "one\ntwo\n").id
        let url = try #require(store.fileURL(id: id))
        let mine = header + "one\(typed)\ntwo\n"
        store.stage(id: id, text: mine)
        try Data().write(to: url)
        store.reloadFromDisk()
        #expect(store.note(id: id)?.text == mine)
        #expect(store.isUnsaved(id: id))
        #expect(read(url) == "")
        clock.now += NoteStore.moment
        for _ in 0..<3 { store.reloadFromDisk(); store.flush() }
        let text = try #require(store.note(id: id)?.text)
        #expect(text.hasSuffix("one\(typed)\ntwo\n"))
        #expect(read(url) == text)
        #expect(NotePrivacy.isPrivate(text: text) == NotePrivacy.isPrivate(text: mine))
        #expect(!store.isUnsaved(id: id) && !store.isInDoubt)
        #expect(store.allNotes.count == 1, "no copy")
    }

    @Test func aCommandAndTheLastChanceDoNotWait() throws {
        let store = NoteStore(vault: tempVault())
        defer { try? FileManager.default.removeItem(at: store.vault.root) }
        let id = store.create(text: "one\n").id
        let url = try #require(store.fileURL(id: id))
        try Data().write(to: url)
        try! store.update(id: id, text: "two\n")
        #expect(read(url) == "two\n")
        try Data().write(to: url)
        store.stage(id: id, text: "three\n")
        store.flush()
        #expect(read(url) == "")
        store.flush(certain: true)
        #expect(read(url) == "three\n")
    }

    @Test(arguments: [false, true]) func aRenamedFileIsStillTheNote(isTyping: Bool) throws {
        let store = NoteStore(vault: tempVault())
        defer { try? FileManager.default.removeItem(at: store.vault.root) }
        let id = store.create(text: "one\n").id
        let new = store.folder.appendingPathComponent("New.md")
        for flushFirst in [true, false] {
            let old = try #require(store.fileURL(id: id))
            if isTyping { store.stage(id: id, text: "one typed\(flushFirst)\n") }
            try FileManager.default.moveItem(at: old, to: flushFirst ? new : store.folder.appendingPathComponent("Newer.md"))
            if flushFirst { store.flush() }
            store.reloadFromDisk()
            store.flush()
            #expect(store.allNotes.map(\.id) == [id], "first \(flushFirst)")
            #expect(!FileManager.default.fileExists(atPath: old.path))
            #expect(read(store.fileURL(id: id)) == store.note(id: id)?.text)
        }
        #expect(store.fileURL(id: id)?.lastPathComponent == "Newer.md")
        #expect(NoteStore(vault: store.vault).allNotes.map(\.id) == [id], "the index went along")
    }

    @Test func aFileMovedToTheTrashOrOutOfThePad() throws {
        let store = NoteStore(vault: tempVault())
        defer { try? FileManager.default.removeItem(at: store.vault.root) }
        let id = store.create(text: "one\n").id
        store.stage(id: id, text: "one typed\n")
        try FileManager.default.moveItem(at: try #require(store.fileURL(id: id)), to: store.trashFolder.appendingPathComponent("Gone.md"))
        store.reloadFromDisk()
        #expect(store.note(id: id)?.isTrashed == true)
        store.restore(id: id)
        store.flush()
        #expect(read(store.fileURL(id: id)) == "one typed\n")

        store.stage(id: id, text: "typed on\n")
        let old = try #require(store.fileURL(id: id)), away = store.vault.root.appendingPathComponent("Away.md")
        try FileManager.default.moveItem(at: old, to: away)
        store.reloadFromDisk()
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(store.isUnsaved(id: id))
        #expect(store.file(id: id)?.identity?.location(in: store.vault) == away)
        #expect(try #require(store.release(id: id)) == ("typed on\n", "one typed\n"))
        #expect(store.note(id: id) == nil)
    }

    @Test func theSameWordsAreKeptOnce() throws {
        let store = NoteStore(vault: tempVault())
        defer { try? FileManager.default.removeItem(at: store.vault.root) }
        let id = store.create(text: "one\ntwo\n").id
        let url = try #require(store.fileURL(id: id))
        for round in 1...3 {
            let text = try #require(store.note(id: id)).text
            store.stage(id: id, text: "mine \(round)" + text.drop { $0 != "\n" })
            try Data("theirs\ntwo\nfar \(round)\n".utf8).write(to: url)
            store.flush()
            store.reloadFromDisk()
            #expect(store.note(id: id)?.text.hasPrefix("mine \(round)\ntwo\nfar") == true, "\(store.note(id: id)?.text ?? "")")
        }
        #expect(store.liveNotes.count == 2)
    }
}
