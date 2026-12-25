import Foundation

/// One column of a table file. `declaredType` is the type the file itself
/// declared (SQLite) or a guess from the data (CSV); it may be empty.
public struct TableColumn: Sendable, Equatable {
    public let name: String
    public let declaredType: String

    public init(name: String, declaredType: String = "") {
        self.name = name
        self.declaredType = declaredType
    }

    public var isNumericType: Bool {
        let type = declaredType.uppercased()
        return ["INT", "REAL", "FLOA", "DOUB", "NUM", "DEC"].contains { type.contains($0) }
    }
}

/// One table in the file, with its columns already known.
public struct TableInfo: Sendable, Equatable {
    public let name: String
    public let columns: [TableColumn]
    /// Total rows in the table, or nil when counting it was refused or failed.
    public let rowCount: Int64?
    /// True for a view, whose rows are computed rather than stored.
    public let isView: Bool
    /// True when the table has more columns than the reader will show.
    public let isTooWide: Bool

    public init(name: String, columns: [TableColumn], rowCount: Int64?, isView: Bool = false, isTooWide: Bool = false) {
        self.name = name
        self.columns = columns
        self.rowCount = rowCount
        self.isView = isView
        self.isTooWide = isTooWide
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

    /// How much of a text cell is shown before it is cut.
    public static let displayLimit = 1_000

    public var displayText: String {
        switch self {
        case .null: ""
        case .int(let value): String(value)
        case .double(let value): Self.format(value)
        case .text(let value): value
        case .blob(let count): "Blob, \(count.formatted()) bytes"
        }
    }

    /// For the pasteboard: the same words, with a spreadsheet formula made
    /// harmless by a leading apostrophe. A leading minus before a digit is
    /// a number, not a formula, and stays as it is.
    public var copyText: String {
        let text = displayText
        guard let first = text.first, "=+@".contains(first) else { return text }
        if first == "+", text.dropFirst().first?.isNumber == true { return text }
        return "'" + text
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }

    /// Cuts a text cell for display and says so.
    public static func truncated(_ value: String) -> TableCell {
        guard value.count > displayLimit else { return .text(value) }
        return .text(String(value.prefix(displayLimit)) + "… (truncated)")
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

public struct TableFilter: Sendable, Equatable {
    public let column: String
    public let op: TableFilterOperator
    public let value: String

    public init(column: String, op: TableFilterOperator, value: String) {
        self.column = column
        self.op = op
        self.value = value
    }
}

public struct TablePage: Sendable, Equatable {
    public let rows: [[TableCell]]
    /// Rows matching the filter, when the reader counted them.
    public let matchingCount: Int64?
    public let offset: Int

    public init(rows: [[TableCell]], matchingCount: Int64?, offset: Int) {
        self.rows = rows
        self.matchingCount = matchingCount
        self.offset = offset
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
    public static let damaged = TableError("This database is damaged, so Context can't read it.")
    public static let notADatabase = TableError("This isn't a readable database. It may need a password, or it may not be a database at all.")
    public static let empty = TableError("This file is empty.")
    public static let tooLarge = TableError("This database is too large to open safely here. The limit is 2 GB.")
    public static let noSpace = TableError("There isn't enough free disk space to open a safe copy of this database.")
    public static let changedWhileCopying = TableError("This database changed while Context was copying it. Try again.")
    public static let unreadable = TableError("Context can't read this file. Check its permissions.")
    public static let noSuchTable = TableError("Context can't find that table.")
    public static let tooWide = TableError("This table has too many columns to show.")
    public static let hostileQuery = TableError("This table's stored view or formula tried to do something unsafe, so Context stopped.")
    public static let closed = TableError("This file is closed.")
}

extension TableError {
    static func checkCancelled() throws {
        if Task.isCancelled { throw TableError.cancelled }
    }
}

/// One table file, whatever its kind: a database or a CSV/TSV file.
///
/// Every call may be cancelled by cancelling the task, and runs against a
/// time limit of two seconds (pass a shorter one in tests). Implementations
/// never run on the main thread: `open` does the copying and indexing work
/// off it, and each method does its own work off it.
public protocol TableFile: Sendable {
    /// The default time one call may run.
    static var timeLimit: Duration { get }
    /// Tables with their columns and row counts. Row counts may be nil for
    /// a table whose count was refused.
    func tables() async throws -> [TableInfo]
    /// Up to `limit` rows (200 by default) starting at `offset`, after the
    /// filter and sort.
    func page(table: String, offset: Int, limit: Int, sort: TableSort?, filter: TableFilter?) async throws -> TablePage
    /// How many rows match the filter (all rows when nil).
    func matchingCount(table: String, filter: TableFilter?) async throws -> Int64
    /// Releases any private copy. Safe to call more than once.
    func close() async
}

extension TableFile {
    public static var timeLimit: Duration { .seconds(2) }

    public func page(table: String, offset: Int, sort: TableSort? = nil, filter: TableFilter? = nil) async throws -> TablePage {
        try await page(table: table, offset: offset, limit: 200, sort: sort, filter: filter)
    }

    public func rowCount(table: String) async throws -> Int64 {
        try await matchingCount(table: table, filter: nil)
    }

    public func close() async {}
}

/// Opens either kind, by the file's first bytes first and its name second.
public enum TableFiles {
    public static func open(_ url: URL) async throws -> any TableFile {
        let head: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            head = try handle.read(upToCount: 16) ?? Data()
        } catch {
            throw TableError.unreadable
        }
        if head.starts(with: Array("SQLite format 3\u{0}".utf8)) {
            return try await SQLiteTableFile.open(url)
        }
        let ext = url.pathExtension.lowercased()
        if ext == "sqlite" || ext == "sqlite3" || ext == "db" || ext == "db3" {
            return try await SQLiteTableFile.open(url)
        }
        return try await CSVTableFile.open(url)
    }
}

extension String {
    /// A SQL identifier, quoted by doubling any quote inside it.
    var sqlQuotedIdentifier: String {
        "\"" + replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// A SQL string literal, quoted by doubling any quote inside it.
    var sqlQuotedLiteral: String {
        "'" + replacingOccurrences(of: "'", with: "''") + "'"
    }
}
