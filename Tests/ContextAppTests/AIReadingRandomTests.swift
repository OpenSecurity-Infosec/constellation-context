import AppKit
@testable import ContextApp
import ContextAutomation
import ContextDocuments
import ContextDomain
import ContextIndex
@testable import ContextStore
@testable import ContextVault
import CryptoKit
import Foundation
import Testing

/// Marks, renames, saves by another program, and undo, in any order. After
/// each step no word the person left out comes out of `read_file`,
/// `read_note`, `search_context` or `print_context`, and a file held back
/// gives none of its words.
@MainActor
@Suite(.serialized) struct AIReadingRandomTests {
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
    }

    private static let docs = "Projects/Larkspur/docs/"
    private static let words = ["zephyr", "quokka"]

    private func body(_ word: String) -> String {
        (1...6).map { "\(word)\($0) is written here and nowhere else." }.joined(separator: "\n\n") + "\n"
    }

    private func tools(_ desk: FileDesk) -> Automation {
        var limits = HandoverLimits()
        (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
        let maker = HandoverMaker(limits: limits)
        return Automation(
            vault: desk.vault,
            tools: ToolRegistry([ReadFileTool(maker: maker), ReadNoteTool(maker: maker), PrintContextTool(), SearchContextTool()]),
            indexURL: desk.vault.state.appendingPathComponent("absent.sqlite"))
    }

    /// Every answer the tools give about one file, as text. A refusal is
    /// text too: it must not carry the file's words either.
    private func answers(_ desk: FileDesk, path: String, token: String) async -> [String: String] {
        let api = tools(desk)
        func text(_ name: String, _ arguments: [String: JSONValue]) async -> String {
            do { return try await api.call(name, arguments: arguments).plainText } catch { return "\(error)" }
        }
        var all: [String: String] = [:]
        all["read_file"] = await text("read_file", ["path": .string(path), "forms": .array([.string("words")]), "max_tokens": .integer(25_000)])
        all["read_note"] = await text("read_note", ["path": .string(path)])
        all["print_context"] = await text("print_context", ["project": .string("Larkspur")])
        all["search_context"] = await text("search_context", ["query": .string(token), "limit": .integer(20)])
        return all
    }

    private func token(_ text: String) -> String? {
        for word in Self.words { if let range = text.range(of: "\(word)\\d", options: .regularExpression) { return String(text[range]) } }
        return nil
    }

    /// Where each of the two files is now, found by what it says.
    private func place(_ desk: FileDesk, _ word: String) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: desk.url(Self.docs).path)) ?? []
        for name in names.sorted() {
            let text = (try? String(contentsOf: desk.url(Self.docs + name), encoding: .utf8)) ?? ""
            if text.contains("\(word)1 is written") { return Self.docs + name }
        }
        return nil
    }

    private func open(_ desk: FileDesk, _ path: String) async throws -> AIReading {
        if desk.model.ai.isOpen { desk.model.toggleAIReading() }
        desk.model.selection = nil
        desk.model.selection = .doc(project: "Larkspur", fileName: (path as NSString).lastPathComponent)
        desk.model.toggleAIReading()
        try await desk.until("the panel for \(path)") { desk.model.ai.reading?.path == path }
        return try #require(desk.model.ai.reading)
    }

    /// What must be true of every answer, from the panel's own list.
    private func check(_ desk: FileDesk, word: String, _ seed: UInt64, _ step: Int, _ what: String) async throws {
        let path = try #require(place(desk, word), "seed \(seed) step \(step): where is \(word)?")
        let reading = try await open(desk, path)
        let tag = "seed \(seed) step \(step) after \(what), \(word), \(reading.standing)"
        let all = (1...6).map { "\(word)\($0)" }
        var out = Set(reading.rows.filter(\.isLeftOut).compactMap { token($0.text) })
        // A file the AIs don't get at all gives none of its words.
        if !reading.standing.isOut { out = Set(all) }
        for one in all {
            let found = await answers(desk, path: path, token: one)
            if out.contains(one) {
                for (tool, text) in found { #expect(!text.contains(one), "\(tag): \(one) came out of \(tool)") }
            }
        }
        // And what is kept is not lost: the file as a file has it.
        if reading.standing.isOut, reading.leftOut.count < all.count {
            let file = await answers(desk, path: path, token: all[0])["read_file"] ?? ""
            for one in all where !out.contains(one) { #expect(file.contains(one), "\(tag): \(one) went missing from read_file") }
        }
    }

    @Test(arguments: [UInt64(1), 7, 2026]) func noLeftOutWordComesOutWhateverTheOrder(seed: UInt64) async throws {
        var dice = Dice(state: seed)
        let desk = try FileDesk { _ in }
        defer { desk.end() }
        try desk.workspace.apply(.createProject(name: "Larkspur"))
        try SampleFiles.write(Data(body("zephyr").utf8), Self.docs + "plan.md", in: desk.vault.root)
        try SampleFiles.write(Data(body("quokka").utf8), Self.docs + "memo.txt", in: desk.vault.root)
        let undo = try #require(desk.window.undoManager)
        undo.groupsByEvent = false
        var renamed = 0
        for step in 1...14 {
            let word = Self.words[Int(dice.next() % 2)]
            let path = try #require(place(desk, word))
            let reading = try await open(desk, path)
            let ai = desk.model.ai
            var what = ""
            func grouped(_ work: () -> Void) { undo.beginUndoGrouping(); work(); undo.endUndoGrouping() }
            switch dice.next() % 7 {
            case 0, 1, 2:
                what = "mark"
                if let row = reading.rows.randomElement(using: &dice), reading.canMark { grouped { ai.toggle(row.id) } }
            case 3:
                what = "keep"
                if reading.canMark { grouped { ai.keepFromAIs(!ai.isKept) } }
            case 4:
                what = "outside save"
                // Another program writes the companion: some parts out, then and there.
                let marks = reading.pages.all.map(\.mark).filter { _ in dice.next() % 3 == 0 }
                let name = (path as NSString).lastPathComponent
                let text = "---\nsource: \(name)\nsource_hash: \(reading.hash)\n"
                    + (marks.isEmpty ? "" : "leave_out:\n" + marks.map { "  - \"\($0)\"\n" }.joined()) + "---\nMine.\n"
                try SampleFiles.write(Data(text.utf8), path + ".md", in: desk.vault.root)
            case 5:
                what = "rename"
                renamed += 1
                let name = (path as NSString).lastPathComponent
                grouped { desk.model.rename(.doc(project: "Larkspur", fileName: name), to: "Renamed\(renamed)") }
            default:
                what = dice.next() % 3 == 0 ? "redo" : "undo"
                if what == "redo" { undo.redo() } else { undo.undo() }
            }
            await ai.settle()
            for word in Self.words { try await check(desk, word: word, seed, step, what) }
        }
    }

    /// The comparison would mean nothing if the tools never found a word.
    @Test func theSearchFindsAWordNobodyLeftOut() async throws {
        let desk = try FileDesk { _ in }
        defer { desk.end() }
        try desk.workspace.apply(.createProject(name: "Larkspur"))
        try SampleFiles.write(Data(body("zephyr").utf8), Self.docs + "plan.md", in: desk.vault.root)
        try SampleFiles.write(Data(body("quokka").utf8), Self.docs + "memo.txt", in: desk.vault.root)
        let found = await answers(desk, path: Self.docs + "plan.md", token: "zephyr3")
        #expect(found["search_context"]?.contains("zephyr3") == true)
        #expect(found["read_note"]?.contains("zephyr3") == true)
        #expect(found["print_context"]?.contains("zephyr3") == true)
        #expect(found["read_file"]?.contains("zephyr3") == true)
        let memo = await answers(desk, path: Self.docs + "memo.txt", token: "quokka2")
        #expect(memo["search_context"]?.contains("quokka2") == true)
        #expect(memo["read_file"]?.contains("quokka2") == true)
    }
}
