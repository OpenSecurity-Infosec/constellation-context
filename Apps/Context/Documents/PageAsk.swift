import AppKit
import ContextAI
import ContextDocuments
import Observation

/// "Ask with this page": one page of the open PDF and a question. It uses the
/// way a circled part goes to a model (`AskTalk`); only what goes is another.
@MainActor
@Observable
final class PageAsk {
    enum SendAs: CaseIterable {
        case pageAndWords, picture, words

        var title: String {
            switch self {
            case .pageAndWords: "Page and words"
            case .picture: "Picture"
            case .words: "Words"
            }
        }

        var forms: Set<HandoverRequest.Form> {
            switch self {
            case .pageAndWords: [.picture, .words]
            case .picture: [.picture]
            case .words: [.words]
            }
        }

        /// What goes, in a sentence.
        var sentence: String {
            switch self {
            case .pageAndWords: "The page and its words."
            case .picture: "The page as a picture."
            case .words: "The words of the page."
            }
        }
    }

    let place = PagePlace()
    var sendAs = SendAs.pageAndWords { didSet { if sendAs != oldValue { count() } } }
    /// What the page in sight costs, sent this way. Counted on the very part
    /// that would go.
    private(set) var tokens: Int?
    private(set) var isCounting = false
    /// Why less goes than was asked for, or nothing.
    private(set) var told: String?
    /// The page the last question was about.
    private(set) var asked: Int?

    @ObservationIgnored var environment: () -> AskEnvironment? = { nil }
    /// Makes a page of the open file ready. Nil while there is none.
    @ObservationIgnored var maker: () -> PageForAI? = { nil }
    /// What the person decided and wrote is on the disk first.
    @ObservationIgnored var settle: () async throws -> Void = {}
    /// Tests give a busy Mac more time.
    @ObservationIgnored var limits = HandoverLimits()
    @ObservationIgnored private var made: AskTalk?
    @ObservationIgnored private var counting: Task<Void, Never>?

    /// Nil without a vault.
    var talk: AskTalk? {
        if let made { return made }
        guard let environment = environment() else { return nil }
        let talk = AskTalk(environment: environment), model = talk.model
        model.field.placeholder = "Ask about this page"
        model.field.font = .systemFont(ofSize: 15)
        model.field.typingAttributes[.font] = NSFont.systemFont(ofSize: 15)
        model.field.setAccessibilityLabel("Question about this page")
        model.field.setAccessibilityIdentifier("library.pdf.ask")
        model.onSend = { [weak self] in self?.send() }
        model.onStop = { [weak talk] in talk?.stop() }
        model.onCopy = { [weak talk] in talk?.copy() }
        model.onSettings = { [weak talk] in talk?.env.openSettings() }
        model.onEscape = { [weak talk] in
            guard let talk else { return }
            if talk.model.isWorking { talk.stop() } else { talk.model.field.window?.makeFirstResponder(nil) }
        }
        made = talk
        return talk
    }

    /// Another file, or the panel is closed.
    func reset() {
        counting?.cancel()
        isCounting = false
        made?.cancel()
        (made, tokens, told, asked) = (nil, nil, nil, nil)
    }

    /// Again, for the page in sight as it is now. Pages that only fly past
    /// aren't counted.
    func count() {
        counting?.cancel()
        isCounting = true
        counting = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil, let self, let maker = maker() else {
                if !Task.isCancelled { self?.isCounting = false }
                return
            }
            let number = place.number, forms = sendAs.forms
            var (tokens, told): (Int?, String?) = (nil, nil)
            do {
                let part = try await maker.page(number, as: forms)
                (tokens, told) = (part.isEmpty ? nil : part.tokens, part.told)
            } catch let stop as AskStop { told = stop.sentence } catch {}
            guard !Task.isCancelled else { return }
            (self.tokens, self.told, isCounting) = (tokens, told, false)
        }
    }

    func send() {
        guard let talk, !talk.model.isWorking, !talk.model.words.allSatisfy(\.isWhitespace) else { return }
        // The page and the form of this moment, also when the person goes on.
        let number = place.number, forms = sendAs.forms
        asked = number
        talk.send(from: talk.model.field.window) { [weak self] in
            guard let self else { throw CancellationError() }
            try await settle()
            guard let maker = maker() else { throw AskStop(sentence: "Context is still reading this file. Ask again in a moment.") }
            let part = try await maker.page(number, as: forms)
            guard !part.isEmpty else { throw AskStop(sentence: part.told ?? "There is nothing on this page to send.") }
            return part
        }
    }
}
