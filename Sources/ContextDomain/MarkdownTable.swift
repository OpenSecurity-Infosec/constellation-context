import Foundation

/// A table as Markdown writes it: a line of cells, a line of dashes under it,
/// and a line for each row. Only reads; places are UTF-16 and count from the
/// start of the text.
///
/// By the same rules as `LensPage`, so that the page and the lens agree on
/// what is a table: a row has a bar in it, and the first line without one ends
/// the table.
public enum MarkdownTable {
    public enum Part: Int, Sendable { case head, rule, row }
    public enum Alignment: Equatable, Sendable { case left, center, right }

    public struct Cell: Equatable, Sendable {
        /// The bar in front of it. Nil for a first cell without one.
        public var bar: Int?
        /// From that bar to the next one.
        public var space: NSRange
        /// What is written in it, without the spaces around it.
        public var words: NSRange
    }

    public struct Line: Equatable, Sendable {
        public var cells: [Cell]
        /// Every bar that is a border, also the one behind the last cell.
        public var bars: [Int]
    }

    private static let bar: unichar = 0x7C, dash: unichar = 0x2D, colon: unichar = 0x3A

    /// Whether a line can be a row or a head: it has a bar in it.
    public static func hasBar(_ text: NSString, _ line: NSRange) -> Bool {
        text.range(of: "|", options: .literal, range: line).location != NSNotFound
    }

    /// `| --- | :-: |`. Stops at the first letter that says it isn't.
    public static func isRule(_ text: NSString, _ line: NSRange) -> Bool {
        var hasDash = false, hasBar = false
        for index in line.location..<NSMaxRange(line) {
            switch text.character(at: index) {
            case dash: hasDash = true
            case bar: hasBar = true
            case colon, 0x20, 0x09, 0x0A, 0x0D: break
            default: return false
            }
        }
        return hasDash && hasBar
    }

    /// Whether a table begins with this line.
    public static func isHead(_ text: NSString, _ line: NSRange) -> Bool {
        let end = NSMaxRange(line)
        guard line.length > 0, end < text.length else { return false }
        // One in a quote belongs to the quote.
        var first = line.location
        while first < end, text.character(at: first) == 0x20 { first += 1 }
        guard text.character(at: min(first, end - 1)) != 0x3E else { return false }
        return isRule(text, text.lineRange(for: NSRange(location: end, length: 0))) && hasBar(text, line) && !isRule(text, line)
    }

    /// The tables that begin in these whole lines, each as its whole lines.
    /// One may go on behind them.
    public static func tables(in text: NSString, _ lines: NSRange, skipping: (NSRange) -> Bool = { _ in false }) -> [NSRange] {
        var found: [NSRange] = [], at = lines.location
        while at < NSMaxRange(lines) {
            let next = text.range(of: "|", options: .literal, range: NSRange(location: at, length: NSMaxRange(lines) - at)).location
            guard next != NSNotFound else { break }
            let line = text.lineRange(for: NSRange(location: next, length: 0))
            at = NSMaxRange(line)
            guard isHead(text, line), !skipping(line) else { continue }
            at = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0)))
            at = endOfRows(text, from: at, skipping: skipping)
            found.append(NSRange(location: line.location, length: at - line.location))
        }
        return found
    }

    /// Behind the last of the rows that begin at a place, or at `limit`.
    public static func endOfRows(_ text: NSString, from start: Int, to limit: Int = .max, skipping: (NSRange) -> Bool = { _ in false }) -> Int {
        var end = start
        while end < min(text.length, limit) {
            let line = text.lineRange(for: NSRange(location: end, length: 0))
            guard hasBar(text, line), !skipping(line) else { break }
            end = NSMaxRange(line)
        }
        return end
    }

    /// The cells of one line. `\|` and a bar in code are no border.
    public static func read(_ text: NSString, _ line: NSRange) -> Line {
        var end = NSMaxRange(line)
        while end > line.location, [0x0A, 0x0D].contains(text.character(at: end - 1)) { end -= 1 }
        var bars: [Int] = [], inCode = false
        for index in line.location..<end {
            switch text.character(at: index) {
            case 0x60: inCode.toggle()
            case bar where !inCode && (index == line.location || text.character(at: index - 1) != 0x5C): bars.append(index)
            default: break
            }
        }
        func isBlank(_ from: Int, _ to: Int) -> Bool { !(from..<max(from, to)).contains { ![0x20, 0x09].contains(text.character(at: $0)) } }
        // Where each cell begins and which bar is in front of it.
        var edges: [Int?] = [nil] + bars, ends = bars + [end]
        if edges.count > 1, isBlank(line.location, bars[0]) { edges.removeFirst(); ends.removeFirst() }
        if edges.count > 1, let last = bars.last, isBlank(last + 1, end) { edges.removeLast(); ends.removeLast() }
        let cells = zip(edges, ends).map { edge, end -> Cell in
            let start = edge.map { $0 + 1 } ?? line.location
            var low = start, high = max(start, end)
            while low < high, [0x20, 0x09].contains(text.character(at: low)) { low += 1 }
            while high > low, [0x20, 0x09].contains(text.character(at: high - 1)) { high -= 1 }
            return Cell(bar: edge, space: NSRange(location: start, length: max(0, end - start)), words: NSRange(location: low, length: high - low))
        }
        return Line(cells: cells, bars: bars)
    }

    /// What the colons in the line of dashes say.
    public static func alignments(_ text: NSString, rule line: NSRange) -> [Alignment] {
        read(text, line).cells.map { cell in
            guard cell.words.length > 0 else { return .left }
            let isRight = text.character(at: NSMaxRange(cell.words) - 1) == colon
            return isRight ? (cell.words.length > 1 && text.character(at: cell.words.location) == colon ? .center : .right) : .left
        }
    }

    /// Where typing in a cell goes on: behind its words, or after the first
    /// space of an empty one.
    public static func end(of cell: Cell) -> Int {
        cell.words.length > 0 ? NSMaxRange(cell.words) : min(cell.space.location + 1, NSMaxRange(cell.space))
    }
}
