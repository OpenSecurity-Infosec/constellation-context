import AppKit
import ContextAI
import ContextDomain
import ContextVault
import Foundation

/// What the stretch needs from the rest of the app. The live one reads the
/// real settings and Keychain; tests pass their own.
@MainActor
struct StretchEnvironment {
    var hasKey: () -> Bool
    /// The client for the stretch job, made the way the app makes them: with
    /// the meter's gate and sink in it.
    var client: () -> ModelClient
    /// The most tokens one request may use, from Settings → Models.
    var maxTokens: () -> Int? = { ContextSettings.shared.models.resolved(ModelJob.stretch.rawValue)?.maxTokens }
    /// How the page finds its note, its file and its vault.
    var privacy: (ContextTextView) -> WriterPrivacy
    var ledger: (BaseVault) -> StretchLedger

    static var live: StretchEnvironment {
        StretchEnvironment(
            hasKey: WriterEnvironment.live.hasKey, client: { AIConfig.client(for: .stretch) },
            privacy: { WriterExtension.privacy(for: $0) }, ledger: { .shared(for: $0) })
    }
}

/// Pull a paragraph's bottom edge and it says less; pull it back and every
/// word is there again (board 26). Until the person is done, all of it is
/// drawn over the page and the note is as it was: Esc puts everything back.
/// Return, or a click somewhere else, puts the words that show in the note as
/// one undo step, and the full text is kept (`StretchLedger`).
@MainActor
final class StretchExtension: EditorExtension {
    /// One paragraph being pulled.
    struct Session {
        var note: LibraryItemID?
        /// The paragraph in the page's text, and what it says there.
        var range: NSRange
        let page: String
        let original: String
        /// The length and reader that `page` was made for.
        let startStop: StretchStop
        let startLevel: Int
        var stop: StretchStop
        /// Who the shorter lengths are for.
        var level: Int
        /// Who "Everything" is for. Pulling there always gives the person's
        /// own words; only the slider asks for others.
        var fullLevel = StretchRequest.ownWords
        /// The person changed `page` since it was made shorter. The other
        /// lengths don't have those changes, and that is said.
        var isEdited = false
        /// `original` was kept for another note, which may be private: it
        /// comes back here, but no AI gets it.
        var isFromElsewhere = false
        /// The edge while it is pulled, and where the pull began.
        var pulled: CGFloat?
        var grab: (pointer: CGFloat, edge: CGFloat)?
        /// How tall all of it may be, and the window's height it was made for.
        var fit: CGFloat = 0
        var fitHeight: CGFloat = 0
        var message: String?
        /// What showed last, to dim while something else is written.
        var last: String
    }

    static let hint = "Pull the bottom edge to make it say more or less. Slide for who it’s for. Every word you pulled away comes back."
    static let hintWithoutAI = "Pull the bottom edge down, and every word you pulled away comes back."

    static let hintEdited = "You changed this after it was shortened. The other lengths are made from the full text, without your changes."

    private struct Key: Hashable { var original: String; var level: Int }

    private let environment: StretchEnvironment
    private weak var textView: ContextTextView?
    private var layer: PageLayer?
    let pointer = StretchPointer()
    let canvas = StretchCanvas()
    let grip = StretchGrip()
    private var privacy: WriterPrivacy?
    private var keyCheck: (at: Date, has: Bool)?
    private var monitor = StretchMonitor()

    private(set) var session: Session?
    /// Every length there is, by paragraph and reader, as long as the page lives.
    private var versions: [Key: StretchVersions] = [:]
    private var asking: (key: Key, task: Task<Void, Never>)?
    /// The paragraph the grip is under while nothing is pulled.
    private(set) var hovered: NSRange?
    /// The paragraphs, worked out once for each text and only when needed.
    private var page: (version: Int, revision: Int, page: StretchPage)?
    /// What is kept for the ranges that were asked about, for the same text.
    private var known: (version: Int, revision: Int, records: [NSRange: Kept?])?
    private struct Kept { var record: StretchRecord; var isEdited: Bool }
    /// Where the pointer is while the kept words are still being read.
    private var pointed: NSPoint?
    private var textVersion = 0
    /// The room made below the paragraph: the style its last line had, the one
    /// it was given, and a place in that line.
    private var room: (base: NSParagraphStyle, style: NSParagraphStyle, height: CGFloat, index: Int)?
    /// Where the page was when the paragraph was opened, and where the last
    /// `reveal` put it.
    private var scrolled: (from: CGFloat, to: CGFloat)?
    private var willPlace = false

    init(_ environment: StretchEnvironment = .live) { self.environment = environment }

    // MARK: - Setting up

    func install(textView: ContextTextView, scroll: NSScrollView) {
        self.textView = textView
        let layer = PageLayer(over: textView)
        self.layer = layer
        pointer.frame = layer.bounds
        pointer.autoresizingMask = [.width, .height]
        for view in [pointer, canvas, grip] { layer.addSubview(view) }
        canvas.isHidden = true
        grip.isHidden = true
        privacy = environment.privacy(textView)
        pointer.onMove = { [weak self] in self?.hover(at: $0) }
        grip.onGrab = { [weak self] in self?.grab($0) }
        grip.onPull = { [weak self] in self?.pull($0) }
        grip.onLetGo = { [weak self] in self?.letGo() }
        grip.onStep = { [weak self] in self?.step($0) }
        canvas.slider.onSet = { [weak self] in self?.slide(to: $0) }
    }

    // MARK: - What the page tells it

    func textChanged(edit: TextEdit) {
        textVersion += 1
        privacy?.textChanged()
        hideGrip()
        if let index = room?.index { room?.index = edit.place(of: index, lineStart: false) }
        guard var session, let view = textView else { return }
        // Words that changed somewhere else only move the paragraph.
        var range = session.range
        range.location = edit.place(of: range.location, lineStart: false)
        if !edit.touches(session.range), says(session.page, at: range, in: view), isWhole(range, in: view) {
            session.range = range
            self.session = session
            place()
        } else {
            close()
        }
    }

    var isOffering: Bool { session != nil }

    func selectionChanged(_ range: NSRange) {
        if session == nil { hideGrip() }
    }

    func styling(storage: NSTextStorage, lines: NSRange?) {
        // Another note comes in this way, without an edit.
        if lines == nil {
            textVersion += 1
            privacy?.textChanged()
            hideGrip()
        }
        guard let session, let view = textView else { return }
        // After an edit the text is ahead of `range` until `textChanged`.
        guard noteID == session.note, lines != nil || says(session.page, at: session.range, in: view) else { return close() }
        // The text may have another size now.
        if lines == nil { self.session?.fitHeight = 0 }
        canvas.needsDisplay = true
        placeSoon()
    }

    /// The page was laid out: what lies over it goes where its lines are.
    func laidOut() {
        guard session != nil, let view = textView else { return }
        guard view.held != nil else { return place() }
        // An AI's change came in while it was open. It is drawn into these very
        // lines, so what lies over them goes: at once, and its room, which is
        // in the text's attributes, as soon as the page is laid out.
        canvas.isHidden = true
        grip.isHidden = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                if self?.textView?.held != nil { self?.close() }
            }
        }
    }

    /// While a paragraph is open every key is for it. The caret doesn't show
    /// then, so a letter would land somewhere nobody sees.
    func keyDown(_ event: NSEvent) -> Bool {
        guard session != nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.contains(.command) {
            // ⌘Z takes back what shows, which is not in the text yet. Any
            // other command, such as Paste, is for the page as it was.
            close()
            return flags == .command && event.charactersIgnoringModifiers == "z"
        }
        switch event.keyCode {
        // Home, End and the page keys only scroll.
        case 115, 116, 119, 121: return false
        case 36, 76: if flags.isEmpty { finish() }
        case 126: if flags.isEmpty { step(-1) }
        case 125: if flags.isEmpty { step(1) }
        case 123: if flags.isEmpty { slideBy(-1) }
        case 124: if flags.isEmpty { slideBy(1) }
        default: break
        }
        return true
    }

    func escape() -> Bool {
        guard session != nil else { return false }
        close()
        return true
    }

    /// While a paragraph is open: its keys before Vim and the menus have them,
    /// and a click beside it, which ends it.
    private func watch(_ event: NSEvent) -> Bool {
        guard session != nil, let view = textView, let window = view.window, event.window === window else { return false }
        if event.type == .keyDown {
            guard window.firstResponder === view, !view.hasMarkedText() else { return false }
            if event.keyCode == 53 { return escape() }
            return keyDown(event)
        }
        return clicked(at: event.locationInWindow)
    }

    /// True when the click is used up: it was on the page beside the box.
    func clicked(at place: NSPoint) -> Bool {
        guard session != nil, let view = textView, let content = view.window?.contentView else { return false }
        let hit = content.hitTest(content.superview?.convert(place, from: nil) ?? place)
        if let hit, hit === grip || hit.isDescendant(of: canvas) { return false }
        finish()
        return hit?.isDescendant(of: view) == true
    }

    // MARK: - Which paragraphs

    private var noteID: LibraryItemID? { textView?.heldPage?.openEditor.note }

    private var vault: BaseVault? { textView?.heldPage?.openEditor.notes.workspace().vault }

    private var ledger: StretchLedger? { vault.map(environment.ledger) }

    /// The note's place, to know its paragraphs by.
    private var path: String? {
        guard let editor = textView?.heldPage?.openEditor, let note = editor.note else { return nil }
        if let url = editor.notes.url(of: note) { return vault?.relativePath(of: url) }
        guard case .linked(let ref) = note else { return nil }
        return "vault:\(ref.vaultID):\(ref.noteID)"
    }

    /// The page can be pulled at all: a note in prose that can be typed in, no
    /// snippet, and with nothing an AI holds drawn into its lines.
    private var isPage: Bool {
        guard let view = textView, view.stylesAsMarkdown, view.isEditable, view.held == nil, !view.hasMarkedText(), let note = noteID else { return false }
        if case .note(.clipboard, _) = note { return false }
        return true
    }

    /// Whether the words of this note may go to a model now. The same check as
    /// everywhere, and a pack marked Client data stays here too.
    private func mayAsk(now: Bool = false) -> Bool {
        guard let privacy, let text = textView?.textStorage?.string, now ? privacy.mayReadNow() : privacy.mayRead() else { return false }
        return PackManifest.mayOpen(text, ai: nil)
    }

    private var hasKey: Bool {
        let now = Date()
        if let keyCheck, now.timeIntervalSince(keyCheck.at) < 5 { return keyCheck.has }
        let has = environment.hasKey()
        keyCheck = (now, has)
        return has
    }

    private var canAsk: Bool { session?.isFromElsewhere != true && hasKey && mayAsk() }

    /// The page's paragraphs, worked out once for each text.
    private func stretchPage() -> StretchPage? {
        guard let view = textView, let text = view.textStorage?.mutableString else { return nil }
        let ledger = ledger, revision = ledger?.revision ?? 0
        if let page, page.version == textVersion, page.revision == revision { return page.page }
        let found = StretchParagraphs.find(in: text, skipsFirstLine: view.titlesFirstLine) { ledger?.knows($0, of: text) == true }
        page = (textVersion, revision, found)
        return found
    }

    /// The paragraph at a place: a line that was made shorter however short it
    /// is, also when it was changed since, or else a long one.
    private func paragraph(at index: Int) -> NSRange? {
        guard let page = stretchPage() else { return nil }
        let paragraph = page.paragraph(at: index)
        if let line = page.line(at: index), line != paragraph, fullText(for: line) != nil { return line }
        return paragraph
    }

    /// The full text of what stands there, when it was made shorter.
    private func fullText(for range: NSRange) -> Kept? {
        guard let ledger, let text = textView?.textStorage?.mutableString, NSMaxRange(range) <= text.length else { return nil }
        if let known, known.version == textVersion, known.revision == ledger.revision {
            if let kept = known.records[range] { return kept }
        } else {
            known = (textVersion, ledger.revision, [:])
        }
        let words = text.substring(with: range), path = path
        var found: Kept?
        if let record = ledger.record(of: words, in: path) {
            if !record.original.utf8.elementsEqual(words.utf8) { found = Kept(record: record, isEdited: false) }
        } else if let record = ledger.edited(words, in: path), !isInNote(record, besides: range, text) {
            found = Kept(record: record, isEdited: true)
        }
        known?.records[range] = .some(found)
        return found
    }

    /// The short or the full text of a record has its own place in the note,
    /// so what stands in `range` only sounds like it.
    private func isInNote(_ record: StretchRecord, besides range: NSRange, _ text: NSString) -> Bool {
        let after = NSMaxRange(range), others = [NSRange(location: 0, length: range.location), NSRange(location: after, length: text.length - after)]
        for words in [record.text, record.original] where others.contains(where: { text.range(of: words, options: .literal, range: $0).location != NSNotFound }) {
            return true
        }
        let length = record.original.utf16.count
        return stretchPage()?.paragraphs.contains { other in
            NSIntersectionRange(other, range).length == 0 && other.length > length / 2 && other.length < length * 2
                && StretchLedger.isAlike(text.substring(with: other), record.original)
        } == true
    }

    /// Something would come of pulling it: it can be asked about, or its words
    /// are kept here.
    private func canPull(_ range: NSRange) -> Bool { canAsk || fullText(for: range) != nil }

    private func says(_ words: String, at range: NSRange, in view: NSTextView) -> Bool {
        guard let text = view.textStorage?.mutableString, NSMaxRange(range) <= text.length else { return false }
        return text.substring(with: range).utf8.elementsEqual(words.utf8)
    }

    /// Nothing was typed right before or after it on its lines.
    private func isWhole(_ range: NSRange, in view: NSTextView) -> Bool {
        guard let text = view.textStorage?.mutableString else { return false }
        return (range.location == 0 || text.character(at: range.location - 1) == 0x0A)
            && (NSMaxRange(range) == text.length || text.character(at: NSMaxRange(range)) == 0x0A)
    }

    // MARK: - The grip

    /// The pointer near a paragraph's bottom edge brings the grip.
    func hover(at point: NSPoint?) {
        pointed = point
        guard session == nil else { return }
        guard let point, NSEvent.pressedMouseButtons == 0, isPage, let column else { return hideGrip() }
        if !grip.isHidden, grip.frame.contains(point) { return NSCursor.resizeUpDown.set() }
        guard point.x >= column.minX, point.x <= column.maxX else { return hideGrip() }
        // A paragraph that was made shorter must be known as one.
        if let ledger, !ledger.isLoaded {
            hideGrip()
            return ledger.load { [weak self] in self?.hover(at: self?.pointed) }
        }
        // Where the line is costs nothing; only then is the page looked through.
        guard let line = line(endingAt: point), let range = paragraph(at: line.location), NSMaxRange(range) == NSMaxRange(line), canPull(range) else { return hideGrip() }
        show(gripUnder: range)
    }

    /// The line of the text whose bottom edge the pointer is at.
    private func line(endingAt point: NSPoint) -> NSRange? {
        guard let view = textView, let text = view.textStorage?.mutableString else { return nil }
        // Below its last line the pointer is already in the next one, or in the
        // empty one between.
        var place = view.characterIndexForInsertion(at: point)
        for _ in 0..<3 {
            var start = 0, end = 0
            text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: min(place, text.length), length: 0))
            let range = NSRange(location: start, length: end - start)
            if let lines = lines(of: range), point.y >= lines.bottom - 10, point.y <= lines.bottom + 14 { return range }
            guard start > 0 else { return nil }
            place = start - 1
        }
        return nil
    }

    private func show(gripUnder range: NSRange) {
        guard let lines = lines(of: range), let column else { return hideGrip() }
        hovered = range
        grip.spoken = StretchCanvas.words(StretchParagraphs.words(in: (textView?.string as NSString?)?.substring(with: range) ?? ""))
        grip.put(center: column.midX, top: lines.bottom)
        grip.isHidden = false
    }

    private func hideGrip() {
        hovered = nil
        if session == nil { grip.isHidden = true }
    }

    // MARK: - Pulling

    /// From the menu: the paragraph the caret is in. What it gives back says
    /// why that one can't be pulled.
    @discardableResult
    func openAtCaret() -> String? {
        guard session == nil else { return nil }
        ledger?.loadNow()
        guard isPage, let caret = textView?.selectedRange().location, let range = paragraph(at: caret) else { return "Put the caret in a longer paragraph to stretch it." }
        if open(range) { return nil }
        return hasKey ? AIActionError.privateNote.message : ModelError.missingKey.message
    }

    @discardableResult
    func open(_ range: NSRange) -> Bool {
        guard session == nil, isPage else { return false }
        ledger?.loadNow()
        guard canPull(range), let view = textView, let text = view.textStorage?.mutableString, NSMaxRange(range) <= text.length else { return false }
        // Faded words of the writer make room in the same lines.
        for part in view.extensions where part !== self { _ = part.escape() }
        let words = text.substring(with: range), kept = fullText(for: range), record = kept?.record
        let stop = record?.stop ?? .everything, level = record?.level ?? StretchRequest.ownWords, path = path
        session = Session(
            note: noteID, range: range, page: words, original: record?.original ?? words, startStop: stop, startLevel: level,
            stop: stop, level: level, fullLevel: stop == .everything ? level : StretchRequest.ownWords,
            isEdited: kept?.isEdited == true, isFromElsewhere: record.map { path == nil || $0.path != path } ?? false, last: words)
        hovered = nil
        scrolled = view.enclosingScrollView.map { ($0.contentView.bounds.minY, $0.contentView.bounds.minY) }
        view.window?.makeFirstResponder(view)
        view.insertionPointColor = .clear
        measureFit()
        canvas.isHidden = false
        grip.isHidden = false
        monitor.start { [weak self] in self?.watch($0) ?? false }
        ask()
        place()
        return true
    }

    private func grab(_ event: NSEvent) {
        if session == nil {
            guard let range = hovered, open(range) else { return hideGrip() }
        }
        guard let y = pointerHeight(event) else { return }
        grab(at: y)
    }

    /// `y` is the pointer's height on the page.
    func grab(at y: CGFloat) {
        guard session != nil else { return }
        measureFit()
        guard let layout = layout() else { return }
        session?.grab = (y, layout.box)
        session?.pulled = layout.box
        // Someone whose request failed pulls again to ask again.
        ask()
        place()
    }

    private func pull(_ event: NSEvent) {
        guard session?.grab != nil, let y = pointerHeight(event) else { return }
        textView?.autoscroll(with: event)
        pull(to: y)
    }

    func pull(to y: CGFloat) {
        guard let grab = session?.grab, let layout = layout() else { return }
        let edge = min(max(grab.edge + y - grab.pointer, layout.place(of: .oneLine)), layout.full)
        session?.pulled = edge
        choose(layout.stop(at: edge, among: stops))
        place()
    }

    func letGo() {
        guard session?.grab != nil else { return }
        session?.grab = nil
        session?.pulled = nil
        place()
        reveal()
    }

    private func pointerHeight(_ event: NSEvent) -> CGFloat? { textView?.convert(event.locationInWindow, from: nil).y }

    private func choose(_ stop: StretchStop) {
        guard let now = session, now.stop != stop else { return }
        // Its top may have been scrolled out of sight to get at its edge.
        if now.stop == .everything, now.grab == nil { measureFit() }
        session?.stop = stop
        // Pulled all the way it is always the person's own words again.
        if stop == .everything { session?.fullLevel = StretchRequest.ownWords }
        remember()
        ask()
    }

    /// One length shorter (-1) or longer (1).
    func step(_ by: Int) {
        if session == nil, let hovered { open(hovered) }
        // After a failed request, this asks again.
        ask()
        guard let session, let at = stops.firstIndex(of: session.stop), stops.indices.contains(at + by) else { return }
        choose(stops[at + by])
        place()
        reveal()
        announce()
    }

    private func slideBy(_ by: Int) {
        guard canvas.picture?.layout.hasSlider == true else { return }
        canvas.slider.choose(canvas.slider.value + by)
    }

    /// The same length for another reader.
    func slide(to level: Int) {
        guard let now = session else { return }
        session?.level = level
        if now.stop == .everything { session?.fullLevel = level }
        remember()
        ask()
        place()
        announce()
    }

    // MARK: - What shows

    private func level(of stop: StretchStop, in session: Session) -> Int { stop == .everything ? session.fullLevel : session.level }

    private func words(_ stop: StretchStop, in session: Session) -> String? {
        let level = level(of: stop, in: session)
        if stop == .everything, level == StretchRequest.ownWords { return session.original }
        if stop == session.startStop, level == session.startLevel { return session.page }
        return versions[Key(original: session.original, level: level)]?[stop]
    }

    /// The words of the length that is chosen. Nil while they are written.
    var shown: String? { session.flatMap { words($0.stop, in: $0) } }

    /// The lengths there are, or will be when the answer comes.
    var stops: [StretchStop] {
        guard let session else { return [] }
        return StretchStop.allCases.filter { stop in
            words(stop, in: session) != nil || isPending(level(of: stop, in: session), in: session)
        }
    }

    /// A request is on its way.
    var isAsking: Bool { asking != nil }

    private func isPending(_ level: Int, in session: Session) -> Bool { asking?.key == Key(original: session.original, level: level) }

    // MARK: - Asking

    /// Asks for every length at once, unless they are here or on their way.
    private func ask() {
        guard let session, let view = textView else { return }
        // At "Everything" the next pull is to a shorter length.
        let isOwn = session.stop == .everything && session.fullLevel == StretchRequest.ownWords
        let key = Key(original: session.original, level: isOwn ? session.level : level(of: session.stop, in: session))
        guard versions[key] == nil, asking?.key != key, canAsk else { return }
        asking?.task.cancel()
        self.session?.message = nil
        guard let vault else { return }
        let editor = view.heldPage?.openEditor, file = session.note.flatMap { editor?.notes.place(of: $0).file }, note = session.note
        let sent = Self.covered(session.range, of: view.string, page: session.page, original: session.original)
        let refusal: @Sendable () async -> AIActionError? = { [weak self] in
            guard await self?.mayAsk(about: note) == true else { return .privateNote }
            return await Self.isPrivate(file, in: vault) ? .privateNote : nil
        }
        let stretcher = Stretcher(client: environment.client(), textGuard: ContextWindowController.textGuard(vault), maxTokens: environment.maxTokens())
        let request = StretchRequest(text: session.original, level: key.level), window = LargeJobWindowBox(view.window)
        let id: UUID? = if case .note(_, let id)? = note { id } else { nil }
        let task = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                do {
                    let answer = try await stretcher.versions(of: request, sent: sent, noteID: id, refusal: refusal)
                    guard !Task.isCancelled else { return }
                    self?.answered(key, answer)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.failed(key, Self.message(error))
                }
            }
        }
        asking = (key, task)
    }

    /// What the model gets when a password is in the paragraph: the page is
    /// looked through whole, because the word that gives it away may stand in
    /// another line.
    static func covered(_ range: NSRange, of text: String, page: String, original: String) -> String {
        // Words from the ledger are no longer among the note's: put back in
        // their place, they are looked at with the lines around them.
        let ns = text as NSString
        let before = ns.substring(to: range.location), after = ns.substring(from: NSMaxRange(range))
        let whole = page == original ? text : before + original + after
        let start = before.utf8.count, end = start + original.utf8.count
        let spots = BlackOut.cover(whole).spots.filter { $0.source.overlaps(start..<end) }
        guard !spots.isEmpty else { return original }
        let bytes = Array(original.utf8)
        var out: [UInt8] = [], at = 0
        for spot in spots {
            let from = max(0, spot.source.lowerBound - start), to = min(bytes.count, spot.source.upperBound - start)
            out += bytes[at..<max(at, from)]
            out += Array(BlackOut.mark.utf8)
            at = max(at, to)
        }
        out += bytes[at...]
        return String(decoding: out, as: UTF8.self)
    }

    private func mayAsk(about note: LibraryItemID?) -> Bool { session != nil && noteID == note && hasKey && mayAsk(now: true) }

    /// The file as it is on the disk: another program may have made it private,
    /// or a companion may leave out parts of it. The lens asks this too.
    nonisolated static func isPrivate(_ file: URL?, in vault: BaseVault) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard let hidden = try? vault.hiddenFromAIs() else { return true }
            guard let file, FileManager.default.fileExists(atPath: file.path) else { return false }
            guard let data = try? Data(contentsOf: file), !hidden.hides(file, data), CompanionRule(vault: vault).verdict(for: file, bytes: data) == .whole else { return true }
            return !PackManifest.mayOpen(String(decoding: data, as: UTF8.self), ai: nil)
        }.value
    }

    private static func message(_ error: Error) -> String {
        switch error {
        case let error as StretchError: error.message
        case let error as AIActionError: error.message
        case let error as ModelError: error.message
        default: "The AI request failed. Nothing was changed."
        }
    }

    private func answered(_ key: Key, _ answer: StretchVersions) {
        guard asking?.key == key else { return }
        asking = nil
        versions[key] = answer
        settle()
    }

    private func failed(_ key: Key, _ message: String) {
        guard asking?.key == key else { return }
        asking = nil
        session?.message = message
        settle()
    }

    /// Keeps what shows, to dim while something else is written. Read before
    /// the session is changed: `shown` looks at it.
    private func remember() {
        if let shown { session?.last = shown }
    }

    /// After an answer: a length that isn't there gives way to a longer one,
    /// and in the end to what is in the note.
    private func settle() {
        guard let now = session else { return }
        if shown == nil {
            if now.message != nil {
                session?.stop = now.startStop
                session?.level = now.startLevel
                session?.fullLevel = now.startStop == .everything ? now.startLevel : StretchRequest.ownWords
            } else if now.stop == .everything {
                session?.fullLevel = StretchRequest.ownWords
                session?.message = StretchError.unusable.message
            } else {
                let longer = StretchStop.allCases.drop { $0 != now.stop }.dropFirst()
                choose(longer.first { words($0, in: now) != nil } ?? .everything)
            }
        }
        remember()
        place()
        announce()
    }

    // MARK: - Done

    /// Puts what shows in the note, as one undo step. Nothing while the edge is
    /// held; and what isn't written yet can't be put anywhere.
    func finish() {
        guard let now = session, now.grab == nil, let view = textView else { return }
        guard let words = shown, !words.utf8.elementsEqual(now.page.utf8), view.held == nil, noteID == now.note, says(now.page, at: now.range, in: view) else { return close() }
        if !words.utf8.elementsEqual(now.original.utf8) {
            let record = StretchRecord(at: Date(), path: path, text: words, original: now.original, stop: now.stop, level: level(of: now.stop, in: now))
            guard ledger?.keep(record) == true else {
                session?.message = "The full text couldn’t be kept, so nothing was changed."
                return place()
            }
        }
        close()
        let selection = view.selectedRange()
        // In Vim's Insert mode the page keeps one step open: this is its own.
        view.closeUndoStep()
        view.breakUndoCoalescing()
        view.writeForThem { view.insertText(words, replacementRange: now.range) }
        view.nameLastStep("Stretch")
        view.closeUndoStep()
        view.breakUndoCoalescing()
        let end = NSMaxRange(now.range), grown = (words as NSString).length - now.range.length
        if NSMaxRange(selection) <= now.range.location {
            view.setSelectedRange(selection)
        } else if selection.location >= end {
            view.setSelectedRange(NSRange(location: selection.location + grown, length: selection.length))
        } else {
            view.setSelectedRange(NSRange(location: end + grown, length: 0))
        }
    }

    /// Everything as it was. The lengths that were asked for stay for next time.
    func close() {
        guard session != nil else { return }
        session = nil
        asking?.task.cancel()
        asking = nil
        monitor.stop()
        canvas.isHidden = true
        canvas.picture = nil
        hideGrip()
        guard let view = textView else { return }
        // Vim's block has no caret beside it.
        if let vim = view.vim { vim.refresh() } else { view.insertionPointColor = ContextTheme.accent }
        takeRoomBack()
        if view.held != nil { view.needsLayout = true } else if view.heightForChips != 0 { view.heightForChips = 0 }
    }

    // MARK: - Where it goes

    /// The page's column, in the text view's numbers.
    private var column: NSRect? {
        guard let view = textView, let width = view.textContainer?.size.width, width > 40, width < 10_000 else { return nil }
        return NSRect(x: view.textContainerOrigin.x, y: 0, width: width, height: view.bounds.height)
    }

    /// Top and bottom of a paragraph's lines, the design's room around each
    /// included. Nil while it isn't laid out.
    private func lines(of range: NSRange) -> (top: CGFloat, bottom: CGFloat)? {
        guard let view = textView, view.window != nil, range.length > 0, let layout = view.textLayoutManager,
              let start = layout.location(layout.documentRange.location, offsetBy: range.location),
              let last = layout.location(start, offsetBy: range.length - 1),
              let text = NSTextRange(location: start, end: last) else { return nil }
        layout.ensureLayout(for: text)
        guard let first = layout.textLayoutFragment(for: start), let top = first.textLineFragments.first,
              let end = layout.textLayoutFragment(for: last), let bottom = end.textLineFragments.last(where: { $0.characterRange.length > 0 }) else { return nil }
        let natural = ContextTheme.naturalLine(view.look.bodyFont), lead = view.look.lead, origin = view.textContainerOrigin.y
        return (
            first.layoutFragmentFrame.minY + top.typographicBounds.minY + origin - lead,
            end.layoutFragmentFrame.minY + bottom.typographicBounds.minY + origin + natural + lead)
    }

    /// Where the page goes back to: where it was when the paragraph was
    /// opened, or where the person has scrolled to since.
    private func home(_ clip: NSClipView) -> CGFloat {
        let now = clip.bounds.minY
        return scrolled.flatMap { abs($0.to - now) < 1 ? $0.from : nil } ?? now
    }

    /// How tall the whole may be so that the slider stays in sight. When the
    /// top is out of sight now, `reveal` brings it to the top of the page.
    private func measureFit() {
        guard let view = textView, let session, let lines = lines(of: session.range), let clip = view.enclosingScrollView?.contentView else { return }
        let below = layout()?.below ?? 138
        let top = max(view.topFade, lines.top - StretchLayout.pad - home(clip))
        self.session?.fit = clip.bounds.height - top - below - 48
        self.session?.fitHeight = clip.bounds.height
    }

    private func hintText(_ session: Session) -> String {
        session.message ?? (session.isEdited ? Self.hintEdited : hasSlider ? Self.hint : Self.hintWithoutAI)
    }

    private var hasSlider: Bool { canAsk }

    func layout() -> StretchLayout? {
        guard let session, let view = textView, let column, let lines = lines(of: session.range) else { return nil }
        let line = view.look.line
        func height(_ words: String?, or guess: CGFloat) -> CGFloat {
            guard let words else { return guess }
            if words.utf8.elementsEqual(session.page.utf8) { return lines.bottom - lines.top }
            return StretchText.height(StretchText.attributed(words, view.look), width: column.width, view.look)
        }
        let everything = height(words(.everything, in: session) ?? session.original, or: line)
        let isWide = view.bounds.width - column.maxX >= StretchLayout.side + 16 + 14 + 76
        let hint = StretchCanvas.hint(hintText(session), isMessage: false).boundingRect(
            with: NSSize(width: StretchCanvas.hintWidth(column: column.width, wide: isWide && hasSlider), height: 400), options: .usesLineFragmentOrigin).height
        return StretchLayout(
            oneLine: height(words(.oneLine, in: session), or: line),
            keyPoints: height(words(.keyPoints, in: session), or: line * max(2, min(4, (everything / line / 6).rounded()))),
            everything: everything, fit: session.fit, stop: session.stop, pulled: session.pulled, isWide: isWide, hasSlider: hasSlider,
            hint: max(22, ceil(hint) + 4))
    }

    private func placeSoon() {
        guard !willPlace else { return }
        willPlace = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                self?.willPlace = false
                guard let self, self.session != nil else { return }
                // A new look gives the page its caret back.
                self.textView?.insertionPointColor = .clear
                self.place()
                self.makeRoom()
            }
        }
    }

    private func place() {
        guard textView?.held == nil else { return }
        if let height = textView?.enclosingScrollView?.contentView.bounds.height, let session, session.fitHeight != height { measureFit() }
        guard let session, let view = textView, let column, let lines = lines(of: session.range), let layout = layout() else { return }
        let words = shown, text = words ?? session.last
        let picture = StretchCanvas.Picture(
            layout: layout, column: column, words: text.utf8.elementsEqual(session.page.utf8) ? .page : .over(StretchText.attributed(text, view.look)),
            isWaiting: words == nil, stops: stops, count: StretchParagraphs.words(in: text), of: StretchParagraphs.words(in: session.original),
            hint: hintText(session), isMessage: session.message != nil || session.isEdited, lead: view.look.lead)
        // Never less than what it lies over.
        let natural = lines.bottom - lines.top + 2 * StretchLayout.pad
        let frame = NSRect(x: 0, y: (lines.top - StretchLayout.pad).rounded(), width: view.bounds.width, height: ceil(max(layout.total, natural)))
        if canvas.frame != frame { canvas.frame = frame }
        if canvas.picture != picture {
            canvas.picture = picture
            view.window?.invalidateCursorRects(for: canvas)
        }
        canvas.slider.set(level(of: session.stop, in: session))
        grip.put(center: column.midX, top: frame.minY + layout.box - 6)
        grip.spoken = "\(StretchCanvas.title(session.stop)), \(StretchCanvas.words(picture.count)) of \(picture.of)"
        if !hasRoom(roomNeeded(frame, lines), at: lastIndex(session)) { placeSoon() }
        if view.heightForChips != frame.maxY { view.heightForChips = frame.maxY }
    }

    private func roomNeeded(_ frame: NSRect, _ lines: (top: CGFloat, bottom: CGFloat)) -> CGFloat { max(0, ceil(frame.maxY - lines.bottom)) }

    private func lastIndex(_ session: Session) -> Int { max(session.range.location, NSMaxRange(session.range) - 1) }

    private func style(at index: Int) -> NSParagraphStyle? {
        guard let storage = textView?.textStorage, index < storage.length else { return nil }
        return storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle ?? .default
    }

    /// False as well when the page was restyled, which takes the room away.
    private func hasRoom(_ height: CGFloat, at index: Int) -> Bool {
        guard let room else { return height == 0 }
        guard room.height == height, let now = style(at: index) else { return false }
        return now.isEqual(room.style)
    }

    /// The lines below the paragraph go down, out from under the slider. A
    /// display attribute only; the text is as it was.
    private func makeRoom() {
        guard let session, let lines = lines(of: session.range), !canvas.isHidden else { return }
        let height = roomNeeded(canvas.frame, lines), index = lastIndex(session)
        guard !hasRoom(height, at: index) else { return }
        takeRoomBack()
        guard height > 0, let base = style(at: index), let next = base.mutableCopy() as? NSMutableParagraphStyle else { return }
        next.paragraphSpacing += height
        setStyle(next, at: index)
        room = (base, next, height, index)
    }

    private func takeRoomBack() {
        guard let room else { return }
        self.room = nil
        if style(at: room.index)?.isEqual(room.style) == true { setStyle(room.base, at: room.index) }
    }

    private func setStyle(_ style: NSParagraphStyle, at index: Int) {
        guard let storage = textView?.textStorage, index < storage.length else { return }
        storage.beginEditing()
        storage.addAttribute(.paragraphStyle, value: style, range: storage.mutableString.lineRange(for: NSRange(location: index, length: 0)))
        storage.endEditing()
    }

    /// The box and its slider come into sight when the edge is let go of, and
    /// the page goes no further from where it was than that takes.
    private func reveal() {
        guard let session, let view = textView, let clip = view.enclosingScrollView?.contentView, let layout = canvas.picture?.layout, !canvas.isHidden else { return }
        let now = clip.bounds.minY
        let from = home(clip)
        let height = clip.bounds.height, top = canvas.frame.minY - view.topFade, bottom = canvas.frame.minY + layout.total
        var to = max(from, bottom - height)
        // All of a long one is taller than the window: then its edge counts.
        if session.stop != .everything || bottom - top <= height { to = min(to, top) }
        to = clip.constrainBoundsRect(NSRect(x: clip.bounds.minX, y: to, width: clip.bounds.width, height: height)).minY
        scrolled = (from, to)
        guard abs(to - now) >= 1 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: to))
        view.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    private func announce() {
        guard let window = textView?.window, session != nil else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: session?.message ?? (shown == nil ? "Writing" : grip.spoken), .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    deinit { asking?.task.cancel() }
}

/// Sees the window's keys and clicks while a paragraph is open, and stops when
/// the page goes.
private final class StretchMonitor: @unchecked Sendable {
    private var token: Any?

    @MainActor func start(_ take: @escaping @MainActor (NSEvent) -> Bool) {
        stop()
        token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated { take(event) } ? nil : event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    deinit { stop() }
}
