import AppKit
@testable import ContextApp
import ContextDomain
import ContextVault
import Foundation
import Testing

/// The page of a note in a linked vault, and the folders under "No AI ever sees".
@MainActor
@Suite(.serialized) struct LinkedNotePrivacyTests {
    @MainActor private final class Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-kept-\(UUID().uuidString)", isDirectory: true)
        let desk: Desk

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let settings = folder.appendingPathComponent("list")
            try Data("Clients/\n#client".utf8).write(to: settings)
            desk = try Desk("First\n", hiddenList: HiddenList(settingsURL: settings) { String(decoding: $0, as: UTF8.self).components(separatedBy: "\n") })
            try FileManager.default.createDirectory(at: clients, withIntermediateDirectories: true)
        }

        var clients: URL { desk.vault.root.appendingPathComponent("Clients") }

        func open(_ text: String, in root: URL, at path: String = "Plan.md") async throws -> ContextTextView {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            let id = try #require(desk.controller.libraryRegistry).linkObsidian(folder: root).id
            let view = try desk.libraryView(.linked(VaultNoteRef(vaultID: id, noteID: path)))
            #expect(await finderWait { view.string.contains("plan") })
            return view
        }

        func close() {
            desk.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    enum Where: CaseIterable { case outside, theFolder, inIt, around, byALink }

    @Test(arguments: Where.allCases) func aListedFolderCountsInALinkedVaultToo(_ place: Where) async throws {
        let bench = try Bench()
        defer { bench.close() }
        let link = bench.folder.appendingPathComponent("link")
        let (root, path): (URL, String) = switch place {
        case .outside: (bench.folder.appendingPathComponent("Main"), "Plan.md")
        case .theFolder: (bench.clients, "Plan.md")
        case .inIt: (bench.clients.appendingPathComponent("Halden"), "Notes/Plan.md")
        case .around: (bench.desk.vault.root, "Clients/Plan.md")
        case .byALink: (link, "Plan.md")
        }
        if place == .byALink { try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bench.clients) }
        let privacy = WriterExtension.privacy(for: try await bench.open("the plan", in: root, at: path))
        let isOpen = place == .outside
        #expect(privacy.mayRead() == isOpen && privacy.mayReadNow() == isOpen)
        #expect(await privacy.mayReadFile() == isOpen)
    }

    @Test func itsWordsCountAsBefore() async throws {
        for text in ["the plan #private", "the plan #client"] {
            let bench = try Bench()
            defer { bench.close() }
            let privacy = WriterExtension.privacy(for: try await bench.open(text, in: bench.folder.appendingPathComponent("Main")))
            #expect(!privacy.mayRead() && !privacy.mayReadNow(), "\(text)")
        }
    }

    /// The page doesn't show it yet, but its file is looked at before it goes.
    @Test func madePrivateByAnotherProgramAMomentAgo() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let main = bench.folder.appendingPathComponent("Main")
        let view = try await bench.open("the plan", in: main), privacy = WriterExtension.privacy(for: view)
        #expect(await privacy.mayReadFile())
        try Data("the plan #private".utf8).write(to: main.appendingPathComponent("Plan.md"))
        #expect(await !privacy.mayReadFile())
        // Moved away, and nobody can say where to.
        try FileManager.default.removeItem(at: main.appendingPathComponent("Plan.md"))
        #expect(!privacy.mayReadNow())
    }

    @Test func whereItIsMustBeKnown() async throws {
        let bench = try Bench()
        defer { bench.close() }
        let view = try await bench.open("the plan", in: bench.folder.appendingPathComponent("Main"))
        let privacy = WriterExtension.privacy(for: view), notes = bench.desk.controller.openNotes, id = try #require(bench.desk.model.selection)
        #expect(privacy.mayReadNow())
        notes.linkedPlace = { _ in .unknown }
        #expect(!privacy.mayRead() && !privacy.mayReadNow())
        #expect(await !privacy.mayReadFile())
        notes.linkedPlace = nil
        #expect(notes.place(of: id) == .unknown && notes.url(of: id) == nil)
        // A space has no files: its notes go by their words.
        notes.linkedPlace = { _ in .nowhere }
        #expect(privacy.mayReadNow())
        #expect(await privacy.mayReadFile())

        let main = ObsidianConnector(id: "m", displayName: "M", root: bench.folder), space = ListedVault(LinkedVault(kind: .anytype, name: "S", spaceID: "s")) { [] }
        #expect(await LibraryModel.place(of: VaultNoteRef(vaultID: "m", noteID: "../x.md"), in: main) == .unknown)
        #expect(await LibraryModel.place(of: VaultNoteRef(vaultID: "s", noteID: "x"), in: space) == .nowhere)
    }
}
