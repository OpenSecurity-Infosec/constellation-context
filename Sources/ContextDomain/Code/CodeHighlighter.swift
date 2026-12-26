import Foundation

/// The kind of one piece of code. Text without a token has the plain color.
public enum CodeTokenKind: String, Sendable, CaseIterable {
    case keyword, string, number, comment, key, type, function, punctuation, plain
}

/// One piece of code in one color. `range` is UTF-16, as `NSTextView` uses.
public struct CodeToken: Equatable, Sendable {
    public let kind: CodeTokenKind
    public let range: NSRange
}

/// Colors for one part of one version of the text.
public struct CodeColors: Sendable {
    fileprivate let version: CodeHighlighter.Version
    fileprivate let tokens: [CodeToken]
    /// False while something above may still change these colors.
    public let isFinal: Bool

    /// The tokens, or nil if the text has changed since: old colors can
    /// never land on new text.
    public func tokens(for highlighter: CodeHighlighter) -> [CodeToken]? {
        highlighter.version == version ? tokens : nil
    }
}

/// Colors and line numbers for one open file.
///
/// It keeps only the state each line starts in, and reads the visible lines
/// when their colors are asked for. Every call does a small, bounded amount of
/// coloring, so all of them are fit for the main thread:
///
/// 1. `edit` for each change of the text, then draw `colors(in:)` for the screen.
///    The visible part is always colored first, by these two.
/// 2. When idle, call `colorMore()` once per turn of the run loop, never in a
///    loop to nil. Draw again when the range it returns touches the screen.
public struct CodeHighlighter: Sendable {
    public struct Version: Hashable, Sendable {
        fileprivate let file = UUID()
        fileprivate var edits = 0
    }

    /// How much one call colors: about 1 ms on Apple silicon.
    static let unitsPerStep = 16_384

    public let language: CodeLanguage
    public private(set) var version = Version()
    public private(set) var lines: LineIndex
    private var units: [UInt16]
    /// The state each line starts in.
    private var entries: [CodeState]
    /// Lines not yet read since they, or the state they start in, changed.
    /// For every other line, the next entry is the state this line ends in.
    private var pending: IndexSet

    public init(language: CodeLanguage, text: String) {
        self.language = language
        units = Array(text.utf16)
        lines = LineIndex(units: units)
        entries = Array(repeating: CodeState(), count: lines.count)
        pending = IndexSet(integersIn: 0..<lines.count)
        color(from: 0)
    }

    public var isFinished: Bool { pending.isEmpty }

    /// Follows one change of the text. Returns the part whose colors may have
    /// changed so far; `colorMore` returns the rest.
    @discardableResult
    public mutating func edit(_ range: NSRange, with replacement: String) -> NSRange {
        let start = min(max(range.location, 0), units.count)
        let end = start + min(max(range.length, 0), units.count - start)
        let new = Array(replacement.utf16)
        units.replaceSubrange(start..<end, with: new)
        version.edits += 1

        let changed = lines.edit(start..<end, newLength: new.count, units: units)
        let first = changed.old.lowerBound
        let after = changed.old.upperBound + 1
        entries.replaceSubrange(changed.old, with: repeatElement(entries[first], count: changed.new))
        pending.remove(integersIn: first..<after)
        if changed.new != changed.old.count {
            pending.shift(startingAt: after, by: changed.new - changed.old.count)
        }
        pending.insert(integersIn: first..<(first + changed.new))
        return color(from: first)
    }

    /// Colors a little more of the file: at most `unitsPerStep` units of work
    /// per call. Returns the part it read, or nil when the whole file is done.
    /// The editor calls it once per turn of the run loop.
    public mutating func colorMore() -> NSRange? {
        pending.first.map { color(from: $0) }
    }

    /// The colors of the lines that touch `range`.
    public func colors(in range: NSRange) -> CodeColors {
        let start = min(max(range.location, 0), units.count)
        let end = start + min(max(range.length, 0), units.count - start)
        let last = lines.line(at: end)
        var lexer = CodeLexer(language: language, units: units, collects: true)
        for line in lines.line(at: start)...last {
            _ = lexer.read(lines.content(of: line, in: units), from: entries[line])
        }
        return CodeColors(version: version, tokens: lexer.tokens,
                          isFinal: pending.first.map { $0 > last } ?? true)
    }

    @discardableResult
    private mutating func color(from first: Int) -> NSRange {
        var lexer = CodeLexer(language: language, units: units, collects: false)
        var line = first
        var spent = 0
        var goesOn = true
        while goesOn, spent < Self.unitsPerStep {
            let content = lines.content(of: line, in: units)
            let exit = lexer.read(content, from: entries[line])
            spent += min(content.count, CodeLexer.longestLine) + 8
            line += 1
            guard line < lines.count else { goesOn = false; break }
            goesOn = pending.contains(line)
            if entries[line] != exit {
                entries[line] = exit
                goesOn = true
            }
        }
        pending.remove(integersIn: first..<line)
        if goesOn { pending.insert(line) }
        let start = lines.starts[first]
        return NSRange(location: start, length: lines.range(of: line - 1).upperBound - start)
    }
}
