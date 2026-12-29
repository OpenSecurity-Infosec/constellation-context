@testable import ContextAutomation
import ContextDomain
import CryptoKit
import ContextStore
import ContextVault
import Foundation
import Testing

/// A made-up vault, and a home folder with made-up settings.
private final class Bench {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("edit-tool-\(UUID().uuidString)")
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("edit-home-\(UUID().uuidString)")
    var settings: URL { home.appendingPathComponent("Library/Application Support/ConstellationContext/settings.json") }
    var vault: BaseVault { BaseVault(root: root) }

    init() throws {
        _ = Workspace(vault: vault)
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    deinit { for folder in [root, home] { try? FileManager.default.removeItem(at: folder) } }

    func put(_ text: String, _ path: String = "Scratch/Note.md") throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func text(_ path: String = "Scratch/Note.md") throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(path)), as: UTF8.self)
    }

    func allow(_ json: String) throws { try Data(json.utf8).write(to: settings) }
    func allow(_ names: [String: String], trusted: Bool = true) throws {
        let known = names.map { "\"\($0)\": {\"may\": \"\($1)\"}" }.joined(separator: ", ")
        try allow("{\"ais\": {\"known\": {\(known)}, \"trustedEditsSaveRightAway\": \(trusted)}}")
    }

    /// One connection of an AI that calls itself `name`.
    func ai(_ name: String?) async -> AI {
        let api = Automation(vault: vault, openLink: { _ in }, indexURL: root.appendingPathComponent(".context/none.sqlite"),
                             levels: AILevels(settingsURL: settings))
        let ai = AI(api: api, bench: self)
        await ai.hello(name)
        return ai
    }

    /// Lines in, answers out, through the real `contextctl`.
    func process() throws -> (process: Process, input: FileHandle, output: FileHandle) {
        let process = Process(), input = Pipe(), output = Pipe()
        process.environment = ["CFFIXED_USER_HOME": home.path]
        process.executableURL = Bundle(for: Bench.self).bundleURL.deletingLastPathComponent().appendingPathComponent("contextctl")
        process.arguments = ["--vault", root.path, "mcp"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, input.fileHandleForWriting, output.fileHandleForReading)
    }
}

private struct Answer: Equatable {
    var text: String
    var data: [String: JSONValue]
    var failed: Bool

    init(_ message: Data) throws {
        let result = try #require(JSONDecoder().decode(JSONValue.self, from: message).objectValue?["result"]?.objectValue)
        text = (result["content"]?.arrayValue ?? []).compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n")
        data = result["structuredContent"]?.objectValue ?? [:]
        failed = result["isError"]?.boolValue ?? false
    }

    subscript(_ key: String) -> String? { data[key]?.stringValue }
    var states: [String?] { data["notes"]?.arrayValue?.map { $0.objectValue?["state"]?.stringValue } ?? [] }
}

private func line(_ tool: String, _ arguments: [String: JSONValue]) throws -> Data {
    try JSONEncoder().encode(JSONValue.object([
        "jsonrpc": .string("2.0"), "id": .integer(1), "method": .string("tools/call"),
        "params": .object(["name": .string(tool), "arguments": .object(arguments)]),
    ]))
}

private func hello(_ name: String?) throws -> Data {
    try JSONEncoder().encode(JSONValue.object([
        "jsonrpc": .string("2.0"), "id": .integer(0), "method": .string("initialize"),
        "params": .object(name.map { ["clientInfo": .object(["name": .string($0), "version": .string("1")])] } ?? [:]),
    ]))
}

private func editing(_ path: String, _ base: String, _ changes: [(String, String)], turn: String?, did: String? = nil) -> [String: JSONValue] {
    var arguments: [String: JSONValue] = [
        "path": .string(path), "base": .string(base),
        "changes": .array(changes.map { .object(["find": .string($0.0), "replace": .string($0.1), "why": .string("because")]) }),
    ]
    if let turn { arguments["turn"] = .string(turn) }
    if let did { arguments["did"] = .string(did) }
    return arguments
}

private let nowhere = String(repeating: "0", count: 16)

private struct AI {
    let api: Automation
    let bench: Bench

    func hello(_ name: String?) async { _ = await MCP.respond((try? ContextAutomationTests.hello(name)) ?? Data(), automation: api) }

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> Answer {
        try Answer(#require(await MCP.respond(line(tool, arguments), automation: api)))
    }

    func edit(_ changes: [(String, String)], _ path: String = "Scratch/Note.md", base: String? = nil, turn: String? = nil) async throws -> Answer {
        let version = base ?? (try? Data(contentsOf: bench.root.appendingPathComponent(path))).map { NoteVersion.of($0) } ?? nowhere
        return try await call("edit", editing(path, version, changes, turn: turn))
    }

    func undo(_ turn: String) async throws -> Answer { try await call("undo", ["turn": .string(turn)]) }
}

private let readsOnly = "This AI (helper) may read notes but not change them. Nothing was changed. Only the person can change that, in Context, under Settings, AIs."

@Suite struct EditToolTests {
    // MARK: Levels

    @Test(arguments: ["reads", "suggests", "writes", "writes, held", "nobody set it", "no name"])
    func everyLevelInEveryCase(level: String) async throws {
        let b = try Bench()
        if level != "nobody set it" { try b.allow(["helper": level.components(separatedBy: ",")[0]], trusted: level != "writes, held") }
        let ai = await b.ai(level == "no name" ? nil : "helper")
        let page = "# Plan\n\nOne two three. Two four.\nPassword: Zebra-41x-Lamp\n"
        try b.put(page)
        for (path, text) in [
            "Scratch/Private.md": "#private\n" + page, "Clipboard/Copy.md": page, ".trash/Gone.md": page, ".context/x.md": page, "Files/Out.md": page,
            "Scratch/Locked.md": page, "Scratch/Note.png.md": "---\nleave_out: [p1]\n---\n" + page,
        ] { try b.put(text, path) }
        try b.put(page, "../\(b.home.lastPathComponent)/linked/Other.md")
        try FileManager.default.createSymbolicLink(at: b.root.appendingPathComponent("Scratch/Link.md"), withDestinationURL: b.home.appendingPathComponent("linked/Other.md"))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: b.root.appendingPathComponent("Scratch/Locked.md").path)

        func missing(_ path: String) -> String { "No note called \(path). Check the path and try again." }
        let changes = [("One", "1")]
        let refused: [(Answer, String)] = [
            (try await ai.edit([("nine", "9")]), "Change 1: those words are not in the note. Nothing was changed. Read it with read_note and copy them exactly, spaces and line ends too. Words that are blacked out can't be found."),
            (try await ai.edit([("One", "1"), ("wo", "x")]), "Change 2: those words are in the note 3 times. Nothing was changed. Include more of the text around the one you mean."),
            (try await ai.edit([("nine", "9")], base: nowhere), "Change 1: the note has changed since you read it, and those words are gone. Nothing was changed. Read it again with read_note and edit that version."),
            (try await ai.edit(changes, base: "abc"), "`base` must be the version read_note gave: 16 characters, 0 to 9 and a to f."),
            (try await ai.edit([]), "Send at least one change."),
            (try await ai.edit([("One", "One")]), "Change 1: `find` and `replace` are the same."),
            (try await ai.edit([("One", String(repeating: "x", count: 200_000))]), "The edit is 200010 characters long. Send at most 200000 at a time."),
            (try await ai.edit([("[blacked out]", "x")]), BlackOut.markRefusal),
            (try await ai.edit([("One", "[Blacked-Out]")]), BlackOut.markRefusal),
            (try await ai.edit(changes, turn: "../x"), "`turn` must be 1 to 64 letters, digits or hyphens."),
            (try await ai.edit([("Password", "Animal")]), AgentEditError.wouldShowSecret.message),
        ] + (try await ["Scratch/None.md", "Scratch/Private.md", "Clipboard/Copy.md", ".trash/Gone.md", ".context/x.md", "Scratch/Link.md",
             "Scratch/Note.png.md", "../x.md", "Files/None.md"].asyncEdits(ai, changes)).map { ($0.1, missing($0.0)) }
            // `read_note` gives this one, so it is not said to be missing.
            + [(try await ai.edit(changes, "Files/Out.md"), "Files/Out.md can be read with read_note, but not edited here. Nothing was done. "
                + "Only notes in Scratch, and the context.md and docs of a project, can be edited.")]
        let mayEdit = level == "suggests" || level.hasPrefix("writes")
        for (answer, words) in refused {
            #expect(answer.failed && answer.data.isEmpty)
            #expect(answer.text == (mayEdit ? words : level == "no name" ? LevelRefusal.message(for: nil) : readsOnly))
        }
        let locked = try await ai.edit(changes, "Scratch/Locked.md")
        if level == "writes" { #expect(locked.text == "The note is read-only, so it was not changed.") }
        #expect(try b.text("Scratch/Locked.md") == page)
        #expect(try b.text() == page)

        let done = try await ai.edit(changes), after = page.replacingOccurrences(of: "One", with: "1")
        switch level {
        case "writes":
            let turn = try #require(done["turn"]), version = NoteVersion.of(Data(after.utf8))
            #expect(done.text == "Saved. The note is now version \(version). This is turn \(turn). Send that as `turn` with more edits of the same work, or to undo to take it back.")
            #expect(done["state"] == "saved" && done["version"] == version && done["path"] == "Scratch/Note.md")
            #expect(try b.text() == after)
            let undone = try await ai.undo(turn)
            #expect(undone.text == "Scratch/Note.md: taken back. It is now version \(NoteVersion.of(Data(page.utf8))).")
            #expect(undone.states == ["undone"])
            #expect(try await ai.undo(turn).text == "There is nothing left to take back in this turn.")
        case "suggests", "writes, held":
            let turn = try #require(done["turn"]), version = NoteVersion.of(Data(page.utf8))
            #expect(done.text.hasPrefix("Waiting for the person to keep it. The note has not changed: it is still version \(version)."))
            #expect(done["state"] == "waiting")
            let app = Workspace(vault: b.vault)
            #expect(try app.agentTurn(turn)?.waiting.map(\.replace) == ["1"])
            #expect(try await ai.edit(changes, turn: turn).text.hasPrefix("Change 1: you already have a change waiting on those words."))
            let undone = try await ai.undo(turn)
            #expect(undone.states == ["nothing_saved"])
            #expect(undone.text == "Scratch/Note.md: nothing of yours is in the note. What was waiting is withdrawn.")
            #expect(try app.agentTurn(turn)?.waiting.isEmpty == true)
        default:
            #expect(done.failed && done.text == (level == "no name" ? LevelRefusal.message(for: nil) : readsOnly))
            #expect(try await ai.undo("t-1") == done)
            // What was there before works at every level.
            #expect(try await !ai.call("create_note", ["text": .string("# New")]).failed)
            #expect(try await ai.call("read_note", ["path": .string("Scratch/Note.md")])["text"] == page.replacingOccurrences(of: "Zebra-41x-Lamp", with: BlackOut.mark))
        }
        #expect(try b.text() == page)
        for path in ["Clipboard/Copy.md", ".trash/Gone.md", ".context/x.md", "Files/Out.md"] { #expect(try b.text(path) == page) }
        #expect(try String(contentsOf: b.home.appendingPathComponent("linked/Other.md"), encoding: .utf8) == page)
    }

    /// Only a file that clearly says so lets an AI change anything.
    @Test func aSettingsFileInDoubtMeansReads() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.put("one two three")
        for json in [
            nil, "", "{", "[]", "null", #"{"ais": []}"#, #"{"ais": {"known": []}}"#, #"{"ais": {"known": {"helper": "writes"}}}"#,
            #"{"ais": {"known": {"helper": {"may": "rules"}}}}"#, #"{"ais": {"known": {"helper": {"may": true}}}}"#,
            #"{"ais": {"known": {"Helper": {"may": "writes"}}}}"#,
            // From a later version: a rule this one can't follow.
            #"{"ais": {"known": {"helper": {"may": "writes", "folders": ["Projects"]}}}}"#,
            #"{"ais": {"paused": true, "known": {"helper": {"may": "writes"}}}}"#,
        ] {
            if let json { try b.allow(json) }
            let answer = try await ai.edit([("one", "1")])
            // One that can't be read may have said what to keep from AIs too.
            let isUnreadable = ["", "{", "[]", "null", #"{"ais": []}"#].contains(json)
            #expect(answer.failed && answer.text == (isUnreadable ? HiddenListError.message : readsOnly), "\(json ?? "missing")")
        }
        // Other settings from a later version say nothing about AIs.
        try b.allow(#"{"newThing": 3, "ais": {"known": {"helper": {"may": "writes"}}, "trustedEditsSaveRightAway": "sometimes"}}"#)
        #expect(try await ai.edit([("one", "1")])["state"] == "waiting")
        #expect(try b.text() == "one two three")
        // Nobody handed the server a file: it doesn't go looking for one.
        #expect(Automation(vault: b.vault).levels.grant(for: "helper").level == .reads)
    }

    @Test func aLevelChangedBetweenTwoCallsCountsAtOnce() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.put("one two three")
        try b.allow(["helper": "writes"])
        let turn = try #require(try await ai.edit([("one", "1")])["turn"])
        try b.allow(["helper": "suggests"])
        #expect(try await ai.edit([("two", "2")], turn: turn)["state"] == "waiting")
        #expect(try b.text() == "1 two three")
        // It may not write now, so what is in the note stays.
        let undone = try await ai.undo(turn)
        #expect(undone.states == ["stays_saved"] && undone.text.contains("only the person can undo them"))
        #expect(try b.text() == "1 two three")
        try b.allow(["helper": "reads"])
        #expect(try await ai.undo(turn).text == readsOnly)
        try b.allow(["helper": "writes"])
        #expect(try await ai.undo(turn).states == ["undone"])
        #expect(try b.text() == "one two three")
    }

    // MARK: Still writing, and Stop

    /// `more` keeps the turn open, the edit without it ends it.
    @Test func anAISaysWhetherMoreFollows() async throws {
        let b = try Bench(), ai = await b.ai("helper"), app = Workspace(vault: b.vault)
        try b.put("one two three")
        try b.allow(["helper": "suggests"])
        func edit(_ find: String, _ turn: String?, _ more: JSONValue?) async throws -> Answer {
            var arguments = editing("Scratch/Note.md", NoteVersion.of(Data(try b.text().utf8)), [(find, "x")], turn: turn)
            if let more { arguments["more"] = more }
            return try await ai.call("edit", arguments)
        }
        let turn = try #require(try await edit("one", nil, .bool(true))["turn"])
        #expect(try app.agentTurn(turn)?.isWriting(at: Date()) == true)
        #expect(try await edit("two", turn, .string("yes")).failed)
        #expect(try await edit("two", turn, nil)["state"] == "waiting")
        #expect(try app.agentTurn(turn)?.isWriting(at: Date()) == false)
        #expect(try await edit("three", turn, .bool(true))["state"] == "waiting")
        #expect(try app.agentTurn(turn)?.isWriting(at: Date()) == true)
        // An AI that takes its work back is done with it.
        #expect(try await ai.undo(turn).states == ["nothing_saved"])
        #expect(try app.agentTurn(turn)?.isWriting(at: Date()) == false)
    }

    @Test(arguments: ["suggests", "writes"]) func afterStopTheAIIsToldAndNothingChanges(level: String) async throws {
        let b = try Bench(), ai = await b.ai("helper"), app = Workspace(vault: b.vault)
        try b.put("one two three")
        try b.allow(["helper": level])
        let turn = try #require(try await ai.edit([("one", "1")])["turn"]), text = try b.text()
        try app.apply(.turn(.stop(turn: turn)))
        let record = try app.agentTurn(turn)
        let refused = try await ai.edit([("two", "2")], turn: turn)
        #expect(refused.failed && refused.text == AgentEditError.stopped.message && refused.text.hasPrefix("The person pressed Stop"))
        #expect(try b.text() == text)
        #expect(try app.agentTurn(turn) == record)
        // Another AI hears nothing of it, and other work goes on.
        try b.allow(["helper": level, "other": level])
        #expect(try await b.ai("other").edit([("two", "2")], turn: turn).text == AgentEditError.turnTaken.message)
        #expect(try await !ai.edit([("three", "3")]).failed)
        // Taking back its own is not writing on.
        #expect(try await ai.undo(turn).states == [level == "writes" ? "undone" : "nothing_saved"])
    }

    // MARK: Names

    @Test func namesAreCleaned() {
        #expect(AgentName.clean("claude-code") == "claude-code")
        #expect(AgentName.clean(" my\n\u{A0}\u{2800}helper\u{200B}\u{7}\u{202E} ") == "my helper")
        for empty in [nil, "", " \n", "\u{200B}\u{3164}", "\u{2800}"] { #expect(AgentName.clean(empty) == nil) }
        for long in [String(repeating: "x", count: 5_000_000), "e" + String(repeating: "\u{301}", count: 5_000), String(repeating: "👩‍👩‍👧 ", count: 90)] {
            #expect((1...64).contains(AgentName.clean(long)?.unicodeScalars.count ?? 0))
        }
    }

    @Test func aNameIsGivenOnce() async throws {
        let b = try Bench(), ai = await b.ai("reader")
        try b.put("one two three")
        try b.allow(["helper": "writes"])
        await ai.hello("helper")
        #expect(try await ai.edit([("one", "1")]).text.hasPrefix("This AI (reader) may read notes"))
        // No name on the first `initialize` counts too: a later one does not
        // bring another AI's level with it.
        for first in [nil, ""] {
            let unnamed = await b.ai(first)
            await unnamed.hello("helper")
            #expect(try await unnamed.edit([("one", "1")]).text == LevelRefusal.message(for: nil))
        }
    }

    /// A companion file beside a Markdown note can mark it private or leave
    /// parts out, and `read_note` must not show it whole then, any more than
    /// `edit` (through `FileGate`) may touch it.
    @Test func readNoteRespectsCompanionFiles() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "writes"])
        let page = "one two\n", path = "Scratch/Marked.md"
        try b.put(page, path)
        let hash = SHA256.hash(data: Data(page.utf8)).map { String(format: "%02x", $0) }.joined()
        func companion(_ hash: String, _ leaveOut: Bool, _ body: String = "") -> String {
            "---\nsource: Marked.md\nsource_hash: \(hash)\n" + (leaveOut ? "leave_out: [p1]\n" : "") + "---\n" + body
        }
        let missing = "No note called \(path). Check the path and try again."
        for blocked in [
            "#private\n",
            companion(hash, true), companion(hash, true, "#private\n"),
            companion(hash, false, "#private\n"),
            companion(String(repeating: "0", count: 64), true),
            "---\nsource_hash: 12\n---\n",
        ] {
            try b.put(blocked, path + ".md")
            let read = try await ai.call("read_note", ["path": .string(path)])
            #expect(read.failed && read.text == missing, "\(blocked.prefix(40))")
            #expect(try await ai.edit([("one", "1")], path).text == missing)
        }
        for allowed in [companion(hash, false, "a note about it\n"), "just my own words\n"] {
            try b.put(allowed, path + ".md")
            #expect(try await !ai.call("read_note", ["path": .string(path)]).failed, "\(allowed.prefix(40))")
        }
        try? FileManager.default.removeItem(at: b.root.appendingPathComponent(path + ".md"))
        #expect(try await !ai.call("read_note", ["path": .string(path)]).failed)
        #expect(try b.text(path) == page)
    }

    /// The other ways a file's text or name goes out.
    @Test func everyToolRespectsAPrivateCompanion() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "writes"])
        _ = try Workspace(vault: b.vault).apply(.createProject(name: "Marsh"))
        try b.put("LIVE words\n", "Projects/Marsh/context.md")
        try b.put("words\n", "Scratch/Plan.md")
        let file = b.root.appendingPathComponent("Scratch/Plan.md").path
        func add(_ path: String) async throws -> Answer { try await ai.call("add_document", ["project": .string("Marsh"), "file": .string(path)]) }
        func show(_ path: String) async throws -> Answer { try await ai.call("show_note", ["path": .string(path)]) }
        let (noFile, noNote) = (try await add(file + "x"), try await show("Scratch/Planx.md"))
        #expect(noFile.failed && noNote.failed)

        try b.put("#private\n", "Scratch/Plan.md.md")
        try b.put("#private\n", "Projects/Marsh/context.md.md")
        let (hiddenFile, hiddenNote) = (try await add(file), try await show("Scratch/Plan.md"))
        #expect(hiddenFile.failed && hiddenFile.text == noFile.text.replacingOccurrences(of: "Plan.mdx", with: "Plan.md"))
        #expect(hiddenNote.failed && hiddenNote.text == noNote.text.replacingOccurrences(of: "Planx.md", with: "Plan.md"))
        #expect(try await !ai.call("print_context", ["project": .string("Marsh")]).text.contains("LIVE"))

        try b.put("my words\n", "Scratch/Plan.md.md")
        try b.put("my words\n", "Projects/Marsh/context.md.md")
        #expect(try await !add(file).failed)
        #expect(try await !show("Scratch/Plan.md").failed)
        #expect(try await ai.call("print_context", ["project": .string("Marsh")]).text.contains("LIVE"))
    }

    /// Foundation takes one of two equal keys without a word.
    @Test func aKeyThatIsThereTwiceLetsEverybodyOnlyRead() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("twice-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        func may(_ json: String) throws -> AILevel {
            try Data(json.utf8).write(to: file)
            return AILevels(settingsURL: file).grant(for: "helper").level
        }
        let helper = #""helper": {"may": "writes"}"#
        for bad in [
            #"{"ais": {"known": {"helper": {"may": "writes", "may": "reads"}}}}"#,
            #"{"ais": {"known": {"helper": {"may": "reads", "may": "writes"}}}}"#,
            #"{"ais": {"known": {"helper": {"may": "writes", "may": "reads", "may": "writes"}}}}"#,
            #"{"ais": {"known": {"helper": {"may": "writes", "m\u0061y": "reads"}}}}"#,
            #"{"ais": {"known": {\#(helper), "helper": {"may": "reads"}}}}"#,
            #"{"ais": {"known": {\#(helper), "helper": {}}}}"#,
            #"{"ais": {"known": {\#(helper)}, "known": {}}}"#,
            #"{"ais": {"known": {\#(helper)}}, "ais": {}}"#,
            "{\"ais\": {\"known\": {\(helper), \"caf\u{e9}\": {\"may\": \"reads\"}, \"cafe\u{301}\": {\"may\": \"writes\"}}}}",
        ] { #expect(try may(bad) == .reads, "\(bad)") }
        for good in [
            #"{"ais": {"known": {\#(helper)}}}"#,
            #"{"ais": {"known": {\#(helper), "a \"b\" \\": {"may": "reads"}, "\\\"": {"may": "reads"}, "\u0022": {"may": "reads"}}}}"#,
            #"{"other": ["a", 1, true, null, {"x": "\\"}], "ais": {"known": {\#(helper)}}}"#,
        ] { #expect(try may(good) == .writes, "\(good)") }
    }

    @Test func turnsBelongToOneAI() async throws {
        let b = try Bench()
        try b.put("one two three")
        try b.allow(["helper": "writes", "other": "writes"])
        let helper = await b.ai("helper"), other = await b.ai("other")
        #expect(try await !helper.edit([("one", "1")], turn: "t-1").failed)
        #expect(try await other.edit([("two", "2")], turn: "t-1").text == "That turn id is already in use. Pick a new one.")
        let theirs = try await other.undo("t-1")
        #expect(theirs.failed && theirs.text == "You have no turn with that id. Use the `turn` that edit answered with.")
        #expect(try await other.undo("t-none") == theirs)
        #expect(try b.text() == "1 two three")
        // The same AI, connected again.
        #expect(try await b.ai("helper").undo("t-1").states == ["undone"])
        #expect(try b.text() == "one two three")
    }

    // MARK: What may not be told

    @Test func aPrivateNoteAnswersAsNoNoteInEveryCase() async throws {
        let b = try Bench()
        try b.allow(["helper": "writes"])
        let ai = await b.ai("helper")
        try b.put("one one", "Scratch/Mine.md")
        let taken = await b.ai("someone")
        try b.allow(["helper": "writes", "someone": "writes"])
        #expect(try await !taken.edit([("one one", "x")], "Scratch/Mine.md", turn: "t-taken").failed)
        for (changes, base, turn) in [
            ([("two", "2")], nil, nil), ([("one", "1")], nil, nil), ([("one", "1")], nowhere, nil), ([("one", "1")], "bad", nil),
            ([], nil, nil), ([("", "1")], nil, nil), ([("[blacked out]", "1")], nil, nil), ([("two", "2")], nil, "t-taken"), ([("two", "2")], nil, "?"),
        ] as [([(String, String)], String?, String?)] {
            for header in ["#private\n", "---\nprivate: yes\n---\n"] {
                let path = "Scratch/Same.md"
                try? FileManager.default.removeItem(at: b.root.appendingPathComponent(path))
                let missing = try await ai.edit(changes, path, base: base, turn: turn)
                try b.put(header + "one one two", path)
                #expect(try await ai.edit(changes, path, base: base, turn: turn) == missing)
                #expect(try b.text(path) == header + "one one two")
            }
        }
        // A picture's or a note's companion can say it is private too.
        try b.put("one", "Scratch/Marked.md")
        for companion in ["#private", "---\nsource: Marked.md\nleave_out: [p1]\n---\n"] {
            try b.put(companion, "Scratch/Marked.md.md")
            #expect(try await ai.edit([("one", "1")], "Scratch/Marked.md").text == "No note called Scratch/Marked.md. Check the path and try again.")
        }
        #expect(try b.text("Scratch/Marked.md") == "one")
    }

    @Test func aNoteMadePrivateAfterTheEditIsMissing() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "writes"])
        try b.put("one two")
        let turn = try #require(try await ai.edit([("one", "1")])["turn"])
        try b.put("1 two #private")
        let answer = try await ai.undo(turn)
        #expect(answer.states == ["missing"])
        #expect(answer.text == "Scratch/Note.md: no note there any more, so nothing was taken back.")
        #expect(try b.text() == "1 two #private")
    }

    @Test func aPasswordStaysHiddenAndAsItIs() async throws {
        let b = try Bench(), ai = await b.ai("helper"), secret = "Zebra-41x-Lamp"
        try b.allow(["helper": "writes"])
        let page = "# Shop\n\nLogin page\nPassword: \(secret)\nZebra crossing\n"
        try b.put(page)
        // "Zebra" is there once, as far as the AI can know.
        #expect(try await !ai.edit([("Zebra", "Horse"), ("Login page", "Sign-in page")]).failed)
        #expect(try b.text() == "# Shop\n\nSign-in page\nPassword: \(secret)\nHorse crossing\n")
        let now = try b.text()
        // A guess at it is answered the same, right or wrong.
        let wrong = try await ai.edit([("Password: Y", "x")])
        for guess in ["Password: Z", "Password: \(secret)", secret, "ebra-41", "-Lamp\nHorse"] {
            #expect(try await ai.edit([(guess, "x")]) == wrong)
        }
        // Nor can the words beside it be changed so that it shows.
        for (find, replace) in [("Password", "Animal"), ("Password:", ""), ("Password: ", "Password is long, and here is a story.\n\n\n")] {
            let answer = try await ai.edit([(find, replace)])
            #expect(answer.failed && !answer.text.contains("41x"), "\(find)")
        }
        #expect(try b.text() == now)
        #expect(try await ai.call("read_note", ["path": .string("Scratch/Note.md")])["text"]?.contains("41x") == false)
    }

    /// The same for "the wifi password is sunflower".
    @Test func aPasswordInPlainWordsStaysHiddenAndAsItIs() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "writes"])
        let page = "# Shop\n\nThe wifi password is sunflower.\nTom has sunflower too.\nThe printer is new.\n"
        try b.put(page)
        let wrong = try await ai.edit([("the wifi password is rose", "x")])
        for guess in ["sunflower", "password is sunflower", "has sunflower", "flower too"] { #expect(try await ai.edit([(guess, "x")]) == wrong, "\(guess)") }
        // "The wifi word is sunflower" would show it to the next AI.
        for (find, replace) in [("password", "word"), ("wifi password is", "wall says")] { #expect(try await ai.edit([(find, replace)]).text == AgentEditError.wouldShowSecret.message) }
        #expect(try await !ai.edit([("The printer is new.", "The printer is old.")]).failed)
        #expect(try b.text() == page.replacingOccurrences(of: "new", with: "old"))
    }

    /// The AI wrote the label, the person the password.
    @Test func undoDoesNotShowAPasswordEither() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "writes"])
        try b.put("Shop\nLogin\nEnd\n")
        let turn = try #require(try await ai.edit([("Login", "Password: ")])["turn"])
        try b.put("Shop\nPassword: Zebra-41x-Lamp\nEnd\n")
        let answer = try await ai.undo(turn)
        #expect(answer.states == ["needs_person"])
        #expect(answer.text == "Scratch/Note.md: left as it is. Only the person can decide this one, in Context, under What the AIs changed.")
        #expect(try b.text() == "Shop\nPassword: Zebra-41x-Lamp\nEnd\n")
        // The person can.
        #expect(throws: Never.self) { try Workspace(vault: b.vault).apply(.turn(.undo(turn: turn))) }
        #expect(try b.text() == "Shop\nLoginZebra-41x-Lamp\nEnd\n")
    }

    @Test func turnsAndVersionsAreNeverTakenForSecrets() {
        for i in 0..<3_000 {
            let text = "Saved. The note is now version \(NoteVersion.of(Data("\(i)".utf8))). This is turn \(EditTool.newTurn()). Send that as `turn`"
            #expect(BlackOut.cover(text).spots.isEmpty, "\(text)")
        }
    }

    // MARK: The person at work

    @Test func unsavedWordsInTheAppWin() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "writes"])
        try b.put("first line\n\nsecond line\n\nthird line\n")
        let app = Workspace(vault: b.vault).store(for: .scratch)
        let id = try #require(app.liveNotes.first?.id)
        app.stage(id: id, text: "first line\n\nsecond line, typed\n\nthird line\n")
        // contextctl can't see them, so it says what is true of the file.
        #expect(try await ai.edit([("third", "last")])["state"] == "saved")
        #expect(try await ai.edit([("second line", "other")])["state"] == "saved")
        app.flush()
        #expect(try b.text() == "first line\n\nsecond line, typed\n\nlast line\n")
        // It has to read again before it can touch that line.
        #expect(try await ai.edit([("other", "x")], base: nowhere).text.contains("Read it again with read_note"))
    }

    @Test func sevenNotesTaggedAndTakenBack() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "writes"])
        let paths = (1...7).map { "Scratch/Note \($0).md" }
        func original(_ path: String) -> String { "# \(path)\n\nSome text.\n\nThe end.\n" }
        for path in paths { try b.put(original(path), path) }
        var turn: String?
        for path in paths {
            let answer = try await ai.edit([("Some text.", "Some text. #vpn")], path, turn: turn)
            #expect(!answer.failed && (turn == nil || answer["turn"] == turn))
            turn = answer["turn"]
        }
        for path in paths { #expect(try b.text(path).contains("#vpn")) }
        for path in [paths[1], paths[4]] { try b.put(try b.text(path).replacingOccurrences(of: "The end.", with: "By hand."), path) }
        let undone = try await ai.undo(try #require(turn))
        #expect(undone.states == Array(repeating: "undone", count: 7))
        for (i, path) in paths.enumerated() {
            #expect(try b.text(path) == ([1, 4].contains(i) ? original(path).replacingOccurrences(of: "The end.", with: "By hand.") : original(path)))
        }
    }

    /// The person types in the app, saved or not yet, while an AI edits the
    /// same note. Every line the person typed last must be there, letter for
    /// letter, unless the AI replaced it after it was saved.
    @Test(arguments: [3, 1_415, 92_653, 5_897_932] as [UInt64])
    func noLetterOfThePersonIsLost(seed: UInt64) async throws {
        var random = Dice(state: seed)
        let b = try Bench(), ai = await b.ai("helper")
        try b.put((0..<8).map { "start\($0)x here" }.joined(separator: "\n\n") + "\n")
        let app = Workspace(vault: b.vault).store(for: .scratch)
        let id = try #require(app.liveNotes.first?.id)
        var typed: [Int: String] = [:], unsaved = Set<Int>(), turns: [String] = [], count = 0, saves = 0
        func lines(_ text: String) -> [String] { text.split(separator: "\n").map(String.init) }

        for step in 0..<120 {
            let at = Int.random(in: 0..<8, using: &random)
            switch Int.random(in: 0..<10, using: &random) {
            case 0..<4:
                var now = lines(try #require(app.note(id: id)?.text))
                try #require(now.count == 8, "seed \(seed), step \(step)")
                count += 1
                now[at] = "hand\(count)x é 👩‍👩‍👧 \(at)"
                typed[at] = now[at]
                unsaved.insert(at)
                app.stage(id: id, text: now.joined(separator: "\n\n") + "\n")
            case 4..<6:
                app.flush()
                unsaved = []
            case 6..<9:
                try b.allow(["helper": Int.random(in: 0..<4, using: &random) == 0 ? "suggests" : "writes"])
                let old = lines(try b.text())[at]
                count += 1
                let turn = Bool.random(using: &random) ? turns.last : nil
                let answer = try await ai.edit([(old, "ai\(count)x \(at)")], turn: turn)
                if answer["state"] == "saved" {
                    saves += 1
                    // The AI may replace what is in the file, never what isn't yet.
                    if !unsaved.contains(at) { typed[at] = nil }
                }
                if let turn = answer["turn"] { turns.append(turn) }
            default:
                try b.allow(["helper": "writes"])
                guard let turn = turns.randomElement(using: &random) else { continue }
                let answer = try await ai.undo(turn)
                #expect(!answer.failed)
            }
            // What is typed and in the file, or typed and on the screen.
            let file = Set(lines(try b.text())), screen = Set(lines(app.note(id: id)?.text ?? ""))
            for (at, words) in typed { #expect((unsaved.contains(at) ? screen : file).contains(words), "seed \(seed), step \(step), line \(at)") }
        }
        app.flush()
        let file = Set(lines(try b.text()))
        for (at, words) in typed { #expect(file.contains(words), "seed \(seed), the end, line \(at)") }
        #expect(saves > 5)
    }

    // MARK: The real program

    @Test func overTheRealPipe() async throws {
        let b = try Bench()
        try b.allow(["claude-code": "writes"])
        try b.put("one two three")
        func talk(_ lines: [Data]) async throws -> [Data] {
            let run = try b.process()
            for line in lines { try run.input.write(contentsOf: line + Data([10])) }
            try run.input.close()
            let answers = run.output.readDataToEndOfFile().split(separator: 10).map { Data($0) }
            try await run.process.ended()
            try #require(answers.count == lines.count)
            return answers
        }
        let edit = editing("Scratch/Note.md", NoteVersion.of(Data("one two three".utf8)), [("two", "2")], turn: "t-pipe", did: "Shortens")
        let answers = try await talk([hello("claude-code"), line("read_note", ["path": .string("Scratch/Note.md")]), line("edit", edit)])
        #expect(try Answer(answers[1])["version"] == edit["base"]?.stringValue)
        #expect(try Answer(answers[2])["state"] == "saved")
        #expect(try b.text() == "one 2 three")
        let turn = try #require(try Workspace(vault: b.vault).agentTurn("t-pipe"))
        #expect(turn.agent == "claude-code" && turn.did == "Shortens")
        // Another AI, and one that says nothing.
        for name in ["other", nil] {
            #expect(try Answer(await talk([hello(name), line("undo", ["turn": .string("t-pipe")])])[1]).text == LevelRefusal.message(for: name))
        }
        #expect(try Answer(await talk([line("undo", ["turn": .string("t-pipe")])])[0]).text == LevelRefusal.message(for: nil))
        #expect(try Answer(await talk([hello("claude-code"), line("undo", ["turn": .string("t-pipe")])])[1]).states == ["undone"])
        #expect(try b.text() == "one two three")
    }

    /// Killed at any moment, the note is whole, what was answered is in it,
    /// and the turn can still be taken back.
    @Test func killedInTheMiddle() async throws {
        let b = try Bench()
        try b.allow(["helper": "writes"])
        let filler = String(repeating: "All work and no play. ", count: 40)
        let page = (0..<40).map { "word\($0)x \(filler)\n" }.joined()
        for round in 0..<10 {
            try b.put(page)
            let run = try b.process(), turn = "t-round-\(round)", base = NoteVersion.of(Data(page.utf8))
            try run.input.write(contentsOf: hello("helper") + Data([10]))
            for i in 0..<40 {
                try run.input.write(contentsOf: line("edit", editing("Scratch/Note.md", base, [("word\(i)x", "done\(i)x")], turn: turn)) + Data([10]))
            }
            // Wait for a few answers, then for a moment more.
            var heard = Data()
            while heard.count(where: { $0 == 10 }) < 2 + round {
                let more = run.output.availableData
                try #require(!more.isEmpty)
                heard += more
            }
            usleep(UInt32(round) * 1_700)
            kill(run.process.processIdentifier, SIGKILL)
            heard += run.output.readDataToEndOfFile()
            try await run.process.ended()

            var file = try b.text()
            for i in 0..<40 { file = file.replacingOccurrences(of: "done\(i)x", with: "word\(i)x") }
            #expect(file == page, "round \(round)")
            let answered = heard.count(where: { $0 == 10 }) - 1
            let now = try b.text()
            for i in 0..<answered { #expect(now.contains("done\(i)x "), "round \(round)") }

            let again = await b.ai("helper")
            #expect(try await !again.edit([("word39x", "last")]).failed)
            #expect(try await again.undo(turn).states == ["undone"])
            #expect(try b.text() == page.replacingOccurrences(of: "word39x", with: "last"))
        }
    }

    @Test func whatTheListSays() throws {
        for (tool, words) in [(EditTool() as any ContextTool, "edit"), (UndoTool(), "undo")] {
            let entry = try #require(tool.listEntry.objectValue)
            #expect(entry["name"] == .string(words))
            // Neither only adds, which is what the hint asks.
            #expect(entry["annotations"] == .object(["readOnlyHint": .bool(false), "destructiveHint": .bool(true), "openWorldHint": .bool(false)]))
            #expect(tool.description.count < 500)
        }
        for tool in ToolRegistry.standard.tools where !["edit", "undo"].contains(tool.name) { #expect(!tool.destructiveHint) }
    }

    @Test func aMalformedChangeSaysWhichOne() async throws {
        let b = try Bench(), ai = await b.ai("helper")
        try b.allow(["helper": "suggests"])
        func answer(_ changes: JSONValue) async throws -> String {
            try await ai.call("edit", ["path": .string("Scratch/None.md"), "base": .string(nowhere), "changes": changes]).text
        }
        #expect(try await answer(.string("x")) == "Argument `changes` must be an array, got string.")
        #expect(try await answer(.array([.string("x")])).hasPrefix("Argument `changes[0]` must be an object with `find` and `replace`"))
        #expect(try await answer(.array([.object(["find": .string("x")])])) == "Change 1: Missing required argument `replace`: expected a string.")
        #expect(try await answer(.array([.object(["find": .string("x"), "replace": .string("y"), "all": .bool(true)])])).hasPrefix("Change 1: Unknown argument(s): all."))
    }
}

private extension [String] {
    func asyncEdits(_ ai: AI, _ changes: [(String, String)]) async throws -> [(String, Answer)] {
        var out: [(String, Answer)] = []
        for path in self { out.append((path, try await ai.edit(changes, path))) }
        return out
    }
}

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
