import Foundation
import SQLite3

/// A typed value bound to, or read from, a SQLite statement.
public enum SQLiteValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
}

/// One result row. Columns are read by zero-based index.
public struct SQLiteRow: Sendable, Equatable {
    public let values: [SQLiteValue]

    public subscript(index: Int) -> SQLiteValue {
        guard values.indices.contains(index) else { return .null }
        return values[index]
    }

    public func text(at index: Int) -> String? {
        switch self[index] {
        case .text(let text): text
        case .blob(let data): String(data: data, encoding: .utf8)
        default: nil
        }
    }

    /// A fraction is cut off. A number that does not fit is nil.
    public func int(at index: Int) -> Int64? {
        switch self[index] {
        case .int(let number): number
        case .double(let number): Int64(exactly: number.rounded(.towardZero))
        case .text(let text): Int64(text)
        default: nil
        }
    }

    public func double(at index: Int) -> Double? {
        switch self[index] {
        case .double(let number): number
        case .int(let number): Double(number)
        case .text(let text): Double(text)
        default: nil
        }
    }
}

/// Typed SQLite errors. Carries only the primary SQLite result code:
/// never SQL text, bound values, file paths, or note content.
public enum SQLiteError: Error, Equatable, Sendable, CustomStringConvertible {
    case openFailed(code: Int32)
    case prepareFailed(code: Int32)
    case bindFailed(code: Int32)
    case stepFailed(code: Int32)
    case busy(code: Int32)
    case constraintFailed(code: Int32)
    case interrupted
    case timedOut
    case closed
    case nestedTransaction
    /// The file was written by a newer build of the app.
    case newerVersion(found: Int32, supported: Int32)

    public var code: Int32 {
        switch self {
        case .openFailed(let c), .prepareFailed(let c), .bindFailed(let c),
             .stepFailed(let c), .busy(let c), .constraintFailed(let c):
            return c
        case .interrupted, .timedOut: return SQLITE_INTERRUPT
        case .newerVersion: return SQLITE_ERROR
        case .closed, .nestedTransaction: return SQLITE_MISUSE
        }
    }

    public var description: String {
        switch self {
        case .openFailed: return "SQLite open failed (code \(code))"
        case .prepareFailed: return "SQLite prepare failed (code \(code))"
        case .bindFailed: return "SQLite bind failed (code \(code))"
        case .stepFailed: return "SQLite step failed (code \(code))"
        case .busy: return "SQLite database busy (code \(code))"
        case .constraintFailed: return "SQLite constraint failed (code \(code))"
        case .interrupted: return "SQLite operation interrupted"
        case .timedOut: return "SQLite operation timed out"
        case .closed: return "SQLite database is closed"
        case .nestedTransaction: return "SQLite transactions do not nest"
        case .newerVersion(let found, let supported):
            return "SQLite schema version \(found) is newer than \(supported)"
        }
    }
}

extension SQLiteError {
    enum Phase { case open, prepare, bind, step }

    /// Maps a result code to a typed error.
    static func from(code: Int32, phase: Phase) -> SQLiteError {
        let primary = code & 0xFF
        switch primary {
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy(code: primary)
        case SQLITE_CONSTRAINT: return .constraintFailed(code: primary)
        case SQLITE_INTERRUPT: return .interrupted
        default:
            switch phase {
            case .open: return .openFailed(code: primary)
            case .prepare: return .prepareFailed(code: primary)
            case .bind: return .bindFailed(code: primary)
            case .step: return .stepFailed(code: primary)
            }
        }
    }
}
