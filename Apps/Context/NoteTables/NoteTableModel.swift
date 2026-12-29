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
    var look: Look = .table {
        didSet {
            guard look != oldValue else { return }
            Self.looks[memory] = look
            // A board needs every card to have all its columns and counts.
            if look == .board, !isSettingUp, let total, total > rows.count { load() }
            changed()
        }
    }
    /// A sort chosen on a header. Nil is the order of the view.
    private(set) var sort: NoteRowSort?
    /// The row under the pointer.
    var pointed: String?
    /// What AIs would change in these cells.
    var held: [Cell: HeldCell] = [:]
    /// Those of them that do more than the table shows, so they are not kept here.
    var heldPartly: Set<HeldKey> = []
    private(set) var editing: Cell?
    /// What is typed in that cell so far, and what it said before.
    var draft = ""
    @ObservationIgnored private var opened = ""
    var isAdding = false {
        didSet {
            if isAdding != oldValue { newName = "" }
            if isAdding { data?.observeDraft(in: self) }
        }
    }
    /// The name typed for a new row so far.
    var newName = ""

    /// The height it needs may be another one now.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Something was done that ⌘Z takes back. `again` is for ⇧⌘Z: it does it
    /// once more, in the table that shows the same notes then.
    @ObservationIgnored var onStep: ((_ name: String, _ again: (@MainActor (NoteTableModel) -> Void)?, _ takeBack: @escaping @MainActor () throws -> Void) -> Void)?
    @ObservationIgnored var open: ((String) -> Void)?
    /// Keeps or undoes what an AI would change.
    @ObservationIgnored var decide: ((_ key: HeldKey, _ keep: Bool) -> Void)?
    /// Shows where in its photo a row was read (`Drop/`). False when it can't.
    @ObservationIgnored var showSource: ((NoteRow, PhotoSource) -> Bool)?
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
    private var shownRows = NoteTableModel.firstRows
    @ObservationIgnored private var isSettingUp = false
    /// Rows made here, which are shown wherever they are in a long table.
    private var made: Set<String> = []
    /// Words set or left here, by column: a column of a board stays when its
    /// last card goes, so that the card can go back.
    private var known: [String: [String]] = [:]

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
    var expectedRows: Int { total == nil && problem == nil ? min(Self.counts[memory] ?? 3, Self.firstRows) : shown.count }

    /// The rows of the table: the first ones, and those made here.
    var shown: [NoteRow] { cut(rows) }
    func cut(_ rows: [NoteRow]) -> [NoteRow] {
        rows.count <= shownRows ? rows : rows.prefix(shownRows) + rows.dropFirst(shownRows).filter { made.contains($0.path) }
    }

    private struct PlacesKey: Equatable {
        var metrics: NoteTableMetrics
        var columns: [Column]
        var rows: [NoteRow]
        var shownRows: Int
        var made: Set<String>
        var held: [Cell: HeldCell]
    }

    @ObservationIgnored private var knownPlaces: (key: PlacesKey, places: NoteTablePlaces)?
    /// How often the words of the table were measured (for tests).
    @ObservationIgnored private(set) var measures = 0

    /// The key is made of the same arrays while nothing changed, and those are
    /// equal without a look at what is in them.
    func places(_ metrics: NoteTableMetrics) -> NoteTablePlaces {
        let key = PlacesKey(metrics: metrics, columns: columns, rows: rows, shownRows: shownRows, made: made, held: held)
        if let knownPlaces, knownPlaces.key == key { return knownPlaces.places }
        measures += 1
        let places = NoteTablePlaces(self, metrics)
        knownPlaces = (key, places)
        return places
    }

    // MARK: - Loading

    /// The same table, maybe written differently by now.
    func follow(_ next: PageParts.Source, in note: String, data: NoteTableSource?) {
        let isSame = next == source && note == self.note && data === self.data
        guard !isSame else { return }
        let isTyped = next != source && note == self.note
        (source, self.note, self.data) = (next, note, data)
        if !isTyped { (waiting, waitingRows, total, rows, made, known, held, editing, isAdding) = ([:], [], nil, [], [], [:], [:], nil, false) }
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

        let first: Look = ["board", "kanban"].contains(base.views[index].type.lowercased()) ? .board : .table, wantedLook = Self.looks[memory] ?? first
        // What a board groups by has to be asked for, also when it is no column.
        var asked = NoteRowQuery(base: base, view: index, limit: wantedLook == .board ? NoteRowQuery.mostPerPage : shownRows)
        let columns = Self.columns(asked.columns, base)
        if let group = base.views[index].groupBy, !asked.columns.contains(where: { Self.plain($0) == Self.plain(group) }) { asked.columns.append(group) }
        // Which cells are a guess, and where a row was read.
        for key in [PhotoSource.guessedKey, PhotoSource.key] where !asked.columns.contains(key) { asked.columns.append(key) }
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
        // The index still counts the rows that were just taken back.
        let count = page.total - gone.count
        total = max(rows.count, viewLimit.map { $0 > 0 ? min($0, count) : count } ?? count)
        Self.counts[memory] = shown.count
        isSettingUp = true
        // Not remembered: this is what the file says, or what was chosen before.
        let kept = Self.looks[memory]
        if look != wantedLook { look = wantedLook }
        if look == .board, group == nil { look = .table }
        Self.looks[memory] = kept
        isSettingUp = false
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
        // A new row waits here as it was made, so what was done in it since
        // has to go on it as well.
        var rows = found.filter { gone[$0.path] == nil } + waitingRows.map(\.row)
        let changed = Dictionary(grouping: waiting, by: \.key.path)
        for index in rows.indices {
            for (cell, change) in changed[rows[index].path] ?? [] { rows[index].values[cell.column] = change.values }
        }
        return rows
    }

    /// The index hasn't read that new note yet.
    func isWaitingForIndex(_ path: String) -> Bool { waitingRows.contains { $0.row.path == path } }

    /// More of a long table.
    var hidden: Int {
        let count = look == .board ? stacks.reduce(0) { $0 + cut($1.rows).count } : shown.count
        return max(0, min(total ?? 0, NoteRowQuery.mostPerPage) - count)
    }

    /// There are more notes than a board can take, so its counts are too low.
    var isCutShort: Bool { look == .board && (total ?? 0) > rows.count && rows.count >= NoteRowQuery.mostPerPage }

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

    func text(_ row: NoteRow, _ column: Column) -> String { text(row.values[column.key] ?? [], column) }

    func text(_ values: [String], _ column: Column) -> String {
        // The first line of a longer text says only that one follows.
        if values.count == 1, [">", "|", ">-", "|-", ">+", "|+"].contains(values[0]) { return "…" }
        if column.key.lowercased() == "file.mtime", let value = values.first { return CellText.shown(String(value.prefix(10))) }
        return values.map { value in
            switch value.lowercased() {
            case "true": "Yes"
            case "false": "No"
            default: column.isTags ? "#" + value : CellText.shown(value)
            }
        }.joined(separator: column.isTags ? " " : ", ")
    }

    /// The changes of AIs to a row, each once.
    func held(in row: String) -> [HeldCell] { heldCells(in: row).map(\.change) }

    /// The same with the first cell of each.
    func heldCells(in row: String) -> [(cell: Cell, change: HeldCell)] {
        guard !held.isEmpty else { return [] }
        var seen = Set<HeldKey>()
        return columns.compactMap { column in
            let cell = Cell(path: row, column: column.key)
            return held[cell].map { (cell, $0) }
        }.filter { seen.insert($0.1.key).inserted }
    }

    /// Which cells of the rows on the page these are.
    func cells(for changes: [HeldCell]) -> [Cell: HeldCell] {
        guard look == .table, !changes.isEmpty else { return [:] }
        let paths = Set(shown.map(\.path))
        var found: [Cell: HeldCell] = [:]
        for change in changes where paths.contains(change.path) {
            for column in columns where !column.isFile && (Self.plain(column.key) == change.property || column.isTags && ["tag", "tags"].contains(change.property)) {
                found[Cell(path: change.path, column: column.key)] = change
            }
        }
        return found
    }

    /// The file has it. The index reads that a moment later, and until then the
    /// cell would show the old word.
    func kept(_ cell: Cell, _ values: [String]) {
        guard let index = rows.firstIndex(where: { $0.path == cell.path }) else { return }
        waiting[cell] = (values, data?.written(cell.path) ?? Date())
        rows[index].values[cell.column] = values
        held[cell] = nil
    }

    /// ⌘Z after that: the cell says what it did before.
    func tookBack(_ values: [Cell: [String]]) {
        for (cell, old) in values {
            waiting[cell] = (old, Date())
            if let index = rows.firstIndex(where: { $0.path == cell.path }) { rows[index].values[cell.column] = old }
        }
        notice = nil
        changed()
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
        return Self.ordered(seen + (known[column.key] ?? []).filter { !seen.contains($0) })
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

    /// The value was guessed from a photo, and the person has neither kept nor
    /// changed it, here or in the note itself.
    func isGuess(_ row: NoteRow, _ column: Column) -> Bool {
        guard let guessed = row.values[PhotoSource.guessedKey], let now = row.values[column.key], now.count == 1 else { return false }
        return guessed.compactMap(PhotoSource.guess).contains { Self.plain($0.key) == Self.plain(column.key) && $0.value == now[0] }
    }

    /// The text of a cell as it is drawn: a guess says that it is one.
    func shownText(_ row: NoteRow, _ column: Column) -> String {
        let text = text(row, column)
        return !text.isEmpty && isGuess(row, column) ? text + "?" : text
    }

    /// A click on a row: the spot in the photo it was read in, or its note.
    func press(_ row: NoteRow) {
        if let source = photo(of: row), showSource?(row, source) == true { return }
        open?(row.path)
    }

    func photo(of row: NoteRow) -> PhotoSource? { row.values[PhotoSource.key]?.first.flatMap(PhotoSource.init) }

    func hasGuess(_ row: NoteRow) -> Bool { columns.contains { isGuess(row, $0) } }

    /// Every guess of that row is right.
    func keepGuesses(of path: String) {
        notice = nil
        guard let data, let index = rows.firstIndex(where: { $0.path == path }) else { return }
        do {
            guard let change = try data.keepGuesses(of: path) else { return }
            settle(change, in: index)
            changed()
            onStep?("Keep Guesses", nil) { [weak self] in
                try change.takeBack()
                self?.unsettle(change)
                self?.changed()
            }
        } catch { notice = Self.sentence(error) }
    }

    private func settle(_ change: NoteTableSource.Change, in index: Int) {
        guard let guessed = change.guessed else { return }
        waiting[Cell(path: change.path, column: PhotoSource.guessedKey)] = (guessed.after, change.written)
        rows[index].values[PhotoSource.guessedKey] = guessed.after
    }

    private func unsettle(_ change: NoteTableSource.Change) {
        guard let guessed = change.guessed else { return }
        waiting[Cell(path: change.path, column: PhotoSource.guessedKey)] = (guessed.before, Date())
        if let index = rows.firstIndex(where: { $0.path == change.path }) { rows[index].values[PhotoSource.guessedKey] = guessed.before }
    }

    /// Opens a cell for typing, with what the file says in it.
    func edit(_ cell: Cell) {
        // One that is still open is kept first, and stays when it can't be.
        if let editing, editing != cell, !finish(editing) { return }
        notice = nil
        guard let data else { return }
        do {
            opened = try data.text(cell.column, of: cell.path)
            draft = opened
            data.observeDraft(in: self)
            editing = cell
        } catch { notice = Self.sentence(error, column: columns.first { $0.key == cell.column }?.title ?? "") }
    }

    /// Typing in the cell is over. Without a change nothing is written. False
    /// when it couldn't be kept: then the cell stays open with what was typed.
    @discardableResult
    func finish(_ cell: Cell) -> Bool {
        guard editing == cell else { return true }
        if draft != opened, !set(draft, cell) { return false }
        editing = nil
        return true
    }

    func cancel() { editing = nil }

    @discardableResult
    func set(_ text: String, _ cell: Cell) -> Bool {
        notice = nil
        guard let data, let index = rows.firstIndex(where: { $0.path == cell.path }), let column = columns.first(where: { $0.key == cell.column }) ?? groupColumn(cell.column), !column.isFile else { return true }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined(separator: " ")
        do {
            guard let change = try data.set(cell.column, of: cell.path, to: text) else { return true }
            let before = rows[index].values[cell.column] ?? []
            // The tags in the text of the note stay.
            let values = change.after + (column.isTags ? before.filter { !change.before.contains($0) && !change.after.contains($0) } : [])
            waiting[cell] = (values, change.written)
            rows[index].values[cell.column] = values
            settle(change, in: index)
            if !column.isTags { known[cell.column, default: []] += (before + values).filter { !$0.isEmpty && known[cell.column]?.contains($0) != true } }
            changed()
            onStep?("Change \(column.title)", nil) { [weak self] in
                try change.takeBack()
                self?.unsettle(change)
                self?.undid(cell, before, instead: values)
            }
            return true
        } catch {
            notice = Self.sentence(error, column: column.title)
            return false
        }
    }

    private func undid(_ cell: Cell, _ values: [String], instead: [String]) {
        waiting[cell] = (values, Date())
        if let index = rows.firstIndex(where: { $0.path == cell.path }) { rows[index].values[cell.column] = values }
        // A word that was a slip is no column of the board.
        known[cell.column]?.removeAll { instead.contains($0) && instead != values }
        changed()
    }

    static func sentence(_ error: Error, column: String = "") -> String {
        switch error {
        case NoteTableSource.CellError.holdsMore: "“\(column)” holds more there than a cell can show. Change it in the note."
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
        order += (known[group.key] ?? []).filter { all[$0] == nil }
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

    /// The columns a value can be found for, each with the words it goes by.
    /// Only words from notes that an AI may read. What the view asks of a row
    /// is known without asking. A column that goes by a password is left out:
    /// in a list of words only the first stands behind its label, where the
    /// black-out of the whole text would find it.
    func columnsForAI() async -> [(column: Column, words: [String])] {
        guard let data else { return [] }
        let known = Set(plan.properties.map { Self.plain($0.key) })
        let open = columns.filter { !$0.isFile && !$0.isTags && !known.contains(Self.plain($0.key)) }
        let seen = await data.wordsForAI(query)
        return open.compactMap { column in
            var words = choices(column).filter { seen[column.key]?.contains($0) == true }
            // A rank not used yet is one all the same.
            if isRanked(column), !words.isEmpty {
                words += ["High", "Medium", "Low"].filter { rank in !words.contains { $0.lowercased() == rank.lowercased() } }
            }
            return words.contains { Self.isSecret($0, in: column) } ? nil : (column, words)
        }
    }

    private static func isSecret(_ word: String, in column: Column) -> Bool {
        !BlackOut.cover(word).spots.isEmpty || [plain(column.key), column.title].contains {
            BlackOut.cover(value: word, label: $0) != nil || !BlackOut.cover("\($0): \(word)").spots.isEmpty
        }
    }

    /// Where the rows of this table and what they are chosen by stand, to be
    /// asked about before a model is told anything of it.
    var places: [String] { [note, plan.folder] + [basePath].compactMap { $0 } }
    var isReady: Bool { data != nil && problem == nil && total != nil }

    func inVault(_ url: URL) -> String? { data?.inVault(url) }
    func keepsFromAI(photo: URL?) async -> Bool { await data?.keepsFromAI(places, photo: photo) ?? true }
    func find(_ source: PhotoSource, of row: NoteRow) async -> URL? { await data?.photo(source, of: row.path) }

    /// Rows read in a photo, as one step. False when they couldn't be made:
    /// then nothing was.
    @discardableResult
    func add(_ new: [DroppedRow], photo: DroppedPhoto, in folder: String? = nil) -> Bool {
        notice = nil
        guard let data else { return false }
        let folder = folder ?? plan.folder
        do {
            let (made, change) = try data.add(new, in: folder, photo: photo)
            for one in made.rows {
                // It may have been taken back a moment ago.
                gone[one.path] = nil
                let row = row(one.path, one.properties, written: change.written)
                waitingRows.append((row, change.written))
                self.made.insert(row.path)
                rows.append(row)
            }
            total = (total ?? 0) + made.rows.count
            let paths = Set(made.rows.map(\.path)), count = made.rows.count
            onStep?("Add \(count) \(count == 1 ? "Row" : "Rows")", { $0.add(new, photo: photo, in: folder) }) { [weak self] in
                try change.takeBack()
                self?.forget(paths)
            }
            changed()
            return true
        } catch {
            notice = Self.sentence(error)
            return false
        }
    }

    /// A new row as it is until the index has read its note.
    private func row(_ path: String, _ properties: [PropertyEntry], written: Date) -> NoteRow {
        var row = NoteRow(path: path, name: NoteTableSource.name(path), modified: written, values: [:])
        for column in query.columns {
            if Self.plain(column) == "file.name" { row.values[column] = [row.name] }
            guard let entry = properties.first(where: { Self.plain($0.key) == Self.plain(column) }) else { continue }
            switch entry.value {
            case .text(let text): row.values[column] = [text]
            case .list(let items): row.values[column] = items
            default: break
            }
        }
        return row
    }

    /// They were taken back.
    private func forget(_ paths: Set<String>) {
        waitingRows.removeAll { paths.contains($0.row.path) }
        for path in paths { gone[path] = Date() }
        let before = rows.count
        rows.removeAll { paths.contains($0.path) }
        total = max(0, (total ?? before) - (before - rows.count))
        changed()
    }

    /// False when it couldn't be made: then its name stays to be put right.
    @discardableResult
    func add(_ name: String) -> Bool {
        notice = nil
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data, !name.isEmpty else {
            isAdding = false
            return true
        }
        let plan = plan
        do {
            let change = try data.create(name, in: plan.folder, plan.properties)
            let row = row(change.path, plan.properties, written: change.written)
            isAdding = false
            waitingRows.append((row, change.written))
            made.insert(row.path)
            rows.append(row)
            total = (total ?? 0) + 1
            onStep?("New \(noun.prefix(1).uppercased() + noun.dropFirst())", nil) { [weak self] in
                try change.takeBack()
                self?.forget([change.path])
            }
            changed()
            return true
        } catch {
            notice = Self.sentence(error)
            return false
        }
    }
}
