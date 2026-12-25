import Foundation

/// One syntax problem (or warning) in a code file. `range` is UTF-16, as
/// `NSTextView` uses; `line` and `column` are 1-based, the column counted
/// in UTF-16 units from the line start. `message` is one plain sentence.
public struct CodeProblem: Equatable, Sendable, Codable {
    public enum Severity: String, Sendable, Equatable, Codable {
        case error
        case warning
    }

    public let severity: Severity
    public let line: Int
    public let column: Int
    public let range: NSRange
    public let message: String

    public init(severity: Severity, line: Int, column: Int, range: NSRange, message: String) {
        self.severity = severity
        self.line = line
        self.column = column
        self.range = range
        self.message = message
    }

    public var isError: Bool { severity == .error }
}

/// How JSON text is checked. `.jsonc` allows comments and trailing commas
/// (what `tsconfig.json` and friends allow).
public enum JSONVariant: Sendable, Equatable {
    case strict
    case jsonc
    case jsonLines

    /// From a file name: `.jsonl`/`.ndjson` are line-delimited,
    /// `.jsonc`, `tsconfig.json`, `tsconfig.*.json` and `jsconfig.json`
    /// allow comments and trailing commas, everything else is strict.
    public static func forFileName(_ name: String) -> JSONVariant {
        let lower = name.lowercased()
        let base = (lower as NSString).lastPathComponent
        let ext = (base as NSString).pathExtension
        if ext == "jsonl" || ext == "ndjson" { return .jsonLines }
        if ext == "jsonc" { return .jsonc }
        if base == "tsconfig.json" || base == "jsconfig.json" { return .jsonc }
        if base.hasPrefix("tsconfig."), ext == "json" { return .jsonc }
        if base.hasPrefix("jsconfig."), ext == "json" { return .jsonc }
        return .strict
    }

    public var allowsCommentsAndTrailingCommas: Bool { self == .jsonc }
}

/// The result of checking JSON text: warnings found along the way
/// (duplicate keys) and the first error, if any. Checking stops at the
/// first error, so there is never more than one.
public struct JSONCheckResult: Equatable, Sendable {
    public let warnings: [CodeProblem]
    public let firstError: CodeProblem?

    public init(warnings: [CodeProblem], firstError: CodeProblem?) {
        self.warnings = warnings
        self.firstError = firstError
    }

    public var isValid: Bool { firstError == nil }
    public var problems: [CodeProblem] {
        firstError.map { warnings + [$0] } ?? warnings
    }
}
