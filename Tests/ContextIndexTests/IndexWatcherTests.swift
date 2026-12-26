import Darwin
import Foundation
import Synchronization
import Testing
@testable import ContextIndex

/// Real file system events. The waits are long because the test machines are
/// busy. The promise is two seconds; `aChangeIsFound` prints what it took.
@Suite(.serialized) struct IndexWatcherTests {
    private func watching(_ vault: TempVault) async throws -> (IndexStore, IndexReader, IndexWatcher) {
        let store = vault.store()
        let watcher = IndexWatcher(store: store, vaultRoot: vault.root)
        watcher.start()
        let reader = vault.reader()
        #expect(try await eventually { (try? await reader.person("x")) != nil })
        return (store, reader, watcher)
    }

    @Test func aChangeIsFound() async throws {
        let vault = try TempVault()
        let (_, reader, watcher) = try await watching(vault)
        let began = ContinuousClock.now
        try vault.write("Fresh.md", "freshword\n")
        #expect(try await eventually { try await reader.person("freshword") == ["Fresh.md"] })
        print("watcher: searchable after \(ContinuousClock.now - began)")
        await watcher.stop()
    }

    @Test func aBurstOf3001Files() async throws {
        let vault = try TempVault()
        try vault.write("Public.md", "burstword\n")
        let (_, reader, watcher) = try await watching(vault)
        // Made private first, so later events come after it.
        try vault.write("Public.md", "burstword #private\n")
        for number in 0..<3_000 { try vault.write("Folder \(number % 20)/n\(number).md", "burstword f\(number % 20)x\n") }
        #expect(try await eventually {
            var count = 0
            for folder in 0..<20 { count += try await reader.person("f\(folder)x").count }
            return count == 3_000
        })
        let hit = try await reader.search(query: "private", includePrivate: true)
        #expect(hit.map(\.path) == ["Public.md"] && hit.first?.item.isHiddenFromAI == true)
        await watcher.stop()
    }

    @Test func movesRenamesAndDeletions() async throws {
        let vault = try TempVault()
        for number in 0..<5 { try vault.write("Old/n\(number).md", "movedword\n") }
        try vault.write("case.md", "caseword\n")
        try vault.write("gone.md", "goneword\n")
        let (_, reader, watcher) = try await watching(vault)
        try vault.rename("Old", "New")
        try vault.rename("case.md", "Case.md")
        try FileManager.default.removeItem(at: vault.url("gone.md"))
        #expect(try await eventually { try await reader.person("movedword") == (0..<5).map { "New/n\($0).md" } })
        #expect(try await eventually { try await reader.person("caseword") == ["Case.md"] })
        #expect(try await eventually { try await reader.person("goneword").isEmpty })
        try FileManager.default.createDirectory(at: vault.url(".trash"), withIntermediateDirectories: true)
        try vault.rename("New", ".trash/New")
        #expect(try await eventually { try await reader.person("movedword").isEmpty })
        await watcher.stop()
    }

    /// Between the last scan and `start`.
    @Test func whatHappenedBeforeItStarted() async throws {
        let vault = try TempVault()
        try vault.write("a.md", "before\n")
        let (store, reader) = try await vault.built()
        try vault.write("b.md", "gapword\n")
        try await Task.sleep(for: .seconds(1))
        let watcher = IndexWatcher(store: store, vaultRoot: vault.root)
        watcher.start()
        #expect(try await eventually { try await reader.person("gapword") == ["b.md"] })
        await watcher.stop()
    }

    /// Files that go by other names for as long as the first scan runs: the
    /// scan's own list of them is old before it ends.
    @Test func renamesDuringTheFirstScanLoseNothing() async throws {
        let vault = try TempVault()
        for number in 0..<600 { try vault.write("Rest/n\(number).md", "other \(number)\n") }
        var names = (0..<60).map { "Moving/n\($0).md" }
        for name in names { try vault.write(name, "movedword\n") }
        let scanned = Mutex(false)
        let watcher = IndexWatcher(store: vault.store(), vaultRoot: vault.root) { event in
            if case .scanned = event { scanned.withLock { $0 = true } }
        }
        let reader = vault.reader()
        watcher.start()
        var moves = 0
        #expect(try await eventually {
            for _ in 0..<20 {
                let place = moves % names.count, name = "Moving/m\(moves).md"
                try vault.rename(names[place], name)
                names[place] = name
                moves += 1
            }
            return scanned.withLock { $0 }
        })
        let all = names.sorted()
        #expect(try await eventually { try await reader.person("movedword").sorted() == all })
        await watcher.stop()
    }

    @Test func droppedEventsAndAFailureLoseNothing() async throws {
        let vault = try TempVault()
        for number in 0..<3 { try vault.write("n\(number).md", "keptword\n") }
        let events = Mutex<[IndexError]>([])
        let store = vault.store()
        let watcher = IndexWatcher(store: store, vaultRoot: vault.root) { if case .failed(let error) = $0 { events.withLock { $0.append(error) } } }
        watcher.start()
        let reader = vault.reader()
        #expect(try await eventually { (try? await reader.person("keptword").count) == 3 })
        // The drive goes away; the system says it lost track; it comes back.
        let away = vault.folder.appendingPathComponent("away")
        try FileManager.default.moveItem(at: vault.root, to: away)
        watcher.receive(paths: [], mustScan: true)
        #expect(try await eventually { events.withLock { $0.contains(.vaultUnavailable) } })
        try Data("lateword\n".utf8).write(to: away.appendingPathComponent("late.md"))
        try FileManager.default.moveItem(at: away, to: vault.root)
        #expect(try await eventually { (try? await reader.person("lateword")) == ["late.md"] })
        #expect(try await reader.person("keptword").count == 3)
        // It listens to the folder that came back.
        try vault.write("later.md", "laterword\n")
        #expect(try await eventually { try await reader.person("laterword") == ["later.md"] })
        await watcher.stop()
    }

    @Test func stopEndsItAndFreesIt() async throws {
        let vault = try TempVault()
        let store = vault.store()
        weak var freed: IndexWatcher?
        do {
            let watcher = IndexWatcher(store: store, vaultRoot: vault.root)
            freed = watcher
            watcher.start()
            for number in 0..<300 { try vault.write("n\(number).md", "stopword\n") }
            await watcher.stop()
        }
        #expect(freed == nil)
        await store.close()
        for suffix in IndexFile.suffixes { try? FileManager.default.removeItem(atPath: vault.index.path + suffix) }
        try vault.write("late.md", "stopword\n")
        try await Task.sleep(for: .seconds(1))
        #expect(!FileManager.default.fileExists(atPath: vault.index.path), "nothing opened it again")
    }
}
