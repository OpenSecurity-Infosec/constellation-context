import AppKit
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Observation

/// One table of notes on a page: which notes, what their cells say, and what
/// the person is doing to them.
@MainActor @Observable
final class NoteTableModel {
    struct Column: Equatable, Identifiable {
        /// As the view names it: `file.name`, `severity`, `note.status`.
        var key: String
        var title: String
        var id: String { key }
        /// Facts about the file. They open the note and can't be typed over.
        var isFile: Bool { key.lowercased().hasPrefix("file.") && key.lowercased() != "file.tags" }
        var isName: Bool { key.lowercased() == "file.name" }
        var isTags: Bool { ["tag", "tags", "file.tags", "note.tags"].contains(key.lowercased()) }
    }

    struct Cell: Hashable {
        var path: String
        var column: String
    }

    enum Look: String, CaseIterable { case table = "Table", board = "Board" }

    private(set) var source: PageParts.Source
    private(set) var title = ""
    private(set) var columns: [Column] = []
    private(set) var rows: [NoteRow] = []
    /// Rows the view has, shown or not. Nil until it is known.
    private(set) var total: Int?
    private(set) var isTruncated = false
    /// Why there are no rows to show, in one sentence.
    private(set) var problem: String?
    /// What came of the last thing done, when the table doesn't show it.
    var notice: String?
    private(set) var hasUnsupportedFilter = false
    /// Table or board. Kept while Context runs; the file is not changed by it.
    var look: Look = .table { didSet { if look != oldValue { Self.looks[memory] = look; changed() } } }
    /// A sort chosen on a header. Nil is the order of the view.
    private(set) var sort: NoteRowSort?
    /// The row under the pointer.
    var pointed: String?
    var editing: Cell?
    var isAdding = false

    /// The height it needs may be another one now.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Something was done that ⌘Z takes back.
    @ObservationIgnored var onStep: ((_ name: String, _ takeBack: @escaping @MainActor () throws -> Void) -> Void)?
    @ObservationIgnored var open: ((String) -> Void)?
    /// Typing in a cell is over, so the keyboard goes back to the note.
    @ObservationIgnored var onDone: (() -> Void)?

    @ObservationIgnored private var data: NoteTableSource?
    @ObservationIgnored private var note = ""
    @ObservationIgnored private var base: BaseFile?
    @ObservationIgnored private var basePath: String?
    @ObservationIgnored private var view = 0
    @ObservationIgnored private var query = NoteRowQuery()
    @ObservationIgnored private var viewLimit: Int?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var number = 0
    @ObservationIgnored private(set) var isLoading = false
    /// Cells the index hasn't read again yet, and new rows.
    @ObservationIgnored private var waiting: [Cell: (values: [String], since: Date)] = [:]
    @ObservationIgnored private var waitingRows: [(row: NoteRow, since: Date)] = []
    /// Rows taken back that the index may still have.
    @ObservationIgnored private var gone: [String: Date] = [:]
    @ObservationIgnored private var shownRows = NoteTableModel.firstRows

    static let firstRows = 50, moreRows = 200
    private static var looks: [String: Look] = [:]
    /// How many rows a table had when it was last shown, so that its room is
    /// right from the start and the text below doesn't move.
    private static var counts: [String: Int] = [:]
    private var memory: String {
        switch source {
        case .file(let target, let view): target + "#" + (view ?? "")
        case .written(let yaml): note + "\n" + yaml
        }
    }

    init(_ source: PageParts.Source) {
        self.source = source
        title = Self.title(source, nil)
    }

    /// The rows to make room for: until they are known, as many as last time.
    var expectedRows: Int { total == nil && problem == nil ? min(Self.counts[memory] ?? 3, Self.firstRows) : rows.count }

    // MARK: - Loading

    /// The same table, maybe written differently by now.
    func follow(_ next: PageParts.Source, in note: String, data: NoteTableSource?) {
        let isSame = next == source && note == self.note && data === self.data
        guard !isSame else { return }
        let isTyped = next != source && note == self.note
        (source, self.note, self.data) = (next, note, data)
        if !isTyped { (waiting, waitingRows, total, rows) = ([:], [], nil, []) }
        if let kept = Self.looks[memory], look != kept { look = kept }
        load(after: isTyped ? .milliseconds(300) : .zero)
    }

    /// Asks again. What is shown stays until the answer is there.
    func load(after pause: Duration = .zero) {
        loading?.cancel()
        number += 1
        let current = number, source = source, note = note, data = data
        isLoading = true
        loading = Task { [weak self] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled else { return }
            await self?.load(source, from: note, data, number: current)
        }
    }

    private func load(_ source: PageParts.Source, from note: String, _ data: NoteTableSource?, number current: Int) async {
        guard let data else { return failed("Tables of notes work in Context’s own notes only.", current) }
        var text = "", path: String?, wanted: String?
        switch source {
        case .file(let target, let view):
            guard let found = await data.base(target, from: note) else {
                return failed("There is no “\(target)” in your notes.", current)
            }
            (path, text, wanted) = (found.path, found.text, view)
        case .written(let yaml): text = yaml
        }
        let base = BaseFile(parsing: text)
        guard current == number else { return }
        guard !base.views.isEmpty else { return failed("This table has no view yet, so there is nothing to show.", current) }
        let index = wanted.flatMap { name in base.views.firstIndex { $0.name.compare(name, options: .caseInsensitive) == .orderedSame } } ?? (wanted == nil ? 0 : nil)
        guard let index else { return failed("“\(Self.name(source))” has no view called “\(wanted ?? "")”.", current) }

        // What a board groups by has to be asked for, also when it is no column.
        var asked = NoteRowQuery(base: base, view: index, limit: shownRows)
        let columns = Self.columns(asked.columns, base)
        if let group = base.views[index].groupBy, !asked.columns.contains(where: { Self.plain($0) == Self.plain(group) }) { asked.columns.append(group) }
        if let sort { asked.sort = [sort] }
        let page: NoteRowsPage
        do { page = try await data.rows(asked) } catch is CancellationError { return } catch {
            return failed((error as? IndexError)?.message ?? "Context couldn’t read these notes.", current)
        }
        guard current == number, !Task.isCancelled else { return }
        (self.base, basePath, view, query, self.columns) = (base, path, index, asked, columns)
        viewLimit = base.views[index].limit
        title = Self.title(source, base.views[index].name)
        problem = nil
        isTruncated = page.isTruncated
        hasUnsupportedFilter = !page.unsupported.isEmpty
        rows = settled(page.rows)
        total = max(rows.count, viewLimit.map { $0 > 0 ? min($0, page.total) : page.total } ?? page.total)
        Self.counts[memory] = rows.count
        let first: Look = ["board", "kanban"].contains(base.views[index].type.lowercased()) ? .board : .table
        if look != Self.looks[memory] ?? first { look = Self.looks[memory] ?? first }
        if look == .board, group == nil { look = .table }
        isLoading = false
        changed()
    }

    private func failed(_ sentence: String, _ current: Int) {
        guard current == number else { return }
        (problem, rows, total, isLoading) = (sentence, [], 0, false)
        title = Self.title(source, nil)
        changed()
    }

    private func changed() { onChange?() }

    /// The rows as they are after what was done here: the index hears of a
    /// change a moment later, and until then a cell would jump back.
    private func settled(_ found: [NoteRow]) -> [NoteRow] {
        waiting = waiting.filter { cell, change in
            guard let row = found.first(where: { $0.path == cell.path }) else { return true }
            return row.modified < change.since.addingTimeInterval(-0.001) && row.values[cell.column] != change.values
        }
        waitingRows.removeAll { new in found.contains { $0.path == new.row.path } || new.since < Date().addingTimeInterval(-30) }
        gone = gone.filter { path, since in since > Date().addingTimeInterval(-30) && found.contains { $0.path == path } }
        var rows = found.filter { gone[$0.path] == nil }
        for index in rows.indices {
            for column in rows[index].values.keys {
                if let change = waiting[Cell(path: rows[index].path, column: column)] { rows[index].values[column] = change.values }
            }
        }
        return rows + waitingRows.map(\.row)
    }

    /// More of a long table.
    var hidden: Int { max(0, min((total ?? 0) - rows.count, NoteRowQuery.mostPerPage - rows.count)) }

    func showMore() {
        shownRows = min(shownRows < Self.moreRows ? Self.moreRows : shownRows + Self.moreRows, NoteRowQuery.mostPerPage)
        load()
    }

    /// Up, then down, then as the view has it. The file stays as it is.
    func sort(by column: Column) {
        switch sort {
        case let s? where s.key == column.key: sort = s.descending ? nil : NoteRowSort(key: column.key, descending: true)
        default: sort = NoteRowSort(key: column.key)
        }
        load()
    }

    // MARK: - Names

    static func plain(_ key: String) -> String {
        let key = key.lowercased()
        return key.hasPrefix("note.") ? String(key.dropFirst(5)) : key
    }

    private static func name(_ source: PageParts.Source) -> String {
        if case .file(let target, _) = source { NoteTableSource.name(target) } else { "Notes" }
    }

    private static func title(_ source: PageParts.Source, _ view: String?) -> String {
        switch source {
        case .file(_, let wanted?): return wanted
        case .file: return name(source)
        case .written: return view.flatMap { $0.isEmpty || $0.lowercased() == "table" ? nil : $0 } ?? "Notes"
        }
    }

    private static func columns(_ keys: [String], _ base: BaseFile) -> [Column] {
        keys.map { key in
            let given = base.displayNames[key] ?? base.displayNames["note." + key] ?? base.displayNames[plain(key)]
            return Column(key: key, title: given ?? title(of: plain(key)))
        }
    }

    private static func title(of key: String) -> String {
        let known = ["file.name": "Name", "file.path": "Path", "file.folder": "Folder", "file.ext": "Kind", "file.mtime": "Changed", "file.tags": "Tags"]
        if let known = known[key] { return known }
        let words = key.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// What one row is called: "Findings" has findings.
    var noun: String { Self.noun(title) }

    static func noun(_ title: String) -> String {
        guard title.lowercased().hasSuffix("s"), !title.lowercased().hasSuffix("ss"), title.count > 3, title != "Notes" else { return "note" }
        let words = title.split(separator: " ").map { $0.dropFirst().contains(where: \.isUppercase) ? String($0) : $0.lowercased() }
        var one = words.joined(separator: " ")
        if one.hasSuffix("ies") { return one.dropLast(3) + "y" }
        if ["ches", "shes", "sses", "xes"].contains(where: one.hasSuffix) { return String(one.dropLast(2)) }
        one.removeLast()
        return one
    }

    // MARK: - Cells

    func text(_ row: NoteRow, _ column: Column) -> String {
        let values = row.values[column.key] ?? []
        if column.key.lowercased() == "file.mtime", let value = values.first { return CellText.shown(String(value.prefix(10))) }
        return values.map { value in
            switch value.lowercased() {
            case "true": "Yes"
            case "false": "No"
            default: column.isTags ? "#" + value : CellText.shown(value)
            }
        }.joined(separator: column.isTags ? " " : ", ")
    }

    /// Every value of the column is a rank, so each gets its dot.
    func isRanked(_ column: Column) -> Bool {
        let values = rows.compactMap { $0.values[column.key]?.first }.filter { !$0.isEmpty }
        return !column.isFile && !values.isEmpty && values.allSatisfy { CellText.rank($0) != nil }
    }

    /// The few words a column goes by, to choose from. Empty for one whose
    /// cells are all their own: names, dates, numbers, sentences.
    func choices(_ column: Column) -> [String] {
        guard !column.isFile, !column.isTags else { return [] }
        var seen: [String] = [], count = 0
        for row in rows {
            let values = row.values[column.key] ?? []
            guard values.count <= 1 else { return [] }
            guard let value = values.first, !value.isEmpty else { continue }
            count += 1
            if CellText.isDate(value) || value.count > 40 { return [] }
            if ["true", "false"].contains(value.lowercased()) { return ["true", "false"] }
            if Double(value) != nil { return [] }
            if !seen.contains(value) { seen.append(value) }
        }
        guard seen.count <= 12, isRanked(column) || count > seen.count else { return [] }
        return Self.ordered(seen)
    }

    /// The worst first, what is done last, the rest as they come.
    private static func ordered(_ values: [String]) -> [String] {
        func weight(_ value: String) -> Int {
            switch CellText.rank(value) {
            case .high?: value.lowercased() == "critical" ? 0 : 1
            case .medium?: 2
            case .low?: 3
            case nil: CellText.isDone(value) ? 5 : 4
            }
        }
        return values.enumerated().sorted { (weight($0.element), $0.offset) < (weight($1.element), $1.offset) }.map(\.element)
    }

    func set(_ text: String, _ cell: Cell) {
        editing = nil
        notice = nil
        guard let data, let index = rows.firstIndex(where: { $0.path == cell.path }), let column = columns.first(where: { $0.key == cell.column }) ?? groupColumn(cell.column), !column.isFile else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined(separator: " ")
        do {
            guard let change = try data.set(cell.column, of: cell.path, to: text) else { return }
            let isList = (rows[index].values[cell.column] ?? []).count > 1 || column.isTags
            let values = isList
                ? text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.map { column.isTags && $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
                : (text.isEmpty ? [] : [text])
            let before = rows[index].values[cell.column]
            waiting[cell] = (values, change.written)
            rows[index].values[cell.column] = values
            changed()
            onStep?("Change \(column.title)") { [weak self] in
                try change.takeBack()
                self?.undid(cell, before ?? [])
            }
        } catch { notice = Self.sentence(error, column: column.title) }
    }

    private func undid(_ cell: Cell, _ values: [String]) {
        waiting[cell] = (values, Date())
        if let index = rows.firstIndex(where: { $0.path == cell.path }) { rows[index].values[cell.column] = values }
        changed()
    }

    static func sentence(_ error: Error, column: String = "") -> String {
        switch error {
        case PropertyError.badPlace: "Use a name without / \\ : # ^ [ ] or |, for a folder that is there."
        case PropertyError.badKey: "“\(column)” can’t be changed here."
        case PropertyError.badValue: "That is too long for a cell."
        case WorkspaceError.noSuchNote: "That note isn’t there anymore."
        case WorkspaceError.notWritable: "That note’s file can’t be changed. It may be locked."
        default: "That note was changed in the same place, so it was left as it is."
        }
    }

    // MARK: - A board

    /// What a board has a column for each value of: what the view groups by,
    /// or a status, or else the last column one can choose words in.
    var group: Column? {
        if let base, base.views.indices.contains(view), let key = base.views[view].groupBy { return groupColumn(key) }
        let able = columns.filter { !choices($0).isEmpty }
        return able.first { Self.plain($0.key) == "status" } ?? able.first { !isRanked($0) } ?? able.first
    }

    private func groupColumn(_ key: String) -> Column? {
        columns.first { Self.plain($0.key) == Self.plain(key) } ?? (query.columns.contains(key) ? Column(key: key, title: Self.title(of: Self.plain(key))) : nil)
    }

    struct Stack: Equatable, Identifiable {
        /// Empty for the notes that say nothing.
        var value: String
        var rows: [NoteRow]
        var id: String { value }
    }

    var stacks: [Stack] {
        guard let group else { return [] }
        var all: [String: [NoteRow]] = [:], order: [String] = []
        for row in rows {
            let value = row.values[group.key]?.first ?? ""
            if all[value] == nil { order.append(value) }
            all[value, default: []].append(row)
        }
        let named = Self.ordered(order.filter { !$0.isEmpty })
        return (named + (all[""] == nil ? [] : [""])).map { Stack(value: $0, rows: all[$0] ?? []) }
    }

    func move(_ path: String, to value: String) {
        guard let group else { return }
        set(value, Cell(path: path, column: group.key))
    }

    // MARK: - A new row

    /// What a new note needs to be a row of this view, and where it goes.
    struct Plan: Equatable {
        var folder: String
        var properties: [PropertyEntry]
    }

    var plan: Plan {
        var folder: String?, entries: [(key: String, values: [String], isList: Bool)] = []
        func add(_ key: String, _ value: String, list: Bool) {
            let name = key.lowercased().hasPrefix("note.") ? String(key.dropFirst(5)) : key
            if let at = entries.firstIndex(where: { $0.key.lowercased() == name.lowercased() }) {
                if list, !entries[at].values.contains(value) { entries[at].values.append(value) }
            } else { entries.append((name, [value], list)) }
        }
        func read(_ filter: NoteRowFilter) {
            switch filter {
            case .all(let parts): parts.forEach(read)
            case .any(let parts): parts.first.map(read)
            case .nor: break
            case .test(let key, let op, let value):
                switch op {
                case .inFolder: folder = folder ?? value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                case .hasTag: add("tags", value.hasPrefix("#") ? String(value.dropFirst()) : value, list: true)
                case .equals where !key.lowercased().hasPrefix("file."): add(key, value, list: ["tag", "tags"].contains(Self.plain(key)))
                case .contains where !key.lowercased().hasPrefix("file."): add(key, value, list: true)
                default: break
                }
            }
        }
        if let filter = query.filter { read(filter) }
        // Where the others are, or beside the view, or beside this note.
        if folder == nil {
            var counts: [String: Int] = [:]
            for row in rows { counts[(row.path as NSString).deletingLastPathComponent, default: 0] += 1 }
            folder = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ((basePath ?? note) as NSString).deletingLastPathComponent
        }
        return Plan(folder: folder ?? "", properties: entries.map { entry in
            // The word `true` is a switch in a filter, and here it would be in quotes.
            PropertyEntry(key: entry.key, value: entry.isList ? .list(entry.values) : .text(entry.values[0]))
        })
    }

    func add(_ name: String) {
        isAdding = false
        notice = nil
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data, !name.isEmpty else { return changed() }
        let plan = plan
        do {
            let change = try data.create(name, in: plan.folder, plan.properties)
            var row = NoteRow(path: change.path, name: NoteTableSource.name(change.path), modified: change.written, values: [:])
            for column in query.columns {
                if Self.plain(column) == "file.name" { row.values[column] = [row.name] }
                guard let entry = plan.properties.first(where: { Self.plain($0.key) == Self.plain(column) }) else { continue }
                switch entry.value {
                case .text(let text): row.values[column] = [text]
                case .list(let items): row.values[column] = items
                default: break
                }
            }
            waitingRows.append((row, change.written))
            rows.append(row)
            total = (total ?? 0) + 1
            onStep?("New \(noun.prefix(1).uppercased() + noun.dropFirst())") { [weak self] in
                try change.takeBack()
                guard let self else { return }
                waitingRows.removeAll { $0.row.path == change.path }
                gone[change.path] = Date()
                if let at = rows.firstIndex(where: { $0.path == change.path }) {
                    rows.remove(at: at)
                    total = max(0, (total ?? 1) - 1)
                }
                changed()
            }
        } catch { notice = Self.sentence(error) }
        changed()
    }
}
