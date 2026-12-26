import AppKit
import Combine
import ContextAI
import ContextStore
import ContextVault
import InkCore
import SwiftUI

/// What a circle-and-ask needs from the window it is in. Tests bring their
/// own: a fake model, a vault in a temp folder, a private pasteboard.
@MainActor
struct AskEnvironment {
    var workspace: () -> Workspace
    var client: () -> ModelClient
    /// The models that are set up, the first being the one in use.
    var models: () -> [ModelConfig] = { [AIConfig.model] }
    var copy: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    var openSettings: () -> Void = { SettingsWindowController.shared.show(settingID: "aiModel") }
}

/// Circle part of a board and ask about it. One of these is made for each ask
/// and thrown away when it closes. It draws the loop, makes the part ready,
/// asks, shows the answer, and only when told draws the answer on the board.
///
/// The four checks of the plan: the person acts on the thing itself (the
/// loop), the answer shows before it counts (nothing is on the board until
/// Draw), Esc lets go of everything, and it needs few words.
@MainActor
final class AskCircle {
    static let privateBoard = "This board is private, so nothing was sent to the AI."
    static let unknownBoard = "Ask works on boards in your Context vault for now. This one is somewhere else, so nothing was sent."
    static let nothingThere = "There is nothing inside that circle to ask about."
    static let cannotDraw = "This board can't take the answer here. It is still shown above."

    let model = AskBarModel()
    let env: AskEnvironment
    private weak var open: OpenBoard?
    private let container: WhiteboardContainerView
    private(set) var overlay: LassoOverlay?
    private(set) var host: AskHostingView?
    private(set) var region: AskRegion?
    private(set) var lasso: Lasso?
    private var task: Task<Void, Never>?
    private var exchange: [AskTurn] = []
    private var modelIndex = 0
    private var constraints: [NSLayoutConstraint] = []
    private var watch: AnyCancellable?
    private var leaving: [AnyCancellable] = []
    private(set) var isOpen = false
    /// Said when the card closes. Tests use it.
    var onClose: () -> Void = {}

    init(board: OpenBoard, environment: AskEnvironment) {
        open = board
        container = board.container
        env = environment
    }

    private var view: WhiteboardView { container.boardView }

    // MARK: - Starting

    /// Begins: round what is selected on the board, or a loop to draw.
    func begin() {
        guard !isOpen else { return }
        isOpen = true
        view.commitTextField()
        let overlay = LassoOverlay(board: view)
        overlay.frame = container.bounds
        container.addSubview(overlay, positioned: .above, relativeTo: container.overlay)
        overlay.onCancel = { [weak self] in self?.close() }
        overlay.onCircled = { [weak self] lasso in self?.circled(lasso) }
        overlay.onCircleSeen = { [weak self] in self?.circleWhatIsThere() }
        self.overlay = overlay
        // The card goes with its board: when the board's view leaves the
        // window (another board or file was opened) the ask is over.
        leaving = [
            container.publisher(for: \.window, options: []).filter { $0 == nil }.map { _ in () }
                .receive(on: DispatchQueue.main).sink { [weak self] in
                    // Looked at again once the move is over: a view that was only re-parented has a window.
                    MainActor.assumeIsolated { if self?.container.window == nil { self?.close() } }
                },
        ]
        refreshModel()
        if !view.editor.selection.isEmpty, let bounds = view.editor.selectionBounds, let loop = Self.loop(round: bounds, room: 2) {
            overlay.show(loop)
            circled(loop)
        } else {
            container.window?.makeFirstResponder(overlay)
            overlay.window?.invalidateCursorRects(for: overlay)
            NSAccessibility.post(element: overlay, notification: .announcementRequested, userInfo: [
                .announcement: "Draw round part of the board, or press Return to circle all that you can see. Escape lets go.",
            ])
        }
    }

    /// A loop round a box, with a little room.
    static func loop(round box: Rect2D, room: Double = 16) -> Lasso? {
        Lasso(points: [
            LassoPoint(x: box.minX - room, y: box.minY - room), LassoPoint(x: box.maxX + room, y: box.minY - room),
            LassoPoint(x: box.maxX + room, y: box.maxY + room), LassoPoint(x: box.minX - room, y: box.maxY + room),
        ])
    }

    /// Return with no loop drawn: all of the board that can be seen.
    func circleWhatIsThere() {
        let editor = view.editor
        let seen = editor.camera.visibleWorldRect(screenSize: editor.viewportSize)
        guard let loop = Self.loop(round: seen, room: -2) ?? Self.loop(round: seen, room: 0) else { return }
        overlay?.show(loop)
        circled(loop)
    }

    /// The loop is closed: make the part ready and show the card.
    func circled(_ lasso: Lasso) {
        self.lasso = lasso
        let made = AskRegion.make(lasso: lasso, in: view)
        region = made
        model.picture = made.picture.flatMap { NSImage(data: $0.data) }
        model.told = made.told
        model.canDraw = canDrawBack
        let count = made.inCircle
        model.shapeLine = count == 0 ? "No shapes in it" : "Plus the \(count) shape\(count == 1 ? "" : "s") in it" + (model.canDraw ? ", so it can draw back" : "")
        model.stage = made.picture == nil && made.shapes.isEmpty ? .failed(Self.nothingThere, needsSettings: false) : .asking
        wire()
        showCard()
        watch = model.$stage.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
    }

    /// The answer can be written on this board.
    private var canDrawBack: Bool { !view.isReadOnly && !view.editor.isObsidian }

    private func wire() {
        model.onSend = { [weak self] in self?.send() }
        model.onStop = { [weak self] in self?.stop() }
        model.onDraw = { [weak self] in self?.draw() }
        model.onCopy = { [weak self] in self?.copy() }
        model.onSettings = { [weak self] in self?.env.openSettings() }
        model.onEscape = { [weak self] in self?.escape() }
        model.onSwitch = { [weak self] in self?.switchModel() ?? false }
    }

    private func showCard() {
        let hosting = AskHostingView(rootView: AskBarView(model: model))
        hosting.onEscape = { [weak self] in self?.escape() }
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting, positioned: .above, relativeTo: overlay)
        host = hosting
        reposition()
        container.layoutSubtreeIfNeeded()
        focusField()
    }

    /// The caret goes to the question at once. If the card has not been built
    /// into the window yet, it does on the next turn of the run loop.
    private func focusField() {
        guard let window = container.window else { return }
        if window.makeFirstResponder(model.field) { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, let window = self.container.window, window.firstResponder !== self.model.field else { return }
                window.makeFirstResponder(self.model.field)
            }
        }
    }

    /// Room round the card for its shadow, which the view would cut.
    private static let bleed = AskBarView.bleed

    /// Under the loop where there is room, else over it, else at the foot.
    func reposition() {
        guard let host, let lasso else { return }
        NSLayoutConstraint.deactivate(constraints)
        let bounds = container.bounds
        let width = AskBarModel.width + 2 * Self.bleed
        let height = max(host.fittingSize.height, 200)
        let loop = view.viewRect(Rect2D(x: lasso.box.minX, y: lasso.box.minY, width: lasso.box.width, height: lasso.box.height))
        let x = min(max(loop.minX - Self.bleed, 8 - Self.bleed), max(bounds.width - width - 8 + Self.bleed, 0))
        // Measured from the top, whichever way up the container is.
        var top = loop.maxY + 12 - Self.bleed
        if top + height > bounds.height {
            let above = loop.minY - 12 + Self.bleed - height
            top = above >= 0 ? above : bounds.height - height - 8 + Self.bleed
        }
        top = max(top, -Self.bleed + 8)
        constraints = [
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: x),
            host.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
            host.widthAnchor.constraint(equalToConstant: width),
        ]
        NSLayoutConstraint.activate(constraints)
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

    private func fail(_ sentence: String, needsSettings: Bool = false) {
        task = nil
        model.stage = .failed(sentence, needsSettings: needsSettings)
    }

    /// Whether this board may not go to an AI, looked at now and on the disk:
    /// where the file is, what it says, and what is beside it. A board whose
    /// place is not known is not sent: it may be a private one.
    nonisolated static func isPrivate(path: String?, in workspace: Workspace) async -> Bool {
        await Task.detached {
            guard let path, !path.isEmpty else { return true }
            let vault = workspace.vault
            let url = vault.url(forRelativePath: path)
            guard let hidden = try? vault.hiddenFromAIs(), let found = try? BoardDisk.read(url) else { return true }
            if hidden.hides(url, found.data) { return true }
            return CompanionRule(vault: vault).verdict(for: url, bytes: found.data) != .whole
        }.value
    }

    func send() {
        let question = model.words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isWorking, !question.isEmpty, let region, region.picture != nil || !region.shapes.isEmpty else { return }
        let workspace = env.workspace()
        do { _ = try workspace.vault.hiddenFromAIs() } catch { return fail(HiddenListError.messageForPerson) }
        guard let board = open, board.place != nil else { return fail(Self.unknownBoard) }
        let path = board.place?.path
        var client = env.client()
        let models = env.models()
        // Only the model and its thinking change: the endpoint and the output
        // settings stay the client's own.
        if modelIndex < models.count {
            client.config.model = models[modelIndex].model
            client.config.reasoningEffort = models[modelIndex].reasoningEffort
        }
        let request = RegionRequest(
            question: question, what: "board", picture: region.picture, shapes: region.shapes, inCircle: region.inCircle,
            earlier: exchange, notes: region.notes)
        let asker = RegionAsker(client: client, textGuard: ContextWindowController.textGuard(workspace.vault))
        let refusal: @Sendable () async -> AIActionError? = {
            await AskCircle.isPrivate(path: path, in: workspace) ? .privateNote : nil
        }
        model.stage = .working
        let relay: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.streamed(text) }
        }
        let window = LargeJobWindowBox(container.window)
        task = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                do {
                    if let reason = await refusal() { throw reason }
                    let result = try await asker.ask(request, refusal: refusal, onAnswer: relay)
                    guard !Task.isCancelled, let self else { return }
                    self.finish(result, question: question)
                } catch is CancellationError {
                    return
                } catch let error as ModelError {
                    guard !Task.isCancelled else { return }
                    if case .missingKey = error { self?.fail(error.message, needsSettings: true) } else { self?.fail(error.message) }
                } catch let error as AIActionError {
                    guard !Task.isCancelled else { return }
                    self?.fail(error == .privateNote ? AskCircle.privateBoard : error.message)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.fail("The AI request failed. Nothing was changed.")
                }
            }
        }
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
        task?.cancel()
        task = nil
        model.stage = .asking
    }

    // MARK: - After an answer

    /// Writes the answer on the board next to the circled part, as one step
    /// that Undo takes back.
    func draw() {
        guard let text = model.finishedAnswer, model.canDraw, !model.isDrawn, let region else { return }
        let editor = view.editor
        guard !view.isEditingText, !editor.isInteracting, !view.isReadOnly else { return fail(Self.cannotDraw) }
        let begun = editor.beginNewText(at: Point2D(x: region.rect.minX, y: region.rect.maxY + 30), containerID: nil)
        guard let id = begun.editingTextID else {
            editor.cancelText()
            return fail(begun.refusal ?? Self.cannotDraw)
        }
        let outcome = editor.commitText(id: id, text: AnswerText.text(text))
        guard !outcome.changedIDs.isEmpty else {
            editor.cancelText()
            return fail(Self.cannotDraw)
        }
        view.applyOutcome(outcome)
        model.isDrawn = true
    }

    func copy() {
        guard let text = model.finishedAnswer else { return }
        env.copy(text)
    }

    /// Esc: stops what runs; otherwise lets go of everything. The board is as
    /// it was, unless the answer was drawn, which Undo takes back.
    func escape() {
        if model.isWorking { return stop() }
        close()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        task?.cancel()
        task = nil
        watch = nil
        leaving = []
        // The keyboard goes back to the board before its views go.
        let responder = container.window?.firstResponder
        if responder === model.field || responder === overlay { container.window?.makeFirstResponder(view) }
        NSLayoutConstraint.deactivate(constraints)
        host?.removeFromSuperview()
        overlay?.removeFromSuperview()
        host = nil
        overlay = nil
        onClose()
    }
}

/// The card's view. Esc closes the ask from anywhere inside the card, also
/// when the question field no longer has the keyboard (the answer was
/// selected, or a button was pressed).
final class AskHostingView: NSHostingView<AskBarView> {
    var onEscape: () -> Void = {}

    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
}
