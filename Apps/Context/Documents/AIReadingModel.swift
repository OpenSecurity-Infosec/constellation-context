import ContextAI
import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Observation

/// "What the AI reads" for the file that is open: what it shows, and what the
/// person decides. While the panel is closed it reads nothing.
@MainActor
@Observable
final class AIReadingModel {
    /// What is on the canvas.
    enum Target {
        case nothing
        /// In a linked vault, which Context only reads.
        case linked
        case file(String, FileReading)
    }

    /// How far the canvas is with a file.
    enum FileReading {
        case reading
        /// Nil when the pane keeps nothing that can be used here.
        case read(OpenedDocument?)
        case failed(String)
    }

    private(set) var isOpen = false
    private(set) var reading: AIReading?
    /// Instead of a list, in one sentence.
    private(set) var sentence: String?
    /// The pane can try to read the file again.
    private(set) var mayRetry = false
    /// The last thing that couldn't be saved, or was done out of sight.
    private(set) var notice: String?
    /// As the person has it now, also before it is saved.
    private(set) var leftOut: Set<String> = []
    private(set) var isKept = false
    /// Shared by the panel and the page.
    let selection = PassageSelection()
    /// The page of a PDF that is in sight, and asking with it.
    let pdf = PageAsk()

    /// What a page can show outlines for.
    var markable: PagePassages { isOpen && reading?.canMark == true ? reading?.pages ?? .none : .none }

    @ObservationIgnored var target: () -> Target = { .nothing }
    @ObservationIgnored var workspace: () -> Workspace?  = { nil }
    @ObservationIgnored var undoManager: () -> UndoManager? = { nil }
    @ObservationIgnored var retryPane: () -> Void = {}
    /// Anything about the marks changed on disk.
    @ObservationIgnored var onSaved: () -> Void = {}

    @ObservationIgnored let desk = AIReadingDesk()
    @ObservationIgnored private var shown: OpenedDocument?
    @ObservationIgnored private var path: String?
    /// The whole path. The vault may be another one by the time it is asked.
    @ObservationIgnored private var home: String?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var number = 0

    init() {
        pdf.maker = { [weak self] in self?.pageForAI }
        pdf.environment = { [weak self] in
            guard let self, let first = workspace() else { return nil }
            return AskEnvironment(
                workspace: { [weak self] in self?.workspace() ?? first }, client: { AIConfig.client },
                models: { AskEnvironment.models(settings: ContextSettings.shared) })
        }
        pdf.typedNote = { [weak self] in
            guard let self, isNoteUnsaved else { return nil }
            return typed?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        pdf.settle = { [weak self] in
            await self?.settle()
            // The box shows other words than the ones that would go.
            if self?.isNoteUnsaved == true { throw AskStop(sentence: "Your note to the AI isn’t saved yet, so nothing was sent. Press Return in it first.") }
        }
    }

    // MARK: - Looking

    func toggle() {
        isOpen.toggle()
        look()
    }

    /// Something may have changed: the file, its marks, or which one is open.
    func look() {
        // What was typed is about the file that is going.
        if !isOpen || goesOn { saveNote() }
        number += 1
        looking?.cancel()
        looking = nil
        (isLooking, owesLook) = (false, false)
        guard isOpen else {
            clear()
            path = nil
            Task { [desk] in await desk.forget() }
            return
        }
        switch target() {
        case .nothing: stand(on: nil, "Open a note or a file to see what AIs get of it.")
        case .linked:
            stand(on: nil, "This is in a linked vault. Context saves nothing there, so parts of it can’t be left out. AIs get it only if you attach it to a project.")
        case .file(let next, let state):
            if next != path {
                clear()
                (path, home) = (next, place(next))
            }
            switch state {
            case .reading:
                (reading, shown) = (nil, nil)
                sentence = "Context is still reading this file. Nothing from it goes out before that."
            case .failed(let why):
                (reading, shown) = (nil, nil)
                (sentence, mayRetry) = (why + " AIs get nothing from it.", true)
            case .read(let document):
                shown = document
                guard let workspace = workspace() else { return }
                let current = number
                isLooking = true
                looking = Task { [desk] in
                    // What is being saved lands first, so a look never reads
                    // the file from before the person's answer.
                    await settleSaves()
                    guard current == number, !Task.isCancelled else { return }
                    let new = await desk.read(next, in: workspace, shown: document)
                    guard current == number, !Task.isCancelled else { return }
                    isLooking = false
                    show(new)
                }
            }
        }
    }

    /// Another file is open now, or none.
    private var goesOn: Bool {
        if case .file(let next, _) = target(), next == path { return false }
        return true
    }

    private func stand(on path: String?, _ words: String) {
        clear()
        self.path = path
        sentence = words
    }

    private func clear() {
        let isKept = keepTyped()
        defer { if isKept, let path { sayKept(path) } }
        (reading, sentence, mayRetry, notice, shown) = (nil, nil, false, nil, nil)
        (clicks, draft, keepClick, hiddenWords, isShowingHidden) = ([:], nil, nil, [:], false)
        (typed, typedOver, sent) = (nil, "", nil)
        selection.id = nil
        pdf.reset()
        settleMarks()
    }

    private func show(_ new: AIReading) {
        // What the person chose stays while it is about the same words.
        if case .changed = new.standing, reading?.hash == new.hash, let draft {
            self.draft = draft
        } else if case .changed = new.standing { draft = new.leftOut } else { draft = nil }
        if reading?.hash != new.hash { hiddenWords = [:] }
        (reading, sentence, mayRetry) = (new, nil, false)
        settleMarks()
        if let id = selection.id, !new.rows.contains(where: { $0.id == id }) { selection.id = nil }
        bringBackTyped()
        if showsPages { pdf.count() }
    }

    func tryAgain() {
        if mayRetry { retryPane() } else { look() }
    }

    // MARK: - Clicks

    /// Clicks that aren't saved yet show at once.
    @ObservationIgnored private var clicks: [String: (isOut: Bool, number: Int)] = [:]
    @ObservationIgnored private var keepClick: (isOn: Bool, number: Int)?
    /// The marks on a file that changed, until the person says they are right.
    @ObservationIgnored private var draft: Set<String>?
    @ObservationIgnored private var clickNumber = 0

    private func settleMarks() {
        var now = draft ?? reading?.leftOut ?? []
        for (id, click) in clicks { if click.isOut { now.insert(id) } else { now.remove(id) } }
        if now != leftOut { leftOut = now }
        let kept = keepClick?.isOn ?? (reading?.standing == .kept)
        if kept != isKept { isKept = kept }
    }

    func toggle(_ id: String) {
        guard let reading, reading.canMark, let passage = reading.pages.all.first(where: { $0.id == id }) else { return }
        selection.id = id
        let isOut = !leftOut.contains(id)
        if draft != nil {
            if isOut { draft?.insert(id) } else { draft?.remove(id) }
            return settleMarks()
        }
        clickNumber += 1
        let click = clickNumber
        clicks[id] = (isOut, click)
        settleMarks()
        save(isOut ? "Leave Out" : "Put Back") { now in
            guard now.standing == .shared, now.pages.all.contains(where: { $0.id == id && $0.mark == passage.mark }) else {
                return .refuse("This file changed, so that wasn’t saved. Look at it and choose again.")
            }
            var ids = now.leftOut
            if isOut { ids.insert(id) } else { ids.remove(id) }
            if ids == now.leftOut { return .done }
            return .save(.save(.leaveOut(now.marks(leaving: ids), fileHash: now.hash), file: now.path, basedOn: now.companion))
        } settled: { model, _ in
            if model.clicks[id]?.number == click { model.clicks[id] = nil }
        }
    }

    /// Everything that is left out of one page, as one change.
    func putBack(_ ids: Set<String>) {
        guard let reading, reading.standing == .shared, !leftOut.isDisjoint(with: ids) else { return }
        clickNumber += 1
        let click = clickNumber
        for id in ids { clicks[id] = (false, click) }
        settleMarks()
        save("Put Back") { now in
            guard now.standing == .shared, now.hash == reading.hash else {
                return .refuse("This file changed, so that wasn’t saved. Look at it and choose again.")
            }
            let left = now.leftOut.subtracting(ids)
            if left == now.leftOut { return .done }
            return .save(.save(.leaveOut(now.marks(leaving: left), fileHash: now.hash), file: now.path, basedOn: now.companion))
        } settled: { model, _ in
            for id in ids where model.clicks[id]?.number == click { model.clicks[id] = nil }
        }
    }

    /// The whole file, with one switch.
    func keepFromAIs(_ isOn: Bool) {
        guard let reading, reading.canKeep, isOn != isKept else { return }
        clickNumber += 1
        let click = clickNumber
        keepClick = (isOn, click)
        settleMarks()
        save(isOn ? "Keep From AIs" : "Share With AIs") { now in
            guard now.canKeep else { return .refuse("Something about this file changed, so that wasn’t saved. Look at it and choose again.") }
            if isOn == (now.standing == .kept) { return .done }
            return .save(.save(.keepFromAIs(isOn, fileHash: now.hash), file: now.path, basedOn: now.companion))
        } settled: { model, _ in
            if model.keepClick?.number == click { model.keepClick = nil }
        }
    }

    // MARK: - The person's note to the AI

    /// Typed and not saved yet.
    private var typed: String?
    /// What the note was when typing began. Another program can change it.
    @ObservationIgnored private var typedOver = ""
    /// Is being saved.
    @ObservationIgnored private var sent: String?

    /// `CompanionRule.note` hands the same words to every AI.
    private static func words(_ reading: AIReading?) -> String {
        reading?.companion?.note.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var note: String {
        get { typed ?? Self.words(reading) }
        set {
            guard newValue != note else { return }
            if typed == nil { typedOver = Self.words(reading) }
            typed = newValue
        }
    }

    /// What was typed and couldn't be saved before the person went on: another
    /// program had changed the note, or the disk refused. It waits here for
    /// the file to be opened again, also in another Library window. By the
    /// file's whole path; in memory only.
    private struct Draft {
        let words: String
        let over: String
    }

    private static var drafts: [String: Draft] = [:]

    private func place(_ path: String) -> String? { workspace()?.vault.url(forRelativePath: path).path }

    /// Before the box shows another file's note. What is being saved right now
    /// is kept by `saveNote`, if that fails. True when something was kept.
    @discardableResult
    func keepTyped() -> Bool {
        guard let typed, typed != sent, isNoteUnsaved, let home else { return false }
        Self.drafts[home] = Draft(words: typed, over: typedOver)
        return true
    }

    private func sayKept(_ path: String) {
        notice = "Your note to the AI about “\(TableNames.shown((path as NSString).lastPathComponent))” isn’t saved. Context keeps what you typed until you open that file again, or until Context quits."
    }

    private func bringBackTyped() {
        guard typed == nil, let reading, let place = place(reading.path), let draft = Self.drafts[place] else { return }
        typed = draft.words
        guard canNote else { return typed = nil }
        typedOver = draft.over
        Self.drafts[place] = nil
        // Nothing is in the way any more, or the person has to choose.
        if typedOver == Self.words(reading) { saveNote() } else if isNoteUnsaved { notice = Self.changedElsewhere } else { typed = nil }
    }

    private static let noteStep = "Change Note to the AI"
    private static let changedElsewhere = "Your note was changed somewhere else too, so what you typed isn’t saved. Press Return in it to put it there instead."

    var isNoteUnsaved: Bool { typed.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) != Self.words(reading) } ?? false }

    /// There is something that isn't on the disk yet.
    var mustSettle: Bool { unsaved > 0 || (isNoteUnsaved && typed != sent) }

    /// The note is shown where it reaches an AI, or holds the file back. It is
    /// begun on a PDF; one that is there, `read_file` hands over with any file.
    var canNote: Bool {
        guard let reading, reading.kind == .pdf || typed != nil || !Self.words(reading).isEmpty else { return false }
        return reading.standing == .shared || (reading.standing == .saysPrivate(inNote: true) && reading.companion != nil)
    }

    /// Return says `isSure`: it replaces what another program wrote there.
    func saveNote(isSure: Bool = false) {
        guard let typed, typed != sent, canNote, let reading else { return }
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words != Self.words(reading) else { return self.typed = nil }
        guard isSure || typedOver == Self.words(reading) else { return }
        let over = isSure ? Self.words(reading) : typedOver
        sent = typed
        let path = reading.path, place = place(reading.path)
        save(Self.noteStep) { now in
            if Self.words(now) == words { return .done }
            guard now.standing == reading.standing, Self.words(now) == over else {
                return .refuse(Self.changedElsewhere)
            }
            return .save(.save(.note(words.isEmpty ? "" : words + "\n", fileHash: now.hash), file: now.path, basedOn: now.companion))
        } settled: { model, isSaved in
            if !isSaved, let place, model.typed == nil || model.path != path {
                // The person has gone on. It is back with the file.
                Self.drafts[place] = Draft(words: typed, over: over)
                if model.path != path { model.sayKept(path) }
            }
            if isSaved, let place { Self.drafts[place] = nil }
            guard model.sent == typed, model.path == path else { return }
            model.sent = nil
            if isSaved, model.typed == typed { model.typed = nil } else if isSaved { model.typedOver = words }
        }
    }

    // MARK: - Pages

    /// A PDF is shown page by page; everything else as a list of its parts.
    var showsPages: Bool { reading?.kind == .pdf && reading?.standing == .shared && !isKept && shown != nil }

    var document: OpenedDocument? { shown }

    private var pageForAI: PageForAI? {
        guard showsPages, let shown, let path, let workspace = workspace() else { return nil }
        return PageForAI(document: shown, path: path, vault: workspace.vault, limits: pdf.limits)
    }

    // MARK: - Answers

    /// "Use These Marks", on a file that changed since.
    func useMarks() {
        guard let reading, case .changed = reading.standing, let draft else { return }
        answer("Use These Marks") { now in
            .save(.markAgain(now.marks(leaving: draft), fileHash: now.hash), file: now.path, basedOn: now.companion)
        }
    }

    func belongs(_ companion: Companion) {
        answer("Take Over Marks") { .reattach(companion, file: $0.path, fileHash: $0.hash) }
    }

    func belongsToNone() {
        guard case .movedFrom(let companions)? = reading?.standing else { return }
        answer("Start Without Marks") { now in
            let name = (now.path as NSString).lastPathComponent + ".md"
            if let own = companions.first(where: { $0.url.lastPathComponent == name }) {
                return .startOver(own, file: now.path, fileHash: now.hash)
            }
            return .save(.markAgain([], fileHash: now.hash), file: now.path, basedOn: nil)
        }
    }

    func hasNoMarks() {
        guard reading?.standing == .notFullyChecked else { return }
        answer("Start Without Marks") { .save(.markAgain([], fileHash: $0.hash), file: $0.path, basedOn: nil) }
    }

    /// An answer is for the question that was on the screen, and no other.
    private func answer(_ name: String, _ command: @escaping (AIReading) -> CompanionCommand) {
        guard let asked = reading else { return }
        save(name) { now in
            guard now.hash == asked.hash, now.standing == asked.standing, now.companion == asked.companion else {
                return .refuse("Something about this file changed, so your answer wasn’t saved. Look at it and answer again.")
            }
            return .save(command(now))
        } settled: { _, _ in }
    }

    // MARK: - Saving

    private enum Step {
        case save(CompanionCommand)
        case done
        case refuse(String)
    }

    /// One change that ⌘Z takes back. Its step is known once it is saved.
    @MainActor private final class Change {
        let path: String
        let workspace: Workspace
        var step: CompanionStep?

        init(_ path: String, _ workspace: Workspace) { (self.path, self.workspace) = (path, workspace) }
    }

    /// The undo manager doesn't keep them.
    @ObservationIgnored private var changes: [Change] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// A look is under way, and one was dropped for a save.
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var owesLook = false
    private(set) var unsaved = 0

    /// Everything the person decided is on disk, or they were told.
    func settle() async {
        saveNote()
        repeat {
            await settleSaves()
            await looking?.value
        } while unsaved > 0
    }

    private func settleSaves() async {
        while let saving, unsaved > 0 { await saving.value }
    }

    /// One after another, so each sees what the one before left on disk.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let before = saving
        unsaved += 1
        // A look that is already reading may hold the file from before this
        // change. It is dropped, and made up for when the saves are over: what
        // is saved can be about another file than the one on the screen.
        number += 1
        looking?.cancel()
        if isLooking { (isLooking, owesLook) = (false, true) }
        saving = Task {
            await before?.value
            await work()
            unsaved -= 1
            if unsaved == 0, owesLook { look() }
        }
    }

    private func save(
        _ name: String, _ next: @escaping (AIReading) -> Step, settled: @escaping (AIReadingModel, Bool) -> Void
    ) {
        guard let path, let workspace = workspace() else { return }
        let shown = shown, change = Change(path, workspace)
        notice = nil
        register(change, name)
        enqueue { [self] in
            var problem: String? = CompanionError.conflict.message
            // Somebody else may save in between. The click stays, and is put
            // on what is there by then.
            tries: for _ in 0..<8 {
                let now = await desk.read(path, in: workspace, shown: shown)
                switch next(now) {
                case .done:
                    problem = nil
                    break tries
                case .refuse(let why):
                    problem = why
                    break tries
                case .save(let command):
                    do {
                        change.step = try await desk.apply(command, in: workspace)?.step
                        problem = nil
                        break tries
                    } catch CompanionError.conflict { continue } catch {
                        problem = (error as? CompanionError)?.message ?? CompanionError.notSaved.message
                        break tries
                    }
                }
            }
            if change.step == nil { forget(change) }
            await finish(path, problem, settled)
        }
    }

    private func finish(_ path: String, _ problem: String?, _ settled: (AIReadingModel, Bool) -> Void) async {
        guard path == self.path, isOpen, let workspace = workspace() else {
            settled(self, problem == nil)
            return onSaved()
        }
        let current = number
        let now = await desk.read(path, in: workspace, shown: shown)
        settled(self, problem == nil)
        if current == number, path == self.path, reading != nil { show(now) } else { settleMarks() }
        if path == self.path, let problem { notice = problem }
        onSaved()
    }

    private func register(_ change: Change, _ name: String) {
        guard let manager = undoManager() else { return }
        changes.append(change)
        manager.registerUndo(withTarget: change) { [weak self] change in
            MainActor.assumeIsolated { self?.takeBack(change, name) }
        }
        manager.setActionName(name)
    }

    private func forget(_ change: Change) {
        undoManager()?.removeAllActions(withTarget: change)
        changes.removeAll { $0 === change }
    }

    private func takeBack(_ change: Change, _ name: String) {
        let back = Change(change.path, change.workspace)
        register(back, name)
        enqueue { [self] in
            guard let step = change.step else { return forget(back) }
            var problem: String?
            do {
                _ = try await desk.apply(.putBack(step), in: change.workspace)
                back.step = step.reversed
            } catch {
                forget(back)
                problem = error as? CompanionError == .conflict
                    ? "The marks changed since, so that wasn’t undone." : (error as? CompanionError)?.message ?? CompanionError.notSaved.message
            }
            draft = nil
            if change.path == path, name == Self.noteStep { typed = nil }
            await finish(change.path, problem) { _, _ in }
            if change.path != path { notice = problem ?? "Changed for “\(TableNames.shown((change.path as NSString).lastPathComponent))”." }
        }
    }

    // MARK: - Words nobody can see

    private(set) var hiddenWords: [String: String] = [:]
    private(set) var isShowingHidden = false

    var canShowHidden: Bool { reading?.kind == .pdf && shown != nil && hiddenWords.isEmpty }

    func showHiddenWords() {
        guard let shown, !isShowingHidden else { return }
        isShowingHidden = true
        Task { [desk] in
            let words = try? await desk.hiddenWords(in: shown)
            guard self.shown?.file.hash == shown.file.hash else { return }
            isShowingHidden = false
            if let words { hiddenWords = words } else { notice = "Context can’t show these words now. Try again." }
        }
    }
}
