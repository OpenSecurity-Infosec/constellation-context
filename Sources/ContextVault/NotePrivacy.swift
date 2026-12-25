import Foundation

/// Decides whether a note calls itself private.
///
/// What an AI may see is asked of `HiddenFromAIs`, which adds the person's own
/// tags and folders to this. Ask here only where a `#private` mark itself has
/// to be kept.
///
/// Private means any of:
/// - `#private` or `#private/…` anywhere in the text, code included;
/// - a front matter key `private` whose value is not false, no, off, 0 or empty;
/// - front matter `tags` or `tag` holding `private` or `private/…`.
///
/// Doubt counts as private: a damaged header is read generously, and bytes that
/// cannot be read as text are private. All checks ignore case.
public enum NotePrivacy {
    /// The call for a file on disk. A file that cannot be read is private.
    /// Code that also needs the content should read the bytes once and pass
    /// them to `isPrivate(data:)`, so that it judges what it sends.
    public static func isPrivate(contentsOf url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return true }
        return isPrivate(data: data)
    }

    /// Bytes that are not valid UTF-8 are private. So are bytes holding a NUL:
    /// UTF-16 without a byte order mark passes as UTF-8 and hides its words.
    public static func isPrivate(data: Data) -> Bool {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return true }
        return isPrivate(text: text)
    }

    public static func isPrivate(_ document: MarkdownDocument) -> Bool {
        isPrivate(text: document.text)
    }

    public static func isPrivate(text: String) -> Bool { hides(text, []) }

    /// Private, or with one of these tags. The person's own tags count in the
    /// same places as `#private` (`HiddenFromAIs`); only `private: true` is
    /// `#private`'s alone.
    static func hides(_ text: String, _ tags: [HiddenTag]) -> Bool {
        var text = text
        let found = text.withUTF8 { bytes -> (tag: Bool, words: [HiddenTag]) in
            var words: [HiddenTag] = []
            for tag in CollectionOfOne(HiddenTag.private) + tags {
                let found = tag.scan(bytes)
                if found.tag { return (true, []) }
                if found.word { words.append(tag) }
            }
            return (false, words)
        }
        return found.tag || (!found.words.isEmpty && headerHides(text, found.words))
    }

    // MARK: - The tag, anywhere in the text

    /// `#privateer`, `#private-ish`, `#private_notes`. A dash or underscore
    /// with no word after it is punctuation, as in `_#private_`.
    static func continues(_ bytes: UnsafeBufferPointer<UInt8>, from end: Int) -> Bool {
        guard end < bytes.count else { return false }
        let joined = bytes[end] == UInt8(ascii: "-") || bytes[end] == UInt8(ascii: "_")
        return startsWord(bytes, at: joined ? end + 1 : end)
    }

    /// `page#private`, `/#private`, `https://host/?q=#private`, `[link](#private)`.
    static func isFragment(_ bytes: UnsafeBufferPointer<UInt8>, hash: Int) -> Bool {
        guard hash > 0 else { return false }
        let before = bytes[hash - 1]
        let second = hash > 1 ? bytes[hash - 2] : UInt8(ascii: " ")
        if before == UInt8(ascii: "/") { return second != before } // `//#private` is a comment
        if before == UInt8(ascii: "(") { return second == UInt8(ascii: "]") }
        if endsWord(bytes, at: hash - 1) { return true }
        if before == UInt8(ascii: "_") { return hash > 1 && endsWord(bytes, at: hash - 2) }
        // Any other mark is part of an address only when `://` comes earlier in
        // the same run. The look back is capped so a hostile file stays quick.
        var i = hash - 1
        while i >= 2, hash - i < 2_048, bytes[i] > 0x20, !",*`|<>()[]{}\"'".utf8.contains(bytes[i]) {
            if bytes[i] == UInt8(ascii: "/"), bytes[i - 1] == bytes[i], bytes[i - 2] == UInt8(ascii: ":") { return true }
            i -= 1
        }
        return false
    }

    private static func startsWord(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        isWord(bytes, from: index, to: min(index + 4, bytes.count))
    }

    private static func endsWord(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        var start = index
        while start > 0, bytes[start] & 0xC0 == 0x80 { start -= 1 }
        return isWord(bytes, from: start, to: index + 1)
    }

    private static func isWord(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Bool {
        guard start < end,
              let scalar = String(decoding: bytes[start..<end], as: UTF8.self).unicodeScalars.first else { return false }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    // MARK: - The header

    private static let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}"))
    private static let quotes = "\"'“”‘’*"

    private static func headerHides(_ text: String, _ tags: [HiddenTag]) -> Bool {
        let asksPrivate = tags.contains(.private)
        var rest = Substring(text)
        func nextLine() -> String? {
            guard !rest.isEmpty else { return nil }
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            defer { rest = end < rest.endIndex ? rest[rest.index(after: end)...] : "" }
            return rest[..<end].lowercased()
        }
        func isBlank(_ line: String) -> Bool { line.trimmingCharacters(in: blank).isEmpty }
        // Only a plain `---` closes. A line we are unsure of keeps the header open.
        func closes(_ line: String) -> Bool { line.hasPrefix("---") && isBlank(String(line.dropFirst(3))) }

        var first = nextLine()
        while let line = first, isBlank(line) { first = nextLine() }
        guard let opening = first?.trimmingCharacters(in: blank) else { return false }

        var lines: [String] = []
        var closed = false
        if opening.hasPrefix("---") || opening == "—" || (opening.count > 1 && opening.allSatisfy { "-–—+=*_~".contains($0) }) {
            // Text on the fence line itself counts as the first line.
            let extra = opening.drop { "-–—+=*_~".contains($0) }
            if !extra.isEmpty { lines.append(String(extra)) }
            while !closed, let line = nextLine() {
                if closes(line) { closed = !lines.isEmpty } else if !isBlank(line) { lines.append(line) }
            }
        } else {
            // The opening fence is missing: take the first paragraph if `---`
            // ends it, and otherwise only a plain `private: true`.
            lines = [opening]
            while !closed, let line = nextLine(), !isBlank(line) {
                if closes(line) { closed = true } else { lines.append(line) }
            }
            guard closed else {
                return asksPrivate && lines.contains { ["private:true", "private:yes"].contains($0.filter { !$0.isWhitespace }) }
            }
        }
        return linesHide(lines, closed: closed, tags, asksPrivate)
    }

    private static func linesHide(_ lines: [String], closed: Bool, _ tags: [HiddenTag], _ asksPrivate: Bool) -> Bool {
        let marks = tags.reduce(into: Set<Character>()) { $0.formUnion($1.marks) }
        var inTags = false, inBrackets = false, valueOnNextLine = false
        // `{private: true, tags: [a]}` is read as if each part had its own line.
        let parts = lines.flatMap { $0.contains("{") ? $0.split { "{,".contains($0) }.map(String.init) : [$0] }
        for part in parts {
            let line = part.trimmingCharacters(in: blank)
            if line.isEmpty || line == "#" || line.hasPrefix("# ") { continue }
            let isItem = line.hasPrefix("-")
            let isNested = isItem || part.first?.isWhitespace == true

            if valueOnNextLine, isNested, isOn(line.drop { "- ".contains($0) }) { return true }
            valueOnNextLine = false

            let start = line.drop { $0.isWhitespace || "-?".contains($0) || quotes.contains($0) }
            let name = start.prefix { $0.isLetter || $0.isNumber || "_-/".contains($0) }
            let after = start.dropFirst(name.count).drop { $0.isWhitespace || quotes.contains($0) }
            let isKey = after.first.map { ":=：".contains($0) } ?? false

            if asksPrivate, name == "private" {
                if isKey {
                    if isOn(after.dropFirst()) { return true }
                    valueOnNextLine = true
                } else if (after.isEmpty && !isItem) || ["true", "yes", "on", "1"].contains(after) {
                    return true // the colon is missing
                }
            }
            if name == "tags" || name == "tag" {
                inTags = true
                inBrackets = false
            } else if inTags, !inBrackets {
                // A new key ends the list. With no closing fence, so does a sentence.
                inTags = isItem || (!isKey && (closed || isNested || !line.contains(where: \.isWhitespace)))
            }
            guard inTags else { continue }
            if holds(line, tags, marks) { return true }
            if let bracket = line.last(where: { "[]".contains($0) }) { inBrackets = bracket == "[" }
        }
        return false
    }

    /// Any value but false, no, off, 0 or nothing, after dropping a comment.
    private static func isOn(_ value: Substring) -> Bool {
        var end = value.startIndex, previous: Character = " "
        while end < value.endIndex, !(value[end] == "#" && previous.isWhitespace) {
            previous = value[end]
            end = value.index(after: end)
        }
        let plain = value[..<end].trimmingCharacters(in: blank.union(CharacterSet(charactersIn: "\"'“”‘’,}")))
        return !["", "false", "no", "off", "0"].contains(plain)
    }

    /// `marks` are signs in the person's tags that aren't letters, such as 🔒.
    private static func holds(_ line: String, _ tags: [HiddenTag], _ marks: Set<Character>) -> Bool {
        line.split { !($0.isLetter || $0.isNumber || "_-/".contains($0) || marks.contains($0)) }.contains { word in
            tags.contains { $0.names(word) || $0.names(word.drop { $0 == "-" }) }
        }
    }
}
