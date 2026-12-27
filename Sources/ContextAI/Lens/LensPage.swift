import CryptoKit
import Foundation

/// One line of a page, which is what a lens shows another way: a paragraph, an
/// item of a list, a heading, a row of a table.
public struct LensPassage: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case title, heading(Int), text, item, quote
        case row, head
        /// The line of dashes under a table's head, or a rule.
        case rule
        case code, properties
        /// `%%…%%` and `<!-- … -->`: never drawn by any reader.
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

    public var words: String { cells.map(\.words).filter { !$0.isEmpty }.joined(separator: " | ") }

    /// Over everything a model gets of it, so equal hashes mean equal answers.
    public var hash: String {
        let parts = ["\(kind)"] + columns + ["|"] + cells.map(\.words)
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
    public var openCells: [Int] { cells.indices.filter { LensText.wordCount(cells[$0].words) > 1 } }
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
        /// The indent of the line above that is for oneself, while no empty
        /// line has ended it.
        var selfIndent: Int?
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
            let line = ns.substring(with: range), bare = line.trimmingCharacters(in: .whitespaces)
            func add(_ kind: LensPassage.Kind, mark: String = "", cells: [LensPassage.Cell]? = nil, isForSelf: Bool = false) {
                let words = LensText.plain(String(line.dropFirst(mark.count)))
                var passage = LensPassage(range: range, kind: kind, mark: mark, cells: cells ?? [.init(range: range, words: words)])
                passage.isForSelf = isForSelf || selfLevel != nil
                out.append(passage)
            }
            if properties != .none {
                add(.properties)
                if properties == .maybe { properties = .inside } else if bare == "---" { properties = .none }
                continue
            }
            if let open = fence {
                add(.code)
                let run = bare.prefix { $0 == open.mark }.count
                if run >= open.count, run == bare.count { fence = nil }
                continue
            }
            if inMath { add(.code); if bare.hasSuffix("$$") { inMath = false }; continue }
            if let end = commentEnd { add(.comment); if bare.contains(end) { commentEnd = nil }; continue }
            guard let first = bare.first else { (inTable, selfIndent) = (false, nil); continue }
            if first == "`" || first == "~" {
                let run = bare.prefix { $0 == first }.count
                if run >= 3 { fence = (first, run); add(.code); continue }
            }
            if bare.hasPrefix("$$") { inMath = !(bare.count > 3 && bare.hasSuffix("$$")); add(.code); continue }
            if bare.hasPrefix("%%") { if !bare.dropFirst(2).contains("%%") { commentEnd = "%%" }; add(.comment); continue }
            if bare.hasPrefix("<!--") { if !bare.contains("-->") { commentEnd = "-->" }; add(.comment); continue }

            // A table is known by the line of dashes under its head.
            let next = index + 1 < lines.count ? ns.substring(with: lines[index + 1]) : ""
            if inTable, line.contains("|") {
                if LensText.isDashes(line) { add(.rule); out[out.count - 1].table = table; continue }
                let cells = LensText.cells(line, at: range.location)
                add(.row, cells: cells, isForSelf: cells.contains { LensText.isForSelf($0.words) })
                out[out.count - 1].columns = head
                out[out.count - 1].table = table
                continue
            }
            inTable = false
            if line.contains("|"), next.contains("|"), LensText.isDashes(next) {
                let cells = LensText.cells(line, at: range.location)
                (table, head, inTable) = (table + 1, cells.map(\.words), true)
                add(.head, cells: cells)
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
                selfIndent = nil
                add(isTitle ? .title : .heading(level), mark: mark)
                continue
            }
            if !hasTitle { hasTitle = true; add(.title, isForSelf: LensText.isForSelf(bare)); continue }
            if LensText.isRule(bare) { add(.rule); selfIndent = nil; continue }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let mark = LensText.mark(of: line)
            // The next line of the same thought is for oneself too, and so is
            // what stands under it in a list. A new item beside it is not.
            let goesOn = selfIndent.map { mark.isEmpty || indent > $0 } ?? false
            let isForSelf = goesOn || LensText.isForSelf(String(line.dropFirst(mark.count)))
            if isForSelf { if !goesOn { selfIndent = indent } } else { selfIndent = nil }
            if bare.hasPrefix("![") || bare.hasPrefix("::") || bare.split(separator: " ").allSatisfy({ $0.hasPrefix("#") }) {
                add(.other, isForSelf: isForSelf)
            } else if mark.contains(">") {
                add(.quote, mark: mark, isForSelf: isForSelf)
            } else {
                add(mark.isEmpty ? .text : .item, mark: mark, isForSelf: isForSelf)
            }
        }
        return LensPage(passages: out)
    }

    private enum Properties { case none, maybe, inside }
}

/// Small questions about one line.
public enum LensText {
    public static func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// The words as they are read: no stars, no brackets, no addresses.
    public static func plain(_ text: String) -> String {
        var out = text
        for (pattern, with) in marks {
            guard let pattern, out.contains(where: { "*_`[]\\!~=".contains($0) }) else { continue }
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: with)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static let marks: [(NSRegularExpression?, String)] = [
        ("!?\\[\\[(?:[^\\[\\]\\n|]*\\\\?\\|)?([^\\[\\]\\n|]+)\\]\\]", "$1"),
        ("!?\\[([^\\[\\]\\n]+)\\]\\([^()\\n]*\\)", "$1"),
        ("(\\*\\*\\*|\\*\\*|__|~~|==)(?=\\S)(.+?)(?<=\\S)\\1", "$2"),
        ("(?<![\\w*])\\*(?=[^\\s*])([^*\\n]+?)(?<=\\S)\\*(?![\\w*])", "$1"),
        ("(?<![\\w_])_(?=[^\\s_])([^_\\n]+?)(?<=\\S)_(?![\\w_])", "$1"),
        ("`+([^`\\n]+)`+", "$1"),
        ("\\\\([|*_`\\[\\]#])", "$1"),
    ].map { (try? NSRegularExpression(pattern: $0.0), $0.1) }

    /// `- `, `3. `, `> `, `- [ ] ` with the spaces before it.
    static func mark(of line: String) -> String {
        guard let itemMark, let match = itemMark.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return "" }
        return (line as NSString).substring(with: match.range)
    }

    private static let itemMark = try? NSRegularExpression(pattern: "^[ \\t]*(?:>[ \\t]?)*(?:(?:[-+*]|[0-9]{1,9}[.)])[ \\t]+(?:\\[[ xX]\\][ \\t]+)?)?")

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
        "note to self", "notes to self", "note to myself", "self:", "private:", "internal:", "internal note", "internal only", "for me:", "for myself",
        "todo", "to do:", "to-do", "fixme", "notiz an mich", "notiz für mich", "intern:", "privat:",
    ]
    private static let selfAnywhere = [
        "note to self", "notes to self", "note to myself", "not for the client", "do not share", "don't share", "do not send", "don't send this", "don't tell",
        "do not tell", "off the record", "between you and me", "internal only", "notiz an mich", "nicht für den kunden",
    ]
    private static let selfHeadings = ["private", "internal", "personal", "todo", "to do", "to-do", "to dos", "todos", "my notes", "own notes", "for me", "intern", "privat"]

    private static func folded(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*_`~=([\"'“”!-–—>")))
    }

    /// Whether a line says that it is only for the person: "Note to self: …".
    static func isForSelf(_ line: String) -> Bool {
        let text = folded(line)
        if selfAnywhere.contains(where: text.contains) { return true }
        if text.contains("#private") { return true }
        return selfStarts.contains { start in
            guard text.hasPrefix(start) else { return false }
            // "Todoist" is no to-do.
            return start.hasSuffix(":") || text.dropFirst(start.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
        }
    }

    static func isForSelf(heading: String) -> Bool {
        let text = folded(heading).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        return isForSelf(heading) || selfHeadings.contains { text == $0 || text == $0 + " notes" }
    }
}
