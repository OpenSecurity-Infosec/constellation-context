import ContextAI
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Observation

/// One request as the model gets it: the start, which says how to write and
/// holds what goes along, and the page.
struct WriterRequest: Equatable, Sendable {
    var system: String
    var page: String
    /// The model it went to. Nil for one that has not been sent.
    var model: String?

    var tokens: Int { PartsPlan.tokens(system: system, page: page) }
}

/// What the writer writes from on one page. It chooses when the page opens and
/// keeps the choice, so that every request starts the same; it chooses again
/// when the page's tags or links change, after five hundred new words, and
/// when the person takes something out or adds it.
@MainActor @Observable
final class WriterFrom {
    private(set) var plan = PartsPlan()
    /// It is looking through the vault.
    private(set) var isLooking = false
    /// The last request that left, for this page.
    private(set) var sent: WriterRequest?

    @ObservationIgnored private(set) var places: WriterPlaces?
    @ObservationIgnored private var rules = PartsRules()
    @ObservationIgnored private var found: WriterFound?
    @ObservationIgnored private var text: () -> String? = { nil }
    @ObservationIgnored private var mayRead: () -> Bool = { false }
    @ObservationIgnored private let ledger: WriterLedger
    @ObservationIgnored private let choices: WriterChoices
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var chosenAt: Shape?
    /// What the person chose here, as the plan has it.
    @ObservationIgnored private var chosen = WriterChoices.Page()
    /// Compares the names of the clients with those of the choice, after the
    /// index changed. No request leaves before it is done. Once it has begun
    /// it is not stopped for another change: there may always be one more.
    @ObservationIgnored private var naming: Task<Void, Never>?
    /// It waits for the index to rest first.
    @ObservationIgnored private var isNamingLater = false
    /// Counts the changes of the index, and says how many of them the choice
    /// knows of.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var known = 0
    /// For tests: waited for while the names are compared.
    @ObservationIgnored var whileNaming: (() async -> Void)?
    /// Counts the times it chose. For tests.
    @ObservationIgnored private(set) var rounds = 0
    /// How long after the last key the page is looked at again.
    @ObservationIgnored var pause: Duration = .seconds(1)
    /// Whose use was written down already on this page.
    @ObservationIgnored private var noted = Set<String>()
    @ObservationIgnored private var isLeaving = false
    /// A request was stopped. `onReady` is called once there is a choice again.
    @ObservationIgnored private var isRefused = false
    @ObservationIgnored var onReady: (() -> Void)?

    /// What of the page makes a new choice needed.
    struct Shape: Equatable, Sendable {
        var tags: [String]
        var links: [String]
        var type: String?
        var clients: [String]
        var title: String
        var words: Int

        static let newWords = 500

        init(_ text: String) {
            let document = MarkdownDocument(parsing: text), facts = WriterSources.facts(text)
            (tags, links) = (Set(facts.tags).union(facts.skillsOff.map { "-" + $0 }).sorted(), facts.links.sorted())
            type = document.value(for: "type")
            clients = document.keys.filter { ["client", "clients", "customer", "customers"].contains($0.lowercased()) }.flatMap { document.list(for: $0) + [document.value(for: $0) ?? ""] }
            title = document.title
            words = document.body.split(whereSeparator: \.isWhitespace).count
        }

        /// A title is typed letter by letter; it counts once it stood for a pause.
        func needsNewChoice(after old: Shape) -> Bool {
            tags != old.tags || links != old.links || type != old.type || clients != old.clients || title != old.title || abs(words - old.words) >= Self.newWords
        }
    }

    init(ledger: WriterLedger, choices: WriterChoices) {
        (self.ledger, self.choices) = (ledger, choices)
        choices.add(self)
    }

    // MARK: - Following the page

    /// Call it often: it does something only when the page is another one or
    /// the settings changed.
    func follow(_ new: WriterPlaces?, rules newRules: PartsRules, text: @escaping () -> String?, mayRead: @escaping () -> Bool) {
        (self.text, self.mayRead) = (text, mayRead)
        let isSame = new.map { $0.isSamePage(as: places) && ($0.reader != nil) == (places?.reader != nil) } ?? (places == nil)
        guard !isSame || newRules != rules else { return }
        let changedLearning = newRules.learnFrom != rules.learnFrom
        rules = newRules
        if !isSame {
            forget()
            // For another note `pageChanged` came first: this one was renamed.
            if let old = places, let new, old.vault.root == new.vault.root { choices.pageMoved(old, to: new) }
            places = new
        }
        // At once, from what is known: a tag that was just put in "Never from"
        // must not wait for the disk.
        choose()
        if !isSame || changedLearning { look() }
    }

    /// Another note stands on the page.
    func pageChanged() {
        forget()
        places = nil
        choose()
    }

    private func forget() {
        looking?.cancel()
        checking?.cancel()
        naming?.cancel()
        (found, chosenAt, sent, isLooking, noted, isLeaving, isRefused, naming, known) = (nil, nil, nil, false, [], false, false, nil, changes)
    }

    /// The page's text changed: looks at it once the keys have rested.
    func textChanged() {
        guard places != nil else { return }
        checking?.cancel()
        checking = Task { [weak self, pause] in
            guard (try? await Task.sleep(for: pause)) != nil else { return }
            await self?.check()
        }
    }

    /// Chooses again when the page has become another kind of page.
    func check() async {
        guard let old = chosenAt, mayRead(), let text = text() else {
            // A private page that is open to AIs now.
            if places != nil, chosenAt == nil, looking == nil || !isLooking { look() }
            return
        }
        let now = await Task.detached(priority: .utility) { Shape(text) }.value
        guard !Task.isCancelled, chosenAt == old, now.needsNewChoice(after: old) else { return }
        look()
    }

    /// Reads the vault again and chooses. Nothing is read for a page that no
    /// AI may see: it will not be sent either.
    func look() {
        looking?.cancel()
        guard let places, mayRead(), let text = text() else { isLooking = false; return }
        // It looks for the names too.
        naming?.cancel()
        (isLooking, naming) = (true, nil)
        let began = changes
        let (learn, ledger, choices) = (rules.learnFrom, ledger, choices)
        looking = Task { [weak self] in
            // First where the files are that the person chose.
            await choices.followFiles(in: places.vault, opened: places.path)
            guard !Task.isCancelled else { return }
            let added = choices[WriterChoices.key(places)].added
            let work = Task.detached(priority: .utility) {
                (await WriterSources.find(places, text: text, learnFrom: learn, added: added, ledger: ledger), Shape(text))
            }
            let (found, shape) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            // One may have been renamed while they were read.
            await choices.followFiles(in: places.vault)
            guard !Task.isCancelled, let self, places.isSamePage(as: self.places) else { return }
            choices.match(found.marks, in: places.vault)
            (self.found, self.chosenAt, self.isLooking) = (found, shape, false)
            self.known = began
            self.rounds += 1
            self.choose()
            if self.changes > began { self.catchUp() }
            self.tellReady()
        }
    }

    var learnFrom: [String] { rules.learnFrom }
    /// What the sources call a password.
    var unsent: [String] { found?.unsent.words ?? [] }

    /// The index was built or has changed. A choice is kept while the page is
    /// open, but not when there are other clients than it knew of: a page can
    /// be about one of them.
    func indexChanged() {
        changes += 1
        if !isLooking { catchUp() }
    }

    private func catchUp() {
        guard let places else { return }
        guard found?.sawIndex == true else { return look() }
        // The marks of what was chosen by hand stay those of the last save.
        Task { [choices] in await choices.followFiles(in: places.vault) }
        compareNames(after: pause)
    }

    private func compareNames(after wait: Duration) {
        guard let places, let reader = places.reader, let found else { return }
        // One that has begun looks again by itself when it is done.
        guard naming == nil || isNamingLater else { return }
        naming?.cancel()
        isNamingLater = wait > .zero
        naming = Task { [weak self] in
            // The index changes with every save.
            guard (try? await Task.sleep(for: wait)) != nil, !Task.isCancelled else { return }
            guard let began = self?.changes else { return }
            self?.isNamingLater = false
            await self?.whileNaming?()
            let work = Task.detached(priority: .utility) { await WriterSources.names(of: reader, places.vault) }
            let (names, isWhole) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.naming = nil
            guard names != found.clients || isWhole != found.isWhole else {
                self.known = began
                if self.changes > began { self.compareNames(after: self.pause) }
                return
            }
            // What is asked meanwhile waits for the new choice, and goes when
            // that is the same one.
            self.look()
            if !self.isLooking { self.dropChoice() }
        }
    }

    /// It is not what would be chosen now: nothing of it goes any more, and
    /// there is a new one as soon as it is read.
    private func dropChoice() {
        found = nil
        choose()
        look()
    }

    private func choose() {
        chosen = places.map { choices[WriterChoices.key($0)] } ?? WriterChoices.Page()
        guard let places, let reading = found?.reading else {
            plan = PartsPlan()
            plan.parts.told = rules.told
            plan.parts.roomTokens = max(500, rules.roomTokens)
            return
        }
        plan = PartsPlanner.plan(reading, rules: rules, takenOut: choices.takenOut(places))
    }

    /// The person chose something, here or in another window.
    func choicesChanged() {
        guard let places else { return }
        let now = choices[WriterChoices.key(places)], isNewPage = now.added != chosen.added
        guard now != chosen else { return }
        choose()
        if isNewPage { look() }
    }

    // MARK: - What the person does

    /// Takes something out on this page. The next request goes without it;
    /// nothing else changes.
    func takeOut(_ id: String) {
        guard let places else { return }
        // Its marks, to know it and this page again by another name.
        choices.change(places, marks: [id: found?.marks[id], places.path: found?.own]) { if !$0.takenOut.contains(id) { $0.takenOut.append(id) } }
    }

    func putBack(_ id: String) {
        guard let places else { return }
        let before = chosen
        choices.putBack(id, on: places)
        // The list was from before the note got another name.
        if chosen == before { look() }
    }

    /// Asks for a page to go along here. It still has to pass every rule.
    func add(_ path: String) {
        guard let places, path != places.path else { return }
        choices.putBack(path, on: places)
        choices.change(places, marks: [places.path: found?.own]) { if !$0.added.contains(path) { $0.added.append(path) } }
    }

    // MARK: - Sending

    /// Asked right before each request leaves, with the start it holds. It may
    /// go only when that is what would be chosen now, so nothing goes that was
    /// taken out since, in any window, or was found changed for another
    /// model's request. Then the files its text came from are read once more,
    /// off the main thread: what they say, and whose they are.
    func mayStillGo(_ system: String) async -> Bool {
        isLeaving = true
        // The index changed: first whether there is a new client. What
        // changes from now on is for the next request.
        let changes = changes
        while known < changes {
            if naming != nil, isNamingLater { compareNames(after: .zero) }
            guard let reading = naming ?? (isLooking ? looking : nil) else { break }
            await reading.value
        }
        guard isChosen(system) else { return refuse() }
        guard let places, let found, !plan.picks.isEmpty else { return true }
        // A table's own file too, not only its rows.
        let files = Set(plan.picks.flatMap(\.files)).union(plan.picks.map(\.id).filter { found.marks[$0] != nil }), text = text()
        let isSame = await Task.detached(priority: .userInitiated) {
            guard WriterSources.mayStillGo(files, found, in: places.vault) else { return false }
            return text.map { PartsPlanner.isForSameClients(WriterSources.page($0, places), as: found.page, sources: found.sources, clients: found.clients) } ?? false
        }.value
        guard places.isSamePage(as: self.places), isChosen(system) else { return refuse() }
        guard isSame else { dropChoice(); return refuse() }
        return true
    }

    /// Asked last, with nothing to wait for after it: something may have been
    /// taken out since `mayStillGo`.
    func isUnchanged(_ system: String) -> Bool { isChosen(system) || refuse() }

    /// The start is that of the plan, and nothing in the plan was taken out.
    private func isChosen(_ system: String) -> Bool {
        guard system == plan.parts.systemText else { return false }
        let out = places.map(choices.takenOut) ?? []
        return out.isEmpty || plan.picks.allSatisfy { !out.contains($0.id) && out.isDisjoint(with: $0.files) }
    }

    private func refuse() -> Bool {
        isRefused = true
        // After the one who asked has heard the no.
        if !isLooking { Task { tellReady() } }
        return false
    }

    private func tellReady() {
        guard isRefused, !isLooking else { return }
        isRefused = false
        onReady?()
    }

    /// What really left, after the passwords in it were covered.
    func didSend(_ request: WriterRequest) {
        // It left before another note was opened here.
        guard isLeaving else { return }
        sent = request
        guard let places, let uses = places.skillUses else { return }
        let skills = plan.picks.filter { $0.kind == .skill && !noted.contains($0.id) }
        noted.formUnion(skills.map(\.id))
        guard !skills.isEmpty else { return }
        Task.detached(priority: .utility) {
            guard let ledger = try? SkillLedger(path: uses.path) else { return }
            defer { ledger.close() }
            for skill in skills { try? ledger.record(SkillUse(skill: skill.title, note: places.path, reader: "writer", at: Date(), tokens: skill.tokens)) }
        }
    }

    /// Pages, by the words in their names, newest first, for "Add a page".
    func pages(named query: String) async -> [PackChoice] {
        guard let places, let reader = places.reader else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let ask = NoteRowQuery(
            filter: words.isEmpty ? nil : .all(words.map { .test(key: "file.path", op: .contains, value: $0) }), columns: ["file.name"],
            sort: [NoteRowSort(key: "file.mtime", descending: true)], limit: 60, scanLimit: NoteRowQuery.mostScanned)
        let rows = (try? await reader.rows(ask, includePrivate: true))?.rows ?? []
        return rows.filter { $0.path != places.path }.map {
            PackChoice(item: .note(path: $0.path), title: NoteTableSource.linkName($0.path), place: ($0.path as NSString).deletingLastPathComponent)
        }
    }

    /// The request to show: the last one that left while it still starts the
    /// way the next one will, else the next one.
    func shown(next: (system: String, page: String)?) -> WriterRequest? {
        let both = next.map { BlackOut.cover([$0.system, $0.page], hiding: unsent).map(\.text) }
        if let sent, sent.system == both?[0] || sent.system == BlackOut.cover([plan.parts.systemText], hiding: unsent)[0].text { return sent }
        return both.map { WriterRequest(system: $0[0], page: $0[1], model: nil) }
    }
}
