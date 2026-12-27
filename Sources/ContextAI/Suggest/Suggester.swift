import Foundation

/// What the suggester waits with; tests pass one they move by hand.
public protocol SuggestClock: Sendable {
    func sleep(milliseconds: Int) async throws
}

public struct SystemSuggestClock: SuggestClock {
    public init() {}
    public func sleep(milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
}

public struct SuggestSettings: Equatable, Sendable {
    public var isEnabled = true
    public var atSentenceEnd = true
    public var midSentence = true
    /// Off because starting paragraphs steers the writer the most.
    public var onEmptyLine = false
    public var waitMilliseconds = 700
    public var answerWithinMilliseconds = 2000
    /// Suggestions typed past in a row before it goes quiet until the
    /// next paragraph.
    public var quietAfter = 4
    public var maxOfferCharacters = 120 { didSet { maxOfferCharacters = max(1, maxOfferCharacters) } }
    /// How much of the page is sent, in UTF-16 units.
    public var pageLimit = 4000 { didSet { pageLimit = max(1, pageLimit) } }
    /// Extra room in the output cap for a model that thinks first: its
    /// thinking counts as output, so without this its reply is empty.
    public var thinkingTokens = 0 { didSet { thinkingTokens = max(0, thinkingTokens) } }
    public var asksEveryModel = false

    public init() {}

    func allows(_ moment: SuggestMoment) -> Bool {
        switch moment {
        case .sentenceEnd: atSentenceEnd
        case .midSentence: midSentence
        case .emptyLine: onEmptyLine
        case .none: false
        }
    }

    /// A character is at most about one token, also in Chinese.
    var outputCap: Int { maxOfferCharacters + thinkingTokens }
}

/// The faded text to draw at the cursor.
public struct SuggestShown: Equatable, Sendable {
    public var text: String
    public var model: String
    /// How many models have something to say here.
    public var count: Int
    /// The call to mark as taken or passed in the usage records.
    public var callID: UUID
}

/// One model's line that still fits what has been typed, for the strip
/// under the faded text (board 38).
public struct SuggestChoice: Equatable, Sendable {
    public var model: String
    /// How long the model took to answer.
    public var seconds: Double
    public var isShown: Bool
}

/// Offers the next words while a person writes (card Z2). One per
/// editor. It draws nothing and changes no text: tell it about the text
/// view with `update`, draw `shown`, and insert what `takeAll` and
/// `takeWord` return, followed by `update` as after any other edit.
@MainActor public final class Suggester {
    public private(set) var shown: SuggestShown? { didSet { if shown != oldValue { onChange?() } } }
    /// Why asking by hand gave nothing, in words for the person.
    public private(set) var notice: String? { didSet { if notice != oldValue { onChange?() } } }
    /// Called whenever `shown` or `notice` changes.
    public var onChange: (() -> Void)?
    public var settings: SuggestSettings { didSet { if !settings.isEnabled { stop() } } }

    private let clients: [ModelClient]
    private let clock: any SuggestClock
    private let mayRead: @MainActor @Sendable () -> Bool
    private let mayReadAtSend: @MainActor @Sendable (_ system: String) async -> Bool
    private let isBlackedOut: @Sendable (String) -> Bool
    private let parts: @MainActor () -> SuggestParts

    /// The text view's own text, so it can change under us: only read it
    /// here on the main thread, and only near the cursor on each key.
    private var text: NSString?
    private var length = 0
    private var isComposing = false
    private var place: Place?
    /// Where it asked, or was cleared with Esc: it doesn't ask there
    /// again by itself. The latest ones only.
    private var settledPlaces: [Place] = []
    private var round: Round?
    private var tasks: [Task<Void, Never>] = []
    /// The request each model is working on, by its place in `clients`. A
    /// cancelled one stays until it has really ended, and the next one
    /// waits for that: never two at once, and what is outdated by then
    /// isn't sent at all.
    private var running: [Int: (id: UUID, task: Task<Void, Never>)] = [:]
    private var waiting: [Int: (id: UUID, round: Round, byHand: Bool)] = [:]
    /// What ends a model's request when it takes too long, one for each model.
    private var limits: [Int: Task<Void, Never>] = [:]
    private var passedInARow = 0
    private var quietParagraph: Int?
    /// Tasks that haven't ended yet, cancelled ones too. For tests.
    private(set) var unfinishedTasks = 0 { didSet { unfinishedTasksChanged?() } }
    var unfinishedTasksChanged: (() -> Void)?

    /// - Parameters:
    ///   - mayRead: false for a private note. Asked on the main thread
    ///     before every step, also on each key while something is shown
    ///     or asked, so it must be cheap: look up a stored answer, don't
    ///     read the note.
    ///   - mayReadAtSend: the same question, asked right before a request
    ///     leaves, for each request by itself, with the start it holds. Pass
    ///     one that skips any stored answer; nil asks `mayRead`. After a no
    ///     that `askAgain` can make good, call that.
    ///   - isBlackedOut: whether a reply holds a blacked-out secret.
    public init(
        clients: [ModelClient], settings: SuggestSettings = SuggestSettings(), clock: any SuggestClock = SystemSuggestClock(),
        mayRead: @escaping @MainActor @Sendable () -> Bool,
        mayReadAtSend: (@MainActor @Sendable (_ system: String) async -> Bool)? = nil,
        isBlackedOut: @escaping @Sendable (String) -> Bool,
        parts: @escaping @MainActor () -> SuggestParts = { SuggestParts() }
    ) {
        self.clients = clients
        self.settings = settings
        self.clock = clock
        self.mayRead = mayRead
        self.mayReadAtSend = mayReadAtSend ?? { _ in mayRead() }
        self.isBlackedOut = isBlackedOut
        self.parts = parts
    }

    // MARK: - What the text view tells it

    /// Call after every change of text, selection or input method, in any
    /// order and as often as you like, and after undo and redo: those can
    /// change the text without a text or selection event. Pass the text storage's own
    /// `mutableString`: that costs nothing, `string` copies the note.
    public func update(text: NSString, selection: NSRange, isComposing: Bool) {
        self.text = text
        guard selection.location != NSNotFound, NSMaxRange(selection) <= text.length else {
            place = nil
            return stop()
        }
        let new = Place(text, selection, limit: settings.pageLimit), old = place
        let typed = new.location - (old?.location ?? 0) > 0 && new.location - (old?.location ?? 0) == text.length - length
        length = text.length
        guard new != old || isComposing != self.isComposing else { return }
        place = new
        self.isComposing = isComposing
        notice = nil
        if round != nil, !mayRead() { stop() }
        if !isComposing, showOffer() { return }
        if typed, !isComposing, let round, !round.offers.isEmpty, !round.isFinished {
            passedInARow += 1
            if passedInARow == settings.quietAfter { quietParagraph = old?.paragraph }
        }
        stop()
        waitThenAsk()
    }

    /// Takes away what is shown and cancels requests when the note has
    /// become private, without waiting for the next key.
    public func privacyMayHaveChanged() {
        if !mayRead() { stop() }
    }

    /// Esc: stays quiet until the text or the cursor changes.
    public func clear() {
        stop()
        notice = nil
        if let place { settle(place) }
    }

    /// The note is gone or another one takes its place: forget its text.
    public func close() {
        stop()
        notice = nil
        text = nil
        place = nil
        settledPlaces = []
        quietParagraph = nil
        passedInARow = 0
        length = 0
        isComposing = false
    }

    // MARK: - What the person does with it

    public func takeAll() -> String? {
        guard let shown = readableOffer() else { return nil }
        passedInARow = 0
        stop()
        return shown.text
    }

    /// The next word. Nothing is shown, or can be taken, until `update`
    /// reports it; then the rest shows again.
    public func takeWord() -> String? {
        guard let taken = readableOffer() else { return nil }
        passedInARow = 0
        shown = nil
        return SuggestText.firstWord(of: taken.text)
    }

    private func readableOffer() -> SuggestShown? {
        if shown != nil, !mayRead() || !isUpToDate { stop() }
        return shown
    }

    /// The first press asks the other models the same thing, even when
    /// the first one hasn't answered or had nothing to say; each shows as
    /// it arrives. After that it goes around. False when it had nothing
    /// to do, so the key is free for something else.
    @discardableResult public func nextModel() -> Bool {
        guard let round else { return false }
        if round.askedAll || clients.count == 1 { return move(by: 1) }
        self.round?.askedAll = true
        self.round?.showsNewest = true
        ask(clients.indices.dropFirst(), byHand: round.byHand)
        return true
    }

    @discardableResult public func previousModel() -> Bool { move(by: -1) }

    /// The lines of every model that has something to say here, in the
    /// order they arrived. Empty while nothing is shown.
    public var choices: [SuggestChoice] {
        guard shown != nil, let round, let typed = typedSinceAsking(round) else { return [] }
        return round.offers.enumerated().compactMap { index, offer in
            guard offer.text.hasPrefix(typed), offer.text != typed else { return nil }
            return SuggestChoice(model: offer.model, seconds: offer.seconds, isShown: index == round.current)
        }
    }

    /// Shows one model's line, as a click on its chip does. False when it
    /// has none that fits.
    @discardableResult public func show(model: String) -> Bool {
        guard readableOffer() != nil, let round, let typed = typedSinceAsking(round),
              let index = round.offers.firstIndex(where: { $0.model == model && $0.text.hasPrefix(typed) && $0.text != typed })
        else { return false }
        self.round?.current = index
        return showOffer()
    }

    /// Asked with the key: no waiting, and anywhere but a private note.
    public func askByHand() {
        notice = nil
        guard settings.isEnabled, !isComposing, let place, place.selected == 0 else { return }
        startRound(at: place, byHand: true)
    }

    // MARK: - Asking

    private struct Round {
        let id = UUID()
        var place: Place
        /// The page as it was when the round began. What goes along with it is
        /// put together for each request, right before it leaves.
        var page: String
        var byHand: Bool
        var askedAll: Bool
        var showsNewest = false
        var offers: [(text: String, model: String, callID: UUID, seconds: Double)] = []
        var current = 0
        /// The writer typed or took all of it.
        var isFinished = false
        /// The models whose request was stopped right before it left.
        var heldBack = Set<Int>()
        var askedAgain = false
    }

    private func waitThenAsk() {
        guard settings.isEnabled, !isComposing, !clients.isEmpty, let place, !settledPlaces.contains(place),
              place.selected == 0, place.restOfLine.isEqual(to: "") else { return }
        start { [weak self, clock, wait = settings.waitMilliseconds] in
            guard (try? await clock.sleep(milliseconds: wait)) != nil, self?.mayRead() == true,
                  let before = self?.textBeforeCursor() else { return }
            let copy = before as String
            let moment = await Task.detached(priority: .userInitiated) { SuggestMoment.at(endOf: copy) }.value
            guard !Task.isCancelled, let self, self.settings.allows(moment), self.textBeforeCursor() == before else { return }
            if let quietParagraph = self.quietParagraph {
                if quietParagraph == place.paragraph { return }
                self.quietParagraph = nil
                self.passedInARow = 0
            }
            self.startRound(at: place, byHand: false)
        }
    }

    /// False when the text changed near the cursor and nobody said so:
    /// undo can do that.
    private var isUpToDate: Bool {
        guard let text, let place, NSMaxRange(NSRange(location: place.location, length: place.selected)) <= text.length else { return false }
        return Place(text, NSRange(location: place.location, length: place.selected), limit: settings.pageLimit) == place
    }

    private func textBeforeCursor() -> NSString? {
        guard isUpToDate, let text, let place else { return nil }
        return text.substring(to: place.location) as NSString
    }

    private func startRound(at place: Place, byHand: Bool) {
        stop()
        guard mayRead(), !clients.isEmpty else { return }
        settle(place)
        round = Round(place: place, page: request(at: place).page, byHand: byHand, askedAll: settings.asksEveryModel)
        ask(settings.asksEveryModel ? clients.indices : 0..<1, byHand: byHand)
    }

    /// What goes along was chosen again after a request with the old choice
    /// was stopped: asks those models once more, while the cursor is still
    /// where it was. Once only, so a file that changes all the time can't
    /// keep it asking.
    public func askAgain() {
        guard let round, !round.heldBack.isEmpty, !round.askedAgain, typedSinceAsking(round) != nil else { return }
        self.round?.askedAgain = true
        self.round?.heldBack = []
        ask(round.heldBack.sorted(), byHand: round.byHand)
    }

    /// What asking here sends, whoever asks. Nil without a page or a cursor,
    /// and for a private note.
    public func nextRequest() -> (system: String, page: String)? {
        guard isUpToDate, let place, mayRead() else { return nil }
        return request(at: place)
    }

    private func request(at place: Place) -> (system: String, page: String) {
        let parts = parts(), window = place.page as String
        let page = place.location > settings.pageLimit ? SuggestPage.cleanStart(window) : window
        return (parts.systemText, parts.fitting(page, limit: settings.pageLimit))
    }

    private func ask(_ models: some Sequence<Int>, byHand: Bool) {
        guard let round, mayRead() else { return stop() }
        for model in models {
            let id = UUID()
            waiting[model] = (id, round, byHand)
            sendWaiting(to: model)
            limits[model]?.cancel()
            limits[model] = start { [weak self, clock, limit = settings.answerWithinMilliseconds] in
                guard (try? await clock.sleep(milliseconds: limit)) != nil, let self else { return }
                if self.waiting[model]?.id == id { self.waiting[model] = nil }
                if self.running[model]?.id == id { self.running[model]?.task.cancel() }
            }
        }
    }

    private func sendWaiting(to model: Int) {
        guard running[model] == nil, let next = waiting.removeValue(forKey: model) else { return }
        // Put together now, not when the round began: what the person took out
        // since then is not in it.
        let request = request(at: next.round.place)
        var client = clients[model]
        client.transport = PrivacyCheckedTransport(base: client.transport) { [weak self, mayReadAtSend, id = next.round.id] in
            if await mayReadAtSend(request.system) { return true }
            if let self, self.round?.id == id { self.round?.heldBack.insert(model) }
            return false
        }
        let task = start { [weak self, client, cap = settings.outputCap] in
            do {
                let began = Date()
                // No timeout here: `ask` has one, on our clock.
                let reply = try await client.complete(
                    job: .suggest, system: request.system, user: request.page, maxOutputTokens: cap, timeout: 0)
                self?.arrived(reply, seconds: Date().timeIntervalSince(began))
            } catch let error as ModelError {
                if next.byHand, !Task.isCancelled, self?.mayRead() == true { self?.notice = error.message }
            } catch {} // Cancelled.
            self?.running[model] = nil
            self?.sendWaiting(to: model)
        }
        running[model] = (next.id, task)
    }

    private func arrived(_ reply: ModelReply, seconds: Double) {
        guard !Task.isCancelled, let round else { return }
        guard mayRead(), isUpToDate else { return stop() }
        guard !isBlackedOut(reply.text), let text = SuggestText.offer(
            from: reply.text, before: round.page, after: round.place.restOfLine as String, limit: settings.maxOfferCharacters
        ) else { return }
        self.round?.offers.append((text, reply.model, reply.callID, seconds))
        if round.showsNewest { self.round?.current = round.offers.count }
        showOffer()
    }

    private func settle(_ place: Place) { settledPlaces = settledPlaces.suffix(19) + [place] }

    private func stop() {
        for task in tasks { task.cancel() }
        tasks = []
        waiting = [:]
        limits = [:]
        round = nil
        shown = nil
    }

    @discardableResult
    private func start(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        unfinishedTasks += 1
        let task = Task { [weak self] in
            await work()
            self?.unfinishedTasks -= 1
        }
        tasks.append(task)
        return task
    }

    // MARK: - Showing

    /// Shows what is left of the current offer, or of another one when
    /// the writer has left the current one behind. False when the round
    /// is of no more use at the cursor.
    @discardableResult
    private func showOffer() -> Bool {
        guard let round, let typed = typedSinceAsking(round) else { return false }
        let left = round.offers.map { $0.text.hasPrefix(typed) ? String($0.text.dropFirst(typed.count)) : "" }
        if left.isEmpty { return typed.isEmpty }
        if left[round.current].isEmpty {
            self.round?.isFinished = round.offers[round.current].text == typed
            guard self.round?.isFinished == false, let other = left.firstIndex(where: { !$0.isEmpty }) else { return false }
            self.round?.current = other
            return showOffer()
        }
        let offer = round.offers[round.current]
        shown = SuggestShown(text: left[round.current], model: offer.model, count: left.count { !$0.isEmpty }, callID: offer.callID)
        return true
    }

    /// What was typed since the round began, or nil when anything else
    /// happened to the text around the cursor.
    private func typedSinceAsking(_ round: Round) -> String? {
        guard let text, let place, place.selected == 0, place.restOfLine == round.place.restOfLine else { return nil }
        let start = round.place.location
        // An offer is short; a longer stretch can't be part of one.
        guard (start...start + 20 * settings.maxOfferCharacters).contains(place.location),
              Place(text, NSRange(location: start, length: 0), limit: settings.pageLimit).page == round.place.page else { return nil }
        return text.substring(with: NSRange(location: start, length: place.location - start))
    }

    private func move(by step: Int) -> Bool {
        guard readableOffer() != nil, let round, let typed = typedSinceAsking(round) else { return false }
        let count = round.offers.count
        for distance in 1..<max(count, 1) {
            let index = (round.current + (step + count) * distance) % count
            let text = round.offers[index].text
            guard text.hasPrefix(typed), text != typed else { continue }
            self.round?.current = index
            return showOffer()
        }
        return false
    }
}

/// The cursor and the text around it: all that is read on each key.
private struct Place: Equatable {
    var location: Int
    var selected: Int
    /// Up to the page limit before the cursor.
    var page: NSString
    /// After the selection, up to the line end.
    var restOfLine: NSString

    init(_ text: NSString, _ selection: NSRange, limit: Int) {
        location = selection.location
        selected = selection.length
        var start = max(0, location - limit)
        if start > 0 { // Never half an emoji.
            let character = text.rangeOfComposedCharacterSequence(at: start)
            if character.location < start { start = min(location, NSMaxRange(character)) }
        }
        page = text.substring(with: NSRange(location: start, length: location - start)) as NSString
        let end = NSMaxRange(selection)
        let rest = text.substring(with: NSRange(location: end, length: min(200, text.length - end))) as NSString
        let lineEnd = rest.rangeOfCharacter(from: .newlines).location
        restOfLine = lineEnd == NSNotFound ? rest : rest.substring(to: lineEnd) as NSString
    }

    /// Where the cursor's line starts, if that is within the page.
    var paragraph: Int {
        let lineBreak = page.rangeOfCharacter(from: .newlines, options: .backwards)
        return location - page.length + (lineBreak.location == NSNotFound ? 0 : NSMaxRange(lineBreak))
    }
}

/// Asks about privacy once more after the meter has let a call through,
/// right before it is sent.
private struct PrivacyCheckedTransport: ModelTransport {
    var base: any ModelTransport
    var mayRead: @MainActor @Sendable () async -> Bool

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        // The one error the usage counts as nothing sent.
        guard await mayRead() else { throw ModelError.unreachable(host: "") }
        return try await base.post(url, headers: headers, body: body)
    }
}
