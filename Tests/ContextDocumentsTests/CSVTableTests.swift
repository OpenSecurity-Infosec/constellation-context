import ContextDomain
@testable import ContextDocuments
import Foundation
import Testing

@Suite struct CSVTableTests {
    private func open(_ text: String, _ name: String = "t.csv", in folder: TableFolder) async throws -> CSVTableFile {
        try await CSVTableFile.open(folder.write(name, Data(text.utf8)), timeLimit: .seconds(3_600))
    }

    private func rows(_ file: CSVTableFile, _ sort: TableSort? = nil, _ filter: TableFilter? = nil) async throws -> [[String]] {
        let name = try #require(try await file.tables().first).name
        return try await file.page(table: name, offset: 0, sort: sort, filter: filter).rows.map { $0.map(\.displayText) }
    }

    // MARK: - Finding rows and cells

    /// 500 random files in five encodings against what Python's csv module
    /// says, with pieces of every size, so a piece can end anywhere.
    @Test func storedPythonAnswers() throws {
        struct Case: Decodable { let bytes: Data; let rows: [String: [[String]]] }
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("TableFixtures")
        let path = ProcessInfo.processInfo.environment["CONTEXT_CSV_CASES"].map { URL(fileURLWithPath: $0) }
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: path ?? folder.appendingPathComponent("csv-cases.json")))
        #expect(cases.count >= 500)
        var wrong: [Int] = []
        for (number, item) in cases.enumerated() {
            let bytes = [UInt8](item.bytes)
            let (encoding, mark) = CSVEncoding.detect(bytes, isWhole: true)
            let read: CSVWalker.Read = { offset, buffer in
                buffer.copyBytes(from: bytes[offset..<(offset + buffer.count)])
                return buffer.count
            }
            for (delimiter, expected) in item.rows {
                let layout = try CSVLayout(encoding: encoding, delimiter: Array(delimiter.utf8)[0], start: mark, end: bytes.count, read: read)
                for piece in [2, 6, CSVWalker.pieceSize] {
                    var walker = layout.walker(at: mark, pieceSize: piece, read: read)
                    var row = CSVRow(limits: Array(repeating: 10_000, count: 100))
                    var found: [[String]] = []
                    while try walker.next(into: &row) == .row { found.append((0..<row.count).map { encoding.decode(row.cell($0)) }) }
                    // Compare letter by letter: "\r\n" and "\n" differ, NUL counts.
                    if found.map({ $0.map { Array($0.unicodeScalars) } }) != expected.map({ $0.map { Array($0.unicodeScalars) } })
                        || layout.rowCount != expected.count || layout.width != (expected.map(\.count).max() ?? 0) { wrong.append(number) }
                }
            }
        }
        #expect(wrong.isEmpty, "\(Set(wrong).count) files differ, first \(wrong.prefix(5))")
    }

    @Test func manyRowsKeepTheIndexSmallAndRight() throws {
        let bytes = Array((0..<100_000).map { "\($0),x\n" }.joined().utf8)
        let read: CSVWalker.Read = { offset, buffer in buffer.copyBytes(from: bytes[offset..<(offset + buffer.count)]); return buffer.count }
        let layout = try CSVLayout(encoding: .utf8, delimiter: 44, start: 0, end: bytes.count, read: read)
        #expect(layout.rowCount == 100_000)
        for index in [0, 1, 15, 16, 17, 50_001, 99_999] {
            var walker = try layout.walker(atRow: index, read: read)
            var row = CSVRow(limits: [100])
            _ = try walker.next(into: &row)
            #expect(String(decoding: row.cell(0), as: UTF8.self) == String(index))
        }
    }

    @Test func markBeforeAQuotedFirstCellWithALineBreak() async throws {
        let folder = try TableFolder()
        let file = try await open("\u{FEFF}\"full\nname\",city\nAna,Oslo\n", in: folder)
        #expect(try await file.shape(of: "t").columns.map(\.name) == ["full\nname", "city"])
        #expect(try await rows(file) == [["Ana", "Oslo"]])
    }

    @Test func aShortLatin1FileEndingInAnAccent() async throws {
        let folder = try TableFolder()
        let file = try await CSVTableFile.open(folder.write("t.csv", Data("name,city\nAna,Caf".utf8) + [0xE9]))
        #expect(try await rows(file) == [["Ana", "Café"]])
        // Latin-1 that first shows up far into the file.
        let late = Data("name,city\n".utf8) + Data(String(repeating: "a,b\n", count: 400_000).utf8) + Data("Ana,Caf".utf8) + [0xE9, 10]
        let lateFile = try await CSVTableFile.open(folder.write("late.csv", late), timeLimit: .seconds(3_600))
        let last = try await lateFile.page(table: "late", offset: 400_000).rows
        #expect(last == [[.text("Ana"), .text("Café")]])
    }

    @Test func encodingsWithAMark() async throws {
        let folder = try TableFolder()
        let text = "name,city\nAna,Zürich 😀\n"
        for (name, bytes) in [("little", Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data())),
                              ("big", Data([0xFE, 0xFF]) + (text.data(using: .utf16BigEndian) ?? Data())),
                              ("utf8", Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8))] {
            let file = try await CSVTableFile.open(folder.write("\(name).csv", bytes))
            #expect(try await rows(file) == [["Ana", "Zürich 😀"]], "\(name)")
        }
    }

    @Test func aQuoteThatIsNeverClosedIsText() async throws {
        let folder = try TableFolder()
        let file = try await open("a,b\n1,\"oops\n" + String(repeating: "2,x\n", count: 5_000), in: folder)
        #expect(try await file.count(table: "t", filter: nil) == .exact(5_001))
        #expect(try await rows(file).prefix(2) == [["1", "\"oops"], ["2", "x"]])
    }

    @Test func separators() async throws {
        let folder = try TableFolder()
        for (name, text, count) in [
            ("semi.csv", "a;b;c\n1;2;3\n", 3), ("pipe.csv", "a|b\n1;2|3\n", 2), ("tabs.tsv", "a\tb\tc\n1\t2\t3\n", 3),
            ("decimals.csv", "1,5;2,5;3,5\n1,7;2,8;3,9\n", 3),
            ("address.tsv", "Name\tAddress (street, city, zip, country)\nAna\t1 Main St\n", 2),
            ("tags.csv", "id,tags\n1,a;b\n2,c;d\n", 2), ("one.csv", "a,b;c,d\n", 3), ("single.csv", "name\nAna\nBo\n", 1)
        ] {
            let file = try await open(text, name, in: folder)
            #expect(try await file.shape(of: (name as NSString).deletingPathExtension).columnCount == count, "\(name)")
        }
    }

    @Test func headerAndWiderRows() async throws {
        let folder = try TableFolder()
        let words = try await open("name,city\nAna,Oslo\nBo,Rome\n", in: folder)
        #expect(try await words.shape(of: "t").columns.map(\.name) == ["name", "city"])
        #expect(try await words.count(table: "t", filter: nil) == .exact(2))

        let title = try await open("Report\na,b,c\n1,2,3,4\n", "title.csv", in: folder)
        #expect(try await title.shape(of: "title").columns.map(\.name) == ["Report", "Column 2", "Column 3", "Column 4"])
        #expect(try await rows(title) == [["a", "b", "c", ""], ["1", "2", "3", "4"]])

        for text in ["10,20\n30,40\n", "a,a\n1,2\n", "a,\n1,2\n"] {
            let file = try await open(text, "none.csv", in: folder)
            #expect(try await file.shape(of: "none").columns.map(\.name) == ["Column 1", "Column 2"], "\(text)")
            #expect(try await file.count(table: "none", filter: nil) == .exact(2))
        }
        let clash = try await open("Column 2\nx,y\n", "clash.csv", in: folder)
        #expect(try await clash.shape(of: "clash").columns.map(\.name) == ["Column 2", "Column 2 (2)"])
    }

    @Test func aVeryWideRowShowsTheFirstColumns() async throws {
        let folder = try TableFolder()
        let file = try await open((0..<20_000).map { "c\($0)" }.joined(separator: ","), in: folder)
        let shape = try await file.shape(of: "t")
        #expect(shape.columnCount == 20_000)
        #expect(shape.columns.count == TableShape.mostColumns)
    }

    // MARK: - Pages, filters, order

    @Test func pastTheEndIsEmpty() async throws {
        let folder = try TableFolder()
        let file = try await open("name,city\nAna,Oslo\n", in: folder)
        #expect(try await file.page(table: "t", offset: 200).rows.isEmpty)
        #expect(try await file.page(table: "t", offset: -5, limit: .max, sort: nil, filter: nil).rows.count == 1)
    }

    @Test func isComparesTextUnlessBothArePlainNumbers() async throws {
        let folder = try TableFolder()
        let file = try await open("zip\n02134\n2134\nNaN\n18.0\n18\n1e2\n9007199254740993\n9007199254740992\n", in: folder)
        for (wanted, found) in [("02134", ["02134"]), ("2134", ["2134"]), ("NaN", ["NaN"]), ("18", ["18.0", "18"]), ("100", []),
                                ("9007199254740993", ["9007199254740993"])] {
            #expect(try await rows(file, nil, TableFilter(column: "zip", op: .isEqual, value: wanted)) == found.map { [$0] }, "\(wanted)")
        }
    }

    @Test func oneOrderForAnyMix() async throws {
        let folder = try TableFolder()
        let file = try await open("n,v\n" + ["9", "NaN", "10", "", "2", "5x", "-1", "b", "1.5", "30", "NaN", "02"].enumerated()
            .map { "\($0),\($1)\n" }.joined(), in: folder)
        let up = try await rows(file, TableSort(column: "v", direction: .ascending)).map { $0[1] }
        #expect(up == ["", "-1", "1.5", "2", "9", "10", "30", "02", "5x", "NaN", "NaN", "b"])
        #expect(try await rows(file, TableSort(column: "v", direction: .descending)).map { $0[1] } == up.reversed())
    }

    @Test func filtersCountAndPageTogether() async throws {
        let folder = try TableFolder()
        let file = try await open("id,name\n" + (0..<1_000).map { "\($0),\($0 % 3 == 0 ? "Ünit" : "other")\n" }.joined(), in: folder)
        let filter = TableFilter(column: "name", op: .contains, value: "ünI")
        #expect(try await file.count(table: "t", filter: filter) == .exact(334))
        #expect(try await file.page(table: "t", offset: 200, filter: filter).rows.count == 134)
        #expect(try await file.count(table: "t", filter: TableFilter(column: "id", op: .greaterThan, value: "989")) == .exact(10))
        #expect(try await file.count(table: "t", filter: TableFilter(column: "name", op: .greaterThan, value: "p")) == .exact(334))
        let page = try await file.page(table: "t", offset: 1, limit: 2, sort: TableSort(column: "id", direction: .descending), filter: filter)
        #expect(page.rows.map { $0[0] } == [.text("996"), .text("993")])
    }

    @Test func timeLimitAndCancel() async throws {
        let folder = try TableFolder()
        let url = folder.write("t.csv", Data("a,b\n1,2\n".utf8))
        let filter = TableFilter(column: "a", op: .contains, value: "1")
        let slow = try await CSVTableFile.open(url, timeLimit: .zero)
        await #expect(throws: TableError.timedOut) { try await slow.page(table: "t", offset: 0, filter: filter) }
        #expect(try await slow.count(table: "t", filter: filter) == .moreThan(0))
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await slow.count(table: "t", filter: nil) }
        await #expect(throws: TableError.cancelled) { try await task.value }
    }

    @Test func aFileChangedWhileOpenIsNoticed() async throws {
        let folder = try TableFolder()
        let file = try await open("a,b\n1,2\n3,4\n", in: folder)
        _ = try await rows(file)
        folder.write("t.csv", Data("a,b\n99999,12345\n3,4\n5,6\n".utf8))
        await #expect(throws: TableError.fileChanged) { try await file.page(table: "t", offset: 0) }
        await #expect(throws: TableError.fileChanged) { try await file.count(table: "t", filter: nil) }
    }

    @Test func emptyLinkAndFolder() async throws {
        let folder = try TableFolder()
        await #expect(throws: TableError.empty) { try await CSVTableFile.open(folder.write("e.csv", Data())) }
        let link = folder.url.appendingPathComponent("l.csv")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.write("r.csv", Data("a\n".utf8)))
        await #expect(throws: TableError.link) { try await TableFiles.open(link) }
        await #expect(throws: TableError.notAFile) { try await TableFiles.open(folder.url) }
    }

    @Test func cellsForTheClipboard() {
        for (text, copy) in [("plain", "plain"), ("a\tb", "\"a\tb\""), ("a\nb", "\"a\nb\""), ("say \"hi\"", "\"say \"\"hi\"\"\""),
                             ("=1+1", "'=1+1"), ("+1+cmd|' /C calc'!A0", "'+1+cmd|' /C calc'!A0"), ("-5", "-5"), ("-a", "'-a"),
                             ("+1 (555) 010-0100", "+1 (555) 010-0100"), ("=A\t1", "\"'=A\t1\"")] {
            #expect(TableCell.text(text).copyText == copy)
        }
        #expect(TableCell.int(-5).copyText == "-5")
    }

    // MARK: - What an AI gets

    @Test func passagesAreStableAndLeaveTheFileAlone() async throws {
        let folder = try TableFolder()
        let url = folder.write("hosts.csv", Data(("name,system,ports\n" + (0..<9).map { "lk-\($0),Windows \($0),\($0 * 3)\n" }.joined()).utf8))
        let before = folder.contents()
        let opened = try await DocumentRegistry.patient.open(url)
        let again = try await DocumentRegistry.patient.open(url)
        #expect(again.passagesForPerson.map(\.id) == opened.passagesForPerson.map(\.id))
        #expect(opened.passagesForPerson.first?.text == "Table hosts: 9 rows, 3 columns.")
        #expect(opened.passagesForPerson.last?.text.components(separatedBy: "\n").count == 6)
        let system = opened.passagesForPerson.first { $0.place.contains("column system") }
        let kept = try opened.textForAI(leaving: LeaveOut(ids: [system?.id ?? ""], sourceHash: opened.file.hash))
        #expect(!kept.contains("Column system"))
        #expect(kept.contains("lk-0"))
        #expect(folder.contents() == before)
    }

    @Test func passagesStaySmallWhateverTheFile() async throws {
        let folder = try TableFolder()
        for (name, text) in [
            ("line.csv", String(repeating: "a", count: 3_000_000)),
            ("wide.csv", (0..<50_000).map { "c\($0)" }.joined(separator: ",") + "\n1,2\n"),
            ("names.csv", (0..<60).map { "\($0)x" + String(repeating: "é", count: 5_000) }.joined(separator: ",")
                + "\n" + Array(repeating: String(repeating: "z", count: 5_000), count: 60).joined(separator: ",") + "\n")
        ] {
            let passages = try await DocumentRegistry.patient.open(folder.write(name, Data(text.utf8))).passagesForPerson
            #expect(passages.reduce(0) { $0 + $1.text.utf8.count } < TablePassages.bytes + 1_000, "\(name)")
            #expect(passages.count <= 64)
            if name == "wide.csv" { #expect(passages.last?.text.hasPrefix("Left out") == true, "\(name)") }
        }
    }
}
