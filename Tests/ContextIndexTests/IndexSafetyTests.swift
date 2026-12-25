import ContextDomain
import ContextSQLite
import Darwin
import Foundation
import Synchronization
import Testing
@testable import ContextIndex

/// The index file is replaced only when it is damaged, and rows go only when
/// their files are known to be gone.
@Suite struct IndexSafetyTests {
    private func words(_ count: Int) throws -> TempVault {
        let vault = try TempVault()
        for number in 0..<count { try vault.write("Folder \(number % 7)/note \(number).md", "# Note \(number)\n\ncommonword\n") }
        return vault
    }

    // MARK: - Opening

    @Test func aSecondStoreAndAReaderLeaveTheFileAlone() async throws {
        let vault = try words(3)
        let (first, reader) = try await vault.built()
        try await first.markOpened(path: "Folder 0/note 0.md", at: Date(timeIntervalSince1970: 1_700_000_000))
        let file = IndexFile.Identity(vault.index.path)
        #expect(try await vault.reader().person("commonword").count == 3)
        let second = vault.store()
        #expect(try await second.rebuild().indexed == 0, "nothing is read again at launch")
        #expect(IndexFile.Identity(vault.index.path) == file)
        try vault.write("Late.md", "commonword\n")
        try await first.update(["Late.md"])
        #expect(try await reader.person("commonword").count == 4)
        let hits = try await reader.search(query: "\"note 0\"", includePrivate: true)
        #expect(hits.first?.item.opened == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func twoStoresRebuildAtOnce() async throws {
        let vault = try words(300)
        let stores = [vault.store(), vault.store()]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for store in stores { group.addTask { try await store.rebuild() } }
            try await group.waitForAll()
        }
        #expect(try await vault.reader().person("commonword").count == 200)
        #expect(try await stores[0].rebuild().skippedUnchanged == 300)
    }

    @Test func readingCreatesNothing() async throws {
        let vault = try words(1)
        await #expect(throws: IndexError.noIndex) { try await vault.reader().person("commonword") }
        #expect(!FileManager.default.fileExists(atPath: vault.index.deletingLastPathComponent().path))
    }

    @Test(arguments: [true, false]) func readsFromAReadOnlyFolder(keepsSideFiles: Bool) async throws {
        let vault = try words(2)
        let (store, _) = try await vault.built()
        await store.close()
        if !keepsSideFiles {
            for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: vault.index.path + suffix) }
        }
        chmod(vault.index.path, 0o400)
        chmod(vault.index.deletingLastPathComponent().path, 0o500)
        #expect(try await vault.reader().person("commonword").count == 2)
        chmod(vault.index.path + ".lock", 0o400)
        await #expect(throws: IndexError.notWritable) { try await vault.store(patience: .zero).rebuild() }
        #expect(try await vault.reader().person("commonword").count == 2)
    }

    @Test func aNewerVersionIsLeftAlone() async throws {
        let vault = try words(2)
        let (store, reader) = try await vault.built()
        await store.close()
        let raw = try SQLiteDatabase(path: vault.index.path)
        try raw.setUserVersion(IndexFile.schemaVersion + 1)
        let next = vault.store()
        await #expect(throws: IndexError.newerVersion) { try await next.rebuild() }
        await #expect(throws: IndexError.newerVersion) { try await next.markOpened(path: "x") }
        await #expect(throws: IndexError.newerVersion) { try await reader.person("commonword") }
        #expect(try raw.userVersion() == IndexFile.schemaVersion + 1)
        #expect(try raw.query("SELECT count(*) FROM item").first?.int(at: 0) == 2)
    }

    @Test func anOlderVersionIsMadeAgainAndKeepsOpenedTimes() async throws {
        let vault = try words(1)
        try FileManager.default.createDirectory(at: vault.index.deletingLastPathComponent(), withIntermediateDirectories: true)
        let raw = try SQLiteDatabase(path: vault.index.path)
        try raw.executeScript("""
        CREATE TABLE item(id INTEGER PRIMARY KEY, path TEXT, opened REAL);
        CREATE VIRTUAL TABLE item_fts USING fts5(title);
        INSERT INTO item(path, opened) VALUES('Folder 0/note 0.md', 1700000000);
        """)
        try raw.setUserVersion(1)
        raw.close()
        await #expect(throws: IndexError.notBuilt) { try await vault.reader().person("commonword") }
        let (_, reader) = try await vault.built()
        #expect(try await reader.search(query: "commonword", includePrivate: true).map(\.item.opened) == [Date(timeIntervalSince1970: 1_700_000_000)])
    }

    @Test func busyIsNotDamage() async throws {
        let vault = try words(2)
        let (store, reader) = try await vault.built()
        let file = IndexFile.Identity(vault.index.path)
        let other = try SQLiteDatabase(path: vault.index.path)
        try other.execute("BEGIN IMMEDIATE")
        let hurried = vault.store(patience: .milliseconds(50))
        await #expect(throws: IndexError.busy) { try await hurried.rebuild() }
        #expect(try await reader.person("commonword").count == 2)
        #expect(IndexFile.Identity(vault.index.path) == file)
        try other.execute("ROLLBACK")
        try await store.rebuild()
        #expect(try await reader.person("commonword").count == 2)
    }

    // MARK: - Damage

    private func damage(_ vault: TempVault) throws {
        let handle = try FileHandle(forUpdating: vault.index)
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 4_096)
        try handle.write(contentsOf: Data(repeating: 0xA5, count: Int(size) - 4_096))
        try handle.close()
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: vault.index.path + suffix) }
    }

    @Test func aDamagedFileIsReplaced() async throws {
        let vault = try words(30)
        let (store, reader) = try await vault.built()
        await store.close()
        try damage(vault)
        await reader.close()
        await #expect(throws: IndexError.damaged) { try await reader.person("commonword") }
        let next = vault.store()
        #expect(try await next.rebuild().indexed == 30)
        #expect(try await reader.person("commonword").count == 30, "a reader moves on to the new file")
        await next.close()
        try Data(repeating: 0xFF, count: 4_096).write(to: vault.index)
        #expect(try await vault.store().rebuild().indexed == 30)
        #expect(try await reader.person("commonword").count == 30)
    }

    @Test func aDamagedFileStaysWhileAnotherStoreWritesToIt() async throws {
        let vault = try words(30)
        let (store, _) = try await vault.built()
        try damage(vault)
        let file = IndexFile.Identity(vault.index.path)
        await #expect(throws: (any Error).self) { try await vault.store(patience: .milliseconds(50)).rebuild() }
        #expect(IndexFile.Identity(vault.index.path) == file)
        await store.close()
        #expect(try await vault.store().rebuild().indexed == 30)
    }

    // MARK: - A vault that isn't there

    @Test func aMissingVaultLeavesTheIndexAlone() async throws {
        let vault = try words(5)
        let (store, reader) = try await vault.built()
        let away = vault.folder.appendingPathComponent("away")
        try FileManager.default.moveItem(at: vault.root, to: away)
        await #expect(throws: IndexError.vaultUnavailable) { try await store.rebuild() }
        await #expect(throws: IndexError.vaultUnavailable) { try await store.update(["Folder 0/note 0.md"]) }
        // The empty folder a drive leaves behind.
        try FileManager.default.createDirectory(at: vault.root, withIntermediateDirectories: false)
        await #expect(throws: IndexError.vaultUnavailable) { try await store.rebuild() }
        rmdir(vault.root.path)
        try FileManager.default.moveItem(at: away, to: vault.root)
        #expect(try await reader.person("commonword").count == 5)
        #expect(try await store.rebuild().indexed == 0)
        // Really emptied by the person.
        for number in 0..<5 { try FileManager.default.removeItem(at: vault.url("Folder \(number)")) }
        #expect(try await store.rebuild().removed == 5)
    }

    @Test func aFolderThatCannotBeListedIsNotEmpty() async throws {
        let vault = try words(7)
        let (store, reader) = try await vault.built()
        chmod(vault.url("Folder 3").path, 0)
        #expect(try await store.rebuild().unlisted == ["Folder 3"])
        try await store.update(["Folder 3", "Folder 3/note 3.md"])
        #expect(try await reader.person("commonword").count == 7)
        #expect(try await reader.ai("commonword").count == 6, "it can't be checked now")
        chmod(vault.root.path, 0o300)
        await #expect(throws: IndexError.vaultUnavailable) { try await store.rebuild() }
        chmod(vault.root.path, 0o700)
        #expect(try await reader.person("commonword").count == 7)
    }

    @Test func anotherVaultNeverAnswers() async throws {
        let vault = try words(2)
        let (store, reader) = try await vault.built()
        let other = vault.folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("otherword\n".utf8).write(to: other.appendingPathComponent("o.md"))
        let otherReader = IndexReader(databaseURL: vault.index, vaultRoot: other, registry: .standard, timeLimit: .seconds(3600))
        await #expect(throws: IndexError.otherVault) { try await otherReader.person("commonword") }
        let otherStore = IndexStore(databaseURL: vault.index, vaultRoot: other, registry: .standard)
        try await otherStore.rebuild()
        #expect(try await otherReader.person("otherword") == ["o.md"])
        #expect(try await otherReader.person("commonword").isEmpty)
        await #expect(throws: IndexError.otherVault) { try await reader.person("commonword") }
        await #expect(throws: IndexError.otherVault) { try await store.update(["Folder 0/note 0.md"]) }
    }

    /// The chosen folder is a link, and now leads somewhere empty.
    @Test func aLinkToAnEmptyFolderWipesNothing() async throws {
        let vault = try words(3)
        let link = vault.folder.appendingPathComponent("link"), empty = vault.folder.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: vault.root)
        let store = IndexStore(databaseURL: vault.index, vaultRoot: link, registry: .standard)
        let reader = IndexReader(databaseURL: vault.index, vaultRoot: link, registry: .standard, timeLimit: .seconds(3600))
        try await store.rebuild()
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.markOpened(path: "Folder 0/note 0.md", at: time)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: empty)
        await #expect(throws: IndexError.vaultUnavailable) { try await store.rebuild() }
        await #expect(throws: (any Error).self) { try await store.update(["Folder 0/note 0.md"]) }
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: vault.root)
        #expect(try await store.rebuild().indexed == 0)
        #expect(try await reader.search(query: "\"note 0\"", includePrivate: true).first?.item.opened == time)
    }

    @Test func openedTimesOutliveEveryRebuildAndMove() async throws {
        let vault = try words(2)
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let (store, _) = try await vault.built()
        try await store.markOpened(path: "Folder 0/note 0.md", at: time)
        func opened(_ root: URL, readersVersion: Int = 1) async throws -> Date? {
            let store = IndexStore(databaseURL: vault.index, vaultRoot: root, registry: .standard, readersVersion: readersVersion)
            try await store.rebuild()
            await store.close()
            return try await IndexReader(databaseURL: vault.index, vaultRoot: root, registry: .standard, timeLimit: .seconds(3600))
                .search(query: "\"note 0\"", includePrivate: true).first?.item.opened
        }
        await store.close()
        #expect(try await opened(vault.root, readersVersion: 2) == time)
        // The same folder, written another way.
        #expect(try await opened(URL(fileURLWithPath: vault.root.path.uppercased().replacing(vault.folder.path.uppercased(), with: vault.folder.path))) == time)
        // Moved.
        let moved = vault.folder.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: vault.root, to: moved)
        #expect(try await opened(moved) == time)
        // Another vault for a while.
        let other = vault.folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other.appendingPathComponent("Folder 0"), withIntermediateDirectories: true)
        try Data("# Note 0\n".utf8).write(to: other.appendingPathComponent("Folder 0/note 0.md"))
        #expect(try await opened(other) == nil)
        #expect(try await opened(moved) == time)
        // The same chosen folder with other contents for a while.
        let link = vault.folder.appendingPathComponent("link"), third = vault.folder.appendingPathComponent("third")
        try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: third.appendingPathComponent("x.md"))
        for (target, expected) in [(moved, time), (third, nil), (moved, time)] {
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            #expect(try await opened(link) == expected)
        }
    }

    // MARK: - Reading and forgetting

    /// Fails while told to, and counts how often it was asked.
    private final class Flaky: DocumentReader {
        let formats: Set<DocumentFormat> = [.markdown]
        let state = Mutex((fails: true, reads: 0))
        func passages(of file: DocumentFile) async throws -> [Passage] {
            if state.withLock({ $0.reads += 1; return $0.fails }) { throw DocumentError.unreadable }
            return try await TextDocumentReader().passages(of: file)
        }
    }

    @Test func aFailedReadIsTriedAgain() async throws {
        let vault = try TempVault()
        try vault.write("a.md", "flakyword\n")
        let flaky = Flaky()
        let store = vault.store(registry: DocumentRegistry([flaky]))
        let stats = try await store.rebuild()
        #expect(stats.unread == ["a.md"] && stats.retryIn != nil)
        try await store.rebuild()
        #expect(flaky.state.withLock { $0.reads } == 2, "a full scan always tries")
        flaky.state.withLock { $0.fails = false }
        try await store.rebuild()
        #expect(try await vault.reader().ai("flakyword") == ["a.md"], "the file itself never changed")
        #expect(try await store.rebuild().unread.isEmpty)
        #expect(flaky.state.withLock { $0.reads } == 3)
    }

    /// Without a scan and without the file changing.
    @Test func theWatcherTriesAFailedReadAgain() async throws {
        let vault = try TempVault()
        try vault.write("a.md", "flakyword\n")
        let flaky = Flaky()
        let watcher = IndexWatcher(store: vault.store(registry: DocumentRegistry([flaky])), vaultRoot: vault.root)
        watcher.start()
        #expect(try await eventually { flaky.state.withLock { $0.reads } > 0 })
        flaky.state.withLock { $0.fails = false }
        #expect(try await eventually { (try? await vault.reader().ai("flakyword")) == ["a.md"] })
        await watcher.stop()
    }

    @Test func anEventDoesNotReadAFailingFileAgainAtOnce() async throws {
        let vault = try TempVault()
        try vault.write("a.md", "flakyword\n")
        let flaky = Flaky()
        let store = vault.store(registry: DocumentRegistry([flaky]))
        // Many failures in a row, so the next try is minutes away.
        for _ in 0..<2 { try await store.rebuild() }
        await store.postponeRetries()
        for _ in 0..<5 { #expect(try await store.update(["a.md"]).unread == ["a.md"]) }
        #expect(flaky.state.withLock { $0.reads } == 2)
        try vault.write("a.md", "flakyword again\n")
        try await store.update(["a.md"])
        #expect(flaky.state.withLock { $0.reads } == 3, "a file that changed is read at once")
    }

    private func bytesHold(_ word: String, _ vault: TempVault) -> Bool {
        ["", "-wal"].contains { ((try? Data(contentsOf: URL(fileURLWithPath: vault.index.path + $0)))?.range(of: Data(word.utf8))) != nil }
    }

    @Test func removedTextIsGoneFromTheFile() async throws {
        let vault = try TempVault()
        for number in 0..<300 { try vault.write("n\(number).md", "common words number\(number)\n") }
        try vault.write("Deleted.md", "xylophonequartz\n")
        try vault.write("Edited.md", "marimbavortex\n")
        let (store, _) = try await vault.built()
        #expect(bytesHold("xylophonequartz", vault) && bytesHold("marimbavortex", vault))
        try FileManager.default.removeItem(at: vault.url("Deleted.md"))
        try await store.update(["Deleted.md"])
        #expect(!bytesHold("xylophonequartz", vault))
        try vault.write("Edited.md", "something else\n")
        try await store.update(["Edited.md"])
        #expect(!bytesHold("marimbavortex", vault))
        // Private: the person still finds it, so it stays, but only once.
        try vault.write("n1.md", "common words number1 #private\n")
        try await store.update(["n1.md"])
        let wal = try FileManager.default.attributesOfItem(atPath: vault.index.path + "-wal")[.size] as? Int
        #expect(wal == 0)
    }

    /// Damage in the search table that a scan doesn't meet.
    @Test func theWholeFileIsCheckedOnlyWhenAsked() async throws {
        let vault = try words(30)
        let (store, reader) = try await vault.built()
        await store.close()
        await reader.close()
        // The search table puts a word's length before it. What follows says
        // which notes have the word.
        var bytes = try Data(contentsOf: vault.index)
        let word = try #require(bytes.ranges(of: Data("\u{0A}commonword".utf8)).first { bytes[$0.upperBound] != 0x0A })
        bytes.replaceSubrange(word.upperBound..<(word.upperBound + 60), with: Data(repeating: 0x7F, count: 60))
        let handle = try FileHandle(forWritingTo: vault.index)
        try handle.write(contentsOf: bytes)
        try handle.close()
        let file = IndexFile.Identity(vault.index.path)
        let next = vault.store()
        try await next.rebuild()
        #expect(IndexFile.Identity(vault.index.path) == file)
        let found = try? await reader.person("commonword").count
        #expect(found != 30, "the damage is real")
        try await next.rebuild(lookingForDamage: true)
        #expect(try await reader.person("commonword").count == 30)
    }

    // MARK: - Moves

    @Test func folderMoves() async throws {
        let vault = try TempVault()
        try vault.write("Old/Deep/a.md", "movedword\n")
        try vault.write("Old/b.md", "movedword\n")
        try vault.write("Older/c.md", "movedword\n")
        let (store, reader) = try await vault.built()
        try vault.rename("Old", "New")
        try await store.update(["Old", "New"])
        #expect(try await reader.person("movedword") == ["New/Deep/a.md", "New/b.md", "Older/c.md"])
        try FileManager.default.createDirectory(at: vault.url(".trash"), withIntermediateDirectories: false)
        try vault.rename("New", ".trash/New")
        try await store.update(["New", ".trash/New"])
        #expect(try await reader.person("movedword") == ["Older/c.md"])
    }

    /// The system may report the old name, the new one or both.
    @Test(arguments: [["note.md"], ["Note.md"], ["note.md", "Note.md"]]) func caseOnlyRename(reported: [String]) async throws {
        let vault = try TempVault()
        try vault.write("Sub/note.md", "caseword\n")
        try vault.write("note.md", "caseword\n")
        let (store, reader) = try await vault.built()
        try vault.rename("note.md", "Note.md")
        try await store.update(reported)
        #expect(try await reader.person("caseword") == ["Note.md", "Sub/note.md"])
        try vault.rename("Sub", "sub")
        try await store.update(reported == ["Note.md"] ? ["sub"] : ["Sub"])
        #expect(try await reader.person("caseword") == ["Note.md", "sub/note.md"])
        try vault.rename("Note.md", "NOTE.md")
        try await store.rebuild()
        #expect(try await reader.person("caseword") == ["NOTE.md", "sub/note.md"])
    }

    @Test func aFileThatBecomesAFolderAndBack() async throws {
        let vault = try TempVault()
        try vault.write("Thing", "shapeword\n")
        let (store, reader) = try await vault.built()
        try FileManager.default.removeItem(at: vault.url("Thing"))
        try vault.write("Thing/inside.md", "shapeword\n")
        try await store.update(["Thing"])
        #expect(try await reader.person("shapeword") == ["Thing/inside.md"])
        try FileManager.default.removeItem(at: vault.url("Thing"))
        try vault.write("Thing", "shapeword\n")
        try await store.update(["Thing"])
        #expect(try await reader.person("shapeword") == ["Thing"])
    }

    /// A link to a note next to it: its event must not remove the note.
    @Test func aLinkNeverRemovesTheRealNote() async throws {
        let vault = try TempVault()
        try vault.write("Real.md", "realword\n")
        let (store, reader) = try await vault.built()
        try FileManager.default.createSymbolicLink(at: vault.url("Alias.md"), withDestinationURL: vault.url("Real.md"))
        try await store.update(["Alias.md"])
        #expect(try await reader.person("realword") == ["Real.md"])
    }

    @Test func closedStaysClosed() async throws {
        let vault = try words(1)
        let (store, _) = try await vault.built()
        await store.close()
        await #expect(throws: IndexError.closed) { try await store.rebuild() }
        await #expect(throws: IndexError.closed) { try await store.update(["a.md"]) }
    }
}
