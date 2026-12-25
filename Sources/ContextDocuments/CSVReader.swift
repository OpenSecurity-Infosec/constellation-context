import ContextDomain
import Foundation

/// How the bytes of a delimited file are read. UTF-8 (byte-order mark
/// stripped), UTF-16 with a mark, and Latin-1 as a last resort when the
/// start of the file is not valid UTF-8.
enum CSVEncoding: Equatable {
    case utf8
    case utf16Little
    case utf16Big
    case latin1

    var isUTF16: Bool { self == .utf16Little || self == .utf16Big }
    /// Bytes a mark occupies when one is actually present at the start of
    /// `bytes`. UTF-8 files usually have none.
    func bomLength(in bytes: [UInt8]) -> Int {
        switch self {
        case .utf8: return bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        case .utf16Little:
            return bytes.starts(with: [0xFF, 0xFE]) ? 2 : 0
        case .utf16Big:
            return bytes.starts(with: [0xFE, 0xFF]) ? 2 : 0
        case .latin1: return 0
        }
    }

    func decode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        switch self {
        case .utf8:
            let body = bytes.dropFirst(min(bomLength(in: bytes), bytes.count))
            if let text = String(validating: Array(body), as: UTF8.self) { return text }
            return String(decoding: bytes, as: UTF8.self)
        case .latin1:
            return String(bytes: bytes, encoding: .isoLatin1) ?? String(decoding: bytes, as: UTF8.self)
        case .utf16Little, .utf16Big:
            let big = self == .utf16Big
            var units: [UInt16] = []
            var index = min(bomLength(in: bytes), bytes.count)
            while index + 1 < bytes.count + 1, index + 1 < bytes.count {
                let first = UInt16(bytes[index]), second = UInt16(bytes[index + 1])
                units.append(big ? first << 8 | second : second << 8 | first)
                index += 2
            }
            return String(validating: units, as: UTF16.self) ?? String(decoding: units, as: UTF16.self)
        }
    }

    static func detect(head: Data) -> CSVEncoding {
        let bytes = [UInt8](head)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return .utf8 }
        if bytes.starts(with: [0xFF, 0xFE]) { return .utf16Little }
        if bytes.starts(with: [0xFE, 0xFF]) { return .utf16Big }
        var sample = bytes
        for _ in 0..<4 {
            if String(validating: sample, as: UTF8.self) != nil { return .utf8 }
            guard !sample.isEmpty else { break }
            sample = Array(sample.dropLast())
        }
        return .latin1
    }
}

/// Splits delimited text into rows, honouring quotes: a quote opens only at
/// the start of a field, a doubled quote inside quotes is one quote, and a
/// line break inside quotes is part of the field. Nothing is evaluated: a
/// cell that begins with `=` stays text.
enum CSVParser {
    static func rows(in text: String, delimiter: Character, limit: Int? = nil) -> [[String]] {
        let scalars = Array(text.unicodeScalars)
        var rows: [[String]] = []
        var row: [String] = []
        var field: [Unicode.Scalar] = []
        var inQuotes = false
        var fieldStart = true
        func endField() {
            row.append(String(String.UnicodeScalarView(field)))
            field = []
            fieldStart = true
        }
        func endRow() { endField(); rows.append(row); row = [] }
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if inQuotes {
                if scalar == "\"" {
                    if index + 1 < scalars.count, scalars[index + 1] == "\"" {
                        field.append("\"")
                        index += 2
                    } else {
                        inQuotes = false
                        index += 1
                    }
                } else {
                    field.append(scalar)
                    index += 1
                }
                continue
            }
            if fieldStart, scalar == "\"" {
                inQuotes = true
                fieldStart = false
                index += 1
            } else if Character(scalar) == delimiter {
                endField()
                index += 1
            } else if scalar == "\n" {
                endRow()
                index += 1
                if let limit, rows.count >= limit { return rows }
            } else if scalar == "\r" {
                endRow()
                index += 1
                if index < scalars.count, scalars[index] == "\n" { index += 1 }
                if let limit, rows.count >= limit { return rows }
            } else {
                field.append(scalar)
                fieldStart = false
                index += 1
            }
        }
        if !field.isEmpty || !row.isEmpty || inQuotes {
            endRow()
        }
        return rows
    }
}

/// Finds where each row begins by scanning the file once in large pieces,
/// watching only quote and line-break units. The file itself is never held
/// in memory; only the row-start offsets are kept.
private struct RowStartScanner {
    let delimiter: UInt32
    var starts: [Int] = []

    init(delimiter: UInt32) { self.delimiter = delimiter }
    private var inQuotes = false
    private var atFieldStart = true
    private var quotePending = false
    private var skipNextLineFeed = false
    /// A `\r` was seen; the next row starts after its `\n` when there is
    /// one (CRLF), otherwise right after the `\r`.
    private var pendingCarriageReturn = false

    mutating func feed(_ units: [UInt32], byteOffsetOfFirstUnit: Int, unitBytes: Int) {
        var index = 0
        func offset(after position: Int) -> Int { byteOffsetOfFirstUnit + (position + 1) * unitBytes }
        while index < units.count {
            let unit = units[index]
            if quotePending {
                quotePending = false
                if unit == 34 { index += 1; continue }
                inQuotes = false
            }
            if pendingCarriageReturn {
                pendingCarriageReturn = false
                if unit == 10 {
                    starts.append(offset(after: index))
                    index += 1
                    continue
                }
                starts.append(offset(after: index - 1))
            }
            if skipNextLineFeed {
                skipNextLineFeed = false
                if unit == 10 { index += 1; continue }
            }
            if inQuotes {
                if unit == 34 {
                    if index + 1 < units.count {
                        if units[index + 1] == 34 { index += 2; continue }
                        inQuotes = false
                    } else {
                        quotePending = true
                    }
                }
                index += 1
                continue
            }
            if atFieldStart, unit == 34 {
                inQuotes = true
                atFieldStart = false
            } else if unit == delimiter {
                atFieldStart = true
            } else if unit == 10 {
                starts.append(offset(after: index))
                atFieldStart = true
            } else if unit == 13 {
                pendingCarriageReturn = true
                atFieldStart = true
            } else {
                atFieldStart = false
            }
            index += 1
        }
    }

    /// Drops a trailing start produced by a final line break: the file does
    /// not end with an extra empty row.
    mutating func finish(fileSize: Int) {
        if pendingCarriageReturn {
            pendingCarriageReturn = false
            starts.append(fileSize)
        }
        if let last = starts.last, last >= fileSize { starts.removeLast() }
    }
}

/// A CSV or TSV file, indexed by row starts. A 500 MB file is scanned once
/// in pieces; paging then reads only the rows it shows. Sorting and
/// filtering scan the file, under the same two-second limit as everything
/// else, so a sort that cannot finish in time stops with a plain sentence.
public actor CSVTableFile: TableFile {
    let url: URL
    let encoding: CSVEncoding
    let delimiter: Character
    let rowStarts: [Int]
    let fileSize: Int
    let hasHeader: Bool
    let columnList: [TableColumn]
    let tableName: String
    let timeLimitValue: Duration
    /// Deterministic stop for tests: a scan that passes this many rows is
    /// over the limit, whatever the clock says.
    let scanBudget: Int?

    private var closed = false

    init(url: URL, encoding: CSVEncoding, delimiter: Character, rowStarts: [Int], fileSize: Int,
         hasHeader: Bool, columnList: [TableColumn], tableName: String,
         timeLimit: Duration = .seconds(2), scanBudget: Int? = nil) {
        self.url = url
        self.encoding = encoding
        self.delimiter = delimiter
        self.rowStarts = rowStarts
        self.fileSize = fileSize
        self.hasHeader = hasHeader
        self.columnList = columnList
        self.tableName = tableName
        self.timeLimitValue = timeLimit
        self.scanBudget = scanBudget
    }

    public static func open(_ url: URL, timeLimit: Duration = .seconds(2), scanBudget: Int? = nil) async throws -> CSVTableFile {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch { throw TableError.unreadable }
        defer { try? handle.close() }
        let size = Int((try? handle.seekToEnd()) ?? 0)
        guard size > 0 else { throw TableError.empty }
        handle.seek(toFileOffset: 0)
        let head = (try? handle.read(upToCount: 65_536)) ?? Data()
        let encoding = CSVEncoding.detect(head: head)
        let preferred: Character = url.pathExtension.lowercased() == "tsv" ? "\t" : ","
        let sampleText = encoding.decode(head)
        let delimiter = Self.detectDelimiter(sampleText, preferred: preferred)

        handle.seek(toFileOffset: 0)
        let delimiterUnit = delimiter.unicodeScalars.first.map { UInt32($0.value) } ?? 44
        var scanner = RowStartScanner(delimiter: delimiterUnit)
        let unitBytes = encoding.isUTF16 ? 2 : 1
        var offset = 0
        var leftover: UInt8?
        while offset < size {
            try TableError.checkCancelled()
            let piece = (try? handle.read(upToCount: 262_144)) ?? Data()
            guard !piece.isEmpty else { break }
            var bytes = [UInt8](piece)
            var firstByteOffset = offset
            if encoding.isUTF16, let leftover {
                bytes.insert(leftover, at: 0)
                firstByteOffset = offset - 1
            }
            if encoding.isUTF16, bytes.count % 2 == 1 {
                leftover = bytes.removeLast()
            } else {
                leftover = nil
            }
            let units: [UInt32] = encoding.isUTF16
                ? stride(from: 0, to: bytes.count - 1, by: 2).map {
                    let first = UInt32(bytes[$0]), second = UInt32(bytes[$0 + 1])
                    return encoding == .utf16Big ? first << 8 | second : second << 8 | first
                }
                : bytes.map(UInt32.init)
            scanner.feed(units, byteOffsetOfFirstUnit: firstByteOffset, unitBytes: unitBytes)
            offset += piece.count
        }
        scanner.finish(fileSize: size)
        // The scanner records the byte after each line break. Its first
        // "start" is the file's first row, which begins after any mark.
        var starts = scanner.starts
        let bodyStart = encoding.bomLength(in: [UInt8](head))
        if starts.first != bodyStart {
            starts.insert(bodyStart, at: 0)
        }
        if starts.last != nil, starts.last == size { starts.removeLast() }

        let tableName = (url.lastPathComponent as NSString).deletingPathExtension
        let probe = CSVTableFile(url: url, encoding: encoding, delimiter: delimiter, rowStarts: starts,
                                 fileSize: size, hasHeader: false, columnList: [],
                                 tableName: tableName.isEmpty ? "Table" : tableName,
                                 timeLimit: timeLimit, scanBudget: scanBudget)
        let firstRows = try await probe.rawRows(atDataIndices: starts.count > 1 ? [0, 1] : [0])
        let (hasHeader, columns) = Self.headerDecision(firstRows: firstRows)
        return CSVTableFile(url: url, encoding: encoding, delimiter: delimiter, rowStarts: starts,
                            fileSize: size, hasHeader: hasHeader, columnList: columns,
                            tableName: tableName.isEmpty ? "Table" : tableName,
                            timeLimit: timeLimit, scanBudget: scanBudget)
    }

    static func detectDelimiter(_ sample: String, preferred: Character) -> Character {
        let candidates: [Character] = [",", ";", "\t", "|"]
        var best = preferred
        var bestScore = -1
        for candidate in candidates {
            let rows = CSVParser.rows(in: sample, delimiter: candidate, limit: 6)
            guard let first = rows.first, first.count > 1 else { continue }
            let consistent = rows.filter { $0.count == first.count }.count
            let score = first.count * 100 + consistent * 10 - (candidate == preferred ? 0 : 1)
            if score > bestScore { bestScore = score; best = candidate }
        }
        return best
    }

    static func headerDecision(firstRows: [[String]]) -> (hasHeader: Bool, columns: [TableColumn]) {
        guard let first = firstRows.first, !first.isEmpty else { return (false, []) }
        func isNumber(_ value: String) -> Bool {
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && Double(trimmed) != nil
        }
        let names = first.map { $0.trimmingCharacters(in: .whitespaces) }
        let unique = Set(names.map { $0.lowercased() }).count == names.count
        let second = firstRows.count > 1 ? firstRows[1] : []
        let looksLikeHeader = names.allSatisfy { !$0.isEmpty }
            && unique
            && !first.contains(where: isNumber)
            && (firstRows.count == 1 || second.contains(where: isNumber))
        if looksLikeHeader {
            return (true, names.map { TableColumn(name: $0, declaredType: "TEXT") })
        }
        return (false, first.indices.map { TableColumn(name: "Column \($0 + 1)", declaredType: "TEXT") })
    }

    public func close() async { closed = true }

    // MARK: - TableFile

    public func tables() async throws -> [TableInfo] {
        try checkOpen()
        return [TableInfo(name: tableName, columns: columnList, rowCount: Int64(dataRowCount), isView: false, isTooWide: false)]
    }

    public func matchingCount(table: String, filter: TableFilter?) async throws -> Int64 {
        try checkOpen()
        guard table == tableName else { throw TableError.noSuchTable }
        guard let filter else { return Int64(dataRowCount) }
        let column = try columnIndex(filter.column)
        var count = 0
        try scanAll { row in
            if Self.matches(value: column < row.count ? row[column] : "", filter: filter) { count += 1 }
        }
        return Int64(count)
    }

    public func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage {
        try checkOpen()
        guard table == tableName else { throw TableError.noSuchTable }
        if let filter { _ = try columnIndex(filter.column) }
        if let sort { _ = try columnIndex(sort.column) }
        let wanted = max(0, limit)
        if filter == nil, sort == nil {
            let rows = try rawRows(atDataIndices: Array(offset..<min(offset + wanted, dataRowCount)))
            return TablePage(rows: rows.map { cells($0) }, matchingCount: Int64(dataRowCount), offset: offset)
        }
        var matched: [(index: Int, key: String)] = []
        let filterColumn = try filter.map { try columnIndex($0.column) }
        let sortColumn = try sort.map { try columnIndex($0.column) }
        try scanAll { row in
            if let filter, let filterColumn {
                let value = filterColumn < row.count ? row[filterColumn] : ""
                if !Self.matches(value: value, filter: filter) { return }
            }
            let key: String
            if let sortColumn {
                key = sortColumn < row.count ? row[sortColumn] : ""
            } else { key = "" }
            matched.append((currentIndex, key))
        }
        if let sort {
            matched.sort {
                let order = Self.compare($0.key, $1.key)
                return sort.direction == .ascending ? order < 0 : order > 0
            }
        }
        let slice = matched.dropFirst(max(0, offset)).prefix(wanted)
        let rows = try rawRows(atDataIndices: slice.map(\.index))
        return TablePage(rows: rows.map { cells($0) }, matchingCount: Int64(matched.count), offset: offset)
    }

    // MARK: - Scanning

    private var currentIndex = 0
    private var dataRowCount: Int { max(0, rowStarts.count - (hasHeader ? 1 : 0)) }

    private func checkOpen() throws {
        guard !closed else { throw TableError.closed }
        try TableError.checkCancelled()
    }

    private func columnIndex(_ name: String) throws -> Int {
        guard let index = columnList.firstIndex(where: { $0.name == name }) else {
            throw TableError("Context can't find that column.")
        }
        return index
    }

    /// Visits every data row's cells, in order. Stops with the plain
    /// timeout sentence past the time limit or the test scan budget.
    private func scanAll(_ visit: ([String]) throws -> Void) throws {
        let deadline = ContinuousClock.now.advanced(by: timeLimitValue)
        var scanned = 0
        for dataIndex in 0..<dataRowCount {
            if let scanBudget, scanned >= scanBudget { throw TableError.timedOut }
            if scanned % 1_024 == 0 {
                try TableError.checkCancelled()
                if scanBudget == nil, ContinuousClock.now > deadline { throw TableError.timedOut }
            }
            currentIndex = dataIndex
            let row = try rawRow(dataIndex: dataIndex)
            try visit(row)
            scanned += 1
        }
    }

    func rawRows(atDataIndices indices: [Int]) throws -> [[String]] {
        try indices.map { try rawRow(dataIndex: $0) }
    }

    private func rawRow(dataIndex: Int) throws -> [String] {
        let rowIndex = dataIndex + (hasHeader ? 1 : 0)
        guard rowStarts.indices.contains(rowIndex) else { return [] }
        let start = rowStarts[rowIndex]
        let end = rowIndex + 1 < rowStarts.count ? rowStarts[rowIndex + 1] : fileSize
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        handle.seek(toFileOffset: UInt64(max(0, start)))
        let data = try handle.read(upToCount: max(0, end - start)) ?? Data()
        let text = encoding.decode(data)
        let parsed = CSVParser.rows(in: text, delimiter: delimiter)
        return parsed.first ?? []
    }

    private func cells(_ raw: [String]) -> [TableCell] {
        columnList.indices.map { index in
            guard index < raw.count else { return .null }
            return TableCell.truncated(raw[index])
        }
    }

    static func matches(value: String, filter: TableFilter) -> Bool {
        switch filter.op {
        case .contains:
            return value.lowercased().contains(filter.value.lowercased())
        case .isEqual:
            if let left = Double(value.trimmingCharacters(in: .whitespaces)),
               let right = Double(filter.value.trimmingCharacters(in: .whitespaces)) {
                return left == right
            }
            return value == filter.value
        case .greaterThan:
            return compare(value, filter.value) > 0
        case .lessThan:
            return compare(value, filter.value) < 0
        }
    }

    static func compare(_ lhs: String, _ rhs: String) -> Int {
        let leftNumber = Double(lhs.trimmingCharacters(in: .whitespaces))
        let rightNumber = Double(rhs.trimmingCharacters(in: .whitespaces))
        if let leftNumber, let rightNumber, leftNumber != rightNumber {
            return leftNumber < rightNumber ? -1 : 1
        }
        if lhs == rhs { return 0 }
        return lhs < rhs ? -1 : 1
    }
}

/// The AI-facing reader for CSV and TSV: the table's name, columns, row
/// count and at most five sample rows, each table, column and the samples
/// as its own passage. The file is indexed, never loaded whole.
public struct CSVReader: DocumentReader {
    public init() {}

    public var formats: Set<DocumentFormat> { [.csv, .tsv] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        let tableFile: CSVTableFile
        do { tableFile = try await CSVTableFile.open(file.url) }
        catch { throw error is TableError ? DocumentError.unreadable : DocumentError.unreadable }
        let tables = try await tableFile.tables()
        guard let table = tables.first else {
            return [Passage(id: Passage.id("t", 1, 1), text: "This file has no rows.", place: "Table")]
        }
        var passages: [Passage] = []
        passages.append(Passage(
            id: Passage.id("t", 1, 1),
            text: "Table \(table.name): \(table.rowCount ?? 0) rows, \(table.columns.count) columns.",
            place: "Table \(table.name)"))
        for (index, column) in table.columns.enumerated() {
            passages.append(Passage(
                id: Passage.id("t", 1, index + 2),
                text: "Column \(column.name) (\(column.declaredType)) in \(table.name).",
                place: "\(table.name), column \(column.name)"))
        }
        let sample = try await tableFile.page(table: table.name, offset: 0, limit: 5, sort: nil, filter: nil)
        let lines = sample.rows.map { row in
            zip(table.columns, row).map { "\($0.name): \($1.displayText)" }.joined(separator: "; ")
        }
        passages.append(Passage(
            id: Passage.id("t", 1, table.columns.count + 2),
            text: lines.isEmpty ? "No sample rows in \(table.name)." : "Sample rows from \(table.name):\n" + lines.joined(separator: "\n"),
            place: "\(table.name), sample rows"))
        return passages
    }
}
