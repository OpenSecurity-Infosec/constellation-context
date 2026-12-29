@testable import ContextAI
@testable import ContextApp
@testable import ContextAutomation
import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// A password in plain words, on every way from a note to a model, with the rules
/// the app brings. It doesn't go, and nothing puts "[blacked out]" into a note.
@Suite struct PrivacySaidTests {
    private struct Tap: ModelTransport {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [String] = []
            func add(_ text: String) { lock.withLock { all.append(text) } }
            var text: String { lock.withLock { all.joined(separator: "\n") } }
        }
        let seen = Seen(), reply: String

        func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            for message in json?["messages"] as? [[String: Any]] ?? [] {
                if let text = message["content"] as? String { seen.add(text) }
                for part in message["content"] as? [[String: Any]] ?? [] { seen.add(part["text"] as? String ?? "") }
            }
            return (200, try JSONSerialization.data(withJSONObject: ["model": "m", "choices": [["message": ["content": reply], "finish_reason": "stop"]]]))
        }
    }

    private static let says = "The wifi password is sunflower"
    /// Said in the first line, asked and answered below, said again at the end.
    private static let note = "# Halden office\n\n\(says).\n\nThe printer is on floor two.\n\nWhat's the alarm code?\n4417\n\nTry Sunflower in the cellar too.\n"
    private static let hidden = "# Halden office\n\nThe wifi password is [blacked out].\n\nThe printer is on floor two.\n\nWhat's the alarm code?\n[blacked out]\n\nTry [blacked out] in the cellar too.\n"

    private func rules() async -> TextGuard {
        await ContextWindowController.textGuard(BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-said-\(UUID().uuidString)")))
    }

    private func client(_ tap: Tap) -> ModelClient { ModelClient(apiKey: "made-up", transport: tap) }

    private func expectHidden(_ tap: Tap, _ place: SourceLocation = #_sourceLocation) {
        let text = tap.seen.text
        #expect(text.contains(BlackOut.mark) && !text.lowercased().contains("sunflower") && !text.contains("4417"), "\(text)", sourceLocation: place)
    }

    private func json(_ object: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) }

    // MARK: - What writes the text back

    @Test(arguments: [AIAction.summarize, .tidy, .compact, .extract(project: "Halden")]) func anActionSendsNoneAndTakesNoMark(_ action: AIAction) async throws {
        let rules = await rules(), good = Tap(reply: "All is well."), bad = Tap(reply: Self.hidden)
        let proposal = try await AIActions(client: client(good), textGuard: rules).propose(action, note: Self.note, projectContext: "Tom has sunflower too.")
        #expect(good.seen.text.contains(Self.hidden.trimmingCharacters(in: .newlines)))
        expectHidden(good)
        // The person's own words are still there.
        if case .extract = action { #expect(proposal.original == "Tom has sunflower too.") } else { #expect(proposal.original == Self.note) }
        if action == .summarize { #expect(proposal.proposed.hasPrefix(Self.note)) }
        #expect(!proposal.proposed.contains(BlackOut.mark))
        await #expect(throws: AIActionError.blackedOutReply) { try await AIActions(client: client(bad), textGuard: rules).propose(action, note: Self.note, projectContext: "x") }
    }

    @Test func askSendsNoneAndAChangeLeavesItAlone() async throws {
        let rules = await rules(), tap = Tap(reply: "CHANGE\n" + (try json(["changes": [["find": "The printer is on floor two.", "replace": "The printer is on floor three."]]])))
        let request = AskRequest(
            question: "is sunflower right?", subject: AskSubject(kind: .note, text: Self.note), along: [AskAlong(title: "Cellar", text: "sunflower works here")],
            earlier: [AskTurn(question: "and sunflower?", answer: "it's there")])
        let reply = try await NoteAsker(client: client(tap), textGuard: rules).ask(request).reply
        expectHidden(tap)
        #expect(reply == .change(summary: "", changes: [AskChange(find: "The printer is on floor two.", replace: "The printer is on floor three.")]))
        for text in ["ANSWER\nIt's [blacked out].", "CHANGE\n" + (try json(["changes": [["find": "The wifi password is [blacked out].", "replace": "It is [blacked out]."]]]))] {
            await #expect(throws: AIActionError.blackedOutReply) { try await NoteAsker(client: client(Tap(reply: text)), textGuard: rules).ask(request) }
        }
    }

    @Test func aStretchedParagraphHasNoneAndTheMarkNeverBecomesText() async throws {
        let rules = await rules(), good = Tap(reply: try json(["one_line": "It works.", "key_points": "It works."]))
        let asks = Stretcher(client: client(good), textGuard: rules)
        _ = try await asks.versions(of: StretchRequest(text: "\(Self.says). It works in the hall and in the cellar."))
        expectHidden(good)
        // The line above names it.
        let page = "What's the wifi password?\n\nsunflower\n", range = (page as NSString).range(of: "sunflower")
        #expect(await StretchExtension.covered(range, of: page, page: page, original: "sunflower") == BlackOut.mark)
        let bad = Tap(reply: try json(["one_line": "The wifi password is [blacked out].", "key_points": "It works."]))
        await #expect(throws: AIActionError.blackedOutReply) { try await Stretcher(client: client(bad), textGuard: rules).versions(of: StretchRequest(text: Self.says + ". It works.")) }
    }

    @Test func theLensKeepsThePagesWords() async throws {
        let rules = await rules(), text = "# Halden\n\n\(Self.says) in the hall.\n\nWhat's the alarm code?\n4417\n", passages = LensPage.read(text).passages
        let tap = Tap(reply: #"{"items":[{"id":1,"text":"Anyone gets in with [blacked out]."}]}"#)
        #expect(try await LensAsker(client: client(tap), textGuard: rules).read([passages[1]], through: .client) == [.differs])
        expectHidden(tap)
        // In the app such a line isn't asked about at all.
        let ground = LensGround.full(text, titlesFirstLine: false, file: nil, workspace: nil)
        #expect(ground.secrets.count == 2 && ground.secrets.contains(1))
    }

    @Test func aDropSortsLinesWithoutIt() async throws {
        let rules = await rules(), tap = Tap(reply: try json(["rows": [["lines": [4], "name": "Door code"], ["lines": [2], "name": BlackOut.mark]]]))
        let request = RowSortRequest(noun: "x", lines: ["Guest wifi password:", "sunflower", "Door code:", "4417", "Printer on floor two"], columns: [])
        let rows = try await RowSorter(client: client(tap), textGuard: rules, coverLines: PhotoRows.covered).rows(of: request)
        expectHidden(tap)
        // What the model couldn't read keeps the words of its line.
        #expect(rows.map(\.name) == ["4417", "sunflower"])
    }

    @Test func aFixLeavesItInTheFile() async throws {
        let rules = await rules(), file = "# the wifi password is sunflower\nprnt('sunflower')\n"
        let good = Tap(reply: try json(["summary": "A typo.", "changes": [["find": "prnt(", "replace": "print("]]])), bad = Tap(reply: try json(["summary": "x", "changes": [["find": "prnt('[blacked out]')", "replace": "print('[blacked out]')"]]]))
        let request = FixRequest(fileName: "a.py", file: file, error: "line 2: prnt('sunflower') is not defined")
        #expect(try await Fixer(client: client(good), textGuard: rules).fix(for: request).fixed == file.replacingOccurrences(of: "prnt", with: "print"))
        expectHidden(good)
        await #expect(throws: AIActionError.blackedOutReply) { try await Fixer(client: client(bad), textGuard: rules).fix(for: request) }
    }

    @Test func aCopyIsMadeWithoutIt() async throws {
        let rules = await rules(), good = Tap(reply: "# Halden office\n\nAll of it, shorter.\n"), bad = Tap(reply: Self.hidden), request = CopyRequest(text: Self.note, idea: .half)
        #expect(try await CopyAsker(client: client(good), textGuard: rules).copy(for: request).text.contains("shorter"))
        expectHidden(good)
        await #expect(throws: AIActionError.blackedOutReply) { try await CopyAsker(client: client(bad), textGuard: rules).copy(for: request) }
    }

    /// Said in the middle of a sentence, or noted down short: on every way the same.
    @Test(arguments: [
        "The password for Kari's laptop is marigold.", "Kari says that the password is marigold.", "The password has been changed to marigold.", "The password is marigold but it changes soon.",
        "Wifi password - marigold", "Wifi password – marigold", "pass: marigold", "The password is elephant.",
    ]) func noWordingGoesOnAnyWay(_ line: String) async throws {
        let rules = await rules(), note = "# Halden office\n\nthe printer is on floor two\n\n\(line)\n\nKari orders paper.\n"
        func expectNone(_ way: String, _ tap: Tap, _ place: SourceLocation = #_sourceLocation) {
            let text = tap.seen.text
            #expect(text.contains(BlackOut.mark) && !text.contains("marigold") && !text.contains("elephant"), "\(way): \(text)", sourceLocation: place)
        }
        for action in [AIAction.tidy, .compact, .summarize, .extract(project: "Halden")] {
            let tap = Tap(reply: "All is well.")
            #expect(!(try await AIActions(client: client(tap), textGuard: rules).propose(action, note: note, projectContext: "x")).proposed.contains(BlackOut.mark))
            expectNone("\(action)", tap)
        }
        let ask = Tap(reply: "ANSWER\nYes.")
        _ = try await NoteAsker(client: client(ask), textGuard: rules).ask(AskRequest(question: "where is the printer?", subject: AskSubject(kind: .note, text: note), along: [], earlier: []))
        expectNone("ask", ask)
        let copy = Tap(reply: "# Halden office\n\nPrinter on floor two.")
        _ = try? await CopyAsker(client: client(copy), textGuard: rules).copy(for: CopyRequest(text: note, idea: .half))
        expectNone("copy", copy)
        let writer = Tap(reply: "ok")
        _ = try await ModelClient(apiKey: "made-up", transport: CoveringTransport(base: writer)).complete(job: .ask, system: "s", user: note)
        expectNone("writer", writer)
        let vault = BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-said-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: vault.root) }
        try FileManager.default.createDirectory(at: vault.root.appendingPathComponent("Scratch"), withIntermediateDirectories: true)
        try note.write(to: vault.root.appendingPathComponent("Scratch/Office.md"), atomically: true, encoding: .utf8)
        let read = String(describing: try await Automation(vault: vault).call("read_note", arguments: ["path": .string("Scratch/Office.md")]))
        #expect(read.contains(BlackOut.mark) && !read.contains("marigold") && !read.contains("elephant"), "\(read)")
    }

    // MARK: - What only reads

    @Test func aPartDrawnRoundSendsNoneInItsWordsNorOnThePicture() async throws {
        let rules = await rules(), words = ["Guest wifi password:", "sunflower", "Printer on floor two"]
        let shapes = words.enumerated().map { AskShape(id: "s\($0.offset)", kind: "text", text: $0.element, x: 0, y: $0.offset * 40, width: 200, height: 25) }
        // On the picture the shape is painted over, and its words are the mark.
        let secret = await AskRegion.secretShapes(shapes.map { ($0.id, $0.text ?? "") })
        #expect(secret == ["s1"])
        let sent = shapes.map { AskShape(id: $0.id, kind: $0.kind, text: secret.contains($0.id) ? BlackOut.mark : $0.text, x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        let part = AskPart(picture: RegionPicture(data: Data([0x89, 0x50, 0x4E, 0x47]), width: 200, height: 120), shapes: sent, inCircle: 3, unsent: words.joined(separator: "\n"))
        // The question goes by what the board says too.
        let request = part.request("is sunflower old?", earlier: [])
        let tap = Tap(reply: "ANSWER\nIt is."), bad = Tap(reply: "ANSWER\nIt is [blacked out].")
        _ = try await RegionAsker(client: client(tap), textGuard: rules).ask(request)
        expectHidden(tap)
        #expect(tap.seen.text.hasSuffix("The person's question: is [blacked out] old?"))
        await #expect(throws: AIActionError.blackedOutReply) { try await RegionAsker(client: client(bad), textGuard: rules).ask(request) }
        // The words of a file, a passage each.
        let page = CoveredPassages(words.map { Passage(id: $0, text: $0, place: "p. 1") })
        #expect(page.texts.map(\.text) == [words[0], BlackOut.mark, words[2]])
    }

    @Test func theWritersRequestHasNoneThoughOnlyThePageNamesIt() async throws {
        let tap = Tap(reply: "ok")
        _ = try await ModelClient(apiKey: "made-up", transport: CoveringTransport(base: tap)).complete(job: .ask, system: "A note of Tom: sunflower opens it.", user: Self.note)
        expectHidden(tap)
        #expect(tap.seen.text == "A note of Tom: [blacked out] opens it.\n" + Self.hidden)
        // A source came covered: nothing in the request says any more what it named.
        let other = Tap(reply: "ok")
        _ = try await ModelClient(apiKey: "made-up", transport: CoveringTransport(base: other, unsent: { ["sunflower"] })).complete(job: .ask, system: "The wifi password is [blacked out].", user: "Try Sunflower first.")
        #expect(other.seen.text == "The wifi password is [blacked out].\nTry [blacked out] first.")
    }

    @Test func aPackAndItsQuestionShareWhatTheyName() async {
        let rules = await rules()
        let items = [Self.note, "Sunflower opens the cellar."].enumerated().map { index, text in
            PackItemResult(index: index, item: .note(path: "a.md"), label: "a", detail: "", tokens: 1, state: .included, pieces: [.text(text)], markedOut: 0, notes: 1, wordsOnlySaving: nil)
        }
        let texts = PackAsker.parts(PackResult(name: "Halden", clientData: false, allowedAIs: [], items: items, budget: 1_000), question: "is sunflower old?", cover: rules.coverAll).compactMap { part -> String? in
            if case .text(let text) = part { text } else { nil }
        }
        #expect(texts == [Self.hidden, "[blacked out] opens the cellar.", "The person's question: is [blacked out] old?"])
        // The assembler covers its items, and knows what they named.
        let pack = PackResult(name: "Halden", clientData: false, allowedAIs: [], items: [], budget: 1_000, unsent: ["sunflower"])
        guard case .text(let question)? = PackAsker.parts(pack, question: "is sunflower old?", cover: rules.coverAll).last else { Issue.record("no question"); return }
        #expect(question == "The person's question: is [blacked out] old?")
    }

    @Test func thePersonSeesWhatAnAIGets() async {
        #expect(AIGets(text: Self.note, textGuard: await rules()).text == Self.hidden)
    }

    /// What a job tells the model is the same as before: no word of it is one.
    @Test func whatTheJobsSayStaysAsItIs() {
        let subject = AskSubject(kind: .note, text: "x"), passage = LensPassage(row: ["a", "b"], columns: ["A", "B"])
        let all = [AIAction.summarize, .tidy, .compact, .extract(project: "Halden")].map(\.system)
            + [AskRequest(question: "q", subject: subject).system, StretchRequest(text: "a").system, CopyRequest(text: "a", idea: .half).system, PackAsker.system]
            + [Lens.client, .risky].map { LensRequest(lens: $0, passages: [passage], known: []).system }
            + [RowSortRequest(noun: "x", lines: ["a"], columns: []).system, FixRequest(fileName: "a", file: "a", error: "a").system]
        for text in all { #expect(BlackOut.cover(text).text == text) }
        // The model gets words and no picture, so it is told of the mark.
        let ask = AskRequest(question: "q", subject: subject).system
        #expect(ask.contains("The mark \(BlackOut.mark)") && !ask.lowercased().contains("black square"))
    }
}
