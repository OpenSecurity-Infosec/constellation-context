import AppKit
import ContextDomain

/// One Markdown table of a page: where it is, and its columns.
@MainActor
final class PageTable {
    /// Its whole lines, in the storage. Follows every edit.
    fileprivate(set) var range: NSRange
    /// Where the line of dashes and the first row begin, from its start.
    fileprivate var rule: Int, rows: Int
    fileprivate(set) var columns: Columns?
    /// Its words changed since the columns were measured.
    fileprivate(set) var isStale = false
    /// The line the caret came to, or was on when the columns were measured
    /// last. While that one is written, the others stay as they are.
    fileprivate var writing: Int?

    fileprivate init(_ range: NSRange, in text: NSString) {
        self.range = range
        let rule = NSMaxRange(text.lineRange(for: NSRange(location: range.location, length: 0)))
        self.rule = rule - range.location
        rows = NSMaxRange(text.lineRange(for: NSRange(location: rule, length: 0))) - range.location
    }

    fileprivate func part(at place: Int) -> MarkdownTable.Part {
        let offset = place - range.location
        return offset < rule ? .head : offset < rows ? .rule : .row
    }

    /// Where its columns are, for one width of the page.
    struct Columns: Equatable {
        /// The width of the page and the type they were made for.
        var width: CGFloat
        var type = ""
        var lefts: [CGFloat] = [], widths: [CGFloat] = []
        var alignments: [MarkdownTable.Alignment] = []
        /// Columns of severities: each has its dot.
        var isRanked: [Bool] = []
        /// Too many for the page: the cells of a row stand under one another,
        /// each behind the name of its column.
        var isStacked = false
        var names: [NSAttributedString] = []

        static func == (one: Columns, other: Columns) -> Bool {
            one.width == other.width && one.lefts == other.lefts && one.widths == other.widths && one.alignments == other.alignments
                && one.isRanked == other.isRanked && one.isStacked == other.isStacked && (!one.isStacked || one.names == other.names)
        }
    }
}

/// How one line of a table is drawn, beside its letters.
struct TableLine {
    struct Cell {
        var text: NSAttributedString
        /// From the left edge of the column and the top of the line.
        var frame: NSRect
        /// Its words, from the start of the paragraph. Nil for the name of a
        /// column that stands before them.
        var words: NSRange?
    }

    /// The caret is on it, or an AI would change it.
    var showsMarkdown = false
    /// A thin line above it.
    var hasLine = false
    var width: CGFloat = 0
    var dots: [(place: NSPoint, color: ThemeToken)] = []
    /// Only when a cell needs more than one row: then none of the paragraph's
    /// own letters are drawn, and all cells are drawn here.
    var cells: [Cell] = []
    /// From the top to the first row's letters, and how many rows there are.
    var baseline: CGFloat = 0
    var rows = 1
}

/// A line of a table, for `TableFragment`.
final class TableParagraph: NSTextParagraph {
    var line = TableLine()
}

/// Draws what a line of a table has beside its letters.
class TableFragment: NSTextLayoutFragment {
    var line: TableLine?

    /// The left edge of the column, from this fragment's own.
    private var left: CGFloat { (textLayoutManager?.textContainer?.lineFragmentPadding ?? 0) - layoutFragmentFrame.minX }

    override var renderingSurfaceBounds: CGRect {
        guard let line else { return super.renderingSurfaceBounds }
        return super.renderingSurfaceBounds.union(CGRect(x: left, y: 0, width: line.width, height: layoutFragmentFrame.height))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        guard let look = line else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let x = point.x + left
        nonisolated(unsafe) let line = look
        // This is called where the main thread lays the page out.
        MainActor.assumeIsolated {
            if line.hasLine {
                ContextTheme.color(.lineSoft).setFill()
                NSRect(x: x, y: point.y.rounded(.down), width: line.width, height: 1).fill()
            }
            let size = 9 * ContextSettings.shared.fontSize / 18
            for dot in line.dots {
                ContextTheme.color(dot.color).setFill()
                NSBezierPath(ovalIn: NSRect(x: x + dot.place.x, y: point.y + dot.place.y - size / 2, width: size, height: size)).fill()
            }
            for cell in line.cells {
                cell.text.draw(with: cell.frame.offsetBy(dx: x, dy: point.y), options: [.usesLineFragmentOrigin])
            }
        }
    }
}

/// The Markdown tables of a page, drawn as tables: no bars, no line of dashes,
/// the words of a column under one another and a thin line between the rows.
/// The text storage is never touched. `QuietMarks` asks for each line when
/// TextKit lays it out, and the line the caret is on shows its Markdown.
///
/// A cell's letters are the paragraph's own, pushed to their column by a tab
/// in the place of the bar, so clicking, selecting and finding are AppKit's.
/// Only where a cell needs more than one row are the cells of that line drawn
/// by themselves (`TableLine.cells`).
@MainActor
final class PageTables {
    private unowned let view: ContextTextView
    /// In order.
    private(set) var all: [PageTable] = []
    /// All that was written since they were looked for last. It can be more
    /// than the difference between the two texts.
    private var written: NSRange?

    init(_ view: ContextTextView) { self.view = view }

    private var size: CGFloat { ContextSettings.shared.fontSize }
    private var width: CGFloat {
        guard let container = view.textContainer else { return 0 }
        return max(40, container.size.width - 2 * container.lineFragmentPadding)
    }

    // MARK: - Where they are

    func table(at place: Int) -> PageTable? {
        var low = 0, high = all.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(all[middle].range) > place { high = middle } else { low = middle + 1 }
        }
        return low < all.count && all[low].range.location <= place ? all[low] : nil
    }

    func isRule(at place: Int) -> Bool {
        guard let table = table(at: place) else { return false }
        return table.part(at: place) == .rule
    }

    /// What stays drawn as a table though the selection is on it: the rows
    /// that are taken as a whole together with other lines, and with them any
    /// line of dashes.
    ///
    /// - Parameter isGoingPast: up or down is on its way, for which a line of
    ///   dashes is no line.
    func staysDrawn(isGoingPast: Bool) -> [NSRange] {
        guard !all.isEmpty, let text = view.textStorage?.mutableString else { return [] }
        var out: [NSRange] = []
        for value in view.selectedRanges.map(\.rangeValue) where value.length > 0 || isGoingPast {
            let first = text.paragraphRange(for: NSRange(location: min(value.location, text.length), length: 0))
            let last = text.paragraphRange(for: NSRange(location: min(max(value.location, NSMaxRange(value) - 1), text.length), length: 0))
            let isOne = first == last
            guard !isOne || isGoingPast else { continue }
            let from = first.location < value.location ? NSMaxRange(first) : first.location
            var end = NSMaxRange(last)
            if end > last.location, text.character(at: end - 1) == 0x0A { end -= 1 }
            let to = NSMaxRange(value) >= end ? NSMaxRange(last) : last.location
            for table in all where NSIntersectionRange(table.range, NSUnionRange(first, last)).length > 0 {
                out.append(NSRange(location: table.range.location + table.rule, length: table.rows - table.rule))
                if !isOne { out.append(NSIntersectionRange(table.range, NSRange(location: from, length: max(0, to - from)))) }
            }
        }
        return out.filter { $0.length > 0 }
    }

    /// The lines of tables in a part of the text.
    func lines(in part: NSRange) -> [(range: NSRange, part: MarkdownTable.Part)] {
        guard !all.isEmpty, let text = view.textStorage?.mutableString else { return [] }
        var out: [(NSRange, MarkdownTable.Part)] = []
        for table in all where NSIntersectionRange(table.range, part).length > 0 {
            let here = NSIntersectionRange(table.range, part)
            var at = here.location
            while at < NSMaxRange(here) {
                let line = text.lineRange(for: NSRange(location: at, length: 0))
                out.append((line, table.part(at: line.location)))
                at = NSMaxRange(line)
            }
        }
        return out
    }

    /// Words came or went.
    func moved(by growth: Int, at start: Int, to oldEnd: Int) {
        let old = written ?? NSRange(location: start, length: 0), from = min(old.location, start)
        written = NSRange(location: from, length: max(NSMaxRange(old), oldEnd) + growth - from)
        for table in all {
            func moved(_ range: NSRange) -> NSRange {
                if NSMaxRange(range) <= start, range.length > 0 || range.location < start { return range }
                if range.location >= oldEnd { return NSRange(location: range.location + growth, length: range.length) }
                let from = min(range.location, start)
                return NSRange(location: from, length: max(NSMaxRange(range), oldEnd) + growth - from)
            }
            table.range = moved(table.range)
            table.writing = table.writing.map { $0 <= start ? $0 : max(start, $0 + growth) }
        }
    }

    /// Looks for the tables again.
    ///
    /// - Parameter lines: the lines an edit touched, nil for all.
    /// - Returns: the lines to style, which can be more: a table begins or ends
    ///   with a letter, and then its other lines look different too.
    func find(in lines: NSRange?, plain: MarkdownStyling.Plain) -> NSRange? {
        guard let text = view.textStorage?.mutableString else { return lines }
        defer { written = nil }
        guard var lines else {
            // One that is still there keeps its columns while a row is written.
            let known = Dictionary(all.map { ($0.range, $0) }) { first, _ in first }
            all = MarkdownTable.tables(in: text, NSRange(location: 0, length: text.length), skipping: plain.meets).map { range in
                let new = PageTable(range, in: text)
                guard let old = known[range] else { return new }
                (old.rule, old.rows, old.isStale) = (new.rule, new.rows, true)
                return old
            }
            return nil
        }
        // The rows an edit went over are not known any more, also those that
        // are the same again.
        if let written, written.location < lines.location || NSMaxRange(written) > NSMaxRange(lines) {
            lines = NSUnionRange(lines, text.lineRange(for: NSIntersectionRange(written, NSRange(location: 0, length: text.length))))
        }
        let end = NSMaxRange(lines)
        let touched = all.filter { $0.range.location <= end && NSMaxRange($0.range) >= lines.location }
        // One can only come where there is a bar.
        guard !touched.isEmpty || MarkdownTable.hasBar(text, lines) else { return lines }

        var oldEnd = max(end, touched.map { NSMaxRange($0.range) }.max() ?? 0)
        // From where on tables are looked for.
        var from: Int, kept: PageTable?
        if let table = touched.first, lines.location >= table.range.location + table.rows {
            // Below its line of dashes a line is a row, or the end of it.
            kept = table
            let old = NSMaxRange(table.range)
            from = MarkdownTable.endOfRows(text, from: lines.location, to: end, skipping: plain.meets)
            if from >= end { from = end < old ? old : MarkdownTable.endOfRows(text, from: from, skipping: plain.meets) }
            if from > lines.location || old > lines.location {
                table.range.length = from - table.range.location
                table.isStale = true
                // More than a word came: all of it is to stand in columns now.
                if isLong(lines, in: text) || from > max(old, end) { table.writing = nil }
            }
            if from == old, touched.count == 1, from >= end || !MarkdownTable.hasBar(text, NSRange(location: from, length: end - from)) { return lines }
        } else {
            // The line above becomes a head when dashes come in under it.
            from = min(touched.first?.range.location ?? .max, lines.location > 0 ? text.lineRange(for: NSRange(location: lines.location - 1, length: 0)).location : 0)
        }
        // A row that joins two tables makes the lower one's lines rows of the
        // upper one.
        let joined = kept.map { kept in all.filter { $0 !== kept && NSLocationInRange($0.range.location, kept.range) } } ?? []
        if !joined.isEmpty { kept?.writing = nil }
        oldEnd = max(oldEnd, joined.map { NSMaxRange($0.range) }.max() ?? 0)
        let found = MarkdownTable.tables(in: text, NSRange(location: from, length: max(0, oldEnd - from)), skipping: plain.meets).map { PageTable($0, in: text) }
        let last = max(oldEnd, from, found.map { NSMaxRange($0.range) }.max() ?? 0)
        // Also those further down whose lines are rows of another one now.
        let gone = all.filter { table in table !== kept && ((touched + joined).contains { $0 === table } || (from..<max(from, last)).contains(table.range.location)) }
        if kept == nil, gone.map(\.range) == found.map(\.range) {
            for (old, new) in zip(gone, found) { (old.rule, old.rows, old.isStale) = (new.rule, new.rows, true) }
            return lines
        }
        all.removeAll { table in gone.contains { $0 === table } }
        all.insert(contentsOf: found, at: all.firstIndex { $0.range.location >= from } ?? all.count)
        let first = min(lines.location, (gone + found).map(\.range.location).min() ?? .max)
        return NSRange(location: first, length: min(last, text.length) - first)
    }

    /// More than one line, and the one after it that is always looked at too.
    private func isLong(_ lines: NSRange, in text: NSString) -> Bool {
        var at = lines.location
        for _ in 0..<2 { at = NSMaxRange(text.lineRange(for: NSRange(location: min(at, text.length), length: 0))) }
        return at < NSMaxRange(lines)
    }

    // MARK: - Columns

    /// The caret is on these paragraphs now. Measures the tables that changed
    /// again, but not while the line that is written is still the same: the
    /// other rows would move with every key.
    ///
    /// - Returns: the tables whose columns changed.
    func settle(around shown: [NSRange]) -> [NSRange] {
        guard !all.isEmpty else { return [] }
        let shown = shown.filter { $0.length > 0 }.sorted { $0.location < $1.location }
        var changed: [NSRange] = [], next = 0
        for table in all {
            while next < shown.count, NSMaxRange(shown[next]) <= table.range.location { next += 1 }
            let here = next < shown.count && shown[next].location < NSMaxRange(table.range) ? shown[next].location : nil
            if table.isStale, here == nil || here != table.writing {
                table.isStale = false
                if let old = table.columns {
                    table.columns = nil
                    if columns(of: table) != old { changed.append(table.range) }
                }
            }
            table.writing = here
        }
        return changed
    }

    /// The page got wider or narrower.
    func outOfDate() -> [NSRange] {
        guard !all.isEmpty else { return [] }
        let width = width, type = ContextTheme.typographyKey
        return all.compactMap { table in
            guard let columns = table.columns, abs(columns.width - width) > 0.5 || columns.type != type else { return nil }
            table.columns = nil
            return table.range
        }
    }

    private static let gap: CGFloat = 20

    func columns(of table: PageTable) -> PageTable.Columns {
        if let known = table.columns { return known }
        let made = measure(table)
        table.columns = made
        return made
    }

    private func measure(_ table: PageTable) -> PageTable.Columns {
        var out = PageTable.Columns(width: width, type: ContextTheme.typographyKey)
        guard let storage = view.textStorage, NSMaxRange(table.range) <= storage.length, table.rule < table.range.length, table.rows <= table.range.length else { return out }
        let text = storage.mutableString, scale = size / 18
        let rule = text.lineRange(for: NSRange(location: table.range.location + table.rule, length: 0))
        let head = MarkdownTable.read(text, NSRange(location: table.range.location, length: table.rule)).cells.map(\.words)
        // A very long table is as its first rows are.
        var cells = head.map { _ in [NSRange]() }, at = table.range.location + table.rows, count = 0
        while at < NSMaxRange(table.range), count < 300 {
            let line = text.lineRange(for: NSRange(location: at, length: 0))
            for (index, cell) in MarkdownTable.read(text, line).cells.enumerated() {
                if index == cells.count { cells.append([]) }
                if cell.words.length > 0 { cells[index].append(cell.words) }
            }
            at = NSMaxRange(line)
            count += 1
        }
        let written = MarkdownTable.alignments(text, rule: rule)
        out.alignments = cells.indices.map { $0 < written.count ? written[$0] : .left }
        out.isRanked = cells.map { cells in !cells.isEmpty && cells.allSatisfy { $0.length < 14 && CellText.rank(Self.plain(text.substring(with: $0))) != nil } }
        out.names = cells.indices.map { $0 < head.count ? words(head[$0]) : NSAttributedString() }
        // The longest ones, measured. Marks that aren't drawn have no width.
        let needs = cells.indices.map { index -> CGFloat in
            let longest = cells[index].sorted { ($0.length, $1.location) > ($1.length, $0.location) }.prefix(4).map { words($0).size().width }.max() ?? 0
            return max(24 * scale, ceil(out.names[index].size().width), ceil(longest) + (out.isRanked[index] ? Self.dotRoom * scale : 0)) + 1
        }
        let room = width - CGFloat(max(0, cells.count - 1)) * Self.gap * scale
        out.widths = needs
        let least = needs.map { min($0, 72 * scale) }
        if needs.reduce(0, +) < room {
            // What is left over goes to the columns of words.
            let wide = needs.indices.filter { !out.isRanked[$0] && out.alignments[$0] == .left }, takers = wide.isEmpty ? Array(needs.indices) : wide
            let more = (room - needs.reduce(0, +)) / CGFloat(max(1, takers.count))
            for index in takers { out.widths[index] += more }
        } else if least.reduce(0, +) > room {
            out.isStacked = true
        } else {
            // Short columns keep what they need, and the long ones share the rest.
            var open = Set(needs.indices), left = room
            while true {
                let share = left / CGFloat(max(1, open.count)), short = open.filter { needs[$0] <= share }
                guard !short.isEmpty, short.count < open.count else {
                    for index in open { out.widths[index] = share }
                    break
                }
                for index in short { left -= needs[index] }
                open.subtract(short)
            }
        }
        var x: CGFloat = 0
        for width in out.widths {
            out.lefts.append(x)
            x += width + Self.gap * scale
        }
        return out
    }

    private static let dotRoom: CGFloat = 16

    private static func plain(_ words: String) -> String { words.trimmingCharacters(in: CharacterSet(charactersIn: "*_`")) }

    /// Words of the storage as they are drawn: without their marks.
    private func words(_ range: NSRange) -> NSAttributedString {
        guard let storage = view.textStorage, range.length > 0 else { return NSAttributedString() }
        let words = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        words.enumerateAttribute(.quietMark, in: NSRange(location: 0, length: words.length)) { mark, part, _ in
            if mark != nil { words.setAttributes(QuietMarks.nothing, range: part) }
        }
        return Self.oneLine(words)
    }

    /// A tab in a cell is a space there, and its letters have no paragraph.
    private static func oneLine(_ words: NSMutableAttributedString) -> NSAttributedString {
        for index in 0..<words.length where words.mutableString.character(at: index) == 0x09 {
            words.mutableString.replaceCharacters(in: NSRange(location: index, length: 1), with: " ")
        }
        words.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: words.length))
        return words
    }

    // MARK: - One line

    /// Whether a line has its place in the columns of a table. One with more
    /// cells than there are columns shows its Markdown: nothing is to be lost.
    func hasPlace(_ range: NSRange) -> Bool {
        guard let table = table(at: range.location), let text = view.textStorage?.mutableString else { return false }
        return table.part(at: range.location) != .row || MarkdownTable.read(text, range).cells.count <= columns(of: table).widths.count
    }

    /// A line of a table as it is drawn. Nil when TextKit's own way will do.
    ///
    /// - Parameter drawn: the paragraph; its marks have no width already,
    ///   unless it shows its Markdown.
    func paragraph(_ range: NSRange, drawn: NSMutableAttributedString, showsMarkdown: Bool) -> TableParagraph? {
        guard let table = table(at: range.location), NSMaxRange(range) <= NSMaxRange(table.range), drawn.length == range.length, let storage = view.textStorage else { return nil }
        let part = table.part(at: range.location), columns = columns(of: table), scale = size / 18
        var line = TableLine()
        line.hasLine = part == .row
        line.width = columns.width
        line.showsMarkdown = showsMarkdown
        let whole = NSRange(location: 0, length: drawn.length)
        func made() -> TableParagraph {
            let made = TableParagraph(attributedString: drawn)
            made.line = line
            return made
        }
        if showsMarkdown { return line.hasLine ? made() : nil }
        guard part != .rule else {
            // Of no height, its line break too.
            drawn.setAttributes(QuietMarks.nothing, range: whole)
            drawn.addAttribute(.paragraphStyle, value: NSParagraphStyle.default, range: whole)
            return made()
        }
        let read = MarkdownTable.read(drawn.mutableString, whole)
        guard read.cells.count <= columns.widths.count else { return nil }
        let isHead = part == .head, font = ContextTheme.tableFont(isHead: isHead), base = ContextTheme.tableParagraph(isHead: isHead)
        // The first line of a page has no room above it.
        let below = size * CanvasTypography.tableRowSpacing, room = range.location == 0 ? 0 : below, tall = size * CanvasTypography.tableLineHeight, extra = max(0, tall - ContextTheme.naturalLine(font))
        let texts = read.cells.map { cell in Self.oneLine(NSMutableAttributedString(attributedString: drawn.attributedSubstring(from: cell.words))) }
        func color(_ index: Int) -> ThemeToken? {
            columns.isRanked[index] && !isHead && read.cells[index].words.length > 0 ? CellText.rank(Self.plain(storage.mutableString.substring(with: NSRange(location: range.location + read.cells[index].words.location, length: read.cells[index].words.length))))?.token : nil
        }
        func indent(_ index: Int) -> CGFloat { columns.isRanked[index] && !isHead ? Self.dotRoom * scale : 0 }
        let widths = texts.map { $0.length > 0 ? $0.size().width : 0 }
        line.baseline = room + extra / 2 + font.ascender

        if !columns.isStacked, zip(widths, columns.widths).enumerated().allSatisfy({ $0.element.0 + indent($0.offset) <= $0.element.1 + 0.5 }) {
            guard let style = base.mutableCopy() as? NSMutableParagraphStyle else { return nil }
            style.lineBreakMode = .byClipping
            var stops: [NSTextTab] = []
            for (index, cell) in read.cells.enumerated() {
                let left = columns.lefts[index], alignment = columns.alignments[index]
                if index > 0 || alignment != .left, let bar = cell.bar {
                    drawn.mutableString.replaceCharacters(in: NSRange(location: bar, length: 1), with: "\t")
                    switch alignment {
                    case .left: stops.append(NSTextTab(textAlignment: .left, location: left + indent(index)))
                    case .center: stops.append(NSTextTab(textAlignment: .center, location: left + columns.widths[index] / 2))
                    case .right: stops.append(NSTextTab(textAlignment: .right, location: left + columns.widths[index]))
                    }
                } else if index == 0 {
                    style.firstLineHeadIndent = indent(0)
                }
                if let color = color(index) {
                    let start = switch alignment {
                    case .left: left + indent(index)
                    case .center: left + (columns.widths[index] - widths[index]) / 2
                    case .right: left + columns.widths[index] - widths[index]
                    }
                    line.dots.append((NSPoint(x: start - Self.dotRoom * scale, y: room + tall / 2), color))
                }
            }
            style.tabStops = stops
            // A tab in a cell would go to the next column.
            for cell in read.cells {
                for index in cell.words.location..<NSMaxRange(cell.words) where drawn.mutableString.character(at: index) == 0x09 {
                    drawn.mutableString.replaceCharacters(in: NSRange(location: index, length: 1), with: " ")
                }
            }
            drawn.addAttribute(.paragraphStyle, value: style, range: whole)
            return made()
        }

        // Fixed lines have their spare room above the letters; half of it is to
        // be below them.
        func set(_ text: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat, alignment: NSTextAlignment = .left, words: NSRange?) -> CGFloat {
            let style = NSMutableParagraphStyle(), copy = NSMutableAttributedString(attributedString: text)
            style.minimumLineHeight = tall
            style.maximumLineHeight = tall
            style.alignment = alignment
            let all = NSRange(location: 0, length: copy.length)
            copy.addAttribute(.paragraphStyle, value: style, range: all)
            copy.enumerateAttribute(.link, in: all) { link, part, _ in
                if link != nil { copy.addAttributes([.foregroundColor: ContextTheme.color(.accent), .underlineStyle: NSUnderlineStyle.single.rawValue], range: part) }
            }
            copy.removeAttribute(.link, range: all)
            let high = max(tall, ceil(copy.boundingRect(with: NSSize(width: max(1, width), height: 100_000), options: [.usesLineFragmentOrigin]).height))
            line.cells.append(.init(text: copy, frame: NSRect(x: x, y: room + y - extra / 2, width: width, height: high), words: words))
            return high
        }
        var high = tall
        if !columns.isStacked {
            for (index, cell) in read.cells.enumerated() where cell.words.length > 0 {
                let alignment: NSTextAlignment = switch columns.alignments[index] { case .left: .left; case .center: .center; case .right: .right }
                high = max(high, set(texts[index], x: columns.lefts[index] + indent(index), y: 0, width: columns.widths[index] - indent(index), alignment: alignment, words: cell.words))
                if let color = color(index) { line.dots.append((NSPoint(x: columns.lefts[index], y: room + tall / 2), color)) }
            }
        } else if isHead {
            // The names stand before the words of every row. Here they are in
            // a row of their own, to be found and changed.
            var x: CGFloat = 0, y: CGFloat = 0
            for (index, cell) in read.cells.enumerated() where cell.words.length > 0 {
                let wide = min(ceil(widths[index]) + 1, columns.width)
                if x > 0, x + wide > columns.width { (x, y) = (0, y + tall) }
                y += set(texts[index], x: x, y: y, width: wide, words: cell.words) - tall
                x += wide + Self.gap * scale
            }
            high = y + tall
        } else {
            let names = columns.names, wide = min(ceil(names.map { $0.length > 0 ? $0.size().width : 0 }.max() ?? 0) + 1, columns.width * 0.4), left = wide + 14 * scale
            var y: CGFloat = 0
            for (index, cell) in read.cells.enumerated() where cell.words.length > 0 {
                // Smaller letters sit lower in a line of the same height.
                let name = names[index].length > 0 ? set(names[index], x: 0, y: y + font.descender - ContextTheme.tableFont(isHead: true).descender, width: wide, words: nil) : 0
                let value = set(texts[index], x: left + indent(index), y: y, width: columns.width - left - indent(index), words: cell.words)
                if let color = color(index) { line.dots.append((NSPoint(x: left, y: room + y + tall / 2), color)) }
                y += max(name, value)
            }
            high = max(tall, y)
        }
        line.rows = max(1, Int((high / tall).rounded()))
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = high
        style.maximumLineHeight = high
        style.paragraphSpacingBefore = room
        style.paragraphSpacing = below
        style.lineBreakMode = .byClipping
        drawn.setAttributes(QuietMarks.nothing, range: whole)
        drawn.addAttribute(.paragraphStyle, value: style, range: whole)
        return made()
    }

    /// Left edges and widths of the columns, one after the other, and the dots
    /// of a row, for the lens over it. Nil where the page has no columns.
    func look(ofRowAt range: NSRange) -> (columns: [CGFloat], dots: [Int: ThemeToken])? {
        guard let table = table(at: range.location), let text = view.textStorage?.mutableString else { return nil }
        let columns = columns(of: table)
        guard !columns.isStacked, !columns.widths.isEmpty else { return nil }
        var dots: [Int: ThemeToken] = [:]
        if table.part(at: range.location) == .row {
            for (index, cell) in MarkdownTable.read(text, range).cells.enumerated() where index < columns.isRanked.count && columns.isRanked[index] {
                dots[index] = CellText.rank(Self.plain(text.substring(with: cell.words)))?.token
            }
        }
        return (zip(columns.lefts, columns.widths).flatMap { [$0, $1] }, dots)
    }

    // MARK: - The mouse

    /// What a click means on a line that is drawn as a table's.
    struct Hit {
        /// The words of the cell, in the page's text.
        var words: NSRange
        /// The place, unless AppKit found the right one by itself.
        var index: Int?
        /// The letter under the point, in a cell that is drawn by itself.
        var letter: Int?
        /// The cells are drawn by themselves, and AppKit knows nothing of them.
        var isDrawn: Bool
    }

    /// `near` is where AppKit put the caret, or would. Nil on other lines.
    func hit(at point: NSPoint, near index: Int) -> Hit? {
        guard let text = view.textStorage?.mutableString, let layout = view.textLayoutManager, text.length > 0 else { return nil }
        let row = text.lineRange(for: NSRange(location: min(index, text.length), length: 0)), first = row.location
        guard let table = table(at: first), table.part(at: first) != .rule, let start = layout.location(layout.documentRange.location, offsetBy: first),
              let fragment = layout.textLayoutFragment(for: start) as? TableFragment, let line = fragment.line, !line.showsMarkdown else { return nil }
        let origin = view.textContainerOrigin
        let place = NSPoint(x: point.x - origin.x - (view.textContainer?.lineFragmentPadding ?? 0), y: point.y - origin.y - fragment.layoutFragmentFrame.minY)
        let columns = columns(of: table), cells = MarkdownTable.read(text, row).cells
        // Half of the space between two columns belongs to each.
        let half = Self.gap * size / 36, number = columns.lefts.prefix(cells.count).lastIndex { $0 - half <= place.x } ?? 0
        if !line.cells.isEmpty {
            // An empty one isn't drawn, and is there to be clicked.
            if !columns.isStacked, cells.indices.contains(number), cells[number].words.length == 0 {
                return Hit(words: cells[number].words, index: MarkdownTable.end(of: cells[number]), isDrawn: true)
            }
            func off(_ frame: NSRect) -> CGFloat {
                let y = max(frame.minY - place.y, place.y - frame.maxY, 0), x = max(frame.minX - place.x, place.x - frame.maxX, 0)
                return y * 10_000 + x
            }
            guard let cell = line.cells.filter({ $0.words != nil }).min(by: { off($0.frame) < off($1.frame) }), var words = cell.words else { return nil }
            words.location += first
            let (index, letter) = Self.letter(at: NSPoint(x: place.x - cell.frame.minX, y: place.y - cell.frame.minY), in: cell)
            return Hit(words: words, index: words.location + index, letter: letter.map { words.location + $0 }, isDrawn: true)
        }
        guard !cells.isEmpty, cells.count <= columns.lefts.count else { return nil }
        let words = cells[number].words, isInside = words.length > 0 && index >= words.location && index <= NSMaxRange(words)
        return Hit(words: words, index: isInside ? nil : words.length == 0 ? MarkdownTable.end(of: cells[number]) : index < words.location ? words.location : NSMaxRange(words), isDrawn: false)
    }

    /// The place nearest to a point, and the letter that is right there.
    private static func letter(at point: NSPoint, in cell: TableLine.Cell) -> (place: Int, letter: Int?) {
        withLayout(of: cell) { layout, container in
            let text = cell.text.string as NSString
            var part: CGFloat = 0
            let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &part)
            guard index < text.length else { return (text.length, nil) }
            let isThere = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil), in: container).contains(point)
            return (part > 0.5 ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: index)) : index, isThere ? index : nil)
        }
    }

    /// The words of such a cell, laid out as they are drawn.
    private static func withLayout<T>(of cell: TableLine.Cell, _ body: (NSLayoutManager, NSTextContainer) -> T) -> T {
        let storage = NSTextStorage(attributedString: cell.text), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: cell.frame.width, height: 0))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        return withExtendedLifetime(storage) { body(layout, container) }
    }

    /// Where words are in a cell that is drawn by itself, one box for each of
    /// its rows, from the view's corner. Nil where the paragraph's own letters
    /// show, and TextKit knows.
    func boxes(of range: NSRange) -> [NSRect]? {
        guard let text = view.textStorage?.mutableString, let layout = view.textLayoutManager, NSMaxRange(range) <= text.length else { return nil }
        let first = text.lineRange(for: NSRange(location: range.location, length: 0)).location
        guard table(at: first) != nil, let start = layout.location(layout.documentRange.location, offsetBy: first),
              let fragment = layout.textLayoutFragment(for: start) as? TableFragment, let line = fragment.line, !line.showsMarkdown, !line.cells.isEmpty else { return nil }
        let place = NSRange(location: range.location - first, length: range.length)
        guard let cell = line.cells.first(where: { cell in cell.words.map { $0.location <= place.location && NSMaxRange(place) <= NSMaxRange($0) } ?? false }), let words = cell.words else { return [] }
        let corner = NSPoint(
            x: view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0) + cell.frame.minX, y: view.textContainerOrigin.y + fragment.layoutFragmentFrame.minY + cell.frame.minY)
        return Self.withLayout(of: cell) { layout, container in
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: place.location - words.location, length: place.length), actualCharacterRange: nil)
            var out: [NSRect] = []
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { box, _ in
                out.append(box.offsetBy(dx: corner.x, dy: corner.y))
            }
            return out
        }
    }

    // MARK: - The keyboard

    /// Where ⇥ and ⇧⇥ go from a place in a table: the next or the last cell,
    /// also on the next line. Nil outside a table, and the place itself where
    /// there is no other cell.
    func cell(from place: Int, forward: Bool) -> Int? {
        guard let text = view.textStorage?.mutableString else { return nil }
        let line = text.lineRange(for: NSRange(location: place, length: 0))
        guard let table = table(at: line.location) else { return nil }
        let cells = MarkdownTable.read(text, line).cells
        if table.part(at: line.location) != .rule, let here = cells.lastIndex(where: { ($0.bar ?? -1) < place }) ?? (cells.isEmpty ? nil : 0) {
            let next = forward ? here + 1 : here - 1
            if cells.indices.contains(next) { return MarkdownTable.end(of: cells[next]) }
        }
        var other = line
        repeat {
            let at = forward ? NSMaxRange(other) : other.location - 1
            guard at >= table.range.location, at < NSMaxRange(table.range), NSMaxRange(other) > other.location else { return place }
            other = text.lineRange(for: NSRange(location: at, length: 0))
        } while table.part(at: other.location) == .rule
        let there = MarkdownTable.read(text, other).cells
        return (forward ? there.first : there.last).map(MarkdownTable.end) ?? place
    }
}
