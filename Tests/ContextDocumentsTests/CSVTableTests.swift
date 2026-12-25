import ContextDocuments
import ContextDomain
import ContextSQLite
import Foundation
import Testing

@Suite struct CSVTableTests {
    @Test func quotedAndDelimiterVariants() async throws {
        let dir = try tempDir()
        defer { remove(dir) }

        let quoted = dir.appendingPathComponent("quoted.csv")
        try Data("name,note,ports\r\n\"lk-a\",\"said \"\"hi\"\", then\nleft\",18\r\nlk-b,plain,3\r\n".utf8).write(to: quoted)
        let quotedFile = try await TableFiles.open(quoted)
        let tables = try await quotedFile.tables()
        #expect(tables.first?.rowCount == 2)
        #expect(tables.first?.columns.map(\.name) == ["name", "note", "ports"])
        let page = try await quotedFile.page(table: "quoted", offset: 0)
        #expect(page.rows.count == 2)
        guard case .text(let note) = page.rows[0][1] else { Issue.record("note"); return }
        #expect(note == "said \"hi\", then\nleft")
        await quotedFile.close()

        for (name, body, expectedColumns) in [
            ("semi.csv", "a;b;c\n1;2;3\n", 3),
            ("pipe.csv", "a|b\n1;2|3\n", 2),
            ("tabs.tsv", "a\tb\tc\n1\t2\t3\n", 3)
        ] {
            let url = dir.appendingPathComponent(name)
            try Data(body.utf8).write(to: url)
            let file = try await TableFiles.open(url)
            let info = try await file.tables()
            let stem = (name as NSString).deletingPathExtension
            #expect(info.first?.columns.count == expectedColumns)
            #expect(info.first?.rowCount == 1)
            #expect(try await file.page(table: stem, offset: 0).rows.first?.count == expectedColumns)
            await file.close()
        }
    }

    @Test func encodings() async throws {
        let dir = try tempDir()
        defer { remove(dir) }

        var bom = Data([0xEF, 0xBB, 0xBF])
        bom.append(Data("name,city,age\nAna,Zürich,41\n".utf8))
        let bomURL = dir.appendingPathComponent("bom.csv")
        try bom.write(to: bomURL)
        let bomFile = try await TableFiles.open(bomURL)
        var page = try await bomFile.page(table: "bom", offset: 0)
        #expect(page.rows.first?.first == .text("Ana"))
        #expect(page.rows.first?[1] == .text("Zürich"))
        await bomFile.close()

        var utf16 = Data([0xFF, 0xFE])
        utf16.append(Data("name,city,age\nAna,Zürich,41\n".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }))
        let utf16URL = dir.appendingPathComponent("utf16.csv")
        try utf16.write(to: utf16URL)
        let utf16File = try await TableFiles.open(utf16URL)
        page = try await utf16File.page(table: "utf16", offset: 0)
        #expect(page.rows.first?[1] == .text("Zürich"))
        await utf16File.close()

        var latin = Data("name,city,age\nAna,Z".utf8)
        latin.append(Data([0xFC])) // ü in Latin-1
        latin.append(Data("rich,41\n".utf8))
        let latinURL = dir.appendingPathComponent("latin.csv")
        try latin.write(to: latinURL)
        let latinFile = try await TableFiles.open(latinURL)
        page = try await latinFile.page(table: "latin", offset: 0)
        #expect(page.rows.first?[1] == .text("Zürich"))
        await latinFile.close()
    }

    @Test func noHeaderRaggedAndFormulas() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("nohead.csv")
        try Data("10,20,30\n40,50\n60,70,80,90\n=2+5,hello,world\n".utf8).write(to: url)
        let file = try await TableFiles.open(url)
        let tables = try await file.tables()
        #expect(tables.first?.columns.map(\.name) == ["Column 1", "Column 2", "Column 3"])
        #expect(tables.first?.rowCount == 4)
        let page = try await file.page(table: "nohead", offset: 0)
        #expect(page.rows[1].count == 3)
        #expect(page.rows[1][2] == .null)
        #expect(page.rows[2].count == 3)
        #expect(page.rows[3][0] == .text("=2+5"))
        #expect(page.rows[3][0].copyText == "'=2+5")
        await file.close()
    }

    @Test func filtersSortsAndScanLimit() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("data.csv")
        try Data("name,system,ports\nlk-a,Windows,18\nlk-b,Ubuntu,22\nlk-c,Windows,3\n".utf8).write(to: url)
        let file = try await TableFiles.open(url)
        let windows = try await file.page(table: "data", offset: 0,
            filter: TableFilter(column: "system", op: .contains, value: "windows"))
        #expect(windows.rows.count == 2)
        #expect(try await file.matchingCount(table: "data", filter: TableFilter(column: "ports", op: .greaterThan, value: "10")) == 2)
        #expect(try await file.matchingCount(table: "data", filter: TableFilter(column: "name", op: .isEqual, value: "lk-b")) == 1)
        let sorted = try await file.page(table: "data", offset: 0,
            sort: TableSort(column: "ports", direction: .descending), filter: nil)
        #expect(sorted.rows.first?[0] == .text("lk-b"))
        await file.close()

        let limited = try await CSVTableFile.open(url, scanBudget: 1)
        do {
            _ = try await limited.matchingCount(table: "data", filter: TableFilter(column: "system", op: .contains, value: "Windows"))
            Issue.record("the scan budget should stop the count")
        } catch let error as TableError {
            #expect(error == .timedOut)
        }
    }

    @Test func largeFileIsIndexedNotHeld() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("large.csv")
        var body = "id,name,note\n"
        for i in 0..<20_000 {
            body += "\(i),name-\(i),\"note \(i) with, comma and\nnewline\"\n"
        }
        try Data(body.utf8).write(to: url)
        let file = try await TableFiles.open(url)
        #expect(try await file.tables().first?.rowCount == 20_000)
        let last = try await file.page(table: "large", offset: 19_998)
        #expect(last.rows.count == 2)
        #expect(last.rows.last?[0] == .text("19999"))
        await file.close()
    }

    // MARK: - Passages for an AI

    @Test func csvPassagesAreStableAndLeavesOut() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("hosts.csv")
        var body = "name,system,ports\n"
        for i in 0..<9 { body += "lk-\(i),Windows \(i),\(i * 3)\n" }
        try Data(body.utf8).write(to: url)
        let before = try Data(contentsOf: url)
        let opened = try await DocumentRegistry.context.open(url)
        #expect(opened.file.kind == .table)
        #expect(!opened.isNameOnly)
        let again = try await DocumentRegistry.context.open(url)
        #expect(again.passagesForPerson.map(\.id) == opened.passagesForPerson.map(\.id))
        let passages = opened.passagesForPerson
        #expect(passages.first?.text.contains("9 rows") == true)
        let samples = passages.last
        #expect(samples?.place.contains("sample") == true)
        #expect(samples?.text.components(separatedBy: "\n").count == 6) // heading + 5 rows
        let leftColumn = passages.first { $0.place.contains("column system") }
        let kept = try opened.textForAI(leaving: LeaveOut(ids: [leftColumn?.id ?? ""], sourceHash: opened.file.hash))
        #expect(!kept.contains("Column system"))
        #expect(kept.contains("lk-0"))
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func sqlitePassagesCapTablesAndSamples() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("many.sqlite")
        let db = try SQLiteDatabase(path: url.path)
        for t in 0..<25 {
            try db.execute("CREATE TABLE t\(t)(id INTEGER, v TEXT)")
            for i in 0..<7 { try db.execute("INSERT INTO t\(t) VALUES(\(i), 'x')") }
        }
        db.close()
        let opened = try await DocumentRegistry.context.open(url)
        let summaries = opened.passagesForPerson.filter { $0.text.hasPrefix("Table ") }
        #expect(summaries.count == 20)
        let firstSamples = opened.passagesForPerson.first { $0.place.contains("sample") }
        #expect(firstSamples?.text.components(separatedBy: "\n").count == 6)
        let again = try await DocumentRegistry.context.open(url)
        #expect(again.passagesForPerson.map(\.id) == opened.passagesForPerson.map(\.id))
    }

    @Test func cancellationStopsAHostileCount() async throws {
        let dir = try tempDir()
        defer { remove(dir) }
        let url = dir.appendingPathComponent("endless.sqlite")
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("CREATE VIEW endless AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 1000000000) SELECT x FROM c")
        db.close()
        let file = try await SQLiteTableFile.open(url, timeLimit: .seconds(30))
        let task = Task { try await file.matchingCount(table: "endless", filter: nil) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("the cancelled count should not succeed")
        } catch let error as TableError {
            #expect(error == .cancelled)
        }
        await file.close()
    }

    @Test func staleCopyCleanup() async throws {
        let base = SQLiteTableFile.baseFolder()
        let stale = base.appendingPathComponent("stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try "2147483647".write(to: stale.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
        SQLiteTableFile.cleanupStaleCopies()
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }
}

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("csv-table-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
