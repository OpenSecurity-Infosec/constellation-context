import ContextDomain
import Foundation

/// How the bytes of a delimited file are read: UTF-16 with a mark, UTF-8, or
/// Latin-1 when the start of the file (up to 1 MB) isn't valid UTF-8. A cell
/// further on that isn't valid UTF-8 is read as Latin-1 on its own.
enum CSVEncoding: Equatable {
    case utf8, latin1, utf16Little, utf16Big

    static let sampleSize = 1_048_576

    var unitSize: Int { self == .utf16Little || self == .utf16Big ? 2 : 1 }

    /// The encoding, and how many bytes the mark at the start takes.
    static func detect(_ sample: [UInt8], isWhole: Bool) -> (encoding: CSVEncoding, mark: Int) {
        if sample.starts(with: [0xEF, 0xBB, 0xBF]) { return (.utf8, 3) }
        if sample.starts(with: [0xFF, 0xFE]) { return (.utf16Little, 2) }
        if sample.starts(with: [0xFE, 0xFF]) { return (.utf16Big, 2) }
        // Only a sample cut from a longer file can end inside a character.
        for cut in 0...(isWhole ? 0 : min(3, sample.count)) where isUTF8(sample[..<(sample.count - cut)]) { return (.utf8, 0) }
        return (.latin1, 0)
    }

    static func isUTF8(_ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.allSatisfy { $0 < 0x80 } || String(validating: bytes, as: UTF8.self) != nil
    }

    /// `isCut` means the end may be missing part of a character.
    func decode(_ bytes: ArraySlice<UInt8>, isCut: Bool = false) -> String {
        switch self {
        case .latin1: return String(bytes: bytes, encoding: .isoLatin1) ?? ""
        case .utf8:
            for cut in 0...(isCut ? min(3, bytes.count) : 0) {
                if let text = String(validating: bytes.dropLast(cut), as: UTF8.self) { return text }
            }
            return String(bytes: bytes, encoding: .isoLatin1) ?? ""
        case .utf16Little, .utf16Big:
            let first = self == .utf16Big ? 0 : 1
            var units = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map {
                UInt16(bytes[$0 + first]) << 8 | UInt16(bytes[$0 + 1 - first])
            }
            if isCut, let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
            return String(decoding: units, as: UTF16.self)
        }
    }
}

/// The cells of one row as they are in the file, without their quotes. Only
/// the columns asked for are kept, each up to its own limit.
struct CSVRow {
    /// Bytes kept per column. Columns past the end are skipped.
    var limits: [Int]
    private(set) var bytes: [UInt8] = []
    private(set) var ends: [Int] = []
    private(set) var cut: [Bool] = []
    /// Cells in the row, kept or not.
    private(set) var count = 0
    private var room = 0
    private var isCut = false

    init(limits: [Int] = []) {
        self.limits = limits
    }

    mutating func start() {
        bytes.removeAll(keepingCapacity: true)
        ends.removeAll(keepingCapacity: true)
        cut.removeAll(keepingCapacity: true)
        count = 0
        room = limits.first ?? 0
        isCut = false
    }

    @inline(__always) mutating func add(_ run: UnsafeRawBufferPointer) {
        guard room > 0 else {
            if !run.isEmpty { isCut = true }
            return
        }
        if run.count > room { isCut = true }
        bytes.append(contentsOf: run.prefix(room))
        room -= min(room, run.count)
    }

    @inline(__always) mutating func endCell() {
        if count < limits.count {
            ends.append(bytes.count)
            cut.append(isCut)
        }
        count += 1
        room = count < limits.count ? limits[count] : 0
        isCut = false
    }

    func cell(_ column: Int) -> ArraySlice<UInt8> {
        guard ends.indices.contains(column) else { return [] }
        return bytes[(column == 0 ? 0 : ends[column - 1])..<ends[column]]
    }
}

/// Reads delimited text forward, a row at a time, in pieces. This is the only
/// place that knows the rules, so finding rows and showing them always agree:
/// a quote opens only at the start of a cell, a doubled quote inside quotes is
/// one quote, a line break inside quotes belongs to the cell, and CR, LF and
/// CRLF each end a row. Nothing is evaluated: a cell with `=1+1` stays text.
struct CSVWalker {
    enum Step: Equatable {
        case row, end
        /// This quote is never closed. The row was not finished.
        case openQuote(at: Int)
    }

    /// Fills the buffer from an offset and says how much it got.
    typealias Read = (Int, UnsafeMutableRawBufferPointer) throws -> Int

    private final class Buffer {
        let memory: UnsafeMutableRawBufferPointer
        init(_ size: Int) { memory = .allocate(byteCount: size, alignment: 2) }
        deinit { memory.deallocate() }
    }

    static let pieceSize = 262_144

    private let read: Read
    private let end: Int
    private let unitSize: Int
    private let swaps: Bool
    private let delimiter: UInt16
    private let buffer: Buffer
    private var bufferStart = 0
    private var bufferCount = 0
    /// Where the next unit is.
    private(set) var position: Int
    /// A quote that is plain text because it is never closed. One is enough:
    /// it is unclosed only if every later run of quotes is even, and then each
    /// of those opens and closes within itself.
    var plainQuote: Int?

    init(encoding: CSVEncoding, delimiter: UInt8, start: Int, end: Int, plainQuote: Int? = nil,
         pieceSize: Int = CSVWalker.pieceSize, read: @escaping Read) {
        self.read = read
        unitSize = encoding.unitSize
        self.end = start + (end - start) / unitSize * unitSize
        swaps = encoding == .utf16Big
        self.delimiter = UInt16(delimiter)
        self.plainQuote = plainQuote
        buffer = Buffer(max(2, min(pieceSize, end - start) + 1) / 2 * 2)
        position = start
    }

    mutating func move(to offset: Int) {
        position = offset
        if offset < bufferStart || offset > bufferStart + bufferCount { bufferCount = 0 }
    }

    @inline(__always) private func unit(_ at: Int) -> UInt16 {
        guard unitSize == 2 else { return UInt16(buffer.memory[at]) }
        let value = UInt16(buffer.memory[at]) | UInt16(buffer.memory[at + 1]) << 8
        return swaps ? value.byteSwapped : value
    }

    /// The next unit, or nil at the end.
    @inline(__always) private mutating func peek() throws -> UInt16? {
        if position >= bufferStart + bufferCount || position < bufferStart {
            guard position < end else { return nil }
            try fill()
        }
        return unit(position - bufferStart)
    }

    private mutating func fill() throws {
        let wanted = min(buffer.memory.count, end - position)
        let got = try read(position, UnsafeMutableRawBufferPointer(rebasing: buffer.memory[..<wanted]))
        guard got == wanted else { throw TableError.fileChanged }
        bufferStart = position
        bufferCount = got
    }

    /// Adds everything up to the next of these units to the cell.
    @inline(__always) private mutating func addRun(
        to row: inout CSVRow, until first: UInt16, _ second: UInt16, _ third: UInt16
    ) {
        let from = position - bufferStart
        var at = from
        while at < bufferCount {
            let next = unit(at)
            if next == first || next == second || next == third { break }
            at += unitSize
        }
        row.add(UnsafeRawBufferPointer(rebasing: buffer.memory[from..<at]))
        position += at - from
    }

    mutating func next(into row: inout CSVRow) throws -> Step {
        guard position < end else { return .end }
        row.start()
        let quote: UInt16 = 34, lineFeed: UInt16 = 10, carriageReturn: UInt16 = 13
        while true {
            if try peek() == quote, position != plainQuote {
                let opening = position
                position += unitSize
                while true {
                    guard let next = try peek() else { return .openQuote(at: opening) }
                    guard next == quote else {
                        addRun(to: &row, until: quote, quote, quote)
                        continue
                    }
                    position += unitSize
                    guard try peek() == quote else { break }
                    let at = position - bufferStart
                    row.add(UnsafeRawBufferPointer(rebasing: buffer.memory[at..<(at + unitSize)]))
                    position += unitSize
                }
            }
            while let next = try peek() {
                if next == delimiter { break }
                if next == lineFeed || next == carriageReturn {
                    row.endCell()
                    position += unitSize
                    if next == carriageReturn, try peek() == lineFeed { position += unitSize }
                    return .row
                }
                addRun(to: &row, until: delimiter, lineFeed, carriageReturn)
            }
            row.endCell()
            guard position < end else { return .row }
            position += unitSize // the delimiter
        }
    }
}

/// Where the rows of a file are, found in one pass. Only every `stride`th row
/// is noted, and the stride doubles when the list gets long, so a file of any
/// length needs at most a few megabytes.
struct CSVLayout: Sendable {
    let encoding: CSVEncoding
    let delimiter: UInt8
    let start: Int
    let end: Int
    private(set) var plainQuote: Int?
    private(set) var rowCount = 0
    /// Cells in the widest row.
    private(set) var width = 0
    private var stride = 16
    private var starts: [Int] = []
    private static let mostStarts = 500_000

    init(encoding: CSVEncoding, delimiter: UInt8, start: Int, end: Int, read: @escaping CSVWalker.Read) throws {
        self.encoding = encoding
        self.delimiter = delimiter
        self.start = start
        self.end = end
        var walker = CSVWalker(encoding: encoding, delimiter: delimiter, start: start, end: end, read: read)
        var row = CSVRow()
        while true {
            let rowStart = walker.position
            switch try walker.next(into: &row) {
            case .end: return
            case .openQuote(let quote):
                plainQuote = quote
                walker.plainQuote = quote
                walker.move(to: rowStart)
            case .row:
                if rowCount % stride == 0 {
                    starts.append(rowStart)
                    if starts.count > Self.mostStarts {
                        starts = Swift.stride(from: 0, to: starts.count, by: 2).map { starts[$0] }
                        stride *= 2
                    }
                }
                rowCount += 1
                width = max(width, row.count)
            }
        }
    }

    /// A walker standing at the start of a row.
    func walker(atRow index: Int, read: @escaping CSVWalker.Read) throws -> CSVWalker {
        let note = index / stride
        let from = starts.indices.contains(note) ? starts[note] : end
        var walker = walker(at: from, read: read)
        var row = CSVRow()
        for _ in 0..<(index % stride) { _ = try walker.next(into: &row) }
        return walker
    }

    func walker(at offset: Int, pieceSize: Int = CSVWalker.pieceSize, read: @escaping CSVWalker.Read) -> CSVWalker {
        var walker = CSVWalker(encoding: encoding, delimiter: delimiter, start: start, end: end,
                               plainQuote: plainQuote, pieceSize: pieceSize, read: read)
        walker.move(to: offset)
        return walker
    }
}

/// A CSV or TSV file. It is read once to find its rows; after that, showing
/// rows reads only those, and filtering, sorting and counting read it through
/// once more in pieces, within the time limit. One handle stays open, and
/// every call first checks that the file is still the one that was opened.
public actor CSVTableFile: TableFile {
    private let source: TableSource
    private let queue: DispatchSerialQueue
    nonisolated let layout: CSVLayout
    nonisolated let hasHeader: Bool
    private let columns: [TableColumn]
    private let name: String
    private let timeLimit: Duration
    private var closed = false
    /// The rows of the last complete filter or sort, so paging through them
    /// doesn't start over.
    private var ordered: (filter: TableFilter?, sort: TableSort?, rows: [Int])?

    /// Kept of one cell: enough for what is shown, sorted by, or searched.
    private static let shownBytes = 8_192
    private static let sortedBytes = 512
    private static let searchedBytes = 1_048_576
    private static let mostSorted = 2_000_000
    private static let mostSortText = 64 * 1_048_576

    /// Its own thread, as for a database.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public static func open(_ url: URL, timeLimit: Duration = .seconds(2)) async throws -> CSVTableFile {
        let queue = TableQueue.make()
        return try await TableQueue.run(on: queue) { try open(url, timeLimit: timeLimit, queue: queue) }
    }

    private static func open(_ url: URL, timeLimit: Duration, queue: DispatchSerialQueue) throws -> CSVTableFile {
        let source = try TableSource(url)
        let size = source.version.size
        guard size > 0 else { throw TableError.empty }
        let sample = try source.bytes(at: 0, count: min(size, CSVEncoding.sampleSize))
        let (encoding, mark) = CSVEncoding.detect(sample, isWhole: sample.count == size)
        let delimiter = try Self.guessDelimiter(
            Array(sample.prefix(65_536)), isWhole: size <= 65_536, encoding: encoding, start: mark,
            prefersTabs: url.pathExtension.lowercased() == "tsv")
        let layout = try CSVLayout(encoding: encoding, delimiter: delimiter, start: mark, end: size) { offset, buffer in
            try TableError.checkCancelled()
            return try source.read(at: offset, into: buffer)
        }
        try source.checkUnchanged()
        return try CSVTableFile(queue: queue, source: source, layout: layout, name: url.deletingPathExtension().lastPathComponent, timeLimit: timeLimit)
    }

    private init(queue: DispatchSerialQueue, source: TableSource, layout: CSVLayout, name: String, timeLimit: Duration) throws {
        self.queue = queue
        self.source = source
        self.layout = layout
        self.name = name.isEmpty ? "Table" : name
        self.timeLimit = timeLimit
        let shown = min(layout.width, TableShape.mostColumns)
        var row = CSVRow(limits: Array(repeating: Self.shownBytes, count: shown))
        var walker = layout.walker(at: layout.start) { try source.read(at: $0, into: $1) }
        _ = try walker.next(into: &row)
        let first = (0..<min(row.count, shown)).map { layout.encoding.decode(row.cell($0), isCut: row.cut[$0]) }
        hasHeader = layout.rowCount > 0 && Self.isHeader(first)
        columns = Self.columns(first: hasHeader ? first : [], count: shown)
    }

    /// The first row names the columns when its cells are all different, not
    /// empty and not numbers.
    static func isHeader(_ cells: [String]) -> Bool {
        let names = cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return !names.isEmpty && Set(names).count == names.count
            && names.allSatisfy { !$0.isEmpty && PlainNumber($0) == nil && Double($0) == nil }
    }

    /// Names are what sorting and filtering go by, so each is made different.
    private static func columns(first: [String], count: Int) -> [TableColumn] {
        var used: Set<String> = []
        return (0..<count).map { index in
            let base = index < first.count
                ? String(first[index].trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) : "Column \(index + 1)"
            var name = base, number = 2
            while !used.insert(name).inserted {
                name = "\(base) (\(number))"
                number += 1
            }
            return TableColumn(name: name)
        }
    }

    /// The separator that splits the first rows most evenly. When two are as
    /// even, the one that is rarer in ordinary text wins: a comma can sit in
    /// every row of a file split by semicolons (`1,5;2,5`), hardly the reverse.
    static func guessDelimiter(_ sample: [UInt8], isWhole: Bool, encoding: CSVEncoding, start: Int, prefersTabs: Bool) throws -> UInt8 {
        let tab: UInt8 = 9, comma: UInt8 = 44
        var best = prefersTabs ? tab : comma
        var bestScore = 0.0
        for candidate in [tab, 124, 59, comma] {
            var walker = CSVWalker(encoding: encoding, delimiter: candidate, start: min(start, sample.count), end: sample.count) { offset, buffer in
                sample.withUnsafeBytes { buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[offset..<(offset + buffer.count)])) }
                return buffer.count
            }
            var row = CSVRow()
            var counts: [Int] = []
            while counts.count < 50 {
                let rowStart = walker.position
                let step = try walker.next(into: &row)
                if case .openQuote(let quote) = step, isWhole {
                    walker.plainQuote = quote
                    walker.move(to: rowStart)
                    continue
                }
                guard step == .row else { break }
                // The sample ended inside this row.
                if !isWhole, walker.position >= sample.count - 1, !counts.isEmpty { break }
                if walker.position - rowStart > 2 * encoding.unitSize || row.count > 1 { counts.append(row.count) }
            }
            let split = Dictionary(grouping: counts.filter { $0 > 1 }, by: { $0 }).mapValues(\.count)
            guard let most = split.values.max() else { continue }
            if prefersTabs, candidate == tab, most * 2 >= counts.count { return tab }
            var score = Double(most) / Double(counts.count)
            // One row alone says nothing about evenness: take the one that splits it most.
            if counts.count == 1, candidate != comma { score = 0.5 + Double(counts[0]) / 1e6 }
            if counts.count == 1, candidate == comma { score = 0.5 + Double(counts[0]) / 1e6 + 1e-7 }
            if score > bestScore { (best, bestScore) = (candidate, score) }
        }
        return best
    }

    // MARK: - TableFile

    public func tables() async throws -> [TableInfo] {
        try serve { [TableInfo(name: name)] }
    }

    public func shape(of table: String) async throws -> TableShape {
        try serve {
            try checkName(table)
            return TableShape(columns: columns, columnCount: layout.width)
        }
    }

    public func count(table: String, filter: TableFilter?) async throws -> TableCount {
        try serve {
            try checkName(table)
            guard let filter else { return .exact(Int64(dataRows)) }
            if let ordered, ordered.filter == filter { return .exact(Int64(ordered.rows.count)) }
            var rows: [Int] = []
            var found = 0
            let test = try test(filter)
            do {
                try scan(limits: test.limits) { row, start in
                    guard test.matches(row) else { return true }
                    found += 1
                    if found <= Self.mostSorted { rows.append(start) }
                    return true
                }
            } catch let error as TableError where error == .timedOut { return .moreThan(Int64(found)) }
            if found == rows.count { ordered = (filter, nil, rows) }
            return .exact(Int64(found))
        }
    }

    public func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage {
        try serve {
            try checkName(table)
            let first = max(0, offset), most = max(0, min(limit, 1_000))
            guard filter != nil || sort != nil else {
                guard first < dataRows else { return TablePage(rows: [], offset: first) }
                var walker = try layout.walker(atRow: first + (hasHeader ? 1 : 0), read: timedRead())
                var row = shownRow()
                return TablePage(rows: try (0..<min(most, dataRows - first)).map { _ in
                    _ = try walker.next(into: &row)
                    return cells(row)
                }, offset: first)
            }
            let starts = try matchingRows(filter: filter, sort: sort, first: first, most: most)
            var row = shownRow()
            let read = timedRead()
            return TablePage(rows: try starts.map { start in
                // These rows can be anywhere, so read a little at a time.
                var walker = layout.walker(at: start, pieceSize: 16_384, read: read)
                _ = try walker.next(into: &row)
                return cells(row)
            }, offset: first)
        }
    }

    public func close() async {
        closed = true
        ordered = nil
    }

    // MARK: - Reading

    private var dataRows: Int { max(0, layout.rowCount - (hasHeader ? 1 : 0)) }

    private func serve<T>(_ body: () throws -> T) throws -> T {
        guard !closed else { throw TableError.closed }
        try TableError.checkCancelled()
        try source.checkUnchanged()
        let result = try body()
        try source.checkUnchanged()
        return result
    }

    private func checkName(_ table: String) throws {
        guard table == name else { throw TableError.noSuchTable }
    }

    /// Reads from the file, and stops when the time is up or the task is
    /// cancelled. Every piece passes here, so a row of any length does too.
    private func timedRead() -> CSVWalker.Read {
        let deadline = ContinuousClock.now.advanced(by: timeLimit)
        let source = source
        return { offset, buffer in
            try TableError.checkCancelled()
            guard ContinuousClock.now < deadline else { throw TableError.timedOut }
            return try source.read(at: offset, into: buffer)
        }
    }

    private func shownRow() -> CSVRow {
        CSVRow(limits: Array(repeating: Self.shownBytes, count: columns.count))
    }

    private func cells(_ row: CSVRow) -> [TableCell] {
        columns.indices.map { index in
            guard index < row.count else { return .null }
            return .shortened(layout.encoding.decode(row.cell(index), isCut: row.cut[index]), isCut: row.cut[index])
        }
    }

    /// Visits every data row until `visit` returns false.
    private func scan(limits: [Int], _ visit: (CSVRow, Int) throws -> Bool) throws {
        var walker = layout.walker(at: layout.start, read: timedRead())
        var row = CSVRow(limits: limits)
        if hasHeader { _ = try walker.next(into: &row) }
        while true {
            let start = walker.position
            guard try walker.next(into: &row) == .row, try visit(row, start) else { return }
        }
    }

    private func column(_ name: String) throws -> Int {
        guard let index = columns.firstIndex(where: { $0.name == name }) else { throw TableError.noSuchColumn }
        return index
    }

    private func matchingRows(filter: TableFilter?, sort: TableSort?, first: Int, most: Int) throws -> [Int] {
        if let ordered, ordered.filter == filter, ordered.sort == sort { return Array(ordered.rows.dropFirst(first).prefix(most)) }
        let test = try filter.map { try self.test($0) }
        guard let sort else {
            var rows: [Int] = []
            var skipped = 0
            try scan(limits: test?.limits ?? []) { row, start in
                guard test?.matches(row) ?? true else { return true }
                if skipped < first { skipped += 1 } else { rows.append(start) }
                return rows.count < most
            }
            return rows
        }
        let sortColumn = try column(sort.column)
        var limits = test?.limits ?? []
        while limits.count <= sortColumn { limits.append(0) }
        limits[sortColumn] = max(limits[sortColumn], Self.sortedBytes)
        var keys = CSVSortKeys(encoding: layout.encoding)
        try scan(limits: limits) { row, start in
            guard test?.matches(row) ?? true else { return true }
            keys.add(row.cell(sortColumn).prefix(Self.sortedBytes), row: start)
            guard keys.count <= Self.mostSorted, keys.textSize <= Self.mostSortText else { throw TableError.tooManyToSort }
            return true
        }
        let deadline = ContinuousClock.now.advanced(by: timeLimit)
        let rows = try keys.sorted(descending: sort.direction == .descending) {
            try TableError.checkCancelled()
            guard ContinuousClock.now < deadline else { throw TableError.timedOut }
        }
        ordered = (filter, sort, rows)
        return Array(rows.dropFirst(first).prefix(most))
    }

    // MARK: - Filtering

    private struct Test {
        let limits: [Int]
        let matches: (CSVRow) -> Bool
    }

    private func test(_ filter: TableFilter) throws -> Test {
        let column = try column(filter.column)
        guard filter.value.count <= TableFilter.longestValue else { throw TableError.filterTooLong }
        var limits = Array(repeating: 0, count: column + 1)
        limits[column] = Self.searchedBytes
        let encoding = layout.encoding
        let matches = Self.matcher(filter)
        return Test(limits: limits) { matches(encoding.utf8($0.cell(column))) }
    }

    static func matcher(_ filter: TableFilter) -> (ArraySlice<UInt8>) -> Bool {
        let wanted = Array(filter.value.utf8)
        let number = PlainNumber(filter.value)
        switch filter.op {
        case .contains:
            guard !wanted.isEmpty else { return { _ in true } }
            func lower(_ byte: UInt8) -> UInt8 { byte &- 65 < 26 ? byte | 32 : byte }
            guard wanted.allSatisfy({ $0 < 0x80 }) else {
                let text = filter.value.lowercased()
                return { String(decoding: $0, as: UTF8.self).lowercased().contains(text) }
            }
            let needle = wanted.map(lower)
            return { cell in
                cell.withUnsafeBufferPointer { cell in
                    guard cell.count >= needle.count else { return false }
                    return needle.withUnsafeBufferPointer { needle in
                        let first = needle[0]
                        for start in 0...(cell.count - needle.count) where lower(cell[start]) == first {
                            var at = 1
                            while at < needle.count, lower(cell[start + at]) == needle[at] { at += 1 }
                            if at == needle.count { return true }
                        }
                        return false
                    }
                }
            }
        case .isEqual:
            return { cell in
                if cell.elementsEqual(wanted) { return true }
                guard let number, number.isExact, let other = PlainNumber(bytes: cell) else { return false }
                return other.isExact && other.value == number.value
            }
        case .greaterThan, .lessThan:
            let isMore = filter.op == .greaterThan
            return { cell in
                guard !cell.isEmpty else { return false }
                let other = PlainNumber(bytes: cell)
                if let number {
                    guard let other else { return false }
                    return isMore ? other.value > number.value : other.value < number.value
                }
                guard other == nil else { return false }
                return isMore ? wanted.lexicographicallyPrecedes(cell) : cell.lexicographicallyPrecedes(wanted)
            }
        }
    }
}

extension CSVEncoding {
    /// The same text as UTF-8 bytes, without a copy when it already is.
    func utf8(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        if unitSize == 1, bytes.allSatisfy({ $0 < 0x80 }) { return bytes }
        if self == .utf8, String(validating: bytes, as: UTF8.self) != nil { return bytes }
        return Array(decode(bytes, isCut: true).utf8)[...]
    }
}

/// What rows are sorted by, kept small. One order for every pair of cells:
/// empty, then plain numbers by value, then text by its bytes. Equal cells
/// stay in the order of the file.
struct CSVSortKeys {
    private enum Kind: UInt8 { case empty, number, text }

    private struct Key {
        let row: Int
        let number: Double
        let start: Int
        let length: Int32
        let kind: Kind
    }

    let encoding: CSVEncoding
    private var keys: [Key] = []
    private var text: [UInt8] = []

    init(encoding: CSVEncoding) {
        self.encoding = encoding
    }

    var count: Int { keys.count }
    var textSize: Int { text.count }

    mutating func add(_ cell: ArraySlice<UInt8>, row: Int) {
        let value = encoding.utf8(cell)
        if value.allSatisfy({ $0 == 32 }) {
            keys.append(Key(row: row, number: 0, start: 0, length: 0, kind: .empty))
        } else if let number = PlainNumber(bytes: value) {
            keys.append(Key(row: row, number: number.value, start: 0, length: 0, kind: .number))
        } else {
            keys.append(Key(row: row, number: 0, start: text.count, length: Int32(value.count), kind: .text))
            text.append(contentsOf: value)
        }
    }

    /// `check` is asked now and then, and stops the sorting by throwing.
    func sorted(descending: Bool, check: () throws -> Void) throws -> [Int] {
        var steps = 0
        return try text.withUnsafeBytes { text in
            try keys.sorted { left, right in
                steps += 1
                if steps % 16_384 == 0 { try check() }
                let order = Self.compare(left, right, text)
                return order == 0 ? left.row < right.row : (order < 0) != descending
            }.map(\.row)
        }
    }

    private static func compare(_ left: Key, _ right: Key, _ text: UnsafeRawBufferPointer) -> Int {
        if left.kind != right.kind { return Int(left.kind.rawValue) - Int(right.kind.rawValue) }
        switch left.kind {
        case .empty: return 0
        case .number: return left.number == right.number ? 0 : left.number < right.number ? -1 : 1
        case .text:
            guard let base = text.baseAddress else { return 0 }
            let order = memcmp(base + left.start, base + right.start, Int(min(left.length, right.length)))
            return order == 0 ? Int(left.length) - Int(right.length) : Int(order)
        }
    }
}

/// The table's name, columns, row count and a few sample rows, within
/// `TablePassages`' limits.
public struct CSVReader: DocumentReader {
    private let limits: TablePassages.Limits
    public init() { self.init(limits: .init()) }
    /// For tests, where a busy Mac must not trip a time limit.
    init(limits: TablePassages.Limits) { self.limits = limits }

    public var formats: Set<DocumentFormat> { [.csv, .tsv] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        try await TablePassages.read(largest: file.size, limits: limits) { try await CSVTableFile.open(file.url, timeLimit: limits.query) }
    }
}
