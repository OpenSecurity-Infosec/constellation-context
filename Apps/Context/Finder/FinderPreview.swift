import ContextDomain
import ContextIndex
import ContextVault
import Foundation

/// The right half of the finder, already cut into pieces the main thread can
/// draw one at a time.
struct FinderPreview: Equatable, Sendable {
    struct Piece: Equatable, Sendable {
        var text: String
        var found: [NSRange]
    }

    /// Where in a file the words were found: "Page 3".
    struct Place: Equatable, Sendable {
        /// A `Passage.id`
        let id: String
        let name: String
    }

    enum Body: Equatable, Sendable {
        /// A note's Markdown, to be styled as in the editor.
        case note([Piece])
        case plain([Piece])
        /// A few passages of a page that Context doesn't draw itself.
        case passage(Piece)
        /// Name, kind and size are all there is to say.
        case facts(String)
    }

    var path: String
    var title: String
    /// "Page 3 · Yesterday"
    var detail: String
    var body: Body
    var place: Place?

    static let mostText = 200 * 1024
    private static let largestFile = 100 * 1_048_576

    /// Never on the main thread. Reads the file again: the index may be behind.
    nonisolated static func load(_ item: FinderItem, vaultRoot: URL, registry: DocumentRegistry, terms: [String]) async -> FinderPreview {
        let facts = await QuickLookPane.summary(name: (item.path as NSString).lastPathComponent, kind: item.kind, size: Int(item.size))
        var preview = FinderPreview(path: item.path, title: item.name, detail: item.spokenDay, body: .facts(facts))
        guard item.kind != .image, item.kind != .other, item.size <= largestFile,
              let opened = try? await registry.open(vaultRoot.appendingPathComponent(item.path)),
              !opened.isNameOnly, !opened.passagesForPerson.isEmpty, !Task.isCancelled
        else { return preview }
        let words = FoundWords(terms)
        let kind = opened.file.kind

        if kind == .pdf || kind == .word {
            let (around, hit) = passages(opened.passagesForPerson, words)
            preview.body = .passage(around)
            if let hit {
                preview.place = Place(id: hit.id, name: hit.place)
                preview.detail = [hit.place, item.spokenDay].filter { !$0.isEmpty }.joined(separator: "  ·  ")
            }
            return preview
        }
        var text = opened.passagesForPerson.map(\.text).joined()
        guard kind == .note else {
            preview.body = .plain(pieces(of: window(text, words), words))
            return preview
        }
        let document = MarkdownDocument(parsing: text)
        let people = ["person", "people"].flatMap { document.list(for: $0) }
        if !people.isEmpty { preview.detail += "  ·  " + people.joined(separator: ", ") }
        // The first line is above the detail already.
        text = String(document.body.drop(while: \.isWhitespace))
        let line = text.prefix { !$0.isNewline }
        if line.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces) == item.name {
            text = String(text.dropFirst(line.count).drop(while: \.isNewline))
        }
        preview.body = .note(pieces(of: window(text, words), words))
        return preview
    }

    /// The passage with the most of the words, and its neighbours.
    static func passages(_ all: [Passage], _ words: FoundWords) -> (around: Piece, hit: Passage?) {
        var best = (index: 0, count: 0)
        for (index, passage) in all.enumerated() {
            let count = words.ranges(in: passage.text).count
            if count > best.count { best = (index, count) }
        }
        var room = 4_000
        var around = ""
        for passage in all[max(0, best.index - 1)..<min(all.count, best.index + 5)] where room > 0 {
            let text = (passage.id == all[best.index].id
                ? window(passage.text, words, most: 4_000) : String(passage.text.prefix(room))).trimmingCharacters(in: .newlines)
            room -= text.utf8.count
            around += text + "\n"
        }
        return (Piece(text: around, found: words.ranges(in: around)), best.count > 0 ? all[best.index] : nil)
    }

    /// At most `most` bytes: from the top, or from a little before the first
    /// found word if that is further down.
    static func window(_ text: String, _ words: FoundWords, most: Int = mostText) -> String {
        guard text.utf8.count > most else { return text }
        var start = text.startIndex
        if let first = words.ranges(in: text, most: 1).first.flatMap({ Range($0, in: text) })?.lowerBound,
           text.utf8.distance(from: start, to: first) > most / 2 {
            let before = text.index(first, offsetBy: -200, limitedBy: start) ?? start
            start = text[before..<first].firstIndex(where: \.isNewline).map(text.index(after:)) ?? before
        }
        guard var end = text.utf8.index(start, offsetBy: most, limitedBy: text.endIndex) else { return String(text[start...]) }
        while end.samePosition(in: text) == nil { end = text.utf8.index(before: end) }
        return String(text[start..<end])
    }

    /// Cut at blank lines outside code, so each piece can be styled alone.
    static func pieces(of text: String, _ words: FoundWords) -> [Piece] {
        var pieces: [Piece] = []
        var piece = ""
        var fence: Character?
        func cut() {
            guard !piece.isEmpty else { return }
            pieces.append(Piece(text: piece, found: words.ranges(in: piece)))
            piece = ""
        }
        var rest = text[...]
        while !rest.isEmpty {
            let line = rest[..<(rest.firstIndex(where: \.isNewline).map(rest.index(after:)) ?? rest.endIndex)]
            rest = rest[line.endIndex...]
            let content = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if content.hasPrefix("```") || content.hasPrefix("~~~") {
                if fence == nil { fence = content.first } else if fence == content.first { fence = nil }
            }
            // One endless line is cut anywhere.
            var part = line[...]
            while part.utf8.count > 8_000 {
                piece += part.prefix(2_000)
                part = part.dropFirst(2_000)
                cut()
            }
            piece += part
            let size = piece.utf8.count
            if size > 8_000 || (size > 2_000 && content.isEmpty && fence == nil) { cut() }
        }
        cut()
        return pieces
    }
}
