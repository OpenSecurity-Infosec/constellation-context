import ContextAI
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import CryptoKit
import Foundation

/// Where the writer looks for something to write from: one page of one vault.
struct WriterPlaces: Sendable {
    var vault: BaseVault
    /// The page's own place in the vault.
    var path: String
    /// Nil until the index is there. Without it only the person's own words go along.
    var reader: IndexReader?
    /// Where the uses of skills are written down. Nil in tests.
    var skillUses: URL?

    func isSamePage(as other: WriterPlaces?) -> Bool { other?.path == path && other?.vault.root == vault.root }
}

/// Everything that was found for one page, before anything is chosen.
struct WriterFound: Sendable {
    var page: PartsPage
    var sources: [PartsSource] = []
    /// Every client the vault names. Only ever used to keep a page out.
    var clients: [String] = []
    var aiMarks = Set<UInt64>()
    /// The file each source was read from, to see before a request leaves
    /// whether it is still the same, and to know it by another name.
    var marks: [String: WriterMark] = [:]
    /// The page's own file.
    var own: WriterMark?
    /// False while there was no index to ask.
    var sawIndex = false
    /// False when not every note could be asked for the names of clients.
    var isWhole = true
    /// What the sources call a password, to hide it on the page too. Never sent.
    var unsent: UnsentWords = []
    /// All of it, gone through once for choosing.
    var reading: PartsReading?

    /// The clients of each source that was read, as they were then.
    func owners() -> [String: [String]] {
        var all: [String: [String]] = [:]
        for source in sources.flatMap({ [$0] + ($0.rows ?? []) }) where source.blocked == nil { all[source.id] = source.clients }
        return all
    }
}

/// Finds and reads what a page could be written from. Everything here runs off
/// the main thread, but `mayStillGo`, which reads the few files that are going.
///
/// The index is asked with private notes in it, but only for where to look and
/// for the names of clients. No text comes from it: each file is read here,
/// and only when an AI may see all of it.
enum WriterSources {
    /// How many pages, linked notes and rows are read at most.
    static let mostPages = 24, mostLinks = 12, mostRows = 40
    static let mostBytes = 262_144
    /// Files of this kind are asked for by name, never learned from.
    private static let ownTypes: Set<String> = Set(AIFileKind.allCases.map(\.rawValue))
    private static let clientKeys = ["client", "clients", "customer", "customers"]

    static func find(_ places: WriterPlaces, text: String, learnFrom: [String], added: [String], ledger: WriterLedger) async -> WriterFound {
        // Each source is covered by itself, and they go together.
        let names = BlackOutNames()
        var found = await BlackOutNames.$current.withValue(names) { await collect(places, text: text, learnFrom: learnFrom, added: added, ledger: ledger) }
        found.unsent = UnsentWords(names.values)
        found.sources = found.sources.map { hiding(names.values, in: $0) }
        found.own = WriterMark(of: places.vault.url(forRelativePath: places.path))
        found.reading = PartsReading(page: found.page, sources: found.sources, clients: found.clients, aiMarks: found.aiMarks)
        return found
    }

    private static func hiding(_ values: [String], in source: PartsSource) -> PartsSource {
        guard !values.isEmpty else { return source }
        var source = source
        source.text = BlackOut.hide(values, in: source.text).text
        source.whole = source.whole.map { BlackOut.hide(values, in: $0).text }
        source.rows = source.rows?.map { hiding(values, in: $0) }
        return source
    }

    private static func collect(_ places: WriterPlaces, text: String, learnFrom: [String], added: [String], ledger: WriterLedger) async -> WriterFound {
        let page = page(text, places), facts = IndexReader.facts(path: places.path, text: text)
        var found = WriterFound(page: page)
        guard let gate = Gate(places.vault) else { return found }
        let learned = await ledger.marks(places.vault)
        found.aiMarks = learned ?? []

        func keep(_ source: PartsSource) {
            var source = source
            // Without knowing what an AI wrote, nothing passes for the person's own.
            if learned == nil, source.kind == .page, source.blocked == nil { source.blocked = "it can't be told what an AI wrote" }
            found.sources.append(source)
        }
        func read(_ path: String, _ kind: PartsSource.Kind, title: String? = nil) -> PartsSource? {
            guard let (source, mark) = gate.source(path, kind, title: title) else { return nil }
            if let mark { found.marks[source.id] = mark }
            return source
        }

        if let reader = places.reader {
            let (names, isWhole) = await names(of: reader, places.vault)
            // Without the names of all clients nobody can say whose a page is.
            guard let names else { return found }
            (found.clients, found.sawIndex, found.isWhole) = (names, true, isWhole)
            let asides = Set(((try? await reader.aiItems(includePrivate: true, limit: 2_000)) ?? []).map(\.path))

            // How the person writes.
            if let voice = try? await reader.aiItems(includePrivate: true, limit: 5, aiKinds: [.voice]) {
                for item in voice {
                    guard var source = read(item.path, .voice) else { continue }
                    let gist = lead(of: source.text.replacingOccurrences(of: "\n- ", with: "\n"), title: source.title)
                    source.why = gist.isEmpty ? "the note on your own voice" : String(gist.prefix(90))
                    keep(source)
                }
            }

            // The skills its tags, its folder and its links bring.
            if let entries = try? await reader.skills(includePrivate: false) {
                let byName = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                for match in SkillMatcher.match(facts, among: entries.compactMap(\.rule)).matches {
                    guard let entry = byName[match.name], var source = read(entry.path, .skill, title: match.name) else { continue }
                    if source.blocked == nil {
                        guard let file = SkillFile(parsing: source.about) else { continue }
                        source.text = file.textForWriter()
                    }
                    source.why = switch match.reasons.first {
                    case .tag(let tag): "because this page is tagged #\(tag)"
                    case .folder(let folder): "because this page is in \(folder)"
                    case .link, nil: "because this page links to it"
                    }
                    keep(source)
                }
            }

            // Pages with one of the tags to learn from, the likeliest first.
            let learn = learnFrom.map(PartsPlanner.tag).filter { !$0.isEmpty }
            if !learn.isEmpty {
                let tests: [NoteRowFilter] = learn.flatMap { tag -> [NoteRowFilter] in
                    [.test(key: "", op: .hasTag, value: tag), .test(key: "type", op: .equals, value: tag)]
                }
                let query = NoteRowQuery(
                    filter: .any(tests), columns: ["type", "tag"], sort: [NoteRowSort(key: "file.mtime", descending: true)],
                    limit: NoteRowQuery.mostPerPage, scanLimit: NoteRowQuery.mostScanned)
                let rows = ((try? await reader.rows(query, includePrivate: true))?.rows ?? []).filter { $0.path != page.id && !asides.contains($0.path) }
                let tags = Set(page.tags.map(PartsPlanner.tag)), type = page.type.map(PartsPlanner.tag)
                func nearness(_ row: NoteRow) -> Int {
                    let own: Set<String> = Set((row.values["tag"] ?? []).map(PartsPlanner.tag))
                    let isSameType = type != nil && row.values["type"]?.first.map(PartsPlanner.tag) == type
                    return own.intersection(tags).count + (isSameType ? 3 : 0)
                }
                // The newest first among those as near.
                var byNearness: [Int: [NoteRow]] = [:]
                for row in rows { byNearness[nearness(row), default: []].append(row) }
                var near: [NoteRow] = []
                for step in byNearness.keys.sorted(by: >) { near += byNearness[step] ?? [] }
                for row in near.prefix(mostPages) where !added.contains(row.path) {
                    if let source = read(row.path, .page) { keep(source) }
                }
            }

            // Facts: the notes it links to and the tables on it.
            for path in await targets(of: facts.links, from: places.path, reader).prefix(mostLinks) where !asides.contains(path) {
                guard var source = read(path, .fact) else { continue }
                source.why = "linked from this page"
                keep(source)
            }
            for (table, marks) in await tables(in: page.text, places, reader, gate) {
                found.marks.merge(marks) { _, new in new }
                keep(table)
            }
            if !isWhole {
                // Some notes were not looked through for the names of clients,
                // so only what says it is for this page's client may go.
                let known = ClientNames(names + page.clients), own = Set(page.clients.map(known.id))
                for at in found.sources.indices where found.sources[at].kind != .skill && found.sources[at].kind != .voice && !found.sources[at].isAdded {
                    if own.isEmpty || Set(found.sources[at].clients.map(known.id)).isDisjoint(with: own) {
                        found.sources[at].blocked = found.sources[at].blocked ?? "the vault is too large to check whose it is"
                    }
                }
            }
        }
        // Without the index nobody knows whose they are.
        for path in added where path != page.id && found.sawIndex {
            guard var source = read(path, .page) else { continue }
            source.isAdded = true
            keep(source)
        }
        return found
    }

    /// The page as the chooser takes it.
    static func page(_ text: String, _ places: WriterPlaces) -> PartsPage {
        let document = MarkdownDocument(parsing: text)
        var page = PartsPage(id: places.path, title: document.title, text: document.body)
        page.tags = IndexReader.facts(path: places.path, text: text).tags
        page.type = value("type", document).first
        page.clients = clients(document, path: places.path, places.vault)
        return page
    }

    static func facts(_ text: String) -> NoteSkillFacts { IndexReader.facts(path: "", text: text) }

    /// Reads what is going once more, right before a request leaves: a note
    /// made private or changed since is not sent, nor one that is another
    /// client's now. That can be said by its project and not by itself. False
    /// asks for a new choice. Without `sameWords` one may have been written on
    /// since, for an answer that was asked for before.
    static func mayStillGo(_ ids: Set<String>, _ found: WriterFound, in vault: BaseVault, sameWords: Bool = true) -> Bool {
        guard !ids.isEmpty else { return true }
        guard let gate = Gate(vault) else { return false }
        let owners = found.owners()
        return ids.allSatisfy { id in
            guard let data = gate.data(id), !sameWords || hash(data) == found.marks[id]?.hash, gate.refusal(vault.url(forRelativePath: id), data) == nil,
                  let text = WriterSources.text(data) else { return false }
            // A table is nobody's by itself: its rows are asked.
            return isTable(id) || clients(MarkdownDocument(parsing: text), path: id, vault) == owners[id]
        }
    }

    private static func isTable(_ path: String) -> Bool { path.lowercased().hasSuffix(".base") }

    // MARK: - One file

    /// The app's one rule for what an AI may read, on one file at a time.
    struct Gate {
        private let vault: BaseVault
        private let hidden: HiddenFromAIs
        private let rule: CompanionRule

        /// Nil when the person's own list can't be read: then nothing goes.
        init?(_ vault: BaseVault) {
            guard let hidden = try? vault.hiddenFromAIs() else { return nil }
            (self.vault, self.hidden, rule) = (vault, hidden, CompanionRule(vault: vault))
        }

        func data(_ path: String) -> Data? {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0 == ".." || $0.hasPrefix(".") }) else { return nil }
            let url = vault.url(forRelativePath: path)
            // Not through a link out of the vault, and not a huge file.
            guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(vault.root.resolvingSymlinksInPath().standardizedFileURL.path + "/"),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                  (values.fileSize ?? .max) <= WriterSources.mostBytes else { return nil }
            return try? Data(contentsOf: url)
        }

        /// Why no AI may have it, in words after "because". Nil when it may.
        func refusal(_ url: URL, _ data: Data) -> String? {
            guard let text = WriterSources.text(data) else { return "it can't be read" }
            if hidden.hides(url, data) || hidden.hides(text: text) {
                let tags = MarkdownDocument(parsing: text).tags.map { $0.lowercased() }
                return tags.contains("private") ? "it’s tagged #private" : "no AI may see it"
            }
            if !PackManifest.mayOpen(text, ai: nil) { return "it’s marked Client data" }
            switch rule.verdict(for: url, bytes: data) {
            case .whole: return Companion.isCompanion(text) ? "it’s a note about another file" : nil
            case .hidden: return "no AI may see it"
            case .parts, .unclear: return "parts of it are left out for AIs"
            }
        }

        /// Nil when there is no such file, or it is no page of the person's.
        func source(_ path: String, _ kind: PartsSource.Kind, title: String? = nil) -> (PartsSource, WriterMark?)? {
            guard let data = data(path) else { return nil }
            let url = vault.url(forRelativePath: path), name = NoteTableSource.linkName(path)
            let saved = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let why = refusal(url, data) {
                var source = PartsSource(id: path, kind: kind, title: title ?? name, text: "")
                source.blocked = why
                // To know whether it would have gone. The words stay here.
                let document = MarkdownDocument(parsing: WriterSources.text(data) ?? "")
                (source.tags, source.type) = (document.tags, WriterSources.value("type", document).first)
                source.modified = WriterSources.day(document) ?? saved
                return (source, nil)
            }
            guard let raw = WriterSources.text(data) else { return nil }
            let document = MarkdownDocument(parsing: raw), type = WriterSources.value("type", document).first
            if kind == .page || kind == .fact, let type, WriterSources.ownTypes.contains(type.lowercased()) { return nil }
            // Passwords go before anything is cut, so that half of one never goes.
            var source = PartsSource(
                id: path, kind: kind, title: title ?? name,
                text: BlackOut.cover(document.body).text.trimmingCharacters(in: .whitespacesAndNewlines), about: raw)
            source.tags = IndexReader.facts(path: path, text: raw).tags
            source.type = type
            source.modified = WriterSources.day(document) ?? saved
            source.clients = WriterSources.clients(document, path: path, vault)
            source.madeBy = WriterSources.value("opened_by", document).first
            return (source, WriterMark(of: url, data: data))
        }
    }

    /// A file's text without a byte order mark. Nil when it isn't UTF-8.
    static func text(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// All values of a property, whatever its letter case.
    private static func value(_ name: String, _ document: MarkdownDocument) -> [String] {
        guard let key = document.existingKey(matching: [name]) else { return [] }
        let list = document.list(for: key)
        return (list.isEmpty ? [document.value(for: key)].compactMap(\.self) : list)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }.filter { !$0.isEmpty }
    }

    /// The day a note says it is from. Its file's date is a new one after a
    /// copy or a sync. Not a day to come: that is when something is due.
    static func day(_ document: MarkdownDocument, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        for key in ["date", "created"] {
            guard let words = value(key, document).first?.prefix(10) else { continue }
            let parts = words.split(separator: "-").map { Int($0) }
            guard words.count == 10, parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2], (1...12).contains(month), (1...31).contains(day),
                  let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else { continue }
            if date.timeIntervalSince(now) < 86_400 { return date }
        }
        return nil
    }

    // MARK: - Clients

    /// Who a note says it is for: a property, a `client/…` tag, its folder, or
    /// the live note of the project it is in.
    private static func clients(_ document: MarkdownDocument, path: String, _ vault: BaseVault) -> [String] {
        var out = clientKeys.flatMap { value($0, document) } + document.tags.compactMap(clientTag)
        let parts = path.split(separator: "/").map(String.init)
        if let at = parts.firstIndex(where: { ["clients", "customers"].contains($0.lowercased()) }), at + 1 < parts.count, !notClients.contains(ClientNames.plain(parts[at + 1]).lowercased()) { out.append(ClientNames.plain(parts[at + 1])) }
        if out.isEmpty, parts.count > 2, parts[0] == "Projects", parts.last != "context.md",
           let data = try? Data(contentsOf: vault.url(forRelativePath: "Projects/\(parts[1])/context.md")), data.count <= mostBytes,
           let text = WriterSources.text(data) {
            let project = MarkdownDocument(parsing: text)
            out = clientKeys.flatMap { value($0, project) } + project.tags.compactMap(clientTag)
        }
        return out.map(ClientNames.plain).filter { !$0.isEmpty }
    }

    /// Files in a folder of clients that are about all of them.
    private static let notClients: Set<String> = ["readme", "index", "clients", "customers", "overview", "template", "templates", "archive", "context"]

    private static func clientTag(_ tag: String) -> String? {
        let parts = tag.split(separator: "/")
        guard parts.count > 1, ["client", "clients", "customer"].contains(parts[0].lowercased()) else { return nil }
        // "client/larkspur-logistics": as a name.
        return parts[1].replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
    }

    /// The names of all clients, and false when some notes could not be looked
    /// at. No names without an index.
    static func names(of reader: IndexReader, _ vault: BaseVault, scan: Int = NoteRowQuery.mostScanned) async -> ([String]?, Bool) {
        var tests: [NoteRowFilter] = []
        for key in clientKeys { tests.append(.test(key: key, op: .isNotEmpty, value: "")) }
        for tag in ["client", "clients", "customer"] { tests.append(.test(key: "", op: .hasTag, value: tag)) }
        let filter = NoteRowFilter.any(tests)
        var found = Set<String>(), isWhole = true
        func look(_ folder: String?) async -> Bool? {
            let query = NoteRowQuery(folder: folder, filter: filter, columns: clientKeys + ["tag"], scanLimit: scan)
            guard let page = try? await reader.rows(query, includePrivate: true, inOnePage: true) else { return nil }
            for row in page.rows {
                for key in clientKeys { found.formUnion((row.values[key] ?? []).map(ClientNames.plain)) }
                found.formUnion((row.values["tag"] ?? []).compactMap(clientTag))
            }
            return !page.isTruncated
        }
        let top = ((try? FileManager.default.contentsOfDirectory(at: vault.root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        guard let isAll = await look(nil) else { return (nil, false) }
        if !isAll {
            // Too many notes for one look: folder by folder.
            for folder in top where folder.lastPathComponent != "Clipboard" { isWhole = await look(folder.lastPathComponent) == true && isWhole }
            // And the notes in no folder, which can't be asked for alone.
            let (loose, isRead) = looseNames(in: vault)
            found.formUnion(loose)
            isWhole = isWhole && isRead
        }
        for folder in top where ["clients", "customers"].contains(folder.lastPathComponent.lowercased()) {
            let each = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            // `Clients/Larkspur/` and `Clients/Larkspur.md` both name one.
            found.formUnion(each.map { ClientNames.plain($0.lastPathComponent) }.filter { !notClients.contains($0.lowercased()) })
        }
        return (found.filter { !$0.isEmpty }.sorted(), isWhole)
    }

    /// The clients named by the notes at the top of the vault, read from the
    /// files. False when one could not be read or there are too many.
    static func looseNames(in vault: BaseVault, most: Int = 3_000) -> (names: Set<String>, isWhole: Bool) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let all = try? FileManager.default.contentsOfDirectory(at: vault.root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return ([], false) }
        let notes = all.filter { $0.pathExtension.lowercased() == "md" }
        var names = Set<String>(), isWhole = notes.count <= most
        for url in notes.prefix(most) {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, (values.fileSize ?? .max) <= mostBytes,
                  let text = (try? Data(contentsOf: url)).flatMap(WriterSources.text) else { isWhole = false; continue }
            names.formUnion(clients(MarkdownDocument(parsing: text), path: url.lastPathComponent, vault))
            // A tag in the text too, not only one in the front matter.
            if text.contains("#") { names.formUnion(facts(text).tags.compactMap(clientTag)) }
        }
        return (names, isWhole)
    }

    // MARK: - Facts

    /// The files behind the links of a page, in the page's order.
    static func targets(of links: [String], from path: String, _ reader: IndexReader) async -> [String] {
        let wanted = links.filter { !$0.lowercased().hasSuffix(".base") }.prefix(60).map { $0.lowercased().hasSuffix(".md") ? String($0.dropLast(3)) : $0 }
        guard !wanted.isEmpty else { return [] }
        let names = Set(wanted.map { ($0 as NSString).lastPathComponent })
        let query = NoteRowQuery(
            filter: .any(names.sorted().map { .test(key: "file.name", op: .equals, value: $0) }), columns: ["file.name"], limit: 500, scanLimit: NoteRowQuery.mostScanned)
        let rows = (try? await reader.rows(query, includePrivate: true))?.rows ?? []
        var out: [String] = []
        for link in wanted {
            let low = link.lowercased()
            // By its whole path, else the nearest to the top under that name.
            var hit = rows.first { ($0.path as NSString).deletingPathExtension.lowercased() == low }
            if hit == nil, !link.contains("/") {
                func depth(_ row: NoteRow) -> Int { row.path.split(separator: "/").count }
                hit = rows.filter { $0.name.lowercased() == low }.min { a, b in
                    let (x, y) = (depth(a), depth(b))
                    return x == y ? a.path < b.path : x < y
                }
            }
            if let hit, hit.path != path, !out.contains(hit.path) { out.append(hit.path) }
        }
        return out
    }

    /// The tables on the page, each with its rows, and each row read and
    /// checked like any other note.
    private static func tables(in body: String, _ places: WriterPlaces, _ reader: IndexReader, _ gate: Gate) async -> [(PartsSource, [String: WriterMark])] {
        var out: [(PartsSource, [String: WriterMark])] = []
        for line in body.components(separatedBy: "\n") where out.count < 3 {
            guard case .file(let target, let view)? = PageParts.embed(line),
                  let base = NoteTableSource.find(target, from: places.path, in: places.vault.root) else { continue }
            var table = PartsSource(id: base.path, kind: .fact, title: NoteTableSource.name(base.path), text: "")
            let url = places.vault.url(forRelativePath: base.path)
            // The names of its columns are its own words, wherever its rows are.
            let data = gate.data(base.path)
            table.blocked = data.map { gate.refusal(url, $0) } ?? "it can't be read"
            guard table.blocked == nil, let data, let text = WriterSources.text(data), let own = WriterMark(of: url, data: data) else {
                table.blocked = table.blocked ?? "it can't be read"
                out.append((table, [:]))
                continue
            }
            let file = BaseFile(parsing: text)
            let index = view.flatMap { name in file.views.firstIndex { $0.name == name } } ?? 0
            guard let page = try? await reader.rows(NoteRowQuery(base: file, view: index, limit: mostRows), includePrivate: true) else { continue }
            let columns = (file.views.indices.contains(index) ? file.views[index].order : []).filter { !$0.hasPrefix("file.") }
            var marks = [base.path: own]
            table.rows = page.rows.compactMap { row in
                guard let (source, mark) = gate.source(row.path, .fact, title: row.name) else { return nil }
                guard source.blocked == nil, let mark else { return source }
                marks[row.path] = mark
                var one = source
                let document = MarkdownDocument(parsing: source.about)
                let cells = columns.compactMap { column -> String? in
                    let name = column.hasPrefix("note.") ? String(column.dropFirst(5)) : column
                    let shown = file.displayNames[column] ?? file.displayNames[name] ?? file.displayNames["note." + name] ?? name
                    let words = value(name, document).map { covered($0, as: [name, shown]) }.joined(separator: ", ")
                    return words.isEmpty ? nil : "\(shown): \(words)"
                }
                // Its first words too: a finding is more than its properties.
                let lead = lead(of: source.text, title: row.name)
                var words = ["- " + row.name] + cells
                if !lead.isEmpty { words.append(lead) }
                one.text = BlackOut.cover(words.joined(separator: "; ")).text
                let all = source.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !all.isEmpty { one.whole = BlackOut.cover((["- " + row.name] + cells + [all]).joined(separator: "; ")).text }
                return one
            }
            out.append((table, marks))
        }
        return out
    }

    /// A cell without the password it holds. The property's own name says that
    /// it is one, and the table may show another name.
    private static func covered(_ value: String, as labels: [String]) -> String {
        for label in labels {
            if let covered = BlackOut.cover(value: value, label: label) { return covered.text }
            // What is only partly one, as it is covered in the note itself.
            let line = BlackOut.cover("\(label): \(value)")
            if !line.spots.isEmpty { return line.text.hasPrefix(label + ": ") ? String(line.text.dropFirst(label.count + 2)) : BlackOut.mark }
        }
        return value
    }

    /// The first line of running text, or some of it.
    private static func lead(of text: String, title: String) -> String {
        let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { line in !line.isEmpty && line != title && !"#|>-*`!<".contains(line.first ?? "#") } ?? ""
        guard line.count > 240 else { return line }
        let cut = line.prefix(240)
        return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)])
    }
}
