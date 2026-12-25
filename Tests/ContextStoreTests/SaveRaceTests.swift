import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What another program does in the moment a note is being saved.
@Suite struct SaveRaceTests {
    private final class Box<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private struct Bench {
        let vault = tempVault(), store: NoteStore, id: UUID, url: URL, clock = Box(Date())

        init(_ text: String) throws {
            store = NoteStore(vault: vault)
            store.now = { [clock] in clock.value }
            id = store.create(text: text).id
            url = try #require(store.fileURL(id: id))
        }

        /// Runs `saves` one by one, each right before a swap.
        func justBefore(_ saves: [@Sendable (URL) throws -> Void]) {
            let left = Box(saves)
            store.swap = { draft, file in
                if !left.value.isEmpty { try? left.value.removeFirst()(file) }
                return VaultFile.swap(draft, file)
            }
        }

        func everything() throws -> [String] { try names().filter { $0.hasSuffix(".md") }.map { try String(contentsOf: vault.scratch.appendingPathComponent($0), encoding: .utf8) } }
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: vault.scratch.path).sorted() }
        func done() { try? FileManager.default.removeItem(at: vault.root) }
    }

    private static func save(_ text: String) -> @Sendable (URL) throws -> Void {
        { try Data(text.utf8).write(to: $0, options: .atomic) }
    }

    @Test func aSaveInTheLastMomentIsJoined() throws {
        let b = try Bench("one\ntwo\nthree\nfour\nfive\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one\ntwo\nthree typed\nfour\nfive\n")
        // Each made from the version before it, or from one that is older.
        b.justBefore([
            Self.save("one a\ntwo\nthree\nfour\nfive\n"),
            Self.save("one a\ntwo\nthree\nfour\nfive b\n"),
            { file in
                let text = try String(contentsOf: file, encoding: .utf8)
                try Data(("zero c\n" + text).utf8).write(to: file, options: .atomic)
            },
        ])
        b.store.flush()
        #expect(read(b.url) == "zero c\none a\ntwo\nthree typed\nfour\nfive b\n")
        #expect(try b.names().count == 1, "no copy, no draft")
        b.store.reloadFromDisk()
        #expect(b.store.note(id: b.id)?.text == read(b.url))
    }

    @Test func onTheSameWordsBothAreKept() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one typed #private\ntwo\n")
        b.justBefore([Self.save("one other\ntwo\n")])
        b.store.flush()
        b.store.stage(id: b.id, text: "one typed on #private\ntwo\n")
        b.justBefore([Self.save("one third\ntwo\n")])
        b.store.flush()
        #expect(read(b.url) == "one typed on #private\ntwo\n")
        let all = try b.everything()
        #expect(all.count == 3)
        #expect(all.contains { $0.contains("one other") } && all.contains { $0.contains("one third") })
        #expect(all.allSatisfy { NotePrivacy.isPrivate(text: $0) })
        guard case .keptBoth? = b.store.takeOutsideChange(id: b.id) else { Issue.record("Expected a copy"); return }
        #expect(try b.names().allSatisfy { !$0.hasPrefix(".") })
    }

    /// Another program has just emptied the file and goes on writing into it.
    @Test func aFileBeingWrittenGoesBackToItsWriter() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one typed\ntwo\n")
        let writer = Box<FileHandle?>(nil)
        b.justBefore([{ file in
            writer.value = try FileHandle(forWritingTo: file)
            try writer.value?.truncate(atOffset: 0)
        }])
        b.store.flush()
        #expect(b.store.isUnsaved(id: b.id))
        try writer.value?.write(contentsOf: Data("one\ntwo other\n".utf8))
        b.store.flush()
        #expect(read(b.url) == "one typed\ntwo other\n")
        #expect(try b.names().count == 1)
    }

    /// And before it is back there, another program saves a whole new file.
    @Test func aSaveWhileAFileGoesBackStays() throws {
        let b = try Bench("one\ntwo\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one typed\ntwo\n")
        let turn = Box(0)
        b.store.swap = { draft, file in
            turn.value += 1
            if turn.value == 1 { try? Data().write(to: file) }
            if turn.value == 2 { try? Data("one\ntwo other\n".utf8).write(to: file, options: .atomic) }
            return VaultFile.swap(draft, file)
        }
        b.store.flush()
        #expect(read(b.url) == "one\ntwo other\n")
        #expect(b.store.isUnsaved(id: b.id))
        b.store.flush()
        #expect(read(b.url) == "one typed\ntwo other\n")
        #expect(try b.names().count == 1)
    }

    /// Nobody can tell a line taken out from one the other never saw.
    @Test func whatALateVersionLacksStays() {
        func common(_ base: String, _ other: String) -> String { NoteMerge.common(base, with: other) }
        #expect(common("one\ntwo\nthree\n", "one\nthree\n") == "one\nthree\n")
        #expect(common("one\ntwo\nthree\n", "one\ntwo more\nthree\nfour\n") == "one\ntwo\nthree\n")
        #expect(common("one\ntwo", "zero\none\ntwo") == "one\ntwo")
        // The same word elsewhere is another one.
        #expect(common("one\ntwo\nthree\n", "one\nthree\ntwo\n") != "one\ntwo\nthree\n")
        #expect(common("---\na: 1\nb: 2\n---\none\n", "---\na: 1\n---\none\n") == "---\na: 1\n---\none\n")
        #expect(common("---\na: 1\n---\none\n", "one\ntwo\n") == "one\n")
        #expect(common("", "one\n") == "" && common("one\n", "") == "")
        #expect(NoteMerge.missing(of: "---\na: 1\n---\none\r\ntwo\r\n", in: "one\n") == ["a: 1", "two"])
    }

    @Test func theFileGoesInTheLastMoment() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one typed\n")
        b.justBefore([{ try FileManager.default.removeItem(at: $0) }])
        b.store.flush()
        #expect(read(b.url) == "one typed\n")
        #expect(try b.names().count == 1)
    }

    @Test(arguments: [ENOTSUP, EINVAL]) func aVolumeThatCannotSwap(error: Int32) throws {
        let b = try Bench("one\n")
        defer { b.done() }
        b.store.swap = { _, _ in error }
        for i in 0..<3 {
            b.store.stage(id: b.id, text: "typed \(i)\n")
            b.store.flush()
            #expect(read(b.url) == "typed \(i)\n")
        }
        #expect(!b.store.isUnsaved(id: b.id))
        #expect(try b.names().count == 1)
    }

    @Test func aRefusedSwapLeavesTheTypingUnsaved() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        b.store.swap = { _, _ in EACCES }
        b.store.stage(id: b.id, text: "typed\n")
        b.store.flush()
        #expect(read(b.url) == "one\n")
        #expect(b.store.isUnsaved(id: b.id))
        #expect(try b.names().count == 1)
    }

    @Test func aSaveKeepsWhatIsKnownAboutTheFile() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        let old = Date(timeIntervalSince1970: 1_000_000_000), tags = "com.apple.metadata:_kMDItemUserTags"
        try FileManager.default.setAttributes([.posixPermissions: 0o640, .creationDate: old], ofItemAtPath: b.url.path)
        for name in [tags, "sample.odd"] { #expect(setxattr(b.url.path, name, name, name.utf8.count, 0, 0) == 0) }
        b.store.stage(id: b.id, text: "typed\n")
        let before = Date()
        b.store.flush()
        let now = try FileManager.default.attributesOfItem(atPath: b.url.path)
        #expect(read(b.url) == "typed\n")
        #expect(now[.posixPermissions] as? Int == 0o640)
        #expect(now[.creationDate] as? Date == old)
        #expect(try #require(now[.modificationDate] as? Date) > before.addingTimeInterval(-1))
        for name in [tags, "sample.odd"] {
            var value = [UInt8](repeating: 0, count: 200)
            let count = getxattr(b.url.path, name, &value, value.count, 0, 0)
            #expect(count > 0 && String(decoding: value.prefix(max(0, count)), as: UTF8.self) == name)
        }
    }

    // MARK: - After a crash

    /// No program has a number this high.
    private func leave(_ text: String, version: String = "new", program: Int = 9_999_999, in b: Bench) throws -> URL {
        let url = b.vault.scratch.appendingPathComponent(".\(b.url.deletingPathExtension().lastPathComponent).\(program).\(version).1.context-save")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aDraftWithNewWordsBecomesACopy() throws {
        let b = try Bench("---\nprivate: true\n---\none\n")
        defer { b.done() }
        let draft = try leave("one\ntwo typed\n", in: b)
        b.store.reloadFromDisk()
        #expect(b.store.allNotes.count == 1, "it never shows as it is")
        let next = NoteStore(vault: b.vault)
        #expect(!FileManager.default.fileExists(atPath: draft.path))
        let copy = try #require(next.liveNotes.first { $0.id != b.id })
        #expect(copy.text.hasSuffix("one\ntwo typed\n"))
        #expect(NotePrivacy.isPrivate(text: copy.text))
        #expect(next.fileURL(id: copy.id)?.lastPathComponent.contains("(conflict)") == true)
        #expect(NoteStore(vault: b.vault).liveNotes.count == 2)
    }

    @Test func aDraftWithNothingNewGoes() throws {
        let b = try Bench("one\r\ntwo\r\n")
        defer { b.done() }
        // Its words are in the note; and it was replaced already.
        _ = try leave("two\n\n", in: b)
        _ = try leave("older words\n", version: NoteStore.version(Data("older words\n".utf8)), in: b)
        #expect(NoteStore(vault: b.vault).liveNotes.count == 1)
        #expect(try b.names().count == 1)
    }

    @Test func aDraftOfAProgramThatRunsIsLeftAlone() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        let draft = try leave("other\n", program: Int(getpid()), in: b)
        #expect(NoteStore(vault: b.vault).liveNotes.count == 1)
        #expect(FileManager.default.fileExists(atPath: draft.path))
    }

    // MARK: - New files

    @Test func manyProgramsMakeNotesInTheSameSecond() async throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let workspaces = (0..<4).map { _ in Workspace(vault: vault) }
        _ = try workspaces[0].apply(.createProject(name: "Sample"))
        let sources = vault.root.appendingPathComponent("from", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (n, workspace) in workspaces.enumerated() {
                group.addTask {
                    let store = workspace.store(for: .scratch)
                    for i in 0..<30 {
                        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: "note \(n) \(i)\n")) else { continue }
                        if i % 3 == 0 { store.trash(id: id) }
                        if i % 6 == 0 { store.restore(id: id) }
                        let file = sources.appendingPathComponent("\(n)", isDirectory: true).appendingPathComponent("Same.md")
                        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try Data("document \(n) \(i)\n".utf8).write(to: file)
                        _ = try workspace.apply(.addDocument(project: "Sample", file: file))
                    }
                }
            }
            try await group.waitForAll()
        }
        func texts(_ folders: [URL]) throws -> [String] {
            try folders.flatMap { folder in
                try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") || $0.hasPrefix(".") }.filter { $0 != ".DS_Store" }.compactMap {
                    try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)
                }
            }.sorted()
        }
        let all = (0..<4).flatMap { n in (0..<30).map { "\(n) \($0)\n" } }
        #expect(try texts([vault.scratch, vault.trash]) == all.map { "note " + $0 }.sorted())
        #expect(try texts([workspaces[0].project("Sample").docs]) == all.map { "document " + $0 }.sorted())
    }

    // MARK: - Looking for changes

    /// The same size and the same date.
    @Test(arguments: [false, true]) func aChangeWithTheOldDateIsSeen(isAtomic: Bool) throws {
        let b = try Bench("one\n")
        defer { b.done() }
        b.store.reloadFromDisk()
        var info = stat()
        #expect(stat(b.url.path, &info) == 0)
        try Data("two\n".utf8).write(to: b.url, options: isAtomic ? .atomic : [])
        let times = [info.st_atimespec, info.st_mtimespec]
        #expect(utimensat(AT_FDCWD, b.url.path, times, 0) == 0)
        #expect(b.store.reloadFromDisk())
        #expect(b.store.note(id: b.id)?.text == "two\n")
        #expect(!b.store.reloadFromDisk())
        // A tag is no change to the text.
        #expect(setxattr(b.url.path, "sample.odd", "x", 1, 0, 0) == 0)
        #expect(!b.store.reloadFromDisk())
    }

    @Test func aFolderThatCannotBeReadChangesNothing() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        let other = b.store.create(text: "other\n").id, index = try Data(contentsOf: b.vault.index)
        func lock(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: b.vault.scratch.path) }
        try lock(0)
        b.store.reloadFromDisk()
        let blind = NoteStore(vault: b.vault)
        try lock(0o755)
        #expect(blind.allNotes.isEmpty)
        #expect(Set(b.store.allNotes.map(\.id)) == [b.id, other])
        #expect(try Data(contentsOf: b.vault.index) == index)

        let away = b.vault.root.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: b.vault.scratch, to: away)
        b.store.reloadFromDisk()
        #expect(b.store.allNotes.count == 2)
        #expect(try Data(contentsOf: b.vault.index) == index)
        try FileManager.default.moveItem(at: away, to: b.vault.scratch)
        #expect(Set(NoteStore(vault: b.vault).allNotes.map(\.id)) == [b.id, other])

        try FileManager.default.removeItem(at: b.url)
        b.store.reloadFromDisk()
        #expect(b.store.allNotes.map(\.id) == [other])
        #expect(try String(contentsOf: b.vault.index, encoding: .utf8).contains(b.id.uuidString) == false)
    }

    @Test func onlyThisNotesCopiesCount() throws {
        let b = try Bench("one\n")
        defer { b.done() }
        // Another note's copy has the same words.
        try Data("one other\n".utf8).write(to: b.vault.scratch.appendingPathComponent("Else (conflict).md"))
        for typed in ["typed", "typed on"] {
            b.store.stage(id: b.id, text: "one \(typed)\n")
            try Data("one other\n".utf8).write(to: b.url)
            b.store.flush()
            #expect(try b.names().filter { $0.hasPrefix(b.url.deletingPathExtension().lastPathComponent + " (conflict)") }.count == 1)
        }
    }

    // MARK: - Long texts

    /// The lock is free while they are joined, and what comes in then counts.
    @Test func joiningHoldsNothingUp() throws {
        let far = (0..<9000).map { "line \($0) of the sample\n" }.joined()
        let b = try Bench("one\n" + far + "two\n")
        defer { b.done() }
        b.store.stage(id: b.id, text: "one typed\n" + far + "two\n")
        try Data(("one\n" + far + "two\nthree\n").utf8).write(to: b.url)
        let store = b.store, id = b.id, url = b.url, rounds = Box(0)
        store.whileJoining = {
            rounds.value += 1
            // With the lock held this would never return.
            store.stage(id: id, text: "one typed on\n" + far + "two\n")
            try? Data(("zero\none\n" + far + "two\nthree\n").utf8).write(to: url)
        }
        store.flush()
        #expect(rounds.value == 1)
        #expect(read(url) == "zero\none typed on\n" + far + "two\nthree\n")
        #expect(try b.names().count == 1)
    }
}
