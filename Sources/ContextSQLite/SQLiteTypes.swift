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
    public init(values: [SQLiteValue]) { self.values = values }

    public subscript(index: Int) -> SQLiteValue {
        guard values.indices.contains(index) else { return .null }
        return values[index]
    }

    public func text(at index: Int) -> String? {
        switch self[index] { case .text(let s): return s; case .blob(let d): return String(data: d, encoding: .utf8); default: return nil }
    }
    public func int(at index: Int) -> Int64? {
        switch self[index] { case .int(let v): return v; case .double(let v): return Int64(v); case .text(let s): return Int64(s); default: return nil }
    }
    public func double(at index: Int) -> Double? {
        switch self[index] { case .double(let v): return v; case .int(let v): return Double(v); case .text(let s): return Double(s); default: return nil }
    }
    public func bool(at index: Int) -> Bool? { int(at: index).map { $0 != 0 } }
    public var isNull0: Bool { self[0] == .null }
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
    case migrationFailed(code: Int32)

    public var code: Int32 {
        switch self {
        case .openFailed(let c), .prepareFailed(let c), .bindFailed(let c),
             .stepFailed(let c), .busy(let c), .constraintFailed(let c), .migrationFailed(let c):
            return c
        case .interrupted: return SQLITE_INTERRUPT
        case .timedOut: return SQLITE_INTERRUPT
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
        case .migrationFailed: return "SQLite migration failed"
        }
    }
}

extension SQLiteError {
    /// Maps a primary result code to the typed case for `phase`.
    static func from(code: Int32, phase: String) -> SQLiteError {
        let primary = code & 0xFF
        switch primary {
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy(code: primary)
        case SQLITE_CONSTRAINT: return .constraintFailed(code: primary)
        case SQLITE_INTERRUPT:
            return phase == "timeout" ? .timedOut : .interrupted
        default:
            switch phase {
            case "open": return .openFailed(code: primary)
            case "prepare": return .prepareFailed(code: primary)
            case "bind": return .bindFailed(code: primary)
            case "migrate": return .migrationFailed(code: primary)
            default: return .stepFailed(code: primary)
            }
        }
    }
}
