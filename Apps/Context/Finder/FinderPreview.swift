import ContextDomain
import ContextIndex
import ContextVault
import Darwin
import Foundation
import PDFKit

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
        /// A skill, prompt, voice, pack or rules file: what it is for and
        /// what it comes with.
        case kind(FinderKindFacts)
        /// Name, kind and size are all there is to say.
        case facts(String)
    }

    /// "Stage", "Contract signed"
    struct Property: Equatable, Sendable {
        let name: String
        let value: String
    }

    var path: String
    var title: String
    /// "Page 3 · Yesterday"
    var detail: String
    var body: Body
    var place: Place?
    /// The linked vault it is in.
    var source: String?
    /// What a note of a linked vault says of itself, in a table above its text.
    var properties: [Property] = []

    var id: FinderItem.ID { .init(source: source, path: path) }

    static let mostText = 200 * 1024
    /// A page file has to be read whole to find the page.
    private static let largestPages = 20 * 1_048_576

    /// Never on the main thread. Reads the file again: the index may be behind.
    nonisolated static func load(_ item: FinderItem, vaultRoot: URL, registry: DocumentRegistry, terms: [String]) async -> FinderPreview {
        let facts = await QuickLookPane.summary(name: (item.path as NSString).lastPathComponent, kind: item.kind, size: Int(item.size))
        // "Yesterday": the day of the file, not its time.
        let day = DayNames(calendar: .current, now: Date()).word(of: item.modified)
        var preview = FinderPreview(path: item.path, title: item.name, detail: day, body: .facts(facts))
        let url = vaultRoot.appendingPathComponent(item.path)
        let words = FoundWords(terms)
        guard let format = try? DocumentRecognizer.recognize(url).format else { return preview }
        switch format {
        case .pdf, .docx:
            guard item.size <= largestPages, !Task.isCancelled, let opened = try? await registry.open(url),
                  !opened.isNameOnly, !opened.passagesForPerson.isEmpty,
                  let (around, hit) = try? passages(opened.passagesForPerson, words)
            else { return preview }
            preview.body = .passage(around)
            if let hit {
                preview.place = Place(id: hit.id, name: hit.place)
                // Only a real page count: pages without text have no passages.
                let pages = format == .pdf ? PDFDocument(url: url)?.pageCount : nil
                let place = pages.map { $0 > 1 && hit.place.hasPrefix("Page ") ? "\(hit.place) of \($0)" : hit.place } ?? hit.place
                preview.detail = [place, day].filter { !$0.isEmpty }.joined(separator: "  ·  ")
            }
        case .plainText, .sourceCode, .csv, .tsv:
            guard let text = try? start(of: url), let pieces = try? pieces(of: text, words) else { return preview }
            preview.body = .plain(pieces)
        case .markdown:
            guard let text = try? start(of: url) else { return preview }
            let document = MarkdownDocument(parsing: text)
            let people = ["person", "people"].flatMap { document.list(for: $0) }
            if !people.isEmpty { preview.detail += "  ·  " + people.joined(separator: ", ") }
            if item.aiKind != nil {
                var facts = FinderKindFacts(of: document, isSkill: item.aiKind == .skill, path: item.path, text: text)
                if item.aiKind == .skill, let skill = SkillFeature.folder(of: item.path), let shelf = await SkillShelves.shelf(for: vaultRoot) {
                    facts.add(await shelf.standing(skill))
                    // The whole file is what an AI is given.
                    if item.size <= mostText { facts.tokens = SkillFile.tokens(in: text) }
                }
                preview.body = .kind(facts)
                return preview
            }
            guard let body = try? note(document, named: item.name, words) else { return preview }
            preview.body = body
        default: break
        }
        return preview
    }

    /// Of a linked vault, read where it is.
    nonisolated static func load(_ item: FinderItem, from vault: (any VaultConnector)?, _ source: FinderItem.Source, registry: DocumentRegistry, terms: [String]) async -> FinderPreview {
        let time = source.askedAt.formatted(date: .omitted, time: .shortened).replacingOccurrences(of: "\u{202F}", with: " ")
        let place = "\(source.name), asked at \(time)"
        var preview = FinderPreview(path: item.path, title: item.name, detail: place, body: .facts(""), source: source.id)
        guard let vault else {
            preview.body = .facts("This vault isn’t linked anymore.")
            return preview
        }
        if let folder = vault.folder, let file = vault.file(of: VaultNoteRef(vaultID: source.id, noteID: item.path)) {
            let read = await load(item, vaultRoot: folder, registry: registry, terms: terms)
            guard (try? file.checkResourceIsReachable()) == true else {
                preview.body = .facts("This note was moved, renamed or deleted.")
                return preview
            }
            (preview.body, preview.detail) = (read.body, place + "  ·  " + changed(read.detail))
            if let text = try? start(of: file) { preview.properties = properties(of: MarkdownDocument(parsing: text)) }
            return preview
        }
        do {
            let found = try await vault.read(VaultNoteRef(vaultID: source.id, noteID: item.path))
            preview.body = try note(MarkdownDocument(parsing: String(found.document.text.prefix(mostText))), named: item.name, FoundWords(terms))
            preview.properties = properties(of: found.document)
            if !item.spokenDay.isEmpty { preview.detail += "  ·  " + changed(DayNames(calendar: .current, now: Date()).word(of: item.modified)) }
        } catch {
            preview.body = .facts((error as? VaultError)?.message ?? "This note couldn’t be read.")
        }
        return preview
    }

    /// The day is the note's, not that of the asking beside it.
    private static func changed(_ day: String) -> String {
        "changed " + (day.hasPrefix("Today") || day.hasPrefix("Yesterday") ? day.prefix(1).lowercased() + day.dropFirst() : day)
    }

    /// The first few of its front matter that say something to a person: not
    /// its name again, not what is for a program, and no numbers of objects.
    static func properties(of document: MarkdownDocument, most: Int = 8) -> [Property] {
        let left: Set = ["title", "name", "alias", "aliases", "id", "type", "tag", "tags", "person", "people", "private", "publish",
                         "cssclass", "cssclasses", "position", "links", "backlinks", "creator", "created_by", "icon", "cover", "banner"]
        func isNumber(_ value: String) -> Bool { value.utf8.count >= 32 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) || $0 == 45 } }
        return Array(document.keys.lazy.filter { !left.contains($0.lowercased()) }.compactMap { key -> Property? in
            let values = document.list(for: key).filter { !$0.isEmpty && !isNumber($0) }
            guard !values.isEmpty else { return nil }
            let name = key.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            return Property(name: name.prefix(1).uppercased() + name.dropFirst(), value: String(values.joined(separator: ", ").split(whereSeparator: \.isNewline).joined(separator: " ").prefix(300)))
        }.prefix(most))
    }

    /// Without its name, which is above the detail already.
    private static func note(_ document: MarkdownDocument, named name: String, _ words: FoundWords) throws -> Body {
        var text = String(document.body.drop(while: \.isWhitespace))
        let line = text.prefix { !$0.isNewline }
        if line.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces) == name {
            text = String(text.dropFirst(line.count).drop(while: \.isNewline))
        }
        return .note(try pieces(of: text, words))
    }

    /// The first `most` bytes as text, and not a byte more is read.
    static func start(of url: URL, most: Int = mostText) throws -> String {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw DocumentError.unreadable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var data = Data()
        while data.count < most {
            try Task.checkCancellation()
            guard let next = try file.read(upToCount: min(32 * 1024, most - data.count)), !next.isEmpty else { break }
            data += next
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data.prefix(data.count & ~1), encoding: .utf16) else { throw DocumentError.notText }
            return text
        }
        let text = String(decoding: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
        // The last letter may have been cut in half.
        return data.count == most ? String(text[..<(text.lastIndex { $0 != "\u{FFFD}" }.map(text.index(after:)) ?? text.startIndex)]) : text
    }

    /// The first passage with the words as one phrase, or else the one with the
    /// most of them, and what is around it on the same page.
    static func passages(_ all: [Passage], _ words: FoundWords) throws -> (around: Piece, hit: Passage?) {
        var best = (index: 0, count: 0)
        let phrase = words.asPhrase
        for (index, passage) in all.enumerated() {
            try Task.checkCancellation()
            let count = words.ranges(in: passage.text).count
            if count > 0, !phrase.ranges(in: passage.text, most: 1).isEmpty {
                best = (index, count)
                break
            }
            if count > best.count { best = (index, count) }
        }
        var room = 4_000
        var around = ""
        let place = all[best.index].place
        for passage in all[max(0, best.index - 1)..<min(all.count, best.index + 5)] where room > 0 && (passage.place == place || !place.hasPrefix("Page ")) {
            let text = (passage.id == all[best.index].id
                ? window(passage.text, words, most: 4_000) : String(passage.text.prefix(room))).trimmingCharacters(in: .newlines)
            room -= text.utf8.count
            around += text + "\n"
        }
        return (Piece(text: around, found: words.ranges(in: around)), best.count > 0 ? all[best.index] : nil)
    }

    /// At most `most` bytes: from the top, or from a little before the first
    /// found word if that is further down.
    static func window(_ text: String, _ words: FoundWords, most: Int) -> String {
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
    static func pieces(of text: String, _ words: FoundWords) throws -> [Piece] {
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
            try Task.checkCancellation()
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
