import Foundation

/// How a view of a `.base` file is sorted.
public struct BaseSort: Equatable, Sendable {
    public var property: String
    public var descending: Bool

    public init(property: String, descending: Bool = false) { (self.property, self.descending) = (property, descending) }
}

/// A filter of a `.base` file: a tree of `and`, `or` and `not`, with
/// Obsidian's own expressions (`file.hasTag("x")`, `status != "done"`) as the
/// leaves. The expressions are kept as written.
public indirect enum BaseFilter: Equatable, Sendable {
    case and([BaseFilter])
    case or([BaseFilter])
    case not([BaseFilter])
    case expression(String)
}

/// One view of a `.base` file.
public struct BaseView: Equatable, Sendable {
    public var type: String
    public var name: String
    /// Columns, in the order shown: `file.name`, or a property's name.
    public var order: [String]
    public var sort: [BaseSort]
    public var limit: Int?
    public var filter: BaseFilter?
    /// The property a board view makes its columns from (`groupBy`).
    public var groupBy: String?

    public init(
        type: String = "table", name: String = "", order: [String] = [], sort: [BaseSort] = [], limit: Int? = nil, filter: BaseFilter? = nil,
        groupBy: String? = nil
    ) {
        (self.type, self.name, self.order, self.sort, self.limit, self.filter) = (type, name, order, sort, limit, filter)
        self.groupBy = groupBy
    }
}

/// An Obsidian `.base` file (YAML): which notes, which columns, which sort.
///
/// It is read and changed without ever being written out whole. `text` is the
/// file's bytes as they were read; an edit replaces the lines of the one key
/// it changes, so keys this type does not know, comments, formulas and
/// the order of everything else stay byte for byte (ADR-0001).
public struct BaseFile: Equatable, Sendable {
    /// The file, exactly.
    public private(set) var text: String
    /// Notes every view starts from.
    public private(set) var filter: BaseFilter?
    public private(set) var views: [BaseView] = []
    /// `displayName` of each property, by the name the file gives it.
    public private(set) var displayNames: [String: String] = [:]
    /// Top-level keys this type does not read, as written, so a screen can say
    /// that something in the file is not shown.
    public private(set) var otherKeys: [String] = []

    public init(parsing text: String) {
        self.text = text
        guard let root = YAML.parse(text), case .map(let entries) = root.value else { return }
        for entry in entries {
            switch entry.key {
            case "filters": filter = Self.filter(entry.value)
            case "views":
                if case .seq(let items) = entry.value { views = items.map { Self.view($0.value) } }
            case "properties":
                if case .map(let properties) = entry.value {
                    for property in properties {
                        guard case .map(let fields) = property.value, let name = fields.first(where: { $0.key == "displayName" }),
                              case .scalar(let shown) = name.value else { continue }
                        displayNames[property.key] = shown
                    }
                }
            default: otherKeys.append(entry.key)
            }
        }
    }

    /// A new file with one table view.
    public init(table name: String = "Table", filter expressions: [String] = [], columns: [String], sort: [BaseSort] = []) {
        var lines: [String] = []
        if !expressions.isEmpty {
            lines += ["filters:", "  and:"] + expressions.map { "    - " + YAML.quote($0) }
        }
        lines += ["views:", "  - type: table", "    name: " + YAML.quote(name)]
        lines += YAML.render(key: "order", list: columns, indent: 4)
        if !sort.isEmpty { lines += YAML.render(sort: sort, indent: 4) }
        self.init(parsing: lines.joined(separator: "\n") + "\n")
    }

    // MARK: - Editing

    /// Sets the columns of view `index`. False, and nothing changed, when the
    /// file has no such view or its view is written in a way this can't change.
    @discardableResult
    public mutating func setOrder(_ columns: [String], inView index: Int = 0) -> Bool {
        change(view: index, key: "order") { YAML.render(key: "order", list: columns, indent: $0) }
    }

    /// Sets the sort of view `index`.
    @discardableResult
    public mutating func setSort(_ sort: [BaseSort], inView index: Int = 0) -> Bool {
        change(view: index, key: "sort") { YAML.render(sort: sort, indent: $0) }
    }

    @discardableResult
    public mutating func setName(_ name: String, inView index: Int = 0) -> Bool {
        change(view: index, key: "name") { ["\(String(repeating: " ", count: $0))name: \(YAML.quote(name))"] }
    }

    private mutating func change(view index: Int, key: String, render: (Int) -> [String]) -> Bool {
        guard let root = YAML.parse(text), case .map(let entries) = root.value,
              let list = entries.first(where: { $0.key == "views" }), case .seq(let items) = list.value,
              items.indices.contains(index), case .map(let fields) = items[index].value, let first = fields.first else { return false }
        let item = items[index]
        let indent = first.indent
        var lines = text.components(separatedBy: "\n")
        let ending = lines.first?.hasSuffix("\r") == true ? "\r" : ""
        let new = render(indent).map { $0 + ending }
        if let field = fields.first(where: { $0.key == key }) {
            var replacement = new
            // The first key of a view sits on the line of its dash.
            if field.line == item.line, !replacement.isEmpty {
                replacement[0] = String(lines[field.line].prefix(indent)) + String(replacement[0].dropFirst(indent))
            }
            lines.replaceSubrange(field.line..<field.end, with: replacement)
        } else {
            lines.insert(contentsOf: new, at: item.end)
        }
        let result = lines.joined(separator: "\n")
        // A change that leaves the file unreadable is not made.
        guard let check = YAML.parse(result), case .map = check.value else { return false }
        text = result
        self = BaseFile(parsing: result)
        return true
    }

    // MARK: - Reading

    private static func view(_ value: YAML.Value) -> BaseView {
        var view = BaseView()
        guard case .map(let fields) = value else { return view }
        for field in fields {
            switch (field.key, field.value) {
            case ("type", .scalar(let s)): view.type = s
            case ("name", .scalar(let s)): view.name = s
            case ("limit", .scalar(let s)): view.limit = Int(s)
            case ("order", .seq(let items)): view.order = items.compactMap(\.value.string)
            case ("order", .flow(let s)): view.order = YAML.flowItems(s)
            case ("sort", .seq(let items)): view.sort = items.compactMap { sort($0.value) }
            case ("filters", let v): view.filter = filter(v)
            case ("groupBy", .map(let inner)): view.groupBy = inner.first(where: { $0.key == "property" })?.value.string
            case ("groupBy", .scalar(let s)): view.groupBy = s
            default: break
            }
        }
        return view
    }

    private static func sort(_ value: YAML.Value) -> BaseSort? {
        guard case .map(let fields) = value, let property = fields.first(where: { $0.key == "property" })?.value.string else { return nil }
        let direction = fields.first(where: { $0.key == "direction" })?.value.string ?? "ASC"
        return BaseSort(property: property, descending: direction.uppercased() == "DESC")
    }

    private static func filter(_ value: YAML.Value) -> BaseFilter? {
        switch value {
        case .scalar(let s): return .expression(s)
        case .map(let fields):
            let parts = fields.compactMap { field -> BaseFilter? in
                guard case .seq(let items) = field.value else { return nil }
                let children = items.compactMap { filter($0.value) }
                switch field.key {
                case "and": return .and(children)
                case "or": return .or(children)
                case "not": return .not(children)
                default: return nil
                }
            }
            return parts.count == 1 ? parts[0] : (parts.isEmpty ? nil : .and(parts))
        default: return nil
        }
    }
}

// MARK: - A small YAML reader that knows where every key's lines are

/// Reads block YAML far enough for a `.base` file, and keeps the line of every
/// key. It is never used to write: edits splice lines into the original text.
enum YAML {
    indirect enum Value: Equatable {
        case scalar(String)
        case flow(String)
        case map([Entry])
        case seq([Item])
        case null

        var string: String? {
            if case .scalar(let s) = self { return s }
            return nil
        }
    }

    struct Entry: Equatable {
        var key: String
        var value: Value
        /// The line of the key, and the line after the last of its value.
        var line: Int
        var end: Int
        /// Where the key starts on its line (its dash included, if the key is first in a list item).
        var indent: Int
    }

    struct Item: Equatable {
        var value: Value
        var line: Int
        var end: Int
    }

    struct Node { var value: Value; var end: Int }

    private struct Line {
        var indent: Int
        var text: String
        var number: Int
    }

    static func parse(_ text: String) -> Node? {
        var lines: [Line] = []
        for (number, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), trimmed != "---", !trimmed.hasPrefix("%") else { continue }
            guard !line.prefix(while: { $0 == " " || $0 == "\t" }).contains("\t") else { return nil }
            lines.append(Line(indent: line.prefix(while: { $0 == " " }).count, text: trimmed, number: number))
        }
        guard !lines.isEmpty else { return nil }
        var parser = Parser(lines: lines)
        return parser.block()
    }

    private struct Parser {
        var lines: [Line]
        var pos = 0

        init(lines: [Line]) { self.lines = lines }

        static func isDash(_ text: String) -> Bool { text == "-" || text.hasPrefix("- ") }

        mutating func block() -> Node {
            let line = lines[pos]
            if Self.isDash(line.text) { return seq(indent: line.indent) }
            if YAML.splitKey(line.text) != nil { return map(indent: line.indent) }
            pos += 1
            return Node(value: YAML.scalarValue(line.text), end: line.number + 1)
        }

        mutating func seq(indent: Int) -> Node {
            var items: [Item] = []
            var end = lines[pos].number + 1
            while pos < lines.count, lines[pos].indent == indent, Self.isDash(lines[pos].text) {
                let line = lines[pos]
                let afterDash = line.text.dropFirst()
                let spaces = afterDash.prefix(while: { $0 == " " }).count
                let rest = String(afterDash.dropFirst(spaces))
                if rest.isEmpty {
                    pos += 1
                    if pos < lines.count, lines[pos].indent > indent {
                        let node = block()
                        items.append(Item(value: node.value, line: line.number, end: node.end))
                        end = node.end
                    } else {
                        items.append(Item(value: .null, line: line.number, end: line.number + 1))
                        end = line.number + 1
                    }
                } else {
                    lines[pos] = Line(indent: indent + 1 + spaces, text: rest, number: line.number)
                    let node = block()
                    items.append(Item(value: node.value, line: line.number, end: node.end))
                    end = node.end
                }
            }
            return Node(value: .seq(items), end: end)
        }

        mutating func map(indent: Int) -> Node {
            var entries: [Entry] = []
            var end = lines[pos].number + 1
            while pos < lines.count, lines[pos].indent == indent, let (key, rest) = YAML.splitKey(lines[pos].text) {
                let line = lines[pos]
                pos += 1
                var value = Value.null
                var stop = line.number + 1
                if rest.isEmpty {
                    if pos < lines.count, lines[pos].indent > indent || (lines[pos].indent == indent && Self.isDash(lines[pos].text)) {
                        let node = block()
                        value = node.value
                        stop = node.end
                    }
                } else if rest.hasPrefix("|") || rest.hasPrefix(">") {
                    var body: [String] = []
                    while pos < lines.count, lines[pos].indent > indent {
                        body.append(lines[pos].text)
                        stop = lines[pos].number + 1
                        pos += 1
                    }
                    value = .scalar(body.joined(separator: "\n"))
                } else {
                    value = YAML.scalarValue(rest)
                }
                entries.append(Entry(key: key, value: value, line: line.number, end: stop, indent: indent))
                end = stop
            }
            return Node(value: .map(entries), end: end)
        }
    }

    static func scalarValue(_ text: String) -> Value {
        let t = stripComment(text)
        if t.hasPrefix("[") || t.hasPrefix("{") { return .flow(t) }
        if t == "~" || t == "null" { return .null }
        return .scalar(unquote(t))
    }

    /// `key: rest`, or nil if this is not a map line. A quoted key is allowed.
    static func splitKey(_ text: String) -> (String, String)? {
        guard let regex = keyPattern, let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let key = Range(match.range(at: 1), in: text) else { return nil }
        let rest = Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? ""
        return (unquote(String(text[key])), rest.trimmingCharacters(in: .whitespaces))
    }

    private static let keyPattern = try? NSRegularExpression(pattern: #"^("[^"]*"|'[^']*'|[^\s:'"\-#\[\]{},&*!|>%@`?][^:]*?)\s*:(?:\s+(.*))?$"#)

    static func stripComment(_ text: String) -> String {
        var quote: Character?
        var previous: Character = " "
        var out = ""
        for character in text {
            if let q = quote {
                if character == q { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#", previous == " " {
                break
            }
            out.append(character)
            previous = character
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func unquote(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") {
            var out = "", escaped = false
            for c in t.dropFirst().dropLast() {
                if escaped {
                    out.append(c == "n" ? "\n" : c)
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else {
                    out.append(c)
                }
            }
            return out
        }
        if t.count >= 2, t.hasPrefix("'"), t.hasSuffix("'") { return String(t.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }
        return t
    }

    /// Items of `[a, b, "c"]`.
    static func flowItems(_ text: String) -> [String] {
        guard text.hasPrefix("["), text.hasSuffix("]") else { return [] }
        var items: [String] = [], current = "", quote: Character?
        for c in text.dropFirst().dropLast() {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
                current.append(c)
            } else if c == "," {
                items.append(unquote(current))
                current = ""
            } else {
                current.append(c)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { items.append(unquote(current)) }
        return items
    }

    // MARK: Writing single keys

    /// Double quotes only when plain YAML would be read as something else.
    static func quote(_ value: String) -> String {
        let plainStart = value.first.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." } ?? false
        let risky = value.isEmpty || !plainStart || value.contains(": ") || value.contains(" #") || value.hasSuffix(":")
            || value.contains("\"") || value.contains("'") || value.hasPrefix(" ") || value.hasSuffix(" ")
            || ["true", "false", "null", "yes", "no", "~"].contains(value.lowercased()) || Double(value) != nil
        guard risky else { return value }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    static func render(key: String, list: [String], indent: Int) -> [String] {
        let pad = String(repeating: " ", count: indent)
        guard !list.isEmpty else { return ["\(pad)\(key): []"] }
        return ["\(pad)\(key):"] + list.map { "\(pad)  - \(quote($0))" }
    }

    static func render(sort: [BaseSort], indent: Int) -> [String] {
        let pad = String(repeating: " ", count: indent)
        guard !sort.isEmpty else { return ["\(pad)sort: []"] }
        return ["\(pad)sort:"] + sort.flatMap { ["\(pad)  - property: \(quote($0.property))", "\(pad)    direction: \($0.descending ? "DESC" : "ASC")"] }
    }
}
