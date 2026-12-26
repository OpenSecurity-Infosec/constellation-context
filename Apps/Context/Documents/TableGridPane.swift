import AppKit
import ContextDocuments
import ContextDomain
import SwiftUI

/// The sizes of the table screen, in points, as drawn on its board.
enum TableLook {
    static let sidebarWidth: CGFloat = 220
    static let listRow: CGFloat = 38
    static let listGap: CGFloat = 4
    static let filterTop: CGFloat = 58
    static let chipHeight: CGFloat = 36
    static let headerTop: CGFloat = 112
    static let headerHeight: CGFloat = 40
    static let rowHeight: CGFloat = 42
    static let footHeight: CGFloat = 72
    /// Space before the first column, and the empty space after a number.
    static let firstInset: CGFloat = 32
    static let numberInset: CGFloat = 84

    /// A color halfway between two tokens, for the band behind the list and
    /// the header, which sits between the page and a raised panel.
    static func blend(_ a: ThemeToken, _ b: ThemeToken, _ fraction: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var mixed = ContextTheme.color(a)
            appearance.performAsCurrentDrawingAppearance {
                mixed = ContextTheme.color(a).blended(withFraction: fraction, of: ContextTheme.color(b)) ?? mixed
            }
            return mixed
        }
    }

    static var band: NSColor { blend(.window, .panel, 0.5) }
    static var chosenTable: NSColor { blend(.selected, .panelRaised, 0.4) }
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
        // Reading the theme here makes the pane draw again when it changes.
        let _ = ContextTheme.current
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                sidebar
                Color.ctx(.line).frame(width: 1)
                VStack(spacing: 0) {
                    filterLine
                    TableGrid(model: model)
                        .accessibilityLabel(model.selectedInfo.map { "Table \($0.shownName)" } ?? "Table")
                        .accessibilityIdentifier("tableGrid")
                    foot
                }
            }
            // In the Library the header has the name.
            if !title.isEmpty {
                Text(TableNames.shown(title))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.ctx(.tertiary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 600)
                    .frame(height: 20)
                    .padding(.top, HeaderMetrics.titleTop)
                    .padding(.horizontal, 80) // clear of the window's buttons
                    .allowsHitTesting(false)
                    .accessibilityLabel("File \(TableNames.shown(title))")
            }
        }
        .background(Color.ctx(.window))
        .ignoresSafeArea()
        .task { await model.load() }
        .onDisappear { Task { await model.close() } }
        .onChange(of: model.selectedTable) {
            showFilterEditor = false
            filterColumn = ""
        }
    }

    // MARK: The list of tables

    private var sidebar: some View {
        ZStack(alignment: .bottomLeading) {
            ScrollView {
                VStack(spacing: TableLook.listGap) {
                    ForEach(model.tables, id: \.name) { table in tableRow(table) }
                }
                .padding(.horizontal, 12)
                .padding(.top, 62)
            }
            HStack(spacing: 5) {
                TableLock()
                    .stroke(Color.ctx(.secondary), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    .frame(width: 15, height: 15)
                    .accessibilityHidden(true)
                Text("Read only")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.ctx(.secondary))
                Spacer()
            }
            .padding(.leading, 22)
            .padding(.bottom, 39)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Read only")
        }
        .frame(width: TableLook.sidebarWidth)
        .background(Color(nsColor: TableLook.band))
    }

    private func tableRow(_ table: TableInfo) -> some View {
        let chosen = model.selectedTable == table.name
        return Button {
            Task { await model.selectTable(table.name) }
        } label: {
            HStack {
                Text(table.shownName)
                    .font(.system(size: 16))
                    .foregroundStyle(Color.ctx(.text))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Self.shortCount(model.totals[table.name]))
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.secondary))
            }
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .frame(height: TableLook.listRow)
            .background(
                RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
                    .fill(chosen ? Color(nsColor: TableLook.chosenTable) : Color.clear))
            .contentShape(Rectangle())
            .ctxFocusRing(radius: CtxMetrics.buttonRadius)
        }
        .buttonStyle(.plain)
        .opacity(table.problem == nil ? 1 : 0.5)
        .accessibilityLabel("\(table.shownName), \(table.problem?.message ?? model.totals[table.name]?.words ?? "counting rows")")
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
        .accessibilityIdentifier("tableList-\(table.shownName)")
    }

    private static func shortCount(_ count: TableCount?) -> String {
        switch count {
        case .exact(let rows): rows.formatted()
        case .moreThan(let rows) where rows > 0: "\(rows.formatted())+"
        default: "—"
        }
    }

    // MARK: The filter line

    @ViewBuilder
    private var filterLine: some View {
        HStack(spacing: 20) {
            if let filter = model.filter {
                HStack(spacing: 3) {
                    Text("\(Text(TableNames.shown(filter.column)).foregroundStyle(Color.ctx(.secondary))) \(filter.op.label) \(filter.value)")
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Button {
                        Task { await model.applyFilter(nil) }
                    } label: {
                        Text("×").foregroundStyle(Color.ctx(.secondary))
                            .frame(width: 18, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .ctxFocusRing(radius: 6)
                    .accessibilityLabel("Clear filter")
                    .accessibilityIdentifier("clearFilter")
                }
                .font(.system(size: 15))
                .foregroundStyle(Color.ctx(.text))
                .padding(.horizontal, 14)
                .frame(minWidth: 262, alignment: .leading)
                .frame(height: TableLook.chipHeight)
                .overlay(
                    RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
                        .strokeBorder(Color.ctx(.faint), lineWidth: 1))
                .frame(maxWidth: 420, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Filter: \(TableNames.shown(filter.column)) \(filter.op.label) \(filter.value)")
            } else if showFilterEditor {
                filterEditor
            } else if model.selectedTable != nil, !model.columns.isEmpty {
                Button {
                    if filterColumn.isEmpty { filterColumn = model.columns.first?.name ?? "" }
                    showFilterEditor = true
                } label: {
                    Text("+ filter")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.ctx(.secondary))
                        .frame(height: TableLook.chipHeight)
                        .contentShape(Rectangle())
                        .ctxFocusRing(radius: 6)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addFilter")
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 18)
        .padding(.trailing, 30)
        .padding(.top, TableLook.filterTop)
        .padding(.bottom, TableLook.headerTop - TableLook.filterTop - TableLook.chipHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filterEditor: some View {
        HStack(spacing: 8) {
            Picker("Column", selection: $filterColumn) {
                ForEach(model.columns, id: \.name) { Text($0.shownName).tag($0.name) }
            }
            .labelsHidden()
            .frame(width: 150)
            .accessibilityLabel("Column")
            .accessibilityIdentifier("tableFilterColumn")
            Picker("Filter", selection: $filterOperator) {
                ForEach(TableFilterOperator.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 130)
            .accessibilityLabel("Filter")
            .accessibilityIdentifier("tableFilterOperator")
            TextField("Value", text: $filterValue)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Color.ctx(.text))
                .padding(.horizontal, 10)
                .frame(width: 170, height: TableLook.chipHeight)
                .background(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous).fill(Color.ctx(.deep)))
                .accessibilityIdentifier("tableFilterValue")
                .onSubmit { applyEditorFilter() }
            Button("Filter") { applyEditorFilter() }
                .buttonStyle(.ctxPrimary)
                .disabled(!Self.canApplyFilter(value: filterValue))
                .accessibilityIdentifier("tableFilterApply")
            Button("Cancel") { showFilterEditor = false }
                .buttonStyle(.ctxOutline)
                .keyboardShortcut(.cancelAction)
        }
    }

    /// An empty value would make a chip that reads "system contains" and nothing else.
    static func canApplyFilter(value: String) -> Bool { !value.isEmpty }

    private func applyEditorFilter() {
        let column = filterColumn.isEmpty ? (model.columns.first?.name ?? "") : filterColumn
        guard !column.isEmpty, Self.canApplyFilter(value: filterValue) else { return }
        showFilterEditor = false
        Task {
            await model.applyFilter(TableFilter(column: column, op: filterOperator, value: filterValue))
        }
    }

    // MARK: The foot

    private var foot: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = model.errorMessage ?? model.notice {
                HStack(spacing: 10) {
                    Text(message).foregroundStyle(Color.ctx(.secondary))
                    if model.canRetry {
                        Button("Try again") { Task { await model.retry() } }
                            .buttonStyle(.ctxOutline)
                            .accessibilityIdentifier("tableRetry")
                    }
                    Spacer()
                }
                .font(.system(size: 14))
                .padding(.horizontal, TableLook.firstInset)
                .padding(.top, 6)
            }
            HStack {
                Text(model.footerText)
                    .accessibilityLabel(model.footerText)
                Spacer()
                Text("The AI reads the columns and 5 sample rows")
            }
            .font(.system(size: 14))
            .foregroundStyle(Color.ctx(.secondary))
            .padding(.leading, TableLook.firstInset)
            .padding(.trailing, 30)
            .padding(.top, 16)
            Spacer(minLength: 0)
        }
        .frame(height: TableLook.footHeight)
    }
}

/// The small padlock beside "Read only", drawn on a 16 by 16 grid.
private struct TableLock: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 16
        var p = Path()
        p.addRect(CGRect(x: 4 * k, y: 7 * k, width: 8 * k, height: 7 * k))
        p.move(to: CGPoint(x: 5.5 * k, y: 7 * k))
        p.addLine(to: CGPoint(x: 5.5 * k, y: 5 * k))
        p.addArc(center: CGPoint(x: 8 * k, y: 5 * k), radius: 2.5 * k, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: 10.5 * k, y: 7 * k))
        return p
    }
}

// MARK: - The grid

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
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .regular
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = []
        tableView.intercellSpacing = .zero
        tableView.rowHeight = TableLook.rowHeight
        tableView.focusRingType = .none
        let header = TableHeaderView(frame: NSRect(x: 0, y: 0, width: 100, height: TableLook.headerHeight))
        tableView.headerView = header
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        return scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let tableView = view.documentView as? TableGridView else { return }
        context.coordinator.model = model
        context.coordinator.rebuildColumns(in: tableView)
        tableView.reloadData()
        tableView.headerView?.needsDisplay = true
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var model: TablePaneModel
        weak var tableView: NSTableView?
        private var shown: (table: String?, columns: [ContextDocuments.TableColumn], mono: Set<Int>) = (nil, [], [])

        init(model: TablePaneModel) { self.model = model }

        /// A column is known by its place in the file, never by its place on
        /// the screen or its name.
        @MainActor private static func index(of column: NSTableColumn) -> Int? { Int(column.identifier.rawValue) }

        @MainActor private static func width(_ index: Int, _ column: ContextDocuments.TableColumn, mono: Bool) -> CGFloat {
            if index == 0 { return TableLook.firstInset + 200 }
            if column.isNumericType { return 84 + TableLook.numberInset }
            return mono ? 160 : 200
        }

        @MainActor func rebuildColumns(in tableView: NSTableView) {
            let mono = model.monospacedColumns
            let rebuilt = shown.table != model.selectedTable || shown.columns != model.columns
            if rebuilt {
                tableView.sortDescriptors = []
                tableView.tableColumns.forEach { tableView.removeTableColumn($0) }
                for (index, column) in model.columns.enumerated() {
                    let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                    item.headerCell = TableHeaderCell(textCell: column.shownName)
                    item.width = Self.width(index, column, mono: mono.contains(index))
                    item.minWidth = 80
                    item.isEditable = false
                    item.sortDescriptorPrototype = NSSortDescriptor(key: column.name, ascending: true)
                    tableView.addTableColumn(item)
                }
            } else if mono != shown.mono {
                // The first page told which columns hold ids: widths follow.
                for item in tableView.tableColumns {
                    guard let index = Self.index(of: item), model.columns.indices.contains(index) else { continue }
                    item.width = Self.width(index, model.columns[index], mono: mono.contains(index))
                }
            }
            shown = (model.selectedTable, model.columns, mono)
            for item in tableView.tableColumns {
                guard let index = Self.index(of: item), model.columns.indices.contains(index) else { continue }
                let column = model.columns[index]
                // Largest first points down, as on the screen design.
                let sorted = model.sort?.column == column.name
                let arrow = sorted ? (model.sort?.direction == .descending ? " ↓" : " ↑") : ""
                item.title = column.shownName + arrow
                if let cell = item.headerCell as? TableHeaderCell {
                    cell.isSorted = sorted
                    cell.rightAligned = column.isNumericType
                    cell.leadingInset = index == 0 ? TableLook.firstInset : 0
                    cell.trailingInset = column.isNumericType ? TableLook.numberInset : 0
                }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            let current = model
            return MainActor.assumeIsolated { current.visibleRowCount }
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { TableRowView() }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn else { return nil }
            guard let columnIndex = Self.index(of: tableColumn) else { return nil }
            let cellView = NSTableCellView()
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingTail
            let current = model
            let (numeric, mono) = MainActor.assumeIsolated {
                (current.columns.indices.contains(columnIndex) && current.columns[columnIndex].isNumericType,
                 current.monospacedColumns.contains(columnIndex))
            }
            field.font = mono ? .monospacedSystemFont(ofSize: 15, weight: .regular) : .systemFont(ofSize: 15)
            field.textColor = MainActor.assumeIsolated { ContextTheme.color(.text) }
            field.alignment = numeric ? .right : .left
            // Each cell is a line of its own that starts on the left, so
            // characters that turn the direction stop at its edge.
            field.baseWritingDirection = .leftToRight
            field.identifier = NSUserInterfaceItemIdentifier("cell")
            cellView.addSubview(field)
            cellView.textField = field
            field.translatesAutoresizingMaskIntoConstraints = false
            let lead = columnIndex == 0 ? TableLook.firstInset : 0
            let trail = numeric ? TableLook.numberInset : 6
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cellView.leadingAnchor, constant: lead),
                field.trailingAnchor.constraint(equalTo: cellView.trailingAnchor, constant: -trail),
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

/// A row with a line under it and the theme's chosen-row color.
private final class TableRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }

    override func drawSelection(in dirtyRect: NSRect) {
        ContextTheme.color(.selected).setFill()
        bounds.fill()
    }

    override func drawSeparator(in dirtyRect: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        ContextTheme.color(.lineSoft).setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// The band behind the column names, across the whole width.
private final class TableHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        TableLook.band.setFill()
        bounds.fill()
        super.draw(dirtyRect)
    }
}

/// A column name: 14 points, soft, and plain text once it is the sort.
private final class TableHeaderCell: NSTableHeaderCell {
    var isSorted = false
    var rightAligned = false
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        TableLook.band.setFill()
        cellFrame.fill()
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let style = NSMutableParagraphStyle()
        style.alignment = rightAligned ? .right : .left
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: ContextTheme.color(isSorted ? .text : .secondary),
            .paragraphStyle: style
        ]
        let line = NSAttributedString(string: stringValue, attributes: attributes)
        let height = ceil(line.size().height)
        // A name wider than its column reaches back over the empty space
        // before it, never off the end.
        let width = max(0, cellFrame.width - leadingInset - trailingInset - (rightAligned ? 0 : 6))
        let reach = rightAligned ? max(0, line.size().width - width + 2) : 0
        let rect = NSRect(
            x: cellFrame.minX + leadingInset - reach, y: cellFrame.minY + (cellFrame.height - height) / 2,
            width: width + reach, height: height)
        line.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
