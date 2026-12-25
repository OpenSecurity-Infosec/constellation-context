import ContextDomain
import Darwin
import Foundation

/// One column of a table file. `declaredType` is the type the file itself
/// declared (SQLite); it is empty for CSV, where every cell is text.
public struct TableColumn: Sendable, Equatable {
    public let name: String
    public let declaredType: String

    public init(name: String, declaredType: String = "") {
        self.name = name
        self.declaredType = declaredType
    }

    public var shownName: String { TableNames.shown(name) }

    public var isNumericType: Bool {
        let type = declaredType.uppercased()
        return ["INT", "REAL", "FLOA", "DOUB", "NUM", "DEC"].contains { type.contains($0) }
    }
}

/// One table in the file. Cheap to list: nothing in it was read or counted.
public struct TableInfo: Sendable, Equatable {
    public let name: String
    /// True for a view, whose rows are computed rather than stored.
    public let isView: Bool
    /// Set when the table is only named because it can't be shown.
    public let problem: TableError?

    public init(name: String, isView: Bool = false, problem: TableError? = nil) {
        self.name = name
        self.isView = isView
        self.problem = problem
    }
}

extension TableInfo {
    public var shownName: String { TableNames.shown(name) }
}

/// Names in a file can hold characters that can't be seen, or that turn the
/// direction of the words around them, so that one name passes for another.
public enum TableNames {
    static let longest = 200

    /// The name for people and AIs: `�` stands for each such character, a
    /// line break or tab is a space, and a very long name is cut.
    public static func shown(_ name: String) -> String {
        let scalars = name.unicodeScalars
        let end = scalars.index(scalars.startIndex, offsetBy: longest, limitedBy: scalars.endIndex) ?? scalars.endIndex
        var shown = String.UnicodeScalarView()
        for scalar in scalars[..<end] {
            switch scalar.properties.generalCategory {
            case _ where "\n\r\t".unicodeScalars.contains(scalar): shown.append(" ")
            case .control, .format, .lineSeparator, .paragraphSeparator: shown.append("\u{FFFD}")
            // Others that are never drawn. The marks that choose a picture's
            // style stay: they belong to the emoji before them.
            case _ where scalar.properties.isDefaultIgnorableCodePoint && !(0xFE00...0xFE0F).contains(scalar.value): shown.append("\u{FFFD}")
            default: shown.append(scalar)
            }
        }
        return String(shown) + (end < scalars.endIndex ? "…" : "")
    }
}

/// A table's columns: the first ones, and how many there are in all.
public struct TableShape: Sendable, Equatable {
    public let columns: [TableColumn]
    public let columnCount: Int

    public init(columns: [TableColumn], columnCount: Int? = nil) {
        self.columns = columns
        self.columnCount = columnCount ?? columns.count
    }

    public static let mostColumns = 512
}

/// How many rows there are. Counting stops at the time limit, so a big or
/// slow table can give only a lower bound.
public enum TableCount: Sendable, Equatable {
    case exact(Int64)
    case moreThan(Int64)

    public var words: String {
        switch self {
        case .exact(1): "1 row"
        case .exact(let count): "\(count.formatted()) rows"
        case .moreThan(0): "an unknown number of rows"
        case .moreThan(let count): "more than \(count.formatted()) rows"
        }
    }
}

/// One cell, already cut down for display. A blob is only its size; a long
/// text carries the words "… (truncated)" at its end.
public enum TableCell: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(byteCount: Int)
    /// Context's own words in place of a value it did not load.
    case note(String)

    /// How much of a text cell is shown before it is cut.
    public static let displayLimit = 1_000
    static let cutMark = "… (truncated)"

    public var displayText: String {
        switch self {
        case .null: ""
        case .int(let value): String(value)
        case .double(let value): Self.format(value)
        case .text(let value), .note(let value): value
        case .blob(let count): "Blob, \(count.formatted()) bytes"
        }
    }

    /// For the pasteboard, as spreadsheets write it: a cell with a tab, line
    /// break or quote goes in quotes. Text a spreadsheet would run as a
    /// formula gets a leading apostrophe; a plain number or a phone number
    /// does not.
    public var copyText: String {
        var text = displayText
        if case .text = self, let first = text.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first),
           PlainNumber(text) == nil,
           !(first == "+" && text.unicodeScalars.dropFirst().allSatisfy { "0123456789 ().-".unicodeScalars.contains($0) }) {
            text = "'" + text
        }
        guard text.unicodeScalars.contains(where: { "\t\n\r\"".unicodeScalars.contains($0) }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }

    /// Cuts a text cell for display and says so. `isCut` means the text was
    /// already shortened while it was read.
    static func shortened(_ value: String, isCut: Bool = false) -> TableCell {
        let end = value.index(value.startIndex, offsetBy: displayLimit, limitedBy: value.endIndex) ?? value.endIndex
        guard isCut || end < value.endIndex else { return .text(value) }
        return .text(value[..<end] + cutMark)
    }
}

/// A number written the ordinary way: `18`, `-3.5`, `1.2e-5`. Codes such as
/// `02134`, `+1`, `0x10` and `NaN` are text, so they are never changed.
struct PlainNumber: Equatable {
    let value: Double
    /// False when written with an exponent or with too many digits for a
    /// Double to hold them all.
    let isExact: Bool

    init?(_ text: some StringProtocol) {
        var copy = String(text)
        guard let number = copy.withUTF8({ PlainNumber(bytes: $0) }) else { return nil }
        self = number
    }

    init?(bytes: some RandomAccessCollection<UInt8>) {
        var rest = bytes[...]
        while rest.first == 32 { rest = rest.dropFirst() }
        while rest.last == 32 { rest = rest.dropLast() }
        guard !rest.isEmpty, rest.count <= 40 else { return nil }
        let whole = rest
        func isDigit(_ byte: UInt8?) -> Bool { byte.map { (48...57).contains($0) } ?? false }
        if rest.first == 45 { rest = rest.dropFirst() }
        guard isDigit(rest.first) else { return nil }
        let startsWithZero = rest.first == 48
        var digits = 0
        while isDigit(rest.first) { rest = rest.dropFirst(); digits += 1 }
        guard !startsWithZero || digits == 1 else { return nil }
        if rest.first == 46 {
            rest = rest.dropFirst()
            guard isDigit(rest.first) else { return nil }
            while isDigit(rest.first) { rest = rest.dropFirst(); digits += 1 }
        }
        var exact = digits <= 15
        if rest.first == 101 || rest.first == 69 {
            exact = false
            rest = rest.dropFirst()
            if rest.first == 45 || rest.first == 43 { rest = rest.dropFirst() }
            guard isDigit(rest.first) else { return nil }
            while isDigit(rest.first) { rest = rest.dropFirst() }
        }
        guard rest.isEmpty, let value = Double(String(decoding: whole, as: UTF8.self)), value.isFinite else { return nil }
        self.value = value
        isExact = exact
    }
}

public enum TableSortDirection: String, Sendable, Equatable, CaseIterable {
    case ascending, descending
}

public struct TableSort: Sendable, Equatable {
    public let column: String
    public let direction: TableSortDirection

    public init(column: String, direction: TableSortDirection) {
        self.column = column
        self.direction = direction
    }
}

public enum TableFilterOperator: String, Sendable, Equatable, CaseIterable {
    case contains, isEqual, greaterThan, lessThan

    public var label: String {
        switch self {
        case .contains: "contains"
        case .isEqual: "is"
        case .greaterThan: "more than"
        case .lessThan: "less than"
        }
    }
}

/// `is` compares text, and also numbers when both sides are plain numbers
/// (`18` finds `18.0`, `02134` finds only `02134`). `more than` and `less
/// than` compare numbers with numbers and text with text.
public struct TableFilter: Sendable, Equatable {
    public let column: String
    public let op: TableFilterOperator
    public let value: String

    public init(column: String, op: TableFilterOperator, value: String) {
        self.column = column
        self.op = op
        self.value = value
    }

    /// The longest text that can be looked for, in characters.
    public static let longestValue = 200
}

public struct TablePage: Sendable, Equatable {
    public let rows: [[TableCell]]
    public let offset: Int
    /// Set when the rows stop early because the next one can't be read.
    public let problem: TableError?

    public init(rows: [[TableCell]], offset: Int, problem: TableError? = nil) {
        self.rows = rows
        self.offset = offset
        self.problem = problem
    }
}

/// Why a table file could not be read, as one plain sentence. Never a path,
/// never file text, never a SQLite message.
public struct TableError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var description: String { message }

    public static let timedOut = TableError("This took too long, so Context stopped reading it. Try a smaller table or fewer rows.")
    public static let cancelled = TableError("Reading was cancelled.")
    public static let damaged = TableError("This database is damaged, so Context can't read all of it.")
    public static let notADatabase = TableError("This isn't a readable database. It may need a password, or it may not be a database at all.")
    public static let empty = TableError("This file is empty.")
    public static let tooLarge = TableError("This database is too large to open safely here. The limit is 2 GB.")
    public static let noSpace = TableError("There isn't enough free disk space to open a safe copy of this database.")
    public static let busy = TableError("This database is being changed by another program. Try again in a moment.")
    public static let unfinished = TableError("This database has an unfinished change that involves other databases. Open it once in the program that made it, then try again.")
    public static let copyFailed = TableError("Context couldn't make or read its safe copy of this database.")
    public static let unreadable = TableError("Context can't read this file. Check its permissions.")
    public static let link = TableError("This is a link to another file. Open the original.")
    public static let notAFile = TableError("This isn't an ordinary file.")
    public static let noSuchTable = TableError("Context can't find that table.")
    public static let noSuchColumn = TableError("Context can't find that column.")
    public static let tooWide = TableError("This table has too many columns to show.")
    public static let refusedFunction = TableError("This uses a function Context doesn't run on files from others, so its rows can't be shown.")
    public static let tooManyTables = TableError("This database has more tables than Context lists.")
    public static let specialTable = TableError("This is a special kind of table that Context can't show.")
    public static let sideTable = TableError("This holds the inner workings of a special kind of table, so Context doesn't show it.")
    public static let nameTooLong = TableError("This table's name is too long, so it can't be shown.")
    public static let tooComplicated = TableError("This view is too complicated for Context to run safely.")
    public static let unsupported = TableError("This uses a database feature Context doesn't support, so it can't be shown.")
    public static let valueTooBig = TableError("A value here is too big for Context to read safely.")
    public static let filterTooLong = TableError("That is too long to look for. Use at most \(TableFilter.longestValue) characters.")
    public static let tooManyToSort = TableError("There is too much here to sort. Filter it first.")
    /// The file is not the one that was opened. Open it again.
    public static let fileChanged = TableError("This file changed.")
    public static let closed = TableError("This file is closed.")
}

extension TableError {
    static func checkCancelled() throws {
        if Task.isCancelled { throw TableError.cancelled }
    }
}

/// One table file, whatever its kind: a database or a CSV/TSV file.
///
/// Every call may be cancelled by cancelling its task, and runs against a
/// time limit of two seconds. Opening and every call do their work off the
/// main thread.
public protocol TableFile: Sendable {
    /// The tables, by name. Reads no rows and counts nothing.
    func tables() async throws -> [TableInfo]
    func shape(of table: String) async throws -> TableShape
    /// Up to `limit` rows starting at `offset`, after the filter and sort.
    func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage
    /// How many rows match the filter (all rows when nil).
    func count(table: String, filter: TableFilter?) async throws -> TableCount
    /// Releases the file and any private copy. Safe to call more than once.
    func close() async
}

extension TableFile {
    public func page(table: String, offset: Int, sort: TableSort? = nil, filter: TableFilter? = nil) async throws -> TablePage {
        try await page(table: table, offset: offset, limit: 200, sort: sort, filter: filter)
    }
}

/// Opens either kind, by the file's first bytes first and its name second.
public enum TableFiles {
    public static func open(_ url: URL) async throws -> any TableFile {
        let head = try TableSource(url).bytes(at: 0, count: 16)
        if head.starts(with: SQLiteTableFile.magic)
            || ["sqlite", "sqlite3", "db", "db3"].contains(url.pathExtension.lowercased()) {
            return try await SQLiteTableFile.open(url)
        }
        return try await CSVTableFile.open(url)
    }
}

/// One original file, open for reading only. It is never written, and never
/// given to SQLite.
final class TableSource: Sendable {
    /// What must stay the same for two reads to be of one version. The change
    /// date is left out: macOS moves it when it only notes that a file was used.
    struct Version: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let seconds: Int
        let nanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = Int(info.st_size)
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }

        /// What is at the path now; nil when nothing is.
        init?(at path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            self.init(info)
        }
    }

    let path: String
    let version: Version
    let descriptor: Int32

    init(_ url: URL) throws {
        path = url.path
        descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw errno == ELOOP ? TableError.link : TableError.unreadable }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(descriptor)
            throw TableError.notAFile
        }
        version = Version(info)
    }

    deinit { Darwin.close(descriptor) }

    /// Throws `.fileChanged` when the path no longer holds this version.
    func checkUnchanged() throws {
        guard Version(at: path) == version else { throw TableError.fileChanged }
    }

    /// Fills `buffer` from `offset` and returns how much there was.
    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        var done = 0
        while done < buffer.count {
            let got = pread(descriptor, buffer.baseAddress.map { $0 + done }, buffer.count - done, off_t(offset + done))
            if got < 0 {
                if errno == EINTR { continue }
                throw TableError.unreadable
            }
            if got == 0 { break }
            done += got
        }
        return done
    }

    func bytes(at offset: Int, count: Int) throws -> [UInt8] {
        try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            filled = try read(at: offset, into: UnsafeMutableRawBufferPointer(buffer))
        }
    }
}

/// What an AI gets of a table file: names, columns, row counts and a few
/// sample rows. Every part has a limit, whatever the file holds, and a last
/// line says when something was left out.
enum TablePassages {
    static let tables = 20
    static let columns = 60
    static let sampleRows = 5
    static let cellLength = 200
    static let nameLength = 100
    static let bytes = 40_000
    struct Limits: Sendable {
        /// Counting and sampling stop after this; names and columns still come.
        var whole = Duration.seconds(10)
        /// One question to the file.
        var query = Duration.seconds(2)
    }

    static func read(largest: Int, limits: Limits, _ open: () async throws -> any TableFile) async throws -> [Passage] {
        do {
            let file = try await open()
            do {
                let passages = try await passages(of: file, timeLimit: limits.whole)
                await file.close()
                return passages
            } catch {
                await file.close()
                throw error
            }
        } catch let error as TableError {
            switch error {
            case .tooLarge: throw DocumentError.tooLarge(limit: largest)
            case .busy, .fileChanged: throw DocumentError.changedWhileReading
            case .cancelled: throw CancellationError()
            default: throw DocumentError.unreadable
            }
        }
    }

    static func passages(of file: any TableFile, timeLimit: Duration = Limits().whole) async throws -> [Passage] {
        let all = try await file.tables()
        guard !all.isEmpty else {
            return [Passage(id: Passage.id("t", 1, 1), text: "This file has no tables.", place: "Tables")]
        }
        let deadline = ContinuousClock.now.advanced(by: timeLimit)
        var passages: [Passage] = []
        var left = bytes
        var leftOut: [String] = []
        /// False when the passage no longer fits.
        func add(letter: Character = "t", _ table: Int, _ number: Int, _ text: String, _ place: String) -> Bool {
            let passage = Passage(id: Passage.id(letter, table, number), text: text, place: place)
            guard text.utf8.count <= left else { return false }
            left -= text.utf8.count
            passages.append(passage)
            return true
        }
        // The insides of a special table say nothing about the file.
        let side = all.count { $0.problem == .sideTable }
        let tables = all.filter { $0.problem != .sideTable }
        if side > 0 {
            let words = side == 1 ? "1 table holds" : "\(side) tables hold"
            _ = add(letter: "y", 1, 1, "\(words) the inner workings of special tables and can't be shown.", "Side tables")
        }
        if tables.count > Self.tables { leftOut.append("\(tables.count - Self.tables) more tables") }

        reading: for (index, table) in tables.prefix(Self.tables).enumerated() {
            let number = index + 1
            let name = short(table.shownName, nameLength)
            let kind = table.isView ? "View" : "Table"
            var shape: TableShape?
            var problem = table.problem
            if problem == nil {
                do { shape = try await file.shape(of: table.name) } catch let error as TableError {
                    if error == .cancelled || error == .fileChanged { throw error }
                    problem = error
                }
            }
            guard let shape else {
                guard add(number, 1, "\(kind) \(name): \(problem?.message ?? "")", "\(kind) \(name)") else {
                    leftOut.append("everything from table \(number) on")
                    break
                }
                continue
            }
            var count = TableCount.moreThan(0)
            if ContinuousClock.now < deadline {
                do { count = try await file.count(table: table.name, filter: nil) } catch let error as TableError {
                    if error == .cancelled || error == .fileChanged { throw error }
                }
            }
            guard add(number, 1, "\(kind) \(name): \(count.words), \(shape.columnCount) columns.", "\(kind) \(name)") else {
                leftOut.append("everything from table \(number) on")
                break
            }
            let columns = shape.columns.prefix(Self.columns)
            if shape.columnCount > columns.count { leftOut.append("\(shape.columnCount - columns.count) more columns in \(name)") }
            for (columnIndex, column) in columns.enumerated() {
                let columnName = short(column.shownName, nameLength)
                let type = column.declaredType.isEmpty ? "" : " (\(short(TableNames.shown(column.declaredType), 40)))"
                guard add(number, columnIndex + 2, "Column \(columnName)\(type) in \(name).", "\(name), column \(columnName)") else {
                    leftOut.append("everything after column \(columnIndex) of \(name)")
                    break reading
                }
            }
            var sample = "Sample rows for \(name) were not read."
            if ContinuousClock.now < deadline {
                do {
                    let page = try await file.page(table: table.name, offset: 0, limit: sampleRows, sort: nil, filter: nil)
                    let lines = page.rows.map { row in
                        zip(columns, row).map { "\(short($0.shownName, nameLength)): \(short($1.displayText, cellLength))" }.joined(separator: "; ")
                    }
                    sample = lines.isEmpty ? "No rows in \(name)." : "Sample rows from \(name):\n" + lines.joined(separator: "\n")
                } catch let error as TableError {
                    if error == .cancelled || error == .fileChanged { throw error }
                    sample += " " + error.message
                }
            }
            // A sample that doesn't fit is left out; smaller tables may follow.
            if !add(number, columns.count + 2, sample, "\(name), sample rows") { leftOut.append("the sample rows of \(name)") }
        }
        if !leftOut.isEmpty {
            // Its own letter, so it never takes the id of a table or column.
            passages.append(Passage(id: Passage.id("x", 1, 1), text: "Left out to keep this short: \(leftOut.joined(separator: "; ")).", place: "Left out"))
        }
        return passages
    }

    /// One line, at most `length` characters.
    private static func short(_ text: String, _ length: Int) -> String {
        let end = text.index(text.startIndex, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
        let line = String(text[..<end].map { $0.isNewline || $0 == "\t" || $0 == "\0" ? " " : $0 })
        // A character can be made of any number of marks. Cap the bytes too.
        guard line.utf8.count > length * 8 else { return end < text.endIndex ? line + "…" : line }
        return String(decoding: line.utf8.prefix(length * 8), as: UTF8.self) + "…"
    }
}
