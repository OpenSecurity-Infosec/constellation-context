import Foundation

/// What came back for a question.
public struct AskResult: Equatable, Sendable {
    public var reply: AskReply
    public var model: String
}

/// Asks a model about a subject, through the same privacy check as every AI
/// action: a private subject is never sent, passwords are blacked out in what
/// is sent, and a reply that holds what stands for one is refused.
public struct NoteAsker: Sendable {
    public var client: ModelClient
    public var textGuard: TextGuard
    /// Most the model may write back.
    public static let maxOutputTokens = 8_000

    public init(client: ModelClient, textGuard: TextGuard) {
        self.client = client
        self.textGuard = textGuard
    }

    /// `refusal` looks at the notes as they are now. It is asked last before
    /// sending, after the meter, which may wait for the person; and again when
    /// the reply is there, which is dropped if it says why. `onAnswer` gets the
    /// answer so far, only for a reply that says it is an answer.
    public func ask(
        _ request: AskRequest, noteID: UUID? = nil,
        refusal: @escaping @Sendable () async -> AIActionError? = { nil },
        onAnswer: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> AskResult {
        guard !textGuard.isPrivate(request.subject.text) else { throw AIActionError.privateNote }
        var request = request
        // A project note that is private just stays at home.
        request.along = request.along.filter { !textGuard.isPrivate($0.text) }
        var client = client
        client.gate = { [gate = client.gate] job, model, tokens, call in
            let release = try await gate?(job, model, tokens, call)
            if let reason = await refusal() {
                release?()
                throw reason
            }
            return release
        }
        // Whole, as it is sent: a label and its password may stand apart.
        let system = textGuard.cover(request.system), user = textGuard.cover(request.user)
        var text = ""
        var model = client.config.model
        let guardCopy = textGuard
        for try await event in client.completeStreaming(job: .ask, system: system, user: user, maxOutputTokens: Self.maxOutputTokens, noteID: noteID) {
            switch event {
            case .delta(let piece):
                guard text.count < AskReplyParser.maxReply else { continue }
                text += piece
                if let shown = AskReplyParser.answerSoFar(text), !guardCopy.holdsMark(shown) { onAnswer(shown) }
            case .completed(let reply):
                text = reply.text.isEmpty ? text : reply.text
                model = reply.model
            }
        }
        try Task.checkCancellation()
        if let reason = await refusal() { throw reason }
        guard !textGuard.holdsMark(text) else { throw AIActionError.blackedOutReply }
        let reply = AskReplyParser.parse(text, subject: request.subject.text, canChange: request.canChange, holdsMark: textGuard.holdsMark)
        return AskResult(reply: reply, model: model)
    }
}
