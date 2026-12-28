import Foundation

/// One thing a pack carries.
public enum PackItem: Equatable, Sendable {
    /// A note, whole.
    case note(path: String)
    /// A file, or only some of its pages. `wordsOnly` leaves the pictures of
    /// the pages out.
    case file(path: String, pages: [Int]?, wordsOnly: Bool)
    /// A board, or one part of it as fractions of the whole from the top left.
    case board(path: String, region: Region?)
    /// Every note with this tag as it is right now, each as a short version.
    case tag(String, limit: Int?)
    /// A table file the AI asks questions of. Nothing is copied out of it.
    case table(path: String, query: String?)
    /// A line this version cannot read. It is kept as written and never sent.
    case unknown(raw: String)

    public struct Region: Equatable, Sendable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }
    }

    /// What the screen shows under the name, such as "pages 3 and 4".
    public var detail: String {
        switch self {
        case .note: return ""
        case .file(_, let pages, let wordsOnly):
            var parts: [String] = []
            if let pages, !pages.isEmpty { parts.append(PackManifest.pagesPhrase(pages)) }
            if wordsOnly { parts.append("words only") }
            return parts.joined(separator: ", ")
        case .board(_, let region): return region == nil ? "" : "one part"
        case .tag(let tag, _): return "Everything tagged \(tag)"
        case .table(_, let query): return query == nil ? "" : "asks questions"
        case .unknown: return ""
        }
    }

    /// The vault-relative path, for the kinds that have one.
    public var path: String? {
        switch self {
        case .note(let path), .file(let path, _, _), .board(let path, _), .table(let path, _): return path
        case .tag, .unknown: return nil
        }
    }
}

/// A note with `type: pack`: everything an AI needs, named in a list.
///
/// The keys are `type`, `client_data`, `allowed_ais` and `items`. An item is
/// one JSON object on a line of its own, which is also valid YAML:
///
///     ---
///     type: pack
///     client_data: true
///     allowed_ais: ["claude-code", "servitor"]
///     items:
///       - {"note": "Projects/Larkspur/findings.md"}
///       - {"file": "Projects/Larkspur/docs/sow.pdf", "pages": [3, 4], "words_only": true}
///       - {"board": "Boards/network.excalidraw", "region": {"x": 0, "y": 0, "width": 0.5, "height": 0.5}}
///       - {"tag": "#vpn", "limit": 7}
///       - {"table": "Files/hosts.sqlite", "query": "which hosts run 9.1.4?"}
///     ---
///
/// Writing changes only those four keys. Every other line of the header and
/// the whole body stay as they were, byte for byte.
public struct PackManifest: Equatable, Sendable {
    public var items: [PackItem]
    /// True when only the AIs in `allowedAIs` may open the pack. Anything that
    /// is there but not clearly "false" counts as true.
    public var clientData: Bool
    public var allowedAIs: [String]

    public init(items: [PackItem] = [], clientData: Bool = false, allowedAIs: [String] = []) {
        self.items = items
        self.clientData = clientData
        self.allowedAIs = allowedAIs
    }

    static let keys: Set<String> = ["type", "client_data", "allowed_ais", "items"]

    // MARK: - Reading

    /// Nil when the text is not a pack: no header, or `type` is not `pack`.
    public init?(parsing text: String) {
        guard let header = Header(text) else { return nil }
        var isPack = false
        var items: [PackItem] = []
        var clientData = false
        var allowed: [String] = []
        for entry in Header.entries(in: header.lines) {
            switch entry.key {
            case "type": isPack = isPack || Self.isPack(entry.value)
            case _ where Self.isClientDataKey(entry.key):
                // Two lines that disagree, or one that is not plainly
                // false, close the pack to everyone not listed. A near-miss
                // spelling of the key counts as the key.
                if !Self.isFalse(entry.value) { clientData = true }
            case "allowed_ais": allowed += Self.list(entry)
            case "items":
                // A list written on one line is not ours to read, and is kept.
                let inline = entry.value.trimmingCharacters(in: .whitespaces)
                if !inline.isEmpty, inline != "[]" { items.append(.unknown(raw: inline)) }
                items += entry.block.filter { !$0.isEmpty }.map { Self.item(from: $0) }
            default: break
            }
        }
        // "..." ends a header, but some apps read on to the "---". What they
        // would call a Client data pack is one here too, closed to everyone
        // not listed above the "...".
        let after = Header.entries(in: header.after)
        if after.contains(where: { Self.isClientDataKey($0.key) && !Self.isFalse($0.value) }) { clientData = true }
        if clientData, after.contains(where: { $0.key == "type" && Self.isPack($0.value) }) { isPack = true }
        guard isPack else { return nil }
        self.init(items: items, clientData: clientData, allowedAIs: allowed)
    }

    /// `client_data`, `Client_data`, `client-data`, `clientdata`: any key that
    /// differs only in letter case, spaces, hyphens and underscores.
    static func isClientDataKey(_ key: String) -> Bool {
        key.lowercased().filter { $0 != "_" && $0 != "-" && $0 != " " } == "clientdata"
    }

    /// Whether `ai`, as it names itself, is on the list. Letter case, spaces
    /// and underscores don't count. This is identification, not a lock: the
    /// name is what the AI's app says about itself when it connects.
    public func lists(_ ai: String?) -> Bool {
        guard let ai, let wanted = Self.normalized(ai), !wanted.isEmpty else { return false }
        return allowedAIs.contains { Self.normalized($0) == wanted }
    }

    /// False only for the text of a pack marked Client data that does not list
    /// `ai`. Nobody in particular (nil) is on no list. The one check for every
    /// way a note's words get to an AI.
    public static func mayOpen(_ text: String, ai: String?) -> Bool {
        guard let pack = PackManifest(parsing: text), pack.clientData else { return true }
        return pack.lists(ai)
    }

    static func normalized(_ name: String) -> String? {
        let folded = name.lowercased().map { $0 == " " || $0 == "_" ? "-" : $0 }
        let text = String(folded).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    // MARK: - Writing

    /// `text` with this manifest in place of the pack keys. Text with no header
    /// gets one. Other keys, their order, the body and line endings stay.
    public func writing(into text: String) -> String {
        let block = lines()
        guard let header = Header(text) else {
            let eol = text.contains("\r\n") ? "\r\n" : "\n"
            return (["---", "type: pack"] + block + ["---"]).map { $0 + eol }.joined() + text
        }
        var out: [String] = []
        var placed = false
        var index = 0
        let eol = header.lineEnding
        while index < header.lines.count {
            let line = header.lines[index]
            if let key = Header.key(of: line), Self.keys.contains(key) || Self.isClientDataKey(key) {
                // The key's own lines go: the ones indented under it and a
                // list written flush left.
                index += 1
                while index < header.lines.count, Header.continues(header.lines[index]) { index += 1 }
                if !placed {
                    out += (["type: pack"] + block).map { $0 + eol }
                    placed = true
                }
                continue
            }
            out.append(line + eol)
            index += 1
        }
        if !placed { out += (["type: pack"] + block).map { $0 + eol } }
        return header.opening + out.joined() + header.closing + header.body
    }

    private func lines() -> [String] {
        var lines = ["client_data: \(clientData ? "true" : "false")"]
        lines.append("allowed_ais: " + Self.json(allowedAIs.map { $0 as Any }))
        if items.isEmpty { lines.append("items: []") } else {
            lines.append("items:")
            lines += items.map { "  - " + Self.line(for: $0) }
        }
        return lines
    }

    // MARK: - Items

    static func item(from raw: String) -> PackItem {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("{"), let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unknown(raw: raw) }
        func string(_ key: String) -> String? { (object[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func number(_ key: String) -> Double? { (object[key] as? NSNumber).flatMap { isBool($0) ? nil : $0.doubleValue } }
        let known: Set<String>
        let item: PackItem
        if let path = string("note") {
            known = ["note"]; item = .note(path: path)
        } else if let path = string("file") {
            known = ["file", "pages", "words_only"]
            var pages: [Int]?
            if let list = object["pages"] {
                guard let numbers = list as? [NSNumber], !numbers.isEmpty,
                      numbers.allSatisfy({ !isBool($0) && $0.intValue >= 1 && Double($0.intValue) == $0.doubleValue })
                else { return .unknown(raw: raw) }
                pages = numbers.map(\.intValue)
            }
            item = .file(path: path, pages: pages, wordsOnly: (object["words_only"] as? Bool) ?? false)
        } else if let path = string("board") {
            known = ["board", "region"]
            var region: PackItem.Region?
            if let value = object["region"] {
                guard let box = value as? [String: Any], let x = (box["x"] as? NSNumber)?.doubleValue,
                      let y = (box["y"] as? NSNumber)?.doubleValue, let w = (box["width"] as? NSNumber)?.doubleValue,
                      let h = (box["height"] as? NSNumber)?.doubleValue else { return .unknown(raw: raw) }
                region = .init(x: x, y: y, width: w, height: h)
            }
            item = .board(path: path, region: region)
        } else if let tag = string("tag") {
            known = ["tag", "limit"]
            var limit: Int?
            if object["limit"] != nil {
                guard let value = number("limit"), value >= 1, value == value.rounded(), value < 1_000 else { return .unknown(raw: raw) }
                limit = Int(value)
            }
            item = .tag(tag, limit: limit)
        } else if let path = string("table") {
            known = ["table", "query"]; item = .table(path: path, query: string("query"))
        } else { return .unknown(raw: raw) }
        // A key this version doesn't know may narrow the item.
        guard Set(object.keys).isSubset(of: known) else { return .unknown(raw: raw) }
        return item
    }

    private static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    private static func line(for item: PackItem) -> String {
        var object: [String: Any] = [:]
        switch item {
        case .note(let path): object["note"] = path
        case .file(let path, let pages, let wordsOnly):
            object["file"] = path
            if let pages { object["pages"] = pages }
            if wordsOnly { object["words_only"] = true }
        case .board(let path, let region):
            object["board"] = path
            if let region { object["region"] = ["x": region.x, "y": region.y, "width": region.width, "height": region.height] }
        case .tag(let tag, let limit):
            object["tag"] = tag
            if let limit { object["limit"] = limit }
        case .table(let path, let query):
            object["table"] = path
            if let query { object["query"] = query }
        case .unknown(let raw): return raw
        }
        return json(object)
    }

    private static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Values

    static func unquoted(_ text: String) -> String {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" { return String(value.dropFirst().dropLast()) }
        return value
    }

    private static func isPack(_ value: String) -> Bool { unquoted(value).lowercased() == "pack" }

    private static func isFalse(_ text: String) -> Bool { ["false", "no"].contains(unquoted(text).lowercased()) }

    private static func list(_ entry: Header.Entry) -> [String] {
        let value = entry.value.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("["), let data = value.data(using: .utf8) {
            if let names = (try? JSONSerialization.jsonObject(with: data)) as? [String] { return names }
            // YAML flow, with names that need no quotes.
            guard value.hasSuffix("]") else { return [] }
            return value.dropFirst().dropLast().split(separator: ",").map { unquoted(String($0)) }.filter { !$0.isEmpty }
        }
        if !value.isEmpty { return [unquoted(value)] }
        return entry.block.map(unquoted).filter { !$0.isEmpty }
    }

    /// "page 3", "pages 3 and 4", "pages 1, 2 and 5".
    public static func pagesPhrase(_ pages: [Int]) -> String {
        switch pages.count {
        case 0: return ""
        case 1: return "page \(pages[0])"
        default: return "pages " + pages.dropLast().map(String.init).joined(separator: ", ") + " and \(pages[pages.count - 1])"
        }
    }

    // MARK: - The header

    /// A header split into lines, so that what isn't ours is kept as it was.
    struct Header {
        let lines: [String]
        let lineEnding: String
        /// The closing fence as it was, with its line break.
        let closing: String
        let body: String
        /// The first line as it was, with its line break.
        let opening: String
        /// After a "..." and before the next "---": body, unless an app does
        /// not know "..." and reads on. Empty after any other end.
        let after: [String]

        init?(_ text: String) {
            guard text.hasPrefix("---") else { return nil }
            var text = text
            text.makeContiguousUTF8()
            guard let first = Self.line(of: text, from: text.startIndex), first.word == "---",
                  let head = Self.lines(of: text, from: first.end, to: ["---", "..."]) else { return nil }
            lineEnding = text.utf8.contains(0x0D) && text.contains("\r\n") ? "\r\n" : "\n"
            opening = first.line
            lines = head.lines
            closing = head.closing.line
            body = String(text[head.closing.end...])
            after = head.closing.word == "..." ? Self.lines(of: text, from: head.closing.end, to: ["---"])?.lines ?? [] : []
        }

        private typealias Line = (line: String, word: String, end: String.Index)

        /// One line with its break. Cut at the byte: to Swift "\r\n" is one
        /// character, which is neither "\n" nor white space.
        private static func line(of text: String, from start: String.Index) -> Line? {
            guard start < text.endIndex else { return nil }
            let end = text.utf8[start...].firstIndex(of: 0x0A).map { text.utf8.index(after: $0) } ?? text.endIndex
            let line = String(text[start..<end])
            return (line, line.trimmingCharacters(in: .whitespacesAndNewlines), end)
        }

        /// The lines before the first that is one of `fences`, without their
        /// breaks, and that line. Nil when there is none.
        private static func lines(of text: String, from start: String.Index, to fences: Set<String>) -> (lines: [String], closing: Line)? {
            var found: [String] = [], indented: (count: Int, line: Line)?, start = start
            while let next = line(of: text, from: start) {
                if fences.contains(next.word) {
                    if next.line.hasPrefix(next.word) { return (found, next) }
                    // An indented one counts only when there is no other.
                    if indented == nil { indented = (found.count, next) }
                }
                found.append(next.line.last?.isNewline == true ? String(next.line.dropLast()) : next.line)
                start = next.end
            }
            return indented.map { (Array(found[..<$0.count]), $0.line) }
        }

        struct Entry { var key: String; var value: String; var block: [String] }

        static func key(of line: String) -> String? {
            guard let first = line.first, first != " ", first != "\t", first != "#", first != "-" else { return nil }
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            return key.isEmpty ? nil : PackManifest.unquoted(String(key))
        }

        /// A line that belongs to the key before it.
        static func continues(_ line: String) -> Bool {
            if line.hasPrefix(" ") || line.hasPrefix("\t") { return true }
            return line.hasPrefix("- ") || line == "-"
        }

        static func entries(in lines: [String]) -> [Entry] {
            var result: [Entry] = []
            var index = 0
            while index < lines.count {
                let line = lines[index]
                index += 1
                guard let key = Self.key(of: line), let colon = line.firstIndex(of: ":") else { continue }
                var block: [String] = []
                while index < lines.count, Self.continues(lines[index]) {
                    var text = lines[index].trimmingCharacters(in: .whitespaces)
                    if text.hasPrefix("- ") { text = String(text.dropFirst(2)) } else if text == "-" { text = "" }
                    block.append(text)
                    index += 1
                }
                result.append(Entry(key: key, value: String(line[line.index(after: colon)...]), block: block))
            }
            return result
        }
    }
}

extension PackManifest {
    /// A rough count that errs high, the same measure the handover uses:
    /// about three bytes of text to a token.
    public static func tokens(ofText text: String) -> Int { (text.utf8.count + 2) / 3 }
}
