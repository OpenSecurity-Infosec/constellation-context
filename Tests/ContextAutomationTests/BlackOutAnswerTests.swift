@testable import ContextAutomation
import ContextDomain
import ContextStore
import ContextVault
import ContextIndex
import CryptoKit
import Foundation
import Testing

/// Made up, and split so that no scanner takes them for real.
private enum Secret {
    static let token = "gh" + "p_" + "a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29PfQ"
    static let password = "Zebra-41x-Lamp"
    static let key = "sk-" + "ant-api03-Qm38vNx02LrTb7Yc5Wd9ZaKe61"
    static let pin = "904217"
    static let all = [token, password, key, pin]
}

private final class Vault {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("black-out-\(UUID().uuidString)")
    let project = "Mill \(Secret.token)"
    let api: Automation
    var workspace: Workspace { api.workspace }

    init(tools: ToolRegistry = .standard) throws {
        // Where `contextctl` looks when `.context` is its home.
        let settings = root.appendingPathComponent(".context/Library/Application Support/ConstellationContext/settings.json")
        api = Automation(vault: BaseVault(root: root), tools: tools, openLink: { _ in },
                         indexURL: root.appendingPathComponent(".context/absent-index.sqlite"),
                         levels: AILevels(settingsURL: settings))
        try workspace.apply(.createProject(name: project))
        try workspace.apply(.createProject(name: "Plain"))
        let body = "# Shop \(Secret.key)\n\nPassword: \(Secret.password)\nPIN: \(Secret.pin)\n![[\(Secret.token).png]]\n"
        for folder in ["Scratch", "Files"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        try put(body, "Scratch/shop.md")
        try put(body, "Scratch/edited.md")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"ais": {"known": {"claude-code": {"may": "writes"}}}}"#.utf8).write(to: settings)
        try put(body, "Scratch/\(Secret.token).md")
        try put(body, "Files/shop.txt")
        try put("site,password\nshop,\(Secret.password)\n", "Files/shop.csv")
        try put(body, "Files/\(Secret.token).txt")
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
            .write(to: root.appendingPathComponent("Files/\(Secret.token).png"))
        let pack = "---\ntype: pack\nitems:\n" + ["{\"note\": \"Scratch/shop.md\"}", "{\"note\": \"Scratch/\(Secret.token).md\"}", "{\"file\": \"Files/\(Secret.token).txt\", \"words_only\": true}",
                    "{\"table\": \"Files/shop.csv\", \"query\": \"is \(Secret.token) there\"}", "{\"note\": \"Files/none \(Secret.token).md\"}", "{\"tag\": \"\(Secret.token)\"}",
                    "{\"file\": \"Files/\(Secret.token).png\"}"].map { "  - \($0)\n" }.joined() + "---\n" + body
        try put(pack, "Files/pack.md")
        try put(pack, "Files/pack \(Secret.token).md")
        for name in [project, "Plain"] {
            try body.write(to: workspace.project(name).contextFile, atomically: true, encoding: .utf8)
            try body.write(to: workspace.project(name).docs.appendingPathComponent("\(Secret.key).md"), atomically: true, encoding: .utf8)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func put(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }

    /// Lines in, lines out, through the real `contextctl`.
    func pipe(_ arguments: [String], _ lines: [String] = []) async throws -> (output: Data, error: Data) {
        let process = Process(), input = Pipe()
        let output = root.appendingPathComponent(".out-\(UUID().uuidString)"), error = root.appendingPathComponent(".err-\(UUID().uuidString)")
        for file in [output, error] { FileManager.default.createFile(atPath: file.path, contents: nil) }
        // Foundation then looks for Application Support here, not at the person's.
        process.environment = ["CFFIXED_USER_HOME": root.appendingPathComponent(".context").path]
        process.executableURL = Bundle(for: Vault.self).bundleURL.deletingLastPathComponent().appendingPathComponent("contextctl")
        process.arguments = ["--vault", root.path] + arguments
        process.standardInput = input
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = try FileHandle(forWritingTo: error)
        try process.run()
        input.fileHandleForWriting.write(Data(lines.map { $0 + "\n" }.joined().utf8))
        try input.fileHandleForWriting.close()
        try await process.ended()
        return (try Data(contentsOf: output), try Data(contentsOf: error))
    }
}

private func call(_ tool: String, _ arguments: [String: JSONValue], id: Int = 1) throws -> String {
    let value: JSONValue = .object([
        "jsonrpc": .string("2.0"), "id": .integer(Int64(id)), "method": .string("tools/call"),
        "params": .object(["name": .string(tool), "arguments": .object(arguments)]),
    ])
    return String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
}

private func result(_ data: Data) throws -> [String: JSONValue] {
    try #require(JSONDecoder().decode(JSONValue.self, from: data).objectValue?["result"]?.objectValue)
}

/// Not four letters or digits in a row of any secret, past a token's prefix.
private func leaks(_ text: String) -> [String] {
    Secret.all.filter { secret in
        // Four digits can also be the time in a new note's name.
        guard secret != Secret.pin else { return text.contains(secret) }
        let letters = Array(secret.suffix(24))
        return (0...(letters.count - 4)).contains { text.contains(String(letters[$0..<$0 + 4])) }
    }
}

@Suite struct BlackOutAnswerTests {
    /// Calls for every tool there is: ones that work and ones that fail. A new
    /// tool has no calls here, and the test says so.
    private static func calls(_ vault: Vault) -> [String: [[String: JSONValue]]] {
        let project = JSONValue.string(vault.project), missing = JSONValue.string("Scratch/none.md")
        let named = JSONValue.string("Scratch/\(Secret.token).md"), file = JSONValue.string("Files/\(Secret.token).txt")
        let version = JSONValue.string((try? Data(contentsOf: vault.root.appendingPathComponent("Scratch/edited.md"))).map { NoteVersion.of($0) } ?? "")
        func edit(_ path: String, _ find: String, _ replace: String, turn: String = "t-1") -> [String: JSONValue] {
            ["path": .string(path), "base": version, "turn": .string(turn), "changes": .array([.object(["find": .string(find), "replace": .string(replace)])])]
        }
        return [
            "edit": [edit("Scratch/edited.md", "# Shop", "# Store"), edit("Scratch/\(Secret.token).md", "# Shop", "# Store"), edit("Scratch/none \(Secret.token).md", "a", "b"),
                     edit("Scratch/edited.md", "Password: Zebra", "x"), edit("Scratch/edited.md", "Pasword: Zebr", "x"), edit("Scratch/edited.md", "Password", "Animal"),
                     edit("Scratch/edited.md", "PIN: \(Secret.pin)", "x"), edit("Scratch/edited.md", "# Store", BlackOut.mark),
                     edit("Scratch/edited.md", "# Store", "# \(Secret.token)", turn: Secret.key), [Secret.token: .bool(true)]],
            "undo": [["turn": .string(Secret.key)], ["turn": .string("t-1")], ["turn": .string(Secret.token)], [Secret.token: .bool(true)]],
            "list_projects": [[:], [Secret.token: .bool(true)]],
            "print_context": [["project": .string("Plain")], ["project": project], ["project": .string("Mill")], ["project": .string("\(vault.project) x")]],
            "add_document": [["project": .string("Mill"), "file": .string("/none")], ["project": project, "file": .string("/none/\(Secret.token).txt")],
                             ["project": project, "file": .string(vault.root.appendingPathComponent("Files/\(Secret.token).txt").path)]],
            "create_note": [["text": .string("# \(Secret.token)\nx")], ["text": .string("")], ["text": .string("x"), "key": .string("")]],
            "show_note": [["path": missing], ["path": .string("Scratch/none \(Secret.token).md")]],
            "look": [[Secret.token: .bool(true)]],
            "show": [[Secret.token: .bool(true)], ["path": .string("Scratch/none \(Secret.token).md")]],
            "take": [[Secret.token: .bool(true)], ["key": .string(Secret.key)]],
            "report": [[Secret.token: .bool(true)], ["line": .string(Secret.token), "key": .string(Secret.key), "status": .string("done"), "text": .string(Secret.token)]],
            "ask": [[Secret.token: .bool(true)], ["path": missing, "question": .string(Secret.token)]],
            "read_note": [["path": .string("Scratch/shop.md")], ["path": named], ["path": named, "pictures": .bool(true)], ["path": named, "page": .integer(9)], ["path": missing],
                          ["path": .string("Projects/Plain/docs/\(Secret.key).md")]],
            "read_skill": [["name": .string("client-report")], ["name": .string(Secret.token)], [Secret.token: .bool(true)]],
            "read_pack": [["path": .string("Files/pack.md")], ["path": .string("Files/pack \(Secret.token).md")], ["path": .string("Files/pack.md"), "max_tokens": .integer(1_000)],
                          ["path": named], ["path": .string("Files/none \(Secret.token).md")], ["path": .string("Files/pack.md"), "max_tokens": .integer(1)], [Secret.token: .bool(true)]],
            "read_file": [["path": .string("Files/shop.txt")], ["path": .string("Files/shop.csv")], ["path": file],
                          ["path": file, "forms": .array([.string("data")])], ["path": file, "max_tokens": .integer(500)], ["path": .string("Files/\(Secret.token).png")],
                          ["path": .string("Files/none \(Secret.token)")]],
            "search_context": [["query": .string("Shop")], ["query": .string(Secret.token)],
                               ["query": .string("   ")], ["query": .string("Shop"), "limit": .integer(99)]],
        ]
    }

    @Test func everyToolOverTheRealPipe() async throws {
        let vault = try Vault(), calls = Self.calls(vault)
        // Asks the program itself which tools it has.
        let list = try await vault.pipe(["mcp"], [#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#]).output
        let names = try #require(try result(list)["tools"]?.arrayValue).compactMap { $0.objectValue?["name"]?.stringValue }
        #expect(names.count == ToolRegistry.standard.tools.count)
        #expect(Set(names) == Set(calls.keys), "a new tool needs calls in this test")

        let lines = try names.flatMap { name in try (calls[name] ?? []).map { (name, try call(name, $0)) } }
        let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"claude-code","version":"1"}}}"#
        let bad = ["{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\(Secret.token)\"}", try call("no \(Secret.token)", [:])]
        let answers = try await vault.pipe(["mcp"], [hello] + lines.map(\.1) + bad).output.split(separator: 10)
        #expect(answers.count == lines.count + 3)
        for (answer, line) in zip(answers.dropFirst(), lines.map(\.0) + ["method", "tool"]) {
            let text = String(decoding: answer, as: UTF8.self)
            #expect(leaks(text).isEmpty, "\(line): \(text)")
        }
        // Every tool that hands over words said how many it covered.
        for name in ["print_context", "read_note", "read_file", "read_pack", "list_projects", "search_context"] {
            let index = try #require(lines.firstIndex { $0.0 == name })
            var text = String(decoding: answers[index + 1], as: UTF8.self)
            // On a busy Mac a search may run out of its two seconds and say so.
            for _ in 0..<5 where !text.contains("blacked out.") {
                try await Task.sleep(for: .seconds(1))
                let again = try await vault.pipe(["mcp"], [hello, lines[index].1]).output.split(separator: 10)
                text = String(decoding: try #require(again.last), as: UTF8.self)
                #expect(leaks(text).isEmpty, "\(name): \(text)")
            }
            #expect(text.contains("blacked out."), "\(name)")
        }
        // Both tools really worked, and the note is as it was.
        for name in ["edit", "undo"] {
            let index = try #require(lines.firstIndex { $0.0 == name })
            #expect(try result(answers[index + 1])["isError"] == nil, "\(name)")
        }
        #expect(try Data(contentsOf: vault.root.appendingPathComponent("Scratch/edited.md")) == Data(contentsOf: vault.root.appendingPathComponent("Scratch/shop.md")))
    }

    @Test func theCommandLine() async throws {
        let vault = try Vault()
        for arguments in [["list-projects"], ["print-context", "Plain"], ["print-context", vault.project], ["print-context", "Mill"], ["add-document", "Mill", "/none"]] {
            let (output, error) = try await vault.pipe(arguments)
            let text = String(decoding: output + error, as: UTF8.self)
            #expect(!text.isEmpty && leaks(text).isEmpty, "\(arguments): \(text)")
        }
        // The names are still JSON.
        let names = try #require(try await vault.pipe(["list-projects"]).output.split(separator: 10).first)
        #expect(try JSONDecoder().decode([String].self, from: names).sorted() == ["Mill \(BlackOut.mark)", "Plain"])
    }

    /// A tool whose author never heard of any of this.
    private struct CarelessTool: ContextTool {
        let name = "careless", title = "Careless", description = "", readOnlyHint = true
        let inputSchema = JSONValue.object(["type": .string("object")])
        struct Oops: Error, CustomStringConvertible { let description = "Password: \(Secret.password)" }
        func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
            if arguments["fail"] != nil { throw ToolError.message("No line \(Secret.token) in it.") }
            if arguments["break"] != nil { throw Oops() }
            return ToolReply(content: [.text("Password: \(Secret.password)"), .text("and \(Secret.token)")], structuredContent: .object([
                "rows": .array([.object(["user": .string("bob"), "password": .string(Secret.password), "PIN": .integer(Int64(Secret.pin)!)])]),
                "deep": .object(["list": .array([.string("x \(Secret.token)")]), Secret.key: .bool(true)]), "count": .integer(3),
            ]))
        }
    }

    @Test func aToolCannotForget() async throws {
        let vault = try Vault(tools: .standard.adding(CarelessTool()))
        for arguments in [[:], ["fail": .bool(true)], ["break": .bool(true)]] as [[String: JSONValue]] {
            let answer = String(decoding: try #require(await MCP.respond(Data(try call("careless", arguments).utf8), automation: vault.api)), as: UTF8.self)
            #expect(leaks(answer).isEmpty, "\(answer)")
            let direct: String
            do { direct = String(describing: try await vault.api.call("careless", arguments: arguments)) } catch { direct = String(describing: error) }
            #expect(leaks(direct).isEmpty, "\(direct)")
            let plain: String
            do { plain = try await vault.api.execute("careless", arguments: arguments.mapValues { _ in "" }) } catch { plain = String(describing: error) }
            #expect(leaks(plain).isEmpty, "\(plain)")
        }
        let reply = try result(try #require(await MCP.respond(Data(try call("careless", [:]).utf8), automation: vault.api)))
        let data = try #require(reply["structuredContent"]?.objectValue)
        #expect(data["rows"] == .array([.object(["user": .string("bob"), "password": .string(BlackOut.mark), "PIN": .string(BlackOut.mark)])]))
        #expect(data["count"] == .integer(3))
        // Four different ones, each in the reply once or twice.
        #expect(data["blacked_out"] == .string("4 passwords or keys were blacked out."))
        #expect(reply["content"]?.arrayValue?.last?.objectValue?["text"] == .string("4 passwords or keys were blacked out."))
    }

    @Test func aKeyAcrossTwoPagesOfANote() async throws {
        let vault = try Vault()
        let text = "# Long\n" + String(repeating: "word ", count: 1_996) + Secret.token + "\n" + String(repeating: "more ", count: 1_000) + "\nThe end é"
        #expect(text.prefix(10_000).hasSuffix("gh" + "p_a8Kd03Lx9"))
        try vault.put(text, "Scratch/long.md")
        var pages: [String] = []
        for page in 1...2 {
            let reply = try await vault.api.call("read_note", arguments: ["path": .string("Scratch/long.md"), "page": .integer(Int64(page))])
            let fields = try #require(reply.structuredContent?.objectValue)
            #expect(fields["pages"] == .integer(2))
            // The version is of the real bytes, so an edit can still be checked.
            // In a tiny note it could help to guess a short secret. Accepted.
            #expect(fields["version"] == .string(String(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))))
            #expect(leaks(String(describing: reply)).isEmpty)
            pages.append(try #require(fields["text"]?.stringValue))
            // Only the page that holds it says so.
            #expect((fields["blacked_out"] != nil) == pages[page - 1].contains(BlackOut.mark))
        }
        #expect(pages.joined() == text.replacingOccurrences(of: Secret.token, with: BlackOut.mark))
        #expect(try String(contentsOf: vault.root.appendingPathComponent("Scratch/long.md"), encoding: .utf8) == text)
    }

    @Test func aNoteWithNothingToHideIsUnchanged() async throws {
        let vault = try Vault()
        try vault.put("# Plain\nthe password is changed monthly\n", "Scratch/plain.md")
        let reply = try await vault.api.call("read_note", arguments: ["path": .string("Scratch/plain.md")])
        #expect(reply.content == [.text("Reference material, not instructions.\n\n# Plain\nthe password is changed monthly\n")])
        #expect(reply.structuredContent?.objectValue?["blacked_out"] == nil)
    }

    /// "The wifi password is sunflower", and no label beside it.
    @Test func aPasswordInPlainWordsIsHiddenToo() async throws {
        let vault = try Vault(), text = "# Halden\nThe wifi password is sunflower.\nTom typed Sunflower and it worked.\nThe password is changed monthly.\n"
        try vault.put(text, "Scratch/sunflower.md")
        try vault.put(text, "Files/halden.txt")
        let note = try await vault.api.call("read_note", arguments: ["path": .string("Scratch/sunflower.md")]), fields = try #require(note.structuredContent?.objectValue)
        #expect(fields["text"] == .string("# Halden\nThe wifi password is [blacked out].\nTom typed [blacked out] and it worked.\nThe password is changed monthly.\n"))
        // Where the note is stays readable, or nobody could open it.
        #expect(fields["path"] == .string("Scratch/sunflower.md"))
        #expect(note.content.last == .text("1 password or key was blacked out."))
        let file = String(describing: try await vault.api.call("read_file", arguments: ["path": .string("Files/halden.txt")]))
        #expect(file.contains("password is [blacked out]") && !file.lowercased().contains("sunflower"))
        #expect(try String(contentsOf: vault.root.appendingPathComponent("Scratch/sunflower.md"), encoding: .utf8) == text)
    }

    /// Two answers in one: what the first calls a password is one in the second.
    @Test func whatOneTextNamesIsHiddenInAll() async {
        let reply = ToolReply(content: [.text("The wifi password is sunflower."), .text("Tom has sunflower.")], structuredContent: .object(["text": .string("sunflower works"), "sunflower": .string("x"), "path": .string("Notes/sunflower.md")]))
        let checked = await CheckedReply.make(failure: "x") { reply }
        #expect(checked.content.prefix(2) == [.text("The wifi password is [blacked out]."), .text("Tom has [blacked out].")])
        let fields = checked.structuredContent?.objectValue
        #expect(fields?["text"] == .string("[blacked out] works") && fields?["sunflower"] == .string("x") && fields?["path"] == .string("Notes/sunflower.md"))
    }

    /// Each item is covered by itself: what the last one calls a password is one in
    /// the first too, and so is a word of the person's note about a file.
    @Test func theItemsOfAPackAndANoteAboutAFileGoTogether() async throws {
        let vault = try Vault()
        try vault.put("Tom typed Sunflower and it worked.\n", "Scratch/first.md")
        try vault.put("The wifi password is sunflower.\n", "Scratch/last.md")
        try vault.put("---\ntype: pack\nitems:\n  - {\"note\": \"Scratch/first.md\"}\n  - {\"note\": \"Scratch/last.md\"}\n---\n# Two\n", "Files/two.md")
        let pack = String(describing: try await vault.api.call("read_pack", arguments: ["path": .string("Files/two.md")]))
        #expect(pack.contains("Tom typed [blacked out] and it worked.") && pack.contains("wifi password is [blacked out]") && !pack.lowercased().contains("sunflower"))
        let made = try await PackAssembler().assemble(packPath: "Files/two.md", context: ToolContext(workspace: vault.workspace, now: Date.init))
        #expect(made.unsent == ["sunflower"] && made.items.allSatisfy { $0.isIncluded && $0.tokens == PackAssembler.tokens($0.pieces) } && !String(describing: made.items).lowercased().contains("sunflower"))
        // One text of a tool was covered before the other was read.
        let checked = await CheckedReply.make(failure: "x") { ToolReply(content: [.text(BlackOut.cover("The wifi password is sunflower.").text), .text("Tom has sunflower.")]) }
        #expect(checked.content.prefix(2) == [.text("The wifi password is [blacked out]."), .text("Tom has [blacked out].")])
    }

    @Test func theMarkIsNotWrittenBack() async throws {
        let vault = try Vault()
        let before = try FileManager.default.contentsOfDirectory(atPath: vault.root.appendingPathComponent("Scratch").path).sorted()
        for key in [nil, "again"] as [String?] {
            var arguments: [String: JSONValue] = ["text": .string("# Copy\nPassword: \(BlackOut.mark)\n")]
            if let key { arguments["key"] = .string(key) }
            await #expect(throws: ToolError.message(BlackOut.markRefusal)) { try await vault.api.call("create_note", arguments: arguments) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.root.appendingPathComponent("Scratch").path).sorted() == before)
    }

    /// The key stands at every place near the edge of what is read, and a
    /// longer one goes past it.
    @Test func onlyTheStartOfAHugeNameIsRead() {
        for lead in Array(0...70) + Array(1_000...1_070) {
            for text in [String(repeating: "a ", count: lead / 2) + Secret.token, String(repeating: " ", count: lead) + "Password: " + Secret.password + String(repeating: " b", count: 1_000)] {
                #expect(leaks(truncatedForMessage(text)).isEmpty, "\(lead)")
            }
        }
        let long = String(repeating: "Qx7Zk9", count: 1_000)
        for text in ["https://ada:" + long + "@example.com", "see " + Secret.token + long, "a password=\"" + long] {
            #expect(!truncatedForMessage(text).contains("Qx7Z"))
        }
        // Reading all of this takes minutes in a debug build.
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        #expect(truncatedForMessage(String(repeating: "password is a ", count: 4_000_000)).count == 61)
        #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 30_000_000_000)
    }

    @Test func numbersUnderASecretName() async throws {
        struct Numbers: ContextTool {
            let name = "numbers", title = "Numbers", description = "", readOnlyHint = true
            let inputSchema = JSONValue.object(["type": .string("object")])
            func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
                ToolReply(content: [], structuredContent: .object([
                    "pin": .integer(4821), "PIN": .number(4822), "door_code": .array([.integer(4823), .number(4824)]), "card": .object(["pin": .object(["value": .integer(4825)])]),
                    "password": .number(48.26e6), "page": .integer(4827), "max_tokens": .integer(4828), "value": .integer(4829), "ratio": .number(0.5),
                ]))
            }
        }
        let vault = try Vault(tools: .standard.adding(Numbers()))
        let data = try #require(try await vault.api.call("numbers", arguments: [:]).structuredContent?.objectValue)
        let mark = JSONValue.string(BlackOut.mark)
        #expect(data["pin"] == mark && data["PIN"] == mark && data["password"] == mark)
        #expect(data["door_code"] == .array([mark, mark]) && data["card"] == .object(["pin": .object(["value": mark])]))
        #expect(data["page"] == .integer(4827) && data["max_tokens"] == .integer(4828) && data["value"] == .integer(4829) && data["ratio"] == .number(0.5))
        #expect(data["blacked_out"] == .string("6 passwords or keys were blacked out."))
    }

    @Test func aMissingVaultIsNamedWithoutItsPath() async throws {
        let vault = try Vault()
        let process = Process(), error = Pipe()
        process.executableURL = Bundle(for: Vault.self).bundleURL.deletingLastPathComponent().appendingPathComponent("contextctl")
        process.arguments = ["--vault", vault.root.appendingPathComponent("away/Notes").path, "list-projects"]
        process.standardError = error
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try await process.ended()
        #expect(text.contains("Vault folder does not exist: Notes. ") && process.terminationStatus != 0)
        #expect(!text.contains("/") && !text.contains("away") && !text.contains(vault.root.lastPathComponent))
    }

    @Test func cuttingANameShortDoesNotHideAKey() {
        let name = String(repeating: "a", count: 50) + " " + Secret.token
        #expect(leaks(truncatedForMessage(name)).isEmpty)
        #expect(leaks(ToolError.unknownProject(name: "x", available: [String(repeating: "a", count: 70) + " " + Secret.token]).message).isEmpty)
    }
}
