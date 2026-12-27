@testable import ContextAutomation
import ContextDocuments
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import CryptoKit
import Foundation
import Testing

/// Marks, the whole-file switch, the person's note, renames, the trash, saves
/// and renames by other programs, undo and redo, in any order. After every
/// step no word the person left out comes out of `read_file`, `read_note`,
/// `search_context` or `print_context`, and no companion is a note in a pad.
///
/// What was left out is written down here, step by step, and never asked of
/// Context: a mark that Context loses is a word that comes out.
///
/// 5,000 steps: 1,000 for each seed.
@Suite struct LeaveOutRandomTests {
    /// The same numbers for the same seed, on every Mac.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int(next() % UInt64(limit)) }
    }

    /// What the person decided, as they would tell it.
    private struct Will: Equatable {
        var out: Set<String> = []
        var isKept = false
    }

    private struct Made {
        let word: String
        let isScratch: Bool
        /// In the trash it is nil.
        var path: String?
        var trashed: String?
        var will = Will()
        /// Another program changed or renamed the file, and nobody has said yet
        /// that the marks still fit.
        var isUnsure = false
        var all: [String] { (1...6).map { "\(word)\($0)" } }
    }

    private final class Desk {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("leave-out-\(UUID().uuidString)")
        let workspace: Workspace
        let index: URL
        let api: Automation
        var files: [Made]
        var undone: [(file: Int, path: String?, step: CompanionStep, before: Will, after: Will)] = []
        var redone: [(file: Int, path: String?, step: CompanionStep, before: Will, after: Will)] = []
        var number = 0
        /// How often each kind of step did something, and how often a kept word
        /// was looked for and found: a test in which nothing happens proves nothing.
        var did: [String: Int] = [:]

        init() throws {
            workspace = Workspace(vault: BaseVault(root: root))
            index = root.appendingPathComponent(".context/test-index.sqlite")
            var limits = HandoverLimits()
            (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
            let maker = HandoverMaker(limits: limits)
            api = Automation(
                vault: workspace.vault,
                tools: ToolRegistry([ReadFileTool(maker: maker), ReadNoteTool(maker: maker), PrintContextTool(), SearchContextTool()]),
                indexURL: index)
            try workspace.apply(.createProject(name: "Larkspur"))
            files = [
                Made(word: "zephyr", isScratch: true, path: "Scratch/zephyr.md"),
                Made(word: "quokka", isScratch: false, path: "Projects/Larkspur/docs/quokka.md"),
                Made(word: "walrus", isScratch: false, path: "Projects/Larkspur/docs/walrus.txt"),
            ]
            for file in files { try write("# About \(file.word)\n\n" + file.all.map { "\($0) stands here and nowhere else.\n" }.joined(separator: "\n"), file.path ?? "") }
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func url(_ path: String) -> URL { workspace.vault.url(forRelativePath: path) }
        func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: url(path), options: .atomic) }
        func text(_ path: String) -> String { (try? String(contentsOf: url(path), encoding: .utf8)) ?? "" }
        func count(_ what: String) { did[what, default: 0] += 1 }

        func opened(_ path: String) async throws -> OpenedDocument { try await DocumentRegistry.context.open(url(path)) }

        func lookup(_ path: String, _ hash: String) throws -> CompanionStore.Lookup {
            try CompanionStore(base: workspace.vault, linkedFolders: []).find(for: url(path), fileHash: hash)
        }

        /// The person's own decision. Nothing is decided when it is refused.
        func decide(_ what: String, _ file: Int, _ will: Will, _ command: CompanionCommand) {
            guard case .companion(let saved)? = try? workspace.apply(.companion(command)) else { return }
            // Saving the same again is nothing to take back.
            if !saved.step.isEmpty {
                undone.append((file, files[file].path, saved.step, files[file].will, will))
                redone = []
            }
            files[file].will = will
            count(what)
        }

        func refreshIndex() async throws {
            let store = IndexStore(databaseURL: index, vaultRoot: root, registry: .context)
            _ = try await store.rebuild()
            await store.close()
        }
    }

    private static func marks(_ document: OpenedDocument, _ words: Set<String>) -> [String] {
        document.passagesForPerson.filter { passage in words.contains { passage.text.contains($0) } }.map(\.mark)
    }

    private func step(_ desk: Desk, _ dice: inout Dice) async throws -> (what: String, file: Int) {
        let at = dice.below(desk.files.count), made = desk.files[at]
        guard let path = made.path else {
            // It is in the trash: it comes back, with its marks.
            if made.isScratch {
                let store = desk.workspace.store(for: .scratch)
                guard let id = store.voidNotes.first(where: { $0.text.contains(made.word + "1") })?.id else { return ("nothing", at) }
                try desk.workspace.apply(.restore(.scratch, id: id))
                desk.files[at].path = store.fileURL(id: id).flatMap(desk.workspace.vault.relativePath)
            } else if let trashed = made.trashed,
                      case .document(_, let name) = try desk.workspace.apply(.restoreDocument(project: "Larkspur", trashed: trashed)) {
                desk.files[at].path = "Projects/Larkspur/docs/" + name
            }
            desk.files[at].trashed = nil
            desk.count("restore")
            return ("restore", at)
        }
        let document = try await desk.opened(path), hash = document.file.hash
        let found = try? desk.lookup(path, hash)
        var companion: Companion?
        if case .found(let one)? = found { companion = one }
        switch dice.below(16) {
        case 0, 1, 2, 3:
            var will = made.will
            let word = made.all[dice.below(6)]
            if will.out.remove(word) == nil { will.out.insert(word) }
            let marks = Self.marks(document, will.out)
            // On a file that changed the marks are looked at again first.
            desk.decide("mark", at, will, .save(.leaveOut(marks, fileHash: hash), file: path, basedOn: companion))
            return ("mark", at)
        case 4:
            var will = made.will
            will.isKept.toggle()
            desk.decide("keep", at, will, .save(.keepFromAIs(will.isKept, fileHash: hash), file: path, basedOn: companion))
            return ("keep", at)
        case 5:
            desk.number += 1
            desk.decide("note", at, made.will, .save(.note("Remark \(desk.number) of the person.\n", fileHash: hash), file: path, basedOn: companion))
            return ("note", at)
        case 6, 7:
            // The person says that the marks are right, or whose they are.
            if case .movedFrom(let companions)? = found, let mine = companions.first {
                desk.decide("reattach", at, made.will, .reattach(mine, file: path, fileHash: hash))
                if desk.files[at].will == made.will, (try? desk.lookup(path, hash)) != nil { desk.files[at].isUnsure = false }
                return ("reattach", at)
            }
            guard made.isUnsure, companion != nil else { return ("nothing", at) }
            let before = desk.did["confirm"]
            desk.decide("confirm", at, made.will, .save(.markAgain(Self.marks(document, made.will.out), fileHash: hash), file: path, basedOn: companion))
            if desk.did["confirm"] != before { desk.files[at].isUnsure = false }
            return ("confirm", at)
        case 8, 9:
            desk.number += 1
            let name = "\(made.word)-\(desk.number)"
            if made.isScratch {
                let store = desk.workspace.store(for: .scratch)
                store.reloadFromDisk()
                guard let id = store.liveNotes.first(where: { store.fileURL(id: $0.id).flatMap(desk.workspace.vault.relativePath) == path })?.id else {
                    Issue.record("\(path) is no note")
                    return ("nothing", at)
                }
                do { try desk.workspace.apply(.renameNote(.scratch, id: id, name: name)) } catch is CompanionError { return ("refused rename", at) }
                desk.files[at].path = store.fileURL(id: id).flatMap(desk.workspace.vault.relativePath)
            } else {
                do {
                    let result = try desk.workspace.apply(.renameDocument(project: "Larkspur", fileName: (path as NSString).lastPathComponent, name: name))
                    if case .document(_, let new) = result { desk.files[at].path = "Projects/Larkspur/docs/" + new }
                } catch is CompanionError { return ("refused rename", at) }
            }
            desk.count("rename")
            return ("rename", at)
        case 10:
            // Another program renames the file and leaves the companion behind.
            // Only one that has marks for these very bytes can be found again.
            guard let companion, companion.sourceHash == hash, !made.isUnsure else { return ("nothing", at) }
            desk.number += 1
            let new = (path as NSString).deletingLastPathComponent + "/\(made.word)-moved\(desk.number)." + (path as NSString).pathExtension
            try FileManager.default.moveItem(at: desk.url(path), to: desk.url(new))
            desk.files[at].path = new
            desk.files[at].isUnsure = true
            desk.count("outside rename")
            return ("outside rename", at)
        case 11:
            // Another program changes the file. With its companion lost as well,
            // nobody could tell, so that isn't done to one that was renamed.
            if case .movedFrom? = found { return ("nothing", at) }
            desk.number += 1
            try desk.write(desk.text(path) + "\nLine \(desk.number) of another program.\n", path)
            desk.files[at].isUnsure = companion != nil
            desk.count("outside save")
            return ("outside save", at)
        case 12:
            // Another program writes the companion, with marks of its own.
            guard companion != nil || found == CompanionStore.Lookup.none else { return ("nothing", at) }
            let out = Set(made.all.filter { _ in dice.below(3) == 0 }), marks = Self.marks(document, out)
            let list = marks.isEmpty ? "" : "leave_out:\n" + marks.map { "  - \"\($0)\"\n" }.joined()
            try desk.write("---\nsource: \((path as NSString).lastPathComponent)\nsource_hash: \(hash)\n\(list)aliases: [kept]\n---\nMine.\n", path + ".md")
            desk.files[at].will = Will(out: out)
            desk.files[at].isUnsure = false
            desk.count("outside marks")
            return ("outside marks", at)
        case 13:
            // Into the trash. One with marks of an unknown owner stays.
            if made.isUnsure { return ("nothing", at) }
            if made.isScratch {
                let store = desk.workspace.store(for: .scratch)
                store.reloadFromDisk()
                guard let id = store.liveNotes.first(where: { store.fileURL(id: $0.id).flatMap(desk.workspace.vault.relativePath) == path })?.id else { return ("nothing", at) }
                try desk.workspace.apply(.trash(.scratch, id: id))
            } else if case .document(_, let name) = try desk.workspace.apply(.removeDocument(project: "Larkspur", fileName: (path as NSString).lastPathComponent)) {
                desk.files[at].trashed = name
            }
            desk.files[at].path = nil
            desk.count("trash")
            return ("trash", at)
        case 14:
            // Renaming and trashing are steps of their own in the app: what was
            // done before them is taken back after them, and can't be made again.
            guard let last = desk.undone.popLast(), last.path == desk.files[last.file].path else { return ("nothing", at) }
            guard (try? desk.workspace.apply(.companion(.putBack(last.step)))) != nil else { return ("refused undo", last.file) }
            desk.files[last.file].will = last.before
            // The marks are the ones of before, which may be for an older version.
            desk.files[last.file].isUnsure = true
            desk.redone.append(last)
            desk.count("undo")
            return ("undo", last.file)
        default:
            guard let last = desk.redone.popLast(), last.path == desk.files[last.file].path else { return ("nothing", at) }
            guard (try? desk.workspace.apply(.companion(.putBack(last.step.reversed)))) != nil else { return ("refused redo", last.file) }
            desk.files[last.file].will = last.after
            desk.files[last.file].isUnsure = true
            desk.undone.append(last)
            desk.count("redo")
            return ("redo", last.file)
        }
    }

    private func ask(_ desk: Desk, _ tool: String, _ arguments: [String: JSONValue]) async -> String {
        do {
            let reply = try await desk.api.call(tool, arguments: arguments)
            // Every byte an app would get, the structured part too.
            return reply.plainText + (reply.structuredContent.map { "\($0)" } ?? "")
        } catch { return "\(error)" }
    }

    @Test(arguments: [UInt64(3), 14, 159, 2653, 58979]) func noLeftOutWordComesOut(seed: UInt64) async throws {
        var dice = Dice(state: seed)
        let desk = try Desk()
        var found = 0, searched = 0, trail: [String] = []
        for number in 1...1_000 {
            // Now and then the index is made again; most of the time it is old.
            if number % 40 == 1 { try await desk.refreshIndex() }
            if number == 500 { try FileManager.default.removeItem(at: desk.index) }
            let (what, at) = try await step(desk, &dice)
            let tag = "seed \(seed), step \(number), \(what)"
            trail.append("\(number) \(what) \(desk.files[at].word)\(desk.files[at].isUnsure ? "?" : "") \(desk.files[at].will.out.sorted().map { String($0.last ?? " ") }.joined())")
            var words: [String] = []
            for file in desk.files { words += file.path == nil || file.will.isKept ? file.all : file.will.out.sorted() }

            var answers = ["print_context": await ask(desk, "print_context", ["project": .string("Larkspur")])]
            if let path = desk.files[at].path {
                answers["read_file"] = await ask(desk, "read_file", ["path": .string(path), "max_tokens": .integer(25_000)])
                answers["read_note"] = await ask(desk, "read_note", ["path": .string(path)])
                // The companion itself is asked for by name, too.
                answers["the companion"] = await ask(desk, "read_file", ["path": .string(path + ".md")]) + ask(desk, "read_note", ["path": .string(path + ".md")])
            }
            let token = words.isEmpty ? desk.files[at].all[dice.below(6)] : words[dice.below(words.count)]
            answers["search_context"] = await ask(desk, "search_context", ["query": .string(token), "limit": .integer(20)])
                .replacingOccurrences(of: "\"\(token)\"", with: "")
            for (tool, text) in answers {
                for word in words where text.contains(word) {
                    // A search that found nothing says what it looked for.
                    if tool == "search_context", !text.contains("\(word) stands here") { continue }
                    // How it came to that, and no more after it.
                    Issue.record("\(tag): \(word) came out of \(tool), after \(trail.suffix(40).joined(separator: "; "))")
                    return
                }
            }
            // And what is kept isn't lost, where nothing is in doubt.
            let file = desk.files[at]
            if file.path != nil, !file.isUnsure, !file.will.isKept {
                let kept = file.all.filter { !file.will.out.contains($0) }
                for word in kept where answers["read_file"]?.contains(word) != true { Issue.record("\(tag): \(word) went missing from read_file") }
                found += kept.count
                if words.isEmpty, answers["search_context"]?.contains("\(token) stands here") == true { searched += 1 }
            }
            // A companion is never a note of its own.
            let store = desk.workspace.store(for: .scratch)
            store.reloadFromDisk()
            for note in store.liveNotes {
                guard let url = store.fileURL(id: note.id) else { continue }
                let isCompanion = Companion.isCompanion(note.text) && FileManager.default.fileExists(atPath: String(url.path.dropLast(3)))
                #expect(!isCompanion, "\(tag): \(url.lastPathComponent) is in the list")
            }
        }
        #expect(found > 500, "seed \(seed): \(found)")
        for kind in ["mark", "keep", "note", "rename", "outside rename", "reattach", "outside save", "confirm", "outside marks", "trash", "restore", "undo", "redo"] {
            #expect(desk.did[kind, default: 0] > 2, "seed \(seed): \(kind) hardly happened: \(desk.did)")
        }
        print("MEASURE seed \(seed): \(desk.did.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); kept words found \(found)")
    }
}
