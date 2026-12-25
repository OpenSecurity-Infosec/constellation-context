import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Two and three programs that save the same file at the same moment, in every
/// order their steps can take, and not only in those a busy Mac happens on.
@Suite struct SaveOrderTests {
    private final class Words: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ word: String) { lock.withLock { all.append(word) } }
        var list: [String] { lock.withLock { all } }
    }

    /// A swap that others can come before and after.
    private static func swap(_ step: @escaping SaveOrders.Step) -> @Sendable (URL, URL) -> Int32 {
        { draft, file in
            step("swaps in: " + shown(draft))
            let error = VaultFile.swap(draft, file)
            step("looks at what came out: " + shown(draft))
            return error
        }
    }

    private static func shown(_ url: URL) -> String {
        (read(url) ?? "nothing").replacingOccurrences(of: "\n", with: "|")
    }

    /// What is wrong in the folder once all are done.
    private static func verdict(_ vault: BaseVault, _ folder: URL, _ words: Words) -> String? {
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let texts = names.filter { !$0.hasPrefix(".") }.compactMap { read(folder.appendingPathComponent($0)) }
        let lost = words.list.filter { word in !texts.contains { $0.contains(word) } }
        if !lost.isEmpty { return "lost \(lost), have \(texts)" }
        let drafts = names.filter { $0.hasSuffix(".context-save") }
        return drafts.isEmpty ? nil : "drafts left: \(drafts)"
    }

    /// Where a word goes: on a line of its own below what is there, into a line
    /// that has others, or on a line of its own in the middle.
    private enum Way: String, CaseIterable { case atTheEnd, inALine, ownLine }

    private static func put(_ word: String, by who: String, _ way: Way, in text: String) -> String {
        let mark = "\n" + who.uppercased()
        return switch way {
        case .atTheEnd: text + word + "\n"
        case .inALine: text.replacingOccurrences(of: mark, with: mark + " " + word)
        case .ownLine: text.replacingOccurrences(of: mark + "\n", with: mark + "\n" + word + "\n")
        }
    }

    /// A program with the note open: looks at the disk, types a word, saves.
    private static func typing(_ vault: BaseVault, _ id: UUID, _ who: String, _ way: Way, rounds: Int, _ words: Words) -> SaveOrders.Program {
        { step in
            step("opens the folder")
            let store = NoteStore(vault: vault)
            store.swap = swap(step)
            for i in 0..<rounds {
                if i > 0 {
                    step("looks at the disk")
                    store.reloadFromDisk()
                }
                let word = "\(who)\(i)."
                words.add(word)
                store.stage(id: id, text: put(word, by: who, way, in: store.note(id: id)?.text ?? ""))
                step("saves " + word)
                store.flush()
            }
            for _ in 0..<20 where store.isUnsaved(id: id) {
                step("saves again")
                store.flush(certain: true)
            }
        }
    }

    /// An AI's edits, which replace the bytes it read or do nothing.
    private static func editing(_ vault: BaseVault, _ path: String, _ who: String, _ way: Way, rounds: Int, _ words: Words) -> SaveOrders.Program {
        { step in
            let workspace = Workspace(vault: vault)
            workspace.swap = swap(step)
            for i in 0..<rounds {
                step("reads the note")
                guard let note = workspace.turnNote(path) else { continue }
                let word = "\(who)\(i)."
                step("edits " + word)
                if workspace.write(Array(put(word, by: who, way, in: note.text).utf8), to: note) { words.add(word) }
            }
        }
    }

    /// A project document, saved with the text it was made from.
    private static func document(_ vault: BaseVault, _ url: URL, _ who: String, _ way: Way, rounds: Int, _ words: Words) -> SaveOrders.Program {
        { step in
            let workspace = Workspace(vault: vault)
            workspace.swap = swap(step)
            for i in 0..<rounds {
                step("reads the document")
                let base = read(url) ?? "", word = "\(who)\(i)."
                step("saves " + word)
                if (try? workspace.apply(.writeDocument(project: "P", fileName: "D.md", text: put(word, by: who, way, in: base), base: base))) != nil { words.add(word) }
            }
        }
    }

    private struct Scene {
        let vault = tempVault(), words = Words(), id: UUID, url: URL
        var path: String { "Scratch/" + url.lastPathComponent }

        init(_ text: String) {
            let store = NoteStore(vault: vault)
            id = store.create(text: text).id
            url = store.fileURL(id: id) ?? vault.scratch
        }
        func run(_ programs: [SaveOrders.Program]) -> SaveOrders.Run {
            SaveOrders.Run(programs: programs, verdict: { verdict(vault, vault.scratch, words) })
        }
    }

    private static let text = "shared\nA\nB\nC\n"

    @Test(arguments: Way.allCases) private func find(way: Way) throws {
        let env = ProcessInfo.processInfo.environment, cost = Int(env["COST"] ?? "") ?? 3, limit = Int(env["LIMIT"] ?? "") ?? 3000
        func say(_ name: String, _ found: SaveOrders.Result) {
            print("FOUND", name, way, found.runs, found.isComplete, found.failures.first.map(\.description) ?? "none")
        }
        say("notes", SaveOrders.all(interruptions: cost, limit: limit) {
            let s = Scene(Self.text)
            return s.run(["a", "b"].map { Self.typing(s.vault, s.id, $0, way, rounds: 2, s.words) })
        })
        say("ai", SaveOrders.all(interruptions: cost, limit: limit) {
            let s = Scene(Self.text)
            return s.run([Self.typing(s.vault, s.id, "a", way, rounds: 2, s.words), Self.editing(s.vault, s.path, "b", way, rounds: 1, s.words)])
        })
        say("three", SaveOrders.all(interruptions: cost, limit: limit) {
            let s = Scene(Self.text)
            return s.run([Self.typing(s.vault, s.id, "a", way, rounds: 1, s.words), Self.typing(s.vault, s.id, "b", way, rounds: 1, s.words), Self.editing(s.vault, s.path, "c", way, rounds: 1, s.words)])
        })
        say("documents", try SaveOrders.all(interruptions: cost, limit: limit) {
            let vault = tempVault(), words = Words(), workspace = Workspace(vault: vault)
            _ = try workspace.apply(.createProject(name: "P"))
            let docs = workspace.project("P").docs, url = docs.appendingPathComponent("D.md")
            try VaultFile.create(Data(Self.text.utf8), at: url)
            return SaveOrders.Run(
                programs: ["a", "b"].map { Self.document(vault, url, $0, way, rounds: 2, words) },
                verdict: { Self.verdict(vault, docs, words) })
        })
    }
}
