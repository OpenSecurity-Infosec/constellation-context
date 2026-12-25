@testable import ContextAI
import Foundation
import Testing

// MARK: - Fakes

final class RecordedUse: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UsageRecord] = []

    var sink: UsageSink {
        { [self] record in
            lock.lock()
            storage.append(record)
            lock.unlock()
        }
    }

    var records: [UsageRecord] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class CountingTransport: ModelTransport, @unchecked Sendable {
    var status = 200
    var payload = #"{"choices":[{"message":{"content":"ok"}}]}"#
    var failure: Error?
    var delay: Duration?

    private let lock = NSLock()
    private var callsStorage = 0
    private var bodyStorage: [String: Any]?

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return callsStorage
    }

    var lastBody: [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return bodyStorage ?? [:]
    }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        lock.withLock {
            callsStorage += 1
            bodyStorage = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        }
        if let delay { try await Task.sleep(for: delay) }
        if let failure { throw failure }
        return (status, Data(payload.utf8))
    }
}

/// Plays back byte chunks. With `hangsAfterChunks` the stream stays
/// open until cancelled.
final class ChunkTransport: ModelTransport, @unchecked Sendable {
    var chunks: [Data] = []
    var streamFailure: Error?
    var hangsAfterChunks = false

    private let lock = NSLock()
    private var streamCallsStorage = 0
    private var bodyStorage: [String: Any]?
    private var cancelledStorage = false

    var streamCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return streamCallsStorage
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledStorage
    }

    var lastBody: [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return bodyStorage ?? [:]
    }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        (200, Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8))
    }

    func stream(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) -> AsyncThrowingStream<Data, Error> {
        lock.lock()
        streamCallsStorage += 1
        bodyStorage = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        lock.unlock()
        let chunks = self.chunks
        let failure = streamFailure
        let hangs = hangsAfterChunks
        return AsyncThrowingStream { continuation in
            let task = Task {
                for chunk in chunks {
                    if Task.isCancelled { return }
                    continuation.yield(chunk)
                }
                if hangs {
                    try? await Task.sleep(for: .seconds(60))
                    continuation.finish()
                    return
                }
                if let failure {
                    continuation.finish(throwing: failure)
                } else {
                    continuation.finish()
                }
            }
            continuation.onTermination = { [self] _ in
                lock.lock()
                cancelledStorage = true
                lock.unlock()
                task.cancel()
            }
        }
    }
}

func eventually(timeout: Duration = .seconds(5), _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

// MARK: - Non-streaming usage

@Suite struct UsageParsingTests {
    @Test func reportedUsageIsCarriedIntoTheReply() async throws {
        let fake = CountingTransport()
        fake.payload = #"{"model":"srv-1","choices":[{"message":{"content":"hi"}}],"usage":{"prompt_tokens":120,"completion_tokens":45,"prompt_tokens_details":{"cached_tokens":30},"completion_tokens_details":{"reasoning_tokens":12},"cost":0.0025}}"#
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        let reply = try await client.complete(job: .ask, system: "", user: "")
        #expect(reply.text == "hi")
        #expect(reply.model == "srv-1")
        #expect(reply.use == TokenUse(input: 120, cached: 30, output: 45, thinking: 12, costMicros: 2500))
        #expect(use.records == [UsageRecord(job: .ask, model: "srv-1", use: reply.use, outcome: .completed)])
    }

    @Test func missingUsageIsEstimatedNeverZero() async throws {
        let fake = CountingTransport()
        fake.payload = #"{"choices":[{"message":{"content":"12345678"}}]}"#
        let client = ModelClient(apiKey: "k", transport: fake)
        let reply = try await client.complete(job: .ask, system: "abcd", user: "efgh")
        #expect(reply.use.estimated)
        #expect(reply.use.input == 2)   // 8 prompt characters
        #expect(reply.use.output == 2)  // 8 reply characters
        #expect(reply.use.costMicros == nil)
    }

    @Test func emptyEverythingStillReportsOneToken() async throws {
        let fake = CountingTransport()
        fake.payload = #"{"choices":[{"message":{"content":""}}]}"#
        let client = ModelClient(apiKey: "k", transport: fake)
        let reply = try await client.complete(job: .ask, system: "", user: "")
        #expect(reply.use.total >= 1)
        #expect(reply.use.estimated)
    }

    @Test func badUsageNumbersAreIgnoredNotTrusted() async throws {
        for payload in [
            #"{"choices":[{"message":{"content":"ok"}}],"usage":{"prompt_tokens":-5,"completion_tokens":"many","cost":-1.5}}"#,
            #"{"choices":[{"message":{"content":"ok"}}],"usage":{"prompt_tokens":1e30,"completion_tokens":1e30,"cost":1e999}}"#,
            #"{"choices":[{"message":{"content":"ok"}}],"usage":{"prompt_tokens":true,"completion_tokens":7,"cost":"0.01"}}"#,
            #"{"choices":[{"message":{"content":"ok"}}],"usage":{"prompt_tokens":10}}"#,
        ] {
            let fake = CountingTransport()
            fake.payload = payload
            let client = ModelClient(apiKey: "k", transport: fake)
            let reply = try await client.complete(job: .ask, system: "some prompt text", user: "")
            #expect(reply.use.estimated, "payload: \(payload)")
            #expect(reply.use.total > 0)
            #expect(reply.use.costMicros == nil)
        }
    }

    @Test func absentPriceIsNilNeverZero() async throws {
        let fake = CountingTransport()
        fake.payload = #"{"choices":[{"message":{"content":"ok"}}],"usage":{"prompt_tokens":3,"completion_tokens":1}}"#
        let reply = try await ModelClient(apiKey: "k", transport: fake).complete(job: .ask, system: "", user: "")
        #expect(reply.use.costMicros == nil)
        #expect(!reply.use.estimated)
    }

    @Test func outputCapUsesTheConfiguredField() async throws {
        // Default field, explicit cap.
        let fake = CountingTransport()
        _ = try await ModelClient(apiKey: "k", transport: fake)
            .complete(job: .ask, system: "", user: "", maxOutputTokens: 77)
        #expect(fake.lastBody["max_completion_tokens"] as? Int == 77)
        #expect(fake.lastBody["max_tokens"] == nil)

        // Older-model spelling, config-level cap.
        let oldFake = CountingTransport()
        var config = ModelConfig.standard
        config.outputCapField = .maxTokens
        config.maxOutputTokens = 55
        _ = try await ModelClient(config: config, apiKey: "k", transport: oldFake)
            .complete(job: .ask, system: "", user: "")
        #expect(oldFake.lastBody["max_tokens"] as? Int == 55)
        #expect(oldFake.lastBody["max_completion_tokens"] == nil)

        // No cap anywhere: neither field is sent.
        let plainFake = CountingTransport()
        _ = try await ModelClient(apiKey: "k", transport: plainFake).complete(job: .ask, system: "", user: "")
        #expect(plainFake.lastBody["max_completion_tokens"] == nil)
        #expect(plainFake.lastBody["max_tokens"] == nil)
    }

    @Test func apiKeyNeverAppearsInErrors() async {
        let fake = CountingTransport()
        fake.status = 401
        let client = ModelClient(apiKey: "TOPSECRETKEY123", transport: fake)
        await #expect(throws: ModelError.unauthorized) { try await client.complete(job: .ask, system: "", user: "") }
        do {
            _ = try await client.complete(job: .ask, system: "", user: "")
            Issue.record("expected a throw")
        } catch let error as ModelError {
            #expect(!error.message.contains("TOPSECRETKEY123"))
        } catch {
            Issue.record("unexpected error type")
        }
    }
}

// MARK: - Sink and gate counts

@Suite struct SinkGateTests {
    @Test func successReportsExactlyOnce() async throws {
        let fake = CountingTransport()
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        _ = try await client.complete(job: .summarize, system: "s", user: "u")
        #expect(fake.calls == 1)
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .completed)
        #expect(use.records.first?.job == .summarize)
        #expect((use.records.first?.use.total ?? 0) > 0)
    }

    @Test func failureReportsExactlyOnce() async {
        let fake = CountingTransport()
        fake.status = 502
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        await #expect(throws: ModelError.self) { try await client.complete(job: .ask, system: "", user: "") }
        #expect(fake.calls == 1)
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .failed)
    }

    @Test func transportThrowingReportsFailed() async {
        let fake = CountingTransport()
        fake.failure = ModelError.unavailable("down")
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        await #expect(throws: ModelError.unavailable("down")) { try await client.complete(job: .ask, system: "", user: "") }
        #expect(fake.calls == 1)
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .failed)
    }

    @Test func missingKeyReachesNeitherTransportNorSink() async {
        let fake = CountingTransport()
        let use = RecordedUse()
        let gateCalls = Counter()
        let client = ModelClient(apiKey: nil, transport: fake, usageSink: use.sink, gate: { _, _, _ in gateCalls.bump() })
        await #expect(throws: ModelError.missingKey) { try await client.complete(job: .ask, system: "", user: "") }
        #expect(fake.calls == 0)
        #expect(use.records.isEmpty)
        #expect(gateCalls.value == 0)
    }

    @Test func gateRefusalReachesNeitherTransportNorSink() async {
        let fake = CountingTransport()
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink, gate: { _, _, _ in
            throw ModelError.gateRefused("daily limit reached")
        })
        await #expect(throws: ModelError.gateRefused("daily limit reached")) {
            try await client.complete(job: .livingNote, system: "", user: "")
        }
        #expect(fake.calls == 0)
        #expect(use.records.isEmpty)
    }

    @Test func gateReceivesJobModelAndEstimate() async throws {
        let fake = CountingTransport()
        let seen = SeenGate()
        let client = ModelClient(apiKey: "k", transport: fake, gate: { job, model, estimate in
            seen.record(job: job, model: model, estimate: estimate)
        })
        _ = try await client.complete(job: .ask, system: "abcd", user: "efgh", maxOutputTokens: 10)
        #expect(seen.job == .ask)
        #expect(seen.model == ModelConfig.defaultModel)
        #expect(seen.estimate == 12)  // 8 prompt chars / 4, plus the 10-token cap
    }

    @Test func cancelledCallReportsCancelledEstimate() async throws {
        let fake = CountingTransport()
        fake.delay = .seconds(60)
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        let task = Task {
            try await client.complete(job: .suggest, system: "prompt text here", user: "")
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fake.calls == 1)
        #expect(await eventually { use.records.count == 1 })
        #expect(use.records.first?.outcome == .cancelled)
        #expect(use.records.first?.use.estimated == true)
        #expect((use.records.first?.use.total ?? 0) > 0)
    }

    @Test func deadlineThrowsTimedOutAndReportsFailed() async {
        let fake = CountingTransport()
        fake.delay = .seconds(60)
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        await #expect(throws: ModelError.timedOut) {
            try await client.complete(job: .ask, system: "prompt", user: "", timeout: 0.05)
        }
        #expect(fake.calls == 1)
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .failed)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return storage }
    func bump() { lock.lock(); storage += 1; lock.unlock() }
}

final class SeenGate: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var job: ModelJob?
    private(set) var model = ""
    private(set) var estimate = -1

    func record(job: ModelJob, model: String, estimate: Int) {
        lock.lock()
        self.job = job
        self.model = model
        self.estimate = estimate
        lock.unlock()
    }
}

// MARK: - Streaming

@Suite struct StreamingTests {
    func collect(_ stream: AsyncThrowingStream<ModelStreamEvent, Error>) async throws -> (deltas: [String], final: ModelReply?) {
        var deltas: [String] = []
        var final: ModelReply?
        for try await event in stream {
            switch event {
            case .delta(let text): deltas.append(text)
            case .completed(let reply): final = reply
            }
        }
        return (deltas, final)
    }

    @Test func deltasUsageChunkAndDoneAcrossSplitChunks() async throws {
        // "café" with the é (2 bytes, 0xC3 0xA9) split across chunks,
        // CRLF line endings, a comment line, and a null-usage chunk.
        let firstLine = "data: {\"model\":\"m1\",\"choices\":[{\"delta\":{\"content\":\"caf"
        var chunk1 = Data(firstLine.utf8)
        chunk1.append(0xC3)  // first byte of é only
        var chunk2 = Data()
        chunk2.append(0xA9)  // second byte of é
        chunk2.append(contentsOf: Data("\"}}]}\r\n".utf8))
        chunk2.append(contentsOf: Data(": keep-alive comment\r\n\r\n".utf8))
        chunk2.append(contentsOf: Data("data: {\"model\":\"m1\",\"choices\":[{\"delta\":{\"content\":null}}],\"usage\":null}\r\n".utf8))
        let chunk3 = Data("data: {\"model\":\"m1\",\"choices\":[{\"delta\":{\"content\":\" ok\"}}]}\r\ndata: {\"model\":\"m1\",\"choices\":[],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5,\"prompt_tokens_details\":{\"cached_tokens\":3},\"completion_tokens_details\":{\"reasoning_tokens\":2},\"cost\":0.0015}}\r\ndata: [DONE]\r\n".utf8)

        let fake = ChunkTransport()
        fake.chunks = [chunk1, chunk2, chunk3]
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        let (deltas, final) = try await collect(client.completeStreaming(job: .suggest, system: "s", user: "u"))
        #expect(deltas.joined() == "café ok")
        #expect(final?.text == "café ok")
        #expect(final?.model == "m1")
        #expect(final?.use == TokenUse(input: 10, cached: 3, output: 5, thinking: 2, costMicros: 1500))
        #expect(fake.streamCalls == 1)
        #expect(fake.lastBody["stream"] as? Bool == true)
        #expect((fake.lastBody["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .completed)
        #expect(use.records.first?.use == final?.use)
    }

    @Test func streamEndingWithDoneButNoUsageIsEstimated() async throws {
        let fake = ChunkTransport()
        fake.chunks = [Data("data: {\"choices\":[{\"delta\":{\"content\":\"12345678\"}}]}\n\ndata: [DONE]\n".utf8)]
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        let (_, final) = try await collect(client.stream(job: .suggest, system: "abcd", user: ""))
        #expect(final?.use.estimated == true)
        #expect(final?.use.input == 1)
        #expect(final?.use.output == 2)
        #expect(final?.use.costMicros == nil)
        #expect(use.records.first?.outcome == .completed)
    }

    @Test func streamThatEndsWithoutDoneFails() async {
        let fake = ChunkTransport()
        fake.chunks = [Data("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n".utf8)]
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        var deltas: [String] = []
        await #expect(throws: ModelError.badResponse("The model's reply ended before it was complete.")) {
            for try await event in client.completeStreaming(job: .suggest, system: "", user: "") {
                if case .delta(let text) = event { deltas.append(text) }
            }
        }
        #expect(deltas == ["partial"])
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .failed)
        #expect(use.records.first?.use.output == 2)  // "partial" is 7 chars
        #expect(use.records.first?.use.estimated == true)
    }

    @Test func errorObjectInsideStreamFailsWithoutLeakingIt() async {
        let fake = ChunkTransport()
        fake.chunks = [
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"so far\"}}]}\n".utf8),
            Data("data: {\"error\":{\"message\":\"boom TOPSECRETKEY123\",\"code\":\"x\"}}\n".utf8),
        ]
        let use = RecordedUse()
        let client = ModelClient(apiKey: "TOPSECRETKEY123", transport: fake, usageSink: use.sink)
        do {
            _ = try await collect(client.completeStreaming(job: .suggest, system: "", user: ""))
            Issue.record("expected a throw")
        } catch let error as ModelError {
            #expect(!error.message.contains("TOPSECRETKEY123"))
            #expect(!error.message.contains("boom"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
        #expect(fake.streamCalls == 1)
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .failed)
    }

    @Test func finalLineWithoutNewlineIsFlushed() async throws {
        let fake = ChunkTransport()
        fake.chunks = [
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"end\"}}]}\n".utf8),
            Data("data: [DONE]".utf8),  // no trailing newline
        ]
        let client = ModelClient(apiKey: "k", transport: fake)
        let (deltas, final) = try await collect(client.completeStreaming(job: .suggest, system: "", user: ""))
        #expect(deltas == ["end"])
        #expect(final?.text == "end")
    }

    @Test func cancellingTheConsumerCancelsTheRequest() async throws {
        let fake = ChunkTransport()
        fake.chunks = [Data("data: {\"choices\":[{\"delta\":{\"content\":\"first\"}}]}\n".utf8)]
        fake.hangsAfterChunks = true
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        let collected = CollectedDeltas()
        let consumer = Task {
            do {
                for try await event in client.completeStreaming(job: .suggest, system: "prompt text", user: "") {
                    if case .delta(let text) = event { collected.append(text) }
                }
            } catch {
                collected.finish(with: error)
            }
        }
        #expect(await eventually { collected.count == 1 })
        consumer.cancel()
        _ = await consumer.value
        #expect(await eventually { use.records.count == 1 })
        #expect(use.records.first?.outcome == .cancelled)
        #expect(use.records.first?.use.estimated == true)
        #expect((use.records.first?.use.output ?? 0) > 0)  // "first" estimate
        #expect(fake.streamCalls == 1)
    }

    @Test func breakingOutOfTheLoopAlsoReportsCancelledOnce() async throws {
        let fake = ChunkTransport()
        fake.chunks = [Data("data: {\"choices\":[{\"delta\":{\"content\":\"first\"}}]}\ndata: {\"choices\":[{\"delta\":{\"content\":\"second\"}}]}\n".utf8)]
        fake.hangsAfterChunks = true
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        for try await event in client.completeStreaming(job: .suggest, system: "", user: "") {
            if case .delta = event { break }
        }
        #expect(await eventually { use.records.count == 1 })
        #expect(use.records.first?.outcome == .cancelled)
    }

    @Test func gateRefusedStreamingReachesNeither() async {
        let fake = ChunkTransport()
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink, gate: { _, _, _ in
            throw ModelError.gateRefused("paused")
        })
        await #expect(throws: ModelError.gateRefused("paused")) {
            _ = try await collect(client.completeStreaming(job: .livingNote, system: "", user: ""))
        }
        #expect(fake.streamCalls == 0)
        #expect(use.records.isEmpty)
    }

    @Test func postOnlyTransportStreamsThroughTheFallback() async throws {
        let fake = FakeModel()
        let use = RecordedUse()
        let client = ModelClient(apiKey: "k", transport: fake, usageSink: use.sink)
        let (deltas, final) = try await collect(client.completeStreaming(job: .ask, system: "", user: ""))
        #expect(deltas == ["ok"])
        #expect(final?.text == "ok")
        #expect(final?.use.estimated == true)
        #expect(fake.postCalls == 1)
        #expect(use.records.count == 1)
        #expect(use.records.first?.outcome == .completed)
    }

    @Test func parserBuffersSplitLinesAndFlushesTheLastOne() {
        var parser = ServerSentEventParser()
        #expect(parser.feed(Data("data: {\"choices\":".utf8)).isEmpty)
        #expect(parser.feed(Data("[{\"delta\":{\"content\":\"x\"}}]}\n".utf8)) == [.delta("x")])
        #expect(parser.feed(Data("data: {\"choices\":[],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":2}}".utf8)).isEmpty)
        #expect(parser.finish() == [.usage(TokenUse(input: 1, output: 2))])
    }
}

final class CollectedDeltas: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var count: Int { lock.lock(); defer { lock.unlock() }; return storage.count }
    func append(_ text: String) { lock.lock(); storage.append(text); lock.unlock() }
    func finish(with error: Error) {}
}

// MARK: - AIActions jobs

@Suite struct AIActionJobTests {
    @Test func eachActionRunsAsItsJob() async throws {
        let cases: [(AIAction, ModelJob)] = [
            (.summarize, .summarize),
            (.tidy, .fillIn),
            (.extract(project: "P"), .read),
            (.compact, .livingNote),
        ]
        for (action, job) in cases {
            let fake = FakeModel()
            fake.reply = "changed text"
            let use = RecordedUse()
            let ai = AIActions(client: ModelClient(apiKey: "k", transport: fake, usageSink: use.sink))
            _ = try await ai.propose(action, note: "note", projectContext: "ctx")
            #expect(use.records.count == 1)
            #expect(use.records.first?.job == job)
        }
    }
}
