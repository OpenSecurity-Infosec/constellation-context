import ContextSQLite
import ContextVault
import Foundation

// "Rows are notes": a table whose every row is a Markdown note and whose
// columns are its front matter properties (the view saved as a `.base` file).
// This is the query side. Changing a cell is `ContextCommand.property`.

/// How one row is tested.
public enum NoteRowFilter: Equatable, Sendable {
    case all([NoteRowFilter])
    case any([NoteRowFilter])
    /// True when none of them is (Obsidian's `not`).
    case nor([NoteRowFilter])
    case test(key: String, op: Op, value: String)

    public enum Op: Equatable, Sendable {
        case equals, notEquals, contains
        case greater, less, greaterOrEqual, lessOrEqual
        case isEmpty, isNotEmpty
        /// `file.inFolder`: the folder or any folder in it.
        case inFolder
        /// A tag, or a tag nested in it (`client` holds `client/larkspur`).
        case hasTag
    }
}

public struct NoteRowSort: Equatable, Sendable {
    public var key: String
    public var descending: Bool

    public init(key: String, descending: Bool = false) { (self.key, self.descending) = (key, descending) }
}

/// Which notes, which columns, in which order.
///
/// A column or key is a property's name (`severity`, `note.severity`) or one of
/// `file.name`, `file.path`, `file.folder`, `file.ext`, `file.mtime`. Names are
/// compared without regard to letter case.
public struct NoteRowQuery: Equatable, Sendable {
    /// Only notes in this folder (vault-relative) or any folder inside it.
    public var folder: String?
    public var filter: NoteRowFilter?
    public var columns: [String]
    public var sort: [NoteRowSort]
    public var offset: Int
    /// Rows to give back, at most `NoteRowQuery.mostPerPage`.
    public var limit: Int
    /// How many notes are looked at before the filter and sort, most recent
    /// first. A table of more notes than this says so (`truncated`).
    public var scanLimit: Int
    /// Expressions of a `.base` file that Context can't run. The table shows
    /// more than the file's own view would; a screen should say so.
    public private(set) var unsupported: [String] = []

    public static let mostPerPage = 1_000
    public static let mostScanned = 10_000

    public init(
        folder: String? = nil, filter: NoteRowFilter? = nil, columns: [String] = ["file.name"], sort: [NoteRowSort] = [],
        offset: Int = 0, limit: Int = 200, scanLimit: Int = 5_000
    ) {
        (self.folder, self.filter, self.columns, self.sort) = (folder, filter, columns, sort)
        (self.offset, self.limit, self.scanLimit) = (offset, limit, scanLimit)
    }

    /// The query a view of a `.base` file asks for.
    public init(base: BaseFile, view index: Int = 0, folder: String? = nil, limit: Int = 200, offset: Int = 0) {
        var unsupported: [String] = []
        var parts: [NoteRowFilter] = []
        if let filter = base.filter, let parsed = Self.filter(filter, &unsupported) { parts.append(parsed) }
        var columns = ["file.name"], sort: [NoteRowSort] = []
        var perView = limit
        if base.views.indices.contains(index) {
            let view = base.views[index]
            if let filter = view.filter, let parsed = Self.filter(filter, &unsupported) { parts.append(parsed) }
            if !view.order.isEmpty { columns = view.order }
            sort = view.sort.map { NoteRowSort(key: $0.property, descending: $0.descending) }
            if let most = view.limit, most > 0 { perView = min(perView, most) }
        }
        self.init(
            folder: folder, filter: parts.isEmpty ? nil : (parts.count == 1 ? parts[0] : .all(parts)), columns: columns, sort: sort,
            offset: offset, limit: perView)
        self.unsupported = unsupported
    }

    // MARK: Obsidian's expressions

    private static func filter(_ filter: BaseFilter, _ unsupported: inout [String]) -> NoteRowFilter? {
        switch filter {
        // A part Context can't run is left out in the direction that shows
        // more rows, never fewer: in `and` and `not` it is simply gone; in `or`
        // one lost part makes the whole `or` true. A group left with nothing
        // is no filter at all (nil), never an empty `any` that hides every row.
        case .and(let items):
            let parsed = items.compactMap { Self.filter($0, &unsupported) }
            return parsed.isEmpty ? nil : .all(parsed)
        case .or(let items):
            let parsed = items.compactMap { Self.filter($0, &unsupported) }
            return parsed.isEmpty || parsed.count < items.count ? nil : .any(parsed)
        case .not(let items):
            let parsed = items.compactMap { Self.filter($0, &unsupported) }
            return parsed.isEmpty ? nil : .nor(parsed)
        case .expression(let text):
            if let parsed = expression(text) { return parsed }
            unsupported.append(text)
            return nil
        }
    }

    /// The few forms a table of notes needs; anything else is nil.
    static func expression(_ text: String) -> NoteRowFilter? {
        let t = text.trimmingCharacters(in: .whitespaces)
        func strings(_ arguments: String) -> [String]? {
            let items = split(arguments)
            guard !items.isEmpty, items.allSatisfy(isLiteral) else { return nil }
            return items.map { unquote($0) }
        }
        for (name, op) in [("file.hasTag", NoteRowFilter.Op.hasTag), ("file.inFolder", .inFolder)] {
            if t.hasPrefix(name + "("), t.hasSuffix(")"), let values = strings(String(t.dropFirst(name.count + 1).dropLast())) {
                return .any(values.map { .test(key: "", op: op, value: $0) })
            }
        }
        if let m = match(#"^(!?)\s*([A-Za-z_][\w.\- ]*?)\.(isEmpty)\(\)$"#, t), isProperty(m[2]) {
            return .test(key: m[2], op: m[1].isEmpty ? .isEmpty : .isNotEmpty, value: "")
        }
        if let m = match(#"^([A-Za-z_][\w.\- ]*?)\.contains\((.+)\)$"#, t), isProperty(m[1]), let values = strings(m[2]), values.count == 1 {
            return .test(key: m[1], op: .contains, value: values[0])
        }
        if let m = match(#"^([A-Za-z_][\w.\- ]*?)\s*(==|!=|>=|<=|>|<)\s*(.+)$"#, t), isProperty(m[1]) {
            let rhs = m[3]
            let value: String
            if let quoted = strings(rhs), quoted.count == 1, rhs.first == "\"" || rhs.first == "'" { value = quoted[0] }
            else if Double(rhs) != nil || rhs == "true" || rhs == "false" { value = rhs }
            else { return nil }
            let ops: [String: NoteRowFilter.Op] = ["==": .equals, "!=": .notEquals, ">": .greater, "<": .less, ">=": .greaterOrEqual, "<=": .lessOrEqual]
            return ops[m[2]].map { .test(key: m[1], op: $0, value: value) }
        }
        return nil
    }

    /// Whether a row has the value `key` names. A formula, `this`, a part of a
    /// property (`a.b`), a sum (`a - b`) or a fact about the file that Context
    /// doesn't keep would look empty in every row and so hide them all.
    private static func isProperty(_ key: String) -> Bool {
        var key = key.trimmingCharacters(in: .whitespaces).lowercased()
        if NoteRowSource.fileKeys.contains(key) { return true }
        if key.hasPrefix("note.") { key.removeFirst(5) }
        return !key.contains(".") && !key.contains(" - ")
    }

    /// One quoted text and nothing after it, unlike `"a" && b == "c"`.
    private static func isLiteral(_ text: String) -> Bool {
        guard text.count >= 2, let quote = text.first, quote == "\"" || quote == "'", text.last == quote else { return false }
        var isEscaped = false
        for c in text.dropFirst().dropLast() {
            if isEscaped { isEscaped = false } else if c == "\\" { isEscaped = true } else if c == quote { return false }
        }
        return !isEscaped
    }

    private static func unquote(_ text: String) -> String {
        guard text.count >= 2, let q = text.first, q == text.last, q == "\"" || q == "'" else { return text }
        return String(text.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
    }

    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// Arguments split at commas outside quotes.
    private static func split(_ text: String) -> [String] {
        var out: [String] = [], current = "", quote: Character?
        for c in text {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
                current.append(c)
            } else if c == "," {
                out.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(c)
            }
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { out.append(last) }
        return out
    }
}

/// One row: a note and its cells.
public struct NoteRow: Equatable, Sendable {
    /// Vault-relative, slash-separated: what `ContextCommand.property` takes.
    public var path: String
    /// The file's name without its ending.
    public var name: String
    public var modified: Date
    /// Private or unreadable. Only rows for the person's own screen can be.
    public var isHiddenFromAI: Bool
    /// Every value of each column asked for, by the column as asked.
    public var values: [String: [String]]

    public init(path: String, name: String, modified: Date, isHiddenFromAI: Bool = false, values: [String: [String]]) {
        (self.path, self.name, self.modified, self.isHiddenFromAI, self.values) = (path, name, modified, isHiddenFromAI, values)
    }

    /// The text of a cell: a list's values with ", " between.
    public func cell(_ column: String) -> String { (values[column] ?? []).joined(separator: ", ") }
}

public struct NoteRowsPage: Equatable, Sendable {
    public var rows: [NoteRow]
    /// Rows that match, before `offset` and `limit`.
    public var total: Int
    /// More notes than `scanLimit` were there, so rows may be missing.
    public var isTruncated: Bool
    public var unsupported: [String]
}

/// How keys and values are read, shared by the filter and the sort.
struct NoteRowSource {
    let path: String
    let modified: Date
    let props: [String: [String]]

    /// What `values` knows about the file itself.
    static let fileKeys: Set<String> = ["file.name", "file.path", "file.folder", "file.ext", "file.mtime", "file.tags"]

    static func key(_ raw: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if key.hasPrefix("note.") { key.removeFirst(5) }
        if key == "tags" || key == "file.tags" { return "tag" }
        return key
    }

    func values(_ raw: String) -> [String] {
        let key = Self.key(raw)
        switch key {
        case "file.name": return [IndexRecord.plainName(path)]
        case "file.path": return [path]
        case "file.folder": return [(path as NSString).deletingLastPathComponent]
        case "file.ext": return [(path as NSString).pathExtension]
        case "file.mtime": return [modified.ISO8601Format()]
        default: return props[key] ?? []
        }
    }

    func matches(_ filter: NoteRowFilter?) -> Bool {
        guard let filter else { return true }
        switch filter {
        case .all(let items): return items.allSatisfy(matches)
        case .any(let items): return items.contains(where: matches)
        case .nor(let items): return !items.contains(where: matches)
        case .test(let key, let op, let value): return test(key, op, value)
        }
    }

    private func test(_ key: String, _ op: NoteRowFilter.Op, _ value: String) -> Bool {
        let want = IndexQuery.fold(value)
        let have = values(key).map(IndexQuery.fold)
        switch op {
        case .equals: return have.contains(want)
        case .notEquals: return !have.contains(want)
        case .contains: return have.contains { $0.contains(want) }
        case .isEmpty: return have.allSatisfy(\.isEmpty)
        case .isNotEmpty: return have.contains { !$0.isEmpty }
        case .inFolder:
            let folder = IndexQuery.fold((path as NSString).deletingLastPathComponent), wanted = want.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return wanted.isEmpty || folder == wanted || folder.hasPrefix(wanted + "/")
        case .hasTag:
            let tag = want.hasPrefix("#") ? String(want.dropFirst()) : want
            return (props["tag"] ?? []).map(IndexQuery.fold).contains { $0 == tag || $0.hasPrefix(tag + "/") }
        case .greater, .less, .greaterOrEqual, .lessOrEqual:
            for one in have {
                guard let order = Self.compare(one, want) else { continue }
                let passes: Bool
                switch op {
                case .greater: passes = order == .orderedDescending
                case .less: passes = order == .orderedAscending
                case .greaterOrEqual: passes = order != .orderedAscending
                default: passes = order != .orderedDescending
                }
                if passes { return true }
            }
            return false
        }
    }

    /// A plain decimal number, not `nan`, `inf` or `0x10`.
    static func number(_ text: String) -> Double? {
        guard !text.isEmpty, text.allSatisfy({ "0123456789+-.eE".contains($0) }), let x = Double(text), x.isFinite else { return nil }
        return x
    }

    /// A total order for sorting: numbers first by value, then words. Unlike
    /// `compare` it is a strict weak order whatever the cells hold.
    static func sortOrder(_ a: String, _ b: String) -> ComparisonResult {
        switch (number(a), number(b)) {
        case let (x?, y?): return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        case (_?, nil): return .orderedAscending
        case (nil, _?): return .orderedDescending
        case (nil, nil): return a.localizedStandardCompare(b)
        }
    }

    /// Numbers as numbers, anything else as words. Nil when one has no value.
    static func compare(_ a: String, _ b: String) -> ComparisonResult? {
        guard !a.isEmpty, !b.isEmpty else { return nil }
        if let x = number(a), let y = number(b) { return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending) }
        return a.localizedStandardCompare(b)
    }
}

extension IndexReader {
    /// The rows of a table of notes. Fails closed: for an AI (`includePrivate:
    /// false`) a note is a row only if it passes the check every other answer
    /// passes, and its cells are read from the file as it is now, so a note
    /// that turned private after the last scan is gone and its values are
    /// never in the answer. A note of which the person left parts out has
    /// empty cells.
    ///
    /// `inOnePage` gives all the rows at once, whatever the query's offset and
    /// limit: every page is a whole scan.
    public func rows(_ query: NoteRowQuery, includePrivate: Bool, inOnePage: Bool = false) async throws -> NoteRowsPage {
        let scan = min(max(query.scanLimit, 0), NoteRowQuery.mostScanned)
        let folder = query.folder.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")).precomposedStringWithCanonicalMapping }.flatMap { $0.isEmpty ? nil : $0 }
        // What the index can narrow to. The same tests run again on what comes
        // back, because the index may be behind the files.
        var sql = " AND i.kind = 'note' AND i.path NOT LIKE 'Clipboard/%'"
        var values: [SQLiteValue] = []
        if let folder, folder.utf8.allSatisfy({ $0 < 0x80 }) {
            sql += " AND i.path LIKE ? ESCAPE '\\'"
            values.append(.text(Self.escapeLike(folder) + "/%"))
        }
        for (key, value) in Self.equalities(query.filter) {
            sql += " AND i.id IN (SELECT item FROM prop WHERE key = ? AND fold = ?)"
            values += [.text(key), .text(IndexQuery.fold(value))]
        }
        let (sqlText, bindings) = (sql, values)
        let (shown, stored): ([Shown], [String: [String: [String]]]) = try await call { call in
            let shown = try await find(
                call, includePrivate: includePrivate, limit: scan,
                rows: { db, most in
                    try db.query(
                        "SELECT \(Self.columns) FROM item i WHERE i.companion = 0 AND (? <> 0 OR i.hidden = 0)\(sqlText) ORDER BY coalesce(i.opened, i.modified) DESC, i.id LIMIT ?",
                        bindings: [.int(includePrivate ? 1 : 0)] + bindings + [.int(most)])
                },
                stillFits: { _ in true })
            // Values of files the index still describes come from the index.
            let paths = shown.filter { $0.record == nil }.map(\.item.path)
            var stored: [String: [String: [String]]] = [:]
            for start in stride(from: 0, to: paths.count, by: 300) {
                let chunk = Array(paths[start..<min(start + 300, paths.count)])
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                let found = try read(call) { db in
                    try db.query(
                        "SELECT i.path, p.key, p.text FROM prop p JOIN item i ON i.id = p.item WHERE i.path IN (\(marks)) ORDER BY p.rowid",
                        bindings: chunk.map(SQLiteValue.text))
                }
                for row in found { stored[row.text(at: 0) ?? "", default: [:]][row.text(at: 1) ?? "", default: []].append(row.text(at: 2) ?? "") }
            }
            return (shown, stored)
        }

        var sources: [(item: IndexedItem, source: NoteRowSource)] = []
        for one in shown {
            var props: [String: [String]] = [:]
            if let record = one.record {
                for prop in record.props { props[prop.key, default: []].append(prop.text) }
            } else {
                props = stored[one.item.path] ?? [:]
            }
            if one.item.path.hasPrefix("Clipboard/") { continue }
            let source = NoteRowSource(path: one.item.path, modified: one.item.modified, props: props)
            if let folder {
                let own = (one.item.path as NSString).deletingLastPathComponent.precomposedStringWithCanonicalMapping
                guard own == folder || own.hasPrefix(folder + "/") else { continue }
            }
            guard source.matches(query.filter) else { continue }
            sources.append((one.item, source))
        }
        // Sort keys are worked out once per row, not at every comparison.
        let order = query.sort
        var decorated = sources.map { one in
            (one: one, keys: order.map { IndexQuery.fold(one.source.values($0.key).first ?? "") })
        }
        decorated.sort { a, b in
            for (index, key) in order.enumerated() {
                let x = a.keys[index], y = b.keys[index]
                // Rows without a value come last, whichever way it goes.
                if x.isEmpty != y.isEmpty { return y.isEmpty }
                let result = NoteRowSource.sortOrder(x, y)
                if result != .orderedSame { return (result == .orderedAscending) != key.descending }
            }
            return a.one.item.path.localizedStandardCompare(b.one.item.path) == .orderedAscending
        }
        sources = decorated.map(\.one)
        let from = inOnePage ? 0 : min(max(query.offset, 0), sources.count)
        let to = inOnePage ? sources.count : min(from + min(max(query.limit, 0), NoteRowQuery.mostPerPage), sources.count)
        let rows = sources[from..<to].map { one in
            var cells: [String: [String]] = [:]
            for column in query.columns { cells[column] = one.source.values(column) }
            return NoteRow(
                path: one.item.path, name: IndexRecord.plainName(one.item.path), modified: one.item.modified,
                isHiddenFromAI: one.item.isHiddenFromAI, values: cells)
        }
        return NoteRowsPage(rows: Array(rows), total: sources.count, isTruncated: scan == 0 || shown.count >= scan, unsupported: query.unsupported)
    }

    private static func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
    }

    /// `key == value` tests that every row must pass, at the top of the filter.
    private static func equalities(_ filter: NoteRowFilter?) -> [(String, String)] {
        switch filter {
        case .test(let key, .equals, let value)?:
            let k = NoteRowSource.key(key)
            return k.hasPrefix("file.") || k == "tag" ? [] : [(k, value)]
        case .all(let items)?: return items.flatMap { equalities($0) }
        default: return []
        }
    }
}
