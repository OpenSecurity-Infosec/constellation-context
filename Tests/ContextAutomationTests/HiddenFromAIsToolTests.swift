@testable import ContextAutomation
import ContextDomain
import ContextHarness
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Synchronization
import Testing

/// A made-up vault, and made-up settings that say what no AI ever sees.
private final class Desk: Sendable {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-tools-\(UUID().uuidString)")
    var root: URL { temp.appendingPathComponent("vault") }
    var settings: URL { temp.appendingPathComponent("support/settings.json") }
    var index: URL { temp.appendingPathComponent("support/index.sqlite") }
    var vault: BaseVault { BaseVault(root: root) }
    let shown = Mutex<[String]>([])

    init(_ list: [String]? = nil) throws {
        _ = Workspace(vault: vault)
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try hide(list)
    }

    deinit { try? FileManager.default.removeItem(at: temp) }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func put(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
    }

    /// Every AI may write, so nothing but the list is in the way.
    func hide(_ list: [String]?) throws {
        var ais: [String: Any] = ["known": ["helper": ["may": "writes"]]]
        if let list { ais["noAIEverSees"] = list }
        try JSONSerialization.data(withJSONObject: ["ais": ais]).write(to: settings, options: .atomic)
    }

    func buildIndex() async throws {
        let store = IndexStore(databaseURL: index, vaultRoot: root, registry: .context)
        _ = try await store.rebuild()
        await store.close()
    }

    /// One connection of an AI. A new one each time, or notes stay in memory.
    func ai(indexed: Bool = false) async -> AI {
        let api = Automation(
            vault: vault, tools: .patient(), openLink: { [weak self] url in self?.shown.withLock { $0.append(url.absoluteString) } },
            indexURL: indexed ? index : temp.appendingPathComponent("support/none.sqlite"), levels: AILevels(settingsURL: settings))
        _ = await MCP.respond(Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"helper","version":"1"}}}"#.utf8), automation: api)
        return AI(api: api)
    }

    func version(_ path: String) -> String { (try? Data(contentsOf: url(path))).map { NoteVersion.of($0) } ?? String(repeating: "0", count: 16) }
}

private struct AI {
    let api: Automation

    /// All the bytes an AI would get.
    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async throws -> String {
        let line = try JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .integer(1), "method": .string("tools/call"),
            "params": .object(["name": .string(tool), "arguments": .object(arguments)]),
        ]))
        return String(decoding: try #require(await MCP.respond(line, automation: api)), as: UTF8.self)
    }

    func edit(_ path: String, _ version: String, _ find: String, _ replace: String, turn: String) async throws -> String {
        try await call("edit", [
            "path": .string(path), "base": .string(version), "turn": .string(turn),
            "changes": .array([.object(["find": .string(find), "replace": .string(replace)])]),
        ])
    }
}

private let list = ["#private", "#client", "Clients/", "Projects/Acme/", "Files/Deep/"]

@Suite struct HiddenFromAIsToolTests {
    /// The files that are hidden, by a tag and by a folder, with one word in
    /// each that says which.
    private static let hidden: [(path: String, text: String)] = [
        ("Scratch/Tagged.md", "# Tagged\n\nlantern heldtag #client\n"),
        ("Scratch/Header.md", "---\ntags: [work, Client/Acme]\n---\n# Header\n\nlantern heldheader\n"),
        ("Projects/Mill/docs/Brief.md", "# Brief\n\nlantern heldbrief #CLIENT\n"),
        ("Projects/Mill/docs/data.csv", "name,tag\nlantern heldcsv,#client\n"),
        ("Projects/Mill/docs/Plan.txt.md", "Mine. #client lantern heldnote\n"),
        ("Projects/Mill/docs/Plan.txt", "lantern heldplan\n"),
        ("Files/Tagged too.md", "lantern heldfile #client\n"),
        ("Clients/Offer.md", "# Offer\n\nlantern heldoffer\n"),
        ("Clients/2027/Quote.txt", "lantern heldquote\n"),
        ("Files/Deep/Down.md", "lantern helddown\n"),
        ("Projects/Acme/context.md", "# Acme\n\nlantern heldacme\n"),
        ("Projects/Acme/docs/Terms.md", "lantern heldterms\n"),
        ("Skills/quiet-way/SKILL.md", "---\nname: quiet-way\ndescription: lantern heldskill\nmetadata:\n  context-tags: clients\n---\nheldsteps #client\n"),
        ("Clients/Pack.md", "---\ntype: pack\nitems:\n  - {\"note\": \"Files/Beside.md\"}\n---\nheldpack\n"),
        // An item that names a hidden tag hides the pack as a tag of its own would.
        ("Files/By tag.md", "---\ntype: pack\nitems:\n  - {\"tag\": \"client\"}\n---\nheldbytag\n"),
    ]

    /// A pack in the open that carries every hidden file, each way there is.
    private static let pack = packText(hidden.map(\.path) + ["Files/Beside.md"], tags: ["clients"])

    private static func packText(_ paths: [String], tags: [String] = []) -> String {
        "---\ntype: pack\nitems:\n" + paths.map { "  - {\"note\": \"\($0)\"}\n  - {\"file\": \"\($0)\", \"words_only\": true}\n  - {\"table\": \"\($0)\", \"query\": \"which\"}\n" }.joined()
            + tags.map { "  - {\"tag\": \"\($0)\"}\n" }.joined() + "---\nPacked\n"
    }

    private func open(_ desk: Desk) throws {
        try desk.put("# Open\n\nlantern for all, not a #clients thing\n", "Scratch/Open.md")
        try desk.put("# Mill\n\nlantern of the mill\n", "Projects/Mill/context.md")
        try desk.put("lantern in the open\n", "Projects/Mill/docs/Open.md")
        try desk.put("lantern beside it\n", "Files/Beside.md")
        try desk.put(Self.pack, "Files/Pack.md")
        for folder in ["Clients/2027", "Files/Deep", "Skills/quiet-way"] {
            try FileManager.default.createDirectory(at: desk.url(folder), withIntermediateDirectories: true)
        }
        // For the vault without them, Acme is a folder with nothing in it.
        try FileManager.default.createDirectory(at: desk.url("Projects/Acme/docs"), withIntermediateDirectories: true)
    }

    private func everyAnswer(_ desk: Desk, indexed: Bool) async throws -> [String] {
        let ai = await desk.ai(indexed: indexed)
        var answers = [try await ai.call("list_projects")]
        for project in ["Mill", "Acme", "acme", "Nowhere"] { answers.append(try await ai.call("print_context", ["project": .string(project)])) }
        for query in ["lantern", "heldtag", "helddown", "Brief", "Offer"] {
            for limit in [1, 3, 20] {
                answers.append(try await ai.call("search_context", ["query": .string(query), "limit": .integer(Int64(limit))]))
            }
            answers.append(try await ai.call("search_context", ["query": .string(query), "project": .string("Mill")]))
            answers.append(try await ai.call("search_context", ["query": .string(query), "project": .string("Acme")]))
        }
        for (path, _) in Self.hidden {
            for path in [path, path.uppercased(), path.replacing("Files/", with: "Files/./")] {
                answers.append(try await ai.call("read_note", ["path": .string(path)]))
                answers.append(try await ai.call("read_note", ["path": .string(path), "page": .integer(9)]))
                answers.append(try await ai.call("read_file", ["path": .string(path)]))
                answers.append(try await ai.call("read_file", ["path": .string(path), "forms": .array([.string("data")])]))
                answers.append(try await ai.call("read_pack", ["path": .string(path)]))
                answers.append(try await ai.call("show_note", ["path": .string(path)]))
                answers.append(try await ai.edit(path, String(repeating: "0", count: 16), "lantern", "lamp", turn: "t-x"))
            }
            answers.append(try await ai.call("add_document", ["project": .string("Mill"), "file": .string(desk.url(path).path)]))
        }
        answers.append(try await ai.call("add_document", ["project": .string("Acme"), "file": .string(desk.url("Scratch/Open.md").path)]))
        answers.append(try await ai.call("undo", ["turn": .string("t-x")]))
        answers.append(try await ai.call("read_pack", ["path": .string("Files/Pack.md")]))
        // The hidden skill comes with this note.
        answers.append(try await ai.call("read_note", ["path": .string("Scratch/Open.md")]))
        answers.append(try await ai.call("read_skill", ["name": .string("quiet-way"), "note": .string("Scratch/Open.md")]))
        return answers
    }

    /// Byte for byte what an AI would get if the hidden files weren't there:
    /// no count, no name, no other words. By tag and by folder, on both paths.
    @Test(arguments: [false, true]) func everyToolAnswersAsIfTheyWereGone(indexed: Bool) async throws {
        let desk = try Desk(list)
        try open(desk)
        for (path, text) in Self.hidden { try desk.put(text, path) }
        // Made without the list, as an index always is.
        try await desk.buildIndex()
        let with = try await everyAnswer(desk, indexed: indexed)
        #expect(desk.shown.withLock { $0 }.isEmpty)
        #expect(!with.contains { $0.contains("held") }, "a hidden word came out")
        #expect(with[0].contains("Mill") && !with[0].contains("Acme"))
        let last = with.suffix(3)
        #expect(last.first?.contains("lantern beside it") == true && last.dropFirst().first?.contains("lantern for all") == true)
        #expect(with[1].contains("lantern of the mill") && with[5...].contains { $0.contains("Scratch/Open.md") })

        for (path, _) in Self.hidden { try FileManager.default.removeItem(at: desk.url(path)) }
        if indexed { try await desk.buildIndex() }
        let without = try await everyAnswer(desk, indexed: indexed)
        #expect(with.count == without.count)
        for (number, pair) in zip(with, without).enumerated() { #expect(pair.0 == pair.1, "answer \(number)") }
    }

    /// They do come out when nothing hides them, or the test above says nothing.
    @Test func withoutTheListEverythingIsThere() async throws {
        let desk = try Desk(["#private"])
        try open(desk)
        for (path, text) in Self.hidden { try desk.put(text, path) }
        try await desk.buildIndex()
        let ai = await desk.ai(indexed: true)
        #expect(try await ai.call("list_projects").contains("Acme"))
        #expect(try await ai.call("print_context", ["project": .string("Acme")]).contains("heldacme"))
        for (path, text) in Self.hidden where path != "Projects/Mill/docs/Plan.txt" {
            let word = try #require(text.firstMatch(of: /held\w+/)).0
            #expect(try await ai.call("read_file", ["path": .string(path)]).contains(word), "\(path)")
            if path.hasSuffix(".md") { #expect(try await ai.call("read_note", ["path": .string(path)]).contains(word), "\(path)") }
        }
        let pack = try await ai.call("read_pack", ["path": .string("Files/Pack.md")])
        for word in ["heldtag", "heldcsv", "heldoffer", "helddown", "heldacme", "heldsteps", "heldpack"] { #expect(pack.contains(word), "\(word)") }
        #expect(try await ai.call("read_pack", ["path": .string("Clients/Pack.md")]).contains("lantern beside it"))
        #expect(try await ai.call("read_pack", ["path": .string("Files/By tag.md")]).contains("heldtag"))
        #expect(try await ai.call("read_note", ["path": .string("Scratch/Open.md")]).contains("heldskill"))
        #expect(try await ai.call("read_skill", ["name": .string("quiet-way")]).contains("heldsteps"))
        #expect(try await ai.call("search_context", ["query": .string("lantern"), "limit": .integer(20)]).contains("heldoffer"))
    }

    /// Projects/Mill/context.md hidden by tag leaves the project and its other
    /// documents where they are, as `#private` does.
    @Test func aHiddenPageIsLeftOutOfAPack() async throws {
        let desk = try Desk(list)
        try open(desk)
        try desk.put("# Mill\n\nlantern heldpage #client\n", "Projects/Mill/context.md")
        let pack = try await desk.ai().call("print_context", ["project": .string("Mill")])
        #expect(pack.contains("lantern in the open") && !pack.contains("held") && !pack.lowercased().contains("private note"))
    }

    /// The next question goes by the new list: no restart, same connection.
    @Test func aChangeCountsFromTheNextCall() async throws {
        let desk = try Desk(nil)
        try open(desk)
        try desk.put("lantern heldtag #client\n", "Scratch/Tagged.md")
        try desk.put("lantern heldoffer\n", "Clients/Offer.md")
        try await desk.buildIndex()
        for indexed in [false, true] {
            let ai = await desk.ai(indexed: indexed)
            func words() async throws -> [Bool] {
                let found = try await ai.call("search_context", ["query": .string("lantern")])
                let note = try await ai.call("read_note", ["path": .string("Scratch/Tagged.md")])
                let file = try await ai.call("read_file", ["path": .string("Clients/Offer.md")])
                let pack = try await ai.call("read_pack", ["path": .string("Files/Pack.md")])
                #expect(pack.contains("lantern beside it"))
                return [found.contains("heldtag"), found.contains("heldoffer"), note.contains("heldtag"), file.contains("heldoffer"),
                        pack.contains("heldtag"), pack.contains("heldoffer")]
            }
            try desk.hide(nil)
            #expect(try await words() == [true, true, true, true, true, true])
            try desk.hide(["#client"])
            #expect(try await words() == [false, true, false, true, false, true])
            try desk.hide(["Clients/"])
            #expect(try await words() == [true, false, true, false, true, false])
            try desk.hide(["#client/", "./Clients//"])
            #expect(try await words() == [false, false, false, false, false, false])
            try desk.hide([])
            #expect(try await words() == [true, true, true, true, true, true])
        }
    }

    /// What was given out before is not taken as leave to go on.
    @Test func aTurnInANoteThatIsHiddenNowIsMissing() async throws {
        for (hide, path) in [(["#client"], "Scratch/Note.md"), (["Projects/Mill/"], "Projects/Mill/context.md")] {
            let desk = try Desk(nil)
            let text = "one two #client\n"
            try desk.put(text, path)
            let ai = await desk.ai()
            #expect(try await ai.edit(path, desk.version(path), "one", "1", turn: "t-1").contains("Saved."))
            try desk.hide(hide)
            #expect(try await ai.edit(path, desk.version(path), "two", "2", turn: "t-1").contains("No note called"))
            let hidden = try await ai.call("undo", ["turn": .string("t-1")])
            #expect(try String(contentsOf: desk.url(path), encoding: .utf8) == "1 two #client\n")
            try FileManager.default.removeItem(at: desk.url(path))
            #expect(try await ai.call("undo", ["turn": .string("t-1")]) == hidden)
        }
    }

    /// The next AI is not on the pack's list, so the pack is not there: by any
    /// tool, in any folder.
    @Test func aClientDataPackIsMissingForWhoIsNotListed() async throws {
        for path in ["Scratch/Kit.md", "Files/Kit.md", "Projects/Mill/docs/Kit.md", "Projects/Mill/docs/kit.txt", "Projects/Mill/docs/kit.yaml", "Projects/Mill/context.md"] {
            let desk = try Desk(nil)
            try open(desk)
            // An empty live context and one kept back answer the same.
            if path.hasSuffix("context.md") { try FileManager.default.removeItem(at: desk.url(path)) }
            let isNote = path.hasSuffix(".md")
            func answers() async throws -> [String] {
                let ai = await desk.ai()
                return [
                    try await ai.call("read_note", ["path": .string(path)]), try await ai.call("read_file", ["path": .string(path)]),
                    try await ai.edit(path, desk.version(path), "heldkit", "x", turn: "t-1"),
                    try await ai.call("show_note", ["path": .string(path)]),
                    try await ai.call("create_note", ["text": .string("# Draft"), "sources": .array([.string(path)])]),
                    try await ai.call("search_context", ["query": .string("heldkit")]),
                    try await ai.call("print_context", ["project": .string("Mill")]), try await ai.call("show_note", ["path": .string(path)]),
                    try await ai.call("read_pack", ["path": .string("Files/Carrier.md")]),
                    try await ai.call("add_document", ["project": .string("Mill"), "file": .string(desk.url(path).path)]),
                    try await ai.call("list_projects"),
                ]
            }
            func kit(_ ai: String) -> String {
                "---\ntype: pack\nclient_data: true\nallowed_ais: [\"\(ai)\"]\nitems:\n  - {\"note\": \"Files/Beside.md\"}\n---\nheldkit\n"
            }
            try desk.put(Self.packText([path]), "Files/Carrier.md")
            let missing = try await answers()
            try desk.put(kit("other"), path)
            for (number, pair) in zip(try await answers(), missing).enumerated() { #expect(pair.0 == pair.1, "\(path), answer \(number)") }
            #expect(desk.shown.withLock { $0 }.isEmpty)
            // `read_pack` alone says why, and nothing of what is in it.
            let refused = try await desk.ai().call("read_pack", ["path": .string(path)])
            #expect(refused.contains("Client data") && !refused.contains("heldkit") && !refused.contains("lantern") && !refused.contains("other"))
            try desk.put(kit("helper"), path)
            #expect(try await desk.ai().call(isNote ? "read_note" : "read_file", ["path": .string(path)]).contains("heldkit"))
            #expect(try await desk.ai().call("read_pack", ["path": .string(path)]).contains("lantern beside it"))
            if path.hasPrefix("Projects/") {
                #expect(try await desk.ai().call("print_context", ["project": .string("Mill")]).contains(path.hasSuffix(".yaml") ? "kit.yaml" : "heldkit"))
            }
            if isNote, !path.hasPrefix("Files/") {
                #expect(try await desk.ai().call("show_note", ["path": .string(path)]).contains("Note opened"))
                #expect(desk.shown.withLock { $0.count } == 1)
            }
        }
    }

    /// A note a tool can't open but `read_note` can is not called missing, and
    /// one that is hidden still is.
    @Test func aNoteOutsideThePadsIsReadableNotMissing() async throws {
        let desk = try Desk(["#client"])
        try open(desk)
        try desk.put("one #client\n", "Files/Hidden.md")
        let ai = await desk.ai()
        #expect(try await ai.call("read_note", ["path": .string("Files/Beside.md")]).contains("lantern beside it"))
        let show = try await ai.call("show_note", ["path": .string("Files/Beside.md")])
        let edit = try await ai.edit("Files/Beside.md", desk.version("Files/Beside.md"), "lantern", "lamp", turn: "t-1")
        #expect(show.contains("can be read with read_note, but not opened here") && edit.contains("can be read with read_note, but not edited here"))
        for answer in [try await ai.call("show_note", ["path": .string("Files/Hidden.md")]),
                       try await ai.edit("Files/Hidden.md", desk.version("Files/Hidden.md"), "one", "1", turn: "t-1")] {
            #expect(answer.contains("No note called"))
        }
        #expect(desk.shown.withLock { $0 }.isEmpty)
        #expect(try String(contentsOf: desk.url("Files/Beside.md"), encoding: .utf8) == "lantern beside it\n")
    }

    /// The panel tells the person that AIs can't read a text over 20 MB, and
    /// `read_note` reads any folder. Every tool says such a file is missing.
    @Test func aNoteOverTheTextLimitIsMissing() async throws {
        let desk = try Desk(nil)
        for path in ["Files/Big.md", "Scratch/Big.md", "Projects/Mill/docs/Big.md"] {
            func answers() async throws -> [String] {
                let ai = await desk.ai()
                return [try await ai.call("read_note", ["path": .string(path)]), try await ai.call("read_note", ["path": .string(path), "page": .integer(2)]),
                        try await ai.call("read_file", ["path": .string(path)])]
            }
            let missing = try await answers()
            #expect(missing[0].contains("No note called"))
            // Holes, so it takes no space. One byte over.
            try desk.put("heldbig\n", path)
            let file = try FileHandle(forWritingTo: desk.url(path))
            try file.truncate(atOffset: UInt64(FileGate.largestText) + 1)
            try file.close()
            #expect(try await answers() == missing, "\(path)")
            try FileManager.default.removeItem(at: desk.url(path))
        }
        // The limit itself, not a smaller one.
        #expect(ReadNoteTool.bytes(of: desk.url("Files/None.md")) == nil)
        try desk.put("", "Files/Edge.md")
        let edge = try FileHandle(forWritingTo: desk.url("Files/Edge.md"))
        try edge.truncate(atOffset: UInt64(FileGate.largestText))
        try edge.close()
        #expect(ReadNoteTool.bytes(of: desk.url("Files/Edge.md"))?.count == FileGate.largestText)
    }

    // MARK: - When nobody knows

    @Test(arguments: ["", "{", "[]", ##"{"ais": 3}"##, ##"{"ais": {"noAIEverSees": "lost"}}"##, ##"{"ais": {"noAIEverSees": ["#a", 5]}}"##,
                      ##"{"ais": {"noAIEverSees": ["client"]}}"##, ##"{"ais": {"noAIEverSees": ["../Clients/"]}}"##, ##"{"ais": {"noAIEverSees": ["Gone/"]}}"##,
                      ##"{"ais": {"noAIEverSees": ["#a"], "noAIEverSees": []}}"##])
    func damagedSettingsGiveNothingOut(json: String) async throws {
        let desk = try Desk()
        try open(desk)
        try Data(json.utf8).write(to: desk.settings)
        let ai = await desk.ai()
        let before = try FileManager.default.subpathsOfDirectory(atPath: desk.root.path).filter { !$0.hasPrefix(".context") }.sorted()
        let calls: [(String, [String: JSONValue])] = [
            ("list_projects", [:]), ("print_context", ["project": .string("Mill")]), ("read_note", ["path": .string("Scratch/Open.md")]),
            ("read_file", ["path": .string("Files/Beside.md")]), ("search_context", ["query": .string("lantern")]),
            ("show_note", ["path": .string("Scratch/Open.md")]), ("create_note", ["text": .string("# New")]),
            ("look", [:]), ("ask", ["path": .string("Scratch/Open.md"), "question": .string("Which?"), "choices": .array([.string("A"), .string("B")])]),
            ("show", ["path": .string("Scratch/Open.md")]), ("take", ["key": .string("one")]),
            ("report", ["line": .string("w-one"), "key": .string("two"), "status": .string("done"), "text": .string("Finished")]),
            ("add_document", ["project": .string("Mill"), "file": .string(desk.url("Files/Beside.md").path)]), ("undo", ["turn": .string("t-1")]),
            ("read_skill", ["name": .string("client-report")]), ("read_pack", ["path": .string("Files/Pack.md")]),
            ("edit", ["path": .string("Scratch/Open.md"), "base": .string(desk.version("Scratch/Open.md")),
                      "changes": .array([.object(["find": .string("for"), "replace": .string("4")])])]),
        ]
        #expect(Set(calls.map(\.0)) == Set(ToolRegistry.standard.names))
        for (tool, arguments) in calls {
            let answer = try await ai.call(tool, arguments)
            #expect(answer.contains(HiddenListError.message) && answer.contains(#""isError":true"#) && !answer.contains("lantern"), "\(tool)")
        }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: desk.root.path).filter { !$0.hasPrefix(".context") }.sorted() == before)

        // Unreadable as a file, and put right again.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: desk.settings.path)
        #expect(try await ai.call("list_projects").contains(HiddenListError.message))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: desk.settings.path)
        try desk.hide(["#private"])
        #expect(try await ai.call("list_projects").contains("Mill"))
        // The pack does hold something to give out.
        #expect(try await ai.call("read_pack", ["path": .string("Files/Pack.md")]).contains("lantern beside it"))
        // No file at all is somebody who never chose anything.
        try FileManager.default.removeItem(at: desk.settings)
        try desk.put("lantern heldown #private\n", "Scratch/Own.md")
        #expect(try await ai.call("search_context", ["query": .string("lantern")]).contains("Scratch/Open.md"))
        #expect(try await !ai.call("search_context", ["query": .string("lantern")]).contains("heldown"))
    }

    // MARK: - The setting is the person's

    /// By every tool that writes, and every way to name the file.
    @Test func noToolCanWriteTheSettings() async throws {
        let desk = try Desk(["#client"])
        try open(desk)
        let before = try Data(contentsOf: desk.settings)
        // The worst case: the settings lie in the vault, or are linked there.
        try FileManager.default.createSymbolicLink(at: desk.url("Scratch/settings.md"), withDestinationURL: desk.settings)
        try FileManager.default.createSymbolicLink(at: desk.url("Projects/Mill/docs/settings.md"), withDestinationURL: desk.settings)
        try FileManager.default.createSymbolicLink(at: desk.url("Projects/support"), withDestinationURL: desk.settings.deletingLastPathComponent())
        let ai = await desk.ai()
        let version = NoteVersion.of(before)
        for path in ["Scratch/settings.md", "Projects/Mill/docs/settings.md", "../support/settings.json", "Scratch/../../support/settings.json",
                     desk.settings.path, "Projects/support/settings.json", "Projects/support/docs/settings.json"] {
            #expect(try await ai.edit(path, version, "#client", "#other", turn: "t-1").contains("isError\":true"), "\(path)")
        }
        let copy = desk.temp.appendingPathComponent("settings.json")
        try Data("{}".utf8).write(to: copy)
        for project in ["../../support", "..", "support", "Mill"] {
            _ = try await ai.call("add_document", ["project": .string(project), "file": .string(copy.path)])
        }
        for text in ["settings.json\n{}", "../support/settings.json\n", "# ../../support/settings.json"] {
            _ = try await ai.call("create_note", ["text": .string(text), "key": .string("../support/settings.json")])
        }
        _ = try await ai.call("undo", ["turn": .string("../../support/settings.json")])
        _ = try await ai.call("show_note", ["path": .string("../support/settings.json")])
        #expect(try Data(contentsOf: desk.settings) == before)
        #expect(SettingsRegistry.info("ais.noAIEverSees")?.aiMayChange == false)
        #expect(Set(ToolRegistry.standard.tools.filter(\.mutates).map(\.name)) == ["add_document", "create_note", "edit", "undo", "show_note", "look", "ask", "show", "take", "report"], "a new tool that writes belongs here")
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.settings.deletingLastPathComponent().path) == ["settings.json"])
    }

    // MARK: - Everything mixed

    /// Notes, tags, folders, moves and changes of the list in any order, with
    /// an index that is behind. What is hidden is worked out here on its own.
    @Test(arguments: 0..<4) func nothingHiddenEverComesOut(round: Int) async throws {
        var rng = SeededRandom(seed: 0xA10D ^ UInt64(round) &* 7_919)
        func pick<T>(_ all: [T]) -> T { all[Int(rng.next() % UInt64(all.count))] }
        let desk = try Desk([])
        let folders = ["Scratch", "Projects/Mill/docs", "Projects/Acme/docs", "Clients", "Clients/Größe", "Files", "Files/Deep"]
        for folder in folders { try FileManager.default.createDirectory(at: desk.url(folder), withIntermediateDirectories: true) }
        for project in ["Mill", "Acme"] { try desk.put("# \(project)\n", "Projects/\(project)/context.md") }
        /// How a tag is written, and what it is.
        let marks: [(text: String, tag: String)] = [
            ("", ""), ("", ""), ("#client", "client"), ("(#Client/Acme)", "client/acme"), ("#clients", "clients"), ("#caf\u{E9}", "café"),
            ("#cafe\u{301}/bar", "café/bar"), ("#cafes", "cafes"), ("#РАБОТА", "работа"), ("#private", "private"),
        ]
        let entries: [(line: String, tag: String, folder: String)] = [
            ("#client", "client", ""), ("#café", "café", ""), ("#CAFE\u{301}", "café", ""), ("#работа", "работа", ""), ("#client/acme", "client/acme", ""),
            ("Clients/", "", "Clients"), ("Clients/Gro\u{308}ße/", "", "Clients/Größe"), ("files/deep/", "", "Files/Deep"), ("Projects/Acme/", "", "Projects/Acme"),
            ("Projects/Mill/docs/", "", "Projects/Mill/docs"),
        ]
        struct Note { var path: String, word: String, tag: String }
        var notes: [Note] = [], listed: [(line: String, tag: String, folder: String)] = []
        func isHidden(_ note: Note) -> Bool {
            if note.tag == "private" { return true }
            return listed.contains { entry in
                entry.folder.isEmpty ? note.tag == entry.tag || note.tag.hasPrefix(entry.tag + "/") : note.path.hasPrefix(entry.folder + "/")
            }
        }
        var cameOut = 0, stayed = 0
        for step in 0..<40 {
            switch rng.next() % 8 {
            case 0...3:
                let mark = pick(marks), word = "word\(round)x\(step)y", path = "\(pick(folders))/n\(step).\(pick(["md", "md", "txt"]))"
                let text = path.hasSuffix(".md") && rng.next() % 2 == 0 && !mark.tag.isEmpty
                    ? "---\ntags:\n  - \(mark.text.filter { !"()".contains($0) })\n---\nlantern \(word)\n" : "lantern \(word) \(mark.text)\n"
                try desk.put(text.replacing("- #", with: rng.next() % 2 == 0 ? "- " : "- \"#").replacing(/(- "#.*)\n/) { $0.1 + "\"\n" }, path)
                notes.append(Note(path: path, word: word, tag: mark.tag))
            case 4 where !notes.isEmpty:
                let at = Int(rng.next() % UInt64(notes.count)), to = "\(pick(folders))/m\(step).\((notes[at].path as NSString).pathExtension)"
                try FileManager.default.moveItem(at: desk.url(notes[at].path), to: desk.url(to))
                notes[at].path = to
            case 5: try await desk.buildIndex()
            default:
                listed = entries.filter { _ in rng.next() % 4 == 0 }
                try desk.hide(listed.map(\.line))
            }
            guard step % 4 == 3 else { continue }
            try desk.put("---\ntype: pack\nitems:\n" + notes.map { "  - {\"note\": \"\($0.path)\"}\n" }.joined() + "---\n", "Files/Pack.md")
            for indexed in [false, true] {
                let ai = await desk.ai(indexed: indexed)
                let pack = try await ai.call("read_pack", ["path": .string("Files/Pack.md")])
                let found = try await ai.call("search_context", ["query": .string("lantern"), "limit": .integer(20)])
                let packs = try await ai.call("print_context", ["project": .string("Mill")]) + ai.call("print_context", ["project": .string("Acme")])
                for note in notes {
                    let isHidden = isHidden(note)
                    let read = try await ai.call("read_file", ["path": .string(note.path)])
                    let page = try await ai.call("read_note", ["path": .string(note.path)])
                    let one = try await ai.call("search_context", ["query": .string(note.word)])
                    if isHidden {
                        stayed += 1
                        let edit = try await ai.edit(note.path, String(repeating: "0", count: 16), note.word, "x", turn: "t-1")
                        #expect(![found, packs, read, page, edit, pack].contains { $0.contains(note.word) }, "\(note) \(listed)")
                        // The query itself is never repeated in the answer.
                        #expect(!one.contains(note.word) && !one.contains(note.path), "\(note) \(listed)")
                        #expect(read.contains("No note called"))
                    } else {
                        cameOut += 1
                        #expect(read.contains(note.word) && one.contains(note.word) && pack.contains(note.word), "\(note) \(listed)")
                        #expect(page.contains(note.word) == note.path.hasSuffix(".md"), "\(note) \(listed)")
                    }
                }
            }
        }
        #expect(cameOut > 20 && stayed > 20)
    }
}
