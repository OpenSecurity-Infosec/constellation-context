import Foundation

/// An error or a warning in a code file. `range` is UTF-16; `line` counts from 1.
public struct CodeProblem: Equatable, Sendable {
    public let line: Int
    public let range: NSRange
    /// One plain sentence.
    public let message: String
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
