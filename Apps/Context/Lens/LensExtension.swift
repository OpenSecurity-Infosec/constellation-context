import AppKit
import ContextAI
import ContextDomain
import ContextStore
import ContextVault
import Foundation

/// What a lens needs from the rest of the app. The live one reads the real
/// settings and Keychain; tests pass their own.
@MainActor
struct LensEnvironment {
    var hasKey: () -> Bool
    /// The client for the lens job, made the way the app makes them: with the
    /// meter's gate and sink in it.
    var client: () -> ModelClient
    /// The model's name, which answers are kept under.
    var model: () -> String
    /// The most tokens one request may use, from Settings → Models.
    var maxTokens: () -> Int? = { ContextSettings.shared.models.resolved(ModelJob.lens.rawValue)?.maxTokens }
    /// How the page finds its note, its file and its vault.
    var privacy: (ContextTextView) -> WriterPrivacy
    var cache: LensCache = .shared
    /// How long the lens has to lie still before anything is asked, in seconds.
    var rest: TimeInterval = 0.35

    static var live: LensEnvironment {
        LensEnvironment(
            hasKey: WriterEnvironment.live.hasKey, client: { AIConfig.client(for: .lens) },
            model: { AIConfig.jobConfig(for: .lens, settings: ContextSettings.shared).config.model },
            privacy: { WriterExtension.privacy(for: $0) })
    }
}

/// A lens held over the page (board 25): what lies under it shows another way,
/// in the same place. It is only ever drawn over the page. Nothing here writes
/// to the text, its attributes or its layout, so the page can't change.
///
/// It looks at the few lines under it and at no others, so it moves as easily
/// over a very long note. What a model has to work out is asked for once the
/// lens lies still, only for those lines, and is kept.
@MainActor
final class LensExtension: EditorExtension {
    static let hint = "Drag it anywhere. The page underneath never changes."

    /// One passage under the lens.
    struct Spot {
        var index: Int?
        var fragment: NSTextLayoutFragment
        /// In the text view.
        var frame: NSRect
        /// Of its first line, in the text view.
        var baseline: CGFloat
        var lines: Int
        var sight: LensSight
    }

    private let environment: LensEnvironment
    private weak var textView: ContextTextView?
    private weak var scroll: NSScrollView?
    private var privacy: WriterPrivacy?
    private(set) var overlay: LensOverlay?
    let model = LensBarModel()

    private var note: LibraryItemID?
    /// Counts the texts, so that what was read of an older one is not used.
    private var version = 0
    private(set) var ground: LensGround?
    /// The version `ground` was read from.
    private var groundVersion = -1
    private var reading: Task<Void, Never>?
    private var resting: Timer?
    private var rereading: Timer?
    private(set) var isResting = false
    private var asking: [String: Task<Void, Never>] = [:]
    private var pending: Set<String> = []
    private var failure: String?
    private var hasMoved = false
    private var drawings: [String: LensDrawing?] = [:]
    private var drawnFor = ""
    private var columns: [Int: [CGFloat]] = [:]
    private var watches: [NSObjectProtocol] = []
    private var lastSaid = ""
    /// How often the whole text was read, for the tests.
    private(set) var reads = 0

    init(_ environment: LensEnvironment = .live) { self.environment = environment }

    var isOpen: Bool { overlay != nil }
    var lens: Lens { model.chosen }

    func install(textView: ContextTextView, scroll: NSScrollView) {
        (self.textView, self.scroll) = (textView, scroll)
        privacy = environment.privacy(textView)
        model.choose = { [weak self] in self?.choose($0) }
    }

    // MARK: - Opening and closing

    /// What it gives back says why the lens can't be held here.
    @discardableResult
    func toggle() -> String? {
        if isOpen { close(); return nil }
        return open()
    }

    @discardableResult
    func open() -> String? {
        guard !isOpen else { return nil }
        guard let view = textView, let scroll, view.stylesAsMarkdown, let id = noteID else { return "A lens works on a note. Open one and try again." }
        if case .note(.clipboard, _) = id { return "A lens works on notes, not on what you copied." }
        guard view.string.contains(where: { !$0.isWhitespace }) else { return "This note is empty." }
        // One thing at a time lies over the page.
        for part in view.extensions where part !== self { _ = part.escape() }
        note = id
        (hasMoved, failure, lastSaid) = (false, nil, "")
        let overlay = LensOverlay(frame: scroll.bounds, model: model)
        self.overlay = overlay
        scroll.addSubview(overlay, positioned: .above, relativeTo: nil)
        let glass = overlay.glass
        glass.frame = startingPlace(in: scroll)
        glass.name = lens.name
        glass.drawing = { [weak self] _ in self?.draw() }
        glass.onDrag = { [weak self] in self?.move(by: $0) }
        glass.onArrow = { [weak self] in self?.arrow($0, $1, isFar: $2) }
        glass.onNextLens = { [weak self] in self?.nextLens($0) }
        glass.onAskAgain = { [weak self] in self?.rested() }
        glass.onClose = { [weak self] in self?.close() }
        glass.spoken = { [weak self] in self?.spoken ?? "" }
        overlay.onResize = { [weak self] in self?.resized() }
        overlay.foot = scroll.contentInsets.bottom
        scroll.contentView.postsBoundsChangedNotifications = true
        watches = [
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.moved() }
            },
        ]
        // A page of a usual length is read before the lens shows.
        if (view.textStorage?.length ?? 0) < 150_000, let text = view.textStorage?.string {
            ground = LensGround(text: text, titlesFirstLine: view.titlesFirstLine)
            groundVersion = version
            reads += 1
        }
        read()
        settleOnALine(glass)
        view.window?.makeFirstResponder(glass)
        moved()
        return nil
    }

    /// Everything goes; the page is as it always was.
    func close() {
        guard let overlay else { return }
        self.overlay = nil
        let window = overlay.window, hadKeys = (window?.firstResponder as? NSView)?.isDescendant(of: overlay) == true
        for watch in watches { NotificationCenter.default.removeObserver(watch) }
        watches = []
        reading?.cancel()
        resting?.invalidate()
        rereading?.invalidate()
        for task in asking.values { task.cancel() }
        (asking, pending, ground, groundVersion, note, isResting) = ([:], [], nil, -1, nil, false)
        (drawings, columns) = ([:], [:])
        overlay.removeFromSuperview()
        if hadKeys, let textView { window?.makeFirstResponder(textView) }
    }

    /// The width of the page's column and 32 points on each side, with room
    /// for four lines, a little above the middle.
    private func startingPlace(in scroll: NSScrollView) -> NSRect {
        let size = scroll.bounds.size, line = StretchText.line + ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing
        let wide = min((column?.width ?? 640) + 64, size.width - 16), tall = min((line * 4 + 8).rounded(), max(80, size.height * 0.5))
        return NSRect(x: ((size.width - wide) / 2).rounded(), y: (size.height * 0.408).rounded(), width: wide, height: tall)
    }

    /// It opens between two lines, not across one.
    private func settleOnALine(_ glass: LensGlass) {
        guard let view = textView, let first = spots().first, first.lines == 1 else { return }
        let frame = glass.convert(first.frame, from: view), edge = -frame.minY < frame.maxY ? frame.minY : frame.maxY
        guard abs(edge) < 40 else { return }
        glass.setFrameOrigin(NSPoint(x: glass.frame.minX, y: max(8, (glass.frame.minY + edge - 5).rounded())))
    }

    // MARK: - Moving

    /// The page's column, in the text view's numbers.
    private var column: NSRect? {
        guard let view = textView, let width = view.textContainer?.size.width, width > 40, width < 10_000 else { return nil }
        return NSRect(x: view.textContainerOrigin.x, y: 0, width: width, height: view.bounds.height)
    }

    func move(by delta: CGSize) {
        guard let glass = overlay?.glass else { return }
        move(to: NSPoint(x: glass.frame.minX + delta.width, y: glass.frame.minY + delta.height))
    }

    /// Never so far out that it can't be got hold of again.
    func move(to origin: NSPoint) {
        guard let overlay else { return }
        let glass = overlay.glass, size = glass.frame.size, keep: CGFloat = 60
        let place = NSPoint(
            x: min(max(origin.x, keep - size.width), overlay.bounds.width - keep).rounded(), y: min(max(origin.y, 0), max(0, overlay.bounds.height - keep)).rounded())
        guard glass.frame.origin != place else { return }
        glass.setFrameOrigin(place)
        overlay.window?.invalidateCursorRects(for: glass)
        hasMoved = true
        moved()
    }

    /// A line at a time, or as far as the lens is tall. At the edge of the
    /// window the page goes on under it instead.
    func arrow(_ x: Int, _ y: Int, isFar: Bool) {
        guard let overlay, let clip = scroll?.contentView else { return }
        let glass = overlay.glass.frame
        if x != 0 { move(by: CGSize(width: CGFloat(x) * (isFar ? 120 : 24), height: 0)) }
        guard y != 0 else { return }
        let step = CGFloat(y) * (isFar ? glass.height - 20 : StretchText.line + ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing)
        let foot = overlay.bar.frame.minY + LensBar.bleed, target = glass.minY + step
        let place = min(max(target, 8), max(8, foot - glass.height - 8)), rest = target - place
        hasMoved = true
        move(to: NSPoint(x: glass.minX, y: place))
        guard abs(rest) >= 1 else { return }
        let to = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + rest), size: clip.bounds.size)).origin
        if abs(to.y - clip.bounds.minY) >= 1 {
            clip.scroll(to: to)
            scroll?.reflectScrolledClipView(clip)
        } else {
            // The page has no more: the last lines are reached all the same.
            move(to: NSPoint(x: glass.minX, y: target))
        }
    }

    private func resized() {
        guard let overlay, let scroll else { return }
        let place = startingPlace(in: scroll), glass = overlay.glass
        overlay.foot = scroll.contentInsets.bottom
        if glass.frame.size != place.size { glass.setFrameSize(place.size) }
        if glass.frame.minX != place.minX || glass.frame.maxY > overlay.bounds.height {
            glass.setFrameOrigin(NSPoint(x: hasMoved ? min(glass.frame.minX, overlay.bounds.width - 60) : place.minX, y: min(glass.frame.minY, max(0, overlay.bounds.height - place.height))))
        }
        moved()
    }

    /// The lens or the page under it moved. Nothing is asked until both lie
    /// still.
    private func moved() {
        guard let overlay else { return }
        isResting = false
        resting?.invalidate()
        let timer = Timer(timeInterval: environment.rest, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.rested() }
        }
        RunLoop.main.add(timer, forMode: .common)
        resting = timer
        overlay.glass.redraw()
    }

    private func rested() {
        guard isOpen else { return }
        resting?.invalidate()
        isResting = true
        failure = nil
        ask()
        say()
    }

    func choose(_ lens: Lens) {
        guard model.lenses.contains(lens), lens != model.chosen else { return }
        model.chosen = lens
        overlay?.glass.name = lens.name
        drawings = [:]
        failure = nil
        moved()
        say()
        if let glass = overlay?.glass { glass.window?.makeFirstResponder(glass) }
    }

    private func nextLens(_ by: Int) {
        guard let at = model.lenses.firstIndex(of: lens) else { return }
        choose(model.lenses[(at + by + model.lenses.count) % model.lenses.count])
    }

    // MARK: - What the page tells it

    func textChanged(edit: TextEdit) {
        version += 1
        privacy?.textChanged()
        guard isOpen else { return }
        overlay?.glass.redraw()
        // Typing goes first: the page is read again when it pauses.
        rereading?.invalidate()
        let timer = Timer(timeInterval: environment.rest, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.read() } }
        RunLoop.main.add(timer, forMode: .common)
        rereading = timer
    }

    func styling(storage: NSTextStorage, lines: NSRange?) {
        if lines == nil {
            version += 1
            privacy?.textChanged()
        }
        guard isOpen else { return }
        // Another note came in: the lens was held over the one before.
        guard noteID == note else { return close() }
        drawings = [:]
        columns = [:]
        overlay?.glass.redraw()
        if lines == nil { read() }
    }

    func laidOut() { overlay?.glass.redraw() }

    func escape() -> Bool {
        guard isOpen else { return false }
        close()
        return true
    }

    // MARK: - Reading the page

    private var noteID: LibraryItemID? { textView?.heldPage?.openEditor.note }
    private var workspace: Workspace? { textView?.heldPage?.openEditor.notes.workspace() }
    private var file: URL? {
        guard let editor = textView?.heldPage?.openEditor, let note = editor.note else { return nil }
        return editor.notes.url(of: note)
    }

    /// All the lens has to know of the page, off the main thread.
    private func read() {
        guard isOpen, let view = textView, let text = view.textStorage?.string else { return }
        reading?.cancel()
        let mine = version, titled = view.titlesFirstLine, file = file, workspace = workspace
        // A copy of its own: the storage's string goes on changing.
        let copy = String(decoding: Array(text.utf8), as: UTF8.self)
        reads += 1
        reading = Task { [weak self] in
            let ground = await Task.detached(priority: .userInitiated) { LensGround.full(copy, titlesFirstLine: titled, file: file, workspace: workspace) }.value
            guard let self, !Task.isCancelled, isOpen, version == mine else { return }
            (self.ground, groundVersion) = (ground, mine)
            drawings = [:]
            columns = [:]
            overlay?.glass.redraw()
            if isResting { ask() }
            say()
        }
    }

    /// What was read, if it is of the text that is there now.
    private var now: LensGround? { groundVersion == version ? ground : nil }

    // MARK: - What lies under it

    /// The passages under the lens, top to bottom. Has only their own lines
    /// laid out, and those are on the screen anyway.
    func spots() -> [Spot] {
        guard let glass = overlay?.glass, let view = textView, let layout = view.textLayoutManager, let content = view.textContentStorage else { return [] }
        let origin = view.textContainerOrigin, rect = view.convert(glass.bounds, from: glass)
        let seen = rect.intersection(view.visibleRect)
        guard !seen.isEmpty else { return [] }
        let start = layout.textLayoutFragment(for: CGPoint(x: 1, y: max(0, seen.minY - origin.y)))?.rangeInElement.location ?? layout.documentRange.location
        var out: [Spot] = []
        layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            guard frame.minY < seen.maxY else { return false }
            guard frame.maxY > seen.minY, let first = fragment.textLineFragments.first else { return true }
            let place = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let index = now?.page.index(at: place)
            out.append(Spot(
                index: index, fragment: fragment, frame: frame, baseline: frame.minY + first.typographicBounds.minY + first.glyphOrigin.y,
                lines: max(1, fragment.textLineFragments.count { $0.characterRange.length > 0 }), sight: sight(index)))
            return out.count < 200
        }
        return out
    }

    private func key(_ passage: LensPassage) -> String { lens.key(passage, model: environment.model()) }

    func sight(_ index: Int?) -> LensSight {
        guard let ground = now else { return lens.isForOthers ? .bars : .page(isQuiet: true) }
        // An empty line.
        guard let index, let text = textView?.textStorage?.mutableString else { return .page(isQuiet: true) }
        let passage = ground.page.passages[index]
        switch lens {
        case .changed: return ground.changed(index, in: text).map(LensSight.reading) ?? .page(isQuiet: true)
        case .source: return ground.source(index, in: text).map(LensSight.reading) ?? .page(isQuiet: true)
        case .risky:
            if passage.isForSelf { return .reading(.remarked(passage, "A note to yourself.")) }
            if passage.kind == .comment { return .reading(.remarked(passage, "A comment that is still in the file.")) }
            if ground.secrets.contains(index) { return .reading(.remarked(passage, "Holds a password or key.")) }
        default:
            if passage.isForSelf || passage.kind == .comment { return .leftOut("Left out: a note to yourself") }
            if passage.kind == .properties { return .leftOut("Left out: the note’s properties") }
            if ground.secrets.contains(index) { return .leftOut("Left out: a password or key") }
        }
        guard passage.isAskable else { return .page(isQuiet: lens == .risky) }
        return switch environment.cache[key(passage)] {
        case .reading(let reading): .reading(reading)
        case .differs: .page(isQuiet: false, isRefused: true)
        case .nothing, nil: .page(isQuiet: true)
        }
    }

    // MARK: - Asking

    /// Whether the words of this note may go to a model now. The same check
    /// as everywhere, and a pack marked Client data stays here too.
    private func mayAsk(now: Bool = false) -> Bool {
        guard let privacy, let text = textView?.textStorage?.string, now ? privacy.mayReadNow() : privacy.mayRead() else { return false }
        return PackManifest.mayOpen(text, ai: nil)
    }

    private func mayAsk(about note: LibraryItemID?) -> Bool { isOpen && noteID == note && environment.hasKey() && mayAsk(now: true) }

    /// Asks for the passages that lie under the lens now and are neither known
    /// nor on their way.
    private func ask() {
        guard lens.needsModel, isResting, let ground = now, ground.isFull, let workspace else { return }
        var wanted: [(key: String, passage: LensPassage)] = []
        for index in Set(spots().compactMap(\.index)).sorted() where !ground.secrets.contains(index) {
            let passage = ground.page.passages[index], key = key(passage)
            guard passage.isAskable, environment.cache[key] == nil, !pending.contains(key), !wanted.contains(where: { $0.key == key }) else { continue }
            wanted.append((key, passage))
        }
        guard !wanted.isEmpty else { return }
        guard environment.hasKey() else { return failure = ModelError.missingKey.message }
        guard mayAsk() else { return failure = AIActionError.privateNote.message }
        let note = note, file = file, vault = workspace.vault
        let refusal: @Sendable () async -> AIActionError? = { [weak self] in
            guard await self?.mayAsk(about: note) == true else { return .privateNote }
            return await StretchExtension.isPrivate(file, in: vault) ? .privateNote : nil
        }
        let asker = LensAsker(client: environment.client(), textGuard: ContextWindowController.textGuard(vault), maxTokens: environment.maxTokens())
        let lens = lens, window = LargeJobWindowBox(textView?.window), id: UUID? = if case .note(_, let id)? = note { id } else { nil }
        let job = UUID().uuidString, keys = wanted.map(\.key)
        pending.formUnion(keys)
        asking[job] = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                var said: String?
                do {
                    let answers = try await asker.read(wanted.map(\.passage), through: lens, known: ground.known, noteID: id, refusal: refusal)
                    guard !Task.isCancelled, let self else { return }
                    for (key, answer) in zip(keys, answers) { self.environment.cache[key] = answer }
                    self.drawings = [:]
                } catch is CancellationError {
                    return
                } catch {
                    said = Self.message(error)
                }
                guard !Task.isCancelled, let self else { return }
                self.asking[job] = nil
                self.pending.subtract(keys)
                if let said, self.lens == lens { self.failure = said }
                self.overlay?.glass.redraw()
                self.say()
            }
        }
    }

    /// A request is on its way.
    var isAsking: Bool { !asking.isEmpty }

    private static func message(_ error: Error) -> String {
        switch error {
        case let error as LensError: error.message
        case let error as AIActionError: error.message
        case let error as ModelError: error.message
        default: "The AI request failed. The page’s own words show."
        }
    }

    // MARK: - What it says

    /// The line over the row: what went wrong, what the lens found, or how to
    /// use it.
    private func say() {
        guard isOpen else { return }
        let (line, isWarning) = line()
        if model.said != line { model.said = line }
        if model.isWarning != isWarning { model.isWarning = isWarning }
        overlay?.needsLayout = true
        // VoiceOver reads what is under it once it is there.
        guard isResting, !isAsking, now?.isFull == true, let glass = overlay?.glass, let window = glass.window else { return }
        let all = [isWarning ? line : "", spoken].filter { !$0.isEmpty }.joined(separator: ". ")
        guard all != lastSaid else { return }
        lastSaid = all
        NSAccessibility.post(element: glass, notification: .valueChanged)
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: all, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func line() -> (String, Bool) {
        if let failure { return (failure, true) }
        guard hasMoved || isResting, let ground = now, ground.isFull else { return (hasMoved ? model.said : Self.hint, false) }
        let spots = spots()
        if spots.contains(where: { if case .page(_, isRefused: true) = $0.sight { true } else { false } }) {
            return (lens == .risky ? "At the marked lines the AI’s remark didn’t match the page, so it isn’t shown."
                : "Marked lines are the page’s own: the AI’s version didn’t match their facts.", true)
        }
        if !hasMoved { return (Self.hint, false) }
        let hasReading = spots.contains { if case .reading = $0.sight { true } else { false } }
        switch lens {
        case .changed:
            switch ground.history {
            case .hidden: return ("This note is private, so what AIs changed in it isn’t shown.", true)
            case .unknown: return ("Context has no record of changes for this note.", true)
            case .read: break
            }
            var who: [String] = []
            for change in spots.compactMap(\.index).flatMap(ground.changes(in:)) {
                let name = "\(LensGround.agent(change)), \(LensGround.day(change.date))"
                if !who.contains(name) { who.append(name) }
            }
            return (who.isEmpty ? "No AI changed anything here." : "Changed by " + who.prefix(3).joined(separator: " and ") + ".", false)
        case .source: return (hasReading ? "" : "Nothing here says where it is from.", false)
        case .risky: return (hasReading || isWaiting(spots) ? "" : "Nothing risky found here.", false)
        default: return ("", false)
        }
    }

    private func isWaiting(_ spots: [Spot]) -> Bool {
        guard lens.needsModel, let ground = now else { return false }
        return spots.compactMap(\.index).contains { index in
            let passage = ground.page.passages[index]
            return passage.isAskable && !ground.secrets.contains(index) && environment.cache[key(passage)] == nil
        }
    }

    /// What VoiceOver reads of the lens.
    var spoken: String {
        guard let ground = now else { return "Reading the page" }
        return spots().compactMap { spot -> String? in
            guard let index = spot.index else { return nil }
            let passage = ground.page.passages[index]
            switch spot.sight {
            case .reading(let reading): return reading.spoken
            case .leftOut(let why): return why
            case .bars: return nil
            case .page(_, let isRefused):
                if passage.kind == .rule || passage.words.isEmpty { return nil }
                let isWaiting = lens.needsModel && passage.isAskable && environment.cache[key(passage)] == nil
                return (isWaiting ? "Not ready yet: " : isRefused ? "As on the page: " : "") + passage.words
            }
        }.joined(separator: ". ")
    }

    // MARK: - Drawing

    private func draw() {
        guard let glass = overlay?.glass, let view = textView, let column, let context = NSGraphicsContext.current?.cgContext else { return }
        let look = "\(ContextTheme.typographyKey)|\(column.width)"
        if look != drawnFor { (drawnFor, drawings, columns) = (look, [:], [:]) }
        let shift = glass.convert(NSPoint.zero, from: view)
        var leftOut: (index: Int, why: LensSight)?
        for spot in spots() {
            let frame = spot.frame.offsetBy(dx: shift.x, dy: shift.y), baseline = spot.baseline + shift.y, left = column.minX + shift.x
            let passage = spot.index.flatMap { now?.page.passages[$0] }
            func markAtSide() {
                ContextTheme.color(.warn).setFill()
                NSBezierPath(roundedRect: NSRect(x: left - 14, y: frame.minY + 6, width: 3, height: max(8, frame.height - 14)), xRadius: 1.5, yRadius: 1.5).fill()
            }
            func own(isQuiet: Bool) {
                context.saveGState()
                if isQuiet { context.setAlpha(0.45); context.beginTransparencyLayer(auxiliaryInfo: nil) }
                if let passage, passage.table != nil, passage.kind != .rule, let drawing = drawing(.own(passage), of: passage, spot, column.width, isOwn: true) {
                    drawing.draw(left: left, baseline: baseline)
                } else if passage?.table == nil || passage?.kind != .rule {
                    spot.fragment.draw(at: frame.origin, in: context)
                }
                if isQuiet { context.endTransparencyLayer() }
                context.restoreGState()
            }
            // A thin line between the rows, as the board has it.
            if let passage, passage.table != nil, passage.kind != .rule {
                ContextTheme.color(.line).setFill()
                NSRect(x: left, y: frame.maxY.rounded(), width: column.width, height: 1).fill()
            }
            switch spot.sight {
            case .page(let isQuiet, let isRefused):
                own(isQuiet: isQuiet)
                if isRefused { markAtSide() }
            case .reading(let reading):
                guard let passage else { continue }
                if let drawing = drawing(reading, of: passage, spot, column.width, isOwn: false) {
                    drawing.draw(left: left, baseline: baseline)
                } else {
                    // It has no room for all of it: the page's own words do.
                    own(isQuiet: false)
                    markAtSide()
                }
            case .leftOut(let why):
                // Said once for lines in a row.
                defer { leftOut = spot.index.map { ($0, spot.sight) } }
                if let leftOut, leftOut.index + 1 == spot.index, leftOut.why == spot.sight { continue }
                let font = NSFont.systemFont(ofSize: ContextSettings.shared.fontSize * 14 / 18)
                NSAttributedString(string: why, attributes: [.font: font, .foregroundColor: ContextTheme.color(.tertiary)])
                    .draw(at: NSPoint(x: left, y: baseline - NSLayoutManager().defaultBaselineOffset(for: font)))
            case .bars:
                guard spot.fragment.textLineFragments.first.map({ $0.characterRange.length > 1 }) == true else { continue }
                ContextTheme.color(.line).setFill()
                for line in 0..<spot.lines {
                    let bar = NSRect(x: left, y: baseline - 8 + CGFloat(line) * StretchText.line, width: column.width * StretchLayout.barWidth(line, of: spot.lines), height: 7)
                    NSBezierPath(roundedRect: bar, xRadius: 3.5, yRadius: 3.5).fill()
                }
            }
        }
    }

    private func drawing(_ reading: LensReading, of passage: LensPassage, _ spot: Spot, _ width: CGFloat, isOwn: Bool) -> LensDrawing? {
        let key = "\(passage.range.location)|\(spot.lines)|\(isOwn)"
        if let made = drawings[key] { return made }
        // A row draws its cells in the table's columns, a head like a row.
        var passage = passage, place = LensDrawing.Place(width: width, lines: spot.lines)
        if let table = passage.table {
            if passage.kind == .head { passage.kind = .row }
            if columns[table] == nil { columns[table] = LensDrawing.columns(of: now?.page.passages.filter { $0.table == table && $0.kind != .rule } ?? [], width: width) }
            place.columns = columns[table] ?? []
        }
        let made = LensDrawing(reading, of: passage, in: place, remark: lens == .source ? .accent : .warn, lastColumn: lens.isForOthers && !isOwn ? .good : nil)
        drawings[key] = .some(made)
        return made
    }

    deinit { for task in asking.values { task.cancel() } }
}
