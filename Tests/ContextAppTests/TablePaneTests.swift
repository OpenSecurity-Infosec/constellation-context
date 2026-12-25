import AppKit
@testable import ContextApp
import ContextDocuments
import Foundation
import SwiftUI
import Testing

/// An in-memory table file with made-up rows. Filtering and sorting are
/// applied here the way the SQLite reader applies them, so the pane can be
/// exercised without touching a real file or the general pasteboard.
actor FakeTableFile: TableFile {
    nonisolated let info: TableInfo
    nonisolated let allRows: [[TableCell]]

    init() {
        info = TableInfo(
            name: "hosts",
            columns: [
                TableColumn(name: "name", declaredType: "TEXT"),
                TableColumn(name: "address", declaredType: "TEXT"),
                TableColumn(name: "system", declaredType: "TEXT"),
                TableColumn(name: "open ports", declaredType: "INTEGER"),
                TableColumn(name: "last seen", declaredType: "TEXT"),
            ],
            rowCount: 214)
        var rows: [[TableCell]] = []
        for i in 0..<214 {
            rows.append([
                .text("made-host-\(i)"),
                .text("10.9.\(i / 50).\(i % 50 + 1)"),
                .text(i % 3 == 0 ? "Windows 11" : "Ubuntu 24.04"),
                .int(Int64(214 - i)),
                .text("Dec 24"),
            ])
        }
        rows[0][4] = .text("=SUM(A1:A2)") // a formula-shaped cell stays text
        allRows = rows
    }

    func tables() async throws -> [TableInfo] { [info] }

    private func filtered(_ filter: TableFilter?) -> [[TableCell]] {
        guard let filter, let col = info.columns.firstIndex(where: { $0.name == filter.column }) else { return allRows }
        return allRows.filter { row in
            guard col < row.count else { return false }
            let value = row[col].displayText
            switch filter.op {
            case .contains: return value.lowercased().contains(filter.value.lowercased())
            case .isEqual: return value == filter.value
            case .greaterThan: return (Int64(value) ?? 0) > (Int64(filter.value) ?? 0)
            case .lessThan: return (Int64(value) ?? 0) < (Int64(filter.value) ?? 0)
            }
        }
    }

    func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage {
        var rows = filtered(filter)
        if let sort, let col = info.columns.firstIndex(where: { $0.name == sort.column }) {
            rows.sort {
                let a = col < $0.count ? $0[col].displayText : ""
                let b = col < $1.count ? $1[col].displayText : ""
                let order = (Int64(a) ?? 0) < (Int64(b) ?? 0) || a < b
                return sort.direction == .ascending ? order : !order
            }
        }
        let slice = Array(rows.dropFirst(max(0, offset)).prefix(max(0, limit)))
        return TablePage(rows: slice, matchingCount: Int64(rows.count), offset: offset)
    }

    func matchingCount(table: String, filter: TableFilter?) async throws -> Int64 {
        Int64(filtered(filter).count)
    }

    func close() async {}
}

@MainActor
@Suite struct TablePaneModelTests {
    @Test func loadsFirstTableAndPagesOf200() async throws {
        let model = TablePaneModel(file: FakeTableFile(), pasteboard: PrivateTablePasteboard())
        await model.load()
        #expect(model.selectedTable == "hosts")
        #expect(model.columns.map(\.name) == ["name", "address", "system", "open ports", "last seen"])
        #expect(model.visibleRowCount == 214)
        #expect(model.loadedRowCount == 200)
        #expect(model.footerText.hasPrefix("200 of 214 rows"))
        #expect(model.cell(row: 0, column: 0) == .text("made-host-0"))
        #expect(model.cell(row: 199, column: 0) == .text("made-host-199"))
        #expect(model.errorMessage == nil)
    }

    @Test func filterUpdatesCountAndFooter() async throws {
        let model = TablePaneModel(file: FakeTableFile(), pasteboard: PrivateTablePasteboard())
        await model.load()
        await model.applyFilter(TableFilter(column: "system", op: .contains, value: "Windows"))
        #expect(model.matchingCount == 72) // every third of 214 rows
        #expect(model.loadedRowCount == 72)
        #expect(model.footerText == "72 of 214 rows")
    }

    @Test func sortTogglesDirection() async throws {
        let model = TablePaneModel(file: FakeTableFile(), pasteboard: PrivateTablePasteboard())
        await model.load()
        await model.toggleSort(column: "open ports")
        #expect(model.sort?.direction == .ascending)
        await model.toggleSort(column: "open ports")
        #expect(model.sort?.direction == .descending)
        #expect(model.cell(row: 0, column: 3) == .int(214))
    }

    @Test func copyRowsUsesPrivatePasteboardAsTabsWithoutRunningFormulas() async throws {
        let board = PrivateTablePasteboard()
        let model = TablePaneModel(file: FakeTableFile(), pasteboard: board)
        await model.load()
        model.copyRows(at: [0, 1])
        let copied = board.string ?? ""
        let lines = copied.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 2)
        #expect(lines[0].split(separator: "\t", omittingEmptySubsequences: false).count == 5)
        #expect(lines[0].contains("'=SUM(A1:A2)"), "a formula-shaped cell is copied as inert text")
        #expect(!copied.contains("\n\n"))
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
        let model = TablePaneModel(file: FakeTableFile(), pasteboard: PrivateTablePasteboard())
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
