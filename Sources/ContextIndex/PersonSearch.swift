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

extension IndexReader {
    /// What the finder shows for `text`. Nothing typed: everything lately, the
    /// last touched first. Otherwise an exact title, titles that start with
    /// the words, then text. The recent win ties, and matches in the text that
    /// are about as good count as a tie.
    /// - Parameter aiKinds: only files that are for the person's AIs in one
    ///   of these kinds, without those no AI may see. Nil is no limit; an empty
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

            var rows: [SQLiteRow]
            if matcher.isEmpty {
                rows = try db.query("SELECT \(Self.columns) FROM item i WHERE i.companion = 0\(sql) ORDER BY \(touched) LIMIT \(aiKinds == nil ? 200 : -1)", bindings: values)
            } else if !matcher.signs.isEmpty {
                // The search table has words only, so every text is looked at.
                let signs = matcher.signs.map(SQLiteValue.text)
                rows = try db.query(
                    """
                    SELECT \(Self.columns) FROM item i JOIN item_text t ON t.id = i.id WHERE i.companion = 0\(sql)
                    \(signs.map { _ in " AND (instr(t.title, ?) OR instr(t.name, ?) OR instr(t.body, ?))" }.joined())
                     ORDER BY \(signs.map { _ in "instr(t.title, ?) = 0" }.joined(separator: " OR ")), \(touched) LIMIT \(aiKinds == nil ? 50 : -1)
                    """,
                    bindings: values + signs.flatMap { [$0, $0, $0] } + signs)
            } else {
                let title = matcher.foldedText
                rows = try db.query(
                    """
                    SELECT \(Self.columns),
                           CASE WHEN i.title_fold = ? THEN 0 WHEN i.title_fold >= ? AND i.title_fold < ? THEN 1 ELSE 2 END AS place
                      FROM item_fts f JOIN item i ON i.id = f.rowid
                     WHERE item_fts MATCH ? AND i.companion = 0\(sql)
                     ORDER BY place, CASE WHEN place < 2 THEN 0 ELSE round(bm25(item_fts, 8.0, 4.0, 1.0)) END, \(touched)
                     LIMIT \(aiKinds == nil ? 50 : -1)
                    """,
                    bindings: [.text(title), .text(title), .text(title + "\u{10FFFF}"), .text(matcher.ftsExpression)] + values)
                // The index has names without their extension.
                let typed = query.terms.joined(separator: " ")
                if typed.contains(".") {
                    rows = try db.query(
                        "SELECT \(Self.columns) FROM item i WHERE i.companion = 0 AND i.path LIKE ? ESCAPE '\\'\(sql) ORDER BY \(touched) LIMIT \(aiKinds == nil ? 20 : -1)",
                        bindings: [.text("%\(Self.escaped(typed))%")] + values) + rows
                }
            }
            var seen = Set<String>()
            for var item in rows.map({ Row($0).item }) where seen.insert(item.path).inserted {
                try Task.checkCancellation()
                if aiKinds != nil, answer.hits.count == (matcher.isEmpty ? 200 : 50) { break }
                var body = ""
                if !matcher.isEmpty || hidden.needsText {
                    body = try db.query("SELECT t.body FROM item i JOIN item_text t ON t.id = i.id WHERE i.path = ?", bindings: [.text(item.path)])
                        .first?.text(at: 0) ?? ""
                }
                item.isHiddenFromAI = item.isHiddenFromAI || hidden.holds(item.path, body)
                if aiKinds != nil, item.isHiddenFromAI { continue }
                guard !matcher.isEmpty else { answer.hits.append(SearchHit(item: item)); continue }
                let snippet = matcher.snippet(of: body)
                answer.hits.append(SearchHit(item: item, snippet: snippet.text, matches: snippet.matches))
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
        let title = matcher.foldedText
        var ranked: [(place: Int, note: IndexRecord)] = []
        func kindFits(_ note: IndexRecord) -> Bool {
            guard let aiKinds else { return true }
            return note.aiKind.map { aiKinds.contains($0) } ?? false
        }
        func isHidden(_ note: IndexRecord) -> Bool { note.isHiddenFromAI || hidden.holds(note.path, note.body) }
        for note in found where filters.allSatisfy({ fits(note, $0) }) && kindFits(note) {
            try Task.checkCancellation()
            if aiKinds != nil, isHidden(note) { continue }
            guard !matcher.isEmpty else { ranked.append((0, note)); continue }
            guard note.answers(matcher, []) else { continue }
            if !matcher.signs.isEmpty {
                ranked.append((matcher.allMatch(names: [note.title], text: "") ? 0 : 1, note))
                continue
            }
            let name = TextMatcher.folded(note.title)
            ranked.append((name == title ? 0 : name.hasPrefix(title) ? 1 : 2, note))
        }
        ranked.sort { ($0.place, -$0.note.stamp.modified, $0.note.path) < ($1.place, -$1.note.stamp.modified, $1.note.path) }
        answer.hits = ranked.prefix(matcher.isEmpty ? 200 : 50).map { _, note in
            let snippet = matcher.isEmpty ? ("", []) : matcher.snippet(of: note.body)
            return SearchHit(item: IndexedItem(
                path: note.path, kind: note.kind, title: note.title, modified: Date(timeIntervalSince1970: note.stamp.modified),
                isHiddenFromAI: isHidden(note), size: note.stamp.size, aiKind: note.aiKind), snippet: snippet.0, matches: snippet.1)
        }
        if answer.hits.isEmpty {
            answer.unknownFilter = query.filters.first { filter in !found.contains { fits($0, filter) } }?.forPerson
        }
        return answer
    }
}
