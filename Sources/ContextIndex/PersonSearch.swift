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

    public init(hits: [SearchHit] = [], terms: [String] = [], unknownFilter: String? = nil) {
        (self.hits, self.terms, self.unknownFilter) = (hits, terms, unknownFilter)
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

/// Which find is the better one. Both searches order by it.
private struct FinderRank: Comparable {
    enum Place: Int {
        /// Its whole name was typed, with the ending.
        case fileName
        case exactTitle, titleStarts, phraseInTitle, wordsInTitle, phraseInFirstLines, text
        /// It has some of the words, not all.
        case someWords
    }

    let place: Place
    /// How good the match in the text is; lower is better. About as good
    /// counts as a tie.
    var score = 0.0
    /// Among the things for the person's AIs.
    var kind = 0
    /// The order they were found in: the last touched first.
    var number = 0

    static func < (a: Self, b: Self) -> Bool {
        (a.place.rawValue, a.score, a.kind, a.number) < (b.place.rawValue, b.score, b.kind, b.number)
    }

    /// A skill is something to use now, a pack holds many things: that is the
    /// order of the kinds when nothing else says which is better.
    static func order(of kind: AIFileKind?) -> Int {
        switch kind {
        case .skill: 0
        case .voice: 1
        case .prompt: 2
        case .rules: 3
        case .pack: 4
        case nil: 5
        }
    }
}

/// What was typed, looked for in one file's title and text.
private struct FinderWords {
    let all: TextMatcher
    let phrase: TextMatcher
    private let title: String

    init(_ matcher: TextMatcher) { (all, phrase, title) = (matcher, matcher.asPhrase, matcher.foldedText) }

    func place(title: String, path: String, body: String, isSkill: Bool) -> FinderRank.Place {
        let names = [title, IndexRecord.plainName(path)]
        guard all.signs.isEmpty else { return all.allMatch(names: names, text: "") ? .wordsInTitle : .text }
        let folded = TextMatcher.folded(title)
        if folded == self.title { return .exactTitle }
        if folded.hasPrefix(self.title) { return .titleStarts }
        if phrase.allMatch(names: names, text: "") { return .phraseInTitle }
        if all.allMatch(names: names, text: "") { return .wordsInTitle }
        return phrase.matches(in: Self.firstLines(of: body, title: title, isSkill: isSkill), most: 1).isEmpty ? .text : .phraseInFirstLines
    }

    /// Three lines, without the front matter and the title. What a skill is
    /// for is in its front matter.
    private static func firstLines(of body: String, title: String, isSkill: Bool) -> String {
        let text = isSkill ? body[...] : body[afterTitle(in: body, title)...]
        return text.prefix(2_000).split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
            .prefix(isSkill ? 8 : 3).joined(separator: "\n")
    }

    /// Past the front matter and the line that is the title already.
    private static func afterTitle(in body: String, _ title: String) -> String.Index {
        let start = TextMatcher.bodyStart(of: body)
        guard let first = body[start...].firstIndex(where: { !$0.isWhitespace }) else { return start }
        let line = body[first...].prefix { !$0.isNewline }
        guard line.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces) == title else { return start }
        return line.endIndex
    }

    /// The words around what was found. The title is on the row already, so it
    /// is only shown again when the words are nowhere else.
    func snippet(of body: String, title: String, places: [TextPlace]) -> (text: String, matches: [SnippetMatch]) {
        if let placed = placed(body, places) { return placed }
        let rest = String(body[Self.afterTitle(in: body, title)...])
        guard !all.matches(in: rest, most: 1).isEmpty else { return all.snippet(of: body, phrase: phrase) }
        return all.snippet(of: rest, phrase: phrase)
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
        var from = lower, to = upper, prefix = name
        if name.hasPrefix("Page ") {
            prefix = String(name.prefix { $0 != "," })
            // One word before it is enough: the row is short.
            let words = body[lower..<found].split(whereSeparator: \.isWhitespace)
            if let last = words.last { from = last.startIndex }
            to = body.index(found, offsetBy: 120, limitedBy: upper) ?? upper
            if to < upper, let gap = body[found..<to].lastIndex(where: \.isWhitespace) { to = gap }
        } else if name.hasSuffix(Self.rows) {
            // One cell of "name: lk-jump-01; address: 10.9.0.4".
            prefix = String(name.dropLast(Self.rows.count))
            let line = body[lower..<found].lastIndex(where: \.isNewline).map(body.index(after:)) ?? lower
            let cell = body[line..<found].range(of: "; ", options: .backwards)?.upperBound ?? line
            from = body[cell..<found].range(of: ": ")?.upperBound ?? cell
            to = body[found..<upper].firstIndex { $0 == ";" || $0.isNewline } ?? upper
        } else { return nil }
        let words = body[from..<to].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let start = prefix + ": "
        return (start + words + (name.hasPrefix("Page ") && to < upper ? "…" : ""),
                all.marks(in: words).map { SnippetMatch(location: $0.location + start.count, length: $0.length) })
    }

    /// How the reader of databases calls the first rows of a table.
    private static let rows = ", sample rows"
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
    /// after them, up to so many more.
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
            let touched = "max(coalesce(i.opened, 0), i.modified) DESC, i.id"

            // The words found by the text search, best first. `place` and
            // `score` only choose which fifty: the text says the rest.
            func ranked(_ expression: String, most: Int) throws -> [SQLiteRow] {
                let title = matcher.foldedText
                return try db.query(
                    """
                    SELECT \(Self.columns),
                           CASE WHEN i.title_fold = ? THEN 0 WHEN i.title_fold >= ? AND i.title_fold < ? THEN 1
                                WHEN i.id IN (SELECT rowid FROM item_fts WHERE item_fts MATCH ?) THEN 2 ELSE 3 END AS place,
                           round(bm25(item_fts, 8.0, 4.0, 1.0)) AS score
                      FROM item_fts f JOIN item i ON i.id = f.rowid
                     WHERE item_fts MATCH ? AND i.companion = 0\(sql)
                     ORDER BY place, CASE WHEN place < 3 THEN 0 ELSE score END, \(touched)
                     LIMIT \(most)
                    """,
                    bindings: [.text(title), .text(title), .text(title + "\u{10FFFF}"), .text(matcher.ftsTitleExpression), .text(expression)] + values)
            }
            var rows: [SQLiteRow]
            var named: Set<String> = [], some: [SQLiteRow] = []
            if matcher.isEmpty {
                rows = try db.query("SELECT \(Self.columns) FROM item i WHERE i.companion = 0\(sql) ORDER BY \(touched) LIMIT 200", bindings: values)
            } else if !matcher.signs.isEmpty {
                // The search table has words only, so every text is looked at.
                let signs = matcher.signs.map(SQLiteValue.text)
                rows = try db.query(
                    """
                    SELECT \(Self.columns) FROM item i JOIN item_text t ON t.id = i.id WHERE i.companion = 0\(sql)
                    \(signs.map { _ in " AND (instr(t.title, ?) OR instr(t.name, ?) OR instr(t.body, ?))" }.joined())
                     ORDER BY \(signs.map { _ in "instr(t.title, ?) = 0" }.joined(separator: " OR ")), \(touched) LIMIT 50
                    """,
                    bindings: values + signs.flatMap { [$0, $0, $0] } + signs)
            } else {
                rows = try ranked(matcher.ftsExpression, most: 50)
                if rows.count < Self.fewFinds, let any = matcher.ftsAnyExpression { some = try ranked(any, most: 2 * Self.fewFinds) }
                // The index has names without their extension.
                let typed = query.terms.joined(separator: " ")
                if typed.contains(".") {
                    let files = try db.query(
                        "SELECT \(Self.columns) FROM item i WHERE i.companion = 0 AND i.path LIKE ? ESCAPE '\\'\(sql) ORDER BY \(touched) LIMIT 20",
                        bindings: [.text("%\(Self.escaped(typed))%")] + values)
                    named = Set(files.map { Row($0).item.path })
                    rows = files + rows
                }
            }
            var seen = Set<String>()
            var finds: [(rank: FinderRank, hit: SearchHit)] = []
            let words = FinderWords(matcher)
            for (row, isWhole) in rows.map({ ($0, true) }) + some.map({ ($0, false) }) {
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
                // By day, in the order they came.
                var rank = FinderRank(place: .text)
                if !matcher.isEmpty {
                    let places = try db.query("SELECT p.at, p.name FROM place p JOIN item i ON i.id = p.item WHERE i.path = ? ORDER BY p.at", bindings: [.text(item.path)])
                        .map { TextPlace(at: Int($0.int(at: 0) ?? 0), name: $0.text(at: 1) ?? "") }
                    (hit.snippet, hit.matches) = words.snippet(of: body, title: item.title, places: places)
                    rank = FinderRank(place: named.contains(item.path) ? .fileName : !isWhole ? .someWords
                        : words.place(title: item.title, path: item.path, body: body, isSkill: item.aiKind == .skill))
                    // `score` comes after `columns` and `place`.
                    if rank.place == .text || rank.place == .someWords { rank.score = row.double(at: row.values.count - 1) ?? 0 }
                    if aiKinds != nil { rank.kind = FinderRank.order(of: item.aiKind) }
                }
                rank.number = finds.count
                finds.append((rank, hit))
                if !isWhole, finds.count >= Self.fewFinds { break }
            }
            answer.hits = finds.sorted { $0.rank < $1.rank }.map(\.hit)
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

/// The same search without an index, for as long as there is none: it reads
/// the notes themselves. Other files are not looked at. A note is read once
/// and again when it changes.
public actor NoteFiles {
    private let folder: VaultFolder
    private let vault: BaseVault
    private let extractor = IndexExtractor(registry: .standard)
    private var notes: [String: IndexRecord] = [:]

    private let queue = DispatchSerialQueue(label: "context.index.files", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init(vaultRoot: URL, databaseURL: URL, hiddenList: HiddenList = .standard) {
        folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        vault = BaseVault(root: vaultRoot, hiddenList: hiddenList)
    }

    /// For tests.
    var held: Set<String> { Set(notes.keys) }

    public func find(_ text: String, inProject project: String? = nil, aiKinds: Set<AIFileKind>? = nil) async throws -> PersonAnswer {
        let root = try folder.root(), hidden = HiddenForPerson(vault, root)
        let files = try VaultFolder.list("", in: root).files.filter { ["md", "markdown"].contains(($0.path as NSString).pathExtension.lowercased()) }
        // Nothing of a note that is gone stays in memory.
        let listed = Set(files.map(\.path))
        notes = notes.filter { listed.contains($0.key) }
        var found: [IndexRecord] = []
        for file in files {
            try Task.checkCancellation()
            if notes[file.path]?.stamp != file.stamp {
                switch try await extractor.read(file.path, at: root.url(file.path)) {
                case .record(let record): notes[file.path] = record
                case .gone: notes[file.path] = nil
                case .changed: break // Its last version, until it is read again.
                }
            }
            if let note = notes[file.path], !note.isCompanion { found.append(note) }
        }
        let query = IndexQuery.forPerson(text) { key in found.contains { $0.props.contains { $0.key == key } } }
        let matcher = TextMatcher(forPerson: query.terms)
        var answer = PersonAnswer(terms: query.terms)
        if let aiKinds, aiKinds.isEmpty { return answer }
        guard query.terms.isEmpty || !matcher.isEmpty else { return answer }

        let everything = TextMatcher(terms: [])
        func fits(_ note: IndexRecord, _ filter: IndexQuery.Filter) -> Bool {
            filter.isFolder(of: note.path) || note.answers(everything, [filter])
        }
        let filters = query.filters + (project.map { [IndexQuery.Filter(key: "project", value: $0)] } ?? [])
        let words = FinderWords(matcher)
        var ranked: [(rank: FinderRank, note: IndexRecord)] = []
        var some: [(count: Int, note: IndexRecord)] = []
        func kindFits(_ note: IndexRecord) -> Bool {
            guard let aiKinds else { return true }
            return note.aiKind.map { aiKinds.contains($0) } ?? false
        }
        func isHidden(_ note: IndexRecord) -> Bool { note.isHiddenFromAI || hidden.holds(note.path, note.body) }
        found.sort { (-$0.stamp.modified, $0.path) < (-$1.stamp.modified, $1.path) }
        for (number, note) in found.enumerated() where filters.allSatisfy({ fits(note, $0) }) && kindFits(note) {
            try Task.checkCancellation()
            guard !matcher.isEmpty else { ranked.append((FinderRank(place: .text, number: number), note)); continue }
            let kind = aiKinds == nil ? 0 : FinderRank.order(of: note.aiKind)
            guard note.answers(matcher, []) else {
                let count = matcher.ftsAnyExpression == nil ? 0 : matcher.countOfLong(names: [note.title, IndexRecord.plainName(note.path)], text: note.body)
                if count > 0 { some.append((count, note)) }
                continue
            }
            let place = words.place(title: note.title, path: note.path, body: note.body, isSkill: note.aiKind == .skill)
            ranked.append((FinderRank(place: place, kind: kind, number: number), note))
        }
        ranked.sort { $0.rank < $1.rank }
        var shown = ranked.prefix(matcher.isEmpty ? 200 : 50).map(\.note)
        if !matcher.isEmpty, shown.count < IndexReader.fewFinds {
            // More of the words first; `some` is by date already.
            let order = some.enumerated().sorted { (-$0.element.count, $0.offset) < (-$1.element.count, $1.offset) }
            shown += order.prefix(IndexReader.fewFinds - shown.count).map(\.element.note)
        }
        answer.hits = shown.map { note in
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
        return answer
    }
}
