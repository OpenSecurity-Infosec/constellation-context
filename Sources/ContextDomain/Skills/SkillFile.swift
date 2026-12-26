import Foundation

/// A `SKILL.md` in the open Agent Skills format, read and judged by that
/// format's rules and nothing else, so any AI that reads skills can use the
/// folder as it is.
///
/// - `name`: 1 to 64 characters, lowercase letters, digits and single
///   hyphens, and the folder's name.
/// - `description`: 1 to 1,024 characters.
/// - `metadata`: text values only. Context's own fields go there with a
///   `context-` prefix (`context-tags`, `context-folders`).
///
/// Where copies are and when a skill was used are not in the file: writing
/// them there would change every copy each time.
public struct SkillFile: Equatable, Sendable {
    public static let nameLengths = 1...64
    public static let descriptionLimit = 1_024
    /// The format asks to keep a file under this; it is advice, not a rule.
    public static let adviseLines = 500
    public static let tagsKey = "context-tags"
    public static let foldersKey = "context-folders"

    public let name: String
    public let description: String
    /// Text to text. A value that is not text is not here, and is a problem.
    public let metadata: [String: String]
    /// Everything after the front matter.
    public let body: String
    public let lineCount: Int
    private let metadataIsText: Bool

    /// What is wrong with a skill file. `longFile` only advises.
    public enum Problem: Equatable, Sendable {
        case noFrontMatter, noName, nameTooLong, nameBadCharacters, nameNotFolder
        case noDescription, descriptionTooLong, metadataNotText, longFile

        public var isBlocking: Bool { self != .longFile }
    }

    /// Nil unless the text starts with a closed `---` front matter block.
    public init?(parsing text: String) {
        var source = text.replacingOccurrences(of: "\r\n", with: "\n")
        if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
        let lines = source.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let close = lines.indices.dropFirst().first(where: { ["---", "..."].contains(lines[$0].trimmingCharacters(in: .whitespaces)) })
        else { return nil }
        let entries = Self.entries(Array(lines[1..<close]))
        var name = "", description = "", metadata: [String: String] = [:], isText = true
        for entry in entries {
            switch entry.key {
            case "name": name = Self.scalar(entry.rest, entry.more).trimmingCharacters(in: .whitespacesAndNewlines)
            case "description": description = Self.scalar(entry.rest, entry.more).trimmingCharacters(in: .whitespacesAndNewlines)
            case "metadata":
                let (map, text) = Self.metadata(entry.rest, entry.more)
                metadata = map
                isText = isText && text
            default: break
            }
        }
        self.name = name
        self.description = description
        self.metadata = metadata
        metadataIsText = isText
        body = lines[(close + 1)...].joined(separator: "\n")
        lineCount = source.hasSuffix("\n") ? lines.count - 1 : lines.count
    }

    /// Everything wrong with it. `folder` is the name of the folder it is in.
    public func problems(folder: String?) -> [Problem] {
        var found: [Problem] = []
        if name.isEmpty {
            found.append(.noName)
        } else {
            if name.count > Self.nameLengths.upperBound { found.append(.nameTooLong) }
            if !Self.hasNameShape(name) { found.append(.nameBadCharacters) }
            if let folder, folder != name { found.append(.nameNotFolder) }
        }
        if description.isEmpty { found.append(.noDescription) } else if description.count > Self.descriptionLimit { found.append(.descriptionTooLong) }
        if !metadataIsText { found.append(.metadataNotText) }
        if lineCount > Self.adviseLines { found.append(.longFile) }
        return found
    }

    /// True when nothing blocks it from being used.
    public func isValid(folder: String?) -> Bool { !problems(folder: folder).contains { $0.isBlocking } }

    /// Lowercase letters and digits, single hyphens, none at either end.
    public static func isSkillName(_ text: String) -> Bool {
        nameLengths.contains(text.count) && hasNameShape(text)
    }

    /// The letters and hyphens of a name, whatever its length.
    private static func hasNameShape(_ text: String) -> Bool {
        guard !text.hasPrefix("-"), !text.hasSuffix("-"), !text.contains("--") else { return false }
        return text.allSatisfy { $0 == "-" || ($0.isLetter && $0.isLowercase) || $0.isNumber }
    }

    // MARK: - Where it goes in a note

    /// Tags it comes with, as the notes spell them: lowercase, no `#`.
    public var contextTags: [String] {
        Self.unique(Self.words(metadata[Self.tagsKey] ?? "", splitOnSpace: true).map { Self.cleanTag($0) }.filter { !$0.isEmpty })
    }

    /// Folders it comes with: no slash at either end. Names with a space in
    /// them need commas between the folders.
    public var contextFolders: [String] {
        let value = metadata[Self.foldersKey] ?? ""
        return Self.unique(Self.words(value, splitOnSpace: !value.contains(",")).map(Self.cleanFolder).filter { !$0.isEmpty })
    }

    public var rule: SkillRule { SkillRule(name: name, tags: contextTags, folders: contextFolders) }

    public static func cleanTag(_ text: String) -> String {
        var tag = text.trimmingCharacters(in: .whitespaces)
        while tag.hasPrefix("#") { tag.removeFirst() }
        return tag.lowercased()
    }

    public static func cleanFolder(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func words(_ text: String, splitOnSpace: Bool) -> [String] {
        var separators = CharacterSet(charactersIn: ",\n")
        if splitOnSpace { separators.formUnion(.whitespaces) }
        return text.components(separatedBy: separators).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }

    // MARK: - For a writer

    /// Roughly four characters to a token. A guess, kept the same everywhere.
    public static func tokens(in text: String) -> Int { (text.utf8.count + 3) / 4 }

    /// The skill's text for the writer, at most `maxTokens`. Passwords and keys
    /// are blacked out in the whole text first and only then is it cut, and
    /// only between lines: half a mark or half a key never goes out.
    public func textForWriter(maxTokens: Int = 600) -> String {
        let covered = BlackOut.cover(body).text
        var kept: [Substring] = []
        var used = 0
        for line in covered.split(separator: "\n", omittingEmptySubsequences: false) {
            used += Self.tokens(in: String(line)) + 1
            if used > maxTokens { break }
            kept.append(line)
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Reading the front matter

    private struct Entry { var key: String; var rest: String; var more: [String] }

    /// Top-level `key: value` lines, each with the indented lines under it.
    private static func entries(_ lines: [String]) -> [Entry] {
        var found: [Entry] = []
        for line in lines {
            let indented = line.first.map { $0 == " " || $0 == "\t" } ?? false
            if !indented, !line.hasPrefix("#"), !line.hasPrefix("-"), let colon = line.firstIndex(of: ":") {
                found.append(Entry(
                    key: String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                    rest: String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces), more: []))
            } else if !found.isEmpty {
                found[found.count - 1].more.append(line)
            }
        }
        return found
    }

    /// One value: a quoted text, a block (`>` or `|`), or plain text that may
    /// go on over several lines.
    private static func scalar(_ rest: String, _ more: [String]) -> String {
        if let first = rest.first, first == ">" || first == "|" {
            let indent = more.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { $0.prefix { $0 == " " || $0 == "\t" }.count } ?? 0
            let lines = more.map { $0.count >= indent ? String($0.dropFirst(indent)) : "" }
            if first == "|" { return lines.joined(separator: "\n") }
            var out = "", paragraph: [String] = []
            for line in lines {
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    if !paragraph.isEmpty { out += (out.isEmpty ? "" : "\n") + paragraph.joined(separator: " "); paragraph = [] }
                } else { paragraph.append(line.trimmingCharacters(in: .whitespaces)) }
            }
            if !paragraph.isEmpty { out += (out.isEmpty ? "" : "\n") + paragraph.joined(separator: " ") }
            return out
        }
        let joined = ([rest] + more.map { $0.trimmingCharacters(in: .whitespaces) }).filter { !$0.isEmpty }.joined(separator: " ")
        return unquote(joined)
    }

    private static func unquote(_ text: String) -> String {
        guard let quote = text.first, quote == "\"" || quote == "'" else { return stripComment(text) }
        var out = "", index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let character = text[index]
            if quote == "\"", character == "\\", text.index(after: index) < text.endIndex {
                index = text.index(after: index)
                switch text[index] {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(text[index])
                }
            } else if character == quote {
                let next = text.index(after: index)
                if quote == "'", next < text.endIndex, text[next] == "'" { out.append("'"); index = next } else { return out }
            } else {
                out.append(character)
            }
            index = text.index(after: index)
        }
        return out
    }

    private static func stripComment(_ text: String) -> String {
        guard let hash = text.range(of: " #") else { return text }
        return String(text[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
    }

    /// The map under `metadata:`, and whether every value in it was text.
    private static func metadata(_ rest: String, _ more: [String]) -> (map: [String: String], isText: Bool) {
        if !rest.isEmpty { return ([:], rest == "{}") }
        let lines = more.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        guard let first = lines.first else { return ([:], true) }
        let indent = first.prefix { $0 == " " || $0 == "\t" }.count
        var map: [String: String] = [:], isText = true
        var pending: (key: String, rest: String, more: [String])?
        func finish() {
            guard let item = pending else { return }
            let value = scalar(item.rest, item.more)
            if item.rest.isEmpty && !item.more.isEmpty || item.rest.hasPrefix("[") || item.rest.hasPrefix("{") { isText = false }
            if map[item.key] == nil { map[item.key] = value }
            pending = nil
        }
        for line in lines {
            let depth = line.prefix { $0 == " " || $0 == "\t" }.count
            if depth <= indent, let colon = line.firstIndex(of: ":") {
                finish()
                pending = (String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                           String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces), [])
            } else if pending != nil {
                pending?.more.append(line)
            } else {
                isText = false
            }
        }
        finish()
        return (map, isText)
    }
}
