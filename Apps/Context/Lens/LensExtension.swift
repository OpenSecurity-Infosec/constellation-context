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

    /// One passage under the lens, or something the page draws over its text.
    struct Spot {
        /// Of the page's lines. Nil for an empty one and for what is drawn.
        var index: Int?
        var passage: LensPassage?
        var fragment: NSTextLayoutFragment?
        /// It is a row of a drawn table of notes.
        var row: LensRow?
        var isBoard = false
        /// In the text view.
        var frame: NSRect
        /// Of its first line, in the text view.
        var baseline: CGFloat
        var lines: Int
        /// From one of its lines to the next.
        var step: CGFloat = 0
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
    /// What the model left out of its reply: asked again after a move.
    private var unanswered: Set<String> = []
    /// Whether an AI may read the notes that the rows of drawn tables are from.
    private var rowIsOpen: [String: Bool] = [:]
    private var checking: Task<Void, Never>?
    private var rows: [String: LensRow] = [:]
    private var drawings: [String: LensDrawing?] = [:]
    private var drawnFor = ""
    static let mostAtOnce = 10_000
    private var columns: [Int: [CGFloat]] = [:]
    private var watches: [NSObjectProtocol] = []
    private var watching: NSKeyValueObservation?
    private var lastSaid = ""
    /// How often the whole text was read, for the tests.
    private(set) var reads = 0

    init(_ environment: LensEnvironment = .live) { self.environment = environment }

    var isOpen: Bool { overlay != nil }
    var isOffering: Bool { isOpen }
    var isAtFoot: Bool { isOpen }
    func stepAside() { close() }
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
        for part in view.extensions where part !== self { part.stepAside() }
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
        glass.onAskAgain = { [weak self] in self?.askAgain() }
        glass.onClose = { [weak self] in self?.close() }
        glass.spoken = { [weak self] in
            guard let self else { return "" }
            let words = spoken
            return words.isEmpty ? model.said : words
        }
        overlay.onResize = { [weak self] in self?.resized() }
        overlay.foot = scroll.contentInsets.bottom
        scroll.contentView.postsBoundsChangedNotifications = true
        watches = [
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.moved() }
            },
        ]
        // The hotkey hides the overlay with the lens on it. It opens ready to
        // type again, so the lens goes with it.
        watching = view.window?.observe(\.isVisible) { [weak self] window, _ in
            MainActor.assumeIsolated { if !window.isVisible { self?.close() } }
        }
        // A short page is read before the lens shows. A longer one would hold
        // everything up.
        if (view.textStorage?.length ?? 0) < Self.mostAtOnce, let text = view.textStorage?.string {
            ground = LensGround(text: text, titlesFirstLine: view.titlesFirstLine)
            groundVersion = version
            reads += 1
        }
        read()
        checkRows()
        settleOnALine(glass)
        view.window?.makeFirstResponder(glass)
        moved()
        NotificationCenter.default.post(name: PageFoot.changed, object: nil)
        return nil
    }

    /// Everything goes; the page is as it always was.
    func close() {
        guard let overlay else { return }
        self.overlay = nil
        let window = overlay.window, hadKeys = (window?.firstResponder as? NSView)?.isDescendant(of: overlay) == true
        for watch in watches { NotificationCenter.default.removeObserver(watch) }
        watches = []
        watching = nil
        reading?.cancel()
        checking?.cancel()
        (checking, rowIsOpen, rows, unanswered) = (nil, [:], [:], [])
        resting?.invalidate()
        rereading?.invalidate()
        for task in asking.values { task.cancel() }
        (asking, pending, ground, groundVersion, note, isResting) = ([:], [], nil, -1, nil, false)
        (drawings, columns) = ([:], [:])
        overlay.removeFromSuperview()
        if hadKeys, let textView { window?.makeFirstResponder(textView) }
        NotificationCenter.default.post(name: PageFoot.changed, object: nil)
    }

    /// The width of the page's column and 32 points on each side, with room
    /// for four lines, a little above the middle.
    private func startingPlace(in scroll: NSScrollView) -> NSRect {
        let size = scroll.bounds.size, line = look.line + look.spacing
        let wide = min((column?.width ?? 640) + 64, size.width - 16), tall = min((line * 4 + 8).rounded(), max(80, size.height * 0.5))
        return NSRect(x: ((size.width - wide) / 2).rounded(), y: (size.height * 0.408).rounded(), width: wide, height: tall)
    }

    /// It opens between two lines, not across one.
    private func settleOnALine(_ glass: LensGlass) {
        guard let view = textView, let first = spots().first, first.sight != .through, first.lines == 1 else { return }
        let frame = glass.convert(first.frame, from: view), edge = -frame.minY < frame.maxY ? frame.minY : frame.maxY
        guard abs(edge) < 40 else { return }
        glass.setFrameOrigin(NSPoint(x: glass.frame.minX, y: max(8, (glass.frame.minY + edge - 5).rounded())))
    }

    // MARK: - Moving

    /// The type of the page's words.
    private var look: PageLook { textView?.look ?? .plain }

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
        let step = CGFloat(y) * (isFar ? glass.height - 20 : look.line + look.spacing)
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
        unanswered = []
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
        if lens.needsModel { checkRows() }
        ask()
        say()
    }

    /// Return: what was refused, or left out of the reply, is asked once more.
    private func askAgain() {
        for passage in spots().compactMap(\.passage) where environment.cache[key(passage)] == .differs { environment.cache[key(passage)] = nil }
        (unanswered, drawings) = ([], [:])
        overlay?.glass.redraw()
        rested()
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
        rows = [:]
        overlay?.glass.redraw()
        if lines == nil { read() }
    }

    func laidOut() {
        guard isOpen else { return }
        // A drawn table lays the page out when its rows are others.
        rows = [:]
        // So does the page when what lies at its foot needs more room, or less.
        if let scroll { overlay?.foot = scroll.contentInsets.bottom }
        overlay?.glass.redraw()
    }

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
        let part = tables
        /// The page shows these lines as something else, which is drawn over them.
        func isDrawnOver(_ place: Int) -> Bool {
            guard let part else { return false }
            if let header = part.parts.header, !part.now.header, NSLocationInRange(place, header) { return true }
            return part.parts.tables.enumerated().contains { part.tables.indices.contains($0) && !part.now.tables.contains($0) && NSLocationInRange(place, $1.lines) }
        }
        let start = layout.textLayoutFragment(for: CGPoint(x: 1, y: max(0, seen.minY - origin.y)))?.rangeInElement.location ?? layout.documentRange.location
        var out: [Spot] = []
        layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            guard frame.minY < seen.maxY else { return false }
            guard frame.maxY > seen.minY, let first = fragment.textLineFragments.first else { return true }
            let place = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            guard !isDrawnOver(place) else { return true }
            let index = now?.page.index(at: place)
            var spot = Spot(
                index: index, passage: index.flatMap { now?.page.passages[$0] }, fragment: fragment, frame: frame, baseline: frame.minY + first.typographicBounds.minY + first.glyphOrigin.y,
                lines: max(1, fragment.textLineFragments.count { $0.characterRange.length > 0 }), step: look.line, sight: sight(index))
            if let row = (fragment as? TableFragment)?.line, !row.showsMarkdown {
                spot.step = ContextSettings.shared.fontSize * CanvasTypography.tableLineHeight
                if !row.cells.isEmpty { (spot.baseline, spot.lines) = (frame.minY + row.baseline, row.rows) }
            }
            out.append(spot)
            return out.count < 200
        }
        guard let part else { return out }
        return (out + drawn(by: part, in: seen)).sorted { $0.frame.minY < $1.frame.minY }
    }

    // MARK: - What the page draws over its text

    private var tables: NoteTableExtension? { textView?.extensions.lazy.compactMap { $0 as? NoteTableExtension }.first }

    /// The rows of the drawn tables are passages like any other. What is not
    /// for reading, like a table's buttons, shows through the lens.
    private func drawn(by part: NoteTableExtension, in seen: NSRect) -> [Spot] {
        var out: [Spot] = []
        func add(_ frame: NSRect, _ sight: LensSight, row: LensRow? = nil, isBoard: Bool = false) {
            guard frame.height > 0, frame.intersects(seen) else { return }
            out.append(Spot(passage: row?.passage, row: row, isBoard: isBoard, frame: frame, baseline: frame.midY + ContextSettings.shared.fontSize * 0.3, lines: 1, step: look.line, sight: sight))
        }
        func notForOthers(_ why: String) -> LensSight { lens.isForOthers ? .leftOut(why) : .through }
        if !part.properties.isHidden { add(part.properties.frame, notForOthers("Left out: the note’s properties")) }
        if !part.linked.isHidden { add(part.linked.frame, notForOthers("Left out: the notes that link here")) }
        for (index, table) in part.tables.enumerated() where !table.host.isHidden && table.host.frame.intersects(seen) {
            let frame = table.host.frame, model = table.model
            // The page's own line in this place, which says whether it is for
            // oneself. Until that is known somebody else sees nothing of it.
            let line = part.parts.tables.indices.contains(index) ? now?.page.index(at: part.parts.tables[index].lines.location).flatMap { now?.page.passages[$0] } : nil
            if lens.isForOthers, line?.isForSelf != false {
                // What is seen of it: it may be taller than the lens.
                let top = max(frame.minY, seen.minY)
                add(NSRect(x: frame.minX, y: top, width: frame.width, height: min(frame.maxY, seen.maxY) - top), line == nil ? .bars : .leftOut("Left out: a note to yourself"))
                continue
            }
            let place = line?.hash ?? ""
            guard model.problem == nil, model.total != nil, let metrics = table.host.key as? NoteTableMetrics else { add(frame, .through); continue }
            guard model.look == .table else { add(frame, notForOthers("Left out: a board of notes"), isBoard: true); continue }
            // A row may have an AI's reasons below it, and then the next is lower.
            let shown = model.shown, places = model.places(metrics), tops = places.tops.map { frame.minY + $0 }
            let foot = frame.minY + metrics.top + CGFloat(shown.count) * metrics.row + places.reasonsHeight
            add(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: metrics.top), .through)
            add(NSRect(x: frame.minX, y: foot, width: frame.width, height: max(0, frame.maxY - foot)), .through)
            for (at, top) in tops.enumerated() {
                let end = at + 1 < tops.count ? tops[at + 1] : foot
                guard end > seen.minY, top < seen.maxY else { continue }
                let key = "\(index)|\(shown[at].path)"
                var row = rows[key] ?? LensRow(shown[at], in: model, metrics, widths: places.widths)
                rows[key] = row
                row.line = place
                if line?.isForSelf == true { row.passage.isForSelf = true }
                add(NSRect(x: frame.minX, y: top, width: frame.width, height: metrics.row), sight(row), row: row)
                add(NSRect(x: frame.minX, y: top + metrics.row, width: frame.width, height: end - top - metrics.row), notForOthers("Left out: what an AI says of its change"))
            }
        }
        return out
    }

    private func sight(_ row: LensRow) -> LensSight {
        let isOpen = row.isHidden ? false : rowIsOpen[row.path], passage = row.passage
        switch lens {
        case .changed: return .page(isQuiet: true)
        case .source:
            let folder = NoteTableSource.name((row.path as NSString).deletingLastPathComponent)
            return .reading(.remarked(passage, folder.isEmpty ? "← a note of its own" : "← a note in \(folder)"))
        case .risky:
            if isOpen == false { return .reading(.remarked(passage, "Private: no AI reads it.")) }
            if passage.isForSelf { return .reading(.remarked(passage, "A note to yourself.")) }
            if row.isSecret { return .reading(.remarked(passage, "Holds a password or key.")) }
            if passage.hasComment { return .reading(.remarked(passage, "Holds a comment that is still in the file.")) }
        default:
            // Nobody else sees a word of it before it is known to be open.
            guard let isOpen else { return .bars }
            if !isOpen { return .leftOut("Left out: a private note") }
            if passage.isForSelf { return .leftOut("Left out: a note to yourself") }
            if row.isSecret { return .leftOut("Left out: a password or key") }
        }
        return answered(passage)
    }

    /// Looks at the notes of the rows, off the main thread: those under the
    /// lens each time it rests, the others once.
    private func checkRows(thenAsks: Bool = true) {
        guard isOpen, let part = tables, let vault = workspace?.vault else { return }
        var paths = spots().compactMap { $0.row?.path }
        for table in part.tables where table.model.look == .table { paths += table.model.shown.prefix(200).map(\.path).filter { rowIsOpen[$0] == nil } }
        guard !paths.isEmpty else { return }
        checking?.cancel()
        checking = Task { [weak self, paths] in
            let found = await LensRow.open(paths, in: vault)
            guard let self, !Task.isCancelled, isOpen else { return }
            checking = nil
            if found.contains(where: { self.rowIsOpen[$0.key] != $0.value }) {
                rowIsOpen.merge(found) { $1 }
                drawings = [:]
                overlay?.glass.redraw()
            }
            if thenAsks, isResting { ask() }
            say()
        }
    }

    private func key(_ passage: LensPassage) -> String { lens.key(passage, model: environment.model()) }

    func sight(_ index: Int?) -> LensSight {
        // Somebody else sees nothing before it is known what holds a password.
        guard let ground = now, ground.isFull || !lens.isForOthers else { return lens.isForOthers ? .bars : .page(isQuiet: true) }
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
            if passage.hasComment { return .reading(.remarked(passage, "Holds a comment that is still in the file.")) }
        default:
            if passage.isForSelf || passage.kind == .comment { return .leftOut("Left out: a note to yourself") }
            if passage.kind == .properties { return .leftOut("Left out: the note’s properties") }
            if ground.secrets.contains(index) { return .leftOut("Left out: a password or key") }
        }
        return answered(passage)
    }

    private func answered(_ passage: LensPassage) -> LensSight {
        guard passage.isAskable else { return .page(isQuiet: lens == .risky) }
        let key = key(passage)
        return switch environment.cache[key] {
        case .reading(let reading): .reading(reading)
        case .differs: .page(isQuiet: false, isRefused: true)
        case .nothing, .missing, nil: unanswered.contains(key) ? .page(isQuiet: false, isRefused: true) : .page(isQuiet: true)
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

    /// The text as it is now, or nil when it is still that version.
    private func text(since old: Int) -> (words: String, isTitled: Bool, version: Int)? {
        guard version != old, let view = textView, let text = view.textStorage?.string else { return nil }
        return (String(decoding: Array(text.utf8), as: UTF8.self), view.titlesFirstLine, version)
    }

    /// Asks for the passages that lie under the lens now and are neither known
    /// nor on their way.
    private func ask() {
        guard lens.needsModel, isResting, let ground = now, ground.isFull, let workspace else { return }
        var wanted: [(key: String, passage: LensPassage)] = [], paths: Set<String> = [], lines: Set<String> = [], tables: Set<String> = []
        for spot in spots() {
            guard let passage = spot.passage, spot.index.map({ !ground.secrets.contains($0) }) ?? true else { continue }
            if let row = spot.row { guard rowIsOpen[row.path] == true, !row.isHidden, !row.isSecret else { continue } }
            // The lens for risks says itself what a comment is.
            if lens == .risky, passage.hasComment { continue }
            let key = key(passage)
            if let row = spot.row, wanted.contains(where: { $0.key == key }) || (passage.isAskable && environment.cache[key] == nil) { paths.insert(row.path) }
            guard passage.isAskable, environment.cache[key] == nil, !unanswered.contains(key), !pending.contains(key), !wanted.contains(where: { $0.key == key }) else { continue }
            wanted.append((key, passage))
            if let row = spot.row { tables.insert(row.line) } else { lines.insert(passage.hash) }
        }
        guard !wanted.isEmpty else { return }
        guard environment.hasKey() else { return failure = ModelError.missingKey.message }
        guard mayAsk() else { return failure = AIActionError.privateNote.message }
        let note = note, file = note.flatMap { textView?.heldPage?.openEditor.notes.place(of: $0).file }, vault = workspace.vault
        let notes = Array(paths), asked = version, sent = lines, places = tables
        let refusal: @Sendable () async -> AIActionError? = { [weak self] in
            guard await self?.mayAsk(about: note) == true else { return .privateNote }
            guard await !StretchExtension.isPrivate(file, in: vault) else { return .privateNote }
            // The page may have changed while the person was asked about a
            // large job: a line may be a note to oneself by now.
            var seen = asked
            while let now = await self?.text(since: seen) {
                guard LensGround.hasOpen(sent, tables: places, in: now.words, titlesFirstLine: now.isTitled) else { return .privateNote }
                seen = now.version
            }
            // Each row is from a note of its own.
            let found = await LensRow.open(notes, in: vault)
            return notes.allSatisfy { found[$0] == true } ? nil : .privateNote
        }
        let asker = LensAsker(client: environment.client(), textGuard: ContextWindowController.textGuard(vault), maxTokens: environment.maxTokens())
        let lens = lens, window = LargeJobWindowBox(textView?.window), id: UUID? = if case .note(_, let id)? = note { id } else { nil }
        let job = UUID().uuidString, keys = wanted.map(\.key)
        pending.formUnion(keys)
        asking[job] = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                var said: String?, asksAgain = false
                do {
                    let answers = try await asker.read(wanted.map(\.passage), through: lens, known: ground.known, noteID: id, refusal: refusal)
                    guard !Task.isCancelled, let self else { return }
                    for (key, answer) in zip(keys, answers) {
                        if answer == .missing { self.unanswered.insert(key) } else { self.environment.cache[key] = answer }
                    }
                    self.drawings = [:]
                } catch is CancellationError {
                    return
                } catch {
                    said = Self.message(error)
                    if error as? AIActionError == .privateNote, let self, !Task.isCancelled, self.mayAsk(about: note) {
                        if self.version != asked {
                            // Only the lines are others now.
                            (said, asksAgain) = (nil, true)
                        } else if !notes.isEmpty {
                            said = "One of these notes is private now, so nothing was sent. Press Return to ask about the others."
                            self.checkRows(thenAsks: false)
                        }
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.asking[job] = nil
                self.pending.subtract(keys)
                if let said, self.lens == lens { self.failure = said }
                if asksAgain { self.ask() }
                self.overlay?.glass.redraw()
                self.say()
            }
        }
    }

    /// A request is on its way.
    var isAsking: Bool { !asking.isEmpty || checking != nil }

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
        let spots = readable
        if spots.contains(where: { if case .page(_, isRefused: true) = $0.sight { true } else { false } }) {
            return (lens == .risky ? "What the AI said of the marked lines didn’t match the page. Return asks again."
                : "Marked lines are the page’s own words: the AI’s didn’t match. Return asks again.", true)
        }
        if spots.contains(where: \.isBoard) { return ("The lens can’t look through a board. Show it as a table first.", true) }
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
            if who.isEmpty, spots.contains(where: { $0.row != nil }) { return ("Each row is a note of its own. Open it to see what changed there.", false) }
            return (who.isEmpty ? "No AI changed anything here." : "Changed by " + who.prefix(3).joined(separator: " and ") + ".", false)
        case .source:
            if let whole = ground.sourceOfPage { return ("This page is from \(whole).", false) }
            return (hasReading ? "" : "Nothing here says where it is from.", false)
        case .risky: return (hasReading || isWaiting(spots) ? "" : "Nothing risky found here.", false)
        default: return ("", false)
        }
    }

    /// The passages with at least one line that is not cut by the lens's edge.
    private var readable: [Spot] {
        guard let glass = overlay?.glass, let view = textView else { return [] }
        let seen = view.convert(glass.bounds, from: glass)
        return spots().filter { spot in
            spot.fragment == nil || (0..<spot.lines).contains { line in
                let base = spot.baseline + CGFloat(line) * spot.step
                return base - look.bodyFont.capHeight >= seen.minY && base <= seen.maxY
            }
        }
    }

    private func isWaiting(_ spots: [Spot]) -> Bool {
        guard lens.needsModel, let ground = now else { return false }
        return spots.contains { spot in
            guard let passage = spot.passage, spot.sight == .page(isQuiet: true) || spot.sight == .bars else { return false }
            return passage.isAskable && !(spot.index.map(ground.secrets.contains) ?? false) && environment.cache[key(passage)] == nil
        }
    }

    /// What VoiceOver reads of the lens.
    var spoken: String {
        guard now != nil else { return "Reading the page" }
        return readable.compactMap { spot -> String? in
            guard let passage = spot.passage else { if case .leftOut(let why) = spot.sight { return why } else { return nil } }
            switch spot.sight {
            case .reading(let reading): return reading.spoken
            case .leftOut(let why): return why
            case .bars, .through: return nil
            case .page(_, let isRefused):
                let words = lens.isForOthers ? passage.openWords.filter { !$0.isEmpty }.joined(separator: " | ") : passage.words
                if passage.kind == .rule || words.isEmpty { return nil }
                let isWaiting = lens.needsModel && passage.isAskable && environment.cache[key(passage)] == nil
                return (isWaiting ? "Not ready yet: " : isRefused ? "As on the page: " : "") + words
            }
        }.joined(separator: ". ")
    }

    // MARK: - Drawing

    private func draw() {
        guard let glass = overlay?.glass, let context = NSGraphicsContext.current?.cgContext else { return }
        guard let view = textView, let column else {
            ContextTheme.color(.selected).setFill()
            return glass.bounds.fill()
        }
        let dress = "\(ContextTheme.typographyKey)|\(column.width)|\(look.isWriting)"
        if dress != drawnFor { (drawnFor, drawings, columns) = (dress, [:], [:]) }
        let shift = glass.convert(NSPoint.zero, from: view)
        let spots = spots()
        fill(glass.bounds, around: spots.filter { $0.sight == .through }.map { $0.frame.offsetBy(dx: shift.x, dy: shift.y) })
        context.clip(to: wholeLines(of: spots, shift.y, in: glass.bounds))
        var leftOut: (index: Int, why: LensSight)?
        for spot in spots {
            let frame = spot.frame.offsetBy(dx: shift.x, dy: shift.y), baseline = spot.baseline + shift.y, left = column.minX + shift.x
            let passage = spot.passage
            func put(_ drawing: LensDrawing) {
                if spot.row != nil { drawing.draw(left: frame.minX, middle: frame.midY) } else { drawing.draw(left: left, baseline: baseline) }
            }
            func say(_ why: String) {
                let font = NSFont.systemFont(ofSize: ContextSettings.shared.fontSize * 14 / 18), line = NSLayoutManager()
                let y = spot.fragment == nil ? frame.midY - line.defaultLineHeight(for: font) / 2 : baseline - line.defaultBaselineOffset(for: font)
                NSAttributedString(string: why, attributes: [.font: font, .foregroundColor: ContextTheme.color(.tertiary)]).draw(at: NSPoint(x: left, y: y))
            }
            func markAtSide() {
                ContextTheme.color(.warn).setFill()
                NSBezierPath(roundedRect: NSRect(x: left - 14, y: frame.minY + 6, width: 3, height: max(8, frame.height - 14)), xRadius: 1.5, yRadius: 1.5).fill()
            }
            func own(isQuiet: Bool) {
                // What the page draws of it isn't its words, or not for others.
                let isOther = lens.isForOthers && passage?.holdsBack == true
                var drawing: LensDrawing?
                if let passage, passage.kind != .rule, spot.row != nil || passage.table != nil || isOther || isHeld(passage) {
                    drawing = self.drawing(.own(passage, forOthers: lens.isForOthers), of: passage, spot, column.width, isOwn: true)
                }
                if drawing == nil, isOther { return say("Left out: a comment") }
                context.saveGState()
                defer { context.restoreGState() }
                if isQuiet { context.setAlpha(0.45); context.beginTransparencyLayer(auxiliaryInfo: nil) }
                if let drawing { put(drawing) } else if passage?.table == nil || passage?.kind != .rule {
                    spot.fragment?.draw(at: frame.origin, in: context)
                }
                if isQuiet { context.endTransparencyLayer() }
            }
            // A thin line between the rows, as the board has it, and the page.
            if spot.row != nil || passage?.table != nil && passage?.kind == .row {
                ContextTheme.color(.line).setFill()
                NSRect(x: left, y: spot.row != nil ? frame.maxY.rounded() : frame.minY.rounded(.down), width: column.width, height: 1).fill()
            }
            switch spot.sight {
            case .page(let isQuiet, let isRefused):
                own(isQuiet: isQuiet)
                if isRefused { markAtSide() }
            case .reading(let reading):
                guard let passage else { continue }
                if let drawing = drawing(reading, of: passage, spot, column.width, isOwn: false) {
                    put(drawing)
                } else {
                    // It has no room for all of it: the page's own words do.
                    own(isQuiet: false)
                    markAtSide()
                }
            case .leftOut(let why):
                // Said once for lines in a row.
                defer { leftOut = spot.index.map { ($0, spot.sight) } }
                if let leftOut, leftOut.index + 1 == spot.index, leftOut.why == spot.sight { continue }
                say(why)
            case .through: continue
            case .bars:
                guard spot.fragment == nil || spot.fragment?.textLineFragments.first.map({ $0.characterRange.length > 1 }) == true else { continue }
                ContextTheme.color(.line).setFill()
                for line in 0..<spot.lines {
                    let bar = NSRect(x: left, y: baseline - 8 + CGFloat(line) * spot.step, width: column.width * StretchLayout.barWidth(line, of: spot.lines), height: 7)
                    NSBezierPath(roundedRect: bar, xRadius: 3.5, yRadius: 3.5).fill()
                }
            }
        }
    }

    /// An AI waits with a change to it. The page draws that change in its own
    /// place, and here half of it would show.
    private func isHeld(_ passage: LensPassage) -> Bool {
        guard let marks = textView?.held?.marks, !marks.isEmpty else { return false }
        switch passage.kind {
        case .title, .heading, .text, .item, .quote, .row, .head: break
        case .rule, .code, .properties, .comment, .other: return false
        }
        return marks.contains { $0.old.location <= NSMaxRange(passage.range) && NSMaxRange($0.old) >= passage.range.location }
    }

    /// The page's own words show, set by the lens, and not as the page draws
    /// them. For the tests.
    func showsOwnWords(of words: String) -> Bool {
        spots().contains { spot in spot.passage.map { $0.words == words && isHeld($0) && drawing(.own($0), of: $0, spot, column?.width ?? 0, isOwn: true) != nil } ?? false }
    }

    /// Where the cells of a drawn table's row are drawn, from its left edge.
    /// For the tests.
    func drawnLefts(ofRow path: String) -> [CGFloat]? {
        guard let spot = spots().first(where: { $0.row?.path == path }), let passage = spot.passage, case .reading(let reading) = spot.sight else { return nil }
        return drawing(reading, of: passage, spot, column?.width ?? 0, isOwn: false)?.lefts
    }

    /// The lens covers the page, but for what the page draws itself and the
    /// lens can't read: that shows through, quiet.
    private func fill(_ bounds: NSRect, around holes: [NSRect]) {
        let holes = holes.map { NSIntersectionRect($0.insetBy(dx: -bounds.width, dy: 0), bounds) }.filter { !$0.isEmpty }
        let path = NSBezierPath(rect: bounds)
        for hole in holes { path.appendRect(hole) }
        path.windingRule = .evenOdd
        ContextTheme.color(.selected).setFill()
        path.fill()
        Self.veil.setFill()
        for hole in holes { hole.fill(using: .sourceOver) }
    }

    /// Half see-through, and over the page the same colour as the lens.
    private static var veil: NSColor {
        let half: CGFloat = 0.5
        guard let lens = ContextTheme.color(.selected).usingColorSpace(.sRGB), let page = ContextTheme.color(.window).usingColorSpace(.sRGB) else { return ContextTheme.color(.selected).withAlphaComponent(half) }
        func mix(_ part: (NSColor) -> CGFloat) -> CGFloat { min(1, max(0, (part(lens) - (1 - half) * part(page)) / half)) }
        return NSColor(srgbRed: mix(\.redComponent), green: mix(\.greenComponent), blue: mix(\.blueComponent), alpha: half)
    }

    /// Only lines that lie under the lens with all of their letters. Else half
    /// a line of the page and half a line of the lens would make one nobody
    /// can read.
    private func wholeLines(of spots: [Spot], _ shift: CGFloat, in bounds: NSRect) -> NSRect {
        var top = bounds.minY, bottom = bounds.maxY
        for spot in spots where spot.sight != .through {
            let font: NSFont = switch spot.passage?.kind {
            case .title?: ContextTheme.titleFont
            case .heading(let level)?: look.headingFont(level)
            default: look.bodyFont
            }
            for line in 0..<spot.lines {
                let base = spot.baseline + shift + CGFloat(line) * max(spot.step, ContextTheme.naturalLine(font))
                let high = base - font.capHeight - 2, low = base - font.descender
                if high < bounds.minY, low > bounds.minY { top = max(top, low) }
                if high < bounds.maxY, low > bounds.maxY { bottom = min(bottom, high) }
            }
        }
        return NSRect(x: bounds.minX, y: top, width: bounds.width, height: max(0, bottom - top))
    }

    private func drawing(_ reading: LensReading, of passage: LensPassage, _ spot: Spot, _ width: CGFloat, isOwn: Bool) -> LensDrawing? {
        // The columns of a drawn table move when words in it change.
        let key = spot.row.map { "\($0.path)|\(passage.hash)|\(isOwn)|\($0.columns)|\($0.height)" } ?? "\(passage.range.location)|\(spot.lines)|\(isOwn)|\(passage.table.flatMap { _ in textView?.quiet.tables.look(ofRowAt: passage.range)?.columns } ?? [])"
        if let made = drawings[key] { return made }
        // A row draws its cells in the table's columns, a head like a row.
        var passage = passage, place = LensDrawing.Place(width: width, lines: spot.lines)
        if let row = spot.row {
            (place.columns, place.dots, place.height) = (row.columns, row.dots, row.height)
        } else if let table = passage.table {
            if passage.kind == .head { passage.kind = .row }
            // In the page's own columns, unless it has no room for them.
            let own = textView?.quiet.tables.look(ofRowAt: passage.range)
            if own == nil, columns[table] == nil { columns[table] = LensDrawing.columns(of: now?.page.passages.filter { $0.table == table && $0.kind != .rule } ?? [], width: width) }
            place.columns = own?.columns ?? columns[table] ?? []
            place.dots = own?.dots ?? [:]
        }
        let made = LensDrawing(reading, of: passage, in: place, look: look, remark: lens == .source ? .accent : .warn, lastColumn: lens.isForOthers && !isOwn && passage.openCells.last == passage.cells.count - 1 ? .good : nil)
        drawings[key] = .some(made)
        return made
    }

    deinit {
        checking?.cancel()
        for task in asking.values { task.cancel() }
    }
}
