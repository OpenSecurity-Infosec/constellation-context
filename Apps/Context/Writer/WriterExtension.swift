import AppKit
import ContextAI
import ContextDomain
import ContextMeter
import ContextVault
import Foundation

/// What the writer needs from the rest of the app. The live one reads the
/// real settings and Keychain; tests pass their own.
@MainActor
struct WriterEnvironment {
    var settings: () -> ContextSettings
    var hasKey: () -> Bool
    /// The client for the suggest job, made the way the app makes them.
    var baseClient: () -> ModelClient
    var markOutcome: (UUID, SuggestionOutcome) -> Void
    var clock: any SuggestClock = SystemSuggestClock()
    /// How the page finds its note, its file and its vault.
    var privacy: (ContextTextView) -> WriterPrivacy

    private static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    }

    static var live: WriterEnvironment {
        WriterEnvironment(
            settings: { ContextSettings.shared },
            // Tests never touch the Keychain.
            hasKey: { Self.isTesting ? false : KeychainSecretStore().secret(for: AIConfig.keyAccount) != nil },
            baseClient: { AIConfig.client(for: .suggest) },
            markOutcome: { id, outcome in Task { await UsageMetering.recorder.markOutcome(callID: id, outcome: outcome) } },
            privacy: { view in WriterExtension.privacy(for: view) })
    }
}

/// The writer on one page (boards 37 and 38): faded words after the caret,
/// taken with ⇥ or ⌥→, models with ⌃⇥, put away with Esc. It draws on the
/// page layer and never changes the text until a suggestion is taken, and
/// then by one undoable insert.
@MainActor
final class WriterExtension: EditorExtension {
    private let environment: WriterEnvironment
    private weak var textView: ContextTextView?
    private var layer: PageLayer?
    let ghost = GhostView()
    let strip = WriterStrip()
    private var privacy: WriterPrivacy?
    private(set) var suggester: Suggester?
    private var general: GeneralSettings?
    private var keys: WriterKeys?
    private var signature: Signature?
    private var keyCheck: (at: Date, has: Bool)?
    private var monitor = MonitorBox()
    private var frameWatch: NSObjectProtocol?
    private var settingsWatch = WatchBox()
    /// The call that was on the page and was neither taken nor passed yet.
    private var lastShown: SuggestShown?
    private var taken = Set<UUID>()
    private var reserved: (height: CGFloat, line: Int)?
    /// Styling set the paragraphs plain: room is made again on the next draw.
    private var roomLost = false
    /// Counts the text's changes, so what is worked out from the text is kept
    /// until the next one.
    private var textVersion = 0
    private var fenceCache: (version: Int, length: Int, caret: Int, inFence: Bool)?
    /// The window and the system's prediction were changed by the writer.
    private var tookOver = false

    private struct Signature: Equatable {
        var writing: WritingSettings
        var models: ModelsSettings
        var aiModel: String?
        var aiBaseURL: String?
        var hasKey: Bool
    }

    /// Posted after a change in Settings, so an open page follows it at once
    /// and not at its next key.
    nonisolated static let settingsChanged = Notification.Name("ContextWriterSettingsChanged")

    init(_ environment: WriterEnvironment = .live) { self.environment = environment }

    // MARK: - Setting up

    func install(textView: ContextTextView, scroll: NSScrollView) {
        self.textView = textView
        let layer = PageLayer(over: textView)
        self.layer = layer
        layer.addSubview(ghost)
        layer.addSubview(strip)
        ghost.isHidden = true
        strip.onTake = { [weak self] in self?.perform(.takeAll) }
        strip.onNext = { [weak self] in self?.perform(.nextModel) }
        strip.onChoose = { [weak self] model in self?.suggester?.show(model: model); self?.render() }
        privacy = environment.privacy(textView)
        // Esc goes to the page before Vim has it: clear the suggestion there,
        // and in Vim let the same press go on to Normal.
        let before = textView.onEscape
        textView.onEscape = { [weak self] in
            // The suggestion first: one press puts it away, and a panel
            // stays for the next one.
            if self?.escape() == true { return true }
            return before?() ?? false
        }
        frameWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: textView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
        textView.postsFrameChangedNotifications = true
        // Vim takes its keys before an extension is asked, and ⇥ must reach
        // a suggestion first, so in Vim a monitor sees the key first.
        monitor.token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.preempt(event) ?? false } ? nil : event
        }
        settingsWatch.token = NotificationCenter.default.addObserver(forName: Self.settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.followSettings() }
        }
        sync()
    }

    /// Stops what the old settings started: the wait, the request on its way
    /// and the faded words. A click in Settings asks for nothing by itself, so
    /// the page stays quiet until the next key. Changed keys drop nothing.
    private func followSettings() {
        let before = suggester
        sync()
        guard suggester !== before else { return }
        suggester?.clear()
        render()
    }

    // MARK: - What the page tells it

    func textChanged(edit: TextEdit) {
        textVersion += 1
        privacy?.textChanged()
        sync()
    }

    func selectionChanged(_ range: NSRange) { sync() }

    func styling(storage: NSTextStorage, lines: NSRange?) {
        layer?.forgetReserved()
        reserved = nil
        roomLost = true
        render()
    }

    func keyDown(_ event: NSEvent) -> Bool { handle(event) }

    /// Before Vim: only when Vim is on, and only the keys it would eat.
    func preempt(_ event: NSEvent) -> Bool {
        guard let view = textView, view.vim != nil, event.window === view.window, view.window?.firstResponder === view,
              !view.hasMarkedText() else { return false }
        return handle(event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let view = textView, !view.hasMarkedText() else { return false }
        sync()
        guard let keys, let key = keys.key(for: event, showing: suggester?.shown != nil) else { return false }
        // Esc is the page's own `onEscape`, which also sees it in Vim.
        guard key != .clear else { return false }
        return perform(key)
    }

    @discardableResult
    private func perform(_ key: WriterKey) -> Bool {
        guard let suggester, isOn else { return false }
        switch key {
        case .takeAll:
            guard let shown = suggester.shown else { return false }
            // Before the suggester lets go of it: it is taken, not passed.
            taken.insert(shown.callID)
            guard let text = suggester.takeAll() else { taken.remove(shown.callID); return false }
            take(text, of: shown)
        case .takeWord:
            guard let shown = suggester.shown else { return false }
            taken.insert(shown.callID)
            guard let text = suggester.takeWord() else { taken.remove(shown.callID); return false }
            take(text, of: shown)
        case .nextModel:
            guard suggester.nextModel() else { return false }
        case .previousModel:
            guard suggester.previousModel() else { return false }
        case .suggestNow:
            suggester.askByHand()
        case .clear:
            suggester.clear()
        }
        render()
        return true
    }

    /// Esc: true when the press was used up here.
    private func escape() -> Bool {
        guard let suggester, suggester.shown != nil else { return false }
        suggester.clear()
        render()
        // In Vim the same press goes on to Normal.
        return textView?.vim == nil
    }

    /// One undo step: the earlier text comes back with one ⌘Z.
    private func take(_ text: String, of shown: SuggestShown) {
        guard let view = textView, !text.isEmpty else { return }
        // In Vim's Insert mode the page keeps one step open for everything
        // typed since `i`: close it, so the suggestion is a step alone.
        view.closeUndoStep()
        view.breakUndoCoalescing()
        view.insertText(text, replacementRange: view.selectedRange())
        view.nameLastStep("Suggestion")
        view.closeUndoStep()
        view.breakUndoCoalescing()
        environment.markOutcome(shown.callID, .taken)
        // `update` reports the rest of the line, or nothing.
        sync()
    }

    // MARK: - Keeping the suggester current

    private var isOn: Bool { signature.map { WriterSettingsMap.isOn($0.writing, hasKey: $0.hasKey) } ?? false }

    private func currentKeyState() -> Bool {
        let now = Date()
        if let keyCheck, now.timeIntervalSince(keyCheck.at) < 5 { return keyCheck.has }
        let has = environment.hasKey()
        keyCheck = (now, has)
        return has
    }

    private func sync() {
        guard let view = textView, let storage = view.textStorage else { return }
        let s = environment.settings()
        if s.general != general {
            general = s.general
            let changed = WriterKeys(s.general)
            keys = changed
            strip.setKeys(take: changed.takeAll, next: changed.nextModel)
        }
        let next = Signature(
            writing: s.writing, models: s.models, aiModel: s.aiModel, aiBaseURL: s.aiBaseURL, hasKey: currentKeyState())
        if next != signature { rebuild(next) }
        guard let suggester, isOn else {
            // Put back what was taken over, once; a writer that is off
            // changes nothing.
            if tookOver {
                view.inlinePredictionType = .default
                tookOver = false
            }
            return render()
        }
        view.window?.tabbingMode = .disallowed
        view.inlinePredictionType = .no
        tookOver = true
        // Not in Vim's Normal mode, not on a `::` token, not in a code fence.
        if let vim = view.vim, vim.engine.mode != .insert { suggester.close(); return render() }
        if Self.isOnToken(in: storage.mutableString, caret: view.selectedRange().location)
            || isInFence(storage, caret: view.selectedRange().location) {
            suggester.close()
            return render()
        }
        suggester.update(text: storage.mutableString, selection: view.selectedRange(), isComposing: view.hasMarkedText())
    }

    private func rebuild(_ next: Signature) {
        signature = next
        suggester?.close()
        suggester = nil
        guard WriterSettingsMap.isOn(next.writing, hasKey: next.hasKey), let privacy else { return }
        let models = WriterSettingsMap.models(next.writing, pinned: next.aiModel)
        let base = environment.baseClient()
        let clients = WriterClients.make(models: models, base: base)
        let suggester = Suggester(
            clients: clients, settings: WriterSettingsMap.suggest(from: next.writing, effort: base.config.reasoningEffort), clock: environment.clock,
            mayRead: { privacy.mayRead() },
            // The switch too: whatever turned it off, nothing leaves after.
            mayReadAtSend: { [environment] in environment.settings().writing.on && privacy.mayReadNow() },
            isBlackedOut: { BlackOut.holdsMark($0) },
            parts: { [writing = next.writing] in WriterSettingsMap.parts(from: writing) })
        suggester.onChange = { [weak self] in self?.render() }
        self.suggester = suggester
    }

    // MARK: - Drawing

    func render() {
        guard let view = textView, let layer, let suggester, isOn, let shown = suggester.shown,
              privacy?.mayRead() == true, view.window != nil, !view.hasMarkedText(),
              view.selectedRange().length == 0 else { return hide() }
        let caret = view.selectedRange().location
        guard let window = view.window else { return hide() }
        let onScreen = view.firstRect(forCharacterRange: NSRange(location: caret, length: 0), actualRange: nil)
        let inWindow = window.convertFromScreen(onScreen)
        let box = view.convert(inWindow, from: nil)
        guard box.height > 0, box.minX.isFinite, box.minY.isFinite else { return hide() }
        let column = view.textContainerOrigin.x
        let width = max(80, (view.textContainer?.size.width ?? view.bounds.width - 2 * column))
        let attributes = caret > 0 ? view.textStorage?.attributes(at: min(caret, max(0, (view.textStorage?.length ?? 1) - 1)), effectiveRange: nil) : nil
        ghost.font = (attributes?[.font] as? NSFont) ?? view.font ?? ContextTheme.bodyFont
        ghost.paragraph = (attributes?[.paragraphStyle] as? NSParagraphStyle) ?? .default
        ghost.color = Self.ghostColor()
        ghost.firstIndent = max(0, box.minX - column)
        ghost.text = shown.text
        let height = max(box.height, ghost.height(forWidth: width))
        ghost.frame = NSRect(x: column, y: box.minY, width: width, height: height)
        ghost.isHidden = false
        ghost.setAccessibilityValue(shown.text)

        let choices = suggester.choices
        var extra = height - box.height
        if choices.count > 1 {
            strip.show(choices.map { ($0.model, $0.seconds, $0.isShown) })
            strip.frame = NSRect(x: column, y: box.minY + height + WriterStrip.gap, width: width, height: WriterStrip.height)
            strip.needsLayout = true
            extra += WriterStrip.gap + WriterStrip.height + WriterStrip.gap
        } else {
            strip.isHidden = true
        }
        makeRoom(extra, atCaret: caret, in: view, layer: layer)
        lastShown = shown
    }

    private func hide() {
        ghost.isHidden = true
        strip.isHidden = true
        ghost.text = ""
        if let reserved, let layer { layer.reserveHeight(0, belowLine: reserved.line) }
        reserved = nil
        outcome()
    }

    /// Room under the caret's paragraph for what is taller than its line.
    /// The last paragraph has nothing under it to cover.
    private func makeRoom(_ height: CGFloat, atCaret caret: Int, in view: ContextTextView, layer: PageLayer) {
        guard let storage = view.textStorage, storage.length > 0 else { return }
        let text = storage.mutableString
        let line = text.lineRange(for: NSRange(location: min(caret, text.length - 1), length: 0))
        let isLast = NSMaxRange(line) >= text.length
        let wanted = isLast || height <= 0 ? 0 : ceil(height)
        if let reserved, reserved.height == wanted, reserved.line == line.location, !roomLost { return }
        roomLost = false
        if let old = reserved, old.line != line.location { layer.reserveHeight(0, belowLine: old.line) }
        layer.reserveHeight(wanted, belowLine: line.location)
        reserved = wanted > 0 ? (wanted, line.location) : nil
    }

    /// A call that left the page without being taken was passed.
    private func outcome() {
        guard let last = lastShown, suggester?.shown == nil else { return }
        if !taken.contains(last.callID) { environment.markOutcome(last.callID, .passed) }
        lastShown = nil
    }

    /// Faded, not dimmed: a blue-gray between the accent and soft text, so a
    /// paragraph that is only out of focus never looks like a suggestion.
    static func ghostColor() -> NSColor {
        ContextTheme.color(.accent).blended(withFraction: 0.5, of: ContextTheme.color(.textSoft)) ?? ContextTheme.color(.accent)
    }

    // MARK: - Where it keeps quiet

    static func isOnToken(in text: NSString, caret: Int) -> Bool {
        guard caret <= text.length else { return false }
        let range = text.lineRange(for: NSRange(location: caret, length: 0))
        let line = text.substring(with: range)
        guard let index = Range(NSRange(location: caret - range.location, length: 0), in: line)?.lowerBound else { return false }
        return SlashCommand.token(at: line.distance(from: line.startIndex, to: index), in: line) != nil
    }

    /// `isInFence` for the page, worked out once for each text and caret.
    private func isInFence(_ storage: NSTextStorage, caret: Int) -> Bool {
        let text = storage.mutableString
        if let c = fenceCache, c.version == textVersion, c.length == text.length, c.caret == caret { return c.inFence }
        let result = Self.isInFence(text, caret: caret)
        fenceCache = (textVersion, text.length, caret, result)
        return result
    }

    /// Inside a fenced code block, ``` or ~~~, as Markdown has it: up to
    /// three spaces before the fence, and a fence closes with the same mark,
    /// at least as long, and nothing after it.
    static func isInFence(_ text: NSString, caret: Int) -> Bool {
        let end = min(caret, text.length)
        var open: (mark: unichar, length: Int)?
        var at = 0
        while at < end {
            let line = text.lineRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(line)
            var i = line.location
            let stop = NSMaxRange(line)
            while i < stop, i - line.location < 3, text.character(at: i) == 0x20 { i += 1 }
            guard i < stop else { continue }
            let mark = text.character(at: i)
            guard mark == 0x60 || mark == 0x7E else { continue }
            var run = 0
            while i + run < stop, text.character(at: i + run) == mark { run += 1 }
            guard run >= 3 else { continue }
            if let current = open {
                guard mark == current.mark, run >= current.length else { continue }
                var rest = i + run
                while rest < stop, [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: rest)) { rest += 1 }
                if rest == stop { open = nil }
            } else {
                open = (mark, run)
            }
        }
        return open != nil
    }

    // MARK: - The note behind a page

    static func privacy(for view: ContextTextView) -> WriterPrivacy {
        func editor() -> OpenEditor? { view.heldPage?.openEditor }
        return WriterPrivacy(.init(
            text: { [weak view] in view?.textStorage?.string },
            file: { editor().flatMap { e in e.note.flatMap { e.notes.url(of: $0) } } },
            vault: { editor()?.notes.workspace().vault },
            hasNote: { editor()?.note != nil }))
    }
}

/// Stops listening when the page goes.
private final class WatchBox: @unchecked Sendable {
    var token: NSObjectProtocol?
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

/// Takes its monitor away when the page goes.
private final class MonitorBox: @unchecked Sendable {
    var token: Any?
    deinit { if let token { NSEvent.removeMonitor(token) } }
}
