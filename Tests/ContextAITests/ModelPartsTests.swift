@testable import ContextAI
import Foundation
import Testing

/// Answers 200 for every model except `failing`, which gets status 500.
/// Keeps every body it saw and counts both kinds of call.
private final class PartsTransport: ModelTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [[String: Any]] = []
    private var _streams: [[String: Any]] = []
    var failing: String?
    var bodies: [[String: Any]] { lock.withLock { _bodies } }
    var streams: [[String: Any]] { lock.withLock { _streams } }
    var callCount: Int { lock.withLock { _bodies.count + _streams.count } }

    private func json(_ body: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
    }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        let object = json(body)
        lock.withLock { _bodies.append(object) }
        if object["model"] as? String == failing { return (500, Data("{}".utf8)) }
        let payload: [String: Any] = [
            "model": object["model"] ?? "",
            "choices": [["message": ["content": "ok"]]],
        ]
        return (200, try JSONSerialization.data(withJSONObject: payload))
    }

    func stream(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) -> AsyncThrowingStream<Data, Error> {
        let object = json(body)
        lock.withLock { _streams.append(object) }
        let bad = object["model"] as? String == failing
        return AsyncThrowingStream { continuation in
            if bad {
                continuation.finish(throwing: ModelError.answered(status: 500))
            } else {
                continuation.yield(Data("data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\ndata: [DONE]\n".utf8))
                continuation.finish()
            }
        }
    }
}

private final class Rows: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UsageRecord] = []
    var sink: UsageSink { { [self] record in lock.withLock { storage.append(record) } } }
    var all: [UsageRecord] { lock.withLock { storage } }
}

@Suite struct ModelPartsTests {
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    @Test func picturesAndWordsReachTheBody() async throws {
        let transport = PartsTransport()
        let client = ModelClient(apiKey: "k", transport: transport)
        _ = try await client.complete(
            job: .ask, system: "sys",
            parts: [.image(png, mime: "image/png", label: "The board"), .text("What is here?")],
            imageTokens: 100)
        let messages = transport.bodies[0]["messages"] as? [[String: Any]]
        let content = messages?.last?["content"] as? [[String: Any]]
        #expect(content?.count == 3)
        #expect(content?[0]["type"] as? String == "text")
        #expect(content?[0]["text"] as? String == "The board")
        #expect(content?[1]["type"] as? String == "image_url")
        let url = (content?[1]["image_url"] as? [String: Any])?["url"] as? String
        #expect(url == "data:image/png;base64,\(png.base64EncodedString())")
        #expect(content?[2]["text"] as? String == "What is here?")
    }

    @Test func oneTextPartIsTheOldPlainBody() async throws {
        let transport = PartsTransport()
        let client = ModelClient(apiKey: "k", transport: transport)
        _ = try await client.complete(job: .ask, system: "s", parts: [.text("hello")], imageTokens: 0)
        _ = try await client.complete(job: .ask, system: "s", user: "hello")
        let a = (transport.bodies[0]["messages"] as? [[String: Any]])?.last?["content"] as? String
        let b = (transport.bodies[1]["messages"] as? [[String: Any]])?.last?["content"] as? String
        #expect(a == "hello" && b == "hello")
    }

    @Test func theGateSeesTheImageEstimate() async throws {
        let transport = PartsTransport()
        let seen = SeenEstimates()
        let gate: ModelGate = { _, _, estimate, _ in seen.add(estimate); return nil }
        let client = ModelClient(apiKey: "k", transport: transport, gate: gate)
        _ = try await client.complete(job: .read, system: "", parts: [.text("")], imageTokens: 0, maxOutputTokens: 10)
        _ = try await client.complete(job: .read, system: "", parts: [.text("")], imageTokens: 2_000, maxOutputTokens: 10)
        let counts = seen.values
        #expect(counts[1] - counts[0] == 2_000)
    }

    @Test func aBadPictureFormatNeverReachesTheTransport() async {
        let transport = PartsTransport()
        let client = ModelClient(apiKey: "k", transport: transport)
        await #expect(throws: ModelError.self) {
            _ = try await client.complete(job: .read, system: "", parts: [.image(png, mime: "image/heic", label: "x")], imageTokens: 0)
        }
        #expect(transport.callCount == 0)
    }

    @Test func transportCallsEqualUsageRowsWithAndWithoutFallback() async throws {
        let transport = PartsTransport()
        transport.failing = "first"
        let rows = Rows()
        var config = ModelConfig.standard
        config.model = "first"
        let client = ModelClient(config: config, apiKey: "k", transport: transport, usageSink: rows.sink, fallbackModel: "second")
        let reply = try await client.complete(job: .ask, system: "", parts: [.text("q")], imageTokens: 0)
        #expect(reply.model == "second")
        #expect(transport.callCount == 2)
        #expect(rows.all.count == 2)
        #expect(rows.all.map(\.outcome) == [.failed, .completed])
        var streamed = ""
        for try await event in client.completeStreaming(job: .ask, system: "", parts: [.text("q")], imageTokens: 0) {
            if case .completed(let reply) = event { streamed = reply.text }
        }
        #expect(streamed == "hi")
        #expect(transport.callCount == 4)
        #expect(rows.all.count == 4)
    }

    @Test func noFallbackWhenTheKeyIsWrongOrNoneIsSet() async {
        let transport = PartsTransport()
        let rows = Rows()
        let none = ModelClient(apiKey: nil, transport: transport, usageSink: rows.sink, fallbackModel: "second")
        await #expect(throws: ModelError.missingKey) { _ = try await none.complete(job: .ask, system: "", user: "q") }
        transport.failing = ModelConfig.defaultModel
        let single = ModelClient(apiKey: "k", transport: transport, usageSink: rows.sink)
        await #expect(throws: ModelError.self) { _ = try await single.complete(job: .ask, system: "", user: "q") }
        #expect(transport.callCount == 1)
    }

    @Test func reasoningEffortIsSentOnlyWhenSet() async throws {
        let transport = PartsTransport()
        var config = ModelConfig.standard
        _ = try await ModelClient(config: config, apiKey: "k", transport: transport).complete(job: .ask, system: "", user: "q")
        config.reasoningEffort = "medium"
        _ = try await ModelClient(config: config, apiKey: "k", transport: transport).complete(job: .ask, system: "", user: "q")
        #expect(transport.bodies[0]["reasoning_effort"] == nil)
        #expect(transport.bodies[1]["reasoning_effort"] as? String == "medium")
    }

    @Test func everyJobHasAWayToBeCountedAndNamed() {
        for job in [ModelJob.stretch, .lens, .drop, .offer, .goBig, .onCall, .style] {
            #expect(ModelJob(rawValue: job.rawValue) == job)
        }
    }
}

private final class SeenEstimates: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int] = []
    func add(_ value: Int) { lock.withLock { storage.append(value) } }
    var values: [Int] { lock.withLock { storage } }
}
