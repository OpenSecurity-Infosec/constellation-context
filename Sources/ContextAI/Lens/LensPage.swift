import CryptoKit
import Foundation

/// One line of a page, which is what a lens shows another way: a paragraph, an
/// item of a list, a heading, a row of a table. With soft line breaks in it, it
/// is one all the same: the page sets it as one piece.
public struct LensPassage: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case title, heading(Int), text, item, quote
        case row, head
        /// The line of dashes under a table's head, or a rule.
        case rule
        case code, properties
        /// Nothing but `%%…%%` or `<!-- … -->`: never drawn by any reader.
        case comment
        /// A picture, a command, only tags: nothing to say another way.
        case other
    }

    public struct Cell: Equatable, Sendable {
        /// In the page's text.
        public var range: NSRange
        /// The words as they are read, without Markdown's marks.
        public var words: String
    }

    /// The line without its break.
    public var range: NSRange
    public var kind: Kind
    /// The mark a list item or a heading begins with, as the page has it.
    public var mark = ""
    /// The words: one cell, or as many as the row has.
    public var cells: [Cell]
    /// What the columns are called.
    public var columns: [String] = []
    /// Which table of the page it is a row of.
    public var table: Int?
    /// A note to oneself, or under a heading that says so.
    public var isForSelf = false
    /// There is a comment in the line, beside its words. It is in none of
    /// `cells`, so it is never sent, shown or read out.
    public var hasComment = false
    /// The cells under a head that says they are for oneself: "Internal note".
    public var selfCells: Set<Int> = []

    init(range: NSRange, kind: Kind, mark: String = "", cells: [Cell]) {
        (self.range, self.kind, self.mark, self.cells) = (range, kind, mark, cells)
    }

    /// A row of a table that the page draws itself, and that is nowhere in its
    /// text.
    public init(row words: [String], columns: [String]) {
        self.init(range: NSRange(location: 0, length: 0), kind: .row, cells: words.map { Cell(range: NSRange(location: 0, length: 0), words: LensText.shown($0)) })
        self.columns = columns
        hasComment = zip(words, cells).contains { LensText.plain($0) != $1.words }
        findSelfCells()
        isForSelf = cells.contains { LensText.isForSelf($0.words) }
    }

    mutating func findSelfCells() { selfCells = Set(columns.indices.filter { cells.indices.contains($0) && LensText.isForSelf(column: columns[$0]) }) }

    /// The words of each cell for somebody else, and for a model.
    public var openWords: [String] { cells.enumerated().map { selfCells.contains($0) ? "" : $1.words } }
    /// Something in it is not for everybody who looks through the lens.
    public var holdsBack: Bool { hasComment || !selfCells.isEmpty }

    public var words: String { cells.map(\.words).filter { !$0.isEmpty }.joined(separator: " | ") }

    /// Over everything a model gets of it, so equal hashes mean equal answers.
    public var hash: String {
        let parts = ["\(kind)"] + columns + ["|"] + openWords
        return SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// There are words in it that a model could say another way.
    public var isAskable: Bool {
        switch kind {
        case .text, .item, .quote, .heading, .row: !isForSelf && !openCells.isEmpty
        case .title, .head, .rule, .code, .properties, .comment, .other: false
        }
    }

    /// The cells that may be said another way. A cell of one word is a number,
    /// a name or a severity: it always stays as the page has it.
    public var openCells: [Int] { cells.indices.filter { !selfCells.contains($0) && LensText.wordCount(cells[$0].words) > 1 } }
}

/// The lines of one text, in order.
public struct LensPage: Equatable, Sendable {
    public var passages: [LensPassage]

    /// The line that begins at or holds this place.
    public func index(at place: Int) -> Int? {
        var low = 0, high = passages.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(passages[middle].range) < place { low = middle + 1 } else { high = middle }
        }
        return low < passages.count && passages[low].range.location <= place ? low : nil
    }

    /// Every line with a word in it. Reads the text once from the top.
    public static func read(_ text: String, titlesFirstLine: Bool = true) -> LensPage {
        var out: [LensPassage] = [], table = -1, head: [String] = [], inTable = false
        var fence: (mark: Character, count: Int)?, inMath = false, commentEnd: String?, properties = Properties.maybe
        var hasTitle = !titlesFirstLine
        /// The level of the heading above that says its part is for oneself.
        var selfLevel: Int?
        /// The same under a line that only looks like a heading ("**Private**"),
        /// the line that began it, and the level of a heading that ends it.
        var selfPart: (line: Int, level: Int)?
        /// The level of the last heading that is not the title.
        var section: Int?
        /// The note to oneself above, while it goes on.
        var reach: SelfReach?
        /// The code or formula that is open belongs to one.
        var isTaken = false
        let ns = text as NSString
        var lines: [NSRange] = [], at = 0
        while at < ns.length {
            var end = 0, content = 0
            ns.getLineStart(nil, end: &end, contentsEnd: &content, for: NSRange(location: at, length: 0))
            lines.append(NSRange(location: at, length: content - at))
            at = end
        }
        let hasHeader = lines.first.map { ns.substring(with: $0) }.map { $0.trimmingCharacters(in: .whitespaces) == "---" } == true
            && lines.dropFirst().prefix(200).contains { ns.substring(with: $0).trimmingCharacters(in: .whitespaces) == "---" }
        if !hasHeader { properties = .none }

        for (index, range) in lines.enumerated() {
            var line = ns.substring(with: range), bare = line.trimmingCharacters(in: .whitespaces), hasComment = false
            func add(_ kind: LensPassage.Kind, mark: String = "", cells: [LensPassage.Cell]? = nil, isForSelf: Bool = false) {
                let words = LensText.plain(String(line.dropFirst(mark.count)))
                var passage = LensPassage(range: range, kind: kind, mark: mark, cells: cells ?? [.init(range: range, words: words)])
                passage.isForSelf = isForSelf || selfLevel != nil || selfPart != nil
                passage.hasComment = hasComment
                out.append(passage)
            }
            /// Whether the note to oneself above has this line too.
            func isReached() -> Bool {
                guard var now = reach else { return false }
                let isOne = now.takes(mark: LensText.mark(of: line), indent: LensText.indent(of: line))
                reach = isOne ? now : nil
                return isOne
            }
            if properties != .none {
                add(.properties)
                if properties == .maybe { properties = .inside } else if bare == "---" { properties = .none }
                continue
            }
            if let open = fence {
                add(.code, isForSelf: isTaken)
                let run = bare.prefix { $0 == open.mark }.count
                if run >= open.count, run == bare.count { fence = nil }
                continue
            }
            if inMath { add(.code, isForSelf: isTaken); if bare.hasSuffix("$$") { inMath = false }; continue }
            if commentEnd == LensText.unended, bare.isEmpty { commentEnd = nil }
            if commentEnd == nil, bare.isEmpty { inTable = false; reach?.isAfterGap = true; continue }
            if commentEnd == nil, let first = bare.first, first == "`" || first == "~" {
                let run = bare.prefix { $0 == first }.count
                if run >= 3 { fence = (first, run); isTaken = isReached(); add(.code, isForSelf: isTaken); continue }
            }
            if commentEnd == nil, bare.hasPrefix("$$") { inMath = !(bare.count > 3 && bare.hasSuffix("$$")); isTaken = isReached(); add(.code, isForSelf: isTaken); continue }
            // Comments go before anything else is read in the line: they may
            // stand in the middle of it, and go on in the next ones.
            if commentEnd != nil || line.contains("%%") || line.contains("<!--") {
                let (without, end) = LensText.withoutComments(line, open: commentEnd) { mark, isAtStart in
                    // One without an end hides the rest of its paragraph.
                    let after = NSRange(location: NSMaxRange(range), length: ns.length - NSMaxRange(range))
                    return isAtStart || ns.range(of: mark, options: .literal, range: after).location != NSNotFound
                }
                commentEnd = end
                hasComment = without != line
                (line, bare) = (without, without.filter { $0 != LensText.gone }.trimmingCharacters(in: .whitespaces))
                if bare.isEmpty { add(.comment); continue }
            }

            // A table is known by the line of dashes under its head.
            let next = index + 1 < lines.count ? ns.substring(with: lines[index + 1]) : ""
            if inTable, line.contains("|") {
                let goesOn = isReached()
                if LensText.isDashes(line) { add(.rule, isForSelf: goesOn); out[out.count - 1].table = table; continue }
                let cells = LensText.cells(line, at: range.location)
                add(.row, cells: cells, isForSelf: goesOn || cells.contains { LensText.isForSelf($0.words) })
                out[out.count - 1].columns = head
                out[out.count - 1].findSelfCells()
                out[out.count - 1].table = table
                continue
            }
            inTable = false
            if line.contains("|"), next.contains("|"), LensText.isDashes(next) {
                let cells = LensText.cells(line, at: range.location)
                (table, head, inTable) = (table + 1, cells.map(\.words), true)
                add(.head, cells: cells, isForSelf: isReached())
                out[out.count - 1].table = table
                continue
            }

            let level = bare.prefix { $0 == "#" }.count
            if (1...6).contains(level), bare.dropFirst(level).first.map({ $0 == " " || $0 == "\t" }) ?? true {
                let mark = String(line.prefix { $0 == " " || $0 == "\t" || $0 == "#" })
                let isTitle = !hasTitle
                hasTitle = true
                if let inside = selfLevel, level <= inside { selfLevel = nil }
                let isForSelf = !isTitle && LensText.isForSelf(heading: LensText.plain(String(line.dropFirst(mark.count))))
                if isForSelf, selfLevel == nil { selfLevel = level }
                // A smaller heading may still belong to the part it is in.
                if let part = selfPart, level <= part.level { selfPart = nil }
                if !isTitle { section = level }
                reach = nil
                add(isTitle ? .title : .heading(level), mark: mark)
                continue
            }
            let mark = LensText.mark(of: line), isItem = LensText.isItem(mark), said = String(line.dropFirst(mark.count))
            if hasTitle, LensText.isRule(bare) {
                // A line under a heading's words belongs to them.
                if selfPart?.line != index - 1 { selfPart = nil }
                add(.rule)
                reach = nil
                continue
            }
            // Two ways to write a heading without "#": all of the line in bold,
            // or with a line under it.
            let isBold = LensText.isBold(said), isUnderlined = mark.isEmpty && LensText.isUnderline(next)
            let goesOn = isReached(), isLabel = LensText.isLabel(said, mayBeBare: hasTitle && (isBold || isUnderlined || !isItem))
            let isForSelf = goesOn || isLabel || LensText.isForSelf(said)
            // Its part goes on to a line across the page, or to a heading that
            // is surely not below it. Another line in bold may be one of its
            // own, "**Tom is leaving**", so that doesn't end it.
            if hasTitle, isLabel, mark.isEmpty, isUnderlined || isBold, selfPart == nil {
                selfPart = (index, isUnderlined ? (next.contains("=") ? 1 : 2) : section ?? 2)
            }
            if isForSelf, !goesOn {
                reach = SelfReach(
                    indent: LensText.indent(of: line), isItem: isItem && !mark.contains(">"), isQuote: mark.contains(">"), isLabel: isLabel, isPart: isLabel && LensText.isPart(said))
            } else if isLabel, !isItem {
                reach?.isLabel = true
                reach?.isPart = LensText.isPart(said)
                reach?.hasBlock = false
            }
            if !hasTitle { hasTitle = true; add(.title, isForSelf: isForSelf); continue }
            if bare.hasPrefix("![") || bare.hasPrefix("::") || bare.split(separator: " ").allSatisfy({ $0.hasPrefix("#") }) {
                add(.other, isForSelf: isForSelf)
            } else if mark.contains(">") {
                add(.quote, mark: mark, isForSelf: isForSelf)
            } else {
                add(mark.isEmpty ? .text : .item, mark: mark, isForSelf: isForSelf)
            }
        }
        return LensPage(passages: ns.rangeOfCharacter(from: CharacterSet(charactersIn: "\u{2028}\u{85}")).location != NSNotFound ? joined(out, in: ns) : out)
    }

    /// A soft line break ends a line but not the paragraph, which the page
    /// draws as one piece. So its lines are one passage: when one of them is
    /// for oneself, all of it is.
    private static func joined(_ lines: [LensPassage], in text: NSString) -> [LensPassage] {
        var out: [LensPassage] = []
        for line in lines {
            var start = 0, content = 0
            text.getParagraphStart(&start, end: nil, contentsEnd: &content, for: NSRange(location: line.range.location, length: 0))
            let whole = NSRange(location: start, length: content - start)
            guard whole != line.range else { out.append(line); continue }
            var line = line
            line.range = whole
            if let above = out.last, above.range == whole { out[out.count - 1] = above.joined(with: line) } else { out.append(line) }
        }
        return out
    }

    private enum Properties { case none, maybe, inside }

    /// How far a note to oneself reaches. The next line of the same thought is
    /// for oneself too, and so is what stands under it in a list. A new item
    /// beside it is not. A line that is only the label, "Note to self:", has
    /// the next block as well, over empty lines. "Private notes" are more than
    /// one: they have all the paragraphs up to a heading or a rule, or the one
    /// list that comes first.
    private struct SelfReach {
        var indent: Int
        var isItem: Bool
        var isQuote: Bool
        var isLabel: Bool
        var isPart: Bool
        /// What the label is for has begun, and whether that is a list.
        var hasBlock = false
        var isInList = false
        var beganWithList = false
        var isAfterGap = false

        mutating func takes(mark: String, indent: Int) -> Bool {
            let isNext = LensText.isItem(mark), isPlain = mark.allSatisfy(\.isWhitespace)
            defer { isAfterGap = false }
            if isItem { return indent > self.indent || (!isAfterGap && isPlain) }
            // The label stood in an item of a list, and this is the next one.
            if self.indent >= 2, indent < self.indent, isNext || isAfterGap { return false }
            if isAfterGap {
                guard isLabel, !hasBlock || (isInList && (isNext || indent >= 2)) || (isPart && !isQuote && !beganWithList) else { return false }
            } else if isQuote, !isPlain, !mark.contains(">") {
                return false
            }
            if !hasBlock { beganWithList = isNext }
            (hasBlock, isInList) = (true, isInList || isNext)
            return true
        }
    }
}

extension LensPassage {
    /// This line and the next one of the same paragraph.
    fileprivate func joined(with next: LensPassage) -> LensPassage {
        var all = self
        switch (kind, next.kind) {
        case (.properties, _), (_, .properties): all.kind = .properties
        case (.comment, .comment), (.code, .code), (_, .comment): break
        case (.comment, _): (all.kind, all.mark) = (next.kind, next.mark)
        case (.title, .text), (.title, .item), (.title, .quote), (.heading, .text), (.heading, .item), (.heading, .quote): break
        case (.text, .text), (.text, .item), (.text, .quote), (.item, .text), (.item, .item), (.item, .quote), (.quote, .text), (.quote, .item), (.quote, .quote): break
        default: (all.kind, all.mark) = (.other, "")
        }
        all.hasComment = hasComment || next.hasComment || (kind == .comment) != (next.kind == .comment)
        all.isForSelf = isForSelf || next.isForSelf || !selfCells.isEmpty || !next.selfCells.isEmpty
        all.cells = [Cell(range: range, words: [words, next.words].filter { !$0.isEmpty }.joined(separator: " "))]
        (all.columns, all.table, all.selfCells) = ([], nil, [])
        return all
    }
}

/// Small questions about one line.
public enum LensText {
    public static func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// The words as they are read: no stars, no brackets, no addresses, and not
    /// what is struck out: without its line it would count again.
    public static func plain(_ text: String) -> String { plain(text, withStruck: false) }

    private static func plain(_ text: String, withStruck: Bool) -> String {
        // Most lines have no mark at all. 0xEE is the first byte of `gone`.
        guard text.utf8.contains(where: { $0 == 0xEE || marking.contains($0) }) else { return text.trimmingCharacters(in: .whitespaces) }
        var out = text
        // A space before what is gone goes with it.
        if out.contains(gone) { out = out.replacingOccurrences(of: "(?<![ \\t])[ \\t]*+\(gone)+", with: "", options: .regularExpression) }
        if !withStruck { out = withoutStruck(out) }
        for (pattern, with) in marks {
            guard let pattern, out.contains(where: { "*_`[]\\!~=".contains($0) }) else { continue }
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: with)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static let marking = Set("*_`[]\\!~=".utf8)

    /// Looks no further than the last mark that can end one: a line may have
    /// thousands that end nothing.
    private static func withoutStruck(_ text: String) -> String {
        var out = text
        for pattern in struck {
            var end = out.endIndex
            while let mark = out.range(of: "~~", options: [.backwards, .literal], range: out.startIndex..<end) {
                end = mark.lowerBound
                guard end > out.startIndex, !out[out.index(before: end)].isWhitespace else { continue }
                // The marks around it may stand behind it.
                let last = out.index(mark.upperBound, offsetBy: 3, limitedBy: out.endIndex) ?? out.endIndex
                out = pattern?.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..<last, in: out), withTemplate: "") ?? out
                break
            }
        }
        return out
    }

    // A run of spaces is looked at once, from its first one.
    private static let struck: [NSRegularExpression?] = [
        "(?<![ \\t])[ \\t]*+(\\*{1,3}|_{1,3}|==)~~(?=\\S)(?:.+?)(?<=\\S)~~\\1", "(?<=[*_=(\\[])~~(?=\\S)(?:.+?)(?<=\\S)~~[ \\t]*", "(?<![ \\t])[ \\t]*+~~(?=\\S)(?:.+?)(?<=\\S)~~",
    ].map { try? NSRegularExpression(pattern: $0) }

    private static let marks: [(NSRegularExpression?, String)] = [
        ("!?\\[\\[(?:[^\\[\\]\\n|]*\\\\?\\|)?([^\\[\\]\\n|]+)\\]\\]", "$1"),
        ("!?\\[([^\\[\\]\\n]+)\\]\\([^()\\n]*\\)", "$1"),
        ("(\\*\\*\\*|\\*\\*|__|~~|==)(?=\\S)(.{1,2000}?)(?<=\\S)\\1", "$2"),
        ("(?<![\\w*])\\*(?=[^\\s*])([^*\\n]+?)(?<=\\S)\\*(?![\\w*])", "$1"),
        ("(?<![\\w_])_(?=[^\\s_])([^_\\n]+?)(?<=\\S)_(?![\\w_])", "$1"),
        ("`+([^`\\n]+)`+", "$1"),
        ("\\\\([|*_`\\[\\]#])", "$1"),
    ].map { (try? NSRegularExpression(pattern: $0.0), $0.1) }

    /// Stands for each letter of a comment, so that every other letter of the
    /// line keeps its place. Nobody types it.
    static let gone: Character = "\u{E0F0}"

    /// The words of a text that isn't in the page, without comments and marks.
    static func shown(_ text: String) -> String {
        guard text.contains("%%") || text.contains("<!--") else { return plain(text) }
        return plain(withoutComments(text, open: nil) { _, _ in true }.line)
    }

    /// The line with its comments crossed out, and the mark that ends the one
    /// that goes on in the next line. `open` is the one that began before.
    /// Marks in code are words.
    static func withoutComments(_ line: String, open: String?, goesOn: (_ end: String, _ isAtStart: Bool) -> Bool) -> (line: String, open: String?) {
        let ns = line as NSString
        var out = "", at = 0, open = open
        func find(_ mark: String, from: Int) -> Int? {
            guard from < ns.length else { return nil }
            let found = ns.range(of: mark, options: .literal, range: NSRange(location: from, length: ns.length - from)).location
            return found == NSNotFound ? nil : found
        }
        func cross(to end: Int) { out += String(repeating: gone, count: end - at); at = end }
        while at < ns.length {
            if let end = open {
                guard let close = find(end, from: at) else { cross(to: ns.length); return (out, end) }
                cross(to: close + (end as NSString).length)
                open = nil
                continue
            }
            let next = [find("%%", from: at).map { ($0, "%%", 2) }, find("<!--", from: at).map { ($0, "-->", 4) }].compactMap { $0 }.min { $0.0 < $1.0 }
            guard let (place, end, length) = next else { break }
            // Code before it, and whether it holds the mark.
            if let tick = find("`", from: at), tick < place {
                var run = 0
                while tick + run < ns.length, ns.character(at: tick + run) == 0x60 { run += 1 }
                let after = find(String(repeating: "`", count: run), from: tick + run).map { $0 + run } ?? tick + run
                out += ns.substring(with: NSRange(location: at, length: after - at))
                at = after
                continue
            }
            out += ns.substring(with: NSRange(location: at, length: place - at))
            at = place
            if let close = find(end, from: place + length) { cross(to: close + (end as NSString).length); continue }
            let isAtStart = ns.substring(to: place).allSatisfy(\.isWhitespace), goesOn = goesOn(end, isAtStart)
            cross(to: ns.length)
            return (out, goesOn ? end : unended)
        }
        return (out + ns.substring(from: at), open)
    }

    /// Ends nowhere but at the next empty line.
    static let unended = "\n"

    /// `- `, `3. `, `> `, `- [ ] ` with the spaces before it.
    static func mark(of line: String) -> String {
        guard let itemMark, let match = itemMark.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return "" }
        return (line as NSString).substring(with: match.range)
    }

    private static let itemMark = try? NSRegularExpression(pattern: "^[ \\t]*(?:>[ \\t]?)*(?:(?:[-+*]|[0-9]{1,9}[.)])[ \\t]+(?:\\[[ xX]\\][ \\t]+)?)?")

    static func indent(of line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

    /// Whether the mark is one of a list, and not only of a quote.
    static func isItem(_ mark: String) -> Bool { mark.contains { !$0.isWhitespace && $0 != ">" } }

    /// All of the line is in bold or underlined.
    static func isBold(_ text: String) -> Bool {
        guard text.contains("**") || text.contains("__") || text.contains("<") else { return false }
        return text.filter { $0 != gone }.range(of: "^\\s*(?:\\*\\*|__|<u>|<b>|<strong>)+(?:(?!\\*\\*|__).)+?(?:\\*\\*|__|</u>|</b>|</strong>)+[*_:\\s]*$", options: .regularExpression) != nil
    }

    /// The line under the words of a heading.
    static func isUnderline(_ line: String) -> Bool {
        let bare = line.trimmingCharacters(in: .whitespaces)
        return bare.count >= 2 && (bare.allSatisfy { $0 == "-" } || bare.allSatisfy { $0 == "=" })
    }

    static func isDashes(_ line: String) -> Bool {
        line.contains("-") && line.contains("|") && line.allSatisfy { "|:- \t".contains($0) }
    }

    static func isRule(_ bare: String) -> Bool {
        let marks = Set(bare.filter { $0 != " " })
        return bare.count >= 3 && marks.count == 1 && marks.isSubset(of: ["-", "*", "_"])
    }

    /// The cells between the bars; `\|` and a bar in code are no border.
    static func cells(_ line: String, at start: Int) -> [LensPassage.Cell] {
        let units = Array(line.utf16), bar = UInt16(0x7C)
        var cuts: [Int] = [], inCode = false
        for (index, unit) in units.enumerated() {
            if unit == 0x60 { inCode.toggle() }
            if unit == bar, !inCode, index == 0 || units[index - 1] != 0x5C { cuts.append(index) }
        }
        let ns = line as NSString
        var edges = [-1] + cuts + [units.count]
        func isBlank(_ from: Int, _ to: Int) -> Bool { from >= to || ns.substring(with: NSRange(location: from, length: to - from)).allSatisfy(\.isWhitespace) }
        if edges.count > 2, isBlank(0, edges[1]) { edges.removeFirst() }
        if edges.count > 2, isBlank(edges[edges.count - 2] + 1, units.count) { edges.removeLast() }
        return zip(edges, edges.dropFirst()).map { from, to in
            var low = from + 1, high = to
            while low < high, units[low] == 0x20 || units[low] == 0x09 { low += 1 }
            while high > low, units[high - 1] == 0x20 || units[high - 1] == 0x09 { high -= 1 }
            let part = NSRange(location: low, length: high - low)
            return .init(range: NSRange(location: start + low, length: part.length), words: plain(ns.substring(with: part)))
        }
    }

    // MARK: - Notes to oneself

    private static let selfStarts = [
        "self:", "private:", "internal:", "internal note", "internal only", "for me:", "for myself",
        "private)", "internal)", "private]", "internal]", "my own note", "own note:", "confidential:", "strictly confidential", "do not mention", "don't mention", "intern)", "privat)", "vertraulich:",
        "todo", "to do:", "to-do", "fixme", "notiz an mich", "notiz für mich", "intern:", "privat:",
    ]
    private static let selfAnywhere = [
        "not for the client", "do not share", "don't share", "do not send", "don't send this", "don't tell",
        "do not tell", "off the record", "between you and me", "internal only", "notiz an mich", "nicht für den kunden",
        "do not mention this", "don't mention this", "do not mention it", "don't mention it",
    ]
    private static let selfHeadings: Set<String> = [
        "private", "internal", "personal", "todo", "to do", "to-do", "to dos", "todos", "for me", "for myself", "intern", "privat", "self", "for internal use",
    ]

    /// No line without one of these is a note to oneself. Most lines have
    /// none, and to look closer takes long.
    private static let selfHint = try? NSRegularExpression(
        pattern: "self|privat|intern|personal|confiden|vertraulich|note|comment|remark|reminder|memo|thought|to.{0,2}do|fixme|for.{0,2}me|client|customer|mention|share|send|tell|record|between you"
            + "|notiz|bemerk|komment|anmerk|gedanke|kunde", options: .caseInsensitive)
    private static func maySayIt(_ text: String) -> Bool { text.contains(gone) || fits(selfHint, text) }

    /// "Private note", "internal comments", "reminder to self", "notes
    /// (internal)", "not for client", "for internal use only".
    private static let selfWords: String = {
        let own = "(?:private|internal|personal|confidential|own|my(?:\\s+own)?|interne?r?|eigener?|persönlicher?|meine?|vertrauliche)"
        let note = "(?:(?:note|comment|remark|reminder|memo|thought|todo|to-do)s?|notiz(?:en)?|bemerkung(?:en)?|kommentare?|anmerkung(?:en)?|gedanken)"
        return "(?:\(own)[\\s-]+\(note)|\(note)[\\s-]+(?:to|for)[\\s-]+(?:self|myself|me)|\(note)\\s+(?:an|für)\\s+mich"
            + "|(?:strictly\\s+|for\\s+)*internal[\\s-]+use(?:[\\s-]+only)?|(?:private|internal)[\\s-]+only|strictly\\s+(?:private|internal)"
            + "|nur\\s+(?:für\\s+)?(?:intern|privat)|(?:nur\\s+)?für\\s+(?:den\\s+)?internen\\s+gebrauch"
            + "|\(note)[\\s,–—-]*[(\\[]?(?:private|internal|personal|confidential|intern|privat|vertraulich)(?:\\s+only)?[)\\]]?+"
            + "|not\\s+for\\s+(?:the\\s+|our\\s+)?(?:client|customer)s?|nicht\\s+für\\s+(?:den\\s+|die\\s+)?kunden?)"
    }()
    private static let selfAbout = "(?:\\s*\\([^()]*\\)|\\s+(?:for|to|from|about|on|re|by|für|an|von|vom|zu|über)\\s[^:.]{1,40}?)?"

    private static func rule(_ pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }
    private static func fits(_ rule: NSRegularExpression?, _ text: String) -> Bool { rule?.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil }

    /// One of them with something after it: "Private note from Tuesday: …".
    private static let selfLine = rule("(?:^|[(\\[.!?;–—]\\s*)\(selfWords)\(selfAbout)\\s*(?::|[)\\]]|\\s[-–—]+\\s)"
        // One word is enough with a colon or a dash behind it, where a thought
        // begins: "Price agreed. Internal: our cost is 2,500."
        + "|(?:^|[(\\[]|[.!?][\"'”)\\]]*\\s+|[–—]\\s*|\\s-+\\s+)(?:private|internal|personal|confidential|intern|privat|vertraulich)(?:\\s*:|\\s*[–—]+\\s|\\s+-+\\s)")
    private static let selfPerson = rule("(?<![\\p{L}\\p{N}])(?:note|reminder|remark|memo)s?\\s+(?:to|for)\\s+(?:self|myself)(?![\\p{L}\\p{N}-])")
    /// One of them and nothing else.
    private static let selfLabel = rule("^\(selfWords)(?:\\s*\\([^()]*\\))?$")
    private static let selfHead = rule("^\(selfWords)\(selfAbout)$")

    /// One thing, and not a part of the page: "Note to self", "TODO".
    private static let selfSingle = rule("(?<!\\p{L})(?:note|comment|remark|reminder|memo|thought|notiz|bemerkung|kommentar|anmerkung|to[\\s-]?dos?|fixme)(?!\\p{L})")
    /// These speak of the thing that is described, and not of the note.
    private static let selfHarmless = rule(
        "(?<!this )(?<!that )(?<!\\p{L})(?:page|portal|site|server|service|interface|port|network|system|api|app|host|dashboard|panel|share|access)s?\\s+(?:(?:is|are|be|to|as)\\s+)*internal only"
            + "|(?:do not|don't)\\s+(?:share|send)\\s+(?:(?!this|these|that|it\\b|them)\\p{L}+\\s+){0,2}(?:password|passphrase|credential|key|token|secret|login|pin|code|account)s?(?!\\p{L})(?![^.]*(?:client|customer))")

    /// "3.", "3.2", "A)", "iv." or "Appendix B:" before the words.
    private static let number = "^(?:(?:section|part|chapter|appendix|annex|abschnitt|teil|kapitel|anhang)\\s+(?:[0-9]{1,3}|[a-z]|[ivxl]{1,5})(?![0-9a-z])|[0-9]{1,2}(?:\\.[0-9]{1,2}){1,2}(?![0-9.][0-9])|[0-9]{1,3}[.):]|[a-z][.):]|[ivxl]{1,5}[.):])[\\s.:)–—-]+"
    private static let foldings: [(NSRegularExpression?, String)] = [
        // A sign drawn as a picture may be a letter: "ℹ️".
        ("[0-9#*]\\x{FE0F}?\\x{20E3}|.\\x{FE0F}", ""), ("(?<=\\p{L})_+(?=\\p{L})", " "), ("\\x{2011}", "-"), ("^[^\\p{L}\\p{N}#]+", ""), (number, ""),
    ].map { (rule($0.0), $0.1) }

    /// In small letters, from the first letter on, without a number in front
    /// and signs at the end.
    private static func folded(_ text: String) -> String {
        var text = text.lowercased().replacingOccurrences(of: "’", with: "'")
        if text.contains("<") {
            text = text.replacingOccurrences(of: "\\s*<br\\s*/?>\\s*", with: ". ", options: .regularExpression).replacingOccurrences(of: "</?[a-z]+>", with: "", options: .regularExpression)
        }
        text = plain(text, withStruck: true)
        for (rule, with) in foldings { text = rule?.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: with) ?? text }
        while let last = text.last, !last.isLetter, !last.isNumber, !":)]?".contains(last) { text.removeLast() }
        return String(text.drop { !$0.isLetter && !$0.isNumber && $0 != "#" }).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*_`~=([\"'“”!-–—>")))
    }

    /// Whether a line says that it is only for the person: "Note to self: …".
    static func isForSelf(_ line: String) -> Bool {
        guard maySayIt(line) else { return false }
        let text = folded(line), said = selfHarmless?.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "") ?? text
        if selfAnywhere.contains(where: said.contains) || text.contains("#private") || fits(selfLine, text) || fits(selfPerson, text) { return true }
        return selfStarts.contains { start in
            guard text.hasPrefix(start) else { return false }
            // "Todoist" is no to-do.
            return start.hasSuffix(":") || text.dropFirst(start.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
        }
    }

    /// The line says so and nothing else, so it is about what comes next.
    /// `mayBeBare` when it needs no colon for that: "**Private**", but not the
    /// item "Private" in a list.
    static func isLabel(_ line: String, mayBeBare: Bool) -> Bool {
        guard maySayIt(line) else { return false }
        let text = folded(line)
        if text.hasSuffix(":") { return isForSelf(line) || isForSelf(heading: line) }
        return mayBeBare && isOnlyLabel(text)
    }

    /// A label for all that comes, "Private notes", and not for one thing.
    static func isPart(_ line: String) -> Bool { !fits(selfSingle, folded(line)) }

    private static func isOnlyLabel(_ text: String) -> Bool {
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ":)]. "))
        // Over a page "Confidential" speaks of all of it.
        guard !bare.hasSuffix("confidential"), !bare.hasSuffix("vertraulich") else { return false }
        return selfHeadings.contains(bare) || fits(selfLabel, bare) || selfStarts.contains { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":)] ")) == bare }
    }

    /// "Private", "Internal notes" and "Comments (internal)", but not
    /// "Internal IP". For a heading and for the head of a column.
    static func isForSelf(heading: String) -> Bool {
        guard maySayIt(heading) else { return false }
        // Here a number needs no dot: "3 Internal notes".
        let text = folded(heading).replacingOccurrences(of: "^[0-9]{1,3}[\\s–—-]+", with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        return isForSelf(heading) || isOnlyLabel(text) || fits(selfHead, text) || selfHeadings.contains { text == $0 + " notes" }
    }

    /// The head of a column may be written in any way: "Internal/note".
    static func isForSelf(column: String) -> Bool {
        isForSelf(heading: column) || (maySayIt(column) && isForSelf(heading: folded(column).split { !$0.isLetter }.joined(separator: " ")))
    }
}
