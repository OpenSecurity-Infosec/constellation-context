import ContextDomain
import ContextSQLite
import ContextVault
import Foundation

/// The finder's own search: for the person's screen and never for an AI. It
/// includes private notes and must not be handed to a model or a tool; those
/// use `IndexReader.search(includePrivate: false)`.
public struct PersonAnswer: Sendable {
    /// In the order to show them.
    public var hits: [SearchHit]
    /// The words that were looked for, without the filters.
    public var terms: [String]
    /// `status “opne”`, when nothing at all has that value.
    public var unknownFilter: String?
    /// The boards among the hits with another board beside them, found or not,
    /// that would show the same name (`FileNames.twins`).
    public var twins: Set<String>

    public init(hits: [SearchHit] = [], terms: [String] = [], unknownFilter: String? = nil, twins: Set<String> = []) {
        (self.hits, self.terms, self.unknownFilter, self.twins) = (hits, terms, unknownFilter, twins)
    }
}

/// Finds a query's words in any text, by the rules of the index.
public struct FoundWords: Sendable {
    private let matcher: TextMatcher

    public init(_ terms: [String]) { matcher = TextMatcher(forPerson: terms) }
    private init(_ matcher: TextMatcher) { self.matcher = matcher }

    /// All of the words together, as they were typed.
    public var asPhrase: FoundWords { FoundWords(matcher.asPhrase) }

    public var isEmpty: Bool { matcher.isEmpty }

    public func ranges(in text: String, most: Int = 200) -> [NSRange] {
        guard !matcher.isEmpty else { return [] }
        return matcher.matches(in: text, most: most).map { range in
            let lower = text.utf8.index(text.startIndex, offsetBy: range.lowerBound)
            return NSRange(lower..<text.utf8.index(lower, offsetBy: range.count), in: text)
        }
    }
}

extension IndexedItem {
    /// The last thing that happened to it. Unlike `recency`, an old visit does
    /// not hide that the file was written to today.
    public var lastTouched: Date { max(opened ?? modified, modified) }
}

extension RecentSection {
    /// "Today", "Yesterday", "This week" and then months. `items` are in order.
    public static func byDay(_ items: [IndexedItem], date: (IndexedItem) -> Date, calendar: Calendar, now: Date) -> [RecentSection] {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let month = DateFormatter()
        month.calendar = calendar
        month.timeZone = calendar.timeZone
        month.locale = Locale(identifier: "en_US_POSIX")
        month.dateFormat = "LLLL yyyy"
        var sections: [RecentSection] = []
        for item in items {
            let day = calendar.startOfDay(for: date(item))
            // A date in the future belongs with today.
            let name = day >= today ? "Today" : day == yesterday ? "Yesterday" : day >= week ? "This week" : month.string(from: date(item))
            if sections.last?.name == name {
                sections[sections.count - 1].items.append(item)
            } else {
                sections.append(RecentSection(name: name, items: [item]))
            }
        }
        return sections
    }
}

extension IndexQuery {
    /// Like `parse`, but any property that some note has can be a filter. A
    /// name nobody uses is just a word, so "10:30" and links can be looked for.
    static func forPerson(_ text: String, isProperty: (String) throws -> Bool) rethrows -> IndexQuery {
        var query = IndexQuery(terms: [], filters: [])
        for token in tokenize(text) where !token.text.isEmpty {
            if !token.isQuoted, let colon = token.text.firstIndex(of: ":"), colon > token.text.startIndex {
                let key = token.text[..<colon].lowercased()
                let value = String(token.text[token.text.index(after: colon)...])
                if try filterKeys.contains(key) || (!value.isEmpty && isProperty(key)) {
                    // Nothing after the colon yet: still being typed.
                    if !value.isEmpty { query.filters.append(Filter(key: key, value: value)) }
                    continue
                }
            }
            query.terms.append(token.text)
        }
        return query
    }
}

extension IndexQuery.Filter {
    var forPerson: String { "\(key) “\(value)”" }

    /// Files have no properties, so being in the project's folder counts too.
    func isFolder(of path: String) -> Bool {
        key == "project" && IndexQuery.fold(path).hasPrefix("projects/\(IndexQuery.fold(value))/")
    }
}

/// Where the words are, the best first. The index counts the same numbers in
/// SQL, before it leaves anything out.
private enum FinderPlace: Int {
    case exactTitle, titleStarts, phraseInTitle, wordsInTitle, phraseInFirstLines, text
}

extension AIFileKind {
    /// A skill is something to use now, a pack holds many things: that is the
    /// order of the kinds when nothing else says which is better.
    fileprivate var finderOrder: Int {
        switch self {
        case .skill: 0
        case .voice: 1
        case .prompt: 2
        case .rules: 3
        case .pack: 4
        }
    }
}

/// What was typed, looked for in one file's title and text.
private struct FinderWords {
    private let all: TextMatcher
    private let phrase: TextMatcher
    private let title: String

    init(_ matcher: TextMatcher) { (all, phrase, title) = (matcher, matcher.asPhrase, matcher.foldedText) }

    func place(in note: IndexRecord) -> FinderPlace {
        let names = [note.title, IndexRecord.plainName(note.path)]
        guard all.signs.isEmpty else { return all.allMatch(names: names, text: "") ? .wordsInTitle : .text }
        let folded = TextMatcher.folded(note.title)
        if folded == title { return .exactTitle }
        if folded.hasPrefix(title) { return .titleStarts }
        if phrase.allMatch(names: names, text: "") { return .phraseInTitle }
        if all.allMatch(names: names, text: "") { return .wordsInTitle }
        return note.lead.contains(all.leadText) ? .phraseInFirstLines : .text
    }

    /// The words around what was found, without the title: that is on the row
    /// already. When the words are only there, it is how the text begins, with
    /// nothing marked in it.
    func snippet(of body: String, title: String, places: [TextPlace]) -> (text: String, matches: [SnippetMatch]) {
        if let placed = placed(body, places) { return placed }
        let rest = String(body[TextMatcher.afterTitle(in: body, title)...])
        let front = String(body[..<TextMatcher.bodyStart(of: body)])
        let isInFront = all.matches(in: rest, most: 1).isEmpty && !all.matches(in: front, most: 1).isEmpty
        return all.snippet(of: isInFront ? front : rest, phrase: phrase)
    }

    /// "Page 3: one jump box in the DMZ", "hosts: lk-jump-01".
    private func placed(_ body: String, _ places: [TextPlace]) -> (text: String, matches: [SnippetMatch])? {
        guard !places.isEmpty, let match = phrase.matches(in: body, most: 1).first ?? all.matches(in: body, most: 1).first,
              let number = places.lastIndex(where: { $0.at <= match.lowerBound }), places.last.map({ $0.at <= body.utf8.count }) == true
        else { return nil }
        let bytes = body.utf8
        let found = bytes.index(bytes.startIndex, offsetBy: match.lowerBound)
        let lower = bytes.index(bytes.startIndex, offsetBy: places[number].at)
        let upper = number + 1 < places.count ? bytes.index(bytes.startIndex, offsetBy: places[number + 1].at) : body.endIndex
        guard lower <= found, found < upper else { return nil }
        let name = places[number].name
        var from = lower, to = upper, start = name
        if name.hasPrefix("Page ") {
            start = String(name.prefix { $0 != "," }) + ": "
            // One word before it is enough: the row is short.
            let words = body[lower..<found].split(whereSeparator: \.isWhitespace)
            if let last = words.last { from = last.startIndex }
            to = body.index(found, offsetBy: 120, limitedBy: upper) ?? upper
            if to < upper, let gap = body[found..<to].lastIndex(where: \.isWhitespace) { to = gap }
        } else if name.hasSuffix(Self.rows) {
            // One cell of "name: lk-jump-01; address: 10.9.0.4".
            start = String(name.dropLast(Self.rows.count)) + ": "
            let line = body[lower..<found].lastIndex(where: \.isNewline).map(body.index(after:)) ?? lower
            let cell = body[line..<found].range(of: "; ", options: .backwards)?.upperBound ?? line
            from = body[cell..<found].range(of: ": ")?.upperBound ?? cell
            to = body[found..<upper].firstIndex { $0 == ";" || $0.isNewline } ?? upper
            // Of a long cell, only a few words before it.
            if let near = body.index(found, offsetBy: -Self.mostBefore, limitedBy: from), near > from {
                from = body[near..<found].firstIndex(where: \.isWhitespace) ?? found
                start += "…"
            }
        } else { return nil }
        let words = body[from..<to].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start + words + (name.hasPrefix("Page ") && to < upper ? "…" : ""),
                all.marks(in: words).map { SnippetMatch(location: $0.location + start.count, length: $0.length) })
    }

    /// How the reader of databases calls the first rows of a table.
    private static let rows = ", sample rows"
    /// A row shows about fifty letters, so what was found is always seen.
    private static let mostBefore = 24
}

extension SearchHit {
    /// Of a skill's own file. Nothing brings along one that isn't right.
    fileprivate static func comesWith(_ path: String, _ body: String) -> [String] {
        guard let folder = IndexExtractor.skillFolder(path), let skill = SkillFile(parsing: body), skill.isValid(folder: folder) else { return [] }
        return skill.contextTags.map { "#" + $0 } + skill.contextFolders.map { $0 + "/" }
    }
}

extension IndexReader {
    /// Fewer finds than this, and what has only some of the words is shown
    /// after them, up to so many in all. Nothing with all of them is nothing
    /// found: the finder says so, and ↵ looks further.
    static let fewFinds = 10

    /// What the finder shows for `text`. Nothing typed: everything lately, the
    /// last touched first. Otherwise an exact title, titles that start with
    /// the words, titles with the words in them, notes that begin with them,
    /// then the rest of the text, and at the end what has only some of the
    /// words. The recent win ties, and matches in the text that are about as
    /// good count as a tie.
    /// - Parameter aiKinds: only files that are for the person's AIs in one
    ///   of these kinds. Hidden notes stay in, with their lock: this is the
    ///   person's own view, and no AI gets anything from it. Nil is no limit; an empty
    ///   set matches nothing. With an empty `text` it lists everything of those
    ///   kinds, newest first.
    public func find(_ text: String, inProject project: String? = nil, aiKinds: Set<AIFileKind>? = nil) async throws -> PersonAnswer {
        try await call { call in try read(call) { db in
            let hidden = HiddenForPerson(vault, call.root)
            func isKnown(_ sql: String, _ values: [SQLiteValue]) throws -> Bool { try !db.query(sql + " LIMIT 1", bindings: values).isEmpty }
            let query = try IndexQuery.forPerson(text) { try isKnown("SELECT 1 FROM prop WHERE key = ?", [.text($0)]) }
            let matcher = TextMatcher(forPerson: query.terms)
            var answer = PersonAnswer(terms: query.terms)
            if let aiKinds, aiKinds.isEmpty { return answer }
            guard query.terms.isEmpty || !matcher.isEmpty else { return answer }

            func condition(_ filter: IndexQuery.Filter) -> (sql: String, values: [SQLiteValue]) {
                let value = SQLiteValue.text(IndexExtractor.filterValue(filter))
                if filter.key == "type" { return ("i.kind = ?", [value]) }
                let property = "i.id IN (SELECT item FROM prop WHERE key = ? AND fold = ?)"
                guard filter.key == "project" else { return (property, [.text(filter.key), value]) }
                let name = Self.escaped(filter.value.trimmingCharacters(in: .whitespaces))
                // The disk may spell "é" either way.
                let folders = [name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCanonicalMapping]
                return ("(\(property) OR i.path LIKE ? ESCAPE '\\' OR i.path LIKE ? ESCAPE '\\')",
                        [.text(filter.key), value] + folders.map { .text("Projects/\($0)/%") })
            }
            let filters = query.filters + (project.map { [IndexQuery.Filter(key: "project", value: $0)] } ?? [])
            let conditions = filters.map(condition)
            let (aiSQL, aiValues) = Self.aiKindSQL(aiKinds)
            let sql = conditions.map { " AND " + $0.sql }.joined() + aiSQL
            let values = conditions.flatMap(\.values) + aiValues
            // Among the things for the person's AIs, the kind goes before the date.
            let kinds = AIFileKind.allCases.map { "WHEN '\($0.rawValue)' THEN \($0.finderOrder)" }.joined(separator: " ")
            let touched = (aiKinds == nil || matcher.isEmpty ? "" : "CASE i.ai_kind \(kinds) END, ") + "max(coalesce(i.opened, 0), i.modified) DESC, i.id"

            // The words found by the text search, best first. All of the order
            // is in here, so the fifty that stay are the best fifty.
            func ranked(_ expression: String, most: Int) throws -> [SQLiteRow] {
                let title = matcher.foldedText
                let isNamed = "i.id IN (SELECT rowid FROM item_fts WHERE item_fts MATCH ?)"
                return try db.query(
                    """
                    SELECT \(Self.columns),
                           CASE WHEN i.title_fold = ? THEN \(FinderPlace.exactTitle.rawValue)
                                WHEN i.title_fold >= ? AND i.title_fold < ? THEN \(FinderPlace.titleStarts.rawValue)
                                WHEN \(isNamed) THEN \(FinderPlace.phraseInTitle.rawValue)
                                WHEN \(isNamed) THEN \(FinderPlace.wordsInTitle.rawValue)
                                WHEN instr((SELECT t.lead FROM item_text t WHERE t.id = i.id), ?) THEN \(FinderPlace.phraseInFirstLines.rawValue)
                                ELSE \(FinderPlace.text.rawValue) END AS place,
                           round(bm25(item_fts, 8.0, 4.0, 1.0)) AS score
                      FROM item_fts f JOIN item i ON i.id = f.rowid
                     WHERE item_fts MATCH ? AND i.companion = 0\(sql)
                     ORDER BY place, CASE WHEN place < \(FinderPlace.text.rawValue) THEN 0 ELSE score END, \(touched)
                     LIMIT \(most)
                    """,
                    bindings: [title, title, title + "\u{10FFFF}", matcher.asPhrase.ftsTitleExpression, matcher.ftsTitleExpression, matcher.leadText, expression]
                        .map(SQLiteValue.text) + values)
            }
            var rows: [SQLiteRow]
            var some: [SQLiteRow] = []
            let telling = matcher.telling
            if matcher.isEmpty {
                rows = try db.query("SELECT \(Self.columns) FROM item i WHERE i.companion = 0\(sql) ORDER BY \(touched) LIMIT 200", bindings: values)
            } else if !matcher.signs.isEmpty {
                // The search table has words only, so every text is looked at.
                let signs = matcher.signs.map(SQLiteValue.text)
                rows = try db.query(
                    """
                    SELECT \(Self.columns) FROM item i JOIN item_text t ON t.id = i.id WHERE i.companion = 0\(sql)
                    \(signs.map { _ in " AND (instr(t.title, ?) OR instr(t.name, ?) OR instr(t.body, ?))" }.joined())
                     ORDER BY \(signs.map { _ in "(instr(t.title, ?) = 0 AND instr(t.name, ?) = 0)" }.joined(separator: " OR ")), \(touched) LIMIT 50
                    """,
                    bindings: values + signs.flatMap { [$0, $0, $0] } + signs.flatMap { [$0, $0] })
            } else {
                rows = try ranked(matcher.ftsExpression, most: 50)
                if !rows.isEmpty, rows.count < Self.fewFinds, let telling { some = try ranked(telling.ftsAnyExpression, most: 2 * Self.fewFinds) }
                // The index has names without their extension.
                let typed = query.terms.joined(separator: " ")
                if typed.contains(".") {
                    let files = try db.query(
                        "SELECT \(Self.columns) FROM item i WHERE i.companion = 0 AND i.path LIKE ? ESCAPE '\\'\(sql) ORDER BY \(touched) LIMIT 20",
                        bindings: [.text("%\(Self.escaped(typed))%")] + values)
                    rows = files + rows
                }
            }
            var seen = Set<String>()
            let words = FinderWords(matcher), someWords = FinderWords(telling ?? matcher)
            for (number, row) in (rows + some).enumerated() {
                let isWhole = number < rows.count
                guard isWhole || answer.hits.count < Self.fewFinds else { break }
                var item = Row(row).item
                guard seen.insert(item.path).inserted else { continue }
                try Task.checkCancellation()
                var body = ""
                if !matcher.isEmpty || hidden.needsText || item.aiKind == .skill {
                    body = try db.query("SELECT t.body FROM item i JOIN item_text t ON t.id = i.id WHERE i.path = ?", bindings: [.text(item.path)])
                        .first?.text(at: 0) ?? ""
                }
                item.isHiddenFromAI = item.isHiddenFromAI || hidden.holds(item.path, body)
                var hit = SearchHit(item: item)
                if item.aiKind == .skill { hit.comesWith = SearchHit.comesWith(item.path, body) }
                if !matcher.isEmpty {
                    let places = try db.query("SELECT p.at, p.name FROM place p JOIN item i ON i.id = p.item WHERE i.path = ? ORDER BY p.at", bindings: [.text(item.path)])
                        .map { TextPlace(at: Int($0.int(at: 0) ?? 0), name: $0.text(at: 1) ?? "") }
                    (hit.snippet, hit.matches) = (isWhole ? words : someWords).snippet(of: body, title: item.title, places: places)
                }
                answer.hits.append(hit)
                if item.kind == DocumentKind.board.rawValue {
                    // Every name that goes on after a dot: "/" is the sign after ".".
                    let name = (item.path as NSString).lastPathComponent, start = String(item.path.dropLast(name.count)) + FileNames.shown(name)
                    let beside = try db.query(
                        "SELECT path FROM item WHERE (path = ? OR (path >= ? AND path < ?)) AND kind = ? AND companion = 0",
                        bindings: [start, start + ".", start + "/", item.kind].map(SQLiteValue.text)).compactMap { $0.text(at: 0) }
                    if !FileNames.twins(of: name, among: beside.map { ($0 as NSString).lastPathComponent }).isEmpty { answer.twins.insert(item.path) }
                }
            }
            if answer.hits.isEmpty {
                answer.unknownFilter = try query.filters.first {
                    let (sql, values) = condition($0)
                    return try !isKnown("SELECT 1 FROM item i WHERE i.companion = 0 AND \(sql)", values)
                }?.forPerson
            }
            return answer
        } }
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: #"([\\%_])"#, with: #"\\$1"#, options: .regularExpression)
    }
}

/// What the person keeps from AIs, for marks on their own screen. The text is
/// the index's, so it can be a moment old. When the list can't be read
/// everything is hidden, as it is for the tools.
private struct HiddenForPerson {
    private let hidden: HiddenFromAIs?
    private let root: VaultFolder.Root

    init(_ vault: BaseVault, _ root: VaultFolder.Root) {
        hidden = try? vault.hiddenFromAIs()
        self.root = root
    }

    var needsText: Bool { hidden?.hasTags == true }

    func holds(_ path: String, _ text: String) -> Bool {
        guard let hidden else { return true }
        return hidden.hides(at: root.url(path)) || (hidden.hasTags && hidden.hides(text: text))
    }
}

/// How `NoteFiles` comes by notes. Tests have a disk that hangs.
struct NoteDisk: Sendable {
    var list: @Sendable (VaultFolder.Root) throws -> VaultFolder.Listing = { try VaultFolder.list("", in: $0) }
    var isAway: @Sendable (VaultFolder.File) -> Bool = { $0.isAway }
    var read: @Sendable (_ path: String, _ url: URL) async throws -> IndexExtractor.Result = { [extractor = IndexExtractor(registry: .standard)] in
        try await extractor.read($0, at: $1)
    }
}

/// A thread for work that asks the disk. A drive that is gone can hold it for
/// minutes, and the threads everything else shares go on.
final class OwnThread: TaskExecutor {
    private let queue: DispatchQueue

    init(_ label: String) { queue = DispatchQueue(label: label, qos: .userInitiated) }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

/// The same search without an index, for as long as there is none: it reads
/// the notes themselves. Other files are not looked at. A note is read once
/// and again when it changes.
public actor NoteFiles {
    private let folder: VaultFolder
    /// Whose list says what no AI sees: the Context vault's, for a linked one too.
    private let vault: BaseVault
    private let disk: NoteDisk
    /// Only reading is done here, so a note that never gives its bytes holds
    /// this one thread, and the folder can still be listed.
    private let reading = OwnThread("context.index.files.read")
    private var notes: [String: IndexRecord] = [:]
    private let isLinked: Bool
    /// One look at a time: while one waits for the disk, no other starts.
    private var isLooking = false
    private var waiting: [(id: UUID, next: CheckedContinuation<Void, any Error>)] = []

    private let queue = DispatchSerialQueue(label: "context.index.files", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init(vaultRoot: URL, databaseURL: URL, hiddenList: HiddenList = .standard) {
        folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        vault = BaseVault(root: vaultRoot, hiddenList: hiddenList)
        isLinked = false
        disk = NoteDisk()
    }

    /// For the notes of a linked vault, which has no index. They go by the
    /// names of their files, as in the Library and in Obsidian.
    init(linked: URL, base: BaseVault, disk: NoteDisk = NoteDisk()) {
        isLinked = true
        self.disk = disk
        folder = VaultFolder(url: linked, databaseURL: base.state.appendingPathComponent("none"), leavingOut: base.root)
        vault = base
    }

    /// Whose texts are in memory.
    var held: Set<String> { Set(notes.keys) }

    /// Lets go of the texts.
    func forget() { notes = [:] }

    private func takeTurn() async throws {
        guard isLooking else { return isLooking = true }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { next.resume(throwing: CancellationError()) } else { waiting.append((id, next)) }
            }
        } onCancel: {
            // Another question took its place.
            Task(priority: .userInitiated) { await self.giveUp(id) }
        }
    }

    private func giveUp(_ id: UUID) {
        guard let at = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: at).next.resume(throwing: CancellationError())
    }

    private func passTurn() {
        if waiting.isEmpty { isLooking = false } else { waiting.removeFirst().next.resume() }
    }

    public func find(_ text: String, inProject project: String? = nil, aiKinds: Set<AIFileKind>? = nil) async throws -> PersonAnswer {
        try await look(text, inProject: project, aiKinds: aiKinds).answer
    }

    /// How many of the telling words each note has, and nil for one with all
    /// that was typed. Every text is read, so all the cores help.
    private static func counts(_ notes: [IndexRecord], _ matcher: TextMatcher, _ telling: TextMatcher?) async throws -> [Int?] {
        let size = max(100, notes.count / ProcessInfo.processInfo.activeProcessorCount + 1)
        return try await withThrowingTaskGroup(of: (Int, [Int?]).self) { group in
            for start in stride(from: 0, to: notes.count, by: size) {
                let part = notes[start..<min(start + size, notes.count)]
                group.addTask {
                    (start, try part.map { note in
                        try Task.checkCancellation()
                        guard !note.answers(matcher, []) else { return nil }
                        return telling?.countOfTerms(names: [note.title, IndexRecord.plainName(note.path)], text: note.body) ?? 0
                    })
                }
            }
            var all: [Int: [Int?]] = [:]
            for try await (start, part) in group { all[start] = part }
            return all.sorted { $0.key < $1.key }.flatMap(\.value)
        }
    }

    /// The notes by name and date only; none is opened. `unread` counts the
    /// folders that couldn't be looked into.
    func list() throws -> (notes: [(path: String, modified: Date)], unread: Int) {
        let listing = try disk.list(folder.root())
        return (Self.notes(in: listing).map { ($0.path, Date(timeIntervalSince1970: $0.stamp.modified)) }, listing.unlisted.count)
    }

    private static func unread(_ file: VaultFolder.File) -> IndexRecord {
        var record = IndexRecord(path: file.path, kind: DocumentKind.note.rawValue, title: IndexRecord.plainName(file.path), stamp: file.stamp)
        (record.wasRead, record.isHiddenFromAI) = (false, true)
        return record
    }

    private static func notes(in listing: VaultFolder.Listing) -> [VaultFolder.File] {
        listing.files.filter { ["md", "markdown"].contains(($0.path as NSString).pathExtension.lowercased()) }
    }

    /// `unread` counts the notes and folders that couldn't be read. What was
    /// looked for may be in one of them.
    /// - Parameter tagged: notes with one of these tags come before the others.
    func look(_ text: String, inProject project: String? = nil, aiKinds: Set<AIFileKind>? = nil, tagged: [String] = []) async throws -> (answer: PersonAnswer, unread: Int) {
        try await takeTurn()
        defer { passTurn() }
        try Task.checkCancellation()
        let root = try folder.root(), hidden = HiddenForPerson(vault, root)
        let listing = try disk.list(root)
        let files = Self.notes(in: listing)
        // Nothing of a note that is gone stays in memory.
        let listed = Set(files.map(\.path))
        notes = notes.filter { listed.contains($0.key) }
        var found: [IndexRecord] = []
        for file in files {
            try Task.checkCancellation()
            if notes[file.path]?.stamp != file.stamp || notes[file.path]?.wasRead == false {
                let url = root.url(file.path)
                // A search doesn't fetch a whole vault from iCloud. Its name counts.
                let read = isLinked && disk.isAway(file) ? .record(Self.unread(file))
                    : try await withTaskExecutorPreference(reading) { [disk] in try await disk.read(file.path, url) }
                try Task.checkCancellation()
                switch read {
                case .record(var record):
                    if isLinked { record.title = IndexRecord.plainName(file.path) }
                    notes[file.path] = record
                case .gone: notes[file.path] = nil
                case .changed: break // Its last version, until it is read again.
                }
            }
            if let note = notes[file.path], !note.isCompanion { found.append(note) }
        }
        // Not one that is too long or no text: it would be so at every question.
        let unread = listing.unlisted.count + found.count { !$0.wasRead }
        let query = IndexQuery.forPerson(text) { key in found.contains { $0.props.contains { $0.key == key } } }
        let matcher = TextMatcher(forPerson: query.terms)
        var answer = PersonAnswer(terms: query.terms)
        if let aiKinds, aiKinds.isEmpty { return (answer, unread) }
        guard query.terms.isEmpty || !matcher.isEmpty else { return (answer, unread) }

        let everything = TextMatcher(terms: [])
        func fits(_ note: IndexRecord, _ filter: IndexQuery.Filter) -> Bool {
            filter.isFolder(of: note.path) || note.answers(everything, [filter])
        }
        let filters = query.filters + (project.map { [IndexQuery.Filter(key: "project", value: $0)] } ?? [])
        let telling = matcher.telling
        let words = FinderWords(matcher), someWords = FinderWords(telling ?? matcher)
        func isTagged(_ note: IndexRecord) -> Bool {
            !tagged.isEmpty && note.props.contains { prop in
                guard prop.key == "tag" else { return false }
                let own = IndexQuery.fold(prop.text)
                return tagged.contains { own == $0 || own.hasPrefix($0 + "/") }
            }
        }
        var ranked: [(place: Int, kind: Int, number: Int, note: IndexRecord)] = []
        var some: [(count: Int, note: IndexRecord)] = []
        func kindFits(_ note: IndexRecord) -> Bool {
            guard let aiKinds else { return true }
            return note.aiKind.map { aiKinds.contains($0) } ?? false
        }
        func isHidden(_ note: IndexRecord) -> Bool { note.isHiddenFromAI || hidden.holds(note.path, note.body) }
        found.sort { (-$0.stamp.modified, $0.path) < (-$1.stamp.modified, $1.path) }
        let candidates = found.enumerated().filter { _, note in filters.allSatisfy { fits(note, $0) } && kindFits(note) }
        let counts = matcher.isEmpty ? [] : try await Self.counts(candidates.map(\.element), matcher, telling)
        for (at, (number, note)) in candidates.enumerated() {
            guard !matcher.isEmpty else { ranked.append((0, 0, number, note)); continue }
            guard let count = counts[at] else { ranked.append((words.place(in: note).rawValue, aiKinds == nil ? 0 : note.aiKind?.finderOrder ?? 0, number, note)); continue }
            if count > 0 { some.append((count, note)) }
        }
        ranked.sort { ($0.place, $0.kind, $0.number) < ($1.place, $1.kind, $1.number) }
        if !tagged.isEmpty { ranked = ranked.filter { isTagged($0.note) } + ranked.filter { !isTagged($0.note) } }
        var shown = ranked.prefix(matcher.isEmpty ? 200 : 50).map { (note: $0.note, words: words) }
        if !matcher.isEmpty, !shown.isEmpty, shown.count < IndexReader.fewFinds {
            // More of the words first; `some` is by date already.
            let order = some.enumerated().sorted { (-$0.element.count, $0.offset) < (-$1.element.count, $1.offset) }
            shown += order.prefix(IndexReader.fewFinds - shown.count).map { (note: $0.element.note, words: someWords) }
        }
        answer.hits = shown.map { note, words in
            let snippet = matcher.isEmpty ? ("", []) : words.snippet(of: note.body, title: note.title, places: [])
            var hit = SearchHit(item: IndexedItem(
                path: note.path, kind: note.kind, title: note.title, modified: Date(timeIntervalSince1970: note.stamp.modified),
                isHiddenFromAI: isHidden(note), size: note.stamp.size, aiKind: note.aiKind), snippet: snippet.0, matches: snippet.1)
            if note.aiKind == .skill { hit.comesWith = SearchHit.comesWith(note.path, note.body) }
            return hit
        }
        if answer.hits.isEmpty {
            answer.unknownFilter = query.filters.first { filter in !found.contains { fits($0, filter) } }?.forPerson
        }
        return (answer, unread)
    }
}
