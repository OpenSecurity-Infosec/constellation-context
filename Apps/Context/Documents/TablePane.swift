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

/// The pane's model. It stays on the main actor; every file call goes to
/// the `TableFile`, never on this actor's thread, and pages of 200 rows are
/// fetched as the grid asks for them, so a million-row table shows its
/// first page at once.
@MainActor
public final class TablePaneModel: ObservableObject {
    @Published public private(set) var tables: [TableInfo] = []
    @Published public private(set) var selectedTable: String?
    @Published public private(set) var columns: [ContextDocuments.TableColumn] = []
    @Published public private(set) var matchingCount: Int64?
    @Published public private(set) var totalCount: Int64?
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var rowsVersion = 0
    @Published public private(set) var sort: TableSort?
    @Published public private(set) var filter: TableFilter?

    public static let pageSize = 200

    private let file: any TableFile
    private let pasteboard: any TablePasteboard
    private var pages: [Int: [[TableCell]]] = [:]
    private var loadingPages: Set<Int> = []
    private var generation = 0

    public init(file: any TableFile, pasteboard: any TablePasteboard = SystemTablePasteboard()) {
        self.file = file
        self.pasteboard = pasteboard
    }

    public var selectedInfo: TableInfo? { tables.first { $0.name == selectedTable } }

    /// Rows known so far towards the footer count.
    public var loadedRowCount: Int {
        pages.values.reduce(0) { $0 + $1.count }
    }

    public var visibleRowCount: Int {
        if let matchingCount { return Int(matchingCount) }
        return loadedRowCount
    }

    public var footerText: String {
        if filter != nil, let totalCount {
            return "\(loadedRowCount) of \(totalCount.formatted()) rows"
        }
        if let matchingCount {
            return "\(loadedRowCount) of \(matchingCount.formatted()) rows"
        }
        return "\(loadedRowCount) rows"
    }

    public func load() async {
        do {
            tables = try await file.tables()
            if let first = tables.first {
                await selectTable(first.name)
            }
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    public func selectTable(_ name: String) async {
        generation += 1
        selectedTable = name
        sort = nil
        filter = nil
        pages = [:]
        loadingPages = []
        errorMessage = nil
        guard let info = tables.first(where: { $0.name == name }) else { columns = []; return }
        columns = info.columns
        matchingCount = info.rowCount
        totalCount = info.rowCount
        rowsVersion += 1
        await loadPage(containing: 0)
        if matchingCount == nil, let name = selectedTable {
            do { matchingCount = try await file.matchingCount(table: name, filter: nil); rowsVersion += 1 }
            catch { errorMessage = Self.message(for: error) }
        }
    }

    public func applyFilter(_ filter: TableFilter?) async {
        generation += 1
        self.filter = filter
        pages = [:]
        loadingPages = []
        errorMessage = nil
        rowsVersion += 1
        guard let table = selectedTable else { return }
        do {
            matchingCount = try await file.matchingCount(table: table, filter: filter)
            rowsVersion += 1
        } catch {
            errorMessage = Self.message(for: error)
            return
        }
        await loadPage(containing: 0)
    }

    public func applySort(_ sort: TableSort?) async {
        generation += 1
        self.sort = sort
        pages = [:]
        loadingPages = []
        errorMessage = nil
        rowsVersion += 1
        await loadPage(containing: 0)
    }

    public func toggleSort(column: String) async {
        if sort?.column == column {
            let next: TableSortDirection = sort?.direction == .ascending ? .descending : .ascending
            await applySort(TableSort(column: column, direction: next))
        } else {
            await applySort(TableSort(column: column, direction: .ascending))
        }
    }

    /// Fetches, in the background, the page holding `row` when it is not
    /// loaded yet. Called from the grid on the main thread.
    public func ensureRow(_ row: Int) {
        guard selectedTable != nil else { return }
        let pageStart = (row / Self.pageSize) * Self.pageSize
        guard pages[pageStart] == nil, !loadingPages.contains(pageStart) else { return }
        Task { @MainActor in await self.loadPage(containing: row) }
    }

    public func cell(row: Int, column: Int) -> TableCell? {
        let pageStart = (row / Self.pageSize) * Self.pageSize
        guard let page = pages[pageStart], row - pageStart < page.count, column < page[row - pageStart].count else { return nil }
        return page[row - pageStart][column]
    }

    /// Copies the given rows as tab-separated text through the injected
    /// pasteboard. Rows not loaded yet are left out rather than waited for.
    public func copyRows(at indices: [Int]) {
        var lines: [String] = []
        for row in indices {
            let pageStart = (row / Self.pageSize) * Self.pageSize
            guard let page = pages[pageStart], row - pageStart < page.count else { continue }
            lines.append(page[row - pageStart].map(\.copyText).joined(separator: "\t"))
        }
        pasteboard.setString(lines.joined(separator: "\n"))
    }

    private func loadPage(containing row: Int) async {
        guard let table = selectedTable else { return }
        let pageStart = (row / Self.pageSize) * Self.pageSize
        guard pages[pageStart] == nil, !loadingPages.contains(pageStart) else { return }
        let token = generation
        loadingPages.insert(pageStart)
        defer { loadingPages.remove(pageStart) }
        do {
            let page = try await file.page(table: table, offset: pageStart, limit: Self.pageSize, sort: sort, filter: filter)
            guard token == generation else { return }
            pages[pageStart] = page.rows
            if let count = page.matchingCount { matchingCount = count }
            rowsVersion += 1
        } catch {
            guard token == generation else { return }
            errorMessage = Self.message(for: error)
        }
    }

    static func message(for error: Error) -> String {
        if let error = error as? TableError { return error.message }
        return "Context can't read this table."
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
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityLabel("File \(title)")
            HStack(spacing: 0) {
                sidebar
                Divider()
                VStack(spacing: 0) {
                    filterLine
                    Divider()
                    TableGrid(model: model)
                        .accessibilityLabel(model.selectedTable.map { "Table \($0)" } ?? "Table")
                        .accessibilityIdentifier("tableGrid")
                    if let message = model.errorMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .accessibilityLabel(message)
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
        .task { if model.tables.isEmpty { await model.load() } }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.tables, id: \.name) { table in
                        Button {
                            Task { await model.selectTable(table.name) }
                        } label: {
                            HStack {
                                Text(table.name)
                                    .lineLimit(1)
                                Spacer()
                                Text(table.rowCount.map { $0.formatted() } ?? "—")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(model.selectedTable == table.name
                                        ? Color(nsColor: .selectedContentBackgroundColor)
                                        : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(table.name), \(table.rowCount.map { "\($0) rows" } ?? "row count unknown")")
                        .accessibilityIdentifier("tableList-\(table.name)")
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

    @ViewBuilder
    private var filterLine: some View {
        HStack(spacing: 10) {
            if let filter = model.filter {
                HStack(spacing: 6) {
                    Text("\(filter.column) \(filter.op.label) \(filter.value)")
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
                .accessibilityElement(children: .combine)
            }
            if showFilterEditor {
                Picker("Column", selection: $filterColumn) {
                    ForEach(model.columns, id: \.name) { Text($0.name).tag($0.name) }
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
        private var columnNames: [String] = []

        init(model: TablePaneModel) { self.model = model }

        func rebuildColumns(in tableView: NSTableView) {
            let current = model
            let wanted = MainActor.assumeIsolated { current.columns.map(\.name) }
            guard wanted != columnNames else {
                let sort = MainActor.assumeIsolated { current.sort }
                for column in tableView.tableColumns {
                    let name = column.identifier.rawValue
                    let sorted = sort?.column == name
                    // NSTableColumn.title drives the header cell; setting
                    // headerCell.title alone is overwritten on layout.
                    column.title = columnNames.contains(name)
                        ? name + (sorted ? (sort?.direction == .ascending ? " ↓" : " ↑") : "")
                        : name
                }
                return
            }
            columnNames = wanted
            let columns = MainActor.assumeIsolated { current.columns }
            tableView.tableColumns.forEach { tableView.removeTableColumn($0) }
            let currentSort = MainActor.assumeIsolated { current.sort }
            for (index, column) in columns.enumerated() {
                let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.name))
                let sorted = currentSort?.column == column.name
                item.title = column.name + (sorted ? (currentSort?.direction == .ascending ? " ↓" : " ↑") : "")
                item.width = index == 0 ? 200 : 170
                item.minWidth = 80
                item.isEditable = false
                let prototype = NSSortDescriptor(key: column.name, ascending: true)
                item.sortDescriptorPrototype = prototype
                tableView.addTableColumn(item)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            let current = model
            return MainActor.assumeIsolated { current.visibleRowCount }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn else { return nil }
            let columnIndex = tableView.tableColumns.firstIndex(of: tableColumn) ?? 0
            let cellView = NSTableCellView()
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingTail
            field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            let current = model
            field.alignment = MainActor.assumeIsolated {
                current.columns.indices.contains(columnIndex)
                    && current.columns[columnIndex].isNumericType ? .right : .left
            }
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
                cellView.setAccessibilityLabel("\(tableColumn.identifier.rawValue): \(cell.displayText)")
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

        func copySelection(_ tableView: NSTableView) {
            let current = model
            let rows = Array(tableView.selectedRowIndexes)
            MainActor.assumeIsolated { current.copyRows(at: rows) }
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
