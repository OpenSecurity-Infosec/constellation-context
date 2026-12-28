import AppKit
import ContextAI
import ContextDomain
import ContextStore
import ContextVault
import Observation

/// What trying on a copy needs from the rest of the app. The live one reads
/// the real settings and Keychain; tests pass their own.
@MainActor
struct CopyEnvironment {
    var hasKey: () -> Bool
    /// The client for this job, made the way the app makes them: with the
    /// meter's gate and sink in it.
    var client: () -> ModelClient
    /// The most tokens one request may use, from Settings → Models.
    var maxTokens: () -> Int? = { ContextSettings.shared.models.resolved(ModelJob.goBig.rawValue)?.maxTokens }
    var now: () -> Date = Date.init
    var writer = WriterLedger.shared

    static var live: CopyEnvironment {
        CopyEnvironment(hasKey: WriterEnvironment.live.hasKey, client: { AIConfig.client(for: .goBig) })
    }
}

/// One piece, as a card shows it.
struct CopyCard: Identifiable, Equatable {
    enum Kind: Equatable {
        /// The note says this, or did before the person went on writing in it.
        case same
        /// It does since the piece was taken over.
        case taken
        /// The note has its own version of it.
        case changed
        /// The note has nothing like it.
        case fresh
    }

    var id: Int
    var title: String
    var detail: String
    /// All of it, for reading.
    var text: String
    var kind = Kind.same
    /// The note's own version of it.
    var mine: Int?
    /// It has a number or a link the note doesn't have.
    var saysMore = false

    var canBeTaken: Bool { kind == .changed || kind == .fresh }
}

/// All the cards, worked out from the note's text and the copy's. A long note
/// takes a while, so this can be made away from the main thread.
private struct CopySheet: Sendable {
    var title: String?
    var mine: [CopyCard] = []
    var theirs: [CopyCard] = []
    var words: [String] = []
    var cut: Int?
    var canTakeAll = false

    init() {}

    init(text: String, file: CopiedFile?, others: [CopiedFile], facts: CopyFacts?) {
        guard let file else {
            let note = NotePieces(text)
            take(note)
            return
        }
        let taking = CopyTaking(note: text, file: file, others: others), now = taking.pieces.now, copy = taking.pieces.changed.pieces, match = taking.match
        take(now)
        cut = taking.pieces.cut
        canTakeAll = taking.takingAll() != nil
        let before = Set(taking.pieces.original.pieces.map(\.words))
        theirs = copy.enumerated().map { index, piece in
            var card = Self.card(piece, id: index)
            card.mine = match.mine[index]
            let was = card.mine.map { now.pieces[$0] }
            if !taking.changes(index) {
                card.kind = before.contains(piece.words) ? .same : .taken
                let isWhole = was?.words == piece.words
                if card.kind == .taken { card.detail = isWhole ? "In your note now" : "In your note, changed since" } else if !isWhole { card.detail = "You changed it since" }
            } else if let was {
                card.kind = .changed
                card.detail = CopyModel.change(from: was, to: piece, moved: match.moved.contains(index) ? (index, copy.count) : nil)
            } else {
                card.kind = .fresh
            }
            card.saysMore = card.canBeTaken && facts?.isExceeded(by: piece.words) == true
            return card
        }
    }

    private mutating func take(_ note: NotePieces) {
        title = note.title.map(LensText.plain).flatMap { $0.isEmpty ? nil : $0 }
        mine = note.pieces.enumerated().map { Self.card($1, id: $0) }
        words = note.pieces.map(\.words)
    }

    private static func card(_ piece: NotePiece, id: Int) -> CopyCard {
        let lines = piece.words.split(separator: "\n").map(plain).filter { !$0.isEmpty }
        // A paragraph has no heading: its first line stands for one.
        return CopyCard(id: id, title: piece.heading.map(LensText.plain) ?? lines.first ?? "", detail: lines.dropFirst().first ?? "", text: lines.dropFirst().joined(separator: "\n"))
    }

    /// A line as it is read, without the marks in front.
    private static func plain(_ line: Substring) -> String {
        LensText.plain(String(unmarked(line)))
    }

    /// By hand: a pattern takes a tenth of a second for the lines of a long note.
    private static func unmarked(_ line: Substring) -> Substring {
        let words = line.drop(while: \.isWhitespace), hashes = words.prefix { $0 == "#" }.count
        let rest = words.dropFirst(max(hashes, 1)), isSpaced = rest.first?.isWhitespace == true
        if hashes > 0 { return hashes <= 6 && isSpaced ? rest.drop(while: \.isWhitespace) : line }
        if words.first == ">" { return rest.drop(while: \.isWhitespace) }
        guard isSpaced, let mark = words.first, "-*+".contains(mark) else { return line }
        let item = rest.drop(while: \.isWhitespace), after = item.dropFirst(3)
        guard item.first == "[", item.dropFirst(2).first == "]", after.first?.isWhitespace == true else { return item }
        return after.drop(while: \.isWhitespace)
    }
}

/// One note beside what an AI tried on a copy of it (board 31). The note
/// changes only when a piece is taken over, one undo step each.
@MainActor
@Observable
final class CopyModel {
    /// A piece on its way over, under the pointer. Places are the window's.
    struct Drag: Equatable {
        var piece: Int
        var pointer: CGPoint
        /// From the card's corner to the pointer.
        var grab: CGSize
    }

    /// Where a piece would go if it were let go now.
    struct Landing: Equatable {
        var place: CopyPlace
        /// Above this card of the note, or below the last one.
        var gap: Int?
        /// In the place of this one.
        var replaces: Int?
        /// The note's own version, which goes from where it is.
        var leaves: Int?
    }

    static let untouched = "Your note is untouched until you take something."

    @ObservationIgnored let notes: OpenNotes
    @ObservationIgnored let note: LibraryItemID
    @ObservationIgnored private let environment: CopyEnvironment
    @ObservationIgnored let undo = UndoManager()
    /// The step just undone or redone could not be.
    @ObservationIgnored private var isRefused = false
    /// The window a question about a large job is asked at.
    @ObservationIgnored weak var window: NSWindow?
    /// A note changed, by its place in the vault.
    @ObservationIgnored var onChanged: ((String) -> Void)?
    /// The keys go back to the page, from the field.
    @ObservationIgnored var onKeysBack: (() -> Void)?

    private(set) var title = ""
    private(set) var mine: [CopyCard] = []
    private(set) var theirs: [CopyCard] = []
    /// The copies of this note, the newest first.
    private(set) var copies: [NoteCopy] = []
    /// Copies of any note that are old enough to be asked about.
    private(set) var old: [NoteCopy] = []
    private(set) var chosenID: String?
    private(set) var asking: CopyIdea?
    private(set) var notice: String?
    /// The person says it in their own words.
    var isSaying = false
    var words = ""

    private(set) var drag: Drag?
    /// Esc put the piece back; the mouse is still down.
    @ObservationIgnored private var isGivenUp = false
    /// The cards of the note, where they are in the window.
    var places: [Int: CGRect] = [:]
    /// The corners of the copy's cards.
    @ObservationIgnored var corners: [Int: CGPoint] = [:]
    @ObservationIgnored var divider: CGFloat = 0
    /// The card the keys are on.
    private(set) var focus: Int?
    /// Cards of the copy that show all their words.
    private(set) var open: Set<Int> = []
    /// Cards of the note that do, besides those beside an open one of the copy.
    private var openMine: Set<Int> = []

    @ObservationIgnored private var task: Task<Void, Never>?
    /// The words of the note's pieces.
    @ObservationIgnored private var mineWords: [String] = []
    /// Where both sides are cut now.
    @ObservationIgnored private var cut: Int?

    /// What the cards were last made from, or are being made from.
    private struct Made: Equatable {
        var text: String?
        var copy: String?
        var path: String?
    }
    @ObservationIgnored private var made: Made?
    @ObservationIgnored private(set) var timesMade = 0
    @ObservationIgnored private var making: Task<Void, Never>?
    /// Every copy there is, and which files they were read from.
    @ObservationIgnored private var all: (version: [String], path: String?, copies: [NoteCopy])?
    /// The numbers and links in what the chosen copy was made from.
    @ObservationIgnored private var facts: (copy: String, facts: CopyFacts)?

    init(note: LibraryItemID, notes: OpenNotes, environment: CopyEnvironment = .live) {
        (self.note, self.notes, self.environment) = (note, notes, environment)
        undo.groupsByEvent = false
        refresh()
    }

    private var workspace: Workspace { notes.workspace() }

    /// Its place in the vault now. A note can get another name while this is open.
    var path: String? { notes.url(of: note).flatMap(workspace.vault.relativePath(of:)) }

    var chosen: NoteCopy? { copies.first { $0.id == chosenID } }

    var taken: Int { theirs.count { $0.kind == .taken } }
    private(set) var canTakeAll = false
    /// Why there is nothing to try: the note is in the trash, or gone.
    private(set) var missing: String?

    /// The buttons over the copy: what is suggested, and what was asked for in
    /// the person's own words.
    var ideas: [CopyIdea] {
        let known = CopyIdea.suggested
        return known + copies.reversed().filter { copy in !known.contains { $0.name == copy.name } }.map { CopyIdea(name: $0.name, ask: $0.ask) }
            + [asking].compactMap { $0 }.filter { !known.contains($0) }
    }

    func isShown(_ idea: CopyIdea) -> Bool {
        chosen.map { $0.name == idea.name && $0.ask == idea.ask } ?? (asking == idea)
    }

    /// The line on the pill.
    var status: String {
        if drag != nil { return "1 piece on its way over" }
        return switch taken {
        case 0: "Nothing taken yet"
        case 1: "1 piece taken"
        default: "\(taken) pieces taken"
        }
    }

    // MARK: - What shows

    /// Reads the note and its copies again: another program or another window
    /// may have changed them.
    func refresh() {
        readCopies()
        lay()
    }

    /// The same for news that comes on its own, at every pause in typing: does
    /// nothing when nothing here changed, and works away from the main thread
    /// when it is only the note.
    func refreshSoon() {
        guard !readCopies() else { return lay() }
        let text = noteText()
        guard made != Made(text: text, copy: chosenID, path: path) else { return }
        guard let text, let work = work(on: text) else { return lay() }
        making = Task { [weak self] in
            let sheet = await Task.detached(priority: .userInitiated) { work() }.value
            // Something newer is on its way, or there already.
            guard let self, !Task.isCancelled else { return }
            show(sheet)
        }
    }

    /// The note with the latest typing, or as another program saved it a moment
    /// ago. Nil when it isn't there to be tried on a copy.
    private func noteText() -> String? {
        guard case .note(let pad, let id) = note else { return path.flatMap(workspace.textForCopy(of:)) }
        let (text, isNews) = workspace.textForCopy(of: id, in: pad)
        if isNews { notes.followAll(asStep: false) }
        return text
    }

    /// True when there are others now, or one was chosen or lost.
    @discardableResult
    private func readCopies() -> Bool {
        let version = workspace.copiesVersion(), path = path, before = chosenID
        let isNew = all.map { $0.version != version || $0.path != path } ?? true
        if isNew {
            all = (version, path, workspace.copies())
            copies = (all?.copies ?? []).filter { copy in path.map { copy.file($0) != nil } ?? false }
            if let facts, !copies.contains(where: { $0.id == facts.copy }) { self.facts = nil }
        }
        let old = (all?.copies ?? []).filter { $0.isOld(at: environment.now()) }
        if old != self.old { self.old = old }
        if chosen == nil, asking == nil { chosenID = copies.first?.id }
        return isNew || chosenID != before
    }

    private func lay() {
        let text = noteText()
        guard let text, let work = work(on: text) else {
            making?.cancel()
            made = Made(text: nil, copy: chosenID, path: path)
            let name = title
            show(CopySheet())
            // As it was called here a moment ago.
            if !name.isEmpty { title = name }
            if case .note(let pad, let id) = note, workspace.store(for: pad).note(id: id)?.isTrashed == true { missing = "This note is in the trash." } else { missing = "This note is gone." }
            return
        }
        show(work())
    }

    /// What makes the cards. Whatever was being made before is dropped.
    private func work(on text: String) -> (@Sendable () -> CopySheet)? {
        making?.cancel()
        guard let path else { return nil }
        made = Made(text: text, copy: chosenID, path: path)
        timesMade += 1
        let file = chosen?.file(path), others = copies.filter { $0.id != chosenID }.compactMap { $0.file(path) }
        if let chosenID, let file, facts?.copy != chosenID { facts = (chosenID, CopyFacts(file.original)) }
        return { [facts = facts?.facts] in CopySheet(text: text, file: file, others: others, facts: facts) }
    }

    private func show(_ sheet: CopySheet) {
        (mine, theirs, mineWords, cut) = (sheet.mine, sheet.theirs, sheet.words, sheet.cut)
        (canTakeAll, missing) = (sheet.canTakeAll, nil)
        title = sheet.title ?? path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? (title.isEmpty ? "Note" : title)
        if let focus, focus >= theirs.count { self.focus = nil }
        open = open.filter { $0 < theirs.count }
        if let drag, !theirs.indices.contains(drag.piece) || !theirs[drag.piece].canBeTaken { self.drag = nil }
    }

    /// What is different about a piece the note has its own version of.
    nonisolated static func change(from was: NotePiece, to now: NotePiece, moved: (place: Int, of: Int)?) -> String {
        var parts: [String] = []
        if let moved { parts.append(moved.place == 0 ? "Moved to the front" : moved.place == moved.of - 1 ? "Moved to the back" : "Moved") }
        let (before, after) = (length(was.body), length(now.body))
        parts.append(before == after ? "in other words" : moved == nil ? "\(after) instead of \(before)" : after)
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    nonisolated static func length(_ text: String) -> String {
        let words = LensText.wordCount(text)
        return switch words {
        case 1: "1 word"
        case ..<150: "\(words) words"
        case ..<340: "half a page"
        case ..<680: "one page"
        default: "\(Int((Double(words) / 450).rounded())) pages"
        }
    }

    // MARK: - Asking

    /// Shows what was tried before, or has it tried now.
    func pick(_ idea: CopyIdea) {
        guard missing == nil else { return }
        if asking == idea { return choose(nil) }
        if let there = copies.first(where: { $0.name == idea.name && $0.ask == idea.ask }) { return choose(there.id) }
        ask(idea)
    }

    /// The person's own words, from the field.
    func say() {
        let idea = CopyIdea(words: words)
        guard !idea.ask.isEmpty else { return stopSaying() }
        words = ""
        stopSaying()
        pick(idea)
    }

    func stopSaying() {
        isSaying = false
        onKeysBack?()
    }

    private func choose(_ id: String?) {
        guard chosenID != id else { return }
        (chosenID, notice, focus, open) = (id, nil, nil, [])
        cancelDrag()
        lay()
    }

    private func ask(_ idea: CopyIdea) {
        guard asking == nil else { return notice = "One at a time. Stop the other one, or wait for it." }
        // Another program may have made the note private a moment ago.
        notes.beforeChange()
        let vault = workspace.vault
        guard let whole = noteText() else { return notice = "Only notes in Context’s own vault can be tried on a copy." }
        do { _ = try vault.hiddenFromAIs() } catch { return notice = HiddenListError.messageForPerson }
        if let why = whyNot() { return notice = why.message }
        guard environment.hasKey() else { return notice = ModelError.missingKey.message }
        let text = OpenNotes.shown(whole), pieces = NotePieces(text)
        guard !pieces.pieces.isEmpty else { return notice = "There is nothing below the title to try." }

        // Blacked out with the whole note in sight: the word that gives a
        // password away may stand in the front matter.
        let body = MarkdownDocument(parsing: text).body, length = (body as NSString).length
        let sent = StretchExtension.covered(NSRange(location: (text as NSString).length - length, length: length), of: text, page: body, original: body)
        let file = notes.url(of: note)
        let refusal: @Sendable () async -> AIActionError? = { [weak self] in
            // The window is closed: nobody waits for it.
            guard let self else { return .privateNote }
            if let why = await self.whyNot() { return why }
            return await StretchExtension.isPrivate(file, in: vault) ? .privateNote : nil
        }
        let asker = CopyAsker(client: environment.client(), textGuard: ContextWindowController.textGuard(vault), maxTokens: environment.maxTokens())
        let id: UUID? = if case .note(_, let id) = note { id } else { nil }
        let window = LargeJobWindowBox(window)
        choose(nil)
        (asking, notice) = (idea, nil)
        task = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                do {
                    let reply = try await asker.copy(for: CopyRequest(text: sent, idea: idea), noteID: id, refusal: refusal)
                    guard !Task.isCancelled else { return }
                    self?.answered(idea, reply, original: whole)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.failed(Self.message(error))
                }
            }
        }
    }

    /// Whether the note as it is now may go to a model. The same check as
    /// everywhere, and a pack marked Client data stays here too.
    private func whyNot() -> AIActionError? {
        guard let text = noteText() else { return .privateNote }
        guard PackManifest.mayOpen(text, ai: nil) else { return .clientData }
        return ContextWindowController.mayRead(text, of: notes.url(of: note), in: workspace.vault) ? nil : .privateNote
    }

    private static func message(_ error: Error) -> String {
        switch error {
        case let error as CopyAskError: error.message
        case let error as AIActionError: error.message
        case let error as ModelError: error.message
        default: "The AI request failed. Your note is as it was."
        }
    }

    private func answered(_ idea: CopyIdea, _ reply: CopyReply, original: String) {
        (asking, task) = (nil, nil)
        let was = NotePieces(original)
        guard let path, let changed = was.rewritten(reply.text) else { return failed(CopyAskError.empty.message) }
        let copy = NoteCopy(
            name: idea.name, ask: idea.ask, agent: ModelsTabView.displayName(reply.model), made: environment.now(),
            files: [CopiedFile(path: path, original: original, changed: changed)])
        guard copy.files[0].changedPieces.pieces.map(\.words) != was.pieces.map(\.words) else { return failed("The AI changed nothing, so there is no copy.") }
        do { try workspace.apply(.copy(.keep(copy))) } catch { return failed("The copy couldn’t be kept. Your note is as it was.") }
        // Someone who went to look at another copy stays there.
        let isWaiting = chosenID == nil
        refresh()
        if isWaiting { choose(copy.id) }
        tell("\(idea.name): \(theirs.count) pieces")
    }

    private func failed(_ message: String) {
        (asking, task) = (nil, nil)
        if chosenID == nil { chosenID = copies.first?.id }
        lay()
        // The page says it when the note is gone.
        notice = missing == nil ? message : nil
        tell(message)
    }

    func stopAsking() {
        task?.cancel()
        guard asking != nil else { return }
        (asking, task) = (nil, nil)
        if chosenID == nil { chosenID = copies.first?.id }
        lay()
    }

    // MARK: - Dragging

    /// The pointer pulls at a card, or goes on pulling.
    func pull(_ piece: Int, start: CGPoint, to pointer: CGPoint) {
        if drag == nil {
            guard !isGivenUp, theirs.indices.contains(piece), theirs[piece].canBeTaken else { return }
            (notice, focus) = (nil, nil)
            let corner = corners[piece] ?? start
            // What is carried is the closed card, however tall this one is.
            drag = Drag(piece: piece, pointer: pointer, grab: CGSize(width: start.x - corner.x, height: min(start.y - corner.y, CopyMetrics.card)))
        }
        drag?.pointer = pointer
    }

    /// Let go: over the note it goes in, anywhere else it goes back.
    func letGo() {
        isGivenUp = false
        guard let drag else { return }
        let landing = landing
        self.drag = nil
        if let landing { take(drag.piece, at: landing.place) }
    }

    func cancelDrag() {
        guard drag != nil else { return }
        drag = nil
        isGivenUp = true
    }

    /// Where the piece would go now.
    var landing: Landing? {
        guard let drag, drag.pointer.x < divider, theirs.indices.contains(drag.piece) else { return nil }
        let own = theirs[drag.piece].mine, count = mine.count
        guard count > 0 else { return Landing(place: .end, gap: 0) }
        func edge(_ gap: Int) -> CGFloat? { gap < count ? places[gap].map { $0.minY - 7 } : places[count - 1].map { $0.maxY + 7 } }
        let far = CGFloat.greatestFiniteMagnitude
        guard let gap = (0...count).min(by: { abs((edge($0) ?? far) - drag.pointer.y) < abs((edge($1) ?? far) - drag.pointer.y) }) else { return nil }
        if let own, gap == own || gap == own + 1 { return Landing(place: .own, replaces: own) }
        return Landing(place: gap < count ? .above(words: mineWords[gap], near: gap) : .end, gap: gap, leaves: own)
    }

    // MARK: - Taking

    @discardableResult
    func take(_ piece: Int, at place: CopyPlace = .own) -> Bool {
        guard let chosen, let path, theirs.indices.contains(piece), theirs[piece].canBeTaken else { return false }
        return take("Take “\(theirs[piece].title)”", .take(copy: chosen.id, path: path, piece: piece, at: place, cut: cut))
    }

    @discardableResult
    func takeAll() -> Bool {
        guard let chosen, let path else { return false }
        return take("Take It All", .takeAll(copy: chosen.id, path: path))
    }

    private func take(_ name: String, _ command: CopyCommand) -> Bool {
        guard let done = change(command) else { return false }
        environment.writer.wrote(done.after, replacing: done.before, in: done.path)
        remember(name) { $0.putBack(done, name) }
        let kept = [
            done.keptYours ? "You changed the note since this copy was made. Your words are all still in it." : nil,
            done.keptHidden ? "The AI couldn’t see your passwords, so their lines are still in your note." : nil,
        ].compactMap { $0 }
        if !kept.isEmpty { notice = kept.joined(separator: " ") }
        tell(status)
        return true
    }

    private func putBack(_ done: CopyTaken, _ name: String) {
        guard let back = change(.putBack(done)) else {
            // Nothing happened, so the same step has to be there again. What is
            // remembered now is for the other way: `undoLast` goes that way at
            // once, and nothing else is forgotten.
            isRefused = true
            return remember(name) { $0.remember(name) { $0.putBack(done, name) } }
        }
        remember(name) { $0.putBack(back, name) }
    }

    /// One change to the note, which an open page of it gets as one undo step.
    private func change(_ command: CopyCommand) -> CopyTaken? {
        notes.beforeChange()
        defer {
            notes.afterChange()
            refresh()
        }
        do {
            notice = nil
            guard case .taken(let done) = try workspace.apply(.copy(command)) else { return nil }
            onChanged?(done.path)
            return done
        } catch {
            notice = switch error {
            case CopyError.nothingToTake: "Your note says this already."
            case CopyError.noSuchCopy: "This copy is gone."
            case WorkspaceError.changedSince: "You changed the same words since, so nothing was changed."
            case WorkspaceError.notWritable: "This note’s file is locked, so nothing was changed."
            default: "The note couldn’t be changed."
            }
            return nil
        }
    }

    private func remember(_ name: String, _ back: @escaping @MainActor (CopyModel) -> Void) {
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: self) { back($0) }
        undo.setActionName(name)
        undo.endUndoGrouping()
    }

    func undoLast() {
        guard undo.canUndo else { return }
        isRefused = false
        undo.undo()
        if isRefused { undo.redo() }
    }

    func redoLast() {
        guard undo.canRedo else { return }
        isRefused = false
        undo.redo()
        if isRefused { undo.undo() }
    }

    // MARK: - Throwing away

    func throwAway() { if let chosen { throwAway([chosen], "Throw the Copy Away") } }

    func throwOldAway() { throwAway(old, "Throw Old Copies Away") }

    /// They are asked about again in 14 days.
    func keepOld() {
        for var copy in old {
            copy.kept = environment.now()
            _ = try? workspace.apply(.copy(.keep(copy)))
        }
        refresh()
    }

    private func throwAway(_ gone: [NoteCopy], _ name: String) {
        cancelDrag()
        notice = nil
        do { try workspace.apply(.copy(.throwAway(ids: gone.map(\.id)))) } catch { notice = "The copy couldn’t be thrown away." }
        (focus, open) = (nil, [])
        refresh()
        remember(name) { $0.bringBack(gone, name) }
    }

    private func bringBack(_ gone: [NoteCopy], _ name: String) {
        for copy in gone { _ = try? workspace.apply(.copy(.keep(copy))) }
        refresh()
        choose(gone.first { copy in copies.contains { $0.id == copy.id } }?.id ?? chosenID)
        remember(name) { $0.throwAway(gone, name) }
    }

    /// "Half the length (Larkspur report), Told as an attack (Sample)".
    var oldNames: String {
        let names = old.prefix(3).map { copy in
            let file = copy.files[0], name = ((file.path as NSString).lastPathComponent as NSString).deletingPathExtension
            return "\(copy.name) (\(file.originalPieces.title.map(LensText.plain) ?? name))"
        }
        return names.joined(separator: ", ") + (old.count > 3 ? " and \(old.count - 3) more" : "")
    }

    // MARK: - Keys

    func moveFocus(_ by: Int) {
        guard !theirs.isEmpty else { return }
        focus = min(max((focus ?? (by > 0 ? -1 : theirs.count)) + by, 0), theirs.count - 1)
    }

    /// The copy beside this one.
    func turn(_ by: Int) {
        let made = ideas.compactMap { idea in copies.first { $0.name == idea.name && $0.ask == idea.ask }?.id }
        guard !made.isEmpty else { return }
        let at = made.firstIndex { $0 == chosenID } ?? (by > 0 ? -1 : made.count)
        choose(made[min(max(at + by, 0), made.count - 1)])
    }

    func takeFocused() {
        guard let focus else { return }
        if theirs[focus].canBeTaken { take(focus) } else { notice = "Your note says this already." }
    }

    /// Shows all the words of a piece, and of the note's own version of it.
    func toggle(_ piece: Int) { if open.remove(piece) == nil { open.insert(piece) } }

    func isOpen(mine: Int) -> Bool { open.contains { theirs.indices.contains($0) && theirs[$0].mine == mine } || openMine.contains(mine) }
    func toggle(mine piece: Int) { if openMine.remove(piece) == nil { openMine.insert(piece) } }

    /// Puts away what is on top. False when nothing is.
    func escape() -> Bool {
        if drag != nil { cancelDrag(); return true }
        if notice != nil { notice = nil; return true }
        if !open.isEmpty || !openMine.isEmpty { (open, openMine) = ([], []); return true }
        if focus != nil { focus = nil; return true }
        return false
    }

    private func tell(_ words: String) {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
