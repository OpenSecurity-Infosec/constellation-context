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
    /// The card reaches up into the window's header, or does so no longer.
    var takesHeader: (Bool) -> Void = { _ in }
    var openSettings: () -> Void = { SettingsWindowController.shared.show(settingID: "aiModel") }
}

/// Circle part of a board or of a PDF's page and ask about it. One of these is
/// made for each ask and thrown away when it closes. It draws the loop, has
/// the part made ready, asks, shows the answer, and only when told draws the
/// answer on the board.
///
/// The four checks of the plan: the person acts on the thing itself (the
/// loop), the answer shows before it counts (nothing is on the board until
/// Draw), Esc lets go of everything, and it needs few words.
@MainActor
final class AskCircle {
    nonisolated static let privateBoard = "This board is private, so nothing was sent to the AI."
    static let unknownBoard = "Ask works on boards in your Context vault for now. This one is somewhere else, so nothing was sent."
    static let nothingThere = "There is nothing inside that circle to ask about."
    static let cannotDraw = "This board can't take the answer here. It is still shown above."

    let talk: AskTalk
    let ground: any AskGround
    private(set) var overlay: LassoOverlay?
    private(set) var host: AskHostingView?
    private(set) var lasso: Lasso?
    /// Nil until the part is ready.
    private(set) var part: AskPart?
    private var constraints: [NSLayoutConstraint] = []
    /// Where the card stands, without its shadow, and what that was chosen for.
    private(set) var place: AskPlace?
    private var placedIn: Seen?
    private var hasHeader = false {
        didSet { if hasHeader != oldValue { env.takesHeader(hasHeader) } }
    }
    private struct Seen: Equatable { let loop: NSRect, bounds: NSSize, foot: CGFloat }
    /// What the picture of the part, and what is said beside it, take of the card.
    private var partHeight = AskRooms.leastPart
    private var watch: [AnyCancellable] = []
    /// What goes besides the picture, without what it costs.
    private var line = ""
    private var leaving: [AnyCancellable] = []
    private(set) var isOpen = false
    /// Said when the card closes. Tests use it.
    var onClose: () -> Void = {}

    var model: AskBarModel { talk.model }
    var env: AskEnvironment { talk.env }
    private var container: NSView { ground.container }
    /// The part of a board. Nil for anything else.
    var region: AskRegion? { (ground as? BoardGround)?.region }

    init(on ground: any AskGround, environment: AskEnvironment) {
        self.ground = ground
        talk = AskTalk(environment: environment)
    }

    convenience init(board: OpenBoard, environment: AskEnvironment) {
        self.init(on: BoardGround(board, workspace: environment.workspace), environment: environment)
    }

    // MARK: - Starting

    /// Begins: round what is selected on the board, or a loop to draw.
    func begin() {
        guard !isOpen else { return }
        isOpen = true
        ground.begin()
        let overlay = LassoOverlay(surface: ground.surface, frame: container.bounds)
        container.addSubview(overlay, positioned: .above, relativeTo: ground.under)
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
        if let loop = ground.selected {
            overlay.show(loop)
            circled(loop)
        } else {
            takeKeyboard()
        }
    }

    /// The loop's layer gets the keys. Called again by a ground whose view
    /// comes into the window only after the ask began.
    func takeKeyboard() {
        guard isOpen, let overlay, !overlay.isFinished, let window = container.window else { return }
        window.makeFirstResponder(overlay)
        window.invalidateCursorRects(for: overlay)
        NSAccessibility.post(element: overlay, notification: .announcementRequested, userInfo: [.announcement: ground.invitation])
    }

    /// A loop round a box, with a little room.
    static func loop(round box: Rect2D, room: Double = 16) -> Lasso? {
        Lasso(points: [
            LassoPoint(x: box.minX - room, y: box.minY - room), LassoPoint(x: box.maxX + room, y: box.minY - room),
            LassoPoint(x: box.maxX + room, y: box.maxY + room), LassoPoint(x: box.minX - room, y: box.maxY + room),
        ])
    }

    /// Return with no loop drawn: all of it that can be seen.
    func circleWhatIsThere() {
        guard let loop = ground.seen else { return }
        overlay?.show(loop)
        circled(loop)
    }

    /// The loop is closed: make the part ready and show the card.
    func circled(_ lasso: Lasso) {
        self.lasso = lasso
        part = nil
        place = nil
        model.canDraw = ground.canDraw
        model.stage = .asking
        ground.prepare(lasso) { [weak self] part, line in
            guard let self, isOpen, self.lasso == lasso else { return }
            self.part = part
            model.picture = part.picture.flatMap { NSImage(data: $0.data) }
            model.partTitle = part.picture == nil ? "No picture of this part" : "This part of the \(part.what), as a picture"
            model.told = part.told
            self.line = line
            sayWhatGoes()
            if part.isEmpty, !model.isWorking { model.stage = .failed(part.told ?? Self.nothingThere, needsSettings: false) }
        }
        if part == nil { (model.partTitle, model.shapeLine, line) = ("Making this part ready…", "", "") }
        wire()
        showCard()
        watch = [
            model.$stage.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.sayWhatGoes()
                    self?.reposition()
                }
            },
            NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: container)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.reposition() } },
            model.$words.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.sayWhatGoes() } },
        ]
    }

    /// The cost grows with the question, and with the questions before it.
    private func sayWhatGoes() {
        guard let part else { return }
        let now = ground.saysTokens && !part.isEmpty ? "\(line) About \(TokenCount.shown(talk.tokens(for: part))) tokens." : line
        if model.shapeLine != now { model.shapeLine = now }
    }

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
        hosting.onSize = { [weak self] in self?.reposition() }
        hosting.sizingOptions = [.intrinsicContentSize]
        // Under the title bar the card would move down in its own view, and be higher.
        hosting.safeAreaRegions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        // Over the bar too: a card with an answer can need all of a low window.
        container.addSubview(hosting, positioned: .above, relativeTo: nil)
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

    /// Where `AskPlace` says. A card that has only grown stays where it is, if
    /// there is room for it.
    func reposition() {
        guard let host, let lasso else { return }
        let bounds = container.bounds.size
        let width = max(min(AskBarModel.width, bounds.width - 2 * AskPlace.leastMargin), 240)
        if model.width != width { model.width = width }
        let whole = AskPlace.whole(bounds)
        var size = CGSize(width: width, height: 0)
        // Twice at the most: the part is measured while there is no answer, and
        // a long sentence in it leaves less for a long question.
        for _ in 0..<2 {
            let rooms = AskRooms.fitted(in: whole.height, part: partHeight, field: model.fieldHeight, hasReply: model.hasReply, isDrawn: model.isDrawn)
            if model.rooms != rooms { model.rooms = rooms }
            size.height = max(host.fittingSize.height - 2 * Self.bleed, 150)
            guard !model.hasReply else { break }
            let part = max(AskRooms.leastPart, size.height - model.fieldShown - AskRooms.frame - AskRooms.overPart)
            if part == partHeight { break }
            partHeight = part
        }
        let loop = ground.frame(of: lasso), seen = Seen(loop: loop, bounds: bounds, foot: ground.foot)
        let room = AskPlace.room(in: bounds, for: size, head: ground.head, foot: ground.foot)
        let next: AskPlace
        if let place, seen == placedIn, let same = place.resized(to: size, room: room, whole: whole) { next = same } else {
            let things = ground.things(round: lasso)
            next = AskPlace.choose(card: size, loop: loop, circled: things.circled, others: things.others, room: room, whole: whole)
        }
        (place, placedIn) = (next, seen)
        hasHeader = next.card.minY < ground.head
        NSLayoutConstraint.deactivate(constraints)
        // Measured from the top, whichever way up the container is.
        constraints = [
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: next.card.minX - Self.bleed),
            host.topAnchor.constraint(equalTo: container.topAnchor, constant: next.card.minY - Self.bleed),
            host.widthAnchor.constraint(equalToConstant: width + 2 * Self.bleed),
        ]
        NSLayoutConstraint.activate(constraints)
    }

    // MARK: - Asking

    @discardableResult
    func switchModel() -> Bool { talk.switchModel() }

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
        // A part that isn't ready yet is made while it is sent.
        guard let lasso, part?.isEmpty != true else { return }
        talk.send(from: container.window) { [ground] in try await ground.partToSend(lasso) }
    }

    func stop() { talk.stop() }

    // MARK: - After an answer

    /// Writes the answer on the board next to the circled part, as one step
    /// that Undo takes back.
    func draw() {
        guard let text = model.finishedAnswer, model.canDraw, !model.isDrawn else { return }
        if let problem = ground.draw(text) { talk.fail(problem) } else { model.isDrawn = true }
    }

    func copy() { talk.copy() }

    /// Esc: stops what runs; otherwise lets go of everything. The board is as
    /// it was, unless the answer was drawn, which Undo takes back.
    func escape() {
        if model.isWorking { return stop() }
        close()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        talk.cancel()
        watch = []
        leaving = []
        // The keyboard goes back to the board before its views go.
        let responder = container.window?.firstResponder
        if responder === model.field || responder === overlay, let owner = ground.keyboardOwner { container.window?.makeFirstResponder(owner) }
        NSLayoutConstraint.deactivate(constraints)
        host?.removeFromSuperview()
        overlay?.removeFromSuperview()
        host = nil
        overlay = nil
        hasHeader = false
        ground.close()
        onClose()
    }
}

/// The card's view. Esc closes the ask from anywhere inside the card, also
/// when the question field no longer has the keyboard (the answer was
/// selected, or a button was pressed).
final class AskHostingView: NSHostingView<AskBarView> {
    var onEscape: () -> Void = {}
    /// Its content is higher or lower than it was: an answer, a longer
    /// question, a line on what was covered. Said once the views are built.
    var onSize: () -> Void = {}
    private var isSaying = false

    override var acceptsFirstResponder: Bool { true }

    /// The room round the card is only for its shadow. What lies under that
    /// gets the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let card = bounds.insetBy(dx: AskBarView.bleed, dy: AskBarView.bleed)
        return card.contains(convert(point, from: superview)) ? super.hitTest(point) : nil
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard !isSaying else { return }
        isSaying = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.isSaying = false
                self?.onSize()
            }
        }
    }

    override func cancelOperation(_ sender: Any?) { onEscape() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
}
