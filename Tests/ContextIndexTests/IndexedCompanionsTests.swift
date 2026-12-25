import ContextDomain
@testable import ContextIndex
@testable import ContextVault
import Foundation
import Testing

@Suite struct IndexedCompanionsTests {
    private let hash = String(repeating: "a", count: 64)
    private func companion(_ source: String) -> String { "---\nsource: \(source)\nsource_hash: \(hash)\n---\n" }

    private func names(_ v: TempVault, _ folder: String = "Scratch") async -> [String]? {
        await CompanionNames.indexed(folder: v.url(folder), vaultRoot: v.root, databaseURL: v.index, registry: .standard)
            .names(in: v.url(folder))?.sorted()
    }

    @Test func theIndexSavesOpeningPlainNotesAndNothingElse() async throws {
        let v = try TempVault()
        let plain = Date(timeIntervalSince1970: 1_700_000_000)
        try v.write("Scratch/Plain.md", "one\n")
        try v.write("Scratch/Changed.md", "one\n", modified: plain)
        try v.write("Scratch/Old.pdf.md", companion("Old.pdf"))
        try v.write("Scratch/Sub/Inner.pdf.md", companion("Inner.pdf"))
        #expect(await names(v) == ["Old.pdf.md"], "without an index each note is opened")

        let (store, _) = try await v.built()
        // Changed since, and new since: the index doesn't know them.
        try v.write("Scratch/Changed.md", companion("Changed"))
        try v.write("Scratch/New.pdf.md", companion("New.pdf"))
        #expect(await names(v) == ["Changed.md", "New.pdf.md", "Old.pdf.md"])

        // A note the index calls plain isn't opened: unreadable, and still no candidate.
        #expect(chmod(v.url("Scratch/Plain.md").path, 0) == 0)
        let locked = await names(v)
        #expect(locked?.contains("Plain.md") == true, "its stamp changed with its permissions, so it could be anything")
        #expect(await names(v, "Nowhere") == nil)
        await store.close()
    }

    @Test func aPlainNoteIsKnownByItsStamp() async throws {
        let v = try TempVault()
        try v.write("Scratch/Plain.md", "one\n")
        let (store, _) = try await v.built()
        await store.close()
        // Asked for by the folder's own name and through a link to it.
        let names = await CompanionNames.indexed(folder: v.url("Scratch"), vaultRoot: v.root, databaseURL: v.index, registry: .standard)
        let real = try #require(v.url("Scratch").resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        #expect(names.isPlainNote(URL(fileURLWithPath: real).appendingPathComponent("Plain.md")))
        #expect(!names.isPlainNote(URL(fileURLWithPath: real).appendingPathComponent("Other.md")))
    }

    @Test func aDamagedIndexMeansOpeningEachNote() async throws {
        let v = try TempVault()
        try v.write("Scratch/Old.pdf.md", companion("Old.pdf"))
        try FileManager.default.createDirectory(at: v.index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: v.index)
        #expect(await names(v) == ["Old.pdf.md"])
    }
}
