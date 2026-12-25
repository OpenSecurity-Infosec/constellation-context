import Foundation

/// How large a stranger's view can grow while SQLite compiles it.
///
/// SQLite writes a view's formulas into whatever reads the view, once for each
/// time a column is used. Views on views that each use a column ten times grow
/// tenfold per level, and that happens during compiling, where neither the
/// time limit nor a cancel is looked at. So the size is worked out first, from
/// the text of the views, always erring on the large side.
///
/// For one SELECT that is: its own words, everything it reads, and for each use
/// of a name the longest formula that name could stand for, in the views it
/// reads or in the SELECT itself. A UNION copies its reader once per arm.
struct SQLiteViewSizes {
    /// In words of SQL. The estimate is far too large for most views; of 599
    /// made-up ones just under it, none took more than 0.4 seconds.
    static let largest = 200_000.0
    private static let longestText = 100_000
    private static let deepest = 40

    private let texts: [String: String]
    private var known: [String: Size] = [:]
    private var open: Set<String> = []

    private struct Size {
        var words: Double
        /// The longest formula of one column.
        var column: Double
        var arms: Double
        static let tooLarge = Size(words: .infinity, column: .infinity, arms: 1)
        static let table = Size(words: 1, column: 1, arms: 1)
    }

    /// `texts` has the CREATE VIEW statement of every view, by lowercase name.
    init(texts: [String: String]) { self.texts = texts }

    mutating func isTooLarge(_ view: String) -> Bool {
        !(size(ofView: view.lowercased()).words <= Self.largest)
    }

    private mutating func size(ofView name: String) -> Size {
        if let size = known[name] { return size }
        guard let text = texts[name] else { return .table }
        // A view that reads itself, or a very long chain.
        guard text.utf8.count <= Self.longestText, open.count < Self.deepest, open.insert(name).inserted else { return .tooLarge }
        defer { open.remove(name) }
        var reader = Reader(words: Self.words(in: text))
        let found = reader.readView().map { size(of: $0, named: [:]) } ?? .tooLarge
        known[name] = found
        return found
    }

    private mutating func size(of query: Query, named outer: [String: Size]) -> Size {
        var named = outer
        for (name, inner) in query.named {
            // Reading itself is allowed here, and such a query is never written out.
            var inside = named
            inside[name] = .table
            named[name] = size(of: inner, named: inside)
        }
        var total = Size(words: 0, column: 1, arms: 0)
        for select in query.selects {
            let inner = select.inner.map { size(of: $0, named: named) }
            let parts = inner + select.reads.map { named[$0] ?? size(ofView: $0) }
            let arms = parts.reduce(1) { $0 * $1.arms }
            let longest = parts.reduce(1) { max($0, $1.column) }
            var column = 1.0
            for item in select.items {
                column = max(column, Double(item.words) + Double(item.uses) * longest + inner[item.inner].reduce(0) { $0 + $1.words })
            }
            let written = parts.reduce(0) { $0 + $1.words * arms / $1.arms }
            total.words += arms * (Double(select.words) + Double(select.usesInAll) * longest + Double(select.reuses) * column)
                + Double(1 + select.stars) * written
            total.column = max(total.column, column)
            total.arms += arms
            if !(total.words <= Self.largest) { return .tooLarge }
        }
        total.arms = max(1, total.arms)
        return total
    }

    // MARK: - Words

    private enum Word: Equatable {
        case name(String, isQuoted: Bool)
        case number
        case symbol(Character)

        var plain: String? { if case .name(let text, false) = self { text } else { nil } }
        var name: String? { if case .name(let text, _) = self { text } else { nil } }
    }

    /// Splits SQL as SQLite does. Text in single quotes counts as a name:
    /// SQLite sometimes takes it for one.
    private static func words(in text: String) -> [Word] {
        let bytes = Array(text.utf8)
        var words: [Word] = []
        var at = 0
        func isLetter(_ byte: UInt8) -> Bool {
            byte >= 0x80 || byte == 95 || byte == 36 || (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        while at < bytes.count {
            let byte = bytes[at]
            let next = at + 1 < bytes.count ? bytes[at + 1] : 0
            switch byte {
            case 9, 10, 12, 13, 32: at += 1
            case 45 where next == 45: // -- to the end of the line
                while at < bytes.count, bytes[at] != 10 { at += 1 }
            case 47 where next == 42: // /* */
                at += 2
                while at < bytes.count, !(bytes[at] == 47 && bytes[at - 1] == 42) { at += 1 }
                at += 1
            case 34, 39, 96, 91: // " ' ` [
                let close = byte == 91 ? 93 : byte
                var inside: [UInt8] = []
                at += 1
                while at < bytes.count {
                    if bytes[at] == close {
                        guard byte != 91, at + 1 < bytes.count, bytes[at + 1] == close else { break }
                        at += 1
                    }
                    inside.append(bytes[at])
                    at += 1
                }
                at += 1
                words.append(.name(String(decoding: inside, as: UTF8.self).lowercased(), isQuoted: true))
            case _ where isLetter(byte):
                let start = at
                while at < bytes.count, isLetter(bytes[at]) { at += 1 }
                words.append((48...57).contains(byte) ? .number : .name(String(decoding: bytes[start..<at], as: UTF8.self).lowercased(), isQuoted: false))
            default:
                words.append(.symbol(Character(UnicodeScalar(byte))))
                at += 1
            }
        }
        return words
    }

    // MARK: - Reading a SELECT

    private struct Query {
        var named: [(String, Query)] = []
        var selects: [Select] = []
    }

    private struct Select {
        var words = 0
        /// Queries in brackets, in FROM or in a formula.
        var inner: [Query] = []
        /// Tables and views named in FROM.
        var reads: [String] = []
        var uses: [String: Int] = [:]
        var given: Set<String> = []
        /// `*` and `ORDER BY 2` use columns without naming them.
        var stars = 0
        var positions = 0

        /// The formulas between SELECT and FROM.
        var items: [Item] = []
        private var isListOver = false
        private var counted = Item(words: 0, uses: 0, inner: 0..<0)

        var usesInAll: Int { uses.values.reduce(0, +) + stars }
        /// Uses of a name for a formula of this same SELECT.
        var reuses: Int { given.reduce(positions) { $0 + (uses[$1] ?? 0) } }

        struct Item {
            var words: Int
            var uses: Int
            var inner: Range<Int>
        }

        mutating func endItem(isLast: Bool = false) {
            guard !isListOver else { return }
            isListOver = isLast
            items.append(Item(words: words - counted.words, uses: usesInAll - counted.uses, inner: counted.inner.upperBound..<inner.count))
            counted = Item(words: words, uses: usesInAll, inner: 0..<inner.count)
        }
    }

    private struct Reader {
        let words: [Word]
        var at = 0

        init(words: [Word]) { self.words = words }

        private func word(_ offset: Int = 0) -> Word? { words.indices.contains(at + offset) ? words[at + offset] : nil }

        /// Skips `CREATE VIEW name(columns) AS`.
        mutating func readView() -> Query? {
            while let next = word(), next.plain != "as" { _ = next; at += 1 }
            at += 1
            let query = readQuery()
            return query.selects.isEmpty || at < words.count && word() != .symbol(";") ? nil : query
        }

        /// Reads up to the closing bracket or the end.
        private mutating func readQuery() -> Query {
            var query = Query()
            if word()?.plain == "with" {
                at += 1
                if word()?.plain == "recursive", word(1)?.plain != "as" { at += 1 }
                while let name = word()?.name {
                    at += 1
                    while let next = word(), next.plain != "as" { _ = next; at += 1 }
                    while let next = word(), next != .symbol("(") { _ = next; at += 1 }
                    at += 1
                    query.named.append((name, readQuery()))
                    at += 1
                    guard word() == .symbol(",") else { break }
                    at += 1
                }
            }
            var select = Select()
            readPart(of: &query, &select, isFrom: false, startsQuery: true)
            select.endItem()
            query.selects.append(select)
            return query
        }

        private static let reserved: Set<String> = [
            "select", "from", "where", "and", "or", "not", "null", "is", "in", "as", "case", "when", "then", "else", "on",
            "join", "group", "order", "having", "limit", "distinct", "all", "exists", "between", "values", "using", "collate",
            "isnull", "notnull", "union", "intersect", "except"
        ]
        private static let endsFrom: Set<String> = ["where", "group", "order", "having", "limit", "window"]

        /// Reads until the bracket this part is in closes.
        private mutating func readPart(of query: inout Query, _ select: inout Select, isFrom: Bool, startsQuery: Bool) {
            var isFrom = isFrom
            var before: Word?
            var cases = 0
            var isAfterBy = false
            while let next = word(), next != .symbol(")") {
                select.words += 1
                switch next {
                case .symbol("("):
                    at += 1
                    if let first = word()?.plain, first == "select" || first == "with" || first == "values" {
                        let inner = readQuery()
                        // A column of this SELECT may be used inside.
                        for (name, count) in inner.selects.reduce(into: [String: Int](), { all, one in
                            for (name, count) in one.uses { all[name, default: 0] += count }
                        }) { select.uses[name, default: 0] += count }
                        select.inner.append(inner)
                    } else {
                        let opensFrom = isFrom && (before == nil || before == .symbol("(") || before == .symbol(",")
                            || before?.plain == "from" || before?.plain == "join")
                        readPart(of: &query, &select, isFrom: opensFrom, startsQuery: false)
                    }
                    before = .symbol(")")
                    at += 1
                    continue
                case .symbol("*"):
                    if before?.plain == "select" || before?.plain == "distinct" || before?.plain == "all"
                        || before == .symbol(",") || before == .symbol(".") { select.stars += 1 }
                case .number:
                    if isAfterBy { select.positions += 1 }
                case .symbol(let symbol):
                    if symbol != "," { isAfterBy = false } else if startsQuery { select.endItem() }
                case .name(let name, let isQuoted):
                    let plain = isQuoted ? nil : name
                    if startsQuery, let plain, ["union", "intersect", "except"].contains(plain) {
                        select.endItem()
                        query.selects.append(select)
                        select = Select()
                        isFrom = false
                    }
                    if startsQuery, plain == "from" { select.endItem(isLast: true) }
                    if plain == "from" { isFrom = true }
                    if let plain, Self.endsFrom.contains(plain) { isFrom = false }
                    if plain == "by" { isAfterBy = true } else if plain != "asc", plain != "desc" { isAfterBy = false }
                    if plain == "case" { cases += 1 }
                    if plain == "end", cases > 0 { cases -= 1; break }
                    if plain == "by", before?.plain == "order" || before?.plain == "group" 
                        || before?.plain == "partition" && word(-2) == .symbol("(") {
                        before = .symbol(",")
                        at += 1
                        continue
                    }
                    if let plain, Self.reserved.contains(plain) { break }
                    // `table.` and `function(` are not columns.
                    if word(1) == .symbol(".") || word(1) == .symbol("(") {
                        before = word(1) == .symbol(".") ? before : next
                        at += word(1) == .symbol(".") ? 2 : 1
                        continue
                    }
                    let follows = before?.plain
                    if isFrom, before == nil || follows == "from" || follows == "join" || before == .symbol(",") || before == .symbol("(") {
                        select.reads.append(name)
                        break
                    }
                    if follows == "in" { select.reads.append(name) }
                    if follows == "as" {
                        select.given.insert(name)
                        break
                    }
                    select.uses[name, default: 0] += 1
                    // `formula name`, without AS. Some of these are not one.
                    let isGiven: Bool = switch before {
                    case .name(let last, let isQuoted): last == "end" || isQuoted || !Self.reserved.contains(last)
                    case .number, .symbol(")"): true
                    default: false
                    }
                    if isGiven { select.given.insert(name) }
                }
                before = next
                at += 1
            }
        }
    }
}
