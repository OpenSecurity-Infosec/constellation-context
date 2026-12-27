@testable import ContextAutomation
@testable import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import ImageIO
import Testing
import Vision

/// A made-up vault in a temporary folder, and a server that offers `read_pack`.
private final class Made {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString)")
    let settings = FileManager.default.temporaryDirectory.appendingPathComponent("pack-settings-\(UUID().uuidString).json")
    let api: Automation

    init(passages: [Passage]? = nil, format: DocumentFormat = .png, hide: [String] = [], tags: [String: [String]] = [:]) throws {
        let registry = passages.map { DocumentRegistry.standard.adding(FixedReader(formats: [format], found: $0)) } ?? .standard
        // Time limits have their own tests. Here a busy Mac must not trip them.
        var limits = HandoverLimits()
        (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
        let maker = HandoverMaker(registry: registry, limits: limits, abandoned: AbandonedWork())
        let assembler = PackAssembler(maker: maker) { tag, _, _ in tags[tag] ?? [] }
        api = Automation(vault: BaseVault(root: root), tools: ToolRegistry([ReadPackTool(assembler: assembler), ReadFileTool(maker: maker), ReadNoteTool(maker: maker), PrintContextTool()]),
                         registry: registry, levels: AILevels(settingsURL: settings))
        if !hide.isEmpty {
            try JSONSerialization.data(withJSONObject: ["ais": ["noAIEverSees": hide]]).write(to: settings)
        }
        for folder in ["Scratch", "Clipboard", "Files", "Secret"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        self.assembler = assembler
    }

    let assembler: PackAssembler

    deinit {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: settings)
    }

    func put(_ data: Data, _ path: String) throws { try data.write(to: root.appendingPathComponent(path)) }
    func put(_ text: String, _ path: String) throws { try put(Data(text.utf8), path) }

    /// A pack note at `Files/Pack.md`.
    func pack(clientData: Bool? = nil, allowed: [String] = [], _ items: [String]) throws {
        var text = "---\ntype: pack\n"
        if let clientData { text += "client_data: \(clientData)\n" }
        if !allowed.isEmpty { text += "allowed_ais: [\(allowed.map { "\"\($0)\"" }.joined(separator: ", "))]\n" }
        text += "items:\n" + items.map { "  - \($0)\n" }.joined() + "---\nPack body.\n"
        try put(text, "Files/Pack.md")
    }

    func context(agent: String? = "claude-code") -> ToolContext {
        ToolContext(workspace: api.workspace, app: .unknown, indexURL: root.appendingPathComponent("no-index.sqlite"),
                    registry: .standard, agent: agent, levels: AILevels(settingsURL: settings))
    }

    func ask(_ arguments: [String: JSONValue] = ["path": .string("Files/Pack.md")], tool: String = "read_pack") async throws -> Data {
        let call: JSONValue = .object([
            "jsonrpc": .string("2.0"), "id": .integer(1), "method": .string("tools/call"),
            "params": .object(["name": .string(tool), "arguments": .object(arguments)]),
        ])
        return try #require(await MCP.respond(JSONEncoder().encode(call), automation: api))
    }

    func hello(_ client: String) async {
        let text = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"\#(client)","version":"1"}}}"#
        _ = await MCP.respond(Data(text.utf8), automation: api)
    }
}

private struct FixedReader: DocumentReader {
    var formats: Set<DocumentFormat>
    let found: [Passage]
    func passages(of file: DocumentFile) async throws -> [Passage] { found }
}

private struct Reply {
    let content: [[String: JSONValue]]
    let object: [String: JSONValue]
    let raw: Data
    init(_ data: Data) throws {
        raw = data
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        object = try #require(value.objectValue?["result"]?.objectValue)
        content = try #require(object["content"]?.arrayValue).compactMap(\.objectValue)
    }
    var isError: Bool { object["isError"] == .bool(true) }
    var text: String { content.compactMap { $0["text"]?.stringValue }.joined(separator: "\n") }
    var pictures: [Data] { content.compactMap { $0["data"]?.stringValue.flatMap { Data(base64Encoded: $0) } } }
    /// Whether these bytes are anywhere in what was sent, as they are, in the
    /// text and in the JSON.
    func sent(_ word: String) -> Bool { raw.range(of: Data(word.utf8)) != nil || text.contains(word) }
}

private func drawn(_ context: CGContext, _ lines: [String], top: Double, height: Double) {
    for (index, text) in lines.enumerated() {
        let font = CTFontCreateWithName("Helvetica" as CFString, 40, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        context.textPosition = CGPoint(x: 50, y: height - top - Double(index) * 200)
        CTLineDraw(line, context)
    }
}

private func png(_ lines: [String]) -> Data {
    let context = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
    drawn(context, lines, top: 120, height: 600)
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// Each page the same, with each line on its own.
private func pdf(_ lines: [String], pages: Int = 1) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for _ in 1...pages {
        context.beginPDFPage(nil)
        drawn(context, lines, top: 120, height: 792)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

private func recognized(_ data: Data) async throws -> String {
    try await withCheckedThrowingContinuation { done in
        DispatchQueue.global().async {
            done.resume(with: Result {
                let request = VNRecognizeTextRequest()
                try VNImageRequestHandler(data: data, options: [:]).perform([request])
                return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            })
        }
    }
}

private func companion(_ source: String, _ data: Data, leave: [String] = [], extra: String = "") -> String {
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let list = leave.isEmpty ? "" : "leave_out:\n" + leave.map { "  - \"\($0)\"\n" }.joined()
    return "---\nsource: \(source)\nsource_hash: \(hash)\n\(list)\(extra)---\n"
}

@Suite struct PackTests {
    // MARK: - Sums

    @Test func eachItemsCostAddsUpToTheNumberShown() async throws {
        let long = (1...200).map { "Line \($0) of the long note about the portal and its fees." }.joined(separator: "\n")
        let made = try Made(hide: ["Secret/"], tags: ["vpn": ["Files/c.md", "Files/d.md", "Secret/p.md"]])
        try made.put("# Alpha\nFirst note.\n", "Files/a.md")
        try made.put("# Beta\nSecond note.\n", "Files/b.md")
        try made.put("#vpn\n" + long, "Files/c.md")
        try made.put("#vpn\nShort tagged note.\n", "Files/d.md")
        try made.put("#vpn\nPRIVATE-TAGGED-WORDS\n", "Secret/p.md")
        try made.pack(["{\"note\": \"Files/a.md\"}", "{\"note\": \"Files/b.md\"}", "{\"tag\": \"#vpn\"}", "{\"note\": \"Files/gone.md\"}"])

        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        #expect(result.name == "Pack")
        #expect(result.items.map(\.state) == [.included, .included, .included, .unavailable])
        for item in result.items where item.isIncluded {
            #expect(item.tokens == PackAssembler.tokens(item.pieces) && item.tokens > 0)
        }
        #expect(result.items[3].tokens == 0 && result.items[3].pieces.isEmpty)
        #expect(result.total == result.items.reduce(0) { $0 + $1.tokens })
        // The tag brought two notes, each short.
        let tagged = result.items[2]
        #expect(tagged.notes == 2 && tagged.label == "#vpn")
        let words = tagged.pieces.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        #expect(words.contains("short version") && words.contains("Short tagged note."))
        #expect(!words.contains("Line 200") && words.count < long.count / 2)
        #expect(!words.contains("PRIVATE-TAGGED-WORDS"))

        // What the AI is told is the same sum.
        let reply = try Reply(try await made.ask())
        let lines = reply.text.components(separatedBy: "\n")
        let counted = lines.compactMap { line -> Int? in
            guard line.range(of: #"^\d+\. [^:]+: \d+ tokens$"#, options: .regularExpression) != nil else { return nil }
            return line.split(separator: " ").dropLast().last.flatMap { Int($0) }
        }
        #expect(counted.count == 3)
        let said = try #require(lines.first?.range(of: #"about (\d+) tokens"#, options: .regularExpression).flatMap { Int(lines[0][$0].split(separator: " ")[1]) })
        #expect(said == counted.reduce(0, +))
        #expect(said == result.total)
        #expect(reply.text.contains("4. left out: not available"))
    }

    @Test func aBudgetLeavesOutWhatDoesNotFit() async throws {
        let big = String(repeating: "word and more words. ", count: 1_500)
        let made = try Made()
        try made.put("# Small\nhi\n", "Files/small.md")
        try made.put(big, "Files/big.md")
        try made.pack(["{\"note\": \"Files/small.md\"}", "{\"note\": \"Files/big.md\"}", "{\"note\": \"Files/small.md\"}"])
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context(), budget: 1_000)
        #expect(result.total <= 1_000)
        #expect(result.items[0].isIncluded)
        #expect(result.items[1].state == .overBudget && result.items[1].pieces.isEmpty)
        // The note's own price, not that of the pages that would have fitted.
        #expect(result.items[1].tokens >= big.utf8.count / 3)
        #expect(result.items[2].isIncluded)
        #expect(result.total == result.items.filter(\.isIncluded).reduce(0) { $0 + $1.tokens })
        let reply = try Reply(try await made.ask(["path": .string("Files/Pack.md"), "max_tokens": .integer(1_000)]))
        #expect(reply.text.contains("2. left out: over the limit of 1000 tokens") && reply.text.contains("ask again with a larger `max_tokens`"))
        #expect(reply.text.count < big.count)
    }

    @Test func anItemThatNoLongerFitsShowsWhatItWouldCost() async throws {
        let made = try Made()
        try made.put(String(repeating: "word and more words. ", count: 125), "Files/first.md")
        try made.put(String(repeating: "word and more words. ", count: 1_500), "Files/big.md")
        try made.pack(["{\"note\": \"Files/first.md\"}", "{\"note\": \"Files/big.md\"}"])
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context(), budget: 1_000)
        #expect(result.items[0].isIncluded)
        #expect(result.items[1].state == .overBudget && result.items[1].tokens > 10_000 && result.items[1].pieces.isEmpty)
        #expect(result.total == result.items[0].tokens)
    }

    /// Every page isn't drawn to find that a PDF does not fit, but one that
    /// does is the same as with room to spare, and the price is close.
    @Test(arguments: [nil, [2, 4, 5]]) func aLongPDFComesWholeOrNotAtAll(pages: [Int]?) async throws {
        let passages = (1...8).map {
            Passage(id: "p\($0)#1", text: "Harbour plan \($0)", place: "Page \($0)", areas: [PassageArea(page: $0, x: 0.05, y: 0.1, width: 0.8, height: 0.08)])
        }
        let made = try Made(passages: passages, format: .pdf)
        try made.put(pdf(["Harbour plan"], pages: 8), "Files/s.pdf")
        let line = "{\"file\": \"Files/s.pdf\"" + (pages.map { ", \"pages\": \($0)" } ?? "") + "}"
        try made.pack([line, line])
        func items(_ budget: Int) async throws -> [PackItemResult] {
            try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context(), budget: budget).items
        }
        let free = try await items(200_000)
        let price = free[0].tokens, count = pages?.count ?? 8
        #expect(free.allSatisfy { $0.isIncluded } && free[0].pictures == count && price > count * 1_000)
        // Just enough for both, and then one token short.
        let exact = try await items(price * 2)
        #expect(exact.allSatisfy { $0.isIncluded })
        #expect(exact.map(\.pieces) == free.map(\.pieces) && exact.map(\.wordsOnlySaving) == free.map(\.wordsOnlySaving))
        let short = try await items(price * 2 - 1)
        #expect(short[0].isIncluded && short[1].state == .overBudget && short[1].tokens == price && short[1].pieces.isEmpty)
        // No room at all: the price is worked out from the first pages.
        for budget in [1_000, price + 10] {
            let last = try #require(try await items(budget).last)
            #expect(last.state == .overBudget && last.pieces.isEmpty && last.wordsOnlySaving == nil)
            #expect(abs(last.tokens - price) < price / 10, "\(last.tokens) for \(price)")
        }
    }

    @Test func aTagStopsReadingOnceThePackCannotHoldMore() async throws {
        let paths = (1...40).map { "Files/t\($0).md" }
        let made = try Made(tags: ["many": paths])
        for path in paths { try made.put("#many\n" + String(repeating: "Tagged words for a note. ", count: 60), path) }
        try made.pack(["{\"tag\": \"many\", \"limit\": 40}"])
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context(), budget: 1_000)
        #expect(result.items[0].notes > 0 && result.items[0].notes < 15)
        #expect(result.items[0].state == .overBudget)
    }

    // MARK: - Private notes

    @Test func aPrivateNoteInAPackIsNotThere() async throws {
        let made = try Made(hide: ["Secret/"], tags: ["vpn": ["Secret/x.md", "Files/open.md"]])
        try made.put("# Open\nPublic words.\n", "Files/open.md")
        try made.put("# Hidden\nZEBRA-SECRET-TEXT\n", "Secret/x.md")
        try made.pack(["{\"note\": \"Secret/x.md\"}", "{\"note\": \"Files/open.md\"}", "{\"tag\": \"vpn\"}", "{\"file\": \"Secret/x.md\", \"words_only\": true}"])
        let reply = try Reply(try await made.ask())
        #expect(!reply.isError)
        #expect(reply.text.contains("Public words."))
        #expect(!reply.sent("ZEBRA") && !reply.sent("Secret/x") && !reply.sent("x.md") && !reply.sent("Hidden"))
        #expect(reply.text.contains("1. left out: not available") && reply.text.contains("4. left out: not available"))
        // The same answer as a note that is not there.
        try made.pack(["{\"note\": \"Secret/nothing.md\"}", "{\"note\": \"Files/open.md\"}", "{\"tag\": \"vpn\"}", "{\"file\": \"Secret/nothing.md\", \"words_only\": true}"])
        let missing = try Reply(try await made.ask())
        #expect(missing.text == reply.text)
    }

    @Test func aPrivatePackIsNotThere() async throws {
        let made = try Made(hide: ["Secret/"])
        try made.put("---\ntype: pack\nitems:\n  - {\"note\": \"Files/a.md\"}\n---\n", "Secret/Pack.md")
        try made.put("Words\n", "Files/a.md")
        let reply = try Reply(try await made.ask(["path": .string("Secret/Pack.md")]))
        #expect(reply.isError && !reply.text.contains("Words"))
        let missing = try Reply(try await made.ask(["path": .string("Secret/Other.md")]))
        #expect(missing.text.replacingOccurrences(of: "Other", with: "Pack") == reply.text)
    }

    // MARK: - Client data

    @Test func aClientDataPackRefusesWhoIsNotListed() async throws {
        for (client, opens) in [("claude-code", true), ("other-ai", false), ("", false)] {
            let made = try Made()
            try made.put("# A\nCLIENT-WORDS\n", "Files/a.md")
            try made.pack(clientData: true, allowed: ["Claude Code"], ["{\"note\": \"Files/a.md\"}"])
            if !client.isEmpty { await made.hello(client) }
            let reply = try Reply(try await made.ask())
            #expect(reply.isError != opens, "client \(client)")
            #expect(reply.sent("CLIENT-WORDS") == opens, "client \(client)")
            if !opens { #expect(reply.text.contains("Client data")) }
        }
    }

    @Test func clientDataClosesWhenTheFlagCannotBeRead() async throws {
        let made = try Made()
        try made.put("# A\nCLIENT-WORDS\n", "Files/a.md")
        try made.put("---\ntype: pack\nclient_data: perhaps\nitems:\n  - {\"note\": \"Files/a.md\"}\n---\n", "Files/Pack.md")
        await made.hello("claude-code")
        let reply = try Reply(try await made.ask())
        #expect(reply.isError && !reply.sent("CLIENT-WORDS"))
    }

    @Test func otherToolsDoNotShowAClientDataPackToWhoIsNotListed() async throws {
        let made = try Made()
        try made.put("# A\nCLIENT-WORDS\n", "Files/a.md")
        try made.pack(clientData: true, allowed: ["Claude Code"], ["{\"note\": \"Files/a.md\"}"])
        // Not listed: read_file finds nothing, the same as for a missing file.
        await made.hello("other-ai")
        let refused = try Reply(try await made.ask(["path": .string("Files/Pack.md")], tool: "read_file"))
        let missing = try Reply(try await made.ask(["path": .string("Files/Nothing.md")], tool: "read_file"))
        #expect(refused.isError && !refused.sent("Files/a.md") && !refused.sent("Claude Code"))
        #expect(refused.text.replacingOccurrences(of: "Pack", with: "Nothing") == missing.text)
        // The same for one saved with Windows line endings.
        let windows = "---\r\ntype: pack\r\nclient_data: true\r\nallowed_ais: [Claude Code]\r\nitems:\r\n  - {\"note\": \"Files/a.md\"}\r\n---\r\n"
        try made.put(windows, "Files/Win.md")
        let win = try Reply(try await made.ask(["path": .string("Files/Win.md")], tool: "read_file"))
        #expect(win.isError && !win.sent("Files/a.md") && !win.sent("Claude Code"))
        // No name at all is not listed.
        let made2 = try Made()
        try made2.pack(clientData: true, allowed: ["Claude Code"], ["{\"note\": \"Files/a.md\"}"])
        #expect(try Reply(try await made2.ask(["path": .string("Files/Pack.md")], tool: "read_file")).isError)
        // Listed: it opens as any note does.
        let listed = try Made()
        try listed.pack(clientData: true, allowed: ["Claude Code"], ["{\"note\": \"Files/a.md\"}"])
        await listed.hello("claude-code")
        let opened = try Reply(try await listed.ask(["path": .string("Files/Pack.md")], tool: "read_file"))
        #expect(!opened.isError && opened.sent("Files/a.md"))
    }

    /// `read_note` and `print_context` reach packs in Scratch and in a project.
    @Test func noteToolsDoNotShowAClientDataPackToWhoIsNotListed() async throws {
        for (client, opens) in [("claude-code", true), ("other-ai", false), ("", false)] {
            let made = try Made()
            try made.api.workspace.apply(.createProject(name: "Mill"))
            try made.put("Open words.\n", "Projects/Mill/docs/Open.md")
            if !client.isEmpty { await made.hello(client) }
            for (eol, end) in [("\n", "---"), ("\r\n", "---"), ("\n", "...")] {
                let text = ["---", "type: pack", "client_data: true", "allowed_ais: [\"claude-code\"]", "items:", "  - {\"note\": \"Files/a.md\"}", end, "CLIENT-BODY", ""].joined(separator: eol)
                for path in ["Scratch/Pack.md", "Projects/Mill/docs/Pack.md"] {
                    try made.put(text, path)
                    let reply = try Reply(try await made.ask(["path": .string(path)], tool: "read_note"))
                    #expect(reply.isError != opens && reply.sent("CLIENT-BODY") == opens, "\(client) \(path)")
                    guard !opens else { continue }
                    #expect(!reply.sent("Files/a.md") && !reply.sent("allowed_ais"))
                    let missing = try Reply(try await made.ask(["path": .string(path.replacingOccurrences(of: "Pack", with: "Nothing"))], tool: "read_note"))
                    #expect(reply.text.replacingOccurrences(of: "Pack", with: "Nothing") == missing.text)
                }
                let context = try Reply(try await made.ask(["project": .string("Mill")], tool: "print_context"))
                #expect(!context.isError && context.sent("Open words.") && context.sent("CLIENT-BODY") == opens, "\(client)")
                if !opens { #expect(!context.sent("Pack") && !context.text.lowercased().contains("private note")) }
            }
        }
    }

    @Test func aClientDataPackBroughtInAsAnItemIsNotThereForWhoIsNotListed() async throws {
        let made = try Made(tags: ["clients": ["Files/Client.md"]])
        try made.put("# A\nOPEN-WORDS\n", "Files/a.md")
        try made.put("---\ntype: pack\nclient_data: true\nallowed_ais: [\"claude-code\"]\nitems:\n  - {\"note\": \"Files/a.md\"}\n---\n#clients\n", "Files/Client.md")
        try made.pack(["{\"note\": \"Files/Client.md\"}", "{\"tag\": \"clients\"}", "{\"note\": \"Files/a.md\"}"])
        await made.hello("other-ai")
        let reply = try Reply(try await made.ask())
        #expect(!reply.isError && reply.sent("OPEN-WORDS"))
        #expect(!reply.sent("claude-code") && !reply.sent("allowed_ais") && !reply.sent("Client.md"))
        #expect(reply.text.contains("1. left out: not available") && reply.text.contains("2. left out: "))
        // The AI on the list gets it.
        let listed = try Made()
        try listed.put("---\ntype: pack\nclient_data: true\nallowed_ais: [\"claude-code\"]\n---\nBODY-OF-CLIENT\n", "Files/Client.md")
        try listed.pack(["{\"note\": \"Files/Client.md\"}"])
        await listed.hello("claude-code")
        #expect(try Reply(try await listed.ask()).sent("BODY-OF-CLIENT"))
    }

    @Test func aPackThatIsNotClientDataOpensForAnyone() async throws {
        let made = try Made()
        try made.put("# A\nOPEN-WORDS\n", "Files/a.md")
        try made.pack(clientData: false, ["{\"note\": \"Files/a.md\"}"])
        let reply = try Reply(try await made.ask())
        #expect(!reply.isError && reply.sent("OPEN-WORDS"))
    }

    // MARK: - Blacking out

    private static let passages = [
        Passage(id: "i1#1", text: "Harbour plan", place: "Image", areas: [PassageArea(page: 1, x: 0.05, y: 0.1, width: 0.5, height: 0.13)]),
        Passage(id: "i1#2", text: "Fee 48200 crowns", place: "Image", areas: [PassageArea(page: 1, x: 0.05, y: 0.44, width: 0.6, height: 0.13)]),
    ]

    @Test func aBlackedOutParagraphIsGoneFromPictureAndWordsOfAPicture() async throws {
        let picture = png(["Harbour plan", "Fee 48200 crowns"])
        let made = try Made(passages: Self.passages)
        try made.put(picture, "Files/a.png")
        try made.pack(["{\"file\": \"Files/a.png\"}", "{\"file\": \"Files/a.png\", \"words_only\": true}"])
        let open = try Reply(try await made.ask())
        #expect(open.text.contains("48200"))
        #expect(try await recognized(#require(open.pictures.first)).contains("48200"))

        try made.put(companion("a.png", picture, leave: [Self.passages[1].mark]), "Files/a.png.md")
        let covered = try Reply(try await made.ask())
        #expect(!covered.isError && covered.pictures.count == 1)
        #expect(covered.text.contains("Harbour plan") && !covered.sent("48200") && !covered.sent("crowns"))
        let read = try await recognized(#require(covered.pictures.first))
        #expect(read.contains("Harbour") && !read.contains("48200") && !read.contains("crowns"))
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        #expect(result.items.allSatisfy { $0.markedOut == 1 })
    }

    @Test func aBlackedOutParagraphIsGoneFromPictureAndWordsOfAPDFPage() async throws {
        let file = pdf(["Harbour plan", "Fee 48200 crowns"])
        let passages = [
            Passage(id: "p1#1", text: "Harbour plan", place: "Page 1", areas: [PassageArea(page: 1, x: 0.05, y: 0.1, width: 0.8, height: 0.08)]),
            Passage(id: "p1#2", text: "Fee 48200 crowns", place: "Page 1", areas: [PassageArea(page: 1, x: 0.05, y: 0.34, width: 0.8, height: 0.08)]),
        ]
        let made = try Made(passages: passages, format: .pdf)
        try made.put(file, "Files/s.pdf")
        try made.pack(["{\"file\": \"Files/s.pdf\", \"pages\": [1]}"])
        let open = try Reply(try await made.ask())
        #expect(open.text.contains("48200"))
        #expect(try await recognized(#require(open.pictures.first)).contains("48200"))

        try made.put(companion("s.pdf", file, leave: [passages[1].mark]), "Files/s.pdf.md")
        let covered = try Reply(try await made.ask())
        #expect(!covered.isError && covered.pictures.count == 1)
        #expect(covered.text.contains("Harbour plan") && !covered.sent("48200") && !covered.sent("crowns"))
        let read = try await recognized(#require(covered.pictures.first))
        #expect(read.contains("Harbour") && !read.contains("48200") && !read.contains("crowns"))

        // Words only: the same page costs less, and the pack says by how much.
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        let item = try #require(result.items.first)
        let saving = try #require(item.wordsOnlySaving)
        #expect(saving > 0 && saving < item.tokens)
        try made.pack(["{\"file\": \"Files/s.pdf\", \"pages\": [1], \"words_only\": true}"])
        let words = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        #expect(words.items[0].tokens < item.tokens && words.items[0].wordsOnlySaving == nil)
        #expect(!words.items[0].pieces.contains { if case .picture = $0 { true } else { false } })
    }

    /// The person's own screen counts a Client data pack whose list is still
    /// empty, and gets just what an AI on the list would.
    @Test func theScreenLooksWithoutBeingOnTheList() async throws {
        let made = try Made()
        try made.put("# Findings\nOpen port.\npassword: plum-Tractor-93\n", "Files/a.md")
        try made.pack(clientData: true, ["{\"note\": \"Files/a.md\"}"])
        await #expect(throws: PackError.notListed(ai: nil)) {
            try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context(agent: nil))
        }
        let seen = try await made.assembler.look(packPath: "Files/Pack.md", context: made.context(agent: nil))
        try made.pack(clientData: true, allowed: ["claude-code"], ["{\"note\": \"Files/a.md\"}"])
        let sent = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        #expect(seen.items == sent.items && seen.total == sent.total && seen.total > 0)
        #expect(!"\(seen)".contains("plum-Tractor-93"))
        // A private pack stays shut here as well.
        try made.put("---\ntype: pack\nprivate: true\nitems:\n  - {\"note\": \"Files/a.md\"}\n---\n", "Files/Pack.md")
        await #expect(throws: PackError.notFound) {
            try await made.assembler.look(packPath: "Files/Pack.md", context: made.context(agent: nil))
        }
    }

    @Test func secretsInANoteAreBlackedOut() async throws {
        let made = try Made()
        try made.put("# Login\npassword: plum-Tractor-93\n", "Files/a.md")
        try made.pack(["{\"note\": \"Files/a.md\"}"])
        let reply = try Reply(try await made.ask())
        #expect(!reply.sent("plum-Tractor-93"))
    }

    // MARK: - Other items

    @Test func aTableIsAskedNotCopied() async throws {
        let made = try Made()
        try made.put("host,version\nalpha,9.1.4\nbeta,9.2.0\n", "Files/hosts.csv")
        try made.pack(["{\"table\": \"Files/hosts.csv\", \"query\": \"which hosts run 9.1.4?\"}"])
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        let item = try #require(result.items.first)
        #expect(item.isIncluded && item.detail == "asks questions")
        let words = item.pieces.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        #expect(words.contains("which hosts run 9.1.4?"))
        #expect(!words.contains("beta,9.2.0") && !words.contains("alpha"))
        #expect(item.tokens == PackAssembler.tokens(item.pieces))
    }

    @Test func aBoardRegionThatCannotBeCutIsLeftOutNotSentWhole() async throws {
        let made = try Made()
        try made.put("{\"type\":\"excalidraw\",\"version\":2,\"elements\":[],\"appState\":{},\"files\":{}}", "Files/b.excalidraw")
        try made.pack(["{\"board\": \"Files/b.excalidraw\", \"region\": {\"x\": 0, \"y\": 0, \"width\": 0.5, \"height\": 0.5}}"])
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        let item = try #require(result.items.first)
        if case .left = item.state {} else { Issue.record("a region of a board must not come whole: \(item.state)") }
        #expect(item.pieces.isEmpty && result.total == 0)
    }

    @Test func linesItCannotReadAreNeverSent() async throws {
        let made = try Made()
        try made.put("# A\nWords\n", "Files/a.md")
        try made.pack(["{\"note\": \"Files/a.md\", \"someday\": true}", "plain words", "{\"tag\": \"not a tag!\"}"])
        let result = try await made.assembler.assemble(packPath: "Files/Pack.md", context: made.context())
        #expect(result.items.count == 3 && result.items.allSatisfy { !$0.isIncluded } && result.total == 0)
    }

    @Test func aTagWithoutAnIndexBringsNothing() async throws {
        // The real lookup, with no index file.
        let made = try Made()
        try made.pack(["{\"tag\": \"vpn\"}"])
        let result = try await PackAssembler(maker: HandoverMaker()).assemble(packPath: "Files/Pack.md", context: made.context())
        if case .left = result.items[0].state {} else { Issue.record("expected left out") }
        #expect(result.total == 0)
    }

    // MARK: - The tool

    @Test func theToolRefusesWhatIsNotAPackAndBadArguments() async throws {
        let made = try Made()
        try made.put("---\ntype: note\n---\nWords\n", "Files/n.md")
        #expect(try Reply(try await made.ask(["path": .string("Files/n.md")])).text.contains("not a pack"))
        #expect(try Reply(try await made.ask(["path": .string("Files/none.md")])).isError)
        try made.pack([])
        #expect(try Reply(try await made.ask(["path": .string("Files/Pack.md"), "max_tokens": .integer(5)])).isError)
        #expect(try Reply(try await made.ask(["path": .string("Files/Pack.md"), "other": .bool(true)])).isError)
        let empty = try Reply(try await made.ask())
        #expect(!empty.isError && empty.text.contains("about 0 tokens"))
        #expect(ToolRegistry.standard.names.contains("read_pack"))
    }
}
