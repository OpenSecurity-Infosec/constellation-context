import AppKit
import ContextAI
import ContextDomain
import ContextStore
import ContextVault
import SwiftUI

/// What the box needs from the window it is in. The overlay and the Library
/// each bring their own; the box knows nothing else about them.
@MainActor
struct PromptEnvironment {
    var editor: OpenEditor
    var workspace: () -> Workspace
    /// The open note, when it is one of the pads' notes. Nil for anything else.
    var note: () -> (pad: Pad, id: UUID)?
    /// False while a screen of its own, such as a pack's, takes the page's
    /// place. The box would lie over its buttons.
    var hasPage: () -> Bool = { true }
    var client: () -> ModelClient
    /// For work with a job of its own in Settings → Models.
    var jobClient: (ModelJob) -> ModelClient = { AIConfig.client(for: $0) }
    /// What the features do for a few exact words.
    var commands: () -> [PromptCommand] = { [] }
    /// The models that are set up, the first being the one in use.
    var models: () -> [ModelConfig] = { [AIConfig.model] }
    /// Writes what is on the page to its file.
    var flush: () -> Void
    /// How much of the window's bottom is taken by a pill of its own.
    var takenBelow: () -> CGFloat? = { nil }
    var openSettings: () -> Void = { SettingsWindowController.shared.show(settingID: "aiModel") }
    var copy: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Something a feature does with the open note. The box starts it when just
/// these words are sent; anything else is asked as always.
struct PromptCommand {
    /// In small letters, without a full stop.
    var words: Set<String>
    var run: @MainActor (PromptBox) -> Void
}

/// Why work in the box ended with nothing done, in words for the person.
struct PromptRefusal: Error, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
}

/// The prompt box: hidden until asked for, then one line under the page. It
/// works on the selected words or the note, and the answer is a change held in
/// the page or words to read. See Docs/Design-Guide.md, "The prompt box".
@MainActor
final class PromptBox: ObservableObject {
    enum Phase: Equatable { case hidden, faint, solid }

    enum Outcome: Equatable {
        case idle
        case working
        case answer(String, isStreaming: Bool)
        /// A change is held in the page; the line says what it does.
        case held(String)
        case failed(String, needsSettings: Bool)
    }

    /// Where the box sits above the window's bottom edge: a pill's place.
    static let bottomMargin: CGFloat = 36
    /// Empty room the box's view keeps around it. Clicks there go to the page.
    static let bleed: CGFloat = 24
    static let placeholderText = "Ask, or say what to change"
    static let workingText = "Working…"

    @Published private(set) var phase: Phase = .hidden
    @Published var words = ""
    @Published private(set) var outcome: Outcome = .idle
    /// What it says it is doing while it works.
    @Published private(set) var workingLine = PromptBox.workingText
    @Published private(set) var subjectLine = ""
    @Published private(set) var alongLine: String?
    @Published var alongOn = true
    @Published private(set) var modelName = ""
    @Published private(set) var canSwitchModel = false
    @Published private(set) var fieldHeight: CGFloat = PromptTextView.lineHeight
    @Published private(set) var columnWidth: CGFloat = 640
    /// Whether the overlay draws at all. Follows `phase`, after the fade.
    private(set) var isDrawn = false

    let field = PromptTextView()
    private(set) var env: PromptEnvironment?
    private(set) weak var overlay: PromptOverlay?
    private weak var band: PromptBand?
    private var hosting: NSHostingView<PromptBoxView>?
    private var bottom: NSLayoutConstraint?
    private var centerX: NSLayoutConstraint?
    private var width: NSLayoutConstraint?

    private var task: Task<Void, Never>?
    private var isFocused = false
    private var pointerInBand = false
    private var closedByEscape = false
    private var typedInNote: NSObjectProtocol?
    private var selectionWatch: NSObjectProtocol?
    private var footWatch: NSObjectProtocol?
    private weak var watchedView: NSTextView?
    private var hideTask: Task<Void, Never>?
    private var heldFade: Task<Void, Never>?
    private var history: [String] = []
    private var historyIndex: Int?
    private var draft = ""
    private var exchange: [AskTurn] = []
    private var modelIndex = 0
    /// Where the caret was, and what had the keyboard, when the box opened.
    private var savedSelection = NSRange(location: 0, length: 0)
    /// What the last question was about.
    private(set) var lastSubject: AskSubject?
    /// The note the last answer, and the exchange behind it, belong to.
    private var answerTarget: (pad: Pad, id: UUID)?
    private var escapeMonitor: Any?

    /// Running: waiting for the model, or its answer is still coming in.
    var isWorking: Bool {
        switch outcome {
        case .working, .answer(_, isStreaming: true): true
        default: false
        }
    }
    var placeholder: String { Self.placeholderText }
    var isOpen: Bool { phase != .hidden }
    var window: NSWindow? { overlay?.window ?? env?.editor.window }
    /// The questions asked this session. Memory only: never saved, never logged.
    var earlierQuestions: [String] { history }

    init() {
        field.isRichText = false
        field.drawsBackground = false
        field.font = PromptTextView.font
        field.textColor = ContextTheme.color(.text)
        field.insertionPointColor = ContextTheme.color(.accent)
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.textContainerInset = NSSize(width: 0, height: 0)
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.lineFragmentPadding = 0
        field.setAccessibilityLabel(Self.placeholderText)
        field.setAccessibilityIdentifier("prompt.field")
        field.delegate = fieldDelegate
        field.placeholder = Self.placeholderText
        field.onSend = { [weak self] in self?.send() }
        field.onEscape = { [weak self] in self?.escape() }
        field.onEarlier = { [weak self] in self?.earlier() }
        field.onLater = { [weak self] in self?.later() }
        field.onTab = { [weak self] in self?.switchModel() ?? false }
        field.onInsert = { [weak self] in
            guard let self, case .answer(_, false) = outcome else { return false }
            insertAnswer()
            return true
        }
        field.onCopy = { [weak self] in
            guard let self, case .answer(_, false) = outcome else { return false }
            copyAnswer()
            return true
        }
        field.onFocus = { [weak self] in self?.focusChanged($0) }
        field.onHeight = { [weak self] in
            guard let self, abs(fieldHeight - $0) > 0.5 else { return }
            fieldHeight = $0
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = PromptTextView.lineHeight
        paragraph.maximumLineHeight = PromptTextView.lineHeight
        field.defaultParagraphStyle = paragraph
        field.typingAttributes = [.font: PromptTextView.font, .foregroundColor: ContextTheme.color(.text), .paragraphStyle: paragraph]
    }

    private lazy var fieldDelegate = FieldDelegate(box: self)

    private final class FieldDelegate: NSObject, NSTextViewDelegate {
        weak var box: PromptBox?
        init(box: PromptBox) { self.box = box }
        func textDidChange(_ notification: Notification) {
            guard let box, let view = notification.object as? NSTextView else { return }
            MainActor.assumeIsolated {
                if box.words != view.string { box.words = view.string }
                box.historyIndex = nil
            }
        }
    }

    // MARK: - Installing

    /// Adds the box to a window's content. Nothing is drawn until it is asked for.
    func install(in container: NSView, environment: PromptEnvironment) {
        env?.editor.held.rowsChanged = nil
        env = environment
        // The row about held changes comes and goes under the box a moment
        // after the changes do, and the box makes way for it.
        environment.editor.held.rowsChanged = { [weak self] in self?.place() }
        overlay?.removeFromSuperview()
        band?.removeFromSuperview()
        let band = PromptBand(box: self)
        band.frame = container.bounds
        band.autoresizingMask = [.width, .height]
        container.addSubview(band)
        let overlay = PromptOverlay(box: self)
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.isHidden = true
        container.addSubview(overlay)
        let hosting = NSHostingView(rootView: PromptBoxView(box: self))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(hosting)
        let bottom = hosting.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -(Self.bottomMargin - Self.bleed))
        let centerX = hosting.centerXAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 0)
        let width = hosting.widthAnchor.constraint(equalToConstant: 640)
        NSLayoutConstraint.activate([bottom, centerX, width])
        (self.bottom, self.centerX, self.width) = (bottom, centerX, width)
        (self.overlay, self.band, self.hosting) = (overlay, band, hosting)
        overlay.hosting = hosting
        refreshModel()
        watchNote()
        if let footWatch { NotificationCenter.default.removeObserver(footWatch) }
        footWatch = NotificationCenter.default.addObserver(forName: PageFoot.changed, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.noteEscape(event) == true } ? nil : event
        }
    }

    /// Esc in the note closes an answer or a message that is showing over it.
    func noteEscape(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53, !isFocused, isOpen, let view = env?.editor.view, event.window === view.window,
              view.window?.firstResponder === view, !view.hasMarkedText() else { return false }
        switch outcome {
        case .answer(_, isStreaming: false), .failed:
            outcome = .idle
            exchange = []
            settle()
            return true
        default:
            return false
        }
    }

    /// Follows the page's text view. Call again when the page gets another one.
    func watchNote() {
        typedInNote = nil
        selectionWatch = nil
        watchedView = env?.editor.view
        guard let view = env?.editor.view else { return }
        typedInNote = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteTyped() }
        }
        selectionWatch = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSubject() }
        }
    }

    /// Where the box goes, from the page it is under.
    func place() {
        guard let overlay, let width, let centerX, let bottom else { return }
        let view = env?.editor.view
        var frame = overlay.bounds
        if let scroll = view?.enclosingScrollView, scroll.window != nil { frame = overlay.convert(scroll.bounds, from: scroll) }
        let page = CanvasTypography.page(width: frame.width, height: overlay.bounds.height, textSize: ContextSettings.shared.fontSize, columnRatio: view?.look.columnRatio ?? CanvasTypography.columnWidthRatio)
        let column = max(240, page.column)
        var lift: CGFloat = Self.bottomMargin
        if view?.vimStatus.mode != nil { lift = VimLine.height + 8 }
        if let taken = env?.takenBelow() { lift = taken }
        if let held = env?.editor.held, held.rows > 0 { lift += held.room + 8 }
        if columnWidth != column { columnWidth = column }
        if width.constant != column + 2 * Self.bleed { width.constant = column + 2 * Self.bleed }
        let x = frame.midX
        if centerX.constant != x { centerX.constant = x }
        if bottom.constant != -(lift - Self.bleed) { bottom.constant = -(lift - Self.bleed) }
        overlay.bandHeight = lift + 72
    }

    // MARK: - Opening and closing

    /// ⌘J: the box is solid and has the caret, at once.
    @discardableResult
    func open() -> Bool {
        guard let env, let view = env.editor.view, let window = view.window else {
            NSSound.beep()
            return false
        }
        if watchedView !== view { watchNote() }
        // What else is at the foot of the page is in the same place. This gives the page the keyboard back.
        for part in view.extensions where part.isAtFoot { part.stepAside() }
        if !isFocused { savedSelection = view.selectedRange() }
        closedByEscape = false
        refreshModel()
        refreshSubject()
        refreshAlong()
        hideTask?.cancel()
        setDrawn(true)
        phase = .solid
        place()
        overlay?.layoutSubtreeIfNeeded()
        window.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        return true
    }

    /// Esc: stops what is running; otherwise closes the box, and the caret goes
    /// back where it was, with the selection it had. The words stay for next time.
    func escape() {
        if isWorking { return stop() }
        close()
    }

    func close() {
        task?.cancel()
        task = nil
        heldFade?.cancel()
        outcome = .idle
        field.isEditable = true
        exchange = []
        closedByEscape = true
        givePageTheKeyboard()
        settle()
    }

    /// With the selection it had.
    private func givePageTheKeyboard() {
        guard let view = env?.editor.view, let window = view.window, isFocused || window.firstResponder === field else { return }
        window.makeFirstResponder(view)
        view.setSelectedRange(clamped(savedSelection, in: view))
    }

    func stop() {
        guard isWorking else { return }
        task?.cancel()
        task = nil
        outcome = .idle
        field.isEditable = true
        settle()
    }

    private func clamped(_ range: NSRange, in view: NSTextView) -> NSRange {
        let length = (view.string as NSString).length
        let location = min(range.location, length)
        return NSRange(location: location, length: min(range.length, length - location))
    }

    private func focusChanged(_ focused: Bool) {
        isFocused = focused
        if focused { closedByEscape = false }
        settle()
    }

    /// The pointer moved in or out of the bottom band.
    func pointer(inBand: Bool) {
        if watchedView !== env?.editor.view { watchNote() }
        let inBand = inBand && hasPage
        guard pointerInBand != inBand else { return }
        pointerInBand = inBand
        settle()
    }

    private var hasPage: Bool { env?.hasPage() ?? true }
    private var isFootTaken: Bool { env?.editor.view?.extensions.contains { $0.isAtFoot } ?? false }

    /// A pack took the page's place, or the page is back.
    func pageChanged() {
        if !hasPage {
            pointerInBand = false
            if isFocused { window?.makeFirstResponder(nil) }
        }
        settle()
    }

    /// The person typed in the note: the faint box goes, unless words are in it.
    func noteTyped() {
        pointerInBand = false
        if isFocused { return }
        switch outcome {
        case .held, .failed, .answer(_, isStreaming: false): outcome = .idle
        default: break
        }
        settle()
    }

    /// Chooses what shows: solid with the keyboard; faint while the pointer is
    /// in the band or words or an answer wait; nothing otherwise. While a lens
    /// is held, or an offer waits, its row is there instead, and what waits
    /// comes back after it.
    private func settle() {
        env?.editor.view?.isPromptWaiting = isFocused || outcome != .idle || !words.isEmpty && !closedByEscape
        let next: Phase
        if isFocused {
            next = .solid
        } else if hasPage, !isFootTaken, outcome != .idle || (!words.isEmpty && !closedByEscape) || (pointerInBand && !closedByEscape) {
            next = .faint
        } else {
            next = .hidden
        }
        if next == .hidden {
            guard phase != .hidden else { return }
            phase = .hidden
            hideTask?.cancel()
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            hideTask = Task { @MainActor [weak self] in
                if !reduce { try? await Task.sleep(for: .milliseconds(260)) }
                guard !Task.isCancelled, let self, phase == .hidden else { return }
                setDrawn(false)
            }
        } else {
            hideTask?.cancel()
            if !isDrawn { setDrawn(true) }
            place()
            if phase != next { phase = next }
        }
    }

    private func setDrawn(_ drawn: Bool) {
        isDrawn = drawn
        overlay?.isHidden = !drawn
    }

    // MARK: - Subject

    private func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// What the next question is about: the words selected, else the note.
    func captureSubject() -> AskSubject? {
        guard let env else { return nil }
        guard let view = env.editor.view, view.window != nil else { return AskSubject(kind: .note, text: LineEndings.plain(env.editor.text)) }
        let ns = view.string as NSString
        let range = clamped(view.selectedRange(), in: view)
        if range.length > 0 {
            let selected = ns.substring(with: range)
            if !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return AskSubject(kind: .selection, text: selected) }
        }
        return AskSubject(kind: .note, text: LineEndings.plain(env.editor.text))
    }

    func refreshSubject() {
        guard let env else { return }
        dropIfNoteMoved()
        // While the box has the keyboard the page's selection is what it was.
        if let view = env.editor.view, view.selectedRange().length > 0, let subject = captureSubject(), subject.kind == .selection {
            let count = wordCount(subject.text)
            subjectLine = count == 1 ? "1 word selected" : "\(count) words selected"
        } else {
            subjectLine = ""
        }
    }

    /// The note on the page is not the one the answer was for: the answer is
    /// dropped, with the exchange behind it, and the person is told.
    @discardableResult
    func dropIfNoteMoved() -> Bool {
        guard let target = answerTarget, let now = env?.note(), now.pad != target.pad || now.id != target.id else { return false }
        answerTarget = nil
        exchange = []
        switch outcome {
        case .answer(_, isStreaming: false), .held:
            outcome = .failed("You are in another note now, so the answer was not inserted. Ask again here.", needsSettings: false)
            settle()
        default: break
        }
        return true
    }

    /// A project's own notes are the Markdown and text files in its `docs/`.
    struct Along: Sendable {
        var url: URL
        var title: String
        var text: String
    }

    nonisolated static let maxAlongFiles = 20
    nonisolated static let maxAlongBytes = 120_000

    /// Whether a project has notes that may go along. Only the folder is listed.
    func refreshAlong() {
        guard let env, let note = env.note(), case .project(let name) = note.pad else { alongLine = nil; return }
        let count = Self.alongFiles(project: name, vault: env.workspace().vault).count
        alongLine = count == 0 ? nil : (count == 1 ? "With 1 other note of \(name)" : "With \(count) other notes of \(name)")
    }

    nonisolated static func alongFiles(project name: String, vault: BaseVault) -> [URL] {
        let files = ProjectFiles(vault: vault, name: name).documents().filter { ["md", "markdown", "txt"].contains($0.pathExtension.lowercased()) }
        return Array(files.prefix(maxAlongFiles))
    }

    /// The project's notes that may go along, each asked about now: read here,
    /// so one made private a moment ago, or with parts left out, stays at home.
    nonisolated static func readAlong(project name: String, vault: BaseVault) -> [Along] {
        guard let hidden = try? vault.hiddenFromAIs() else { return [] }
        let rule = CompanionRule(vault: vault)
        var out: [Along] = []
        for url in alongFiles(project: name, vault: vault) {
            guard let data = try? Data(contentsOf: url), data.count <= maxAlongBytes, let text = String(data: data, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !hidden.hides(url, data), rule.verdict(for: url, bytes: data) == .whole, !hidden.hides(text: text),
                  // A pack marked Client data never goes along unasked.
                  PackManifest.mayOpen(text, ai: nil)
            else { continue }
            out.append(Along(url: url, title: String(url.deletingPathExtension().lastPathComponent.prefix(80)), text: text))
        }
        return out
    }

    // MARK: - Models

    func refreshModel() {
        guard let env else { return }
        let models = env.models()
        modelIndex = models.isEmpty ? 0 : min(modelIndex, models.count - 1)
        modelName = models.isEmpty ? "" : models[modelIndex].model
        canSwitchModel = models.count > 1
    }

    /// ⇥ goes to the next model that is set up; with one, it does nothing.
    @discardableResult
    func switchModel() -> Bool {
        guard let env else { return false }
        let models = env.models()
        guard models.count > 1 else { return false }
        modelIndex = (modelIndex + 1) % models.count
        refreshModel()
        return true
    }

    // MARK: - Earlier questions

    private func earlier() {
        guard !history.isEmpty else { return }
        if historyIndex == nil { draft = words }
        let next = (historyIndex ?? history.count) - 1
        guard next >= 0 else { return }
        historyIndex = next
        words = history[next]
        field.string = words
        field.measure()
    }

    private func later() {
        guard let index = historyIndex else { return }
        if index + 1 < history.count {
            historyIndex = index + 1
            words = history[index + 1]
        } else {
            historyIndex = nil
            words = draft
        }
        field.string = words
        field.measure()
    }

    // MARK: - Asking

    private func fail(_ message: String, needsSettings: Bool = false) {
        task = nil
        outcome = .failed(message, needsSettings: needsSettings)
        field.isEditable = true
        settle()
    }

    func send() {
        guard let env, !isWorking else { return }
        let question = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let plain = question.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!… "))
        if let command = env.commands().first(where: { $0.words.contains(plain) }) {
            if history.last != question { history.append(question) }
            historyIndex = nil
            clearWords()
            givePageTheKeyboard()
            return command.run(self)
        }
        guard let target = env.note() else { return fail("Ask works on notes in your Context pads for now.") }
        env.editor.commitComposition()
        env.flush()
        guard let subject = captureSubject() else { return }
        guard !subject.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fail("This note is empty.") }
        // The whole note counts, also when only some words of it are selected.
        guard PackManifest.mayOpen(env.editor.text, ai: nil) else { return fail(AIActionError.clientData.message) }
        let workspace = env.workspace()
        do { _ = try workspace.vault.hiddenFromAIs() } catch { return fail(HiddenListError.messageForPerson) }
        let project: String? = alongOn ? { if case .project(let name) = target.pad { name } else { nil } }() : nil
        let models = env.models()
        var client = env.client()
        if modelIndex < models.count { client.config = models[modelIndex] }
        if let kept = answerTarget, kept.pad != target.pad || kept.id != target.id { exchange = [] }
        answerTarget = target
        let earlier = exchange
        let canChange = Self.canHold(target, workspace)
        lastSubject = subject
        let asker = NoteAsker(client: client, textGuard: ContextWindowController.textGuard(workspace.vault))
        let vault = workspace.vault
        let sentAlong = AlongSet()
        let refusal: @Sendable () async -> AIActionError? = {
            if let why = await ContextWindowController.whyKept(target.pad, target.id, in: workspace) { return why }
            let sent = sentAlong.urls
            if let project, !sent.isEmpty {
                let now = await Task.detached { Set(Self.readAlong(project: project, vault: vault).map(\.url)) }.value
                if !sent.isSubset(of: now) { return .privateProject }
            }
            return nil
        }
        if history.last != question { history.append(question) }
        historyIndex = nil
        begin(Self.workingText)
        let askWindow = LargeJobWindowBox(window)
        let relay: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.streamed(text) }
        }
        task = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(askWindow) {
                do {
                    // The project's notes are read off the main thread.
                    let along = if let project { await Task.detached { Self.readAlong(project: project, vault: vault) }.value } else { [Along]() }
                    sentAlong.set(Set(along.map(\.url)))
                    let request = AskRequest(
                        question: question, subject: subject, along: along.map { AskAlong(title: $0.title, text: $0.text) },
                        earlier: earlier, canChange: canChange)
                    let result = try await asker.ask(request, noteID: target.id, refusal: refusal, onAnswer: relay)
                    guard !Task.isCancelled, let self else { return }
                    self.finish(result, question: question, target: target)
                } catch { self?.failed(error) }
            }
        }
    }

    private func begin(_ line: String) {
        workingLine = line
        outcome = .working
        field.isEditable = false
        heldFade?.cancel()
        settle()
    }

    /// Runs a feature's work on the open note: the box says `line`, has the
    /// Stop, and says what went wrong. It doesn't take the keyboard. What comes
    /// of it is held in the page, so there is nothing to say when it is done.
    func run(_ line: String, _ work: @escaping @MainActor (PromptEnvironment) async throws -> Void) {
        guard let env, !isWorking else { return NSSound.beep() }
        exchange = []
        answerTarget = nil
        begin(line)
        let askWindow = LargeJobWindowBox(window)
        task = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(askWindow) {
                do {
                    try await work(env)
                    if !Task.isCancelled { self?.finished() }
                } catch { self?.failed(error) }
            }
        }
    }

    private func finished() {
        task = nil
        outcome = .idle
        field.isEditable = true
        settle()
    }

    private func failed(_ error: any Error) {
        guard !(error is CancellationError), !Task.isCancelled else { return }
        switch error {
        case ModelError.missingKey: fail(ModelError.missingKey.message, needsSettings: true)
        case let error as ModelError: fail(error.message)
        case let error as AIActionError: fail(error.message)
        case let error as PromptRefusal: fail(error.message)
        default: fail("The AI request failed. Nothing was changed.")
        }
    }

    /// The answer so far, while it comes.
    private func streamed(_ text: String) {
        // A piece that arrives after the answer is whole, or after Stop, is old.
        guard task != nil else { return }
        switch outcome {
        case .working, .answer(_, isStreaming: true): outcome = .answer(text, isStreaming: true)
        default: break
        }
    }

    private func finish(_ result: AskResult, question: String, target: (pad: Pad, id: UUID)) {
        task = nil
        field.isEditable = true
        switch result.reply {
        case .answer(let text):
            remember(question, text)
            outcome = .answer(text, isStreaming: false)
            clearWords()
        case .change(let summary, let changes):
            switch holdChange(summary: summary, changes: changes, question: question, target: target, model: result.model) {
            case .success:
                remember(question, summary)
                outcome = .held(summary.isEmpty ? "Changes are held in the page." : summary)
                clearWords()
                fadeHeld()
            case .failure(let message):
                return fail(message)
            }
        }
        settle()
    }

    private func remember(_ question: String, _ answer: String) {
        exchange.append(AskTurn(question: question, answer: answer))
        exchange = Array(exchange.suffix(AskRequest.maxEarlier))
    }

    private func clearWords() {
        words = ""
        field.string = ""
        field.measure()
    }

    private func fadeHeld() {
        heldFade?.cancel()
        heldFade = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, case .held = outcome else { return }
            outcome = .idle
            settle()
        }
    }

    // MARK: - What a reply may do

    /// Whether this note is a file in the base vault that can hold changes.
    static func canHold(_ target: (pad: Pad, id: UUID), _ workspace: Workspace) -> Bool {
        workspace.turnPath(of: workspace.store(for: target.pad).file(id: target.id)?.url) != nil
    }

    enum Held: Equatable { case success, failure(String) }

    /// Holds the changes in the vault, where the page shows them with Keep and
    /// Undo. Nothing is written to the note itself.
    func holdChange(summary: String, changes: [AskChange], question: String, target: (pad: Pad, id: UUID), model: String) -> Held {
        guard let env else { return .failure("This note can't take changes here.") }
        env.flush()
        let workspace = env.workspace()
        guard let url = workspace.store(for: target.pad).file(id: target.id)?.url, let path = workspace.turnPath(of: url),
              let data = try? Data(contentsOf: url)
        else { return .failure("This note can't take changes here. Nothing was changed.") }
        let agent = AgentName.clean(model) ?? "AI"
        let request = AgentEditRequest(
            path: path, base: NoteVersion.of(data),
            changes: changes.map { AgentReplacement(find: $0.find, replace: $0.replace, why: $0.why) },
            turn: "ask-" + UUID().uuidString, agent: agent, asked: question, did: summary.isEmpty ? nil : summary)
        do {
            _ = try workspace.apply(.agent(.edit(request, saving: .hold)))
        } catch let error as AgentEditError {
            return .failure(Self.sentence(error, selection: lastSubject?.kind == .selection))
        } catch {
            return .failure("The change could not be held. Nothing was changed.")
        }
        env.editor.notes.held.refresh()
        return .success
    }

    static func sentence(_ error: AgentEditError, selection: Bool = false) -> String {
        switch error {
        case .foundSeveral where selection:
            "Some of the selected words also appear elsewhere in the note, so the change was not held. Select a little more around them and ask again. Nothing was changed."
        case .foundSeveral:
            "Some of those words appear more than once in the note, so the change was not held. Select the part you mean, or ask with more of the words. Nothing was changed."
        case .notFound, .stale, .changesOverlap:
            "The note changed while the AI was working, so its change no longer fits. Nothing was changed. Ask again."
        case .wouldShowSecret:
            "That change would have shown a hidden password. Nothing was changed."
        case .noSuchNote: "This note can't take changes. Nothing was changed."
        case .readOnly: "This note is read only. Nothing was changed."
        default: "The change could not be held. Nothing was changed."
        }
    }

    // MARK: - After an answer

    /// Puts the answer at the caret, or below the selection, as one undo step.
    func insertAnswer() {
        if dropIfNoteMoved() { return }
        guard case .answer(let text, false) = outcome, let view = env?.editor.view, let window = view.window else { return }
        let ns = view.string as NSString
        let selection = clamped(savedSelectionIfBoxHasKeys(view), in: view)
        var at = selection.location
        var insert = text
        if selection.length > 0 {
            let line = ns.lineRange(for: selection)
            at = NSMaxRange(line)
            let endsLine = at > 0 && ns.substring(with: NSRange(location: at - 1, length: 1)) == "\n"
            insert = (endsLine ? "" : "\n") + "\n" + text + "\n"
        }
        let range = NSRange(location: at, length: 0)
        window.makeFirstResponder(view)
        if view.shouldChangeText(in: range, replacementString: insert) {
            view.replaceCharacters(in: range, with: insert)
            view.didChangeText()
            view.undoManager?.setActionName("Insert answer")
            WriterLedger.shared.wrote(text, in: nil)
            view.setSelectedRange(NSRange(location: at + (insert as NSString).length, length: 0))
        }
        outcome = .idle
        exchange = []
        closedByEscape = true
        settle()
    }

    private func savedSelectionIfBoxHasKeys(_ view: NSTextView) -> NSRange {
        isFocused ? savedSelection : view.selectedRange()
    }

    func copyAnswer() {
        guard case .answer(let text, _) = outcome else { return }
        env?.copy(text)
    }

    func dismissOutcome() {
        if case .working = outcome { return }
        outcome = .idle
        settle()
    }

    func openSettings() { env?.openSettings() }

    /// Cancels what runs; for a window that closes.
    func tearDown() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        if let footWatch { NotificationCenter.default.removeObserver(footWatch) }
        footWatch = nil
        task?.cancel()
        task = nil
    }
}

/// The project notes that went with a question, for the check just before sending.
final class AlongSet: @unchecked Sendable {
    private let lock = NSLock()
    private var all = Set<URL>()
    var urls: Set<URL> { lock.withLock { all } }
    func set(_ urls: Set<URL>) { lock.withLock { all = urls } }
}

/// Draws nothing. Wakes the box when the pointer is in the bottom band.
@MainActor
final class PromptBand: NSView {
    private weak var box: PromptBox?
    private var tracking: NSTrackingArea?

    init(box: PromptBox) {
        self.box = box
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { report(event) }
    override func mouseEntered(with event: NSEvent) { report(event) }
    override func mouseExited(with event: NSEvent) { box?.pointer(inBand: false) }

    private func report(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let fromBottom = isFlipped ? bounds.height - point.y : point.y
        box?.pointer(inBand: fromBottom <= (box?.overlay?.bandHeight ?? 108))
    }
}

/// Holds the box over the page. It passes every click that is not on the box.
@MainActor
final class PromptOverlay: NSView {
    private weak var box: PromptBox?
    var hosting: NSView?
    /// How high the band is, from the bottom edge.
    var bandHeight: CGFloat = 108

    init(box: PromptBox) {
        self.box = box
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let hosting else { return nil }
        let local = convert(point, from: superview)
        guard hosting.frame.insetBy(dx: PromptBox.bleed, dy: PromptBox.bleed).contains(local) else { return nil }
        return hosting.hitTest(local)
    }

    override func layout() {
        super.layout()
        box?.place()
    }
}
