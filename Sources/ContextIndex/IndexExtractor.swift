import ContextDomain
import ContextVault
import Foundation

/// From byte `at` (UTF-8) of a file's stored text on, it is `name`: "Page 3".
struct TextPlace: Equatable, Sendable {
    var at: Int
    var name: String
}

/// Everything the index keeps about one file.
struct IndexRecord: Sendable {
    var path: String
    var kind: String
    var title: String
    var body = ""
    var stamp: FileStamp
    /// False when reading failed, which may pass: a drive that was busy, a
    /// file still arriving. Then the file must be read again although it
    /// has not changed.
    var wasRead = true
    /// SHA-256 of the bytes. Empty when the file could not be read.
    var hash = ""
    /// Never shown to an AI: private, or not readable enough to be sure.
    var isHiddenFromAI = false
    /// Holds the person's marks for another file (ADR-0003). Not a hit itself.
    var isCompanion = false
    /// A companion's `source_hash`. Empty if it is damaged.
    var companionOf = ""
    var props: [(key: String, text: String)] = []
    var links: [String] = []
    /// Where in the stored text a page or a table begins, in order.
    var places: [TextPlace] = []
    /// What the file is for the person's AIs, if anything.
    var aiKind: AIFileKind?

    /// The first three lines, without the front matter and the title: only
    /// the words, folded, with a space on both sides of each. What a skill is
    /// for is in its front matter, so of a skill it is the first eight.
    var lead: String {
        let isSkill = aiKind == .skill
        let text = isSkill ? body[...] : body[TextMatcher.afterTitle(in: body, title)...]
        let lines = text.prefix(2_000).split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        return " " + TextMatcher.folded(lines.prefix(isSkill ? 8 : 3).joined(separator: "\n")) + " "
    }

    /// The file's name without its extension.
    static func plainName(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Does this file still answer `query`? For a file that changed after it
    /// was indexed, or of which an AI may only see a part.
    func answers(_ matcher: TextMatcher, _ filters: [IndexQuery.Filter], aiKinds: Set<AIFileKind>? = nil) -> Bool {
        if let aiKinds {
            guard let aiKind, aiKinds.contains(aiKind) else { return false }
        }
        guard matcher.allMatch(names: [title, Self.plainName(path)], text: body) else { return false }
        return filters.allSatisfy { filter in
            let value = IndexExtractor.filterValue(filter)
            if filter.key == "type" { return kind == value }
            return props.contains { $0.key == filter.key && IndexQuery.fold($0.text) == value }
        }
    }
}

/// Reads one file into a record. Holds no more than `largestFile` at once.
struct IndexExtractor: Sendable {
    /// Goes up when the same bytes would now give another record. Every file
    /// is then read again.
    static let version = 4

    /// Larger files are listed by name only, and never shown to an AI.
    static let largestFile = 100 * 1_048_576
    static let largestText = 5 * 1_048_576
    /// Text kept per file. The rest of a very long document is not searched.
    static let mostText = 5 * 1_048_576

    enum Result: Sendable {
        case record(IndexRecord)
        /// Not there any more, or not an ordinary file.
        case gone
        /// Written to while it was read. Try again.
        case changed
    }

    let registry: DocumentRegistry
    /// For the index only `#private` counts, because the person's list can
    /// change at any time and no file changes with it. Whoever reads for an AI
    /// gives the list as it is now.
    var hidden = HiddenFromAIs.onlyPrivate

    func read(_ path: String, at url: URL) async throws -> Result {
        guard let stamp = FileStamp.of(url) else { return .gone }
        var record = IndexRecord(path: path, kind: Self.kind(of: .unknown, at: url).rawValue, title: IndexRecord.plainName(path), stamp: stamp)
        // The path alone already says skill and rules, even for a file that
        // turns out not to be readable. The rest needs its front matter.
        record.aiKind = Self.aiKind(path: path, document: nil)
        if record.aiKind == .skill, let folder = Self.skillFolder(path) { record.title = folder }
        do {
            let format = try DocumentRecognizer.recognize(url).format
            record.kind = Self.kind(of: format, at: url).rawValue
            guard stamp.size <= Self.largestFile, stamp.size <= Self.largestText || !Self.isText(format) else {
                record.isHiddenFromAI = true
                return .record(record)
            }
            let opened = try await registry.open(url)
            record.hash = opened.file.hash
            if !opened.isNameOnly {
                record.body = Self.joined(opened.passagesForPerson)
                if format == .pdf || format == .sqlite { record.places = Self.places(of: opened.passagesForPerson) }
            }
            try describe(&record, opened)
        } catch let error as CancellationError {
            throw error
        } catch DocumentError.changedWhileReading {
            return .changed
        } catch DocumentError.notFound, DocumentError.symlink, DocumentError.folder, DocumentError.notAFile {
            return .gone
        } catch {
            switch error {
            // These bytes give the same answer every time.
            case DocumentError.notText, DocumentError.tooLarge, DocumentError.invalidPassages: break
            default: record.wasRead = false
            }
            record.body = ""
            record.places = []
            record.hash = ""
            record.isHiddenFromAI = true
        }
        return FileStamp.of(url) == stamp ? .record(record) : .changed
    }

    // MARK: - What it says

    private func describe(_ record: inout IndexRecord, _ opened: OpenedDocument) throws {
        let format = opened.file.format
        var text = record.body
        if Self.isText(format) {
            let data = try opened.file.data(limit: Self.largestText)
            record.isHiddenFromAI = hidden.hides(data: data)
            // No reader for it yet, but its front matter counts.
            if opened.isNameOnly { text = String(data: data, encoding: .utf8) ?? "" }
        } else {
            // Bytes nobody can read could say `private: true`.
            record.isHiddenFromAI = format == .unknown || hidden.hides(text: text)
        }
        guard format == .markdown || format == .excalidrawMarkdown else { return }

        let document = MarkdownDocument(parsing: text)
        record.aiKind = Self.aiKind(path: record.path, document: document)
        if format == .markdown {
            let title = document.title
            if !title.isEmpty { record.title = String(title.prefix(300)) }
            record.isCompanion = Companion.isCompanion(text)
            if record.isCompanion { record.companionOf = document.value(for: "source_hash") ?? "" }
        }
        // A skill goes by its folder's name, after the heading title above.
        // That is also the name the front matter must give for the skill to
        // be well-formed, so a missing or mismatched name still shows it.
        if format == .markdown, record.aiKind == .skill, let folder = Self.skillFolder(record.path) {
            record.title = folder
        }
        record.props = Self.properties(of: document)
        record.links = Self.links(in: document.body)
    }

    /// As one text, like `OpenedDocument.textForAI`, up to the limit.
    private static func joined(_ passages: [Passage]) -> String {
        var text = ""
        for passage in passages {
            if !text.isEmpty, text.utf8.last != UInt8(ascii: "\n") { text += "\n" }
            guard text.utf8.count + passage.text.utf8.count <= mostText else { break }
            text += passage.text
        }
        return text
    }

    /// Where each page or table begins in `joined`, as it is stored.
    private static func places(of passages: [Passage]) -> [TextPlace] {
        var places: [TextPlace] = []
        var stored = 0, size = 0, last: UInt8?
        for passage in passages {
            let gap = last == nil || last == UInt8(ascii: "\n") ? 0 : 1
            guard size + gap + passage.text.utf8.count <= mostText else { break }
            size += gap + passage.text.utf8.count
            stored += gap
            if places.last?.name != passage.place { places.append(TextPlace(at: stored, name: passage.place)) }
            stored += TextMatcher.composed(passage.text).utf8.count
            last = passage.text.utf8.last ?? (gap == 1 ? UInt8(ascii: "\n") : last)
        }
        return places
    }

    static func isText(_ format: DocumentFormat) -> Bool {
        switch format {
        case .markdown, .plainText, .sourceCode, .csv, .tsv, .excalidraw, .excalidrawMarkdown: true
        case .png, .jpeg, .gif, .webp, .heic, .tiff, .pdf, .docx, .sqlite, .unknown: false
        }
    }

    /// From the bytes. The name decides only when they mean nothing, so a
    /// note in an old encoding is still found with `type:note`.
    private static func kind(of format: DocumentFormat, at url: URL) -> DocumentKind {
        guard format == .unknown else { return format.kind }
        return switch url.pathExtension.lowercased() {
        case "md", "markdown": .note
        case "txt": .text
        default: .other
        }
    }

    // MARK: - What it is for the person's AIs

    /// The `<name>` in `Skills/<name>/SKILL.md`, spelled exactly so, or nil.
    static func skillFolder(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "Skills", !parts[1].isEmpty, parts[2] == "SKILL.md" else { return nil }
        return String(parts[1])
    }

    /// Decided from the path and front matter alone. First match wins, in
    /// the order skill, prompt, voice, pack, rules. With no document only
    /// the path-based kinds can be decided.
    static func aiKind(path: String, document: MarkdownDocument?) -> AIFileKind? {
        if skillFolder(path) != nil { return .skill }
        if let document, let type = frontMatterValue(document, "type") {
            switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "prompt": return .prompt
            case "voice": return .voice
            case "pack": return .pack
            default: break
            }
        }
        let name = (path as NSString).lastPathComponent
        if name == "AGENTS.md" || name == "CLAUDE.md" { return .rules }
        return nil
    }

    /// The same for a file of which an AI may only see `kept`. The kind is a
    /// word of the front matter, so it goes when that is left out. A note's
    /// front matter is in its first passage.
    static func aiKind(path: String, of passages: [Passage], kept: [Passage]) -> AIFileKind? {
        guard let first = passages.first, kept.first?.id == first.id else { return aiKind(path: path, document: nil) }
        return aiKind(path: path, document: MarkdownDocument(parsing: first.text))
    }

    /// A top-level front matter value, finding its key whatever its case.
    static func frontMatterValue(_ document: MarkdownDocument, _ key: String) -> String? {
        guard let actual = document.keys.first(where: { $0.lowercased() == key }) else { return nil }
        return document.value(for: actual)
    }

    // MARK: - Properties and links

    static func filterValue(_ filter: IndexQuery.Filter) -> String {
        let value = IndexQuery.fold(filter.value)
        return filter.key == "tag" && value.hasPrefix("#") ? String(value.dropFirst()) : value
    }

    /// Front matter, one entry per value, keys lowercased. Tags from the front
    /// matter and the text are all under `tag`.
    private static func properties(of document: MarkdownDocument) -> [(key: String, text: String)] {
        var props: [(key: String, text: String)] = []
        var tags: [String] = []
        for key in document.keys {
            let name = key.lowercased()
            if name == "tags" || name == "tag" {
                tags += document.list(for: key).flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            } else {
                props += document.list(for: key).map { (name, $0) }
            }
        }
        // `MarkdownDocument.tags` compiles its pattern again for every note.
        tags += captures(of: tagPattern, in: document.body)
        var seen = Set<String>()
        for tag in tags.map({ $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }) where !tag.isEmpty && seen.insert(tag).inserted {
            props.append(("tag", tag))
        }
        return props
    }

    /// Targets of `[[links]]` and `![[embeds]]`, without alias or heading.
    static func links(in body: String) -> [String] {
        var seen = Set<String>()
        return captures(of: linkPattern, in: body).compactMap { link in
            let target = link.prefix { $0 != "|" && $0 != "#" }.trimmingCharacters(in: .whitespaces)
            return !target.isEmpty && seen.insert(target).inserted ? target : nil
        }
    }

    private static let linkPattern = try? NSRegularExpression(pattern: #"!?\[\[([^\]]+)\]\]"#)
    private static let tagPattern = try? NSRegularExpression(pattern: #"(?:^|\s)#([A-Za-z][\w/-]*)"#)

    private static func captures(of pattern: NSRegularExpression?, in text: String) -> [String] {
        let whole = text as NSString
        return pattern?.matches(in: text, range: NSRange(location: 0, length: whole.length))
            .map { whole.substring(with: $0.range(at: 1)) } ?? []
    }
}
