import ContextVault
import Foundation
import Testing

@Suite struct LinkedVaultListTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-registry-\(UUID().uuidString)")
    private var registry: LinkedVaultRegistry { LinkedVaultRegistry(fileURL: folder.appendingPathComponent("state/vaults.json")) }

    @Test func aListFromBeforeTheTagsIsRead() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("state"), withIntermediateDirectories: true)
        try Data(#"[{"id":"a","kind":"obsidian","name":"Main","path":"/x"},{"id":"b","kind":"anytype","name":"Team","spaceID":"s"}]"#.utf8).write(to: registry.fileURL)
        let vaults = try registry.read()
        #expect(vaults == [LinkedVault(id: "a", kind: .obsidian, name: "Main", path: "/x"), LinkedVault(id: "b", kind: .anytype, name: "Team", spaceID: "s")])
        // One that was never paused or given tags says nothing of them, so an
        // earlier Context reads the list too.
        try registry.save(vaults)
        #expect(try !String(contentsOf: registry.fileURL, encoding: .utf8).contains("isPaused"))
    }

    @Test func aChangedVaultKeepsItsPlaceAndANewOneGoesWhereItWas() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try registry.read() == [])
        for id in ["a", "b", "c"] { try registry.add(LinkedVault(id: id, kind: .obsidian, name: id, path: "/\(id)")) }
        try registry.put(LinkedVault(id: "b", kind: .obsidian, name: "B", path: "/b", tags: ["#client"], onlyForTags: true, isPaused: true), at: nil)
        #expect(try registry.read().map(\.name) == ["a", "B", "c"])
        #expect(try registry.read()[1].tags == ["#client"])
        try registry.remove(id: "a")
        try registry.put(LinkedVault(id: "a", kind: .obsidian, name: "a", path: "/a"), at: 0)
        try registry.put(LinkedVault(id: "d", kind: .obsidian, name: "d", path: "/d"), at: 99)
        #expect(try registry.read().map(\.id) == ["a", "b", "c", "d"])
    }

    /// Whatever is wrong with the file, nothing is saved over it.
    @Test(arguments: ["{not a list", "[{\"id\":\"a\",\"kind\":\"something new\",\"name\":\"N\"}]", ""])
    func aListThatCantBeReadIsLeftAlone(_ text: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("state"), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: registry.fileURL)
        #expect(registry.load() == [])
        #expect(throws: VaultError.self) { try registry.read() }
        #expect(throws: VaultError.self) { try registry.add(LinkedVault(kind: .obsidian, name: "x", path: "/x")) }
        #expect(throws: VaultError.self) { try registry.remove(id: "a") }
        #expect(throws: VaultError.self) { try registry.linkObsidian(folder: folder) }
        #expect(try String(contentsOf: registry.fileURL, encoding: .utf8) == text)
    }
}
