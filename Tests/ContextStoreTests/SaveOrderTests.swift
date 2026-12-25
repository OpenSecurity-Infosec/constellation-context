import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Two and three programs that save the same file at the same moment, in every
/// order their steps can take, and not only in those a busy Mac happens on.
///
/// `SAVE_ORDERS=20000` tries so many orders of each scene and each way to type,
/// with more interruptions, and as many by chance.
@Suite struct SaveOrderTests {
    private final class Words: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = [], saved = Set<String>()
        func add(_ word: String) { lock.withLock { all.append(word) } }
        func wasSaved(_ word: String) { lock.withLock { _ = saved.insert(word) } }
        /// Somebody who doesn't look put `text` over the file. What was saved
        /// before and isn't in it is gone, and nobody can know.
        func wereWrittenOver(by text: String) { lock.withLock { all.removeAll { saved.contains($0) && !text.contains($0) } } }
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
                if !store.isUnsaved(id: id) { words.wasSaved(word) }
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

    /// Boards: joined whole by their owner, who tries again when another
    /// program was there first.
    private static func drawing(_ url: URL, _ who: String, _ words: Words) -> SaveOrders.Program {
        { step in
            let word = "\(who)0."
            for _ in 0..<20 {
                step("reads the board")
                guard let old = read(url) else { return }
                step("saves " + word)
                if FileSave.replace(Data(old.utf8), with: Data((old + word + "\n").utf8), at: url, hidden: .onlyPrivate, swap: swap(step)) {
                    words.add(word)
                    return
                }
            }
        }
    }

    /// Another editor: writes a new file over whatever is there by then.
    private static func blind(_ url: URL, _ who: String, _ way: Way, _ words: Words) -> SaveOrders.Program {
        { step in
            step("reads the file")
            let text = put("\(who)0.", by: who, way, in: read(url) ?? "")
            step("writes over the file")
            words.wereWrittenOver(by: text)
            words.add("\(who)0.")
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
    }

    private struct Scene {
        let vault = tempVault(), words = Words(), id: UUID, url: URL
        var path: String { "Scratch/" + url.lastPathComponent }

        init(_ text: String = "shared\nA\nB\nC\n") {
            let store = NoteStore(vault: vault)
            id = store.create(text: text).id
            url = store.fileURL(id: id) ?? vault.scratch
        }
        func typing(_ who: String, _ way: Way, _ rounds: Int) -> SaveOrders.Program { SaveOrderTests.typing(vault, id, who, way, rounds: rounds, words) }
        func editing(_ who: String, _ way: Way, _ rounds: Int) -> SaveOrders.Program { SaveOrderTests.editing(vault, path, who, way, rounds: rounds, words) }
        func run(_ programs: [SaveOrders.Program]) -> SaveOrders.Run {
            SaveOrders.Run(programs: programs, verdict: { verdict(vault, vault.scratch, words) })
        }
    }

    private static let deep = ProcessInfo.processInfo.environment["SAVE_ORDERS"].flatMap { Int($0) }
    /// The one that lost words is enough for every day.
    private static let ways: [Way] = deep == nil ? [.ownLine] : Way.allCases

    private static func check(interruptions: Int, _ make: () throws -> SaveOrders.Run) rethrows {
        let found = try SaveOrders.all(interruptions: deep == nil ? interruptions : 6, limit: deep ?? .max, make)
        #expect(found.failures.isEmpty, "\(found.failures)")
        #expect(found.isComplete || deep != nil)
        guard let deep, found.failures.isEmpty else { return }
        let more = try SaveOrders.some(deep, seed: 0x9E37_79B9_7F4A_7C15, make)
        print("orders tried: \(found.runs) and \(more.runs) by chance")
        #expect(more.failures.isEmpty, "\(more.failures)")
    }

    // MARK: - The orders that lost words

    /// A has read the note and is about to save. B saves b0 and, a moment
    /// later, b1. Now A's swap puts its text there, which has neither, and
    /// takes out B's. Before A has joined them in, B looks at the file. It had
    /// b0 when B began to save b1, so B took b0 for deleted. A puts all of it
    /// back; then B's second swap takes that out, and its own text, without
    /// b0, stays.
    @Test func theOtherProgramHasNotSeenTheLastSave() {
        let scene = Scene()
        let order = [0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 0, 0, 1, 1]
        let trace = SaveOrders.play(scene.run([scene.typing("a", .ownLine, 1), scene.typing("b", .ownLine, 2)]), order)
        #expect(trace.map(\.who).starts(with: order))
        #expect(read(scene.url) == "shared\nA\na0.\nB\nb1.\nb0.\nC\n")
        let what = Self.verdict(scene.vault, scene.vault.scratch, scene.words)
        #expect(what == nil)
    }

    /// B is an AI's edit. It takes out A's a0, which it didn't expect, and is
    /// about to put it back. A looks at the file, finds B's text without a0,
    /// types a1 and saves. B puts a0 back, takes out a1, puts that back, and
    /// threw a0 away.
    @Test func aSaveOnTopOfOneThatIsTakenBack() {
        let scene = Scene("shared\n")
        let order = [1, 1, 1, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 1, 1]
        let trace = SaveOrders.play(scene.run([scene.typing("a", .atTheEnd, 2), scene.editing("b", .atTheEnd, 1)]), order)
        #expect(trace.map(\.who).starts(with: order))
        #expect(read(scene.url) == "shared\nb0.\na1.\n")
        let what = Self.verdict(scene.vault, scene.vault.scratch, scene.words)
        #expect(what == nil)
    }

    /// C has saved c0. A's edit takes it out, and goes on to put it back. B's
    /// edit was made with c0 and takes out A's, which it puts back as well.
    /// A finds B's text, which has c0, so c0 seemed safe; but B takes that away.
    @Test func twoTakeTheirSavesBackAtOnce() {
        let run = Self.boards()
        let order = [2, 2, 0, 2, 1, 0, 2, 1, 2, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1]
        _ = SaveOrders.play(run, order)
        let what = run.verdict()
        #expect(what == nil)
    }

    // MARK: - All orders

    @Test(arguments: ways) private func twoType(way: Way) {
        Self.check(interruptions: 4) {
            let scene = Scene()
            return scene.run([scene.typing("a", way, 1), scene.typing("b", way, 2)])
        }
    }

    @Test(arguments: ways) private func oneTypesAndAnAIEdits(way: Way) {
        Self.check(interruptions: 3) {
            let scene = Scene()
            return scene.run([scene.typing("a", way, 2), scene.editing("b", way, 1)])
        }
    }

    @Test(arguments: ways) private func twoTypeAndAnAIEdits(way: Way) {
        Self.check(interruptions: 2) {
            let scene = Scene()
            return scene.run([scene.typing("a", way, 1), scene.typing("b", way, 1), scene.editing("c", way, 1)])
        }
    }

    @Test(arguments: ways) private func twoSaveADocument(way: Way) throws {
        try Self.check(interruptions: 4) {
            let vault = tempVault(), words = Words(), workspace = Workspace(vault: vault)
            _ = try workspace.apply(.createProject(name: "P"))
            let docs = workspace.project("P").docs, url = docs.appendingPathComponent("D.md")
            try VaultFile.create(Data("shared\nA\nB\nC\n".utf8), at: url)
            return SaveOrders.Run(
                programs: [Self.document(vault, url, "a", way, rounds: 1, words), Self.document(vault, url, "b", way, rounds: 2, words)],
                verdict: { Self.verdict(vault, docs, words) })
        }
    }

    @Test func threeSaveABoard() {
        Self.check(interruptions: 2) { Self.boards() }
    }

    private static func boards() -> SaveOrders.Run {
        let vault = tempVault(), words = Words(), url = vault.root.appendingPathComponent("Plan.excalidraw.md")
        try? vault.ensure()
        try? Data("board\n".utf8).write(to: url)
        return SaveOrders.Run(
            programs: ["a", "b", "c"].map { drawing(url, $0, words) },
            verdict: { verdict(vault, vault.root, words) })
    }

    /// Its words stay, and so do ours that weren't in the file before.
    @Test(arguments: ways) private func twoTypeAndAnotherEditorDoesNotLook(way: Way) {
        Self.check(interruptions: 2) {
            let scene = Scene()
            return scene.run([scene.typing("a", way, 1), scene.typing("b", way, 1), Self.blind(scene.url, "c", way, scene.words)])
        }
    }
}
