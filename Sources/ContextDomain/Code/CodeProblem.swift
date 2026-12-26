import Foundation

/// An error or a warning in a code file. `range` is UTF-16; `line` counts from 1.
public struct CodeProblem: Equatable, Sendable {
    public let line: Int
    public let range: NSRange
    /// One plain sentence.
    public let message: String
    /// The edit that puts it right, only where there is just one.
    public let fix: CodeFix?

    public init(line: Int, range: NSRange, message: String, fix: CodeFix? = nil) {
        (self.line, self.range, self.message, self.fix) = (line, range, message, fix)
    }
}

/// One replacement in the text that was checked. `range` is UTF-16.
public struct CodeFix: Equatable, Sendable {
    public let range: NSRange
    public let text: String

    public init(range: NSRange, text: String) { (self.range, self.text) = (range, text) }
}

/// Which kind of JSON a file holds.
public enum JSONVariant: Sendable {
    case strict
    /// With comments and trailing commas, as in `tsconfig.json`.
    case withComments
    /// One value on each line.
    case lines

    public init(fileName: String) {
        let name = (fileName as NSString).lastPathComponent.lowercased()
        let isConfig = name.hasSuffix(".json") && ["tsconfig.", "jsconfig."].contains { name.hasPrefix($0) }
        self = switch (name as NSString).pathExtension {
        case "jsonl", "ndjson": .lines
        case "jsonc": .withComments
        default: isConfig ? .withComments : .strict
        }
    }
}
