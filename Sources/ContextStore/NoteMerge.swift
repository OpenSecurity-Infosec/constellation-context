import ContextVault
import Foundation

/// Two versions of a note that grew from the same one, joined. Used wherever
/// a person's typing meets what another program wrote.
///
/// - Front matter is joined key by key, apart from the text. A key changed in
///   the file keeps the file's value, and the file's other lines and their
///   order stay as they are.
/// - If either version is private, so is the result.
/// - Line endings are the file's.
public struct NoteMerge: Equatable, Sendable {
    public var text: String
    /// Lines the file gained that are not in `text`, because the person
    /// changed the same words. Empty when no words get lost.
    public var lost: [String]

    /// `body` joins the texts below the front matter, which have LF only, and
    /// says whether they clashed. The person's words must win there.
    public static func join(
        base: String, mine: String, theirs: String,
        body: (_ base: String, _ mine: String, _ theirs: String) -> (text: String, clash: Bool)
    ) -> NoteMerge {
        let mark = "\u{FEFF}"
        func plain(_ text: String) -> String {
            LineEndings.plain(text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text)
        }
        let b = MarkdownDocument(parsing: plain(base)), m = MarkdownDocument(parsing: plain(mine)), t = MarkdownDocument(parsing: plain(theirs))
        let words = body(b.body, m.body, t.body)
        var header = joinHeaders(base: b.header, mine: m.header, theirs: t.header) ?? ""
        if !header.isEmpty, !header.hasSuffix("\n"), !words.text.isEmpty { header += "\n" }
        var text = header + words.text
        if !NotePrivacy.isPrivate(text: text), NotePrivacy.isPrivate(text: m.text) || NotePrivacy.isPrivate(text: t.text) {
            text = NotePrivacy.marking(text)
        }
        let lost = words.clash ? lines(t.body, notIn: words.text, base: b.body) : []
        text = LineEndings.restored(text, like: theirs, or: mine)
        return NoteMerge(text: theirs.unicodeScalars.first == "\u{FEFF}" ? mark + text : text, lost: lost)
    }

    /// `other` as it may be kept beside a note that says `mine`: a version from
    /// before the note was marked private is as private.
    public static func copy(of other: String, beside mine: String) -> String {
        NotePrivacy.isPrivate(text: mine) && !NotePrivacy.isPrivate(text: other) ? NotePrivacy.marking(other) : other
    }

    /// Whether a copy made before has all of `lost` already.
    public static func holds(_ copy: String, _ lost: [String]) -> Bool {
        Set(lost).isSubset(of: split(LineEndings.plain(copy)))
    }

    /// Lines of `text` with words that were written into it: not a line of the
    /// result, and not a line of the base with words taken out.
    private static func lines(_ text: String, notIn result: String, base: String) -> [String] {
        let old = split(base), known = Set(old + split(result))
        let oldWords = old.map(words)
        return split(text).filter { line in
            guard !known.contains(line) else { return false }
            let words = words(line)
            return !words.isEmpty && !oldWords.contains { isPart(words, of: $0) }
        }
    }

    private static func split(_ text: String) -> [String] {
        text.utf8.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func words(_ line: String) -> [Substring] { line.split(whereSeparator: \.isWhitespace) }

    private static func isPart(_ words: [Substring], of line: [Substring]) -> Bool {
        var rest = line[...]
        return words.allSatisfy { word in
            guard let at = rest.firstIndex(of: word) else { return false }
            rest = rest[(at + 1)...]
            return true
        }
    }

    // MARK: - Front matter

    /// The lines between the fences, in runs: a key with the lines that belong
    /// to it, or lines that belong to none.
    private struct Header {
        var opening = "---\n", closing = "---\n"
        var parts: [(key: String?, text: String)] = []

        init?(_ header: String?) {
            guard let header else { return nil }
            var lines = header.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) + "\n" }
            if lines.last == "\n" { lines.removeLast() } else if let last = lines.popLast() { lines.append(String(last.dropLast())) }
            guard lines.count >= 2 else { return nil }
            opening = lines.removeFirst()
            closing = lines.removeLast()
            for line in lines {
                let isNested = line.first?.isWhitespace == true || line.hasPrefix("-")
                if !isNested, !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") {
                    parts.append((line[..<colon].trimmingCharacters(in: .whitespaces), line))
                } else if isNested, line != "\n", let last = parts.indices.last, parts[last].key != nil {
                    parts[last].text += line
                } else {
                    parts.append((nil, line))
                }
            }
        }

        func value(_ key: String) -> String? { parts.first { $0.key == key }?.text }
        var text: String { opening + parts.map(\.text).joined() + closing }
    }

    private static func joinHeaders(base: String?, mine: String?, theirs: String?) -> String? {
        if mine == base || mine == theirs { return theirs }
        if theirs == base { return mine }
        let old = Header(base), my = Header(mine)
        guard var out = Header(theirs) ?? my else { return theirs }
        if theirs == nil { out.parts = [] }
        let other = Header(theirs)
        /// Changed by the person and not in the file.
        func isMine(_ key: String) -> Bool {
            my?.value(key) != old?.value(key) && other?.value(key) == old?.value(key)
        }
        for part in old?.parts ?? [] {
            if let key = part.key, my?.value(key) == nil, isMine(key) { out.parts.removeAll { $0.key == key } }
        }
        var previous: String?
        for part in my?.parts ?? [] {
            guard let key = part.key else { continue }
            defer { previous = key }
            guard isMine(key), let text = my?.value(key) else { continue }
            if let at = out.parts.firstIndex(where: { $0.key == key }) {
                out.parts[at].text = text
            } else {
                // Behind the key it follows in the person's version.
                let at = previous.flatMap { name in out.parts.lastIndex { $0.key == name } }.map { $0 + 1 } ?? out.parts.count
                out.parts.insert((key, text), at: at)
            }
        }
        return out.parts.isEmpty ? nil : out.text
    }
}
