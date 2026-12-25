import ContextDomain
import ContextVault
import Foundation

/// Everything the index keeps about one file.
struct IndexRecord: Sendable {
    var path: String
    var kind: String
    var title: String
    var body = ""
    var stamp: FileStamp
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

    /// The file's name without its extension.
    static func plainName(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Does this file still answer `query`? For a file that changed after it
    /// was indexed, or of which an AI may only see a part.
    func answers(_ matcher: TextMatcher, _ filters: [IndexQuery.Filter]) -> Bool {
        guard matcher.allMatch(in: [title, body]) else { return false }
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
    static let version = 1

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

    func read(_ path: String, at url: URL) async throws -> Result {
        guard let stamp = FileStamp.of(url) else { return .gone }
        let format = (try? DocumentRecognizer.recognize(url))?.format ?? .unknown
        var record = IndexRecord(path: path, kind: Self.kind(of: format, at: url).rawValue, title: IndexRecord.plainName(path), stamp: stamp)
        do {
            guard stamp.size <= Self.largestFile, stamp.size <= Self.largestText || !Self.isText(format) else {
                record.isHiddenFromAI = true
                return .record(record)
            }
            let opened = try await registry.open(url)
            record.hash = opened.file.hash
            if !opened.isNameOnly { record.body = Self.joined(opened.passagesForPerson) }
            try describe(&record, opened)
        } catch let error as CancellationError {
            throw error
        } catch DocumentError.changedWhileReading {
            return .changed
        } catch DocumentError.notFound, DocumentError.symlink, DocumentError.folder, DocumentError.notAFile {
            return .gone
        } catch {
            // No permission, not text after all, or a reader that gave up.
            record.body = ""
            record.hash = ""
            record.isHiddenFromAI = true
        }
        return FileStamp.of(url) == stamp ? .record(record) : .changed
    }

    // MARK: - What it says

    private func describe(_ record: inout IndexRecord, _ opened: OpenedDocument) throws {
        let format = opened.file.format
        var text = record.body
        // Bytes that aren't text. `private: true` could be in there.
        guard format != .unknown else {
            record.isHiddenFromAI = true
            return
        }
        // No reader for it yet, but it is text, so it can say `private`.
        if opened.isNameOnly, Self.isText(format) {
            guard let whole = Self.decode(try opened.file.data(limit: Self.largestText)) else {
                record.isHiddenFromAI = true
                return
            }
            text = whole
        }
        record.isHiddenFromAI = NotePrivacy.isPrivate(text: text)
        guard format == .markdown || format == .excalidrawMarkdown else { return }

        let document = MarkdownDocument(parsing: text)
        if format == .markdown {
            let title = document.title
            if !title.isEmpty { record.title = String(title.prefix(300)) }
            record.isCompanion = Companion.isCompanion(text)
            if record.isCompanion { record.companionOf = document.value(for: "source_hash") ?? "" }
        }
        record.props = Self.properties(of: document)
        record.links = Self.links(in: document.body)
    }

    /// UTF-8, or UTF-16 with a byte-order mark, like the document readers.
    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE]) { return String(data: data, encoding: .utf16) }
        return String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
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

    private static func isText(_ format: DocumentFormat) -> Bool {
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
