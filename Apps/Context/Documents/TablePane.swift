import AppKit
import ContextDocuments
import SwiftUI

/// Writes copied rows to a pasteboard. The pane copies through this, so
/// tests use a private pasteboard and never the general one.
public protocol TablePasteboard: Sendable {
    func setString(_ string: String)
}

public struct SystemTablePasteboard: TablePasteboard {
    public init() {}
    public func setString(_ string: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(string, forType: .string)
    }
}

public struct PrivateTablePasteboard: TablePasteboard {
    public let name: NSPasteboard.Name
    public init(name: String = "context-table-pane-\(UUID().uuidString)") {
        self.name = NSPasteboard.Name(name)
    }
    public func setString(_ string: String) {
        let board = NSPasteboard(name: name)
        board.clearContents()
        board.setString(string, forType: .string)
    }
    public var string: String? { NSPasteboard(name: name).string(forType: .string) }
}

/// The pane's model. It stays on the main actor and never touches the disk:
/// every call goes to the `TableFile`, which works on its own thread.
///
/// Rows come in pages of 200 as the grid asks for them. Counting comes after
/// the first page and gives way to it. Each new table, filter or sort is a new
/// generation: work for an older one is cancelled, and whatever still comes
/// back from it, rows, counts or errors, is dropped.
@MainActor
public final class TablePaneModel: ObservableObject {
    public typealias Opener = @Sendable () async throws -> any TableFile

    @Published public private(set) var tables: [TableInfo] = []
    @Published public private(set) var selectedTable: String?
    @Published public private(set) var columns: [ContextDocuments.TableColumn] = []
    /// All rows of each table counted so far.
    @Published public private(set) var totals: [String: TableCount] = [:]
    /// Rows matching the filter; nil while counting.
    @Published public private(set) var matching: TableCount?
    @Published public private(set) var errorMessage: String?
    /// A passing remark, such as that the file was read again.
    @Published public private(set) var notice: String?
    @Published public private(set) var rowsVersion = 0
    @Published public private(set) var sort: TableSort?
    @Published public private(set) var filter: TableFilter?

    public static let pageSize = 200
    /// Pages kept. Scrolling back further reads them again.
    static let mostPages = 50
    /// A file that keeps changing is read again this often in ten seconds,
    /// then left alone until the person asks.
    static let mostReloads = 3
    /// Reloads are counted over this long. Tests on a slow Mac need longer.
    var reloadWindow = Duration.seconds(10)

    private let open: Opener
    private let pasteboard: any TablePasteboard
    private var file: (any TableFile)?
    private var isClosed = false
    private var pages: [Int: [[TableCell]]] = [:]
    private var failedPages: [Int: String] = [:]
    private var loading: [Int: Task<Void, Never>] = [:]
    private var counting: Task<Void, Never>?
    private var generation = 0
    private var session = 0
    private var reloads: [ContinuousClock.Instant] = []
    /// The row after the last one, once a page came back short.
    private var knownEnd: Int?

    public init(pasteboard: any TablePasteboard = SystemTablePasteboard(), open: @escaping Opener) {
        self.open = open
        self.pasteboard = pasteboard
    }

    public convenience init(url: URL, pasteboard: any TablePasteboard = SystemTablePasteboard()) {
        self.init(pasteboard: pasteboard) { try await TableFiles.open(url) }
    }

    deinit {
        counting?.cancel()
        loading.values.forEach { $0.cancel() }
    }

    // MARK: - What the screen shows

    public var selectedInfo: TableInfo? { tables.first { $0.name == selectedTable } }
    public var isOpen: Bool { file != nil }
    /// True when "Try again" would do something.
    public var canRetry: Bool { errorMessage != nil && (file == nil || !failedPages.isEmpty || columns.isEmpty) }

    public var loadedRowCount: Int { pages.values.reduce(0) { $0 + $1.count } }

    private var currentCount: TableCount? {
        filter == nil ? selectedTable.flatMap { totals[$0] } : matching
    }

    /// Rows the grid makes room for: the exact number once it is known, and
    /// until then one page more than was seen.
    public var visibleRowCount: Int {
        if let knownEnd { return knownEnd }
        if case .exact(let count) = currentCount { return Int(clamping: count) }
        let seen = pages.map { $0.key + $0.value.count }.max() ?? 0
        guard seen > 0 else { return 0 }
        return failedPages.keys.contains { $0 >= seen } ? seen : seen + Self.pageSize
    }

    public var footerText: String {
        guard selectedTable != nil, !columns.isEmpty else { return "" }
        let total = selectedTable.flatMap { totals[$0] }
        guard filter != nil else { return total.map(\.words) ?? "Counting rows…" }
        switch (matching, total) {
        case (nil, _): return "Counting rows…"
        case (.exact(let count)?, .exact(let all)?): return "\(count.formatted()) of \(all.formatted()) rows"
        case (let count?, _): return "\(count.words) match"
        }
    }

    public func cell(row: Int, column: Int) -> TableCell? {
        let start = Self.pageStart(row)
        guard let page = pages[start], page.indices.contains(row - start), page[row - start].indices.contains(column) else { return nil }
        return page[row - start][column]
    }

    private static func pageStart(_ row: Int) -> Int { row / pageSize * pageSize }

    // MARK: - Opening and closing

    public func load() async {
        isClosed = false
        guard file == nil else { return }
        await reopen(selecting: nil)
    }

    /// Lets go of the file, and of its private copy. A file still being opened
    /// is closed as soon as it arrives.
    public func close() async {
        isClosed = true
        session += 1
        startOver()
        let old = file
        file = nil
        await old?.close()
    }

    private func reopen(selecting wanted: String?, sort: TableSort? = nil, filter: TableFilter? = nil) async {
        session += 1
        startOver()
        let token = session
        let old = file
        file = nil
        await old?.close()
        do {
            let opened = try await open()
            guard token == session, !isClosed else { return await opened.close() }
            let list = try await opened.tables()
            guard token == session, !isClosed else { return await opened.close() }
            file = opened
            tables = list
            totals = [:]
            errorMessage = nil
            guard let first = list.first(where: { $0.name == wanted }) ?? list.first(where: { $0.problem == nil }) ?? list.first else {
                errorMessage = "This file has no tables."
                return
            }
            let isSame = first.name == wanted
            await select(first.name, sort: isSame ? sort : nil, filter: isSame ? filter : nil)
        } catch {
            guard token == session, !isClosed else { return }
            errorMessage = Self.message(for: error)
        }
    }

    // MARK: - What the person does

    public func selectTable(_ name: String) async {
        await select(name, sort: nil, filter: nil)
    }

    private func select(_ name: String, sort: TableSort?, filter: TableFilter?) async {
        guard let info = tables.first(where: { $0.name == name }), !isClosed else { return }
        // Given up on, because it kept changing.
        guard let file else { return await reopen(selecting: name) }
        selectedTable = name
        self.sort = nil
        self.filter = nil
        columns = []
        startOver()
        if let problem = info.problem { return errorMessage = problem.message }
        let token = generation
        do {
            let shape = try await file.shape(of: name)
            guard token == generation else { return }
            columns = shape.columns
            if let sort, columns.contains(where: { $0.name == sort.column }) { self.sort = sort }
            if let filter, columns.contains(where: { $0.name == filter.column }) { self.filter = filter }
            if shape.columnCount > shape.columns.count {
                notice = "Showing the first \(shape.columns.count) of \(shape.columnCount.formatted()) columns."
            }
        } catch { return await failed(error, token: token, page: nil) }
        await firstPage()
    }

    public func applyFilter(_ filter: TableFilter?) async {
        self.filter = filter
        guard file != nil else { return await reopenGivenUp() }
        startOver()
        await firstPage()
    }

    public func applySort(_ sort: TableSort?) async {
        let count = matching
        self.sort = sort
        guard file != nil else { return await reopenGivenUp() }
        startOver()
        matching = count // sorting doesn't change it
        await firstPage()
    }

    private func reopenGivenUp() async {
        guard !isClosed, let selectedTable else { return }
        await reopen(selecting: selectedTable, sort: sort, filter: filter)
    }

    public func toggleSort(column: String) async {
        let next: TableSortDirection = sort?.column == column && sort?.direction == .ascending ? .descending : .ascending
        await applySort(TableSort(column: column, direction: next))
    }

    /// Tries the failed pages again, or the whole file when it didn't open.
    public func retry() async {
        reloads = []
        guard file != nil else { return await reopen(selecting: selectedTable) }
        guard !columns.isEmpty else {
            if let selectedTable { await selectTable(selectedTable) }
            return
        }
        let failed = failedPages.keys.sorted()
        failedPages = [:]
        errorMessage = nil
        for start in failed.prefix(3) { await page(at: start)?.value }
        startCounting()
    }

    /// Fetches the page holding `row` if it isn't here, on its way, or known
    /// to fail. The grid calls this while drawing.
    public func ensureRow(_ row: Int) {
        let start = Self.pageStart(row)
        guard file != nil, pages[start] == nil, loading[start] == nil, failedPages[start] == nil else { return }
        let task = page(at: start)
        let token = generation
        Task { [weak self] in
            await task?.value
            guard let self, token == self.generation, self.loading.isEmpty else { return }
            self.startCounting()
        }
    }

    /// Copies whole rows, as spreadsheets do: tabs between cells, quotes round
    /// a cell that needs them.
    public func copyRows(at indices: [Int]) {
        let lines = indices.compactMap { row -> String? in
            let start = Self.pageStart(row)
            guard let page = pages[start], page.indices.contains(row - start) else { return nil }
            return page[row - start].map(\.copyText).joined(separator: "\t")
        }
        guard !lines.isEmpty else { return }
        pasteboard.setString(lines.joined(separator: "\n"))
        notice = lines.count < indices.count
            ? "Copied \(lines.count.formatted()) of \(indices.count.formatted()) rows. Rows you haven't scrolled to aren't loaded yet." : nil
    }

    // MARK: - Fetching

    /// Forgets the rows and stops everything under way.
    private func startOver() {
        generation += 1
        counting?.cancel()
        counting = nil
        loading.values.forEach { $0.cancel() }
        loading = [:]
        pages = [:]
        failedPages = [:]
        knownEnd = nil
        matching = nil
        errorMessage = nil
        notice = nil
        rowsVersion += 1
    }

    private func firstPage() async {
        let token = generation
        await page(at: 0)?.value
        guard token == generation else { return }
        startCounting()
    }

    /// Starts fetching a page, ahead of any counting.
    private func page(at start: Int) -> Task<Void, Never>? {
        guard let file, let table = selectedTable, !columns.isEmpty else { return nil }
        counting?.cancel()
        counting = nil
        let token = generation, sort = sort, filter = filter
        let task = Task { [weak self] in
            do {
                let page = try await file.page(table: table, offset: start, limit: Self.pageSize, sort: sort, filter: filter)
                self?.received(page, at: start, token: token)
            } catch {
                await self?.failed(error, token: token, page: start)
            }
        }
        loading[start] = task
        return task
    }

    private func received(_ page: TablePage, at start: Int, token: Int) {
        guard token == generation else { return }
        loading[start] = nil
        pages[start] = page.rows
        if let problem = page.problem {
            errorMessage = problem.message
            knownEnd = start + page.rows.count
        } else if page.rows.count < Self.pageSize {
            knownEnd = min(knownEnd ?? .max, start + page.rows.count)
        }
        while pages.count > Self.mostPages, let farthest = pages.keys.max(by: { abs($0 - start) < abs($1 - start) }) {
            pages[farthest] = nil
        }
        rowsVersion += 1
    }

    /// `page` is nil when the table itself couldn't be read.
    private func failed(_ error: any Error, token: Int, page: Int?) async {
        guard token == generation else { return }
        if let page { loading[page] = nil }
        if error as? TableError == .fileChanged {
            let now = ContinuousClock.now
            reloads.removeAll { $0.duration(to: now) > reloadWindow }
            if reloads.count < Self.mostReloads {
                reloads.append(now)
                // In a task of its own: reopening cancels the one we are in.
                await Task {
                    await reopen(selecting: selectedTable, sort: sort, filter: filter)
                    if !isClosed, errorMessage == nil { notice = "This file changed, so Context read it again." }
                }.value
                return
            }
            // The rows read last stay on the screen. "Try again" opens it anew.
            errorMessage = "This file keeps changing."
            let old = file
            file = nil
            counting?.cancel()
            Task { await old?.close() }
        } else {
            errorMessage = Self.message(for: error)
        }
        // Remembered, so drawing the grid again doesn't ask for it again.
        if let page { failedPages[page] = errorMessage }
        rowsVersion += 1
    }

    /// Counts what the footer needs, then the other tables, one at a time.
    private func startCounting() {
        guard let file, let table = selectedTable, loading.isEmpty, counting == nil else { return }
        let token = generation
        let filter = matching == nil ? self.filter : nil
        let others = [table] + tables.filter { $0.problem == nil && $0.name != table }.map(\.name)
        let wanted = columns.isEmpty ? [] : others.filter { totals[$0] == nil }
        counting = Task { [weak self] in
            do {
                if let filter {
                    let count = try await Self.count(file, table, filter)
                    guard let self, token == self.generation else { return }
                    self.matching = count
                    self.rowsVersion += 1
                }
                for name in wanted {
                    let count = try await Self.count(file, name, nil)
                    guard let self, token == self.generation else { return }
                    self.totals[name] = count
                    self.rowsVersion += 1
                }
            } catch let error as TableError where error == .fileChanged {
                await self?.failed(error, token: token, page: nil)
            } catch {} // Stopped, because something more urgent came.
        }
    }

    /// Throws only when counting was stopped or the file changed. A table that
    /// can't be counted has an unknown number of rows.
    private nonisolated static func count(_ file: any TableFile, _ table: String, _ filter: TableFilter?) async throws -> TableCount {
        do { return try await file.count(table: table, filter: filter) } catch let error as TableError {
            guard ![.cancelled, .closed, .fileChanged].contains(error) else { throw error }
            return .moreThan(0)
        }
    }

    static func message(for error: any Error) -> String {
        (error as? TableError)?.message ?? "Context can't read this table."
    }
}

/// A SQLite or CSV/TSV file as one shared grid: its tables on the left, a
/// filter line, sortable headers, and the rows. Read only.
struct TablePane: View {
    @ObservedObject var model: TablePaneModel
    let title: String
    @State private var showFilterEditor = false
    @State private var filterColumn = ""
    @State private var filterOperator: TableFilterOperator = .contains
    @State private var filterValue = ""

    var body: some View {
        VStack(spacing: 0) {
            Text(TableNames.shown(title))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityLabel("File \(TableNames.shown(title))")
            HStack(spacing: 0) {
                sidebar
                Divider()
                VStack(spacing: 0) {
                    filterLine
                    Divider()
                    TableGrid(model: model)
                        .accessibilityLabel(model.selectedInfo.map { "Table \($0.shownName)" } ?? "Table")
                        .accessibilityIdentifier("tableGrid")
                    if let message = model.errorMessage ?? model.notice {
                        HStack(spacing: 10) {
                            Text(message)
                                .foregroundStyle(.secondary)
                            if model.canRetry {
                                Button("Try again") { Task { await model.retry() } }
                                    .accessibilityIdentifier("tableRetry")
                            }
                            Spacer()
                        }
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    Divider()
                    HStack {
                        Text(model.footerText)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(model.footerText)
                        Spacer()
                        Text("The AI reads the columns and 5 sample rows")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await model.load() }
        .onDisappear { Task { await model.close() } }
        .onChange(of: model.selectedTable) {
            showFilterEditor = false
            filterColumn = ""
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.tables, id: \.name) { table in
                        Button {
                            Task { await model.selectTable(table.name) }
                        } label: {
                            HStack {
                                Text(table.shownName)
                                    .lineLimit(1)
                                Spacer()
                                Text(Self.shortCount(model.totals[table.name]))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(model.selectedTable == table.name
                                             ? Color(nsColor: .alternateSelectedControlTextColor)
                                             : Color.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(model.selectedTable == table.name
                                        ? Color(nsColor: .selectedContentBackgroundColor)
                                        : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(table.problem == nil ? 1 : 0.5)
                        .accessibilityLabel("\(table.shownName), \(table.problem?.message ?? model.totals[table.name]?.words ?? "counting rows")")
                        .accessibilityIdentifier("tableList-\(table.shownName)")
                    }
                }
                .padding(8)
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Read only")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Read only")
        }
        .frame(width: 220)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private static func shortCount(_ count: TableCount?) -> String {
        switch count {
        case .exact(let rows): rows.formatted()
        case .moreThan(let rows) where rows > 0: "\(rows.formatted())+"
        default: "—"
        }
    }

    @ViewBuilder
    private var filterLine: some View {
        HStack(spacing: 10) {
            if let filter = model.filter {
                HStack(spacing: 6) {
                    Text("\(TableNames.shown(filter.column)) \(filter.op.label) \(filter.value)")
                    Button {
                        Task { await model.applyFilter(nil) }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear filter")
                    .accessibilityIdentifier("clearFilter")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.5)))
            }
            if showFilterEditor {
                Picker("Column", selection: $filterColumn) {
                    ForEach(model.columns, id: \.name) { Text($0.shownName).tag($0.name) }
                }
                .frame(width: 150)
                .accessibilityIdentifier("tableFilterColumn")
                Picker("Filter", selection: $filterOperator) {
                    ForEach(TableFilterOperator.allCases, id: \.self) {
                        Text($0.label).tag($0)
                    }
                }
                .frame(width: 130)
                .accessibilityIdentifier("tableFilterOperator")
                TextField("Value", text: $filterValue)
                    .frame(width: 170)
                    .accessibilityIdentifier("tableFilterValue")
                    .onSubmit { applyEditorFilter() }
                Button("Filter") { applyEditorFilter() }
                    .accessibilityIdentifier("tableFilterApply")
                Button("Cancel") { showFilterEditor = false }
            } else {
                Button("+ filter") {
                    if filterColumn.isEmpty { filterColumn = model.columns.first?.name ?? "" }
                    showFilterEditor = true
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("addFilter")
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func applyEditorFilter() {
        let column = filterColumn.isEmpty ? (model.columns.first?.name ?? "") : filterColumn
        guard !column.isEmpty else { return }
        showFilterEditor = false
        Task {
            await model.applyFilter(TableFilter(column: column, op: filterOperator, value: filterValue))
        }
    }
}

/// The grid itself. `NSTableView` virtualises its rows, so a million-row
/// table shows only the rows on screen; the model fetches a page of 200
/// behind whichever row is asked for.
private struct TableGrid: NSViewRepresentable {
    @ObservedObject var model: TablePaneModel

    func makeNSView(context: Context) -> NSScrollView {
        // A bare NSTableView reports the height of every row as its ideal
        // size, which pushes the title and footer out of the window, and
        // draws no header. Inside a scroll view it takes the space it is
        // given, virtualises its rows, and shows the header.
        let tableView = TableGridView()
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = false
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.selectionHighlightStyle = .regular
        tableView.rowHeight = 24
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        return scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let tableView = view.documentView as? TableGridView else { return }
        context.coordinator.model = model
        context.coordinator.rebuildColumns(in: tableView)
        tableView.reloadData()
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var model: TablePaneModel
        weak var tableView: NSTableView?
        private var shown: (table: String?, columns: [ContextDocuments.TableColumn]) = (nil, [])

        init(model: TablePaneModel) { self.model = model }

        /// A column is known by its place in the file, never by its place on
        /// the screen or its name.
        @MainActor private static func index(of column: NSTableColumn) -> Int? { Int(column.identifier.rawValue) }

        @MainActor func rebuildColumns(in tableView: NSTableView) {
            if shown.table != model.selectedTable || shown.columns != model.columns {
                shown = (model.selectedTable, model.columns)
                tableView.sortDescriptors = []
                tableView.tableColumns.forEach { tableView.removeTableColumn($0) }
                for (index, column) in model.columns.enumerated() {
                    let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                    item.width = index == 0 ? 200 : 170
                    item.minWidth = 80
                    item.isEditable = false
                    item.sortDescriptorPrototype = NSSortDescriptor(key: column.name, ascending: true)
                    tableView.addTableColumn(item)
                }
            }
            for item in tableView.tableColumns {
                guard let index = Self.index(of: item), model.columns.indices.contains(index) else { continue }
                let name = model.columns[index].name
                // Largest first points down, as on the screen design.
                let arrow = model.sort?.column == name ? (model.sort?.direction == .descending ? " ↓" : " ↑") : ""
                item.title = model.columns[index].shownName + arrow
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            let current = model
            return MainActor.assumeIsolated { current.visibleRowCount }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn else { return nil }
            guard let columnIndex = Self.index(of: tableColumn) else { return nil }
            let cellView = NSTableCellView()
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingTail
            field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            let current = model
            field.alignment = MainActor.assumeIsolated {
                current.columns.indices.contains(columnIndex)
                    && current.columns[columnIndex].isNumericType ? .right : .left
            }
            // Each cell is a line of its own that starts on the left, so
            // characters that turn the direction stop at its edge.
            field.baseWritingDirection = .leftToRight
            field.identifier = NSUserInterfaceItemIdentifier("cell")
            cellView.addSubview(field)
            cellView.textField = field
            field.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cellView.leadingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cellView.trailingAnchor, constant: -6),
                field.centerYAnchor.constraint(equalTo: cellView.centerYAnchor)
            ])
            let cell = MainActor.assumeIsolated { current.cell(row: row, column: columnIndex) }
            if let cell {
                field.stringValue = cell.displayText
                cellView.setAccessibilityLabel("\(shown.columns.indices.contains(columnIndex) ? shown.columns[columnIndex].shownName : ""): \(cell.displayText)")
            } else {
                MainActor.assumeIsolated { current.ensureRow(row) }
            }
            return cellView
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key else { return }
            let direction: TableSortDirection = descriptor.ascending ? .ascending : .descending
            Task { @MainActor [model] in await model.applySort(TableSort(column: key, direction: direction)) }
        }

        @MainActor func copySelection(_ tableView: NSTableView) {
            model.copyRows(at: Array(tableView.selectedRowIndexes))
        }
    }
}

/// `⌘C` copies the selected rows. The pasteboard is the model's, injected
/// by whoever owns the pane.
private final class TableGridView: NSTableView {
    @objc func copy(_ sender: Any?) {
        (delegate as? TableGrid.Coordinator)?.copySelection(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            (delegate as? TableGrid.Coordinator)?.copySelection(self)
            return
        }
        super.keyDown(with: event)
    }
}
