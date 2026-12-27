import Foundation

/// Which JSON field carries the output cap for a model. The CXN
/// router forwards one spelling per model and rejects requests that
/// send both: catalog models advertise `max_completion_tokens`, older
/// ones take `max_tokens`. The default is the newer spelling.
public enum OutputCapField: String, Equatable, Sendable {
    case maxCompletionTokens = "max_completion_tokens"
    case maxTokens = "max_tokens"
}

/// Where AI requests go. Default: the CXN router's OpenAI-compatible
/// endpoint with `gpt-6.1-terra`, as in the local opencode config.
public struct ModelConfig: Equatable, Sendable {
    public var baseURL: URL
    public var model: String
    public var outputCapField: OutputCapField
    /// Output cap used when a call does not name one. Nil means no cap
    /// is sent, matching the pre-meter behaviour of whole-note actions.
    public var maxOutputTokens: Int?
    /// How hard the model thinks: sent as `reasoning_effort` (`low`,
    /// `medium`, `high`). Nil sends nothing, which is also what
    /// "instant" means.
    public var reasoningEffort: String?

    public init(
        baseURL: URL, model: String,
        outputCapField: OutputCapField = .maxCompletionTokens,
        maxOutputTokens: Int? = nil,
        reasoningEffort: String? = nil
    ) {
        self.reasoningEffort = reasoningEffort
        self.baseURL = baseURL
        self.model = model
        self.outputCapField = outputCapField
        self.maxOutputTokens = maxOutputTokens
    }

    public static let defaultBaseURL = "https://infer.cxn.sh/v1"
    public static let defaultModel = "gpt-6.1-terra"

    public static var standard: ModelConfig {
        ModelConfig(baseURL: URL(string: defaultBaseURL) ?? URL(fileURLWithPath: "/"), model: defaultModel)
    }

    /// Host shown to the user so they know where note text is sent.
    public var hostLabel: String { baseURL.host ?? baseURL.absoluteString }
}

public enum ModelError: Error, Equatable, Sendable {
    case missingKey
    case unauthorized
    case rateLimited
    case timedOut
    /// The gate refused the call before anything was sent.
    case gateRefused(String)
    /// The meter is holding this job back until the given date (the
    /// next local midnight) because today's token limit is reached.
    /// Typed so later cards can show when the job will run again
    /// instead of parsing a sentence.
    case waitsUntil(Date)
    /// Background work is held at the daily limit until tomorrow
    /// while foreground work still runs (`pauseBackground`).
    case backgroundWaitsUntilTomorrow(Date)
    /// A background job over the ask-before limit. Background work
    /// never asks and never waits for tomorrow: it needs the
    /// person's yes first, so it is refused with this answer.
    case tooLargeNeedsApproval(estimate: Int)
    /// Background work is held because the usage counts cannot be
    /// read yet (the usage file is locked, missing, read-only or
    /// damaged, and the store worker is retrying). Foreground work
    /// still runs and counts in memory; this is its own reason,
    /// neither the daily limit nor tomorrow.
    case usageStoreUnavailable
    /// The host could not be reached before anything was sent: no
    /// model call ran, so the recorded use is zero.
    case unreachable(host: String)
    /// The endpoint answered with a non-success status. Whether the
    /// call counted as run depends on the status (see
    /// `didNotRunStatuses`), never on message text.
    case answered(status: Int)
    case unavailable(String)
    case badResponse(String)

    /// Whether a second model may be tried after this failure: the
    /// endpoint could not answer, as opposed to refusing the person
    /// (key, meter, limits) or the person cancelling.
    public var allowsFallback: Bool {
        switch self {
        case .rateLimited, .timedOut, .unreachable, .answered, .unavailable, .badResponse: true
        case .missingKey, .unauthorized, .gateRefused, .waitsUntil, .backgroundWaitsUntilTomorrow,
             .tooLargeNeedsApproval, .usageStoreUnavailable: false
        }
    }

    public var message: String {
        switch self {
        case .missingKey: "Add an API key in Settings → AI."
        case .unauthorized: "The model endpoint rejected the API key. Check Settings → AI."
        case .rateLimited: "The model endpoint is busy. Try again in a moment."
        case .timedOut: "The model request timed out. Try again in a moment."
        case .gateRefused(let why): why
        case .waitsUntil(let date):
            "Waiting until \(date.formatted(date: .abbreviated, time: .shortened)): today's token limit is reached."
        case .backgroundWaitsUntilTomorrow:
            "Today's token limit is reached. Background work waits until tomorrow. Work you start yourself still runs."
        case .tooLargeNeedsApproval:
            "This job is larger than your limit for one run, so it didn't start."
        case .usageStoreUnavailable:
            "Context can't read its usage counts yet, so background work is waiting. Work you start yourself still runs."
        case .unreachable(let host):
            "Couldn't reach \(host.isEmpty ? "the model endpoint" : host). Check your connection."
        case .answered(let status):
            "The model endpoint answered \(status). Try again or check Settings → AI."
        case .unavailable(let why), .badResponse(let why): why
        }
    }
}

extension ModelError {
    /// Statuses where the server clearly did not run the call, so it
    /// must not eat the daily limit: the recorded use is zero tokens.
    static let didNotRunStatuses: Set<Int> = [400, 401, 403, 404, 413, 422, 429]

    /// The error for a non-success HTTP status, or nil for 2xx.
    /// Messages name the status only -- never a key or a reply body.
    static func forStatus(_ status: Int) -> ModelError? {
        switch status {
        case 200..<300: nil
        case 401, 403: .unauthorized
        case 429: .rateLimited
        default: .answered(status: status)
        }
    }

    /// URLError codes that fail before a request can have been sent:
    /// the name did not resolve, the connection was refused, DNS
    /// failed, or the device is not online. A connection lost later
    /// (`.networkConnectionLost`) is deliberately absent: by then the
    /// server may have run the call and charged for it, so it keeps
    /// its estimated use. Timeouts are absent for the same reason.
    static let failedBeforeSendingCodes: Set<URLError.Code> = [
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet,
    ]

    /// Whether this error means the server clearly did not run the
    /// call: a rejecting status, or the host could not be reached
    /// before anything was sent. Timeouts, 5xx, a connection lost
    /// midway and broken replies keep their estimated use.
    var serverDidNotRun: Bool {
        switch self {
        case .unauthorized, .rateLimited, .unreachable:
            return true
        case .answered(let status):
            return Self.didNotRunStatuses.contains(status)
        default:
            return false
        }
    }

    /// The use to record for a failure: zero when the server clearly
    /// did not run the call, otherwise the caller's estimate (or a
    /// usage object already seen).
    static func use(forFailure error: Error, fallback: TokenUse) -> TokenUse {
        if let modelError = error as? ModelError, modelError.serverDidNotRun {
            return .notRun
        }
        if let urlError = error as? URLError, urlError.code != .cancelled {
            // A transport that surfaces URLError directly still
            // classifies by code: only failures before the request
            // was sent count as not run.
            return Self.failedBeforeSendingCodes.contains(urlError.code) ? .notRun : fallback
        }
        return fallback
    }
}

public protocol ModelTransport: Sendable {
    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data)

    /// Streaming counterpart of `post`: yields raw chunks as they
    /// arrive. The timeout bounds the whole request. The default
    /// implementation previews transports that only implement `post`
    /// by wrapping their single reply as one SSE event plus `[DONE]`,
    /// so existing fakes keep working unchanged.
    func stream(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) -> AsyncThrowingStream<Data, Error>

    /// `post` with a request timeout. The default ignores the timeout
    /// (the client still enforces a wall-clock deadline itself); the
    /// URLSession transport overrides it.
    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (status: Int, data: Data)
}

extension ModelTransport {
    public func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (status: Int, data: Data) {
        try await post(url, headers: headers, body: body)
    }

    public func stream(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (status, data) = try await post(url, headers: headers, body: body)
                    if let error = ModelError.forStatus(status) {
                        continuation.finish(throwing: error)
                        return
                    }
                    let json = String(decoding: data, as: UTF8.self)
                    continuation.yield(Data("data: \(json)\n\ndata: [DONE]\n\n".utf8))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public struct URLSessionModelTransport: ModelTransport {
    public init() {}

    public func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        try await post(url, headers: headers, body: body, timeout: 120)
    }

    public func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> (status: Int, data: Data) {
        var request = Self.makeRequest(url: url, headers: headers, body: body, timeout: timeout)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw ModelError.timedOut
        } catch let error as URLError where ModelError.failedBeforeSendingCodes.contains(error.code) {
            throw ModelError.unreachable(host: url.host ?? "the model endpoint")
        } catch {
            // Anything else (a connection lost after the request was
            // sent, a broken reply) may have cost tokens, so it is a
            // plain unavailable failure with the same sentence -- never
            // "not run".
            throw ModelError.unavailable("Couldn't reach \(url.host ?? "the model endpoint"). Check your connection.")
        }
    }

    public func stream(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let request = Self.makeRequest(url: url, headers: headers, body: body, timeout: timeout)
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if let error = ModelError.forStatus(status) {
                        // Drain the error body so the connection can be
                        // reused; its contents never reach an error.
                        for try await _ in bytes {}
                        continuation.finish(throwing: error)
                        return
                    }
                    var buffer = Data()
                    buffer.reserveCapacity(8192)
                    for try await byte in bytes {
                        buffer.append(byte)
                        if byte == 0x0A || buffer.count >= 8192 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .timedOut {
                    continuation.finish(throwing: ModelError.timedOut)
                } catch let error as URLError where ModelError.failedBeforeSendingCodes.contains(error.code) {
                    continuation.finish(throwing: ModelError.unreachable(host: url.host ?? "the model endpoint"))
                } catch {
                    // Lost midway or otherwise after sending: may have
                    // cost tokens, so not "not run" (see `post`).
                    continuation.finish(throwing: ModelError.unavailable("Couldn't reach \(url.host ?? "the model endpoint"). Check your connection."))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func makeRequest(url: URL, headers: [String: String], body: Data, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout > 0 ? timeout : 120)
        request.httpMethod = "POST"
        request.httpBody = body
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        return request
    }
}

/// Minimal OpenAI-compatible chat completion client. Every call names
/// its `ModelJob`; there is no default, so the compiler finds every
/// caller. Every reply carries a `TokenUse`, and `usageSink` is
/// called exactly once per request that reached the transport.
public struct ModelClient: Sendable {
    public var config: ModelConfig
    public var apiKey: String?
    public var transport: any ModelTransport
    public var usageSink: UsageSink?
    public var gate: ModelGate?
    /// Tried once, with the same request, when the first model cannot
    /// answer (see `ModelError.allowsFallback`). Each attempt is its
    /// own call: its own gate pass and its own usage row.
    public var fallbackModel: String?

    public init(
        config: ModelConfig = .standard, apiKey: String?,
        transport: any ModelTransport = URLSessionModelTransport(),
        usageSink: UsageSink? = nil, gate: ModelGate? = nil,
        fallbackModel: String? = nil
    ) {
        self.fallbackModel = fallbackModel
        self.config = config
        self.apiKey = apiKey
        self.transport = transport
        self.usageSink = usageSink
        self.gate = gate
    }

    /// One non-streaming completion. `maxOutputTokens` overrides the
    /// config cap for this call; a nil value uses the config cap, and
    /// no cap is sent when both are nil. A non-positive cap is treated
    /// as no cap. `timeout` is a wall-clock deadline in seconds; 0 or
    /// negative means no client deadline (the transport default
    /// applies).
    public func complete(
        job: ModelJob, system: String, user: String,
        maxOutputTokens: Int? = nil, timeout: TimeInterval = 120, noteID: UUID? = nil
    ) async throws -> ModelReply {
        try await complete(
            job: job, system: system, parts: [.text(user)], imageTokens: 0,
            maxOutputTokens: maxOutputTokens, timeout: timeout, noteID: noteID)
    }

    /// Like `complete(job:system:user:...)`, with words and pictures.
    /// `imageTokens` is the caller's estimate for all the pictures
    /// together (`PictureSize.tokens` summed); ContextAI does not
    /// compute it. A call with only one text part sends the same body
    /// as the plain call.
    public func complete(
        job: ModelJob, system: String, parts: [ModelPart], imageTokens: Int,
        maxOutputTokens: Int? = nil, timeout: TimeInterval = 120, noteID: UUID? = nil
    ) async throws -> ModelReply {
        do {
            return try await completeOnce(
                job: job, system: system, parts: parts, imageTokens: imageTokens,
                maxOutputTokens: maxOutputTokens, timeout: timeout, noteID: noteID)
        } catch let error as ModelError where error.allowsFallback {
            guard let backup = fallbackClient() else { throw error }
            return try await backup.completeOnce(
                job: job, system: system, parts: parts, imageTokens: imageTokens,
                maxOutputTokens: maxOutputTokens, timeout: timeout, noteID: noteID)
        }
    }

    /// This client pointed at its fallback model, or nil when there is
    /// none (or it is the model already in use).
    private func fallbackClient() -> ModelClient? {
        guard let name = fallbackModel, !name.isEmpty, name != config.model else { return nil }
        var copy = self
        copy.config.model = name
        copy.fallbackModel = nil
        return copy
    }

    private func completeOnce(
        job: ModelJob, system: String, parts: [ModelPart], imageTokens: Int,
        maxOutputTokens: Int?, timeout: TimeInterval, noteID: UUID?
    ) async throws -> ModelReply {
        let user = ModelPart.text(of: parts)
        guard let apiKey, !apiKey.isEmpty else { throw ModelError.missingKey }
        let callID = UUID()
        let estimate = Self.estimatedTokens(system: system, user: user, cap: effectiveCap(maxOutputTokens), imageTokens: imageTokens)
        // What a timeout or cancellation stores: the full reserved
        // estimate, estimated -- never a prompt-only count with 0
        // output, which repeated timeouts would slip past limits.
        let reservedUse = TokenUse.estimatedReserved(promptText: system + user, estimate: estimate)
        let gateRelease = GateRelease()
        // Released exactly once whatever happens next; the defer runs
        // after any sink report inside this function.
        defer { gateRelease.call() }
        if let gate {
            gateRelease.install(try await gate(job, config.model, estimate, callID))
        }
        try Task.checkCancellation()
        let spent = OnceFlag()
        func report(_ outcome: ModelOutcome, _ use: TokenUse, model: String? = nil) {
            guard spent.claim() else { return }
            usageSink?(UsageRecord(job: job, model: model ?? config.model, use: use, outcome: outcome, callID: callID, noteID: noteID))
        }
        let body: Data
        do {
            body = try makeBody(system: system, parts: parts, stream: false, cap: effectiveCap(maxOutputTokens))
        } catch {
            // A body that cannot be built never reached the transport.
            throw ModelError.badResponse("The request couldn't be prepared.")
        }
        let url = config.baseURL.appendingPathComponent("chat/completions")
        let headers = ["Authorization": "Bearer \(apiKey)", "Content-Type": "application/json"]
        var httpStatus: Int?
        var responseData: Data?
        do {
            let (status, data) = try await withDeadline(timeout) {
                try await transport.post(url, headers: headers, body: body, timeout: timeout)
            }
            httpStatus = status
            responseData = data
            if let error = ModelError.forStatus(status) { throw error }
            let reply = try Self.reply(from: data, fallbackModel: config.model, system: system, user: user, callID: callID, noteID: noteID)
            report(.completed, reply.use, model: reply.model)
            return reply
        } catch is CancellationError {
            report(.cancelled, reservedUse)
            throw CancellationError()
        } catch is DeadlineExceeded {
            report(.failed, reservedUse)
            throw ModelError.timedOut
        } catch {
            let fallback = reservedUse
            var failureUse: TokenUse
            if let httpStatus, ModelError.didNotRunStatuses.contains(httpStatus) {
                failureUse = .notRun
            } else if let httpStatus, (200..<300).contains(httpStatus),
                      case .badResponse = error as? ModelError,
                      let data = responseData, let usageUse = Self.usage(from: data) {
                // A 200 whose reply cannot be read still carries
                // its usage object when the server sent one.
                failureUse = usageUse
            } else {
                failureUse = ModelError.use(forFailure: error, fallback: fallback)
            }
            report(.failed, failureUse)
            throw error
        }
    }

    /// Streaming completion: yields `.delta` text events, then one
    /// `.completed` reply with the final usage. Sending
    /// `"stream_options": {"include_usage": true}` makes the endpoint
    /// put counts in a last chunk whose `choices` list is empty.
    /// Cancelling the consuming task (or breaking out of the loop)
    /// cancels the request; a reply cut short that way is reported to
    /// the sink as cancelled with an estimated use. Production starts
    /// when the stream is created. The gate runs before the transport;
    /// a refusal throws from the stream and reaches neither transport
    /// nor sink. A stream that ends cleanly after a non-null
    /// `finish_reason` chunk, with no `[DONE]`, is also complete.
    public func completeStreaming(
        job: ModelJob, system: String, user: String,
        maxOutputTokens: Int? = nil, timeout: TimeInterval = 120, noteID: UUID? = nil
    ) -> AsyncThrowingStream<ModelStreamEvent, Error> {
        completeStreaming(
            job: job, system: system, parts: [.text(user)], imageTokens: 0,
            maxOutputTokens: maxOutputTokens, timeout: timeout, noteID: noteID)
    }

    /// Streaming twin of `complete(job:system:parts:...)`. The fallback
    /// model is tried only when the first one failed before any text
    /// reached the caller.
    public func completeStreaming(
        job: ModelJob, system: String, parts: [ModelPart], imageTokens: Int,
        maxOutputTokens: Int? = nil, timeout: TimeInterval = 120, noteID: UUID? = nil
    ) -> AsyncThrowingStream<ModelStreamEvent, Error> {
        let primary = streamOnce(
            job: job, system: system, parts: parts, imageTokens: imageTokens,
            maxOutputTokens: maxOutputTokens, timeout: timeout, noteID: noteID)
        guard let backup = fallbackClient() else { return primary }
        return AsyncThrowingStream { continuation in
            let task = Task {
                var sawText = false
                do {
                    for try await event in primary {
                        if case .delta = event { sawText = true }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch let error as ModelError where error.allowsFallback && !sawText && !Task.isCancelled {
                    do {
                        for try await event in backup.streamOnce(
                            job: job, system: system, parts: parts, imageTokens: imageTokens,
                            maxOutputTokens: maxOutputTokens, timeout: timeout, noteID: noteID) {
                            continuation.yield(event)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamOnce(
        job: ModelJob, system: String, parts: [ModelPart], imageTokens: Int,
        maxOutputTokens: Int?, timeout: TimeInterval, noteID: UUID?
    ) -> AsyncThrowingStream<ModelStreamEvent, Error> {
        let user = ModelPart.text(of: parts)
        let config = self.config
        let transport = self.transport
        let sink = usageSink
        let gate = self.gate
        let apiKey = self.apiKey
        let cap = effectiveCap(maxOutputTokens)
        let estimate = Self.estimatedTokens(system: system, user: user, cap: cap, imageTokens: imageTokens)
        let spent = OnceFlag()
        // One id per call, minted here so the gate, the sink record and
        // the completed reply all carry the same callID.
        let callID = UUID()
        func report(_ outcome: ModelOutcome, _ use: TokenUse, model: String? = nil) {
            guard spent.claim() else { return }
            sink?(UsageRecord(job: job, model: model ?? config.model, use: use, outcome: outcome, callID: callID, noteID: noteID))
        }
        return AsyncThrowingStream { continuation in
            let taskBox = ProducerTaskBox()
            let timedOut = SharedFlag()
            let producer = Task {
                let watchdog: Task<Void, Never>? = timeout > 0 ? Task {
                    try? await Task.sleep(for: .seconds(min(timeout, 3600)))
                    guard !Task.isCancelled else { return }
                    timedOut.set()
                    taskBox.producer?.cancel()
                } : nil
                defer { watchdog?.cancel() }
                var text = ""
                var use: TokenUse?
                var model = config.model
                var sawDone = false
                var sawFinishReason = false
                var reachedTransport = false
                let gateRelease = GateRelease()
                func fallbackUse(reservedFloor: Bool = false) -> TokenUse {
                    if let use, use.total > 0 {
                        guard reservedFloor else { return use }
                        let reserved = TokenUse.estimatedReserved(promptText: system + user, estimate: estimate)
                        return use.total >= reserved.total ? use : reserved
                    }
                    if !text.isEmpty {
                        let textEstimate = TokenUse.estimated(inputText: system + user, outputText: text)
                        guard reservedFloor else { return textEstimate }
                        let reserved = TokenUse.estimatedReserved(promptText: system + user, estimate: estimate)
                        // Cancelled/timed out after one word: never
                        // store that small count over the reservation.
                        return textEstimate.total >= reserved.total ? textEstimate : reserved
                    }
                    return .estimatedReserved(promptText: system + user, estimate: estimate)
                }
                do {
                    guard let apiKey, !apiKey.isEmpty else { throw ModelError.missingKey }
                    if let gate {
                        gateRelease.install(try await gate(job, config.model, estimate, callID))
                    }
                    try Task.checkCancellation()
                    let body = try makeBody(system: system, parts: parts, stream: true, cap: cap)
                    let url = config.baseURL.appendingPathComponent("chat/completions")
                    let stream = transport.stream(url, headers: [
                        "Authorization": "Bearer \(apiKey)",
                        "Content-Type": "application/json",
                    ], body: body, timeout: timeout)
                    reachedTransport = true
                    var parser = ServerSentEventParser()
                    for try await chunk in stream {
                        try Task.checkCancellation()
                        for event in parser.feed(chunk) {
                            switch event {
                            case .delta(let delta):
                                text += delta
                                continuation.yield(.delta(delta))
                            case .usage(let chunkUse):
                                use = chunkUse
                            case .model(let chunkModel):
                                let cleaned = cleanedModelName(chunkModel)
                                if !cleaned.isEmpty { model = cleaned }
                            case .finishReason:
                                // Complete once the stream ends, but
                                // keep reading: usage may arrive on
                                // this chunk or a later one.
                                sawFinishReason = true
                            case .done:
                                sawDone = true
                            case .serverError:
                                throw ModelError.unavailable("The model endpoint reported an error during streaming.")
                            }
                            if sawDone { break }
                        }
                        if sawDone { break }
                    }
                    if !sawDone {
                        if timedOut.get() { throw DeadlineExceeded() }
                        try Task.checkCancellation()
                        for event in parser.finish() {
                            switch event {
                            case .delta(let delta):
                                text += delta
                                continuation.yield(.delta(delta))
                            case .usage(let chunkUse):
                                use = chunkUse
                            case .model(let chunkModel):
                                let cleaned = cleanedModelName(chunkModel)
                                if !cleaned.isEmpty { model = cleaned }
                            case .finishReason:
                                sawFinishReason = true
                            case .done:
                                sawDone = true
                            case .serverError:
                                throw ModelError.unavailable("The model endpoint reported an error during streaming.")
                            }
                        }
                    }
                    guard sawDone || sawFinishReason else {
                        throw ModelError.badResponse("The model's reply ended before it was complete.")
                    }
                    let finalUse: TokenUse = (use?.total ?? 0) > 0
                        ? (use ?? .estimated(inputText: system + user, outputText: text))
                        : .estimated(inputText: system + user, outputText: text)
                    if reachedTransport {
                        report(.completed, finalUse, model: model)
                    }
                    gateRelease.call()
                    continuation.yield(.completed(ModelReply(text: text, model: model, use: finalUse, callID: callID, noteID: noteID)))
                    continuation.finish()
                } catch is CancellationError {
                    if timedOut.get() {
                        if reachedTransport {
                            report(.failed, fallbackUse(reservedFloor: true))
                        }
                        gateRelease.call()
                        continuation.finish(throwing: ModelError.timedOut)
                    } else {
                        if reachedTransport {
                            report(.cancelled, fallbackUse(reservedFloor: true))
                        }
                        gateRelease.call()
                        continuation.finish(throwing: CancellationError())
                    }
                } catch is DeadlineExceeded {
                    if reachedTransport {
                        report(.failed, fallbackUse(reservedFloor: true))
                    }
                    gateRelease.call()
                    continuation.finish(throwing: ModelError.timedOut)
                } catch {
                    if reachedTransport {
                        report(.failed, ModelError.use(forFailure: error, fallback: fallbackUse(reservedFloor: true)))
                    }
                    gateRelease.call()
                    continuation.finish(throwing: error)
                }
            }
            taskBox.producer = producer
            continuation.onTermination = { _ in
                // The consumer went away (cancelled task or a broken
                // loop). Cancelling the producer ends its transport
                // iteration and lands in the cancelled report above.
                producer.cancel()
            }
        }
    }

    private func effectiveCap(_ override: Int?) -> Int? {
        let cap = override ?? config.maxOutputTokens
        guard let cap, cap > 0 else { return nil }
        return cap
    }

    private func makeBody(system: String, parts: [ModelPart], stream: Bool, cap: Int?) throws -> Data {
        for case .image(_, let mime, _) in parts where !ModelPart.acceptedMimeTypes.contains(mime) {
            throw ModelError.badResponse("That picture format can't be sent.")
        }
        var object: [String: Any] = [
            "model": config.model,
            "stream": stream,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": ModelPart.content(of: parts)],
            ],
        ]
        if let effort = config.reasoningEffort, !effort.isEmpty {
            object["reasoning_effort"] = effort
        }
        if let cap {
            object[config.outputCapField.rawValue] = cap
        }
        if stream {
            object["stream_options"] = ["include_usage": true]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// Tokens reserved for the reply when a call sets no output cap.
    /// Without an allowance an uncapped call would reserve only its
    /// prompt estimate and could sail past the daily limit before its
    /// (much larger) reply was counted. 4096 tokens covers a typical
    /// long note rewrite while staying a meaningful ask; it is only a
    /// reservation -- the real count replaces it when the call ends,
    /// so an over-generous allowance costs a prompt, not tokens.
    public static let uncappedOutputAllowance = 4096

    private static func estimatedTokens(system: String, user: String, cap: Int?, imageTokens: Int = 0) -> Int {
        promptTokens(system: system, user: user, imageTokens: imageTokens) + (cap ?? uncappedOutputAllowance)
    }

    /// What goes out, without the reply.
    static func promptTokens(system: String, user: String, imageTokens: Int) -> Int {
        (system.count + user.count + 3) / 4 + max(0, imageTokens)
    }

    /// A non-streaming reply: text, serving model and token use. With
    /// no usable usage object the counts are estimated from the
    /// prompt and reply text.
    /// The usage object in a reply body, when it parses and both
    /// counts are usable.
    static func usage(from data: Data) -> TokenUse? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usageObject = json["usage"] as? [String: Any],
              let use = TokenUse(json: usageObject), use.total > 0
        else { return nil }
        return use
    }

    static func reply(from data: Data, fallbackModel: String, system: String, user: String, callID: UUID = UUID(), noteID: UUID? = nil) throws -> ModelReply {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ModelError.badResponse("The model's reply wasn't in the expected format.")
        }
        let text = try text(from: json)
        let model = (json["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackModel
        var use: TokenUse?
        if let usageObject = json["usage"] as? [String: Any] {
            use = TokenUse(json: usageObject)
        }
        let finalUse: TokenUse = (use?.total ?? 0) > 0
            ? (use ?? .estimated(inputText: system + user, outputText: text))
            : .estimated(inputText: system + user, outputText: text)
        return ModelReply(text: text, model: model, use: finalUse, callID: callID, noteID: noteID)
    }

    /// `choices[0].message.content`, as a string or an array of text parts.
    static func text(from data: Data) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ModelError.badResponse("The model's reply wasn't in the expected format.")
        }
        return try text(from: json)
    }

    static func text(from json: [String: Any]) throws -> String {
        guard let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any]
        else { throw ModelError.badResponse("The model's reply wasn't in the expected format.") }
        if let s = message["content"] as? String { return s }
        if let parts = message["content"] as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        throw ModelError.badResponse("The model's reply had no text.")
    }
}

// MARK: - Internal helpers

private struct DeadlineExceeded: Error, Sendable {}

/// Claims a single report, so a racing deadline, cancellation and
/// completion cannot report twice.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

/// Holds a gate's release closure and invokes it at most once, so
/// every passed gate is released exactly once however the call ends.
private final class GateRelease: @unchecked Sendable {
    private let lock = NSLock()
    private var release: (@Sendable () -> Void)?
    private var claimed = false

    func install(_ release: (@Sendable () -> Void)?) {
        guard let release else { return }
        lock.lock()
        self.release = release
        lock.unlock()
    }

    func call() {
        lock.lock()
        guard !claimed, let release else {
            lock.unlock()
            return
        }
        claimed = true
        self.release = nil
        lock.unlock()
        release()
    }
}

private final class SharedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class ProducerTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Task<Void, Never>?

    var producer: Task<Void, Never>? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

/// Races an operation against a wall-clock deadline. The deadline
/// throws `DeadlineExceeded` and cancels the operation; a timeout of
/// 0 or less means no deadline. Cancelling the caller cancels the
/// operation and surfaces `CancellationError`.
private func withDeadline<T: Sendable>(_ timeout: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    guard timeout > 0 else { return try await operation() }
    return try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(min(timeout, 3600)))
            throw DeadlineExceeded()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw CancellationError() }
        return first
    }
}
