import ContextDomain
import ContextVault
import Darwin
import Foundation
import Synchronization
import Testing
@testable import ContextIndex

/// What an AI never gets, however stale the index is.
@Suite struct IndexPrivacyTests {
    @Test(arguments: [
        ("a.md", Data("---\nprivate: true\n---\nsecretword".utf8)),
        ("b.md", Data("secretword\n**#Private**".utf8)),
        ("latin1.md", Data("---\nprivate: true\n---\nsecretword caf\u{E9}".unicodeScalars.map { UInt8($0.value) })),
        ("utf16.md", "---\nprivate: true\n---\nsecretword".data(using: .utf16) ?? Data()),
        ("c.txt", Data("secretword #private".utf8)),
        ("latin1.txt", Data("secretword #private caf\u{E9}".unicodeScalars.map { UInt8($0.value) })),
        ("noextension", Data("secretword #private caf\u{E9}".unicodeScalars.map { UInt8($0.value) })),
        ("d.py", Data("x = 'secretword' #private".utf8)),
        ("hosts.csv", Data("secretword,#private\n".utf8)),
        ("Plan.excalidraw.md", Data("---\nexcalidraw-plugin: parsed\nprivate: true\n---\nsecretword".utf8)),
    ]) func privateOfAnyKind(name: String, data: Data) async throws {
        let vault = try TempVault()
        try vault.write(name, data)
        try vault.write("Public.md", "secretword")
        let (_, reader) = try await vault.built()
        let stem = IndexRecord.plainName(name)
        for query in ["secretword", stem, "type:note", "type:text", "type:code", "type:table", "type:board", "type:other"] {
            #expect(try await !reader.ai(query).contains(name), "\(query)")
        }
        #expect(try await reader.ai("secretword") == ["Public.md"])
        #expect(try await reader.person("type:note type:text").isEmpty)
        let recent = try await reader.recentItems(includePrivate: true, calendar: .current).flatMap(\.items)
        #expect(recent.first { $0.path == name }?.isHiddenFromAI == true, "the person still sees it")
    }

    /// No watcher ran since these changed.
    @Test func checkedAgainBeforeItIsReturned() async throws {
        let vault = try TempVault()
        for name in ["now.md", "now.txt", "locked.md", "gone.md", "Dir/moved.md", "edited.md", "same.md"] {
            try vault.write(name, "---\nstatus: open\n---\nstaleword [[Target]]\n")
        }
        let (_, reader) = try await vault.built()
        try vault.write("now.md", "---\nstatus: open\nprivate: true\n---\nstaleword [[Target]]\n")
        try vault.write("now.txt", "staleword #private\n")
        chmod(vault.url("locked.md").path, 0)
        try FileManager.default.removeItem(at: vault.url("gone.md"))
        try vault.write("edited.md", "newword\n")
        // The folder is a link out of the vault now.
        let outside = vault.folder.appendingPathComponent("outside")
        try FileManager.default.moveItem(at: vault.url("Dir"), to: outside)
        try FileManager.default.createSymbolicLink(at: vault.url("Dir"), withDestinationURL: outside)

        #expect(try await reader.person("staleword").count == 7)
        #expect(try await reader.ai("staleword") == ["same.md"])
        #expect(try await reader.items(property: "status", equals: "open", includePrivate: false).map(\.path) == ["same.md"])
        #expect(try await reader.linksIn(to: "Target.md", includePrivate: false) == ["same.md"])
        #expect(try await reader.linksOut(of: "now.md", includePrivate: false).isEmpty)
        let recent = try await reader.recentItems(includePrivate: false, calendar: .current).flatMap(\.items).map(\.path)
        #expect(Set(recent) == ["same.md", "edited.md"])
    }

    @Test func aFileThatCanNoLongerBeReadIsHiddenByTheNextScan() async throws {
        let vault = try TempVault()
        try vault.write("a.md", "lockedword\n")
        let (store, reader) = try await vault.built()
        chmod(vault.url("a.md").path, 0)
        try await store.update(["a.md"])
        chmod(vault.url("a.md").path, 0o600)
        #expect(try await reader.ai("a").isEmpty)
        #expect(try await reader.person("a") == ["a.md"])
        try await store.update(["a.md"])
        #expect(try await reader.ai("lockedword") == ["a.md"])
    }

    // MARK: - Races

    /// Holds up the reading of `gate.txt`, and says when `a.md` was read.
    private final class Gate: DocumentReader {
        let formats: Set<DocumentFormat> = [.markdown, .plainText]
        let isShut = Mutex(false)
        let sawNote = Mutex(false)

        func passages(of file: DocumentFile) async throws -> [Passage] {
            if file.name == "a.md" { sawNote.withLock { $0 = true } }
            while file.name == "gate.txt", isShut.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            return try await TextDocumentReader().passages(of: file)
        }
    }

    /// The scan read the public version, then the note became private and was
    /// stored, and only then does the scan store what it has.
    @Test func aSlowScanNeverUndoesPrivacy() async throws {
        let vault = try TempVault()
        let gate = Gate()
        let store = vault.store(registry: DocumentRegistry([gate]))
        try vault.write("a.md", "first\n")
        try vault.write("gate.txt", "first\n")
        try await store.rebuild()
        try vault.write("a.md", "raceword\n")
        try vault.write("gate.txt", "second\n")
        gate.sawNote.withLock { $0 = false }
        gate.isShut.withLock { $0 = true }
        async let scan = store.rebuild()
        #expect(try await eventually { gate.sawNote.withLock { $0 } })
        try await Task.sleep(for: .milliseconds(300))
        try vault.write("a.md", "raceword #private\n")
        try await store.update(["a.md"])
        gate.isShut.withLock { $0 = false }
        _ = try await scan
        let hit = try await vault.reader().search(query: "raceword", includePrivate: true)
        #expect(hit.map(\.item.isHiddenFromAI) == [true])
        #expect(hit.first?.snippet == "raceword #private")
    }

    // MARK: - Parts the person left out

    private func marked(_ vault: TempVault, _ name: String, _ ids: [String]) throws {
        let hash = try DocumentFile(reading: vault.url(name)).hash
        try CompanionStore(base: BaseVault(root: vault.root), linkedFolders: [])
            .save(.leaveOut(ids, fileHash: hash), for: vault.url(name), basedOn: nil)
    }

    @Test func partsLeftOutAreNotFoundOrShown() async throws {
        let vault = try TempVault()
        try vault.write("Scope.txt", "Hidden heading leftword\n\nkeptword is here\n\nmore keptword\n")
        let (store, reader) = try await vault.built()
        // The index knows nothing of the marks yet.
        try marked(vault, "Scope.txt", ["t1#1"])
        for _ in 0..<2 {
            #expect(try await reader.ai("leftword").isEmpty)
            let hit = try #require(try await reader.search(query: "keptword", includePrivate: false).first)
            #expect(hit.path == "Scope.txt" && !hit.snippet.contains("leftword"))
            #expect(try await reader.person("leftword") == ["Scope.txt"])
            try await store.rebuild()
        }
        #expect(try await reader.person("type:note").isEmpty, "a companion is not a hit of its own")
        // The marks are for the version that was marked.
        try vault.write("Scope.txt", "keptword leftword\n")
        try await store.update(["Scope.txt"])
        #expect(try await reader.ai("keptword").isEmpty)
    }

    @Test func aTitleLeftOutIsNotShown() async throws {
        let vault = try TempVault()
        try vault.write("Deal.md", "# Leftword\n\nkeptword [[Kept]]\n")
        try marked(vault, "Deal.md", ["t1#1"])
        let (_, reader) = try await vault.built()
        #expect(try await reader.search(query: "keptword", includePrivate: false).map(\.title) == ["Deal"])
        #expect(try await reader.ai("leftword").isEmpty)
    }

    /// The file was renamed without its companion.
    @Test func marksUnderAnotherNameStillCount() async throws {
        let vault = try TempVault()
        try vault.write("Scope.txt", "leftword\n\nkeptword\n")
        try vault.write("Copy.txt", "otherword\n")
        try marked(vault, "Scope.txt", ["t1#1"])
        try vault.rename("Scope.txt", "Renamed.txt")
        let (_, reader) = try await vault.built()
        #expect(try await reader.ai("keptword").isEmpty)
        #expect(try await reader.ai("leftword").isEmpty)
        #expect(try await reader.ai("otherword") == ["Copy.txt"])
    }
}
