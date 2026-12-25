import ContextDomain
import ContextVault
import Foundation
import Testing
@testable import ContextIndex

/// The index is made without the person's list, and every answer goes by the
/// list of right now. No scan runs between the changes here.
@Suite struct HiddenListIndexTests {
    private struct Bench {
        let vault: TempVault
        let list: HiddenList
        let reader: IndexReader
        let files: NoteFiles

        init() async throws {
            vault = try TempVault()
            for path in ["Clients/a.md", "Files/tagged.md", "Files/open.md"] {
                try vault.write(path, "---\nstatus: open\ntype: prompt\n---\nherons [[Target]] \(path.contains("tagged") ? "#client" : "")\n")
            }
            try vault.write("Files/herons.csv", "bird,tag\nherons,#client\n")
            try vault.write("Target.md", "herons rest\n")
            _ = try await vault.built()
            list = HiddenList(settingsURL: vault.folder.appendingPathComponent("list")) { data in
                guard let text = String(data: data, encoding: .utf8), text != "damaged" else { throw CocoaError(.fileReadCorruptFile) }
                return text.components(separatedBy: "\n")
            }
            reader = IndexReader(databaseURL: vault.index, vaultRoot: vault.root, registry: .standard, hiddenList: list, timeLimit: .seconds(3600))
            files = NoteFiles(vaultRoot: vault.root, databaseURL: vault.index, hiddenList: list)
        }

        func hide(_ text: String) throws { try Data(text.utf8).write(to: vault.folder.appendingPathComponent("list"), options: .atomic) }

        /// Every question of the reader, for an AI.
        func answers() async throws -> [Set<String>] {
            [
                Set(try await reader.ai("herons")),
                Set(try await reader.ai("type:table")),
                Set(try await reader.items(property: "status", equals: "open", includePrivate: false).map(\.path)),
                Set(try await reader.linksIn(to: "Target.md", includePrivate: false)),
                Set(try await reader.recentItems(includePrivate: false, calendar: .current).flatMap(\.items).map(\.path)),
                Set(try await reader.aiItems(includePrivate: false, aiKinds: [.prompt]).map(\.path)),
            ]
        }
    }

    private static let every: Set<String> = ["Clients/a.md", "Files/tagged.md", "Files/open.md", "Files/herons.csv", "Target.md"]
    private static let notes: Set<String> = ["Clients/a.md", "Files/tagged.md", "Files/open.md"]

    @Test func everyAnswerFollowsTheList() async throws {
        let b = try await Bench()
        func check(_ hidden: Set<String>, _ line: String) async throws {
            let expected = [Self.every, ["Files/herons.csv"], Self.notes, Self.notes, Self.every, Self.notes].map { $0.subtracting(hidden) }
            let answers = try await b.answers()
            #expect(answers == expected, "\(line)")
            for path in Self.notes {
                #expect(try await b.reader.linksOut(of: path, includePrivate: false).isEmpty == hidden.contains(path), "\(line) \(path)")
            }
            // The person finds everything, with the lock on the right ones.
            // This registry reads no tables, so the index has no words of one.
            let index = try await b.reader.find("herons").hits
            #expect(Set(index.map(\.path)) == Self.every)
            let isByTag = line.hasPrefix("#client")
            #expect(Set(index.filter(\.item.isHiddenFromAI).map(\.path)) == (isByTag ? hidden.subtracting(["Files/herons.csv"]) : hidden), "\(line)")
            let files = try await b.files.find("herons").hits
            #expect(Set(files.map(\.path)) == Self.every.subtracting(["Files/herons.csv"]))
            #expect(Set(files.filter(\.item.isHiddenFromAI).map(\.path)) == hidden.subtracting(["Files/herons.csv"]), "\(line)")
            // "For my AIs" is still the person's own view: hidden notes stay in,
            // with the lock, with words and without.
            for query in ["herons", ""] {
                for hits in [try await b.reader.find(query, aiKinds: [.prompt]).hits, try await b.files.find(query, aiKinds: [.prompt]).hits] {
                    #expect(Set(hits.map(\.path)) == Self.notes, "\(line)")
                    #expect(Set(hits.filter(\.item.isHiddenFromAI).map(\.path)) == hidden.intersection(Self.notes), "\(line)")
                }
            }
        }
        try await check([], "none")
        let tagged: Set<String> = ["Files/tagged.md", "Files/herons.csv"]
        for (line, hidden) in [("#client", tagged), ("Clients/", ["Clients/a.md"]), ("#client\nClients/", tagged.union(["Clients/a.md"])), ("#other", []),
                               ("Files/", tagged.union(["Files/open.md"])), ("damaged", Self.every), ("", []), ("Gone/", Self.every)] {
            try b.hide(line)
            try await check(hidden, line)
        }
        // Moved in and out, with an index that knows nothing of it.
        try b.hide("Clients/")
        #expect(try await b.reader.ai("herons").contains("Files/open.md"))
        try FileManager.default.moveItem(at: b.vault.url("Files/open.md"), to: b.vault.url("Clients/open.md"))
        try FileManager.default.createSymbolicLink(at: b.vault.url("Files/open.md"), withDestinationURL: b.vault.url("Clients/open.md"))
        #expect(try await !b.reader.ai("herons").contains("Files/open.md"))
    }

    /// For an AI, hidden ones take no place of an open one. The person's own view lists them.
    @Test func limitsCountOnlyWhatIsShown() async throws {
        let b = try await Bench()
        for number in 0..<30 {
            try b.vault.write("Clients/h\(number).md", "---\ntype: prompt\n---\n# Egret\n\negret\n")
            try b.vault.write("Files/t\(number).md", "---\ntype: prompt\n---\n# Egret\n\negret #client\n")
        }
        for number in 0..<5 { try b.vault.write("Files/o\(number).md", "---\ntype: prompt\n---\nlong words about one egret among others\n") }
        _ = try await b.vault.built()
        try b.hide("#client\nClients/")
        #expect(try await b.reader.search(query: "egret", includePrivate: false, limit: 5).count == 5)
        // The person's view lists hidden notes too, with the lock, up to its own limit.
        let own = try await b.reader.find("egret", aiKinds: [.prompt]).hits
        #expect(own.count == 50)
        #expect(own.contains { $0.item.isHiddenFromAI })
        let list = b.list, vault = BaseVault(root: b.vault.root, hiddenList: list)
        let search = ToolSearch(vaultRoot: b.vault.root, databaseURL: b.vault.index, registry: .standard, hidden: try vault.hiddenFromAIs()) { path, _ in
            guard let hidden = try? vault.hiddenFromAIs(), let data = try? Data(contentsOf: b.vault.url(path)), !hidden.hides(b.vault.url(path), data),
                  let file = try? DocumentFile(reading: b.vault.url(path)) else { return nil }
            return .init(file: file, path: path, marks: .nothing) { true }
        }
        let answer = try await search.search("egret", limit: 5, seconds: 600)
        #expect(answer.hits.count == 5 && answer.hits.allSatisfy { $0.path.hasPrefix("Files/o") })
    }
}
