import Foundation

/// What the suggester waits with. Injected as a value; the system
/// clock is the production default, tests inject a virtual one so
/// no test waits on wall time.
public protocol SuggestClock: Sendable {
    func sleep(milliseconds: Int) async throws
    func nowMilliseconds() -> Int64
}

public struct SystemSuggestClock: SuggestClock {
    public init() {}
    public func sleep(milliseconds: Int) async throws {
        guard milliseconds > 0 else { return }
        try await Task.sleep(for: .milliseconds(milliseconds))
    }
    public func nowMilliseconds() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000)
    }
}

/// Settings for the suggester, injected as a value by the caller.
public struct SuggestSettings: Equatable, Sendable {
    public var isEnabled = true
    /// Wait after the last key before asking, in milliseconds.
    public var waitMilliseconds = 700
    public var sentenceEndEnabled = true
    public var midSentenceEnabled = true
    /// Empty-line suggestions are off by default (they steer most).
    public var emptyLineEnabled = false
    /// Suggestions typed past in a row before going quiet until the
    /// next paragraph.
    public var quietAfterPasses = 4
    /// Longest offer shown, in characters.
    public var maxOfferCharacters = 120
    /// No answer within this long means nothing to say.
    public var responseTimeoutMilliseconds = 2000
    /// Ask every model on every automatic request instead of only
    /// the first by itself.
    public var askAllModelsEveryTime = false
    public var pageCharacterLimit = SuggestRequest.defaultPageCharacterLimit

    public init() {}

    public func isEnabled(moment: SuggestMoment) -> Bool {
        switch moment {
        case .sentenceEnd: sentenceEndEnabled
        case .midSentence: midSentenceEnabled
        case .emptyLine: emptyLineEnabled
        case .none: false
        }
    }
}

/// One model's offer. `full` is the cleaned text as first shown
/// (including any joining space); `left` is what remains after the
/// writer typed some of it or took a word. `anchorBefore` is the
/// text before the cursor when the request was made, so
/// `anchorBefore + full.dropLast(left)` always equals the text
/// before the cursor while the offer is live.
public struct SuggestOffer: Equatable, Sendable {
    public var model: String
    public var full: String
    public var left: String
    public var callID: UUID?
    public var anchorBefore: String

    public init(model: String, full: String, left: String, callID: UUID? = nil, anchorBefore: String) {
        self.model = model
        self.full = full
        self.left = left
        self.callID = callID
        self.anchorBefore = anchorBefore
    }
}

/// What Z1 draws: the faded text, which model it is from, and how
/// many offers there are (for "next model" cycling).
public struct SuggestPresentation: Equatable, Sendable {
    public var text: String
    public var model: String
    public var offerCount: Int

    public init(text: String, model: String, offerCount: Int) {
        self.text = text
        self.model = model
        self.offerCount = offerCount
    }
}

/// The engine half of the writer suggestions (card Z2). It owns no
/// window and touches no text view: Z1 feeds it events and draws
/// `presentation`. Requests go through `ModelClient` with job
/// `.suggest`, so the meter counts (and can refuse) every call.
///
/// Privacy is injected and asked again right before each request is
/// sent; a "no" means no request at all, including by hand. The
/// black-out check is injected the same way (the app wires its
/// secret redaction; the default matches `▮` / "blacked out").
@MainActor
public final class Suggester {
    public enum State: Equatable, Sendable {
        case idle, waiting, requesting, showing, composing, quiet, disabled
    }

    public private(set) var offers: [SuggestOffer] = []
    public private(set) var shown = 0
    /// Full model list order; `shown` indexes `offers`.
    public private(set) var settings: SuggestSettings
    /// The meter's sentence, handed on only when asked by hand.
    public private(set) var notice: String?
    /// Parts provider (card Z4 chooses them); Z1 may set it per note.
    public var partsProvider: @Sendable () -> SuggestParts

    private let clients: [ModelClient]
    private let clock: any SuggestClock
    private let privacyCheck: @Sendable () -> Bool
    private let blackoutCheck: @Sendable (String) -> Bool

    private struct Context {
        var document: String
        var before: String
        var after: String
        var cursorLine: Int?
    }

    private var context: Context?
    private var generation = 0
    private var tasks: [Task<Void, Never>] = []
    private var passes = 0
    private var quietParagraph: Int?
    private var isComposing = false
    private var othersLaunched = false
    private var inFlightAnchor: String?
    private var inFlightGeneration: Int?
    /// Requests sent in the current round that have not yet
    /// arrived, failed or timed out. The in-flight marker clears
    /// only when this reaches zero.
    private var inFlightRemaining = 0
    private var lastRequest: SuggestRequest?

    private var cachedDocument: String?
    private var cachedShape: SuggestNoteShape?
    private var lastBeforeForLine: String?
    private var lastCursorLine: Int?

    public init(
        clients: [ModelClient],
        settings: SuggestSettings = SuggestSettings(),
        clock: any SuggestClock = SystemSuggestClock(),
        privacyCheck: @escaping @Sendable () -> Bool = { true },
        blackoutCheck: @escaping @Sendable (String) -> Bool = SuggestCleaner.containsBlackedOut,
        partsProvider: @escaping @Sendable () -> SuggestParts = { .empty }
    ) {
        self.clients = clients
        self.settings = settings
        self.clock = clock
        self.privacyCheck = privacyCheck
        self.blackoutCheck = blackoutCheck
        self.partsProvider = partsProvider
    }

    public var state: State {
        if !settings.isEnabled { return .disabled }
        if isComposing { return .composing }
        if !offers.isEmpty, offers.indices.contains(shown), !offers[shown].left.isEmpty { return .showing }
        if inFlightGeneration != nil { return .requesting }
        if isQuietNow { return .quiet }
        if !tasks.isEmpty { return .waiting }
        return .idle
    }

    /// What to draw after the cursor, if anything.
    public var presentation: SuggestPresentation? {
        guard offers.indices.contains(shown) else { return nil }
        let offer = offers[shown]
        guard !offer.left.isEmpty else { return nil }
        return SuggestPresentation(text: offer.left, model: offer.model, offerCount: offers.count)
    }

    private var isQuietNow: Bool {
        guard settings.quietAfterPasses > 0, passes >= settings.quietAfterPasses,
              let quietParagraph, let context else { return false }
        return paragraphIndex(in: context) == quietParagraph
    }

    // MARK: - Settings and lifecycle

    public func updateSettings(_ newSettings: SuggestSettings) {
        settings = newSettings
        if !newSettings.isEnabled { invalidate() }
    }

    /// Turned off (or back on). Turning off cancels any request,
    /// down to the transport, and clears what is shown.
    public func setEnabled(_ enabled: Bool) {
        settings.isEnabled = enabled
        if !enabled { invalidate() }
    }

    /// A different note (or a fresh document): forget everything.
    public func noteChanged(document: String, before: String, after: String, cursorLine: Int? = nil) {
        invalidate()
        passes = 0
        quietParagraph = nil
        isComposing = false
        cachedDocument = document
        cachedShape = SuggestNoteShape(document: document)
        lastBeforeForLine = nil
        lastCursorLine = nil
        context = Context(document: document, before: before, after: after, cursorLine: resolvedLine(document: document, before: before, cursorLine: cursorLine))
    }

    // MARK: - Text and cursor events

    /// The text changed or the cursor moved. `before` is the whole
    /// text up to the cursor, `after` the rest of the document.
    /// Typed-ahead matching against a showing offer is handled here
    /// too, so Z1 may call this for every key; calling `typed(_:)`
    /// first also works (the result is the same).
    public func contextChanged(document: String, before: String, after: String, cursorLine: Int? = nil) {
        notice = nil
        let line = resolvedContext(document: document, before: before, after: after, cursorLine: cursorLine)

        // Matches what is showing (typed, or taken by Z1 inserting
        // the returned text): advance and stay, no new request.
        if matchShown(before: before) {
            context = Context(document: document, before: before, after: after, cursorLine: line)
            return
        }

        // A request is in flight and the writer typed ahead from
        // the same anchor: keep it. On arrival the reply is shown
        // shortened if the typed text matches its start, else
        // dropped. Anything else outdates the flight.
        if offers.isEmpty, inFlightGeneration != nil, let anchor = inFlightAnchor, before.hasPrefix(anchor) {
            context = Context(document: document, before: before, after: after, cursorLine: line)
            return
        }

        // Typed past a showing offer without matching it: a pass.
        if !offers.isEmpty, offers.indices.contains(shown), !offers[shown].left.isEmpty {
            registerPass()
        }
        offers = []
        shown = 0
        othersLaunched = false
        lastRequest = nil

        generation += 1
        cancelTasks()
        inFlightGeneration = nil
        inFlightAnchor = nil
        context = Context(document: document, before: before, after: after, cursorLine: line)
        scheduleAutomatic()
    }

    public func textChanged(document: String, before: String, after: String, cursorLine: Int? = nil) {
        contextChanged(document: document, before: before, after: after, cursorLine: cursorLine)
    }

    public func cursorMoved(document: String, before: String, after: String, cursorLine: Int? = nil) {
        contextChanged(document: document, before: before, after: after, cursorLine: cursorLine)
    }

    /// The writer typed text that may match what is showing.
    /// Returns true when it matched and text still remains (Z1
    /// inserts the typed text as usual; the ghost has moved along).
    /// Returns false when nothing matched or nothing remains.
    @discardableResult
    public func typed(_ s: String) -> Bool {
        guard offers.indices.contains(shown), !s.isEmpty,
              offers[shown].left.hasPrefix(s) else { return false }
        offers[shown].left = String(offers[shown].left.dropFirst(s.count))
        if offers[shown].left.isEmpty {
            // Typed the whole offer: taken by typing, not a pass.
            passes = 0
            quietParagraph = nil
            offers = []
            shown = 0
            othersLaunched = false
            appendToContext(s)
            return false
        }
        appendToContext(s)
        return true
    }

    /// Take all of the shown offer. Z1 inserts the returned text
    /// (through its normal insert path, as one undo step).
    @discardableResult
    public func takeAll() -> String? {
        guard offers.indices.contains(shown), !offers[shown].left.isEmpty else { return nil }
        let taken = offers[shown].left
        passes = 0
        quietParagraph = nil
        generation += 1
        cancelTasks()
        inFlightGeneration = nil
        inFlightAnchor = nil
        offers = []
        shown = 0
        othersLaunched = false
        appendToContext(taken)
        return taken
    }

    /// Take one word of the shown offer, including the joining
    /// space when there is one. The rest stays showing.
    @discardableResult
    public func takeOneWord() -> String? {
        guard offers.indices.contains(shown), !offers[shown].left.isEmpty else { return nil }
        let left = offers[shown].left
        var end = left.startIndex
        while end < left.endIndex, left[end] == " " || left[end] == "\t" {
            end = left.index(after: end)
        }
        while end < left.endIndex, left[end] != " ", left[end] != "\t" {
            end = left.index(after: end)
        }
        let taken = String(left[..<end])
        passes = 0
        quietParagraph = nil
        offers[shown].left = String(left[end...])
        if offers[shown].left.isEmpty {
            offers = []
            shown = 0
            othersLaunched = false
        }
        appendToContext(taken)
        return taken
    }

    // MARK: - Model cycling, clearing, asking by hand

    /// Next model (⌃⇥). The first press starts every other model at
    /// once with exactly the primary's request; each offer appears
    /// as it arrives and becomes the shown one. Later presses cycle
    /// through what has arrived, wrapping around.
    public func nextModel() {
        normalizeOffers()
        guard offers.indices.contains(shown) else { return }
        guard !offers[shown].left.isEmpty else {
            if let valid = offers.indices.first(where: { !offers[$0].left.isEmpty }) {
                shown = valid
            }
            return
        }
        if !othersLaunched, clients.count > 1, let request = lastRequest, let anchor = anchorOfShown {
            othersLaunched = true
            launchOthers(request: request, anchor: anchor, generation: generation, manual: false)
            return
        }
        if offers.count > 1 {
            for step in 1...offers.count {
                let candidate = (shown + step) % offers.count
                if !offers[candidate].left.isEmpty {
                    shown = candidate
                    break
                }
            }
        }
    }

    /// Previous model (⌃⇧⇥): cycles through offers already arrived.
    /// It does not start the other models; the plan gives that to
    /// the first "next model" press.
    public func previousModel() {
        normalizeOffers()
        guard offers.count > 1, offers.indices.contains(shown) else { return }
        for step in 1...offers.count {
            let candidate = (shown - step + offers.count) % offers.count
            if !offers[candidate].left.isEmpty {
                shown = candidate
                break
            }
        }
    }

    /// Clear whatever is showing or in flight. Nothing is shown
    /// after this until the next context event schedules anew.
    public func clear() {
        invalidate()
        notice = nil
    }

    /// Asked by hand (⌥\\): skips the wait and the quiet rules, and
    /// the moment on/off settings, but never privacy and never a
    /// place a suggestion must not appear (heading, code, text
    /// after the cursor: the moment is `.none` and nothing is asked).
    /// A meter refusal is handed on in `notice`; automatic refusals
    /// stay silent.
    public func requestByHand() {
        notice = nil
        guard settings.isEnabled, !isComposing, let context, !clients.isEmpty else { return }
        let moment = SuggestRules.moment(before: context.before, after: context.after, shape: cachedShape, cursorLine: context.cursorLine)
        guard moment != .none else { return }
        generation += 1
        cancelTasks()
        offers = []
        shown = 0
        othersLaunched = false
        lastRequest = nil
        inFlightGeneration = nil
        inFlightAnchor = nil
        fire(context: context, generation: generation, manual: true)
    }

    // MARK: - Input method composing

    public func composingBegan() {
        isComposing = true
        invalidate()
    }

    public func composingEnded() {
        isComposing = false
        guard context != nil else { return }
        generation += 1
        scheduleAutomatic()
    }

    // MARK: - Internals: scheduling and firing

    private var anchorOfShown: String? {
        guard offers.indices.contains(shown) else { return nil }
        return offers.first?.anchorBefore
    }

    private func invalidate() {
        generation += 1
        cancelTasks()
        offers = []
        shown = 0
        othersLaunched = false
        lastRequest = nil
        inFlightGeneration = nil
        inFlightAnchor = nil
    }

    private func cancelTasks() {
        for task in tasks { task.cancel() }
        tasks = []
    }

    private func scheduleAutomatic() {
        guard settings.isEnabled, !isComposing, let context, !clients.isEmpty else { return }
        if let quietParagraph, paragraphIndex(in: context) != quietParagraph {
            passes = 0
            self.quietParagraph = nil
        }
        let moment = SuggestRules.moment(before: context.before, after: context.after, shape: cachedShape, cursorLine: context.cursorLine)
        guard moment != .none, settings.isEnabled(moment: moment) else { return }
        guard !isQuietNow else { return }
        guard privacyCheck() else { return }
        let gen = generation
        let wait = settings.waitMilliseconds
        let clock = self.clock
        let task = Task { [weak self] in
            do { try await clock.sleep(milliseconds: wait) } catch { return }
            guard let self, !Task.isCancelled, self.generation == gen,
                  self.context?.before == context.before else { return }
            self.fire(context: context, generation: gen, manual: false)
        }
        tasks = [task]
    }

    /// Send one automatic (or manual) round: privacy asked again
    /// right before sending, then the first model alone, or every
    /// model at once when the setting asks all each time.
    private func fire(context: Context, generation gen: Int, manual: Bool) {
        guard generation == gen, !clients.isEmpty else { return }
        guard privacyCheck() else { return }
        let request = SuggestRequest(
            parts: partsProvider(),
            pageBeforeCursor: context.before,
            pageCharacterLimit: settings.pageCharacterLimit
        )
        lastRequest = request
        inFlightAnchor = context.before
        inFlightGeneration = gen
        inFlightRemaining = (settings.askAllModelsEveryTime && clients.count > 1) ? clients.count : 1
        if settings.askAllModelsEveryTime, clients.count > 1 {
            othersLaunched = true
            for (index, client) in clients.enumerated() {
                launch(client: client, request: request, anchor: context.before, generation: gen, manual: manual, isFirst: index == 0)
            }
        } else {
            launch(client: clients[0], request: request, anchor: context.before, generation: gen, manual: manual, isFirst: true)
        }
    }

    private func launchOthers(request: SuggestRequest, anchor: String, generation gen: Int, manual: Bool) {
        guard privacyCheck() else { return }
        inFlightAnchor = anchor
        inFlightGeneration = gen
        inFlightRemaining = clients.count - 1
        for client in clients.dropFirst() {
            launch(client: client, request: request, anchor: anchor, generation: gen, manual: manual, isFirst: false)
        }
    }

    private func launch(client: ModelClient, request: SuggestRequest, anchor: String, generation gen: Int, manual: Bool, isFirst: Bool) {
        let clock = self.clock
        let timeoutMs = settings.responseTimeoutMilliseconds
        let maxChars = settings.maxOfferCharacters
        let blackoutCheck = self.blackoutCheck
        let task = Task { [weak self] in
            let reply: ModelReply
            do {
                reply = try await Self.withClockTimeout(milliseconds: timeoutMs, clock: clock) {
                    try await client.complete(
                        job: .suggest,
                        system: request.systemText,
                        user: request.userText,
                        timeout: TimeInterval(timeoutMs) / 1000.0
                    )
                }
            } catch let error as ModelError {
                // A meter refusal (gate) is silent automatically,
                // and handed on when asked by hand.
                guard let self else { return }
                self.noteArrival(generation: gen)
                guard self.generation == gen, manual else { return }
                switch error {
                case .gateRefused, .waitsUntil, .backgroundWaitsUntilTomorrow,
                     .tooLargeNeedsApproval, .usageStoreUnavailable:
                    self.notice = error.message
                default:
                    break
                }
                return
            } catch {
                // Cancelled or timed out: nothing to say.
                self?.noteArrival(generation: gen)
                return
            }
            guard let self else { return }
            if Task.isCancelled {
                self.noteArrival(generation: gen)
                return
            }
            self.arrive(reply: reply, anchor: anchor, maxChars: maxChars, blackoutCheck: blackoutCheck, isFirst: isFirst, generation: gen)
        }
        tasks.append(task)
    }

    /// A reply arrived: clean it, shorten it past anything already
    /// typed from the same anchor, or drop it. A late answer is
    /// dropped, never shown in a new place.
    private func arrive(
        reply: ModelReply, anchor: String, maxChars: Int,
        blackoutCheck: @Sendable (String) -> Bool, isFirst: Bool, generation gen: Int
    ) {
        guard generation == gen else { return }
        noteArrival(generation: gen)
        guard let current = context?.before, current.hasPrefix(anchor) else { return }
        guard let cleaned = SuggestCleaner.cleaned(
            reply: reply.text, before: anchor,
            maxLengthCharacters: maxChars, blackoutCheck: blackoutCheck
        ) else { return }
        let typedSuffix = current.dropFirst(anchor.count)
        guard cleaned.hasPrefix(typedSuffix) else { return }
        let left = String(cleaned.dropFirst(typedSuffix.count))
        guard !left.isEmpty else { return }
        let offer = SuggestOffer(
            model: reply.model.isEmpty ? "model" : reply.model,
            full: cleaned, left: left, callID: reply.callID, anchorBefore: anchor
        )
        if offers.isEmpty {
            offers = [offer]
            shown = 0
        } else {
            // Each offer appears as it arrives.
            offers.append(offer)
            shown = offers.count - 1
        }
    }

    /// One request of the current round finished (arrived, failed
    /// or timed out). Clears the in-flight marker at zero, so a
    /// later context event schedules afresh instead of waiting on
    /// a round that is over.
    private func noteArrival(generation gen: Int) {
        guard inFlightGeneration == gen, inFlightRemaining > 0 else { return }
        inFlightRemaining -= 1
        if inFlightRemaining == 0 {
            inFlightGeneration = nil
            inFlightAnchor = nil
        }
    }

    private struct ClockTimeout: Error, Sendable {}

    private static func withClockTimeout<T: Sendable>(
        milliseconds: Int, clock: any SuggestClock,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await clock.sleep(milliseconds: milliseconds)
                throw ClockTimeout()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    // MARK: - Internals: matching, passes, lines

    /// True when `before` is exactly where the shown offer expects
    /// the cursor (anchor plus what was typed or taken), advancing
    /// `left` first if the writer typed ahead through the offer.
    private func matchShown(before: String) -> Bool {
        guard offers.indices.contains(shown) else { return false }
        let offer = offers[shown]
        guard before.hasPrefix(offer.anchorBefore) else { return false }
        let typedPart = before.dropFirst(offer.anchorBefore.count)
        guard offer.full.hasPrefix(typedPart) else { return false }
        let consumed = offer.full.count - offer.left.count
        // Cursor moved back behind what was already typed or taken:
        // the ghost no longer continues the text at the cursor.
        guard typedPart.count >= consumed else { return false }
        if typedPart.count > consumed {
            offers[shown].left = String(offer.full.dropFirst(typedPart.count))
        }
        return true
    }

    /// Re-derive every offer's remaining text from the current
    /// cursor text, so cycling to another model after typing or
    /// taking part of one still shows only text that continues the
    /// cursor. Offers that do not continue it are emptied.
    private func normalizeOffers() {
        guard let current = context?.before else { return }
        for index in offers.indices {
            let offer = offers[index]
            guard current.hasPrefix(offer.anchorBefore) else {
                offers[index].left = ""
                continue
            }
            let typedPart = current.dropFirst(offer.anchorBefore.count)
            offers[index].left = offer.full.hasPrefix(typedPart)
                ? String(offer.full.dropFirst(typedPart.count))
                : ""
        }
    }

    private func appendToContext(_ s: String) {
        guard var context else { return }
        context.before += s
        context.document += s
        self.context = context
    }

    private func registerPass() {
        passes += 1
        if settings.quietAfterPasses > 0, passes >= settings.quietAfterPasses, let context {
            quietParagraph = paragraphIndex(in: context)
        }
    }

    private func paragraphIndex(in context: Context) -> Int {
        if let shape = cachedShape, let line = context.cursorLine {
            return shape.paragraphIndex(forLine: line)
        }
        // Fallback: blank-line-separated blocks before the cursor.
        return context.before.components(separatedBy: "\n\n").count - 1
    }

    /// The document shape plus the cursor line. Rebuilt when the
    /// document changed in a way that can move lines: a newline
    /// added or removed, the first line changed (front matter), or
    /// the cursor line's indentation class changed (indented code).
    /// A keystroke inside a line reuses the shape, whose line
    /// numbers stay valid; per-key work then reads only the current
    /// line even in a 1 MB note. `noteChanged` always rebuilds.
    @discardableResult
    private func resolvedContext(document: String, before: String, after: String, cursorLine: Int?) -> Int? {
        if cachedDocument != document {
            let reusable = cachedShape != nil
                && Self.newlineCount(document) == Self.newlineCount(cachedDocument ?? "")
                && Self.firstLine(document) == Self.firstLine(cachedDocument ?? "")
                && Self.cursorLineIndentClass(before) == Self.cursorLineIndentClass(lastBeforeForLine ?? "")
            if !reusable {
                cachedShape = SuggestNoteShape(document: document)
                lastBeforeForLine = nil
                lastCursorLine = nil
            }
            cachedDocument = document
        }
        return resolvedLine(document: document, before: before, cursorLine: cursorLine)
    }

    private static func newlineCount(_ text: String) -> Int {
        // Byte scan: 0x0A never occurs inside a multibyte UTF-8
        // sequence, so this equals the newline count.
        text.utf8.count { $0 == 0x0A }
    }

    private static func firstLine(_ text: String) -> Substring {
        text.prefix { $0 != "\n" }
    }

    /// 0 = no indent, 1 = tab or 4+ spaces (indented code class).
    private static func cursorLineIndentClass(_ before: String) -> Int {
        var idx = before.endIndex
        while idx > before.startIndex {
            let prev = before.index(before: idx)
            if before[prev] == "\n" { break }
            idx = prev
        }
        var spaces = 0
        for ch in before[idx...] {
            if ch == "\t" { return 1 }
            if ch == " " { spaces += 1; if spaces >= 4 { return 1 }; continue }
            break
        }
        return 0
    }

    private func resolvedLine(document: String, before: String, cursorLine: Int?) -> Int? {
        if let cursorLine {
            lastBeforeForLine = before
            lastCursorLine = cursorLine
            return cursorLine
        }
        if let lastBeforeForLine, let lastCursorLine, before.hasPrefix(lastBeforeForLine) {
            let extra = before.dropFirst(lastBeforeForLine.count)
            let line = lastCursorLine + extra.count { $0 == "\n" }
            self.lastBeforeForLine = before
            self.lastCursorLine = line
            return line
        }
        let line = before.count { $0 == "\n" }
        lastBeforeForLine = before
        lastCursorLine = line
        return line
    }
}

