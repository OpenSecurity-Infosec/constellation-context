import AppKit
import ContextDomain
import Foundation

/// What was answered with "Not now", for the rest of the day. In memory: it
/// holds words of the notes, and those are written nowhere else.
@MainActor
final class TwiceRefusals {
    /// All pages of the app share one, so a second window doesn't ask again.
    static let shared = TwiceRefusals()
    private var all: [(refusal: TwiceRefusal, day: Date)] = []
    private let calendar: Calendar

    init(calendar: Calendar = .current) { self.calendar = calendar }

    func refuse(_ refusal: TwiceRefusal, at now: Date) { all = all.filter { $0.day == calendar.startOfDay(for: now) } + [(refusal, calendar.startOfDay(for: now))] }

    func today(_ now: Date) -> [TwiceRefusal] { all.filter { $0.day == calendar.startOfDay(for: now) }.map(\.refusal) }
}

/// What the offer needs from the rest of the app; tests pass their own.
@MainActor
struct TwiceEnvironment {
    var refusals: TwiceRefusals = .shared
    /// The key that takes any suggestion, from Settings → Keys.
    var takeKey: () -> KeyChord = { WriterKeys(ContextSettings.shared.general).takeAll }
    /// How long nothing is typed before the page is looked at.
    var rest: Duration = .milliseconds(600)
    /// A key pressed this soon after the offer came up was meant for the page.
    var grace: TimeInterval = 0.35
    var now: () -> Date = { Date() }

    static var live: TwiceEnvironment { TwiceEnvironment() }
}

/// Do it twice, and the page offers to do the rest (board 28). It remembers
/// the few lines the person changed last, in memory and only while the page is
/// open, and looks for a rule in them when the typing stops. There is no model
/// in it, so nothing leaves the Mac.
///
/// Nothing on the page changes before the person says so: the offer is drawn
/// over it. Taking it is one step for ⌘Z.
@MainActor
final class TwiceExtension: EditorExtension {
    private let environment: TwiceEnvironment
    private weak var textView: ContextTextView?
    private weak var scroll: NSScrollView?
    private var layer: PageLayer?
    private var canvas: TwiceCanvas?
    private(set) var overlay: TwiceOverlay?
    let model = TwiceBarModel()

    private(set) var history = HandHistory()
    /// Counts the page's changes, so an answer for an older text is dropped.
    private var version = 0
    /// What is shown now, and the lines it is about.
    private(set) var offer: TwiceOffer? { didSet { if (offer == nil) != (oldValue == nil) { NotificationCenter.default.post(name: PageFoot.changed, object: nil) } } }
    private var lines: [NSRange] = []
    /// The changes it came from.
    private var changes: [LineChange] = []
    private var shownAt: TimeInterval = 0
    /// Offers the person wrote on past, on this page.
    private var passed: [TwiceRefusal] = []

    /// The person changed something, and nobody has looked at it yet.
    private var isWaiting = false
    private var due = ContinuousClock.now
    private var resting: Task<Void, Never>?
    private var looking: Task<Void, Never>?
    private var scrolling: NSObjectProtocol?
    private var windowWatch: NSKeyValueObservation?
    private var footWatch: NSObjectProtocol?
    /// How often the page was read, for the tests.
    private(set) var reads = 0
    /// A look at the page is due or under way.
    var isBusy: Bool { resting != nil || looks > 0 }
    private var looks = 0

    init(_ environment: TwiceEnvironment = .live) { self.environment = environment }

    isolated deinit {
        resting?.cancel()
        looking?.cancel()
        for watch in [scrolling, footWatch].compactMap({ $0 }) { NotificationCenter.default.removeObserver(watch) }
    }

    func install(textView: ContextTextView, scroll: NSScrollView) {
        (self.textView, self.scroll) = (textView, scroll)
        let layer = PageLayer(over: textView), canvas = TwiceCanvas(over: textView)
        layer.addSubview(canvas)
        (self.layer, self.canvas) = (layer, canvas)
        canvas.isCovered = { [weak self] in self?.isCovered($0) ?? false }
        model.take = { [weak self] in self?.take() }
        model.refuse = { [weak self] in self?.refuse() }
        footWatch = NotificationCenter.default.addObserver(forName: PageFoot.changed, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.footChanged() }
        }
    }

    // MARK: - What the page tells it

    /// At every key, so there is next to nothing in it.
    func textChanged(edit: TextEdit, by source: HandHistory.Source) {
        guard let view = textView, view.stylesAsMarkdown, let text = view.textStorage?.mutableString else { return }
        version += 1
        var shift = 0
        let edits = edit.changes.map { change in
            defer { shift += change.growth }
            return HandEdit(at: change.at + shift, old: change.old, new: change.new)
        }
        history.follow(edits, by: source, in: text)
        switch source {
        case .hand:
            // Whoever sees the offer and writes on somewhere else has passed it.
            if let offer, !edit.changes.allSatisfy({ change in lines.contains { change.at >= $0.location && change.end <= NSMaxRange($0) } }) { passed.append(TwiceRefusal(offer.rule, after: self.changes)) }
            hide()
            arm()
        case .step:
            hide()
            disarm()
        case .other:
            // Also when the page is being looked at: that answer is for the
            // text before this.
            let wasAt = isWaiting || offer != nil || looks > 0
            hide()
            if wasAt { arm() }
        }
    }

    /// Another note, or this one read again: what is known is about other words.
    func textReplaced() {
        version += 1
        hide()
        disarm()
        history.forget()
        passed = []
    }

    func selectionChanged(_ range: NSRange) {
        if offer != nil {
            stayOrGo()
            // The caret is drawn with the words of its line.
            if offer != nil {
                canvas?.place()
                showKey()
            }
        } else if isWaiting { arm() }
    }

    func styling(storage: NSTextStorage, lines: NSRange?) { if offer != nil { stayOrGo() } }

    func laidOut() {
        guard offer != nil, let view = textView else { return }
        guard mayStay(view) else {
            // Not inside the layout: the bar is a view of its own.
            return RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.stayOrGo() } }
        }
        refresh()
    }

    // MARK: - When to look

    private func arm() {
        isWaiting = true
        due = .now + environment.rest
        guard resting == nil else { return }
        resting = Task { [weak self] in
            while !Task.isCancelled, let due = self?.due, due > .now { try? await Task.sleep(until: due, clock: .continuous) }
            guard !Task.isCancelled, let self else { return }
            self.resting = nil
            look()
        }
    }

    private func disarm() {
        isWaiting = false
        resting?.cancel()
        looking?.cancel()
        (resting, looking) = (nil, nil)
    }

    /// Whether anything may come up here now. Not while the person is in the
    /// middle of something, and not beside anything else that waits for them.
    private func mayOffer(_ view: ContextTextView) -> Bool {
        guard view.stylesAsMarkdown, view.isEditable, let window = view.window, window.isVisible, window.firstResponder === view, let text = view.textStorage?.mutableString else { return false }
        return mayStay(view) && !view.isMouseBusy && view.vim?.isMidCommand != true && !WriterExtension.isOnToken(in: text, caret: view.selectedRange().location)
    }

    private func mayStay(_ view: ContextTextView) -> Bool { !view.hasMarkedText() && view.held == nil && !view.isPromptWaiting && view.heldPage?.openEditor.hasCard != true && !view.hasOffer(besides: self) }

    /// Something else came to the foot of the page, or went from it.
    private func footChanged() {
        if offer != nil { stayOrGo() } else if isWaiting { arm() }
    }

    private func stayOrGo() {
        guard let view = textView, !mayStay(view) else { return }
        hide()
        isWaiting = true
    }

    private func look() {
        guard isWaiting, let view = textView, mayOffer(view), let text = view.textStorage?.mutableString else { return }
        isWaiting = false
        let changes = history.changes(in: text), mine = version
        guard !changes.isEmpty else { return }
        looking?.cancel()
        looks += 1
        let refused = refused
        looking = Task { [weak self] in
            defer { self?.looks -= 1 }
            let rules = await Self.aside { () -> [TwiceRule] in
                let rules = Twice.rules(in: changes)
                return rules.contains { rule in refused.contains { $0.covers(rule, after: changes) } } ? [] : rules
            }
            guard !Task.isCancelled, let self, version == mine, !rules.isEmpty, let page = textView?.page else { return }
            // Only now, and seldom, is the page itself read, and not here.
            reads += 1
            let found = await Self.aside { () -> TwiceOffer? in
                // Letters of its own: the page's string may belong to AppKit.
                let page = TwicePage(String(decoding: Array(page.utf8), as: UTF8.self))
                return rules.lazy.compactMap { Twice.offer($0, after: changes, in: page) }.first
            }
            guard !Task.isCancelled, version == mine, let found, let view = textView else { return }
            // Sent away in another window in the meantime.
            guard self.refused.count == refused.count else { return arm() }
            guard mayOffer(view) else { return isWaiting = true }
            show(found, after: changes, in: view)
        }
    }

    /// Work off the main thread that ends when nobody waits for it any more.
    nonisolated static func aside<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let task = Task.detached { work() }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private var refused: [TwiceRefusal] { passed + environment.refusals.today(environment.now()) }

    // MARK: - The offer

    private func show(_ found: TwiceOffer, after changes: [LineChange], in view: ContextTextView) {
        guard let scroll, let text = view.textStorage?.mutableString else { return }
        offer = found
        self.changes = changes
        shownAt = ProcessInfo.processInfo.systemUptime
        // What another part has on its way must not come up beside it.
        for part in view.extensions where part !== self { part.stepAside() }
        lines = (found.done.map(\.range) + found.places.map(\.range) + found.unsure.map(\.range)).map { text.lineRange(for: $0) }
        model.question = TwiceWording.question(found)
        model.button = TwiceWording.button(found)
        showKey()
        let overlay = TwiceOverlay(frame: scroll.bounds, model: model)
        self.overlay = overlay
        scroll.addSubview(overlay, positioned: .above, relativeTo: nil)
        canvas?.show(found)
        refresh()
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // The hotkey hides the window; it opens ready to type again.
        windowWatch = view.window?.observe(\.isVisible) { [weak self] window, _ in
            MainActor.assumeIsolated { if !window.isVisible { self?.stepAside() } }
        }
        let rest = TwiceWording.rest(unsure: found.unsure.count, outOfSight: 0)
        say([model.question, rest.isEmpty ? nil : rest + ".", model.spokenKey.isEmpty ? "The button does it, Escape leaves it." : "\(model.spokenKey) does it, Escape leaves it."].compactMap { $0 }.joined(separator: " "))
    }

    /// Everything goes; the page is as it always was.
    private func hide() {
        guard offer != nil else { return }
        if let scrolling { NotificationCenter.default.removeObserver(scrolling) }
        (scrolling, windowWatch) = (nil, nil)
        overlay?.removeFromSuperview()
        overlay = nil
        canvas?.show(nil)
        (lines, changes) = ([], [])
        offer = nil
    }

    /// In its place again, after the page was scrolled or laid out.
    private func refresh() {
        guard let offer, let view = textView, let scroll else { return }
        canvas?.place()
        let rest = TwiceWording.rest(unsure: offer.unsure.count, outOfSight: canvas?.outOfSight ?? 0)
        if model.rest != rest { model.rest = rest; overlay?.needsLayout = true }
        // With Vim on the page ends above its line, and the bar with it.
        overlay?.lift = scroll.contentInsets.bottom + (view.vimStatus.mode == nil ? PromptBox.bottomMargin : 8)
    }

    /// The new words that are drawn over the page, for the tests.
    var drawn: [String] { canvas?.drawn ?? [] }

    private func isCovered(_ place: Int) -> Bool {
        guard let part = textView?.extensions.lazy.compactMap({ $0 as? NoteTableExtension }).first else { return false }
        if let header = part.parts.header, !part.now.header, NSLocationInRange(place, header) { return true }
        return part.parts.tables.enumerated().contains { part.tables.indices.contains($0) && !part.now.tables.contains($0) && NSLocationInRange(place, $1.lines) }
    }

    /// Does the rest: every place at once, one step for ⌘Z.
    func take() {
        guard let offer, let view = textView, let text = view.textStorage?.mutableString else { return }
        // Letter by letter what was looked at, or nothing at all.
        guard offer.places.allSatisfy({ NSMaxRange($0.range) <= text.length && text.substring(with: $0.range).utf16.elementsEqual($0.old.utf16) }) else { return stepAside() }
        let edit = TextEdit(changes: offer.places.map { TextEdit.Change(at: $0.range.location, old: Array($0.old.utf16), new: Array($0.new.utf16)) })
        hide()
        view.window?.makeFirstResponder(view)
        // The page may have been brought up to date first: then it is looked
        // at again, and says what holds now.
        guard view.change(edit, named: "Do the Rest") else { return arm() }
        disarm()
        history.forget()
        say("\(TwiceWording.number(offer.places.count).capitalized) changed. Undo takes them back.")
    }

    /// "Not now": not again today, on any page.
    func refuse() {
        guard let offer else { return }
        environment.refusals.refuse(TwiceRefusal(offer.rule, after: changes), at: environment.now())
        hide()
        disarm()
        if let view = textView { view.window?.makeFirstResponder(view) }
    }

    private func say(_ words: String) {
        guard let window = textView?.window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    // MARK: - Keys

    var isOffering: Bool { offer != nil }
    var isAtFoot: Bool { offer != nil }
    var comesBeforeVim: Bool { offer != nil }

    /// Something else opens here. That is no answer: it may come back.
    func stepAside() {
        guard offer != nil else { return }
        hide()
        isWaiting = true
    }

    /// ⇥ goes to the next cell of a table, and moves a line of a list in.
    /// Whoever is there and has just changed two of them means that, and not a
    /// yes; the button is still there. On a line the offer is about ⇥ takes it.
    private var isKeyThePages: Bool {
        guard let view = textView, let text = view.textStorage?.mutableString, environment.takeKey() == KeyChord(key: "tab"), view.vim.map({ $0.engine.mode == .insert }) ?? true else { return false }
        let caret = view.selectedRange()
        guard caret.length == 0 else { return false }
        if view.quiet.tables.cell(from: caret.location, forward: true) != nil { return true }
        let line = text.lineRange(for: caret)
        return !lines.contains { $0.location == line.location } && ContextTextView.isListLine(text.substring(with: line))
    }

    /// The button names the key only where the key does it.
    private func showKey() {
        let key = isKeyThePages ? nil : environment.takeKey()
        guard model.key != key?.display ?? "" || model.spokenKey != key?.spoken ?? "" else { return }
        (model.key, model.spokenKey) = (key?.display ?? "", key?.spoken ?? "")
        overlay?.needsLayout = true
    }

    func keyDown(_ event: NSEvent) -> Bool {
        guard offer != nil, !event.isARepeat, KeyChord(event: event) == environment.takeKey(), !isKeyThePages, event.timestamp - shownAt >= environment.grace else { return false }
        take()
        return true
    }

    /// In Vim's Insert mode the same key leaves that mode, and means no more.
    func escape() -> Bool {
        guard offer != nil, textView?.vim.map({ $0.engine.mode == .normal && !$0.isMidCommand }) ?? true else { return false }
        refuse()
        return true
    }
}
