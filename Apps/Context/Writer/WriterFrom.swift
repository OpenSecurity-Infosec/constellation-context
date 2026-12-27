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

    init(ledger: WriterLedger, choices: WriterChoices) { (self.ledger, self.choices) = (ledger, choices) }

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
        (found, chosenAt, sent, isLooking, noted, isLeaving, isRefused) = (nil, nil, nil, false, [], false, false)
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
        isLooking = true
        let (learn, added, ledger) = (rules.learnFrom, choices[WriterChoices.key(places)].added, ledger)
        looking = Task { [weak self] in
            let work = Task.detached(priority: .utility) {
                (await WriterSources.find(places, text: text, learnFrom: learn, added: added, ledger: ledger), Shape(text))
            }
            let (found, shape) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, places.isSamePage(as: self.places) else { return }
            (self.found, self.chosenAt, self.isLooking) = (found, shape, false)
            self.rounds += 1
            self.choose()
            self.tellReady()
        }
    }

    var learnFrom: [String] { rules.learnFrom }

    /// The index was built or has changed. Only the first time matters: a
    /// choice is kept while the page is open.
    func indexChanged() {
        if places != nil, !isLooking, found?.sawIndex != true { look() }
    }

    private func choose() {
        guard let places, let found else {
            plan = PartsPlan()
            plan.parts.told = rules.told
            plan.parts.roomTokens = max(500, rules.roomTokens)
            return
        }
        plan = PartsPlanner.plan(
            page: found.page, sources: found.sources, clients: found.clients, rules: rules, aiMarks: found.aiMarks,
            takenOut: Set(choices[WriterChoices.key(places)].takenOut))
    }

    // MARK: - What the person does

    /// Takes something out on this page. The next request goes without it;
    /// nothing else changes.
    func takeOut(_ id: String) {
        guard let places else { return }
        let key = WriterChoices.key(places)
        if !choices[key].takenOut.contains(id) { choices[key].takenOut.append(id) }
        choose()
    }

    func putBack(_ id: String) {
        guard let places else { return }
        choices[WriterChoices.key(places)].takenOut.removeAll { $0 == id }
        choose()
    }

    /// Asks for a page to go along here. It still has to pass every rule.
    func add(_ path: String) {
        guard let places, path != places.path else { return }
        let key = WriterChoices.key(places)
        choices[key].takenOut.removeAll { $0 == path }
        if !choices[key].added.contains(path) { choices[key].added.append(path) }
        look()
    }

    // MARK: - Sending

    /// Asked right before each request leaves, with the start it holds. It may
    /// go only when that is what would be chosen now, so nothing goes that was
    /// taken out since or was found changed for another model's request. Then
    /// the files its text came from are read once more, off the main thread.
    func mayStillGo(_ system: String) async -> Bool {
        isLeaving = true
        guard system == plan.parts.systemText else { return refuse() }
        guard let places, let found, !plan.picks.isEmpty else { return true }
        let files = Array(Set(plan.picks.flatMap(\.files))), text = text()
        let isSame = await Task.detached(priority: .userInitiated) {
            guard WriterSources.mayStillGo(files, found.hashes, in: places.vault) else { return false }
            return text.map { PartsPlanner.isForSameClients(WriterSources.page($0, places), as: found.page, sources: found.sources, clients: found.clients) } ?? false
        }.value
        guard places.isSamePage(as: self.places), system == plan.parts.systemText else { return refuse() }
        guard isSame else {
            // Not what was chosen any more: without it from now on, and a new
            // choice as soon as it is read.
            self.found = nil
            choose()
            look()
            return refuse()
        }
        return true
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
        let start = BlackOut.cover(plan.parts.systemText).text
        if let sent, sent.system == start { return sent }
        return next.map { WriterRequest(system: BlackOut.cover($0.system).text, page: BlackOut.cover($0.page).text, model: nil) }
    }
}
