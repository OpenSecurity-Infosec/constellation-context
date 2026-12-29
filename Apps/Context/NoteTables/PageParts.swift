import ContextDomain
import ContextVault
import Foundation

/// The parts of a note's text that the page shows as something else than
/// text: its front matter, and the lines that stand for a table of notes.
/// Ranges are whole lines, in UTF-16, their line breaks included.
struct PageParts: Equatable {
    /// The front matter, and an empty line between it and the title.
    var header: NSRange?
    var properties: [ShownProperty] = []
    /// The line right after the front matter, or a `# ` heading with only
    /// empty lines before it. Only there when there is front matter: else the
    /// page finds the title by itself. Never a table.
    var title: NSRange?
    /// The title was taken away and the caret is still there, for another one.
    var isTitleBlank = false
    /// The first words after the front matter, when they are no title.
    var untitled: NSRange?
    /// The empty line right after that title.
    var blankAfterTitle: NSRange?
    var tables: [Table] = []
    /// An empty line after the front matter is part of `header`.
    var hidesBlank = false
    /// Up to here the parts depend on each other. An edit after it changes
    /// tables at the most.
    private var fixed = 0

    struct Table: Equatable {
        var lines: NSRange
        var source: Source
    }

    enum Source: Hashable {
        /// `![[Findings.base]]`, `![[Findings.base#Open]]`.
        case file(target: String, view: String?)
        /// A fenced block named `base`, as Obsidian has it: the view itself.
        case written(String)
    }

    init() {}

    /// How many lines the front matter may have. A longer one is shown as text.
    private static let mostLines = 400

    /// - Parameter hidesBlank: whether an empty line after the front matter
    ///   goes with it. One the person just made does not, or Return would seem
    ///   to do nothing.
    /// - Parameter titleAt: an empty line to take for the title.
    init(_ text: NSString, hidesBlank: Bool = true, titleAt: Int? = nil) {
        let length = text.length
        if let end = Self.headerEnd(text) {
            let document = MarkdownDocument(parsing: text.substring(to: end))
            // A line, words and another line are no front matter.
            if !document.keys.isEmpty {
                var body = end, first = end
                while first < length {
                    let line = text.lineRange(for: NSRange(location: first, length: 0))
                    guard Self.isBlank(text, line) else { break }
                    first = NSMaxRange(line)
                    if hidesBlank, line.location == end { body = first }
                }
                // Without any words every empty line is one to write on.
                if first == length { body = end }
                if let titleAt, titleAt >= end, titleAt < first, titleAt < length {
                    title = text.lineRange(for: NSRange(location: titleAt, length: 0))
                    isTitleBlank = true
                    body = min(body, titleAt)
                } else if first < length {
                    let line = text.lineRange(for: NSRange(location: first, length: 0))
                    if (first == body || text.substring(with: line).hasPrefix("# ")), !MarkdownTable.isHead(text, line) { title = line }
                }
                header = NSRange(location: 0, length: body)
                self.hidesBlank = body > end
                properties = ShownProperty.all(document, in: text.substring(to: end) as NSString)
                if first < length { untitled = text.lineRange(for: NSRange(location: first, length: 0)) }
                fixed = untitled.map(NSMaxRange) ?? length
            }
        }
        tables = Self.tables(text, from: header.map(NSMaxRange) ?? 0)
        if let line = title, tables.contains(where: { $0.lines.location == line.location }) { title = nil }
        if let line = untitled, title?.location == line.location || tables.contains(where: { $0.lines.location == line.location }) { untitled = nil }
        if let line = title, NSMaxRange(line) < length {
            let next = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
            if Self.isBlank(text, next), NSMaxRange(next) < length { blankAfterTitle = next }
            fixed = max(fixed, NSMaxRange(next))
        }
        if header != nil, let table = tables.first, table.lines.location < fixed { fixed = max(fixed, NSMaxRange(table.lines)) }
    }

    /// The same parts after an edit, without reading the note again: this is
    /// asked on each key, and a note can be long. `lines` are the edited lines
    /// as they are now, and hold no fence, now or before (the page styles all
    /// of its lines then). Nil when the edit may have changed more.
    func followed(_ text: NSString, _ lines: NSRange, lengthBefore: Int) -> PageParts? {
        let growth = text.length - lengthBefore, oldEnd = NSMaxRange(lines) - growth
        guard NSMaxRange(lines) <= text.length, oldEnd >= lines.location, !isTitleBlank else { return nil }
        if header == nil { guard !text.hasPrefix("---\n") else { return nil } } else { guard lines.location >= fixed, min(lengthBefore, text.length) > fixed else { return nil } }
        guard ["![[", "```", "~~~"].allSatisfy({ text.range(of: $0, options: .literal, range: lines).location == NSNotFound }) else { return nil }
        var next = self
        for index in tables.indices where NSMaxRange(tables[index].lines) > lines.location {
            guard tables[index].lines.location >= oldEnd else { return nil }
            next.tables[index].lines.location += growth
            let start = next.tables[index].lines.location
            guard start == 0 || start < text.length && text.character(at: start - 1) == 0x0A else { return nil }
        }
        return next
    }

    /// Keep Markdown and canvas title styling on the same side of the
    /// closing fence, even for YAML with empty lines or a `...` ending.
    static func propertiesEnd(_ text: NSString) -> Int? {
        if let range = CanvasTypography.propertiesRange(in: text) { return NSMaxRange(range) }
        guard let end = headerEnd(text), !MarkdownDocument(parsing: text.substring(to: end)).keys.isEmpty else { return nil }
        return end
    }

    /// Where the text after the front matter starts, by the same rule as
    /// `MarkdownDocument`.
    private static func headerEnd(_ text: NSString) -> Int? {
        guard text.length > 4, text.hasPrefix("---\n") else { return nil }
        var at = 4
        for _ in 0..<mostLines where at < text.length {
            let line = text.lineRange(for: NSRange(location: at, length: 0))
            let content = text.substring(with: line)
            if ["---\n", "...\n", "---", "..."].contains(content) { return NSMaxRange(line) }
            at = NSMaxRange(line)
        }
        return nil
    }

    static func isBlank(_ text: NSString, _ line: NSRange) -> Bool {
        for i in line.location..<NSMaxRange(line) where ![0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: i)) { return false }
        return true
    }

    // MARK: - Tables

    /// Only the lines that have a mark of one: a note can be long.
    private static func tables(_ text: NSString, from start: Int) -> [Table] {
        var starts: Set<Int> = []
        for mark in ["![[", "```", "~~~"] {
            var at = start
            while at < text.length {
                let found = text.range(of: mark, options: .literal, range: NSRange(location: at, length: text.length - at))
                guard found.location != NSNotFound else { break }
                let line = text.lineRange(for: NSRange(location: found.location, length: 0))
                starts.insert(line.location)
                at = NSMaxRange(line)
            }
        }
        var found: [Table] = []
        var fence: (mark: unichar, length: Int, base: Int?)?
        for start in starts.sorted() {
            let line = text.lineRange(for: NSRange(location: start, length: 0)), at = NSMaxRange(line)
            if let mark = self.fence(text, line) {
                if let open = fence {
                    guard mark.mark == open.mark, mark.length >= open.length, mark.name.isEmpty else { continue }
                    if let base = open.base {
                        let first = NSMaxRange(text.lineRange(for: NSRange(location: base, length: 0)))
                        let yaml = text.substring(with: NSRange(location: first, length: line.location - first))
                        found.append(Table(lines: NSRange(location: base, length: at - base), source: .written(yaml)))
                    }
                    fence = nil
                } else {
                    fence = (mark.mark, mark.length, mark.name.lowercased() == "base" ? line.location : nil)
                }
                continue
            }
            guard fence == nil, line.length < 1_000, let source = embed(text.substring(with: line)) else { continue }
            found.append(Table(lines: line, source: source))
        }
        return found
    }

    /// A fence as Markdown has it: up to three spaces, three marks or more.
    private static func fence(_ text: NSString, _ line: NSRange) -> (mark: unichar, length: Int, name: String)? {
        var i = line.location
        let end = NSMaxRange(line)
        while i < end, i - line.location < 3, text.character(at: i) == 0x20 { i += 1 }
        guard i < end else { return nil }
        let mark = text.character(at: i)
        guard mark == 0x60 || mark == 0x7E else { return nil }
        var run = 0
        while i + run < end, text.character(at: i + run) == mark { run += 1 }
        guard run >= 3 else { return nil }
        let name = text.substring(with: NSRange(location: i + run, length: end - i - run)).trimmingCharacters(in: .whitespacesAndNewlines)
        // Backticks on the rest of the line make it code in a sentence.
        guard mark != 0x60 || !name.contains("`") else { return nil }
        return (mark, run, name)
    }

    /// A line that is one embed of a `.base` file and nothing else.
    static func embed(_ line: String) -> Source? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("![["), t.hasSuffix("]]"), t.count > 5 else { return nil }
        let inner = t.dropFirst(3).dropLast(2)
        guard !inner.contains("[["), !inner.contains("]]") else { return nil }
        let place = inner.split(separator: "|", omittingEmptySubsequences: false).first ?? ""
        let parts = place.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let target = parts.first, target.lowercased().hasSuffix(".base"), target.count > 5 else { return nil }
        return .file(target: target, view: parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil)
    }

    /// Lines next to a change keep how they look, so a page that lost or got
    /// its front matter or title is styled again as a whole.
    func hasShape(of other: PageParts) -> Bool {
        (header == nil) == (other.header == nil) && (title == nil) == (other.title == nil) && hidesBlank == other.hidesBlank
    }
}

/// One property of the note as the line under its title says it.
struct ShownProperty: Equatable, Identifiable {
    var key: String
    var text: String
    /// Behind the last letter of its line in the note, to change it there.
    var place: Int

    var id: String { key }

    /// Names that say how a file is kept and not what it is about.
    private static let plumbing: Set<String> = [
        "title", "aliases", "alias", "cssclass", "cssclasses", "id", "uid", "position", "publish", "permalink", "created", "updated", "modified", PhotoSource.guessedKey,
    ]

    /// In the order of the file, which is the person's own.
    static func all(_ document: MarkdownDocument, in header: NSString) -> [ShownProperty] {
        let guessed = document.list(for: PhotoSource.guessedKey).compactMap(PhotoSource.guess)
        return document.keys.compactMap { raw in
            let key = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !plumbing.contains(key.lowercased()) else { return nil }
            let values = document.list(for: raw).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let isTag = ["tag", "tags"].contains(key.lowercased())
            let text = isTag ? values.map { $0.hasPrefix("#") ? $0 : "#" + $0 }.joined(separator: " ") : values.map { CellText.shown($0) }.joined(separator: ", ")
            guard !text.isEmpty else { return nil }
            let place = place(of: raw, in: header)
            // The photo a row was read in, without where in it.
            if key.lowercased() == PhotoSource.key, values.count == 1, let source = PhotoSource(values[0]) {
                return ShownProperty(key: key, text: (source.photo as NSString).lastPathComponent, place: place)
            }
            if guessed.contains(where: { $0.key.lowercased() == key.lowercased() && [$0.value] == values }) { return ShownProperty(key: key, text: text + "?", place: place) }
            // A word or a name says what it is. A date, a number or a switch
            // needs its name with it: "due Jan 22", "cost 12", "private".
            if values.count == 1, let value = values.first {
                if let isOn = Bool(value.lowercased()) { return isOn ? ShownProperty(key: key, text: key, place: place) : nil }
                if CellText.isDate(value) || Double(value) != nil {
                    return ShownProperty(key: key, text: key.lowercased() == "date" ? text : key + " " + text, place: place)
                }
            }
            return ShownProperty(key: key, text: text, place: place)
        }
    }

    private static func place(of key: String, in header: NSString) -> Int {
        var at = 0
        while at < header.length {
            let line = header.lineRange(for: NSRange(location: at, length: 0))
            let text = header.substring(with: line)
            if text.hasPrefix(key), text.dropFirst(key.count).drop(while: { $0 == " " }).first == ":" {
                return line.location + (text.trimmingCharacters(in: .newlines) as NSString).length
            }
            at = NSMaxRange(line)
        }
        return 0
    }
}

/// How a value of a property is written on the page.
enum CellText {
    private static let day = regex(#"^(\d{4})-(\d{2})-(\d{2})(?:[T ]\d{2}:\d{2}.*)?$"#)
    private static let link = regex(#"\[\[([^\]\[|]+)(?:\|([^\]\[]+))?\]\]"#)
    private static func regex(_ pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }

    static func isDate(_ value: String) -> Bool { date(value) != nil }

    static func date(_ value: String) -> (year: Int, month: Int, day: Int)? {
        let whole = NSRange(value.startIndex..., in: value)
        guard let match = day?.firstMatch(in: value, range: whole) else { return nil }
        let n = (1...3).compactMap { Range(match.range(at: $0), in: value).flatMap { Int(value[$0]) } }
        guard n.count == 3, (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        return (n[0], n[1], n[2])
    }

    /// "2026-01-22" is "Jan 22", with the year when it is another one. Links
    /// lose their brackets.
    static func shown(_ value: String, year: Int = Calendar.current.component(.year, from: Date())) -> String {
        if let date = date(value) {
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            return "\(months[date.month - 1]) \(date.day)" + (date.year == year ? "" : ", \(date.year)")
        }
        guard value.contains("[["), let link else { return value }
        let result = NSMutableString(string: value)
        for match in link.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            let target = (value as NSString).substring(with: match.range(at: 1))
            let alias = match.range(at: 2).location == NSNotFound ? nil : (value as NSString).substring(with: match.range(at: 2))
            result.replaceCharacters(in: match.range, with: alias ?? (target as NSString).lastPathComponent)
        }
        return result as String
    }

    /// How serious a word is, for its dot. Nil for a word that isn't a rank.
    static func rank(_ value: String) -> Rank? {
        switch value.lowercased() {
        case "critical", "high", "urgent", "severe", "blocker", "p0", "p1": .high
        case "medium", "moderate", "p2": .medium
        case "low", "minor", "p3", "p4", "info", "informational", "none": .low
        default: nil
        }
    }

    enum Rank { case high, medium, low }

    /// Nothing is left to do there, so it steps back.
    static func isDone(_ value: String) -> Bool {
        ["fixed", "done", "closed", "resolved", "complete", "completed", "cancelled", "canceled", "won't fix", "wontfix", "archived"].contains(value.lowercased())
    }
}
