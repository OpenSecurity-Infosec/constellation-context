import ContextVault
import Foundation
import Testing
@testable import ContextIndex

/// What the live map is made of.
@Suite struct MapQueriesTests {
    @Test func everyFileComesWithItsTagsAndLinks() async throws {
        let vault = try TempVault()
        try vault.write("Scratch/Kickoff.md", "---\ntags: [larkspur]\n---\n# Larkspur kickoff\n\nask #vpn, see [[Network]] and ![[portal.png]]\n")
        try vault.write("Scratch/Network.md", "# Larkspur network\n")
        try vault.write("Clipboard/copied.md", "never #vpn")
        let (_, reader) = try await vault.built()
        let map = try await reader.mapItems()
        #expect(map.items.map(\.path) == ["Scratch/Kickoff.md", "Scratch/Network.md"])
        #expect(map.items.first?.title == "Larkspur kickoff")
        #expect(map.items.first.map { Set($0.tags) } == ["larkspur", "vpn"])
        #expect(map.items.first.map { Set($0.links) } == ["Network", "portal.png"])
        #expect(!map.isTruncated)
        #expect(try await reader.mapItems(limit: 1).isTruncated)
        #expect(try await reader.mapItems(limit: 1).items.count == 1)
    }

    /// Also what became private after the index saw it: the file itself is asked.
    @Test func nothingPrivateIsInIt() async throws {
        let vault = try TempVault()
        try vault.write("Scratch/Open.md", "# Open\n\nsee [[Secret]] #plain\n")
        try vault.write("Scratch/Secret.md", "# Secret\n\n#private #zebra\n")
        try vault.write("Scratch/Turned.md", "# Turned\n\n#zebra\n")
        try vault.write("Scratch/Gone.md", "# Gone\n")
        let (_, reader) = try await vault.built()
        #expect(try await reader.mapItems().items.map(\.path) == ["Scratch/Gone.md", "Scratch/Open.md", "Scratch/Turned.md"])
        try vault.write("Scratch/Turned.md", "# Turned\n\n#zebra #private\n")
        try FileManager.default.removeItem(at: vault.url("Scratch/Gone.md"))
        #expect(try await reader.mapItems().items == [MapItem(path: "Scratch/Open.md", title: "Open", tags: ["plain"], links: ["Secret"])])
    }

    @Test func thePersonsListCountsAtOnceAndAListNobodyCanReadShowsNothing() async throws {
        let vault = try TempVault()
        try vault.write("Scratch/Open.md", "# Open\n")
        try vault.write("Scratch/Client.md", "# Client\n\n#client/larkspur\n")
        try vault.write("Clients/Plan.md", "# Plan\n")
        _ = try await vault.built()
        let settings = vault.folder.appendingPathComponent("list.txt")
        let list = HiddenList(settingsURL: settings) { data in
            let text = String(decoding: data, as: UTF8.self)
            guard text != "broken" else { throw CocoaError(.coderInvalidValue) }
            return text.split(separator: "\n").map(String.init)
        }
        let reader = IndexReader(databaseURL: vault.index, vaultRoot: vault.root, registry: .standard, hiddenList: list)
        #expect(try await reader.mapItems().items.count == 3)
        try Data("#client\nClients/".utf8).write(to: settings)
        #expect(try await reader.mapItems().items.map(\.path) == ["Scratch/Open.md"])
        try Data("broken".utf8).write(to: settings)
        await #expect(throws: HiddenListError.self) { try await reader.mapItems() }
    }
}
