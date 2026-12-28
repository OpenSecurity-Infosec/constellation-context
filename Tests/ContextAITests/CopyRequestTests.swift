@testable import ContextAI
import Foundation
import Testing

private struct CopyFake: ModelTransport {
    var text = "## One evening\nFour steps"
    var output = 40
    let seen = Seen()
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [[String: Any]] = []
        func add(_ json: [String: Any]) { lock.withLock { all.append(json) } }
        var bodies: [[String: Any]] { lock.withLock { all } }
    }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        seen.add(try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:])
        return (200, try JSONSerialization.data(withJSONObject: [
            "model": "m", "choices": [["message": ["content": text]]], "usage": ["prompt_tokens": 50, "completion_tokens": output],
        ]))
    }
}

@Suite struct CopyRequestTests {
    private func asker(_ fake: CopyFake, maxTokens: Int? = nil) -> CopyAsker {
        CopyAsker(
            client: ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: fake),
            textGuard: TextGuard(isPrivate: { $0.contains("#private") }, cover: { $0.replacingOccurrences(of: "hunter2", with: "[blacked out]") }, holdsMark: { $0.contains("[blacked out]") }),
            maxTokens: maxTokens)
    }

    private let request = CopyRequest(text: "# Report\n\nThe switch says hunter2.", idea: .asAttack)

    @Test func theNoteGoesBlackedOutAndTheAnswerComesBack() async throws {
        let fake = CopyFake(text: "```markdown\n## One evening\nFour steps\n```")
        let reply = try await asker(fake).copy(for: request)
        #expect(reply.text == "## One evening\nFour steps")
        let sent = String(describing: fake.seen.bodies)
        #expect(sent.contains("[blacked out]") && !sent.contains("hunter2") && sent.contains(CopyIdea.asAttack.ask))
    }

    @Test func nothingPrivateGoesNorDoesARefusalLetItThrough() async throws {
        let fake = CopyFake(), asker = asker(fake)
        await #expect(throws: AIActionError.privateNote) { try await asker.copy(for: CopyRequest(text: "a #private", idea: .half)) }
        await #expect(throws: AIActionError.privateNote) { try await asker.copy(for: CopyRequest(text: "a", idea: CopyIdea(words: "like my #private one"))) }
        await #expect(throws: AIActionError.clientData) { try await asker.copy(for: request) { .clientData } }
        #expect(fake.seen.bodies.isEmpty)
    }

    /// It was made private while the model worked: the answer is dropped.
    @Test func theCheckIsAskedAgainWithTheAnswer() async throws {
        let fake = CopyFake(), seen = fake.seen
        await #expect(throws: AIActionError.privateNote) { try await asker(fake).copy(for: request) { seen.bodies.isEmpty ? nil : .privateNote } }
        #expect(seen.bodies.count == 1)
    }

    @Test func halfANoteIsNeverACopy() async throws {
        await #expect(throws: CopyAskError.cutOff) { try await asker(CopyFake(output: 99_999)).copy(for: request) }
        await #expect(throws: CopyAskError.empty) { try await asker(CopyFake(text: " \n")).copy(for: request) }
        await #expect(throws: AIActionError.blackedOutReply) { try await asker(CopyFake(text: "It says [blacked out].")).copy(for: request) }
        let long = CopyFake()
        await #expect(throws: CopyAskError.tooLong) { try await asker(long, maxTokens: 5_000).copy(for: CopyRequest(text: String(repeating: "word ", count: 8_000), idea: .half)) }
        #expect(long.seen.bodies.isEmpty)
    }

    @Test func aNumberOrLinkTheNoteHasNotIsSeen() {
        let note = "Four findings in 12 days, see [[Lab]]."
        #expect(!CopyAsker.saysMore("1. first\n2. then 12 days, 4 findings", than: note))
        #expect(CopyAsker.saysMore("It took 14 days.", than: note) && CopyAsker.saysMore("See [[Office]].", than: note))
        #expect(CopyIdea(words: "  as a \n letter ").name == "as a letter")
        #expect(CopyIdea(words: String(repeating: "long ", count: 30)).name.count <= 40)
    }
}
