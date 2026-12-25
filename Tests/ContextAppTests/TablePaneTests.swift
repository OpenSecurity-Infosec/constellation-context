import AppKit
@testable import ContextApp
import ContextDocuments
import Foundation
import SwiftUI
import Testing

private typealias Column = ContextDocuments.TableColumn

/// A table file with made-up rows. Any call can be held back until the test
/// lets it go, or made to fail.
private actor FakeTableFile: TableFile {
    struct Call: Hashable {
        enum Kind { case page, count }
        var kind: Kind
        var table: String
        var offset = 0
        var isFiltered = false
    }

    private(set) var calls: [Call] = []
    private(set) var isClosed = false
    private var held: Set<Call> = []
    private var errors: [Call: TableError] = [:]
    private var waiting: [Call: [CheckedContinuation<Void, Never>]] = [:]
    private let rows: Int
    private let names: [String]

    static let columns = [Column(name: "name", declaredType: "TEXT"), Column(name: "address", declaredType: "TEXT"),
                          Column(name: "system", declaredType: "TEXT"), Column(name: "open ports", declaredType: "INTEGER"),
                          Column(name: "last seen", declaredType: "TEXT")]

    init(rows: Int = 214, names: [String] = ["hosts", "other"]) {
        self.rows = rows
        self.names = names
    }

    func hold(_ call: Call) { held.insert(call) }
    func letGo(_ call: Call) {
        held.remove(call)
        waiting.removeValue(forKey: call)?.forEach { $0.resume() }
    }
    func fail(_ call: Call, _ error: TableError?) { errors[call] = error }
    func count(of call: Call) -> Int { calls.filter { $0 == call }.count }

    /// Ignores a cancel on purpose: a late answer is what is being tested.
    private func pass(_ call: Call) async throws {
        calls.append(call)
        let error = errors[call]
        if held.contains(call) { await withCheckedContinuation { waiting[call, default: []].append($0) } }
        if let error { throw error }
    }

    static func row(_ index: Int, of table: String) -> [TableCell] {
        [.text("\(table)-\(index)"), .text("10.9.\(index / 50).\(index % 50 + 1)"), .text(index % 3 == 0 ? "Windows 11" : "Ubuntu 24.04"),
         .int(Int64(214 - index)), .text(index == 0 ? "=SUM(A1:A2)" : index == 1 ? "a \"b\"\nc" : "Dec 24")]
    }

    func tables() async throws -> [TableInfo] {
        names.map { TableInfo(name: $0) } + [TableInfo(name: "zone", problem: .specialTable)]
    }

    func shape(of table: String) async throws -> TableShape { TableShape(columns: Self.columns) }

    private func matching(_ table: String, _ filter: TableFilter?) -> [[TableCell]] {
        let all = (0..<rows).map { Self.row($0, of: table) }
        guard let filter, let column = Self.columns.firstIndex(where: { $0.name == filter.column }) else { return all }
        return all.filter { $0[column].displayText.contains(filter.value) }
    }

    func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage {
        try await pass(Call(kind: .page, table: table, offset: offset, isFiltered: filter != nil))
        var found = matching(table, filter)
        if sort?.direction == .ascending { found.reverse() } // by open ports
        return TablePage(rows: Array(found.dropFirst(offset).prefix(limit)), offset: offset)
    }

    func count(table: String, filter: TableFilter?) async throws -> TableCount {
        try await pass(Call(kind: .count, table: table, isFiltered: filter != nil))
        return .exact(Int64(matching(table, filter).count))
    }

    func close() async { isClosed = true }
}

@MainActor
private func until(_ what: String, _ condition: () async -> Bool) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(300))
    var looks = 0
    while ContinuousClock.now < end || looks < 1_000 {
        if await condition() { return }
        looks += 1
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Waited too long: \(what)")
}

@MainActor
@Suite struct TablePaneModelTests {
    private func model(_ file: FakeTableFile, board: PrivateTablePasteboard = PrivateTablePasteboard()) -> TablePaneModel {
        TablePaneModel(pasteboard: board) { file }
    }

    private static let windows = TableFilter(column: "system", op: .contains, value: "Windows")

    @Test func rowsThenCounts() async throws {
        let file = FakeTableFile()
        let count = FakeTableFile.Call(kind: .count, table: "hosts")
        await file.hold(count)
        let model = model(file)
        await model.load()
        // The first page is here while the count is still held back.
        #expect(model.selectedTable == "hosts")
        #expect(model.loadedRowCount == 200)
        #expect(model.footerText == "Counting rows…")
        #expect(model.visibleRowCount == 400)
        await file.letGo(count)
        try await until("counts") { model.totals.count == 2 }
        #expect(model.footerText == "214 rows")
        #expect(model.visibleRowCount == 214)
        #expect(model.cell(row: 199, column: 0) == .text("hosts-199"))
        #expect(await file.count(of: .init(kind: .count, table: "zone")) == 0)
    }

    @Test func filterAndSort() async throws {
        let model = model(FakeTableFile())
        await model.load()
        await model.applyFilter(Self.windows)
        try await until("counts") { model.matching != nil && model.totals["hosts"] != nil }
        #expect(model.footerText == "72 of 214 rows")
        await model.toggleSort(column: "open ports")
        #expect(model.sort?.direction == .ascending)
        #expect(model.matching == .exact(72))
        #expect(model.cell(row: 0, column: 3) == .int(1))
        await model.toggleSort(column: "open ports")
        #expect(model.sort?.direction == .descending)
    }

    /// The old pane put one table's count, and its error, under another.
    @Test func lateAnswersForAnotherTableAreDropped() async throws {
        let file = FakeTableFile()
        let page = FakeTableFile.Call(kind: .page, table: "hosts", offset: 200)
        let filtered = FakeTableFile.Call(kind: .count, table: "hosts", isFiltered: true)
        let model = model(file)
        await model.load()
        await file.hold(page)
        await file.fail(page, .damaged)
        model.ensureRow(200)
        try await until("page asked") { await file.count(of: page) == 1 }
        await model.selectTable("other")
        await file.letGo(page)
        try await until("counts") { model.totals.count == 2 }
        #expect(model.errorMessage == nil)
        #expect(model.cell(row: 0, column: 0) == .text("other-0"))

        await model.selectTable("hosts")
        await file.hold(filtered)
        await model.applyFilter(Self.windows)
        try await until("count asked") { await file.count(of: filtered) == 1 }
        await model.selectTable("other")
        await file.letGo(filtered)
        for _ in 0..<200 { await Task.yield() }
        #expect(model.matching == nil)
        #expect(model.footerText == "214 rows")
    }

    @Test func aFailedPageIsAskedForOnceAndCanBeRetried() async throws {
        let file = FakeTableFile()
        let page = FakeTableFile.Call(kind: .page, table: "hosts", offset: 200)
        await file.fail(page, .timedOut)
        let model = model(file)
        await model.load()
        model.ensureRow(200)
        try await until("failure") { model.errorMessage != nil }
        for row in 200..<214 { model.ensureRow(row) }
        for _ in 0..<200 { await Task.yield() }
        #expect(await file.count(of: page) == 1)
        #expect(model.errorMessage == TableError.timedOut.message)
        #expect(model.canRetry)
        #expect(model.cell(row: 0, column: 0) == .text("hosts-0"))
        await file.fail(page, nil)
        await model.retry()
        #expect(model.errorMessage == nil)
        #expect(!model.canRetry)
        #expect(model.cell(row: 213, column: 0) == .text("hosts-213"))
    }

    @Test func aFileThatDoesNotOpenCanBeTriedAgain() async throws {
        let file = FakeTableFile()
        let tries = Counter()
        let model = TablePaneModel(pasteboard: PrivateTablePasteboard()) {
            if await tries.next() == 1 { throw TableError.busy }
            return file
        }
        await model.load()
        #expect(model.errorMessage == TableError.busy.message)
        #expect(model.canRetry)
        await model.retry()
        #expect(model.errorMessage == nil)
        #expect(model.loadedRowCount == 200)
    }

    @Test func closingLetsGoOfTheFile() async throws {
        let file = FakeTableFile()
        let model = model(file)
        await model.load()
        await model.close()
        #expect(await file.isClosed)
        #expect(!model.isOpen)

        // Closed while the file was still being opened.
        let slow = FakeTableFile()
        let gate = Gate()
        let early = TablePaneModel(pasteboard: PrivateTablePasteboard()) { await gate.wait(); return slow }
        let loading = Task { await early.load() }
        try await until("opening") { await gate.isWaiting }
        await early.close()
        await gate.open()
        await loading.value
        #expect(await slow.isClosed)
        #expect(!early.isOpen)

        // Closed while a page was being read.
        let reading = FakeTableFile()
        let page = FakeTableFile.Call(kind: .page, table: "hosts")
        await reading.hold(page)
        let third = self.model(reading)
        let task = Task { await third.load() }
        try await until("page asked") { await reading.count(of: page) == 1 }
        await third.close()
        #expect(await reading.isClosed)
        await reading.letGo(page)
        await task.value
        #expect(third.loadedRowCount == 0)
    }

    @Test func aChangedFileIsReadAgainAFewTimes() async throws {
        let page = FakeTableFile.Call(kind: .page, table: "other", offset: 200)
        let changed = FakeTableFile(), fresh = FakeTableFile()
        await changed.fail(page, .fileChanged)
        let files = Counter()
        let model = TablePaneModel(pasteboard: PrivateTablePasteboard()) { await files.next() == 1 ? changed : fresh }
        await model.load()
        await model.selectTable("other")
        await model.applySort(TableSort(column: "open ports", direction: .ascending))
        model.ensureRow(200)
        try await until("read again") { model.notice != nil }
        #expect(await changed.isClosed)
        #expect(model.selectedTable == "other")
        #expect(model.sort == TableSort(column: "open ports", direction: .ascending))
        #expect(model.loadedRowCount == 200)

        // One that never holds still is given up on, not read for ever.
        let opened = Counter()
        let first = FakeTableFile.Call(kind: .page, table: "hosts")
        let restless = TablePaneModel(pasteboard: PrivateTablePasteboard()) {
            _ = await opened.next()
            let file = FakeTableFile()
            await file.fail(first, .fileChanged)
            return file
        }
        restless.reloadWindow = .seconds(3600)
        await restless.load()
        try await until("giving up") { restless.canRetry }
        #expect(await opened.value == 1 + TablePaneModel.mostReloads)
        #expect(!restless.isOpen)
        // A filter tries again instead of showing nothing.
        await restless.applyFilter(Self.windows)
        try await until("a new try") { await opened.value > 1 + TablePaneModel.mostReloads }
    }

    @Test func copiedRowsPasteAsTheyAre() async throws {
        let board = PrivateTablePasteboard()
        defer { NSPasteboard(name: board.name).releaseGlobally() }
        let model = model(FakeTableFile(), board: board)
        await model.load()
        model.copyRows(at: [0, 1])
        #expect(board.string == "hosts-0\t10.9.0.1\tWindows 11\t214\t'=SUM(A1:A2)\n"
            + "hosts-1\t10.9.0.2\tUbuntu 24.04\t213\t\"a \"\"b\"\"\nc\"")
        model.copyRows(at: [0, 210])
        #expect(model.notice?.hasPrefix("Copied 1 of 2 rows") == true)
    }

    @Test func onlySoManyPagesAreKept() async throws {
        let model = model(FakeTableFile(rows: 14_000))
        await model.load()
        for row in stride(from: 200, to: 14_000, by: 200) {
            model.ensureRow(row)
            try await until("page \(row)") { model.cell(row: row, column: 0) != nil }
        }
        #expect(model.loadedRowCount == TablePaneModel.mostPages * 200)
        #expect(model.cell(row: 0, column: 0) == nil)
        model.ensureRow(0)
        try await until("first page again") { model.cell(row: 0, column: 0) == .text("hosts-0") }
    }
}

private actor Counter {
    private(set) var value = 0
    func next() -> Int { value += 1; return value }
}

private actor Gate {
    private var waiting: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { waiting != nil }
    func wait() async { await withCheckedContinuation { waiting = $0 } }
    func open() { waiting?.resume(); waiting = nil }
}

/// The real grid in a window that is never shown.
@MainActor
@Suite(.serialized) struct TablePaneGridTests {
    private func grid(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { grid(in: $0) }.first
    }

    @Test func namesAndCellsThatTurnTheDirection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pane-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("a.csv")
        try Data("na\u{202E}me,other\nx\u{202E}y,plain\n".utf8).write(to: url)
        let board = PrivateTablePasteboard()
        defer { NSPasteboard(name: board.name).releaseGlobally() }
        let model = TablePaneModel(url: url, pasteboard: board)
        await model.load()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TablePane(model: model, title: "a.csv"))
        try await until("columns") {
            window.layoutIfNeeded()
            return grid(in: window.contentView)?.numberOfColumns == 2
        }
        let table = try #require(grid(in: window.contentView))
        #expect(table.tableColumns.map(\.title) == ["na\u{FFFD}me", "other"])
        let cells = table.tableColumns.compactMap { table.delegate?.tableView?(table, viewFor: $0, row: 0) as? NSTableCellView }
        #expect(cells.map { $0.textField?.stringValue } == ["x\u{202E}y", "plain"])
        #expect(cells.allSatisfy { $0.textField?.baseWritingDirection == .leftToRight })
        #expect(cells.first?.accessibilityLabel() == "na\u{FFFD}me: x\u{202E}y")
        model.copyRows(at: [0])
        #expect(board.string == "x\u{202E}y\tplain")
        window.contentView = nil
        await model.close()
    }

    @Test func valuesStayUnderTheirHeaders() async throws {
        let file = FakeTableFile()
        let model = TablePaneModel(pasteboard: PrivateTablePasteboard()) { file }
        await model.load()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_180, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TablePane(model: model, title: "hosts.sqlite"))
        window.layoutIfNeeded()
        try await until("columns") {
            window.layoutIfNeeded()
            return grid(in: window.contentView)?.numberOfColumns == 5
        }
        let table = try #require(grid(in: window.contentView))
        #expect(!table.allowsColumnReordering)

        func shown(_ row: Int) -> [String: String] {
            Dictionary(uniqueKeysWithValues: table.tableColumns.map { column in
                let view = table.delegate?.tableView?(table, viewFor: column, row: row) as? NSTableCellView
                return (column.title, view?.textField?.stringValue ?? "")
            })
        }
        let expected = ["name": "hosts-2", "address": "10.9.0.3", "system": "Ubuntu 24.04", "open ports": "212", "last seen": "Dec 24"]
        #expect(shown(2) == expected)
        // Even if the columns were moved some other way.
        table.moveColumn(0, toColumn: 3)
        #expect(shown(2) == expected)

        await model.applySort(TableSort(column: "open ports", direction: .descending))
        try await until("the arrow") { table.tableColumns.contains { $0.title == "open ports ↓" } }

        // The pane closes its file when it goes away.
        window.contentView = nil
        try await until("closing") { await file.isClosed }
    }
}

/// Renders the pane with made-up rows into PNGs for a visual check against
/// the screen. Opt-in: set CONTEXT_SNAPSHOT_DIR (see SnapshotTests).
@MainActor
@Suite(.serialized) struct TablePaneSnapshotTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    @Test(.enabled(if: dir != nil)) func paneInLightAndDark() async throws {
        guard let dir = Self.dir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = TablePaneModel(pasteboard: PrivateTablePasteboard()) { FakeTableFile() }
        await model.load()
        await model.applyFilter(TableFilter(column: "system", op: .isEqual, value: "Windows 11"))
        await model.applySort(TableSort(column: "open ports", direction: .descending))

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        // The pane draws its own title line; keep the window chrome out of
        // the way (traffic lights stay, as on the screen).
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: TablePane(model: model, title: "hosts.sqlite"))
        window.makeKeyAndOrderFront(nil)

        for (name, appearance) in [("table-pane-light", NSAppearance(named: .aqua)),
                                   ("table-pane-dark", NSAppearance(named: .darkAqua))] {
            window.appearance = appearance
            try await Task.sleep(for: .milliseconds(600))
            let view = try #require(window.contentView?.superview ?? window.contentView)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("\(name).png"))
        }
        window.appearance = nil
    }
}
