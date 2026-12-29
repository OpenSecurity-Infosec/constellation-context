import AppKit
import ContextAI
import ContextVault

/// What a question is asked about, made ready to go: without what the person
/// left out, and with passwords covered in the picture and in the words.
struct AskPart: Sendable {
    /// "board" or "PDF".
    var what = "board"
    var scope = RegionRequest.Scope.circled
    var picture: RegionPicture?
    var shapes: [AskShape] = []
    var inCircle = 0
    /// Of a page, which has no shapes.
    var words: String?
    /// The person's own note about the file.
    var remark: String?
    /// The words of the shapes or of the PDF as they are, which are never sent.
    var unsent: String?
    /// What may go of the file it is from. Earlier answers can hold words of
    /// before, so they go along only while this is the same.
    var basis = ""
    /// For the model: what it did not get.
    var notes: [String] = []
    /// For the person: the same, and how many passwords were covered.
    var told: String?
    /// Whether it may still go. Asked last before sending, and again when the
    /// answer is there.
    var refusal: @Sendable () async -> AIActionError? = { nil }
    /// The refusal in words.
    var sentence: @Sendable (AIActionError) async -> String = { $0.message }

    var isEmpty: Bool { picture == nil && shapes.isEmpty && (words ?? "").isEmpty }

    func request(_ question: String, earlier: [AskTurn]) -> RegionRequest {
        RegionRequest(
            question: question, what: what, picture: picture, shapes: shapes, inCircle: inCircle, earlier: earlier, notes: notes,
            scope: scope, words: words, remark: remark, unsent: unsent)
    }
}

/// Why nothing was asked, for the person.
struct AskStop: Error, Equatable {
    var sentence: String
    var needsSettings = false
}

/// Asking about a part of something: the one way from a question to a model
/// and back, for a circled part of a board or a PDF and for a whole page.
@MainActor
final class AskTalk {
    let model: AskBarModel
    let env: AskEnvironment
    private var task: Task<Void, Never>?
    private var exchange: [AskTurn] = []
    private var basis = ""
    private var modelIndex = 0

    init(model: AskBarModel = AskBarModel(), environment: AskEnvironment) {
        (self.model, env) = (model, environment)
        refreshModel()
    }

    // MARK: - Models

    private func refreshModel() {
        let models = env.models()
        modelIndex = models.isEmpty ? 0 : min(modelIndex, models.count - 1)
        model.modelName = models.isEmpty ? "" : models[modelIndex].model
        model.canSwitch = models.count > 1
    }

    /// ⇥ goes to the next model that is set up; with one it does nothing.
    @discardableResult
    func switchModel() -> Bool {
        let models = env.models()
        guard models.count > 1, !model.isWorking else { return false }
        modelIndex = (modelIndex + 1) % models.count
        refreshModel()
        return true
    }

    // MARK: - Asking

    func fail(_ sentence: String, needsSettings: Bool = false) {
        task = nil
        model.stage = .failed(sentence, needsSettings: needsSettings)
    }

    /// Sends the question in the field. `part` makes what goes along, as it is
    /// at this moment; it throws `AskStop` when nothing may go.
    func send(from window: NSWindow?, part: @escaping @MainActor () async throws -> AskPart) {
        let question = model.words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isWorking, !question.isEmpty else { return }
        let vault = env.workspace().vault
        do { _ = try vault.hiddenFromAIs() } catch { return fail(HiddenListError.messageForPerson) }
        var client = env.client()
        let models = env.models()
        // Only the model and its thinking change: the endpoint and the output
        // settings stay the client's own.
        if modelIndex < models.count {
            client.config.model = models[modelIndex].model
            client.config.reasoningEffort = models[modelIndex].reasoningEffort
        }
        let asker = RegionAsker(client: client, textGuard: ContextWindowController.textGuard(vault))
        model.asked = question
        model.stage = .working
        let relay: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.streamed(text) }
        }
        let box = LargeJobWindowBox(window)
        task = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(box) {
                var made: AskPart?
                do {
                    let part = try await part()
                    made = part
                    try Task.checkCancellation()
                    if let reason = await part.refusal() { throw reason }
                    let earlier = self?.earlier(for: part) ?? []
                    let result = try await asker.ask(part.request(question, earlier: earlier), refusal: part.refusal, onAnswer: relay)
                    guard !Task.isCancelled, let self else { return }
                    self.finish(result, question: question)
                } catch is CancellationError {
                    return
                } catch let stop as AskStop {
                    guard !Task.isCancelled else { return }
                    self?.fail(stop.sentence, needsSettings: stop.needsSettings)
                } catch let error as ModelError {
                    guard !Task.isCancelled else { return }
                    if case .missingKey = error { self?.fail(error.message, needsSettings: true) } else { self?.fail(error.message) }
                } catch let error as AIActionError {
                    let sentence = await made?.sentence(error) ?? error.message
                    guard !Task.isCancelled else { return }
                    self?.fail(sentence)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.fail("The AI request failed. Nothing was changed.")
                }
            }
        }
    }

    /// Earlier questions that would go along with this part.
    func earlierCount(for part: AskPart) -> Int { part.basis == basis ? exchange.count : 0 }

    /// What asking about this part costs with the question as it is typed now:
    /// everything that goes out, as `ModelClient` counts it.
    func tokens(for part: AskPart) -> Int {
        part.request(model.words.trimmingCharacters(in: .whitespacesAndNewlines), earlier: part.basis == basis ? exchange : []).tokens
    }

    private func earlier(for part: AskPart) -> [AskTurn] {
        if part.basis != basis { (basis, exchange) = (part.basis, []) }
        return exchange
    }

    private func streamed(_ text: String) {
        guard task != nil else { return }
        switch model.stage {
        case .working, .answer(_, streaming: true): model.stage = .answer(text, streaming: true)
        default: break
        }
    }

    private func finish(_ result: AskResult, question: String) {
        task = nil
        let text = result.reply.answerText ?? ""
        exchange.append(AskTurn(question: question, answer: text))
        exchange = Array(exchange.suffix(RegionRequest.maxEarlier))
        model.isDrawn = false
        model.stage = .answer(text, streaming: false)
        model.clearWords()
    }

    func stop() {
        guard model.isWorking else { return }
        cancel()
        model.stage = .asking
    }

    /// Nothing comes back any more.
    func cancel() {
        task?.cancel()
        task = nil
    }

    func copy() {
        guard let text = model.finishedAnswer else { return }
        env.copy(text)
    }
}
