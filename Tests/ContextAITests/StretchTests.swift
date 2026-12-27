@testable import ContextAI
import Foundation
import Testing

private func longLine(_ words: Int, _ word: String = "word") -> String { Array(repeating: word, count: words).joined(separator: " ") }

/// Answers with what it is told, and keeps each request.
private final class StretchTransport: ModelTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [String] = []
    let answer: String
    init(_ answer: String) { self.answer = answer }
    var bodies: [String] { lock.withLock { _bodies } }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        lock.withLock { _bodies.append(String(decoding: body, as: UTF8.self)) }
        return (200, try JSONSerialization.data(withJSONObject: ["model": "m", "choices": [["message": ["content": answer]]]]))
    }
}

@Suite struct StretchParagraphTests {
    private func found(_ text: String, title: Bool = true, stretched: Set<String> = []) -> [String] {
        let ns = text as NSString
        return StretchParagraphs.find(in: ns, skipsFirstLine: title) { stretched.contains(ns.substring(with: $0)) }.paragraphs.map { ns.substring(with: $0) }
    }

    @Test func aLongLineIsAParagraphAndTheTitleIsNot() {
        let body = longLine(30)
        #expect(found("# Call with Priya\n\n\(body)\n") == [body])
        #expect(found("Call with Priya\n\(body)") == [body])
        // A long first line is drawn as the title.
        #expect(found(body).isEmpty)
        #expect(found(body, title: false) == [body])
    }

    @Test func twoLongLinesAreTwoParagraphsAndShortOnesAreOne() {
        let a = longLine(30, "a"), b = longLine(26, "b")
        #expect(found("T\n\(a)\n\(b)\n") == [a, b])
        // Wrapped by hand at 80 letters, as in many vaults.
        let wrapped = (0..<4).map { _ in longLine(12, "wrap") }.joined(separator: "\n")
        #expect(found("T\n\n\(wrapped)\n\nshort end") == [wrapped])
        #expect(found("T\n\(longLine(10))\n\n\(longLine(10))").isEmpty)
    }

    @Test func otherMarkdownIsLeftAlone() {
        let l = longLine(40)
        for block in ["- \(l)", "* [ ] \(l)", "12. \(l)", "> \(l)", "## \(l)", "| \(l) | b |", "```\n\(l)\n```", "~~~~\n\(l)\n~~~\n\(l)\n~~~~",
                      "$$\n\(l)\n$$", "%% \(l) %%", "%%\n\(l)\n%%", "<div>\n\(l)\n</div>", "- item\n  \(l)", "\t\(l)", "    \(l)",
                      "![[picture.png]] \(l)", "[^1]: \(l)", "::math \(l)", longLine(30, "#tag"), "a | b\n--- | ---\n\(l) | \(l)"] {
            #expect(found("T\n\n\(block)\n") == [], "\(block.prefix(30))")
        }
        // The text after each of them is found again.
        #expect(found("T\n\n```\ncode\n```\n\(l)\n\n<b>\nx\n\n\(l)") == [l, l])
    }

    @Test func anObsidianNotesHeaderIsNoParagraph() {
        let l = longLine(40)
        #expect(found("---\ntitle: x\nsummary: \(l)\n---\n\(l)\n") == [l])
        #expect(found("---\n\(l)").count == 1, "a line with no end is no header")
    }

    @Test func aLineThatWasStretchedIsAParagraphHoweverShort() {
        #expect(found("T\nPriya wants it by May.\nshort line\n", stretched: ["Priya wants it by May."]) == ["Priya wants it by May."])
    }

    @Test func rangesAreInUTF16AndLeaveTheLineBreakOut() {
        let body = "🙂 " + longLine(30, "né")
        let text = "T 👩‍👩‍👧\r\n\r\n\(body)\r\nend" as NSString
        #expect(StretchParagraphs.find(in: text, skipsFirstLine: true).paragraphs.map { text.substring(with: $0) } == [body])
        #expect(StretchParagraphs.find(in: "", skipsFirstLine: true).paragraphs.isEmpty)
    }

    @Test func aPlaceInTheTextFindsItsParagraphAndItsLine() {
        let long = longLine(30), text = "# T\n\nshort one\n- item\n\(long)\n\nend" as NSString
        let page = StretchParagraphs.find(in: text, skipsFirstLine: true)
        func line(_ words: String) -> NSRange { text.range(of: words) }
        #expect(page.paragraphs == [line(long)])
        #expect(page.paragraph(at: line(long).location) == line(long) && page.paragraph(at: NSMaxRange(line(long))) == line(long))
        #expect(page.paragraph(at: line(long).location - 1) == nil && page.paragraph(at: text.length) == nil)
        #expect(page.line(at: line("short one").location + 3) == line("short one") && page.line(at: text.length) == line("end"))
        #expect(page.line(at: 1) == nil && page.line(at: line("item").location) == nil)
    }

    /// The quick look at a line's first letter against what each line is.
    @Test func everyKindOfLineSpaceAndBreakIsReadAsMarkdownHasIt() {
        let l = longLine(30)
        for (text, wanted) in [("\u{2028}\(l)", [l]), ("x\r\(l)\ry", [l]), ("T\n1234567890. \(l)", ["1234567890. \(l)"]), ("T\n9) \(l)", []), ("T\n-\(l)", ["-\(l)"]),
                           ("T\n-\n  \(l)\n\(l)", [l]), ("T\n   \(l)", ["   \(l)"]), ("T\n\(l)\n|-|", []), ("T\n\(l) | b\n-|-\nc | d\n\(l)", [l]),
                           ("T\n~~~\n```\n\(l)\n~~~\n\(l)", [l]), ("T\nÉtat \(l)\n« \(l) »", ["État \(l)", "« \(l) »"])] as [(String, [String])] {
            #expect(found(text) == wanted, "\(text.prefix(20).debugDescription)")
        }
    }
}

@Suite struct StretchRequestTests {
    private let paragraph = "Priya wants a first look at findings by January 15 and the full report a week later. "
        + "Testing stays after 8 PM because the call center is live, see [[Larkspur scope]] and https://example.com/a. "
        + "There are three testers and the budget is 10,000 dollars. Payroll is off the table."

    private func answer(_ line: String, _ points: String, _ all: String? = nil) throws -> String {
        var json = ["one_line": line, "key_points": points]
        json["everything"] = all
        return String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
    }

    private func client(_ transport: StretchTransport) -> ModelClient {
        ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport)
    }

    private let open = TextGuard(isPrivate: { $0.contains("#private") }, cover: { $0.replacingOccurrences(of: "hunter2", with: "[blacked out]") }, holdsMark: { $0.contains("[blacked out]") })

    @Test func allLengthsComeFromOneAnswerFencedOrNot() throws {
        let reply = try answer("Findings by January 15.", "Priya wants findings by January 15. Testing stays after 8 PM.")
        for text in [reply, "```json\n\(reply)\n```", "Here it is:\n\(reply)"] {
            let versions = StretchReply.parse(text, original: paragraph)
            #expect(versions?.oneLine == "Findings by January 15.")
            #expect(versions?.keyPoints == "Priya wants findings by January 15. Testing stays after 8 PM.")
            #expect(versions?.everything == nil)
        }
        #expect(StretchReply.parse("I can't do that.", original: paragraph) == nil)
        #expect(StretchReply.parse("{\"one_line\": 4}", original: paragraph)?.isEmpty == true)
    }

    @Test func aNumberLinkOrTagThatIsNotInTheParagraphIsNeverShown() throws {
        let points = "Priya wants findings by January 15 and the budget is 10000 dollars for 3 testers."
        for wrong in ["Findings by January 16.", "See [[Larkspur report]].", "See https://example.com/b.", "It is #urgent now.", "It costs 10,000.50."] {
            let versions = StretchReply.parse(try answer(wrong, points), original: paragraph)
            #expect(versions?.oneLine == nil, "\(wrong)")
            #expect(versions?.keyPoints == points, "the same numbers written another way are fine")
        }
        #expect(StretchReply.parse(try answer("See [[Larkspur scope]].", points), original: paragraph)?.oneLine != nil)
    }

    @Test func aLengthThatIsNotShorterIsNoLength() throws {
        let versions = StretchReply.parse(try answer(paragraph, paragraph + " And so on."), original: paragraph)
        #expect(versions?.oneLine == nil && versions?.keyPoints == nil)
        // No longer than the line above it.
        #expect(StretchReply.parse(try answer("Findings are due soon.", "Findings due."), original: paragraph)?.keyPoints == nil)
    }

    @Test func listsAndLineBreaksBecomeRunningTextAndHeadingsNothing() throws {
        let versions = StretchReply.parse(try answer("# Findings", "- Findings are due.\n- Payroll is off.\n"), original: paragraph)
        #expect(versions?.oneLine == nil)
        #expect(versions?.keyPoints == "Findings are due. Payroll is off.")
    }

    @Test func everythingIsOnlyAskedForForAnotherReader() async throws {
        let transport = StretchTransport(try answer("Findings by January 15.", "Priya wants findings by January 15. Payroll is off.", "All of it in plainer words."))
        let stretcher = Stretcher(client: client(transport), textGuard: open)
        _ = try await stretcher.versions(of: StretchRequest(text: paragraph))
        let plain = try await stretcher.versions(of: StretchRequest(text: paragraph, level: 2))
        #expect(plain.everything == "All of it in plainer words.")
        #expect(!transport.bodies[0].contains("everything"))
        #expect(transport.bodies[1].contains("everything") && transport.bodies[1].contains("at 2 on a scale"))
        #expect(StretchRequest(text: "a", level: 99).level == 10 && StretchRequest(text: "a", level: -3).level == 0)
    }

    @Test func nothingPrivateLeavesAndAPasswordIsBlackedOut() async throws {
        let transport = StretchTransport(try answer("Findings.", "Findings are due."))
        let stretcher = Stretcher(client: client(transport), textGuard: open)
        await #expect(throws: AIActionError.privateNote) { try await stretcher.versions(of: StretchRequest(text: paragraph + " #private")) }
        #expect(transport.bodies.isEmpty)
        _ = try await stretcher.versions(of: StretchRequest(text: paragraph + " The key is hunter2."))
        #expect(transport.bodies.count == 1 && !transport.bodies[0].contains("hunter2"))
        // What stands for a password never comes back as text.
        let leaky = Stretcher(client: client(StretchTransport(try answer("The key is [blacked out].", "Findings are due."))), textGuard: open)
        await #expect(throws: AIActionError.blackedOutReply) { try await leaky.versions(of: StretchRequest(text: paragraph)) }
    }

    @Test func aNoteThatTurnsPrivateBehindTheMeterSendsNothingAndGivesTheRoomBack() async throws {
        final class Count: @unchecked Sendable { let lock = NSLock(); var asked: [ModelJob] = [], released = 0 }
        let count = Count(), transport = StretchTransport(try answer("Findings.", "Findings are due."))
        var metered = client(transport)
        metered.gate = { job, _, _, _ in
            count.lock.withLock { count.asked.append(job) }
            return { count.lock.withLock { count.released += 1 } }
        }
        let stretcher = Stretcher(client: metered, textGuard: open)
        await #expect(throws: AIActionError.privateNote) { try await stretcher.versions(of: StretchRequest(text: paragraph), refusal: { .privateNote }) }
        #expect(transport.bodies.isEmpty && count.asked == [.stretch] && count.released == 1)
    }

    @Test func theJobsLimitCapsTheAnswer() async throws {
        let transport = StretchTransport(try answer("Findings.", "Findings are due."))
        _ = try await Stretcher(client: client(transport), textGuard: open, maxTokens: 1_000).versions(of: StretchRequest(text: paragraph))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(transport.bodies[0].utf8)) as? [String: Any])
        let cap = json.first { $0.key.hasPrefix("max") }?.value as? Int
        #expect((1..<1_000).contains(cap ?? 0))
    }

    @Test func anAnswerWithNothingUsableIsAnError() async throws {
        let stretcher = Stretcher(client: client(StretchTransport("No.")), textGuard: open)
        await #expect(throws: StretchError.unusable) { try await stretcher.versions(of: StretchRequest(text: paragraph)) }
    }
}
