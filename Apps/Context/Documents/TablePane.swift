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
    /// Columns drawn in the fixed-width face: text with no spaces in it, such
    /// as names, addresses and ids. Decided from the first page.
    @Published public private(set) var monospacedColumns: Set<Int> = []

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
        startOver(keepingFaces: true)
        await firstPage()
    }

    public func applySort(_ sort: TableSort?) async {
        let count = matching
        self.sort = sort
        guard file != nil else { return await reopenGivenUp() }
        startOver(keepingFaces: true)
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
    private var facesChosen = false

    private func startOver(keepingFaces: Bool = false) {
        generation += 1
        counting?.cancel()
        counting = nil
        loading.values.forEach { $0.cancel() }
        loading = [:]
        pages = [:]
        failedPages = [:]
        knownEnd = nil
        if !keepingFaces { monospacedColumns = []; facesChosen = false }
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
        // Chosen once per table, so sorting or filtering never changes a column's face.
        if start == 0, !facesChosen { monospacedColumns = Self.monospaced(page.rows, columns: columns); facesChosen = true }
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

    /// A text column is fixed-width when nine in ten of its filled cells have
    /// no space in them. Numbers and dates written with spaces stay in the
    /// ordinary face.
    static func monospaced(_ rows: [[TableCell]], columns: [ContextDocuments.TableColumn]) -> Set<Int> {
        var found: Set<Int> = []
        for (index, column) in columns.enumerated() where !column.isNumericType {
            var filled = 0, tight = 0
            for row in rows where row.indices.contains(index) {
                guard case .text(let text) = row[index], !text.isEmpty else { continue }
                filled += 1
                if !text.contains(" ") { tight += 1 }
            }
            if filled > 0, tight * 10 >= filled * 9 { found.insert(index) }
        }
        return found
    }

    static func message(for error: any Error) -> String {
        (error as? TableError)?.message ?? "Context can't read this table."
    }
}
