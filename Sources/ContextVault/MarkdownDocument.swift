import Foundation

/// A Markdown file split into its YAML frontmatter block and body.
///
/// Round-trips are byte-identical: `text` reassembles exactly what was
/// parsed. Edits through `setValue` touch only the named key's lines and
/// leave every other byte of the header alone (ADR-0001).
public struct MarkdownDocument: Equatable, Sendable {
    /// The full header including both `---` fences and the newline after
    /// the closing fence. Nil when the file has no frontmatter.
    public private(set) var header: String?
    public var body: String

    public init(header: String? = nil, body: String) {
        self.header = header
        self.body = body
    }

    public init(parsing text: String) {
        guard let split = Self.splitHeader(text) else {
            header = nil
            body = text
            return
        }
        header = split.header
        body = split.body
    }

    public var text: String { (header ?? "") + body }

    /// Raw YAML between the fences, without the fences.
    public var yaml: String? {
        guard let header else { return nil }
        let lines = Self.lines(header)
        guard lines.count >= 2 else { return "" }
        return lines.dropFirst().dropLast().map(\.content).joined(separator: "\n")
    }

    // MARK: - Reading

    /// Top-level scalar value for `key`, with surrounding quotes removed.
    /// Lists come back joined with ", "; use `list(for:)` for elements.
    public func value(for key: String) -> String? {
        guard let entry = entries().first(where: { $0.key == key }) else { return nil }
        switch entry.value {
        case .scalar(let s): return s
        case .list(let items): return items.joined(separator: ", ")
        }
    }

    public func list(for key: String) -> [String] {
        guard let entry = entries().first(where: { $0.key == key }) else { return [] }
        switch entry.value {
        case .scalar(let s): return s.isEmpty ? [] : [s]
        case .list(let items): return items
        }
    }

    public var keys: [String] { entries().map(\.key) }

    /// The first top-level key, spelled as the file spells it (quotes kept, so
    /// it can be given to `setValue`), that is one of `names` without regard to
    /// letter case and quotes.
    public func existingKey(matching names: [String]) -> String? {
        let wanted = Set(names.map { $0.lowercased() })
        return keys.first { wanted.contains(Self.unquote($0).lowercased()) }
    }

    /// True when the key (as `keys` spells it) holds a list.
    public func holdsList(for key: String) -> Bool {
        if case .list? = entries().first(where: { $0.key == key })?.value { return true }
        return false
    }

    /// Tags from frontmatter (`tags:`) plus inline `#tags` in the body.
    public var tags: [String] {
        var out: [String] = list(for: "tags").map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
        let pattern = #"(?:^|\s)#([A-Za-z][\w/-]*)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let ns = body as NSString
            for match in regex.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                out.append(ns.substring(with: match.range(at: 1)))
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// First non-empty body line with leading `#` heading marks removed.
    public var title: String {
        for line in body.components(separatedBy: .newlines) {
            var t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            while t.hasPrefix("#") { t.removeFirst() }
            return t.trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    // MARK: - Editing

    /// Sets, replaces, or (with nil) removes one top-level key. Other keys,
    /// comments, ordering, and the fence lines are preserved exactly.
    public mutating func setValue(_ value: String?, for key: String) {
        let rendered = value.map { "\(key): \(Self.quoteIfNeeded($0))" }
        replaceEntry(key: key, with: rendered.map { [$0] })
    }

    /// Sets a key to YAML's own `true` or `false`, which Obsidian shows as a
    /// checkbox. `setValue("true", …)` writes the word, in quotes.
    public mutating func setFlag(_ isOn: Bool, for key: String) {
        replaceEntry(key: key, with: ["\(key): \(isOn)"])
    }

    /// Whether the file has YAML's own `true` or `false` here, which Obsidian
    /// shows as a checkbox, and not that word in quotes.
    public func isFlag(for key: String) -> Bool {
        guard let lines = self.lines(for: key), lines.count == 1, let colon = lines[0].firstIndex(of: ":") else { return false }
        return ["true", "false"].contains(lines[0][lines[0].index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// The lines of one top-level key exactly as the file has them, without
    /// their line ends. Nil when the key is not there.
    public func lines(for key: String) -> [String]? {
        guard let header else { return nil }
        let inner = Self.lines(header).dropFirst().dropLast().map(\.content)
        return Self.spans(inner).first { $0.key == key }.map { Array(inner[$0.start...$0.end]) }
    }

    /// The line between the fences that a top-level key starts on, from 0.
    public func place(of key: String) -> Int? {
        guard let header else { return nil }
        return Self.spans(Self.lines(header).dropFirst().dropLast().map(\.content)).first { $0.key == key }?.start
    }

    /// Puts back what `lines(for:)` gave, in place of `key` where it is there.
    /// Else at `place`, from `place(of:)`, or at the end when that is now in
    /// the middle of another key.
    /// False, and nothing done, when these are not the lines of one key.
    public mutating func setLines(_ lines: [String], for key: String, at place: Int? = nil) -> Bool {
        let spans = Self.spans(lines)
        guard spans.count == 1, spans[0].start == 0, spans[0].end == lines.count - 1,
              !lines.contains(where: { $0 == "---" || $0.contains(where: \.isNewline) }) else { return false }
        replaceEntry(key: key, with: lines, at: place)
        return true
    }

    public mutating func setList(_ items: [String]?, for key: String) {
        let rendered = items.map { list -> [String] in
            list.isEmpty ? ["\(key): []"] : ["\(key):"] + list.map { "  - \(Self.quoteIfNeeded($0))" }
        }
        replaceEntry(key: key, with: rendered)
    }

    private mutating func replaceEntry(key: String, with newLines: [String]?, at place: Int? = nil) {
        guard let header else {
            guard let newLines else { return }
            self.header = "---\n" + newLines.joined(separator: "\n") + "\n---\n"
            return
        }
        var lines = Self.lines(header)
        guard lines.count >= 2 else { return }
        let newline = lines[0].terminator.isEmpty ? "\n" : lines[0].terminator
        let inner = Array(lines[1..<(lines.count - 1)])
        let spans = Self.spans(inner.map(\.content))
        let replacement = (newLines ?? []).map { Line(content: $0, terminator: newline) }
        if let span = spans.first(where: { $0.key == key }) {
            lines.replaceSubrange((span.start + 1)...(span.end + 1), with: replacement)
        } else if !replacement.isEmpty {
            let isFree = place.map { place in (0...inner.count).contains(place) && !spans.contains { $0.start < place && place <= $0.end } } ?? false
            lines.insert(contentsOf: replacement, at: isFree ? (place ?? 0) + 1 : lines.count - 1)
        }
        self.header = lines.map { $0.content + $0.terminator }.joined()
    }

    // MARK: - Parsing

    struct Line: Equatable {
        var content: String
        var terminator: String
    }

    enum Value: Equatable {
        case scalar(String)
        case list([String])
    }

    struct Entry: Equatable {
        var key: String
        var value: Value
    }

    struct Span {
        var key: String
        var start: Int
        var end: Int
    }

    func entries() -> [Entry] {
        guard let yaml else { return [] }
        let lines = yaml.components(separatedBy: "\n")
        return Self.spans(lines).compactMap { span in
            let first = lines[span.start]
            guard let colon = first.firstIndex(of: ":") else { return nil }
            let rest = first[first.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if rest.isEmpty {
                let items = lines[span.start...span.end].dropFirst().compactMap { line -> String? in
                    let t = line.trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix("- ") || t == "-" else { return nil }
                    return Self.unquote(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))
                }
                return Entry(key: span.key, value: items.isEmpty ? .scalar("") : .list(items))
            }
            if rest.hasPrefix("["), rest.hasSuffix("]") {
                let items = rest.dropFirst().dropLast().split(separator: ",")
                    .map { Self.unquote($0.trimmingCharacters(in: .whitespaces)) }
                    .filter { !$0.isEmpty }
                return Entry(key: span.key, value: .list(items))
            }
            return Entry(key: span.key, value: .scalar(Self.unquote(rest)))
        }
    }

    /// Top-level keys and the line range each one covers (its key line
    /// plus any indented continuation lines).
    static func spans(_ lines: [String]) -> [Span] {
        var spans: [Span] = []
        for (i, line) in lines.enumerated() {
            let isTopLevel = !(line.first?.isWhitespace ?? true) && !line.hasPrefix("#") && !line.hasPrefix("-")
            if isTopLevel, let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                spans.append(Span(key: key, start: i, end: i))
            } else if !spans.isEmpty, line.first?.isWhitespace == true || line.hasPrefix("-") {
                spans[spans.count - 1].end = i
            }
        }
        return spans
    }

    static func splitHeader(_ text: String) -> (header: String, body: String)? {
        let lines = Self.lines(text)
        guard let first = lines.first, first.content == "---", !first.terminator.isEmpty else { return nil }
        for i in 1..<lines.count where lines[i].content == "---" || lines[i].content == "..." {
            let header = lines[0...i].map { $0.content + $0.terminator }.joined()
            let body = String(text.dropFirst(header.count))
            return (header, body)
        }
        return nil
    }

    /// Splits keeping each line's exact terminator ("\n", "\r\n", or "").
    static func lines(_ text: String) -> [Line] {
        var out: [Line] = []
        var current = ""
        var iterator = text.makeIterator()
        while let ch = iterator.next() {
            if ch == "\n" {
                out.append(Line(content: current, terminator: "\n"))
                current = ""
            } else if ch == "\r\n" {
                out.append(Line(content: current, terminator: "\r\n"))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { out.append(Line(content: current, terminator: "")) }
        return out
    }

    static func unquote(_ s: String) -> String {
        guard s.count >= 2, let quote = s.first, quote == s.last else { return s }
        let inner = String(s.dropFirst().dropLast())
        if quote == "'" { return inner }
        guard quote == "\"" else { return s }
        // Undoes `quoteIfNeeded`. Other escapes stay as they are.
        var out = ""
        var rest = inner[...]
        while let ch = rest.popFirst() {
            if ch == "\\", let next = rest.first, next == "\\" || next == "\"" { out.append(rest.removeFirst()) } else { out.append(ch) }
        }
        return out
    }

    static func quoteIfNeeded(_ s: String) -> String {
        let special = CharacterSet(charactersIn: ":#[]{},&*!|>'\"%@`")
        let needs = s.isEmpty || s.unicodeScalars.contains { special.contains($0) }
            || s.hasPrefix(" ") || s.hasSuffix(" ") || s.hasPrefix("-") || s.hasPrefix("?")
            || ["null", "~", "true", "false", "yes", "no", "on", "off"].contains(s.lowercased())
        guard needs else { return s }
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
