import AppKit
@testable import ContextApp
import ContextDocuments
import ContextDomain
import Foundation
import SwiftUI
import Testing

/// The table screen against its board, on a real SQLite file made with the
/// system's own `sqlite3`, so the rows are not shaped by Context's own code.
@MainActor
@Suite(.serialized) struct TableCanvasTests {
    /// 214 hosts, 61 of them Windows, the twelve with the most open ports
    /// being the ones on the board; 1,908 ports; 12 scans.
    static func makeDatabase(in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("hosts.sqlite")
        var sql = """
        CREATE TABLE hosts (name TEXT, address TEXT, system TEXT, "open ports" INTEGER, "last seen" TEXT);
        CREATE TABLE ports (host TEXT, port INTEGER, service TEXT);
        CREATE TABLE scans (id INTEGER, finished TEXT);
        BEGIN;
        """
        let board: [(String, String, String, Int, String)] = [
            ("lk-dc-01", "10.20.0.10", "Windows Server 2019", 18, "Dec 24"), ("lk-files-02", "10.20.0.31", "Windows Server 2016", 14, "Dec 24"),
            ("lk-print-01", "10.20.4.8", "Windows Server 2012", 11, "Dec 24"), ("lk-jump-01", "10.20.9.5", "Windows Server 2022", 6, "Dec 24"),
            ("lk-app-03", "10.20.2.17", "Windows Server 2019", 5, "Dec 23"), ("lk-kiosk-11", "10.20.7.111", "Windows 10", 4, "Dec 23"),
            ("lk-kiosk-12", "10.20.7.112", "Windows 10", 4, "Dec 23"), ("lk-desk-044", "10.20.6.44", "Windows 11", 3, "Dec 24"),
            ("lk-desk-045", "10.20.6.45", "Windows 11", 3, "Dec 24"), ("lk-desk-051", "10.20.6.51", "Windows 11", 3, "Dec 19"),
            ("lk-desk-052", "10.20.6.52", "Windows 11", 2, "Dec 24"), ("lk-lab-01", "10.20.8.2", "Windows 10", 2, "Dec 2")]
        for host in board {
            sql += "INSERT INTO hosts VALUES ('\(host.0)', '\(host.1)', '\(host.2)', \(host.3), '\(host.4)');\n"
        }
        for index in 0..<202 {
            let windows = index < 49
            sql += "INSERT INTO hosts VALUES ('lk-x-\(index)', '10.30.\(index / 50).\(index % 50 + 1)', '\(windows ? "Windows 10" : "Ubuntu 24.04")', \(index % 2), 'Nov \(index % 28 + 1)');\n"
        }
        sql += "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1908) INSERT INTO ports SELECT 'lk-x-' || (i % 200), i % 65535, 'svc' FROM n;\n"
        sql += "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 12) INSERT INTO scans SELECT i, 'Dec ' || i FROM n;\nCOMMIT;\n"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(sql.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return url
    }

    static func until(_ what: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(120))
        while ContinuousClock.now < end {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Waited too long: \(what)")
    }

    /// True when the left 220 points of the picture hold more than one colour of
    /// text-sized marks: the list of tables, not a flat gray.
    static func sidebarIsDrawn(_ url: URL) -> Bool {
        guard let rep = NSBitmapImageRep(data: (try? Data(contentsOf: url)) ?? Data()) else { return false }
        var first: [Int]?, different = 0
        for y in stride(from: 70, to: 200, by: 1) {
            for x in stride(from: 20, to: 200, by: 1) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let value = [Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255)]
                if first == nil { first = value }
                if let first, zip(first, value).contains(where: { abs($0 - $1) > 40 }) { different += 1 }
            }
        }
        return different > 300
    }

    static func grid(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { grid(in: $0) }.first
    }

    @Test func theTableAsDrawn() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("table-canvas-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Self.makeDatabase(in: folder)
        let model = TablePaneModel(url: url, pasteboard: PrivateTablePasteboard())
        await model.load()
        try await Self.until("counts") { model.totals.count == 3 }
        #expect(model.tables.map(\.name) == ["hosts", "ports", "scans"])
        #expect(model.totals["hosts"] == .exact(214) && model.totals["ports"] == .exact(1908) && model.totals["scans"] == .exact(12))
        await model.applyFilter(TableFilter(column: "system", op: .contains, value: "Windows"))
        await model.applySort(TableSort(column: "open ports", direction: .descending))
        try await Self.until("matching") { model.matching != nil }
        #expect(model.footerText == "61 of 214 rows")
        #expect(model.cell(row: 0, column: 0) == .text("lk-dc-01"))
        #expect(model.monospacedColumns == [0, 1])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: TablePane(model: model, title: "hosts.sqlite"))
        try await Self.until("columns") { window.layoutIfNeeded(); return Self.grid(in: window.contentView)?.numberOfColumns == 5 }
        let table = try #require(Self.grid(in: window.contentView))
        #expect(table.tableColumns.map(\.title) == ["name", "address", "system", "open ports ↓", "last seen"])
        #expect(table.rowHeight == 42)
        table.selectRowIndexes([2], byExtendingSelection: false)
        #expect(table.selectedRow == 2)
        await model.close()
        window.contentView = nil
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board10() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("table-board-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Self.makeDatabase(in: folder)
        let model = TablePaneModel(url: url, pasteboard: PrivateTablePasteboard())
        await model.load()
        try await Self.until("counts") { model.totals.count == 3 }
        await model.applyFilter(TableFilter(column: "system", op: .contains, value: "Windows"))
        await model.applySort(TableSort(column: "open ports", direction: .descending))
        try await Self.until("matching") { model.matching != nil }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1180, height: 760), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: TablePane(model: model, title: "hosts.sqlite"))
        // SwiftUI only draws into a window that is on screen (the test windows are click-through).
        window.makeKeyAndOrderFront(nil)
        try await Self.until("columns") { window.layoutIfNeeded(); return Self.grid(in: window.contentView)?.numberOfColumns == 5 }
        try await Self.until("the first rows") { model.cell(row: 0, column: 0) != nil && model.totals.count == 3 }
        try await Self.until("the rows drawn") {
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
            return (Self.grid(in: window.contentView)?.numberOfRows ?? 0) > 0
        }
        Self.grid(in: window.contentView)?.selectRowIndexes([2], byExtendingSelection: false)
        // The picture is taken again until the list of tables shows in it: SwiftUI
        // draws a moment after the layout, and slower the busier the machine is.
        var picture: URL?
        for _ in 0..<8 {
            window.setFrame(NSRect(origin: window.frame.origin, size: boardWindowSize), display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(1000))
            let taken = try boardPicture(window, 10)
            picture = taken
            if Self.sidebarIsDrawn(taken) { break }
        }
        #expect(model.footerText == "61 of 214 rows")
        #expect(model.cell(row: 0, column: 0) == .text("lk-dc-01"))
        #expect(picture.map(Self.sidebarIsDrawn) == true, "The picture has no list of tables in it.")
        await model.close()
        window.contentView = nil
    }

    /// A real CSV of 100,000 rows: the grid is told the true count, a page is
    /// fetched for any row asked for, and a filter replaced while it runs
    /// leaves only the answer to the second one.
    @Test func aHundredThousandRowsScrollAndFilterCancels() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("table-big-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("big.csv")
        var text = "id,host,note\n"
        text.reserveCapacity(4_000_000)
        for index in 0..<100_000 { text += "\(index),lk-\(index % 1000),\(index % 7 == 0 ? "seven" : "other")\n" }
        try Data(text.utf8).write(to: url)
        let model = TablePaneModel(url: url, pasteboard: PrivateTablePasteboard())
        await model.load()
        try await Self.until("count") { model.totals["big"] == .exact(100_000) || model.totals.values.contains(.exact(100_000)) }
        #expect(model.visibleRowCount == 100_000)
        model.ensureRow(99_999)
        try await Self.until("the last page") { model.cell(row: 99_999, column: 0) != nil }
        #expect(model.cell(row: 99_999, column: 0) == .text("99999"))
        #expect(model.loadedRowCount <= TablePaneModel.pageSize * TablePaneModel.mostPages)

        // Two filters in a row: the first is dropped, whatever it was doing.
        let first = Task { await model.applyFilter(TableFilter(column: "note", op: .contains, value: "other")) }
        await Task.yield()
        let second = Task { await model.applyFilter(TableFilter(column: "note", op: .contains, value: "seven")) }
        await first.value
        await second.value
        try await Self.until("matching") { model.matching != nil }
        #expect(model.filter?.value == "seven")
        #expect(model.matching == .exact(14_286))
        #expect(model.cell(row: 0, column: 0) == .text("0"))
        await model.close()
    }

    /// Sorting or filtering never changes which columns are fixed-width: the
    /// first unfiltered page decides, as long as the same table stays open.
    @Test func columnFacesSurviveSortAndFilter() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("table-faces-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("faces.csv")
        var text = "tag,label\n"
        for index in 0..<400 { text += index < 300 ? "t\(index),word\n" : "two words \(index),two words\n" }
        try Data(text.utf8).write(to: url)
        let model = TablePaneModel(url: url, pasteboard: PrivateTablePasteboard())
        await model.load()
        try await Self.until("rows") { model.cell(row: 0, column: 0) != nil }
        #expect(model.monospacedColumns == [0, 1])
        await model.applyFilter(TableFilter(column: "tag", op: .contains, value: "two"))
        try await Self.until("filtered rows") { model.cell(row: 0, column: 0) == .text("two words 300") }
        #expect(model.monospacedColumns == [0, 1])
        await model.applySort(TableSort(column: "tag", direction: .descending))
        try await Self.until("sorted rows") { model.cell(row: 0, column: 0) != nil }
        #expect(model.monospacedColumns == [0, 1])
        await model.close()
    }

    @Test func anEmptyFilterValueIsRefused() {
        #expect(!TablePane.canApplyFilter(value: ""))
        #expect(TablePane.canApplyFilter(value: "Windows"))
    }
}
