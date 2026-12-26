import ContextDomain
import Foundation

/// What a check found in one code file: the first error and the warnings, in
/// the order they stand in the file. JSON only; other languages have colors
/// and no checks (the project's own `tsc` and `eslint` are left out on
/// purpose: they run the project's code).
struct CodeReport: Equatable, Sendable {
    struct Mark: Equatable, Sendable {
        let problem: CodeProblem
        let isError: Bool
    }

    /// More than this is a file that is mostly warnings; the rest say nothing new.
    static let mostMarks = 50

    var marks: [Mark] = []
    /// How many warnings there were before the cut.
    var warningCount = 0

    static let none = CodeReport()

    var error: CodeProblem? { marks.first(where: \.isError)?.problem }
    var errorCount: Int { error == nil ? 0 : 1 }
    var isEmpty: Bool { marks.isEmpty }

    /// "1 problem · 2 warnings", or nil when there is nothing to say.
    var summary: String? {
        var parts: [String] = []
        if errorCount > 0 { parts.append("1 problem") }
        if warningCount > 0 { parts.append(warningCount == 1 ? "1 warning" : "\(warningCount) warnings") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The summary, and what the warning says when there is one alone: an
    /// error's own sentence stands under its line.
    var sentence: String? {
        guard let summary else { return nil }
        guard marks.count == warningCount + errorCount, warningCount == 1, let only = marks.first(where: { !$0.isError }) else { return summary }
        return "\(summary): \(only.problem.message)"
    }

    /// Checks the text. Pure and `Sendable`, so it runs off the main thread.
    static func check(_ text: String, language: CodeLanguage, fileName: String) -> CodeReport {
        guard language == .json else { return .none }
        let check = JSONCheck(text, variant: JSONVariant(fileName: fileName))
        // The error is never the one cut.
        var marks = check.warnings.prefix(mostMarks - (check.error == nil ? 0 : 1)).map { Mark(problem: $0, isError: false) }
        if let error = check.error { marks.append(Mark(problem: error, isError: true)) }
        marks.sort { ($0.problem.range.location, $0.isError ? 0 : 1) < ($1.problem.range.location, $1.isError ? 0 : 1) }
        return CodeReport(marks: marks, warningCount: check.warnings.count)
    }
}
