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
            case .pageAndWords: "The page itself, and its words."
            case .picture: "The page as a picture."
            case .words: "The words of the page."
            }
        }
    }

    let place = PagePlace()
    var sendAs = SendAs.pageAndWords { didSet { if sendAs != oldValue { count() } } }
    /// The page in sight, made ready the way it would go. Counted on, never
    /// sent: `send` makes it anew.
    private var ready: AskPart?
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
    /// The note to the AI while it is typed. It is saved before anything goes.
    @ObservationIgnored var typedNote: () -> String? = { nil }
    @ObservationIgnored private var made: AskTalk?
    @ObservationIgnored private var counting: Task<Void, Never>?

    /// What asking costs now: all that would go out, with the note, the
    /// question as typed and the ones before it. Nil until the page is ready.
    var tokens: Int? { whatGoes.map { $0.talk.tokens(for: $0.part) } }
    /// How many earlier questions go along with their answers.
    var earlier: Int { whatGoes.map { $0.talk.earlierCount(for: $0.part) } ?? 0 }

    var summary: String {
        guard let tokens else { return sendAs.sentence }
        let more = earlier == 0 ? "" : earlier == 1 ? ", with your earlier question" : ", with your \(earlier) earlier questions"
        return sendAs.sentence + " About \(TokenCount.shown(tokens)) tokens\(more)."
    }

    private var whatGoes: (part: AskPart, talk: AskTalk)? {
        guard var part = ready, let talk else { return nil }
        if let note = typedNote() {
            part.remark = note.isEmpty ? nil : PersonsNote(note).words
            // Another note, and the talk begins anew (`PageForAI.part`).
            part.basis += "\n" + note
        }
        return (part, talk)
    }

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

    /// Changing files discards the conversation, even after the field loses
    /// focus. Checking for it must not create a talk or its editor.
    var hasQuestion: Bool {
        guard let model = made?.model else { return false }
        return model.stage != .asking || !model.words.isEmpty || !model.field.string.isEmpty || !model.asked.isEmpty
    }

    /// Another file, or the panel is closed.
    func reset() {
        counting?.cancel()
        isCounting = false
        made?.cancel()
        (made, ready, told, asked) = (nil, nil, nil, nil)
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
            var (ready, told): (AskPart?, String?) = (nil, nil)
            do {
                let part = try await maker.page(number, as: forms)
                (ready, told) = (part.isEmpty ? nil : part, part.told)
                ready?.picture?.data = Data() // only its size counts
            } catch let stop as AskStop { told = stop.sentence } catch {}
            guard !Task.isCancelled else { return }
            (self.ready, self.told, isCounting) = (ready, told, false)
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
